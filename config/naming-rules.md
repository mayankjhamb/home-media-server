# How to name your files for Jellyfin

Jellyfin finds posters and details from folder and file names. Use these patterns.
Do not use these characters in names: `< > : " / \ | ? *`

## Movies
One folder per movie, with the year. The file name starts with the folder name.

```
Movies\
  Inception (2010)\
    Inception (2010).mkv
  Dune (2021) [imdbid-tt1160419]\          <- optional ID if the match is wrong
    Dune (2021) [imdbid-tt1160419].mkv
```

## Several versions of one movie
Same folder. Each file = folder name + space, hyphen, space + label.

```
  Blade Runner (1982)\
    Blade Runner (1982) - 1080p.mkv
    Blade Runner (1982) - 2160p.mkv
    Blade Runner (1982) - Final Cut.mkv
```

## Movie split into parts
Add `-part1`, `-part2` (or `-cd1`, `-cd2`). Do not mix this with versions.

```
  The Long Film (1999)\
    The Long Film (1999)-part1.mkv
    The Long Film (1999)-part2.mkv
```

## Shows
Show folder, then season folders, then `SxxEyy` in each file name.

```
Shows\
  Dark (2017)\
    Season 00\                              <- specials
      Dark (2017) S00E01.mkv
    Season 01\
      Dark (2017) S01E01.mkv
      Dark (2017) S01E02-E03.mkv            <- one file with two episodes
    Season 02\
      Dark (2017) S02E01 Beginnings.mkv     <- episode title is optional
```

Use `Season 01`, not `S01` or `Season 1 Complete`.

## Subtitles (separate files)
Same folder and same name as the video, then language, then optional flag.

```
    Inception (2010).mkv
    Inception (2010).en.srt
    Inception (2010).hi.srt
    Inception (2010).en.forced.srt          <- only the foreign-language lines
    Inception (2010).en.sdh.srt             <- for hard of hearing
```

## Home videos and photos
Folders are shown as they are, so name them however you like. Dates first sort well.

```
Photos\
  2024\
    2024-03 Goa trip\
      IMG_0001.jpg
Home Videos\
  2023-12 Birthday\
    cake.mp4
```

Keep home videos out of the Movies and Shows folders.
