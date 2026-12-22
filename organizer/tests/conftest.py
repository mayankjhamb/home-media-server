import hashlib
import json
import os
import sys
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import organize  # noqa: E402

MB = 1024 * 1024

# The tests make a file and set its "modified" time back with os.utime(). On Windows the
# organizer also looks at the "created" time, which os.utime() cannot set. So every new test
# file would count as "changed less than a minute ago" and be skipped.
# This makes os.utime() set the "created" time too, for the tests only. It does nothing on
# other systems. pytest loads this file by itself: no "-p" option and no PYTHONPATH needed.
if os.name == "nt":
    import ctypes
    from ctypes import wintypes

    _kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    _kernel32.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, wintypes.LPVOID,
                                      wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
    _kernel32.CreateFileW.restype = wintypes.HANDLE
    _kernel32.SetFileTime.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(wintypes.FILETIME)] * 3
    _kernel32.SetFileTime.restype = wintypes.BOOL
    _kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    _INVALID_HANDLE = wintypes.HANDLE(-1).value
    _real_utime = os.utime

    def _set_created(path, seconds):
        ticks = int((seconds + 11644473600) * 10_000_000)  # 100 ns steps since 1601
        created = wintypes.FILETIME(ticks & 0xFFFFFFFF, ticks >> 32)
        # 0x100 = write attributes, 7 = share all, 3 = open existing, 0x02000000 = also folders
        handle = _kernel32.CreateFileW(os.fspath(path), 0x100, 7, None, 3, 0x02000000, None)
        if handle == _INVALID_HANDLE:
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            if not _kernel32.SetFileTime(handle, ctypes.byref(created), None, None):
                raise ctypes.WinError(ctypes.get_last_error())
        finally:
            _kernel32.CloseHandle(handle)

    def _utime(path, times=None, **kwargs):
        _real_utime(path, times, **kwargs)
        _set_created(path, times[1] if times else time.time())

    os.utime = _utime


class Disk:
    """A fake hard disk in tmp_path, driven through the real command line."""

    def __init__(self, root: Path):
        self.root = root
        root.mkdir()
        self.counter = 0

    def add(self, name: str, mb: float = 0, content: bytes | None = None) -> Path:
        """Small file with unique content; mb > 0 makes a sparse file of that size."""
        self.counter += 1
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("wb") as f:
            f.write(content if content is not None else f"content {self.counter} ".encode() * 20)
            if mb:
                f.truncate(int(mb * MB) + self.counter)
        old = time.time() - 9999
        os.utime(path, (old, old))
        return path

    def snapshot(self) -> dict:
        """Every path (folders too) with a content hash, without the journal folder."""
        result = {}
        for p in sorted(self.root.rglob("*")):
            rel = p.relative_to(self.root)
            if rel.parts[0] == "_Journal":
                continue
            if p.is_dir():
                result[rel.as_posix()] = "folder"
            else:
                with p.open("rb") as f:  # big files are sparse: the start is enough
                    result[rel.as_posix()] = (p.stat().st_size, hashlib.sha256(f.read(8192)).hexdigest(), p.stat().st_mtime_ns)
        return result

    def scan(self, *flags) -> dict:
        r = self.root
        code = organize.main([
            "scan", "--config", str(self.config()), *flags])
        assert code == 0
        self.plan_path = max((r / "_Journal").glob("plan-*.json"), key=lambda p: (p.stat().st_mtime_ns, len(p.name), p.name))
        plan = json.loads(self.plan_path.read_text(encoding="utf-8"))
        return {self.rel(m["src"]): self.rel(m["dst"]) for m in plan["moves"]}

    def config(self) -> Path:
        r = self.root
        path = r.parent / "settings.json"
        path.write_text(json.dumps({
            "media": {"scanRoots": [str(r)], "moviesDir": str(r / "Movies"), "showsDir": str(r / "Shows"),
                      "homeMediaDirs": [str(r / "Home Videos"), str(r / "Photos")],
                      "reviewDir": str(r / "_Review"), "journalDir": str(r / "_Journal")},
            "backup": {"targetDir": str(r / "_Backup")}}), encoding="utf-8")
        return path

    def rel(self, path) -> str:
        return Path(path).relative_to(self.root).as_posix()

    def report(self) -> dict:
        """{file: (action, type, reason)} from the newest CSV report."""
        import csv
        path = self.plan_path.with_name(self.plan_path.name.replace("plan-", "report-")).with_suffix(".csv")
        with path.open(encoding="utf-8-sig", newline="") as f:
            return {self.rel(r["file"]): (r["action"], r["type"], r["reason"]) for r in csv.DictReader(f)}

    def apply(self, *flags) -> int:
        return organize.main(["apply", str(self.plan_path), "--yes", *flags])

    def journal(self) -> Path:
        return max((self.root / "_Journal").glob("journal-*.jsonl"), key=lambda p: p.stat().st_mtime_ns)

    def undo(self, *flags) -> int:
        return organize.main(["undo", str(self.journal()), "--yes", *flags])


@pytest.fixture
def disk(tmp_path):
    return Disk(tmp_path / "disk")


@pytest.fixture
def messy(disk):
    """A mixed disk for the whole-run tests."""
    for name in ["The.Dark.Knight.2008.1080p.BluRay.x264-YIFY.mkv", "The.Dark.Knight.2008.1080p.BluRay.x264-YIFY.en.srt",
                 "Downloads/Heat.1995.720p.BluRay.mkv", "Downloads/Heat.1995.2160p.BluRay.mkv",
                 "Hindi Movies/दंगल (2016).mkv", "Breaking Bad/Season 1/02 - Cat's in the Bag.mkv",
                 "Breaking Bad/Season 1/02 - Cat's in the Bag.srt", "Friends.S01E01.mkv", "Friends.S01E02.mkv",
                 "IMG_0001.MOV", "Photos/a.jpg", "Goa 2019.mp4", "song.mp3"]:
        disk.add(name)
    return disk
