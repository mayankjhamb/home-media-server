"""Crash-safe journal (JSON lines), and the code that moves files and undoes it.

For each move two lines are written:
  intent - BEFORE the rename
  done   - AFTER the rename, before success is reported
If the power fails between the two, undo sees an intent without a done and
looks at the disk to find out whether the rename happened.
"""
from __future__ import annotations

import datetime
import json
import os
from pathlib import Path

from planner import names_in, plan_hash, volume_of
from scanner import path_key

TOOL_VERSION = "1.0"


class MoveError(Exception):
    """A safety check failed; this file was not touched."""


# --- one safe move ----------------------------------------------------------
def check_move(src: Path, dst: Path, size: int) -> None:
    """All checks before a rename. Raises MoveError if anything is not as expected."""
    # The disk may have changed since the scan (minutes or weeks ago).
    if src.is_symlink() or not src.is_file():
        raise MoveError("source file is no longer there")
    if src.stat().st_size != size:
        raise MoveError("source file changed its size since the scan")
    # Look for the name ignoring case: on Windows it would be the same file.
    if os.path.lexists(dst) or path_key(dst.name) in names_in(dst.parent):
        raise MoveError("destination already exists")
    if src.stat().st_dev != volume_of(dst.parent):
        raise MoveError("destination is on another drive")


def rename_no_overwrite(src: Path, dst: Path) -> None:
    """Rename inside one drive. Never shutil.move / os.replace: those can copy and
    delete, or overwrite. On Windows os.rename itself fails if dst exists. On Linux
    it would overwrite, so check once more at the last moment."""
    if os.name != "nt" and os.path.lexists(dst):
        raise MoveError("destination already exists")
    os.rename(src, dst)


# --- journal file -----------------------------------------------------------
class Journal:
    def __init__(self, path: Path, mode: str):
        self.path = path
        self.file = open(path, mode, encoding="utf-8", newline="\n")

    @classmethod
    def create(cls, folder: Path, header: dict) -> "Journal":
        folder.mkdir(parents=True, exist_ok=True)
        stamp = datetime.datetime.now()
        for n in range(1, 1000):
            path = folder / f"journal-{stamp:%Y%m%d-%H%M%S}{'' if n == 1 else f'-{n}'}.jsonl"
            try:
                journal = cls(path, "x")  # "x": never overwrite an older journal
                break
            except FileExistsError:
                continue
        else:
            raise OSError("cannot create a journal file")
        journal.write("header", version=TOOL_VERSION, time=stamp.isoformat(timespec="seconds"), **header)
        return journal

    @classmethod
    def reopen(cls, path: Path) -> "Journal":
        journal = cls(path, "a")
        # After a crash the last line can be half written. Start on a new line.
        journal.file.write("\n")
        return journal

    def write(self, kind: str, **data) -> None:
        # Plain ASCII output (\\uXXXX): even a broken file name cannot make this fail.
        self.file.write(json.dumps({"type": kind, **data}) + "\n")
        # flush + fsync: the line must be on the disk itself, not only in RAM.
        self.file.flush()
        os.fsync(self.file.fileno())

    def close(self) -> None:
        self.file.close()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def read_journal(path: Path) -> list[dict]:
    lines = []
    for raw in path.read_bytes().split(b"\n"):
        try:
            line = json.loads(raw)
        except ValueError:
            continue  # empty or half-written line; the intent line before it is enough
        if isinstance(line, dict) and "type" in line:
            lines.append(line)
    if not lines or lines[0]["type"] != "header":
        raise MoveError(f"not a journal file: {path}")
    return lines


def journal_state(path: Path) -> dict:
    """Numbers and a short status text for one journal."""
    lines = read_journal(path)
    ids = {k: {l["id"] for l in lines if l["type"] == k} for k in ("intent", "done", "failed", "undone")}
    # An intent without done/failed: the program stopped at that very moment.
    open_ids = ids["intent"] - ids["done"] - ids["failed"] - ids["undone"]
    left = (ids["done"] | open_ids) - ids["undone"]
    planned = lines[0].get("planned", 0)
    if ids["undone"]:
        status = "partly undone" if left else "undone"
    elif not any(l["type"] == "end" for l in lines):
        status = "INTERRUPTED"
    elif open_ids or ids["failed"] or any(l["type"] == "skipped" for l in lines):
        status = "applied, some files skipped"
    else:
        status = "fully applied"
    return {"path": path, "time": lines[0].get("time", ""), "planned": planned, "moved": len(ids["done"]),
            "undone": len(ids["undone"]), "unclear": len(open_ids), "status": status}


