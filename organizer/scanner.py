"""Settings and disk walking. Everything here is read-only."""
from __future__ import annotations

import json
import os
import stat
import time
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path

VIDEO_EXTS = {
    ".mkv", ".mp4", ".avi", ".mov", ".m4v", ".wmv", ".ts", ".webm", ".mpg", ".mpeg",
    ".flv", ".m2ts", ".mts", ".vob", ".3gp", ".3g2", ".divx", ".ogv", ".rmvb", ".rm", ".asf",
}
PHOTO_EXTS = {
    ".jpg", ".jpeg", ".png", ".heic", ".heif", ".gif", ".webp", ".bmp", ".tif", ".tiff",
    ".raw", ".cr2", ".cr3", ".nef", ".arw", ".dng", ".orf", ".rw2", ".raf", ".srw", ".pef",
}
SUBTITLE_EXTS = {".srt", ".ass", ".ssa", ".sub", ".idx", ".vtt", ".sup"}
SIDECAR_EXTS = SUBTITLE_EXTS | {".nfo"}
PARTIAL_DOWNLOAD_EXTS = (".part", ".crdownload", ".!qb", ".aria2", ".!ut")

# steamapps / program folders: games and programs break if their video files move.
SKIP_DIR_NAMES = {
    "$recycle.bin", "recycler", "system volume information", "windows", "windows.old",
    "program files", "program files (x86)", "programdata", "appdata", "steamapps",
    "$windows.~bt", "$winreagent", "config.msi",
}


class SettingsError(Exception):
    pass


def path_key(path) -> str:
    """Key for comparing paths the way Windows does (ignoring case).

    Used on every OS, so a clash that would only appear on Windows is also
    caught in tests on Linux. NFC makes the two ways of storing 'é' equal.
    """
    return unicodedata.normalize("NFC", str(path)).casefold()


def is_inside(path: Path, folder: Path | None) -> bool:
    if folder is None:
        return False
    parts = [path_key(p) for p in path.parts]
    base = [path_key(p) for p in folder.parts]
    return parts[: len(base)] == base


@dataclass
class Settings:
    scan_roots: list[Path]
    movies_dir: Path
    shows_dir: Path
    home_media_dirs: list[Path]
    review_dir: Path | None
    journal_dir: Path
    exclude_dirs: list[Path] = field(default_factory=list)
    min_movie_mb: float = 300
    min_age_seconds: float = 60
    move_unsure: bool = False

    def skipped_dirs(self) -> list[Path]:
        return [d for d in [self.journal_dir, self.review_dir, *self.exclude_dirs] if d]


def read_config(path: Path) -> dict:
    # utf-8-sig: Windows Notepad may put an invisible BOM at the start.
    try:
        return json.loads(path.read_text(encoding="utf-8-sig"))
    except FileNotFoundError:
        raise SettingsError(f"Settings file not found: {path}")
    except (ValueError, OSError) as e:
        raise SettingsError(f"Cannot read settings file {path}: {e}\n"
                            "(Windows paths need double backslashes, like D:\\\\Movies)")


def build_settings(config: dict, args) -> Settings:
    """Merge the JSON file with CLI flags (flags win) and check the result."""
    media = config.get("media", {})

    def one(flag, key, required=True):
        value = getattr(args, flag, None) or media.get(key)
        if not value:
            if required:
                raise SettingsError(f"'{key}' is missing (settings file or --{flag.replace('_', '-')})")
            return None
        return checked(value, key)

    def many(flag, key):
        return [checked(v, key) for v in (getattr(args, flag, None) or media.get(key) or [])]

    def checked(value, key):
        path = Path(value)
        # "D:" (no backslash) and relative paths depend on the current folder.
        if not path.is_absolute():
            raise SettingsError(f"{key}: '{value}' is not a full path (example: D:\\Movies)")
        return Path(os.path.normpath(path))

    jellyfin = config.get("jellyfin", {})
    excludes = [config.get("backup", {}).get("targetDir")]
    excludes += [jellyfin.get(k) for k in ("dataDir", "cacheDir", "transcodeDir")]
    excludes = [Path(os.path.normpath(e)) for e in excludes if e]
    excludes += [checked(e, "exclude") for e in (getattr(args, "exclude", None) or [])]

    s = Settings(
        scan_roots=many("scan_root", "scanRoots"),
        movies_dir=one("movies_dir", "moviesDir"),
        shows_dir=one("shows_dir", "showsDir"),
        home_media_dirs=many("home_media_dir", "homeMediaDirs"),
        review_dir=one("review_dir", "reviewDir", required=False),
        journal_dir=one("journal_dir", "journalDir"),
        exclude_dirs=excludes,
    )
    for name in ("min_movie_mb", "min_age_seconds", "move_unsure"):
        if getattr(args, name, None) is not None:
            setattr(s, name, getattr(args, name))

    if not s.scan_roots:
        raise SettingsError("'scanRoots' is empty")
    for root in s.scan_roots:
        if not root.is_dir():
            raise SettingsError(f"Scan folder does not exist: {root} (is the hard disk connected?)")
        for skipped in s.skipped_dirs():
            if is_inside(root, skipped):
                raise SettingsError(f"Scan folder {root} is inside {skipped}, which is never scanned")
    if is_inside(s.movies_dir, s.shows_dir) or is_inside(s.shows_dir, s.movies_dir):
        raise SettingsError("moviesDir and showsDir must be two separate folders")
    for target in (s.movies_dir, s.shows_dir):
        if any(is_inside(target, d) for d in s.skipped_dirs()):
            raise SettingsError(f"{target} is inside a folder that is never scanned")
    if s.move_unsure and not s.review_dir:
        raise SettingsError("--move-unsure needs reviewDir")
    return s


