"""Names, versions, sidecars and clashes."""
import os

import pytest

import planner
from planner import sanitise


def test_already_organised_is_a_no_op(disk):
    names = ["Movies/Heat (1995)/Heat (1995).mkv", "Movies/Heat (1995)/Heat (1995).en.srt", "Movies/Heat (1995)/trailers/a.mkv",
             "Movies/Alien (1979)/Alien (1979) - 1080p.mkv", "Movies/Sholay/Sholay.mkv",
             "Shows/Lost/Season 01/Lost S01E01.mkv", "Shows/Lost/Season 1/Lost S01E02 - Tabula Rasa.mkv",
             "Shows/Lost/Specials/Lost S00E01.mkv"]
    for n in names:
        disk.add(n)
    assert disk.scan() == {}
    report = disk.report()
    assert all(report[n][0] == "ok" for n in names if n.endswith(".mkv"))


def test_sidecars_travel_with_the_video(disk):
    base = "Heat.1995.1080p.BluRay"
    for ext in (".mkv", ".srt", ".en.srt", ".hi.forced.srt", ".nfo", ".jpg", "-poster.jpg", ".idx", ".sub"):
        disk.add(base + ext)
    disk.add("Heat.1995.1080p.BluRay-other-photo.jpg")
    plan = disk.scan()
    new = "Movies/Heat (1995)/Heat (1995)"
    assert plan == {base + e: new + e for e in (".mkv", ".srt", ".en.srt", ".hi.forced.srt", ".nfo", ".jpg", "-poster.jpg", ".idx", ".sub")}


def test_subtitle_goes_to_the_longest_matching_name(disk):
    disk.add("Dhoom (2004).mkv")
    disk.add("Dhoom (2004) 2 (2006).mkv")
    disk.add("Dhoom (2004) 2 (2006).srt")
    assert "(2006)" in disk.scan()["Dhoom (2004) 2 (2006).srt"].split("/")[1]


def test_subs_folder(disk):
    disk.add("Heat (1995)/Heat.1995.mkv")
    disk.add("Heat (1995)/Subs/2_English.srt")
    disk.add("Heat (1995)/Subs/3_English.srt")
    disk.add("Heat (1995)/Subs/4_Hindi.srt")
    plan = disk.scan()
    subs = sorted(d.split("/")[-1] for s, d in plan.items() if "Subs" in s)
    assert subs == ["Heat (1995).2.en.srt", "Heat (1995).en.srt", "Heat (1995).hi.srt"]


def test_subs_folder_with_two_films_is_not_guessed(disk):
    disk.add("Pack/Heat.1995.mkv")
    disk.add("Pack/Alien.1979.mkv")
    disk.add("Pack/Subs/English.srt")
    disk.add("Pack/Subs/Alien.1979.en.srt")
    plan = disk.scan()
    assert "Pack/Subs/English.srt" not in plan
    assert plan["Pack/Subs/Alien.1979.en.srt"] == "Movies/Alien (1979)/Alien (1979).en.srt"


def test_versions(disk):
    disk.add("a/Heat.1995.1080p.BluRay.mkv")
    disk.add("a/Heat.1995.1080p.BluRay.srt")
    disk.add("b/Heat.1995.2160p.BluRay.mkv")
    disk.add("c/Heat.1995.EXTENDED.1080p.BluRay.mkv")
    plan = disk.scan()
    assert plan["a/Heat.1995.1080p.BluRay.mkv"] == "Movies/Heat (1995)/Heat (1995) - 1080p.mkv"
    assert plan["a/Heat.1995.1080p.BluRay.srt"] == "Movies/Heat (1995)/Heat (1995) - 1080p.srt"
    assert plan["b/Heat.1995.2160p.BluRay.mkv"] == "Movies/Heat (1995)/Heat (1995) - 2160p.mkv"
    assert plan["c/Heat.1995.EXTENDED.1080p.BluRay.mkv"] == "Movies/Heat (1995)/Heat (1995) - Extended 1080p.mkv"


def test_new_version_of_a_film_already_in_the_library(disk):
    disk.add("Movies/Heat (1995)/Heat (1995).mkv")
    disk.add("Heat.1995.2160p.mkv")
    assert disk.scan() == {"Heat.1995.2160p.mkv": "Movies/Heat (1995)/Heat (1995) - 2160p.mkv"}


def test_versions_without_any_difference_are_unsure(disk):
    disk.add("a/Heat (1995).mkv")
    disk.add("b/Heat (1995).avi")
    assert disk.scan() == {}
    assert disk.report()["a/Heat (1995).mkv"][0] == "unsure"


def test_parts(disk):
    disk.add("Lagaan (2001) CD1.avi")
    disk.add("Lagaan (2001) CD2.avi")
    disk.add("Heat (1995)/CD1/heat.1995.avi")
    disk.add("Heat (1995)/CD2/heat.1995.avi")
    assert sorted(disk.scan().values()) == [f"Movies/{m}/{m} - part{n}.avi" for m in ("Heat (1995)", "Lagaan (2001)") for n in (1, 2)]


def test_exact_duplicate_stays(disk):
    disk.add("a/Heat.1995.mkv", content=b"same film" * 100)
    disk.add("b/Heat.1995.mkv", content=b"same film" * 100)
    assert list(disk.scan()) == ["a/Heat.1995.mkv"]
    action, _, reason = disk.report()["b/Heat.1995.mkv"]
    assert action == "duplicate" and "left in place" in reason


