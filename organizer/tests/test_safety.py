"""The promises that matter most: nothing lost, nothing overwritten, undo works."""
import json
import os
import time

import pytest

import journal
import organize


def files_only(snapshot):
    return sorted(v for v in snapshot.values() if v != "folder")


def test_scan_changes_nothing(messy):
    before = messy.snapshot()
    assert messy.scan()
    assert messy.snapshot() == before


def test_apply_keeps_every_file_and_second_scan_is_empty(messy):
    before = messy.snapshot()
    plan = messy.scan()
    assert messy.apply() == 0
    after = messy.snapshot()
    assert files_only(after) == files_only(before)  # same contents, only new places
    for src, dst in plan.items():
        assert after[dst] == before[src] and src not in after
    assert messy.scan() == {}
    assert messy.snapshot() == after


def test_undo_restores_everything(messy):
    before = messy.snapshot()
    messy.scan()
    messy.apply()
    assert messy.snapshot() != before
    assert messy.undo() == 0
    assert messy.snapshot() == before
    assert messy.undo() == 0  # a second undo does no harm
    assert messy.snapshot() == before


def test_dry_run_changes_nothing(messy):
    messy.scan()
    before = messy.snapshot()
    assert messy.apply("--dry-run") == 0
    assert messy.snapshot() == before
    assert not list((messy.root / "_Journal").glob("journal-*"))


@pytest.mark.parametrize("moment", ["before the rename", "after the rename"])
@pytest.mark.parametrize("count", [0, 1, 4])
def test_interrupted_apply_can_be_undone(messy, monkeypatch, moment, count):
    before = messy.snapshot()
    messy.scan()
    real, calls = os.rename, []

    def crash(src, dst):
        calls.append(src)
        if len(calls) > count:
            if moment == "after the rename":
                real(src, dst)  # file moved, but the "done" line is never written
            raise KeyboardInterrupt
        real(src, dst)

    monkeypatch.setattr(journal.os, "rename", crash)
    assert messy.apply() == 130
    monkeypatch.setattr(journal.os, "rename", real)
    assert journal.journal_state(messy.journal())["status"] == "INTERRUPTED"
    assert files_only(messy.snapshot()) == files_only(before)
    assert messy.undo() == 0
    assert messy.snapshot() == before


def test_half_written_last_line(messy):
    before = messy.snapshot()
    messy.scan()
    messy.apply()
    path = messy.journal()
    lines = path.read_bytes().splitlines(keepends=True)
    last_done = max(n for n, line in enumerate(lines) if json.loads(line)["type"] == "done")
    path.write_bytes(b"".join(lines[:last_done]) + lines[last_done][:9])  # power cut while writing
    assert messy.undo() == 0
    assert messy.snapshot() == before


def test_interrupted_undo_can_continue(messy, monkeypatch):
    before = messy.snapshot()
    messy.scan()
    messy.apply()
    real, calls = os.rename, []

    def crash(src, dst):
        real(src, dst)
        calls.append(src)
        if len(calls) == 3:
            raise KeyboardInterrupt

    monkeypatch.setattr(journal.os, "rename", crash)
    assert messy.undo() == 130
    monkeypatch.setattr(journal.os, "rename", real)
    assert messy.undo() == 0
    assert messy.snapshot() == before
    assert journal.journal_state(messy.journal())["status"] == "undone"


def test_source_changed_after_scan(disk):
    film = disk.add("Heat.1995.mkv")
    disk.add("Heat.1995.srt")
    disk.scan()
    film.write_bytes(b"new content with another size")
    before = disk.snapshot()
    assert disk.apply() == 1
    assert disk.snapshot() == before  # the subtitle stays with its video


@pytest.mark.parametrize("name", ["Heat (1995).mkv", "HEAT (1995).MKV"])
def test_destination_appeared_after_scan(disk, name):
    disk.add("Heat.1995.mkv")
    disk.scan()
    disk.add(f"Movies/Heat (1995)/{name}", content=b"somebody else's file")
    before = disk.snapshot()
    assert disk.apply() == 1
    assert disk.snapshot() == before


def test_source_gone_does_not_stop_the_rest(disk):
    disk.add("Alien.1979.mkv")
    disk.add("Heat.1995.mkv")
    disk.scan()
    (disk.root / "Alien.1979.mkv").unlink()
    assert disk.apply() == 1
    assert (disk.root / "Movies/Heat (1995)/Heat (1995).mkv").exists()


def test_apply_refuses_another_drive(disk, monkeypatch):
    disk.add("Heat.1995.mkv")
    disk.scan()
    before = disk.snapshot()
    monkeypatch.setattr(journal, "volume_of", lambda p: -1)
    assert disk.apply() == 1
    assert disk.snapshot() == before