@dataclass
class FileInfo:
    path: Path
    root: Path
    size: int
    skip_reason: str = ""  # set = never touch this file

    @property
    def ext(self) -> str:
        return self.path.suffix.lower()

    @property
    def is_video(self) -> bool:
        return self.ext in VIDEO_EXTS


def _hidden_or_link(entry: os.DirEntry, st: os.stat_result) -> bool:
    # Links and junctions are not followed: the same file could be reached twice,
    # or the walk could leave the disk.
    attrs = getattr(st, "st_file_attributes", 0)
    bad = stat.FILE_ATTRIBUTE_HIDDEN | stat.FILE_ATTRIBUTE_SYSTEM | stat.FILE_ATTRIBUTE_REPARSE_POINT
    return entry.name.startswith(".") or entry.is_symlink() or bool(attrs & bad)


def walk(settings: Settings) -> tuple[dict[Path, list[FileInfo]], list[str]]:
    """Return {folder: files} for all scan roots, and a list of read errors."""
    folders: dict[Path, list[FileInfo]] = {}
    problems: list[str] = []
    seen: set[str] = set()  # scan roots may overlap (D:\ and D:\Movies)
    skipped = {path_key(d) for d in settings.skipped_dirs()}
    now = time.time()

    # Shortest first, so with overlapping roots the outer one gives the folder context.
    for root in sorted(settings.scan_roots, key=lambda p: len(p.parts)):
        stack = [root]
        while stack:
            folder = stack.pop()
            key = path_key(folder)
            # On a case-sensitive disk "a" and "A" are two folders: use the exact path here.
            if str(folder) in seen or key in skipped:
                continue
            seen.add(str(folder))
            files = []
            try:
                with os.scandir(folder) as it:
                    entries = sorted(it, key=lambda e: e.name)
            except OSError as e:
                problems.append(f"Cannot open folder {folder}: {e.strerror or e}")
                continue
            names = {e.name.lower() for e in entries}
            for entry in entries:
                try:
                    # DirEntry.stat() has no device number on Windows, but size/attributes are fine.
                    st = entry.stat(follow_symlinks=False)
                    if _hidden_or_link(entry, st):
                        continue
                    if entry.is_dir(follow_symlinks=False):
                        if entry.name.lower() not in SKIP_DIR_NAMES:
                            stack.append(Path(entry.path))
                        continue
                    if not stat.S_ISREG(st.st_mode):
                        continue
                except OSError as e:
                    problems.append(f"Cannot read {entry.path}: {e.strerror or e}")
                    continue
                files.append(FileInfo(Path(entry.path), root, st.st_size,
                                      _skip_reason(entry.name, st, names, now, settings)))
            folders[folder] = files
    return folders, problems


def _skip_reason(name, st, sibling_names, now, settings) -> str:
    if st.st_size == 0:
        return "empty file (0 bytes)"
    # A file that is still being copied or downloaded must not be moved under the
    # program that writes it. A copied file keeps its old "modified" time, so on
    # Windows the creation time is checked too.
    created = getattr(st, "st_birthtime", st.st_ctime if os.name == "nt" else 0)
    if any(abs(now - t) < settings.min_age_seconds for t in (st.st_mtime, created)):
        return "changed less than a minute ago, maybe still being copied"
    if any(name.lower() + ext in sibling_names for ext in PARTIAL_DOWNLOAD_EXTS):
        return "still being downloaded"
    return ""
