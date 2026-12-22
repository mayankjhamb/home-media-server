"""What goes where: names -> plan."""
import pytest


@pytest.mark.parametrize("src, dst", [
    ("The.Dark.Knight.2008.1080p.BluRay.x264-YIFY.mkv", "The Dark Knight (2008)"),
    ("Inception (2010) [1080p] [BluRay] [5.1] [YTS.MX].mp4", "Inception (2010)"),
    ("www.TamilMV.com - Vikram (2022) Tamil HDRip 1080p.mkv", "Vikram (2022)"),
    ("2012.2009.720p.mkv", "2012 (2009)"),
    ("1917.2019.1080p.mkv", "1917 (2019)"),
    ("2001 A Space Odyssey (1968).mkv", "2001 A Space Odyssey (1968)"),
    ("Blade.Runner.2049.2017.2160p.UHD.mkv", "Blade Runner 2049 (2017)"),
    ("Blade.Runner.The.Final.Cut.1982.1080p.BluRay.mkv", "Blade Runner (1982)"),
    ("The Final Cut (2004).mkv", "The Final Cut (2004)"),
    ("Kill.Bill.Vol.1.2003.720p.mkv", "Kill Bill Vol 1 (2003)"),
    ("The Interview (2014).mp4", "The Interview (2014)"),
    ("Monsoon.Wedding.2001.720p.BluRay.mkv", "Monsoon Wedding (2001)"),
    ("दंगल (2016).mkv", "दंगल (2016)"),
    ("Amélie (2001).mkv", "Amélie (2001)"),
    ("inception.2010.1080p.mkv", "Inception (2010)"),
    ("Inception (2010)/inception.mkv", "Inception (2010)"),
    ("Hindi Movies/01 - Dhoom (2004).avi", "Dhoom (2004)"),
])
def test_movie_names(disk, src, dst):
    disk.add(src)
    ext = src[src.rindex("."):]
    assert disk.scan() == {src: f"Movies/{dst}/{dst}{ext}"}


@pytest.mark.parametrize("src, show, number", [
    ("Friends.S01E02.720p.mkv", "Friends", "S01E02"),
    ("friends s01 e02.mkv", "Friends", "S01E02"),
    ("Friends - 1x02 - The One.avi", "Friends", "S01E02"),
    ("Friends - Season 1 Episode 2.avi", "Friends", "S01E02"),
    ("Friends.S01E01E02.mkv", "Friends", "S01E01-E02"),
    ("Friends.S01E01-E03.mkv", "Friends", "S01E01-E03"),
    ("Friends.S01E01-720p.mkv", "Friends", "S01E01"),
    ("Sherlock.S00E01.Special.mkv", "Sherlock", "S00E01"),
    ("The.Office.US.S02E03.mkv", "The Office (US)", "S02E03"),
    ("Doctor.Who.2005.S01E01.mkv", "Doctor Who (2005)", "S01E01"),
    ("24.S01E05.mkv", "24", "S01E05"),
    ("Trailer Park Boys S01E02.mkv", "Trailer Park Boys", "S01E02"),
    # the folder gives the missing part
    ("Breaking Bad/Season 1/02 - Cat's in the Bag.mkv", "Breaking Bad", "S01E02"),
    ("Mirzapur/S01/Episode 3.mp4", "Mirzapur", "S01E03"),
    ("Serials/Friends Season 2/05.avi", "Friends", "S02E05"),
    ("Sherlock/Specials/01.mkv", "Sherlock", "S00E01"),
    ("Friends/S01E02.mkv", "Friends", "S01E02"),
    ("The.Mandalorian.S01E01.1080p.WEB-DL/abcd1234.mkv", "The Mandalorian", "S01E01"),
])
def test_episode_names(disk, src, show, number):
    disk.add(src)
    ext = src[src.rindex("."):]
    assert disk.scan() == {src: f"Shows/{show}/Season {number[1:3]}/{show} {number}{ext}"}


def test_one_show_with_different_spellings_gets_one_folder(disk):
    disk.add("Friends/Season 1/friends.s01e01.mkv")
    disk.add("friends.s01e02.mkv")
    disk.add("FRIENDS.S01E03.mkv")
    folders = {d.split("/")[1] for d in disk.scan().values()}
    assert len(folders) == 1


@pytest.mark.parametrize("name", [
    "IMG_1234.MOV", "VID_20210304_101010.mp4", "MVI_0042.AVI", "DSC_0001.mov", "PXL_20230101_101010123.mp4", "GOPR0123.MP4",
    "GH010123.MP4", "WhatsApp Video 2021-01-02 at 10.11.12.mp4", "VID-20200101-WA0001.mp4", "2019-05-04.mp4",
    "20190504_101112.mp4", "2019-05-04 party.mp4", "DCIM/clip.mp4", "00001.mts",
    "Home Videos/Kids 2010 1080p BluRay.mkv",
])
def test_home_videos_stay(disk, name):
    disk.add(name, mb=400)
    assert disk.scan() == {}
    assert disk.report()[name][:2] == ("left", "home_video")


def test_video_between_photos_is_a_home_video(disk):
    for n in range(4):
        disk.add(f"Goa/a{n}.jpg")
    disk.add("Goa/Beach (2019).mp4")
    disk.add("Goa/The.Matrix.1999.1080p.BluRay.x264.mkv")  # clearly a film, only saved in the wrong folder
    assert list(disk.scan()) == ["Goa/The.Matrix.1999.1080p.BluRay.x264.mkv"]
    assert disk.report()["Goa/Beach (2019).mp4"][:2] == ("left", "home_video")


def test_film_folder_with_artwork_is_not_a_photo_folder(disk):
    for n in ("poster", "fanart", "cover", "screenshot1"):
        disk.add(f"Heat (1995)/{n}.jpg")
    disk.add("Heat (1995)/Heat (1995).mp4")
    assert "Heat (1995)/Heat (1995).mp4" in disk.scan()


@pytest.mark.parametrize("name, mb", [
    ("Dance practice.mp4", 40), ("3 Idiots.avi", 700), ("Goa 2019.mp4", 700), ("Rahul Wedding 2015.mp4", 3000),
    ("Hollywood Movies/1917.mkv", 900), ("Hindi Movies/Sholay.mp4", 100), ("Naruto - 001.mkv", 400),
    ("The.Daily.Show.2021.03.04.mkv", 400), ("Friends/Season 1/Friends 102.avi", 400), ("S01E02.mkv", 400),
    ("Movie.S01E03E01.mkv", 400), ("Hindi Movies/Gangs Part 1.avi", 700), ("Heat.1995.1080p.BluRay-sample.mkv", 30),
    ("Heat.1995.1080p.BluRay/Sample/heat.1995.1080p.mkv", 30), ("Film/VIDEO_TS/VTS_01_1.VOB", 900),
    ("Shows/Lost/clip.mkv", 400),
])
def test_unsure_is_reported_and_not_moved(disk, name, mb):
    disk.add(name, mb=mb)
    assert disk.scan() == {}
    action, kind, reason = disk.report()[name]
    assert (action, kind) == ("unsure", "unsure") and reason


def test_film_without_year_needs_size_and_a_movie_folder(disk):
    disk.add("Hindi Movies/Sholay.mp4", mb=900)
    assert disk.scan() == {"Hindi Movies/Sholay.mp4": "Movies/Sholay/Sholay.mp4"}
