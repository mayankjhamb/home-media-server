"""Turn classifications into a list of moves. Reads the disk, changes nothing."""
from __future__ import annotations

import hashlib
import json
import os
import re
from collections import Counter, defaultdict
from pathlib import Path

from classify import (EPISODE, EXTRA_RE, HOME_VIDEO, MOVIE, SIDECAR, UNSURE, Classifier, Item, find_episode,
                      is_generic, season_folder, title_key)
from scanner import PHOTO_EXTS, SUBTITLE_EXTS, VIDEO_EXTS, FileInfo, Settings, path_key

MAX_PATH = 240  # Windows allows 260; keep some room for files Jellyfin adds later
HASH_BYTES = 4 * 1024 * 1024
RESERVED = {"con", "prn", "aux", "nul", *(f"com{i}" for i in range(1, 10)), *(f"lpt{i}" for i in range(1, 10))}
SUBS_FOLDERS = {"subs", "sub", "subtitles", "subtitle"}
ART_SUFFIXES = {"", "-poster", "-fanart", "-thumb", "-banner", "-landscape", "-logo", "-backdrop", "-cover"}

# To write Jellyfin's short language codes from names such as "2_English.srt".
LANGUAGES = {
    "english": "en", "eng": "en", "en": "en", "hindi": "hi", "hin": "hi", "tamil": "ta", "tam": "ta", "telugu": "te", "tel": "te",
    "malayalam": "ml", "mal": "ml", "kannada": "kn", "kan": "kn", "bengali": "bn", "ben": "bn", "marathi": "mr", "mar": "mr",
    "gujarati": "gu", "guj": "gu", "punjabi": "pa", "urdu": "ur", "urd": "ur", "spanish": "es", "spa": "es", "french": "fr",
    "fre": "fr", "fra": "fr", "german": "de", "ger": "de", "italian": "it", "ita": "it", "portuguese": "pt", "por": "pt",
    "russian": "ru", "rus": "ru", "arabic": "ar", "ara": "ar", "chinese": "zh", "chi": "zh", "japanese": "ja", "jpn": "ja",
    "korean": "ko", "kor": "ko", "dutch": "nl", "turkish": "tr", "polish": "pl", "swedish": "sv", "danish": "da", "finnish": "fi",
}
SUB_FLAGS = {"forced", "sdh", "cc", "default", "foreign"}


def sanitise(name: str) -> str:
    """Make a name legal on Windows. Returns '' if that is not possible."""
    name = re.sub(r"\s*:\s*", " - ", name)
    name = re.sub(r'[<>"/\\|?*\x00-\x1f]', "", name)
    name = re.sub(r"\s+", " ", name).strip().rstrip(". ")
    # Windows treats "NUL.mkv" as the device NUL too.
    return "" if name.split(".")[0].strip().lower() in RESERVED else name


def fingerprint(path: Path, size: int) -> str:
    """Hash of the first and last 4 MB. Fast on a slow disk; used together with the
    size, and only to leave files alone, so a false match can never lose data."""
    h = hashlib.sha256(str(size).encode())
    with path.open("rb") as f:
        h.update(f.read(HASH_BYTES))
        if size > HASH_BYTES:
            f.seek(max(HASH_BYTES, size - HASH_BYTES))
            h.update(f.read(HASH_BYTES))
    return h.hexdigest()


def volume_of(path: Path) -> int:
    """Device number of a path, or of its nearest existing parent folder."""
    while not os.path.lexists(path):
        if path.parent == path:
            raise OSError(f"no such drive: {path}")
        path = path.parent
    return os.stat(path).st_dev


def names_in(folder: Path) -> dict[str, str]:
    """{lower-case name: real name} for a folder; empty if it does not exist."""
    try:
        return {path_key(n): n for n in os.listdir(folder)}
    except (FileNotFoundError, NotADirectoryError):
        return {}