def test_duplicate_of_a_file_already_in_place(disk):
    disk.add("Movies/Heat (1995)/Heat (1995).mkv", content=b"same film" * 100)
    disk.add("A/Heat.1995.mkv", content=b"same film" * 100)
    assert disk.scan() == {}
    assert disk.report()["A/Heat.1995.mkv"][0] == "duplicate"


def test_same_size_but_different_end_is_no_duplicate(disk):
    a = disk.add("a/Heat.1995.1080p.mkv", content=b"x" * 1000)
    a.write_bytes(b"x" * 9_000_000 + b"1")
    b = disk.add("b/Heat.1995.720p.mkv", content=b"x")
    b.write_bytes(b"x" * 9_000_000 + b"2")
    for p in (a, b):
        os.utime(p, (1e9, 1e9))
    assert len(disk.scan()) == 2


def test_two_files_for_one_episode_are_unsure(disk):
    disk.add("a/Lost.S01E01.720p.mkv")
    disk.add("b/Lost.S01E01.1080p.mkv")
    disk.add("Lost.S01E02.mkv")
    assert list(disk.scan()) == ["Lost.S01E02.mkv"]


def test_episode_already_in_library_under_another_name(disk):
    disk.add("Shows/Lost/Season 1/Lost S01E01 - Pilot.mkv")
    disk.add("Lost.S01E01.mkv")
    disk.add("Lost.S01E02.mkv")
    # also: the existing "Season 1" folder is reused, no second "Season 01"
    assert disk.scan() == {"Lost.S01E02.mkv": "Shows/Lost/Season 1/Lost S01E02.mkv"}


def test_clash_ignores_case(disk):
    # On Windows both names are the same file.
    disk.add("Movies/heat (1995)/HEAT (1995).MKV", content=b"")  # empty files are not classified
    disk.add("Heat.1995.mkv")
    assert disk.scan() == {}
    action, _, reason = disk.report()["Heat.1995.mkv"]
    assert action == "unsure"


def test_two_titles_that_differ_only_in_case(disk):
    disk.add("a/Heat.1995.1080p.mkv")
    disk.add("b/HEAT.1995.720p.mkv")
    plan = disk.scan()
    assert len({d.split("/")[1] for d in plan.values()}) == 1 and len(set(plan.values())) == 2


@pytest.mark.parametrize("raw, good", [
    ("Mission: Impossible", "Mission - Impossible"), ("What? / Who*", "What Who"), ('A "B" <C> | D', "A B C D"),
    ("Wait...", "Wait"), ("name. ", "name"), ("CON", ""), ("nul.x", ""), ("Constantine", "Constantine"), ("???", ""),
    ("दंगल", "दंगल"),
])
def test_sanitise(raw, good):
    assert sanitise(raw) == good


@pytest.mark.skipif(os.name == "nt", reason="these names cannot exist on Windows")
def test_illegal_windows_characters_in_a_real_file(disk):
    disk.add("Mission: Impossible? (1996).mkv")
    disk.add("Hindi Movies/CON.mkv", mb=900)
    assert disk.scan() == {"Mission: Impossible? (1996).mkv": "Movies/Mission - Impossible (1996)/Mission - Impossible (1996).mkv"}
    assert disk.report()["Hindi Movies/CON.mkv"][0] == "unsure"


def test_too_long_path_is_unsure(disk):
    name = "Very Long Title " * 9 + "(2001).mkv"
    disk.add(name)
    assert disk.scan() == {}
    assert "longer than" in disk.report()[name][2]


def test_other_drive_is_refused(disk, monkeypatch):
    disk.add("Heat.1995.mkv")
    monkeypatch.setattr(planner, "volume_of", lambda p: -1)
    assert disk.scan() == {}
    action, _, reason = disk.report()["Heat.1995.mkv"]
    assert action == "refused" and "another drive" in reason


def test_skipped_places_and_files(disk):
    for folder in ("$RECYCLE.BIN", "System Volume Information", ".hidden", "_Backup", "_Review", "_Journal"):
        disk.add(f"{folder}/Heat.1995.mkv")
    fresh = disk.add("Alien.1979.mkv")
    os.utime(fresh)
    disk.add("Jaws.1975.mkv", content=b"")
    disk.add("Up.2009.mkv")
    disk.add("Up.2009.mkv.part")
    assert disk.scan() == {}
    report = disk.report()
    assert set(report) == {"Alien.1979.mkv", "Jaws.1975.mkv", "Up.2009.mkv", "Up.2009.mkv.part"}
    assert all(r[0] == "left" for r in report.values())


@pytest.mark.skipif(os.name == "nt", reason="links need admin rights on Windows")
def test_links_are_not_followed(disk, tmp_path):
    outside = tmp_path / "outside"
    outside.mkdir()
    (outside / "Heat.1995.mkv").write_text("x")
    disk.add("x.txt")
    (disk.root / "link").symlink_to(outside)
    (disk.root / "Alien.1979.mkv").symlink_to(outside / "Heat.1995.mkv")
    assert disk.scan() == {}
    assert set(disk.report()) == {"x.txt"}


def test_move_unsure_flag(disk):
    disk.add("stuff/Goa 2019.mp4")
    disk.add("IMG_0001.MOV")
    assert disk.scan() == {}
    assert disk.scan("--move-unsure") == {"stuff/Goa 2019.mp4": "_Review/stuff/Goa 2019.mp4"}