# --- apply ------------------------------------------------------------------
def make_folders(folder: Path, journal: Journal) -> None:
    missing = []
    while not folder.exists():
        if folder.parent == folder:  # the disk was unplugged; without this the loop never ends
            raise OSError(f"no such drive: {folder}")
        missing.append(folder)
        folder = folder.parent
    for path in reversed(missing):
        # Written first: undo may only remove folders that this tool created.
        journal.write("mkdir", path=str(path))
        path.mkdir()


def apply_plan(plan: dict, journal_dir: Path, skip: set[int] = frozenset(), dry_run=False, log=print) -> dict:
    """Run a plan. Problems with one file are reported and the rest goes on."""
    moves = plan["moves"]
    result = {"moved": 0, "skipped": 0, "journal": None}
    journal = None
    if not dry_run:
        journal = Journal.create(journal_dir, {"plan_hash": plan_hash(moves), "planned": len(moves)})
        result["journal"] = journal.path
    blocked: set[int] = set()  # groups whose video was not moved
    promised: set[str] = set()  # names used so far in a dry run
    try:
        for move in moves:
            src, dst = Path(move["src"]), Path(move["dst"])
            is_leader = move["id"] == move["group"]
            started = False
            try:
                if move["id"] in skip:
                    raise MoveError("skipped on request")
                if move["group"] in blocked:
                    raise MoveError("its video was not moved")
                check_move(src, dst, move["size"])
                if dry_run:
                    if path_key(dst) in promised:
                        raise MoveError("destination used twice in this plan")
                    promised.add(path_key(dst))
                    log(f"[dry run] {src}\n       -> {dst}")
                    result["moved"] += 1
                    continue
                make_folders(dst.parent, journal)
                journal.write("intent", id=move["id"], src=str(src), dst=str(dst), size=move["size"])
                started = True
                rename_no_overwrite(src, dst)
            except (MoveError, OSError) as e:
                # A failing journal must stop everything: without it there is no undo.
                if journal and isinstance(e, OSError) and not started and not _journal_works(journal):
                    raise
                if is_leader:
                    blocked.add(move["group"])
                if journal:
                    # "failed" tells undo to ignore this move. A bad cable can report an error for a
                    # rename that did happen, so then leave it open: undo will look at the disk.
                    kind = "skipped" if not started else "failed" if src.exists() else "note"
                    journal.write(kind, id=move["id"], src=str(src), reason=str(e))
                log(f"NOT MOVED #{move['id']} {src}\n       reason: {e}")
                result["skipped"] += 1
                continue
            journal.write("done", id=move["id"])
            result["moved"] += 1
            log(f"[{move['id']}/{len(moves)}] {src}\n       -> {dst}")
        if journal:
            journal.write("end", moved=result["moved"], skipped=result["skipped"])
    finally:
        if journal:
            journal.close()
    return result


def _journal_works(journal: Journal) -> bool:
    try:
        journal.write("note", text="check")
        return True
    except (OSError, ValueError):
        return False


# --- undo -------------------------------------------------------------------
def undo_journal(path: Path, dry_run=False, log=print) -> dict:
    """Reverse the moves of a journal, last one first. Can be run again if interrupted."""
    lines = read_journal(path)
    finished = {l["id"] for l in lines if l["type"] in ("undone", "failed")}
    done = {l["id"] for l in lines if l["type"] == "done"}
    todo = [l for l in lines if l["type"] == "intent" and l["id"] not in finished]
    result = {"restored": 0, "problems": 0}
    journal = None if dry_run else Journal.reopen(path)
    try:
        for move in reversed(todo):
            old, new = Path(move["src"]), Path(move["dst"])
            size = move["size"]
            # Nothing at the new place, the file is at the old place: either the move
            # never happened (crash after intent) or an earlier undo did it already.
            if not os.path.lexists(new) and old.is_file() and old.stat().st_size == size:
                if journal:
                    journal.write("undone", id=move["id"], note="was already at the old place")
                continue
            try:
                check_move(new, old, size)
                if dry_run:
                    log(f"[dry run] {new}\n       -> {old}")
                else:
                    old.parent.mkdir(parents=True, exist_ok=True)
                    rename_no_overwrite(new, old)
            except (MoveError, OSError) as e:
                note = "" if move["id"] in done else " (the program stopped during this move)"
                log(f"NOT RESTORED {new}\n       reason: {e}{note}")
                result["problems"] += 1
                continue
            if journal:
                journal.write("undone", id=move["id"])
                log(f"restored {old}")
            result["restored"] += 1
        if not dry_run:
            for line in reversed([l for l in lines if l["type"] == "mkdir"]):
                try:
                    os.rmdir(line["path"])  # rmdir only works on an empty folder
                except OSError:
                    pass  # not empty, or already gone: leave it
    finally:
        if journal:
            journal.close()
    return result