class Planner:
    def __init__(self, settings: Settings, folders: dict[Path, list[FileInfo]]):
        self.s = settings
        self.folders = folders
        self.items: list[Item] = []
        self.by_path: dict[Path, Item] = {}
        self.moves: list[dict] = []
        self.taken: set[str] = set()       # destinations already used in this plan
        self._listing: dict[Path, dict[str, str]] = {}

    def build(self) -> list[Item]:
        classifier = Classifier(self.s, self.folders)
        for folder in sorted(self.folders, key=path_key):
            for info in self.folders[folder]:
                item = classifier.classify(info)
                if info.skip_reason:
                    item.action, item.reason = "left", info.skip_reason
                self.items.append(item)
                self.by_path[info.path] = item

        videos = [i for i in self.items if i.info.is_video and not i.action]
        for item in videos:
            if item.in_place:
                item.action = "ok"
        library = [i for i in videos if i.category in (MOVIE, EPISODE)]
        self._mark_duplicates(library)
        self._plan_movies([i for i in library if i.category == MOVIE and i.action != "duplicate"])
        self._plan_episodes([i for i in library if i.category == EPISODE and i.action != "duplicate"])

        for item in videos:
            if not item.action:
                item.action = "left" if item.category == HOME_VIDEO else "unsure"
        if self.s.move_unsure:
            self._plan_review(videos)
        self._plan_sidecars()
        for item in self.items:
            item.action = item.action or "left"
        self._collect_moves()
        return self.items

    # -- shared helpers --
    def _unsure(self, items, reason, reviewable=True):
        for item in items:
            item.category, item.action, item.reason, item.dst = UNSURE, "unsure", reason, None
            item.reviewable = item.reviewable and reviewable

    def _names(self, folder: Path) -> dict[str, str]:
        if folder not in self._listing:
            self._listing[folder] = names_in(folder)
        return self._listing[folder]

    def _real_folder(self, parent: Path, name: str) -> Path:
        """Reuse 'the matrix (1999)' if it is there instead of a second folder in other capitals."""
        return parent / self._names(parent).get(path_key(name), name)

    def _problem(self, src: Path, dst: Path) -> tuple[str, str] | None:
        """(action, reason) if this move is not allowed."""
        if len(str(dst)) > MAX_PATH:
            return "unsure", f"new path would be longer than {MAX_PATH} characters"
        if path_key(dst) in self.taken or path_key(dst.name) in self._names(dst.parent):
            return "unsure", f"another file already uses the new name: {dst}"
        for parent in dst.parents:
            if parent.is_dir():
                break
            if os.path.lexists(parent):
                return "unsure", f"a file blocks the new folder: {parent}"
        try:
            same_volume = os.stat(src).st_dev == volume_of(dst)
        except OSError as e:
            return "refused", f"cannot check the drive: {e}"
        if not same_volume:
            # Across drives a "move" is copy + delete. A crash or a bad cable in the
            # middle could lose the only copy, so this tool only ever renames.
            return "refused", "new place is on another drive; this tool never copies and deletes"
        return None

    def _set_move(self, item: Item, dst: Path) -> bool:
        if problem := self._problem(item.path, dst):
            item.dst = None
            item.action, item.reason = problem
            if problem[0] == "unsure":
                item.category = UNSURE
                item.reviewable = item.reviewable and len(str(dst)) <= MAX_PATH
            return False
        item.action, item.dst = "move", dst
        self.taken.add(path_key(dst))
        return True

    def _mark_duplicates(self, items):
        by_size = defaultdict(list)
        for item in items:
            by_size[item.info.size].append(item)
        for group in by_size.values():
            if len(group) < 2:
                continue
            first: dict[str, Item] = {}
            # Files already in the right place come first, so they are the ones kept.
            for item in sorted(group, key=lambda i: (not i.in_place, path_key(i.path))):
                try:
                    digest = fingerprint(item.path, item.info.size)
                except OSError as e:
                    self._unsure([item], f"cannot read the file: {e.strerror or e}")
                    continue
                if digest in first:
                    item.action = "duplicate"
                    item.reason = f"duplicate, left in place. Same size, start and end as {first[digest].path} (the middle was not compared)"
                else:
                    first[digest] = item

    @staticmethod
    def _best_spelling(titles: list[str]) -> str:
        """Most common spelling; if equal, the one with more punctuation/capitals."""
        counts = Counter(titles)
        return max(sorted(counts), key=lambda t: (counts[t], len(t), sum(c.isupper() for c in t)))

    # -- movies --
    def _plan_movies(self, items):
        groups = defaultdict(list)
        for item in items:
            groups[(title_key(item.title), item.year)].append(item)
        for (_, year), group in sorted(groups.items(), key=lambda g: (g[0][0], g[0][1] or 0)):
            here = [i for i in group if i.in_place]
            todo = [i for i in group if not i.action]
            if not todo:
                continue
            if here:
                name = here[0].path.parent.name
            else:
                name = sanitise(self._best_spelling([i.title for i in todo]))
                if name and year:
                    name = f"{name} ({year})"
            if not name:
                self._unsure(todo, "the title is not a legal Windows name")
                continue
            folder = self._real_folder(self.s.movies_dir, name)
            suffixes = self._suffixes(todo, folder, len(here))
            if suffixes is None:
                self._unsure(todo, f"several different files for '{name}' and no way to tell the versions apart")
                continue
            for item, suffix in zip(todo, suffixes):
                # Jellyfin groups versions only if the file starts with the exact folder name.
                self._set_move(item, folder / f"{folder.name}{suffix}{item.info.ext}")

    def _suffixes(self, todo, folder, already_here) -> list[str] | None:
        """One different suffix per file, e.g. ' - 1080p' or ' - part1'."""
        # Compare without the extension: "X.avi" and "X.mkv" would share "X.srt".
        used = {path_key(Path(n).stem) for n in self._names(folder).values() if Path(n).suffix.lower() in VIDEO_EXTS}
        for keys in ([], ["resolution"], ["edition", "resolution"], ["edition", "resolution", "source"],
                     ["edition", "resolution", "source", "codec"]):
            if not keys and len(todo) + already_here > 1 and not all(i.part for i in todo):
                continue
            result = []
            for item in todo:
                label = f"part{item.part}" if item.part else sanitise(" ".join(filter(None, (item.labels.get(k) for k in keys))))
                result.append(f" - {label}" if label else "")
            stems = [path_key(folder.name + s) for s in result]
            if len(set(stems)) == len(stems) and not used & set(stems):
                return result
        return None

    # -- episodes --
    def _plan_episodes(self, items):
        shows = defaultdict(list)
        for item in items:
            shows[title_key(item.title)].append(item)
        existing = {title_key(n): n for n in self._names(self.s.shows_dir).values() if (self.s.shows_dir / n).is_dir()}
        for key, group in sorted(shows.items()):
            show = existing.get(key) or sanitise(self._best_spelling([i.title for i in group]))
            if not show:
                self._unsure([i for i in group if not i.action], "the show title is not a legal Windows name")
                continue
            by_episode = defaultdict(list)
            for item in group:
                by_episode[(item.season, item.episode)].append(item)
            for (season, (first, last)), same in sorted(by_episode.items()):
                todo = [i for i in same if not i.action]
                if len(same) > 1 and todo:
                    # Jellyfin has no safe naming for two versions of one episode, and a
                    # clash can also mean two different shows with one name.
                    self._unsure(todo, f"{len(same)} different files for {show} S{season:02}E{first:02}; keep one and scan again")
                    continue
                for item in todo:
                    number = f"S{season:02}E{first:02}" + (f"-E{last:02}" if last != first else "")
                    folder = self._season_dir(self.s.shows_dir / show, season)
                    if self._episode_on_disk(folder, season, first, last):
                        self._unsure([item], f"{show} {number} is already in {folder}")
                        continue
                    self._set_move(item, folder / f"{show} {number}{item.info.ext}")

    def _season_dir(self, show_dir: Path, season: int) -> Path:
        """Reuse an existing 'Season 1' instead of adding a second 'Season 01'."""
        for name in sorted(self._names(show_dir).values()):
            found = season_folder(name)
            if found == (season, "") and re.match(r"season|specials?$", name, re.I) and (show_dir / name).is_dir():
                return show_dir / name
        return show_dir / f"Season {season:02}"

    def _episode_on_disk(self, folder, season, first, last) -> bool:
        for name in self._names(folder).values():
            if Path(name).suffix.lower() in VIDEO_EXTS and (found := find_episode(Path(name).stem)):
                if found[:2] == (season, (first, last)):
                    # The file itself may sit here under another name.
                    other = self.by_path.get(folder / name)
                    if other is None or other.action != "":
                        return True
        return False

    # -- unsure files, only with --move-unsure --
    def _plan_review(self, videos):
        for item in videos:
            if item.action != "unsure" or not item.reviewable:
                continue
            reason = item.reason
            if self._set_move(item, self.s.review_dir / item.path.relative_to(item.info.root)):
                item.reason = "to review folder: " + reason
            else:
                item.reason = f"{reason} (and not moved to the review folder: {item.reason})"

    # -- subtitles, nfo, artwork --
    def _plan_sidecars(self):
        for folder, files in self.folders.items():
            videos = [self.by_path[f.path] for f in files if f.is_video]
            used: dict[tuple, str] = {}
            for info in files:
                item = self.by_path[info.path]
                if item.action or item.info.is_video:
                    continue
                if item.category == SIDECAR:
                    match = self._sidecar_owner(info, folder, videos)
                elif info.ext in PHOTO_EXTS:
                    match = self._stem_match(info.path.stem, videos)
                    if match and match[1].lower() not in ART_SUFFIXES:
                        match = None
                else:
                    continue
                if not match:
                    if item.category == SIDECAR:
                        item.reason = "no matching video found next to it"
                    continue
                owner, suffix = match
                item.category = SIDECAR
                item.reason = f"belongs to {owner.path.name}"
                if owner.action != "move":
                    continue  # the video stays, so its subtitle stays
                if info.ext in SUBTITLE_EXTS:
                    suffix = self._unique_suffix(owner, info, suffix, used)
                self._move_sidecar(item, owner, suffix)

    def _move_sidecar(self, item, owner, suffix):
        name = sanitise(owner.dst.stem + suffix)
        dst = owner.dst.parent / f"{name}{item.info.ext}"
        if problem := self._problem(item.path, dst):
            item.reason += f"; left in place: {problem[1]}"
            return
        item.action, item.dst = "move", dst
        item.title = str(owner.path)  # used to group it with its video
        self.taken.add(path_key(dst))

    @staticmethod
    def _stem_match(stem: str, videos) -> tuple[Item, str] | None:
        """'Movie.en' belongs to 'Movie.mkv'. The longest video name wins, so that
        'Film 2.srt' does not go to 'Film.mkv' when 'Film 2.mkv' exists."""
        best = None
        for video in videos:
            vstem = video.path.stem
            if stem.casefold().startswith(vstem.casefold()):
                rest = stem[len(vstem):]
                if (not rest or rest[0] in ".-_ ([") and (best is None or len(vstem) > len(best[0].path.stem)):
                    best = (video, rest)
        if best and sum(v.path.stem.casefold() == best[0].path.stem.casefold() for v in videos) > 1:
            return None  # Film.avi and Film.mkv: not clear which one it belongs to
        return best

    def _sidecar_owner(self, info, folder, videos) -> tuple[Item, str] | None:
        stem = info.path.stem
        if match := self._stem_match(stem, videos):
            rest = match[1]
            # "Film 2.srt" next to "Film.mkv" alone: a subtitle for another film.
            if info.ext in SUBTITLE_EXTS and rest[:1] in (" ", "-", "_", "(", "[") and not self._language(rest):
                return None
            return match
        if info.ext not in SUBTITLE_EXTS:
            return None
        real = lambda items: [v for v in items if not EXTRA_RE.search(v.path.stem)]
        if folder.name.lower() in SUBS_FOLDERS:
            above = self._videos_of(folder.parent)
            if match := self._stem_match(stem, above):
                return match
            above = real(above)
            return (above[0], "?") if len(above) == 1 else None
        if folder.parent.name.lower() in SUBS_FOLDERS:
            # Subs/Show.S01E02.720p/2_English.srt
            above = [v for v in self._videos_of(folder.parent.parent) if v.path.stem.casefold() == folder.name.casefold()]
            return (above[0], "?") if len(above) == 1 else None
        # "English.srt" next to the only film in that film's own folder.
        only = real(videos)
        if len(only) == 1 and not is_generic(folder.name) and folder not in self.s.scan_roots and self._language(stem, whole=True):
            return only[0], "?"
        return None

    def _videos_of(self, folder) -> list[Item]:
        return [self.by_path[f.path] for f in self.folders.get(folder, []) if f.is_video]

    @staticmethod
    def _language(text: str, whole=False) -> str:
        """'2_English.forced' -> 'en.forced'. '' if there is no language in it."""
        words = [w for w in re.split(r"[\W_]+", text.lower()) if w and not w.isdigit()]
        lang = next((LANGUAGES[w] for w in reversed(words) if w in LANGUAGES), "")
        flags = [w for w in words if w in SUB_FLAGS]
        if whole and any(w not in LANGUAGES and w not in SUB_FLAGS for w in words):
            return ""
        return ".".join(([lang] if lang else []) + flags)

    def _unique_suffix(self, owner, info, suffix, used) -> str:
        """Suffix for the new subtitle name, e.g. '.en' or '.en.forced'."""
        # used: suffix -> source stem, so x.idx and x.sub get the same name.
        if suffix == "?":
            lang = self._language(info.path.stem)
            suffix = "." + (lang or sanitise(re.sub(r"[ ._]+", " ", info.path.stem)) or "sub")
        elif suffix and not suffix.startswith("."):
            suffix = "." + (self._language(suffix) or suffix.strip(" -_()[]"))
        base, n = suffix, 1
        while used.setdefault((owner.path, suffix.lower()), info.path.stem) != info.path.stem:
            n += 1
            suffix = f".{n}{base}"
        return suffix

    # -- output --
    def _collect_moves(self):
        """Each video first, then its sidecars, so apply can skip them together."""
        sidecars = defaultdict(list)
        for item in self.items:
            if item.action == "move" and not item.info.is_video:
                sidecars[item.title].append(item)
        for video in (i for i in self.items if i.action == "move" and i.info.is_video):
            group = len(self.moves) + 1
            for item in [video, *sidecars[str(video.path)]]:
                item.move_id = len(self.moves) + 1
                self.moves.append({"id": item.move_id, "group": group, "category": item.category,
                                   "src": str(item.path), "dst": str(item.dst), "size": item.info.size})


def plan_hash(moves: list[dict]) -> str:
    return hashlib.sha256(json.dumps(moves, sort_keys=True).encode()).hexdigest()