def test_full_disk_stops_before_the_move(disk, monkeypatch):
    """No journal line, no move: otherwise undo would not know about it."""
    disk.add("Heat.1995.mkv")
    disk.scan()
    before = disk.snapshot()
    real = journal.Journal.write

    def full(self, kind, **data):
        if kind != "header":
            raise OSError(28, "No space left on device")
        real(self, kind, **data)

    monkeypatch.setattr(journal.Journal, "write", full)
    assert disk.apply() == 2
    assert disk.snapshot() == before


def test_undo_does_not_overwrite(disk):
    disk.add("Heat.1995.mkv")
    disk.scan()
    disk.apply()
    disk.add("Heat.1995.mkv", content=b"a new file at the old place")
    before = disk.snapshot()
    assert disk.undo() == 1
    assert disk.snapshot() == before


def test_undo_keeps_folders_with_new_files(disk):
    disk.add("Heat.1995.mkv")
    disk.scan()
    disk.apply()
    note = disk.add("Movies/Heat (1995)/my note.txt")
    assert disk.undo() == 0
    assert note.exists() and (disk.root / "Heat.1995.mkv").exists()


def test_changed_plan_file_is_refused(disk):
    disk.add("Heat.1995.mkv")
    disk.scan()
    text = disk.plan_path.read_text()
    disk.plan_path.write_text(text.replace("Heat (1995).mkv", "Other.mkv"))
    before = disk.snapshot()
    assert disk.apply() == 2
    assert disk.snapshot() == before


def test_confirmation_and_skip(disk, monkeypatch):
    disk.add("Alien.1979.mkv")
    disk.add("Heat.1995.mkv")
    disk.scan()
    before = disk.snapshot()
    monkeypatch.setattr("builtins.input", lambda prompt: "y")
    assert organize.main(["apply", str(disk.plan_path)]) == 1
    assert disk.snapshot() == before
    assert disk.apply("--skip", "1") == 0
    assert (disk.root / "Alien.1979.mkv").exists() and not (disk.root / "Heat.1995.mkv").exists()


def test_status(messy, capsys):
    messy.scan()
    messy.apply()
    args = ["status", "--journal-dir", str(messy.root / "_Journal")]
    organize.main(args)
    assert "fully applied" in capsys.readouterr().out
    messy.undo()
    capsys.readouterr()
    organize.main(args)
    assert "  undone: " in capsys.readouterr().out


def test_flags_override_the_settings_file(messy):
    plan = messy.scan("--movies-dir", str(messy.root / "Films"))
    assert any(d.startswith("Films/") for d in plan.values())
    assert not any(d.startswith("Movies/") for d in plan.values())


def test_missing_disk_is_a_clear_error(tmp_path, capsys):
    code = organize.main(["scan", "--scan-root", str(tmp_path / "no"), "--movies-dir", str(tmp_path / "m"),
                          "--shows-dir", str(tmp_path / "s"), "--journal-dir", str(tmp_path / "j")])
    assert code == 2 and "does not exist" in capsys.readouterr().err
    assert not (tmp_path / "j").exists()


def test_rename_that_reports_an_error_but_happened(disk, monkeypatch):
    """A bad USB cable: the file is at the new place, but Windows returned an error."""
    disk.add("Heat.1995.mkv")
    before = disk.snapshot()
    disk.scan()
    real = os.rename

    def moved_then_error(src, dst):
        real(src, dst)
        raise OSError(5, "I/O error")

    monkeypatch.setattr(journal.os, "rename", moved_then_error)
    assert disk.apply() == 1
    monkeypatch.setattr(journal.os, "rename", real)
    state = journal.journal_state(disk.journal())
    assert state["unclear"] == 1 and state["status"] != "fully applied"
    assert disk.undo() == 0
    assert disk.snapshot() == before


def test_disk_unplugged_before_the_folder_is_made(tmp_path, monkeypatch):
    """Must be an error, not an endless loop."""
    monkeypatch.setattr(journal.Path, "exists", lambda self: False)
    with pytest.raises(OSError):
        journal.make_folders(tmp_path / "Movies" / "Heat (1995)", None)


@pytest.mark.skipif(os.name != "nt", reason="only Windows has a creation time that os.utime() cannot set")
def test_windows_test_files_get_an_old_creation_time(disk):
    """conftest.py makes os.utime() set the creation time too, with no pytest plugin."""
    def created(path):
        st = path.stat()
        return getattr(st, "st_birthtime", st.st_ctime)

    old = disk.add("Heat.1995.mkv")
    assert time.time() - created(old) > 9000
    os.utime(old, (1e9, 1e9))
    assert abs(created(old) - 1e9) < 2
    os.utime(old)
    assert abs(time.time() - created(old)) < 60
