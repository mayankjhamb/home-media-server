"""Decide what each file is. Works on names, sizes and folder context only.

Guiding rule: a wrong move annoys the family, an "unsure" costs one look at the
report. So whenever the evidence is thin, the answer is "unsure".
"""
from __future__ import annotations

import datetime
import re
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path

from guessit import guessit

from scanner import (PHOTO_EXTS, SIDECAR_EXTS, FileInfo, Settings, is_inside, path_key)

MOVIE, EPISODE, HOME_VIDEO, PHOTO = "movie", "episode", "home_video", "photo"
SIDECAR, OTHER, UNSURE = "sidecar", "other", "unsure"

# Edges of a word in a file name. Not \b, because "_" must count as a separator.
B, E = r"(?<![^\W_])", r"(?![^\W_])"


def _rx(pattern: str) -> re.Pattern:
    return re.compile(pattern, re.IGNORECASE)


# --- Names given by cameras, phones and chat apps ---------------------------
CAMERA_RE = _rx(
    r"^(?:"
    r"(?:IMG|VID|MOV|MVI|DSC|DSCN|DSCF|PXL|GOPR|DJI|SAM|CIMG|PANO|WP|HPIM|KIMG|VIDEO|MAH|CLIP|TRIM)[-_ .]?\d{3,}"
    r"|G[HXPL]\d{6}"                      # GoPro chapters: GH010123
    r"|P\d{7}$|\d{3}_\d{4}$"              # Panasonic P1010123, Kodak 100_1234
    r"|(?:IMG|VID|PXL|VIDEO)[-_ ]?\d{4}-\d{2}"
    r"|WhatsApp (?:Video|Image)|VID-\d{8}-WA"
    r"|Screen[-_ ]?Record(?:ing|er)?|RPReplay|Screencast"
    r"|FB_(?:IMG|VID)|received_\d+|Snapchat-|InShot_|lv_\d_|telegram-cloud|signal-\d{4}"
    r")")
_YMD = r"(?:19|20)\d{2}[-_. ]?(?:0[1-9]|1[0-2])[-_. ]?(?:0[1-9]|[12]\d|3[01])"
_DMY = r"(?:0[1-9]|[12]\d|3[01])[-_. ](?:0[1-9]|1[0-2])[-_. ](?:19|20)\d{2}"
DATE_START_RE = _rx(rf"^(?:{_YMD}|{_DMY})(?!\d)")
DATE_START_TIME_RE = _rx(rf"^{_YMD}[-_. T]?\d{{4,6}}")
FULL_DATE_RE = _rx(rf"(?<!\d)(?:{_YMD}|{_DMY})(?!\d)")
CAMERA_FOLDER_RE = _rx(r"^(?:DCIM|Camera(?: Roll)?|WhatsApp.*|\d{3}(?:APPLE|CANON|NIKON|MSDCF|_PANA|MEDIA|GOPRO|ANDRO).*"
                       r"|(?:home|family) (?:videos?|movies?))$")
CAMERA_EXTS = {".3gp", ".3g2", ".mts"}
ARTWORK_RE = _rx(r"(?:poster|cover|folder|fanart|backdrop|banner|landscape|logo|clearart|thumb|disc|screen(?:shot)?s?|www\.|yts|rarbg)")
HOME_WORDS_RE = _rx(rf"{B}(?:wedding|marriage|shaadi|sangeet|mehe?ndi|haldi|engagement|reception|birthday|b'?day"
                    rf"|anniversary|trip|vacation|picnic|honeymoon|graduation|farewell|annual day|sports day"
                    rf"|baby shower|naming ceremony|housewarming|puja|pooja){E}")

# --- Release tags -----------------------------------------------------------
# STRONG: words no family gives to its own videos.
STRONG_TAG_RE = _rx(
    rf"{B}(?:blu-?ray|b[dr]-?rip|web-?dl|web-?rip|hd-?rip|hdtv(?:rip)?|hd-?tc|hd-?ts|hd-?cam|cam-?rip|dvd-?(?:rip|scr|5|9)|tv-?rip"
    rf"|pre-?dvd(?:rip)?|x\.?26[45]|h\.?26[45]|hevc|xvid|divx|remux|10bit|8bit|yify|yts|rarbg|psa|eztv|ettv|axxo|ddp?5\.1|dts(?:-hd)?|ac3"
    rf"|esubs?|dual[ ._-]?audio|amzn|dsnp|nf[ ._]web|hdr10|untouched|proper|repack){E}")
RESOLUTION_RE = _rx(rf"{B}(?:2160p|1440p|1080[pi]|720p|576p|540p|480p|360p|4k|uhd|fhd){E}")
EDITION_TAIL_RE = _rx(
    r"[ ._\-(\[]+(?:the[ ._])?(?:extended(?:[ ._](?:edition|cut|version))?|unrated(?:[ ._](?:edition|cut|version))?|uncut|remastered|theatrical(?:[ ._](?:edition|cut))?"
    r"|director'?s[ ._]cut|special[ ._]edition|final[ ._]cut|ultimate[ ._]edition|imax|proper|3d)[\])]?$")
LANGUAGE_TAIL_RE = _rx(r"[ ._\-(\[]+(?:hindi|tamil|telugu|malayalam|kannada|bengali|punjabi|marathi|gujarati|english|eng|hin|dubbed|full movie)[\])]?$")
EXTRA_RE = _rx(rf"{B}(?:sample|trailers?|teaser|extras?|featurettes?|behind[ ._-]the[ ._-]scenes|deleted[ ._-]scenes?|bonus|making[ ._-]of|interviews?|bloopers|promo){E}")
EXTRA_FOLDERS = {"sample", "samples", "trailer", "trailers", "extra", "extras", "featurettes", "behind the scenes",
                 "deleted scenes", "interviews", "scenes", "shorts", "clips", "other", "bonus", "backdrops"}
DISC_FOLDERS = {"video_ts", "audio_ts", "bdmv", "stream", "avchd", "certificate"}

# --- Episodes ---------------------------------------------------------------
EPISODE_RES = [
    # S01E02, s01.e02, S01 E02, S01E01E02, S01E01-E03, S01E01-02
    _rx(rf"{B}S(?P<s>\d{{1,2}})[ ._-]*EP?[ ._-]?(?P<e>\d{{1,3}})(?P<more>(?:[ ._]?-?[ ._]?EP?\d{{1,3}})+|-\d{{2}}{E})?{E}"),
    # 1x02, 1x01-02 (not 1920x1080)
    _rx(rf"{B}(?P<s>\d{{1,2}})x(?P<e>\d{{2,3}})(?P<more>(?:-?x|-)\d{{2,3}})?{E}"),
    # Season 1 Episode 2
    _rx(rf"{B}season[ ._-]*(?P<s>\d{{1,2}})[ ._,-]*(?:episode|ep|e)[ ._-]*(?P<e>\d{{1,3}})(?P<more>)?{E}"),
]
_SEASON = r"(?:(?:season|series|staffel|saison)[ ._-]*(?P<n>\d{1,2})|S(?P<n2>\d{1,2}))"
SEASON_FOLDER_RE = _rx(rf"^{_SEASON}{E}(?![ ._]?-[ ._]?S?\d)")            # Season 1, S01 1080p
# No "series" here: "Lecture Series 1" is not a TV show.
SHOW_SEASON_FOLDER_RE = _rx(rf"^(?P<show>.+?)[ ._\-(\[]+{_SEASON.replace('|series', '')}{E}(?![ ._]?-[ ._]?S?\d)")  # Friends Season 1
SPECIALS_RE = _rx(r"^(?:specials?|season[ ._-]*0+)$")
EXPLICIT_EP_RE = _rx(rf"{B}(?:episode|ep|e)[ ._-]*(\d{{1,3}}){E}")
LEADING_NUM_RE = re.compile(r"^\W*(\d{1,3})(?=$|[ ._\-)\]])")
TRAILING_NUM_RE = re.compile(r"(?:^|[ ._\-(\[])(\d{1,3})[)\]]?$")

# --- Movies -----------------------------------------------------------------
# A 4-digit year that is not part of a longer number, a resolution or a full date.
YEAR_RE = re.compile(r"(?<!\d)(?<!\d[xX])((?:19|20)\d{2})(?![\dpPxX])(?![-_.]\d{2}[-_.]\d{2}(?!\d))")
CD_RE = _rx(rf"{B}(?:cd|dis[ck]|dvd)[ ._-]*([1-9]){E}")
PART_RE = _rx(rf"{B}(?:part|pt)[ ._-]*([1-9]){E}")
ANY_PART_RE = _rx(rf"{B}(?:part|pt|vol|volume|chapter)[ ._-]*(?:\d+|i{{1,3}}|iv|v|one|two|three){E}")
MOVIE_FOLDER_RE = _rx(r"\b(?:movies?|films?|bollywood|hollywood|tollywood|kollywood|cinema)\b")
NOT_MOVIE_FOLDER_RE = _rx(r"\b(?:home|family|our|my|maker|short films?)\b")

GENERIC_FOLDERS = {
    "download", "downloads", "movie", "movies", "film", "films", "video", "videos", "tv", "tv show", "tv shows", "show", "shows",
    "series", "tv series", "web series", "webseries", "serial", "serials", "torrent", "torrents", "complete", "completed", "misc",
    "new", "new folder", "old", "backup", "data", "media", "desktop", "documents", "my videos", "kids", "cartoon", "cartoons", "anime",
    "hindi", "english", "tamil", "telugu", "bollywood", "hollywood", "stuff", "temp", "entertainment", "to watch", "watched",
    "hindi movies", "english movies", "hdd", "usb", "users", "public", "unsorted", "other", "others",
}


@dataclass
class Item:
    """One file with the decision about it. The planner fills in action and dst."""
    info: FileInfo
    category: str
    reason: str = ""
    title: str = ""
    year: int | None = None
    season: int | None = None
    episode: tuple[int, int] | None = None  # first, last
    part: int | None = None
    labels: dict = field(default_factory=dict)  # resolution, edition, source, codec
    in_place: bool = False     # already named and placed correctly
    reviewable: bool = True    # may --move-unsure put it into reviewDir?
    action: str = ""           # move / ok / left / unsure / duplicate / refused
    dst: Path | None = None
    move_id: int | None = None

    @property
    def path(self) -> Path:
        return self.info.path


def title_key(text: str) -> str:
    """'Spider-Man' == 'spider man'. Only punctuation is dropped: Hindi vowel
    signs are not letters for Python's isalnum(), dropping them would merge
    different titles."""
    text = unicodedata.normalize("NFC", text).casefold().replace("&", "and")
    return "".join(c for c in text if unicodedata.category(c)[0] not in "PSZC")


def is_generic(folder_name: str) -> bool:
    name = re.sub(r"\s*\(\d+\)$", "", folder_name.strip().lower())  # New Folder (2)
    return name in GENERIC_FOLDERS or re.fullmatch(r"new folder.*|[a-z]:?\\?|\W*", name) is not None


def clean(text: str) -> str:
    """Turn 'The.Dark_Knight.-.' into 'The Dark Knight'."""
    text = unicodedata.normalize("NFC", text)
    text = re.sub(r"^\s*(?:\[[^\]]*\]|\{[^}]*\})[ ._-]*(?=\S)", "", text)  # [ReleaseGroup] at the start
    text = re.sub(r"^\s*(?:www\.)?[\w-]+\.(?:com|org|net|mx|in|to|lol|vip|info|site|xyz|cc|ws)[ ._]*[-–][ ._]*", "", text, flags=re.I)
    text = re.sub(r"^\s*www\.[\w-]+\.\w+[ ._-]+", "", text, flags=re.I)
    text = text.replace("_", " ")
    if " " not in text.strip():
        # Dots are used as spaces, except inside initials: S.H.I.E.L.D
        text = re.sub(r"(?<![^\W_])((?:[^\W\d_]\.){2,}[^\W\d_]?)(?![^\W_])",
                      lambda m: m.group(1).replace(".", "\0") + " ", text)
        text = text.replace(".", " ").replace("\0", ".")
        text = re.sub(r"(?<=\w)-(?=\s)|(?<=\s)-(?=\w)", " - ", text)
    text = re.sub(r"\(\s*\)|\[\s*\]", " ", text)
    text = re.sub(r"\s+", " ", text)
    text = re.sub(r"^[\s\-–,.)\]]+|[\s\-–,(\[{]+$", "", text)
    if not re.search(r"\b\w\.$", text):  # keep the last dot of "E.T."
        text = text.rstrip(" .")
    if text.islower():
        text = re.sub(r"(^|\s)(\w)", lambda m: m.group(1) + m.group(2).upper(), text)
    return text


def find_year(stem: str) -> tuple[int, int, int, bool] | None:
    """(year, start, end, in_brackets). '2012.2009.mkv' -> 2009; '1917.mkv' -> None."""
    newest = datetime.date.today().year + 1
    found = [m for m in YEAR_RE.finditer(stem) if int(m.group(1)) <= newest]
    in_brackets = [m for m in found if stem[m.start() - 1:m.start()] in ("(", "[", "{")]
    if in_brackets:
        m = in_brackets[-1]
        return int(m.group(1)), m.start() - 1, m.end() + 1, True
    # A bare year at the very start is more likely the title itself (1917, 2012).
    found = [m for m in found if stem[:m.start()].strip(" ._-")]
    if found:
        m = found[-1]
        return int(m.group(1)), m.start(), m.end(), False
    return None


def tail_strip(text: str, pattern: re.Pattern) -> str:
    while True:
        shorter = pattern.sub("", text.rstrip(" ._-"))
        # "The Final Cut" is a real film: never strip a title down to nothing.
        if shorter == text.rstrip(" ._-") or title_key(shorter) in ("", "the", "a"):
            return text
        text = shorter


def movie_title(stem: str) -> tuple[str, int | None, bool, str]:
    """(title, year, year_in_brackets, rest of the name after the title).

    guessit cuts titles like 'Kill Bill Vol. 1' or 'Deathly Hallows Part 1', which
    would merge different films. The text before the year is more reliable.
    """
    year = find_year(stem)
    cuts = [m.start() for rx in (STRONG_TAG_RE, RESOLUTION_RE, CD_RE) if (m := rx.search(stem)) and m.start() > 0]
    if year and year[1] == 0:  # "(2010) Inception.mkv"
        end = min(cuts, default=len(stem))
        return clean(stem[year[2]:end]), year[0], True, stem[end:]
    end = min(cuts + ([year[1]] if year else []), default=len(stem))
    text = stem[:end]
    if year:
        text = re.sub(r"^\d{1,2}(?:\s*-|[.)])\s+(?=\S)", "", text)  # "01 - Iron Man (2008)"
    elif cuts:
        text = tail_strip(text, LANGUAGE_TAIL_RE)
    text = tail_strip(text, EDITION_TAIL_RE)
    return clean(text), (year[0] if year else None), bool(year and year[3]), stem[end:]


def find_episode(stem: str):
    """(season, (first, last), start position) or None. (first, last) is None if odd."""
    for rx in EPISODE_RES:
        m = rx.search(stem)
        if not m:
            continue
        first = int(m.group("e"))
        more = m.group("more") or ""
        numbers = [first] + [int(n) for n in re.findall(r"\d+", more)]
        last = numbers[-1]
        ordered = numbers == sorted(set(numbers))
        no_gap = "-" in more or last - first == len(numbers) - 1
        return int(m.group("s")), ((first, last) if ordered and no_gap else None), m.start()
    return None


def season_folder(name: str) -> tuple[int, str] | None:
    """'Season 1' -> (1, ''); 'Friends Season 1' -> (1, 'Friends')."""
    if SPECIALS_RE.match(name):
        return 0, ""
    if find_episode(name):
        return None  # a folder for one episode, not for a season
    if m := SEASON_FOLDER_RE.match(name):
        return int(m.group("n") or m.group("n2")), ""
    if m := SHOW_SEASON_FOLDER_RE.match(name):
        return int(m.group("n") or m.group("n2")), show_name(m.group("show"))
    return None


def show_name(text: str) -> str:
    """Clean a show title; keep year/country because they tell remakes apart."""
    year = find_year(text)
    if year and year[1] > 0:
        base, extra = text[:year[1]], str(year[0])
    elif m := re.search(r"[ ._(]+(US|UK|AU)[ ._)]*$", text):  # capitals only: "Us" can be a word
        base, extra = text[:m.start()], m.group(1)
    else:
        base, extra = text, ""
    name = clean(base)
    return f"{name} ({extra})" if name and extra else name


class Classifier:
    def __init__(self, settings: Settings, folders: dict[Path, list[FileInfo]]):
        self.s = settings
        self.folders = folders
        self.roots = {path_key(r) for r in settings.scan_roots}
        self.roots |= {path_key(settings.movies_dir), path_key(settings.shows_dir)}

    def classify(self, f: FileInfo) -> Item:
        at_home = any(is_inside(f.path, d) for d in self.s.home_media_dirs)
        if f.ext in PHOTO_EXTS:
            return Item(f, PHOTO, "" if at_home else "photo outside homeMediaDirs, Jellyfin will not show it")
        if f.ext in SIDECAR_EXTS:
            return Item(f, SIDECAR)
        if not f.is_video:
            return Item(f, OTHER, "not a media file")
        if at_home:
            return Item(f, HOME_VIDEO, "in a home media folder")
        return self._video(f)

    # -- folder helpers --
    def _parents(self, f: FileInfo) -> list[Path]:
        """Folders between the file and its scan root / moviesDir / showsDir."""
        result = []
        for p in f.path.parents:
            if path_key(p) in self.roots:
                break
            result.append(p)
        return result

    def _videos_in(self, folder: Path) -> list[FileInfo]:
        return [v for v in self.folders.get(folder, []) if v.is_video and not EXTRA_RE.search(v.path.stem)]

    def _mostly_photos(self, folder: Path) -> bool:
        files = self.folders.get(folder, [])
        videos = [v for v in files if v.is_video]
        stems = {path_key(v.path.stem) for v in videos}
        # A film folder often has a poster and some fan art. That is not a photo album.
        photos = [p for p in files if p.ext in PHOTO_EXTS
                  and not ARTWORK_RE.search(p.path.stem) and path_key(p.path.stem) not in stems]
        return len(photos) >= 3 and len(photos) > len(videos)

    # -- the decision --
    def _video(self, f: FileInfo) -> Item:
        stem = unicodedata.normalize("NFC", f.path.stem)
        parents = self._parents(f)
        folder_names = [p.name for p in parents]
        episode = find_episode(stem)
        strong = bool(STRONG_TAG_RE.search(stem))

        if any(n.lower() in DISC_FOLDERS for n in folder_names) or f.ext == ".vob":
            return Item(f, UNSURE, "part of a DVD/Blu-ray/camcorder disc folder; such a folder must stay together", reviewable=False)

        if not episode and not strong:
            if (CAMERA_RE.match(stem) or DATE_START_RE.match(stem) or DATE_START_TIME_RE.match(stem)
                    or re.fullmatch(r"\d{6,}", stem) or f.ext in CAMERA_EXTS):
                return Item(f, HOME_VIDEO, "camera, phone or date-only file name")
            if any(CAMERA_FOLDER_RE.match(n) for n in folder_names):
                return Item(f, HOME_VIDEO, "in a camera or phone folder")
        # A full release name in a photo folder (e.g. everything loose in D:\) is still a film.
        year = find_year(stem)
        clear_name = episode or (year and (strong or (year[3] and f.ext == ".mkv")))
        if not clear_name and self._mostly_photos(f.path.parent):
            return Item(f, HOME_VIDEO, "in a folder that is mostly photos")

        extra = self._extra(f, stem, parents, episode)
        if extra:
            return extra
        item = self._episode(f, stem, parents, episode)
        if item is None:
            item = self._movie(f, stem, parents)
        if item.category in (MOVIE, EPISODE):
            item.labels = self._labels(stem, parents)
        return item

    def _extra(self, f, stem, parents, episode) -> Item | None:
        in_extra_folder = bool(parents) and parents[0].name.lower() in EXTRA_FOLDERS
        # Only look after the title, so "The Interview (2014)" stays a film.
        rest = stem if not (episode or find_year(stem)) else (stem[episode[2]:] if episode else movie_title(stem)[3])
        # An episode may be called "The Interview"; only "sample" is certain there.
        word = re.search(rf"{B}sample{E}", rest, re.I) if episode else EXTRA_RE.search(rest)
        if not in_extra_folder and not word and not re.match(r"sample[ ._-]", stem, re.I):
            return None
        for base in (self.s.movies_dir, self.s.shows_dir):
            if is_inside(f.path, base) and parents and re.search(r" \(\d{4}\)$", parents[-1].name):
                return Item(f, OTHER, "extra of a film/show that is already in place", in_place=True)
        return Item(f, UNSURE, "sample, trailer or extra, not the film itself")

    def _labels(self, stem, parents) -> dict:
        try:
            g = guessit(stem)
        except Exception:  # guessit can fail on strange names; labels are only a nicety
            return {}

        def text(key):
            value = g.get(key)
            return " ".join(str(v) for v in value) if isinstance(value, list) else str(value or "")

        res = text("screen_size") or ("2160p" if re.search(rf"{B}(?:4k|uhd){E}", stem, re.I) else "")
        # Only trust an edition that is really written out: guessit reads "Dil Se" as "Special Edition".
        edition = text("edition") if re.search(r"extended|unrated|uncut|remaster|theatrical|director|special|final|ultimate|imax", stem, re.I) else ""
        source = text("source")
        if source and re.search(r"rip", stem, re.I):
            source += " Rip"
        return {"resolution": res, "edition": edition, "source": source, "codec": text("video_codec").replace("H.", "H")}

    # -- episodes --
    def _folder_show(self, parents) -> tuple[str, int | None]:
        """(show name, season) from the parent folders."""
        season = None
        for p in parents:
            if sf := season_folder(p.name):
                season = sf[0] if season is None else season
                if sf[1]:
                    return ("" if is_generic(sf[1]) else sf[1]), season
                continue
            if is_generic(p.name):
                return "", season
            name = re.split(rf"[ ._\-(\[]+(?:complete|seasons?|S\d{{1,2}}){E}", p.name, maxsplit=1, flags=re.I)[0]
            cuts = [m.start() for rx in (STRONG_TAG_RE, RESOLUTION_RE) if (m := rx.search(name)) and m.start() > 0]
            return show_name(name[:min(cuts, default=len(name))]), season
        return "", season

    def _episode(self, f, stem, parents, found) -> Item | None:
        in_shows = is_inside(f.path, self.s.shows_dir)
        folder_show, folder_season = self._folder_show(parents)
        show = ""

        if not found and parents and len(self._videos_in(parents[0])) == 1 and not season_folder(parents[0].name):
            # "Show.S01E02.720p/abc123.mkv": the folder has the real name.
            if found := find_episode(parents[0].name):
                stem = parents[0].name
                folder_show, folder_season = self._folder_show(parents[1:])
        if found:
            season, numbers, start = found
            if numbers is None:
                return Item(f, UNSURE, "strange episode numbers in the name")
            show = show_name(stem[:start])
            fkey, skey = title_key(folder_show), title_key(show)
            # The folder name usually has better spelling and capitals, and it may
            # carry the year ("Doctor Who (2005)"). Use it when it is the same show.
            same = fkey and re.fullmatch(re.escape(skey) + r"(?:\d{4}|us|uk|au)?", fkey)
            in_season_folder = folder_season is not None
            if same or not show or (in_season_folder and folder_show and len(skey) < 4):
                show = folder_show
        elif folder_season is not None:
            # "Breaking Bad/Season 1/02 - Cat's in the Bag.mkv"
            season = folder_season
            number, problem = self._weak_number(stem, season)
            if problem:
                return Item(f, UNSURE, problem)
            numbers = (number, number)
            show = folder_show
        elif in_shows:
            return Item(f, UNSURE, "in the shows folder, but no season and episode number found")
        else:
            return None
        if not title_key(show):
            return Item(f, UNSURE, "episode number found, but the show name is unknown")
        item = Item(f, EPISODE, title=show, season=season, episode=numbers)
        item.in_place = self._episode_in_place(f, season)
        return item

    @staticmethod
    def _weak_number(stem, season) -> tuple[int, str]:
        """Episode number from a name that only makes sense inside a season folder."""
        cuts = [m.start() for rx in (STRONG_TAG_RE, RESOLUTION_RE) if (m := rx.search(stem)) and m.start() > 0]
        text = stem[:min(cuts, default=len(stem))].strip(" ._-([")
        if explicit := EXPLICIT_EP_RE.search(text):
            number = int(explicit.group(1))
        else:
            found = {int(m.group(1)) for rx in (LEADING_NUM_RE, TRAILING_NUM_RE) if (m := rx.search(text))}
            if not found:
                return 0, "in a season folder, but no episode number found"
            if len(found) > 1:
                return 0, "two different numbers in the name, not clear which one is the episode"
            number = found.pop()
        if number >= 100 and number // 100 == season:
            return 0, f"'{number}' can be episode {number} or season {season} episode {number % 100}"
        return number, ""

    def _episode_in_place(self, f, season) -> bool:
        """showsDir/Show/Season N/anything with SxxEyy: Jellyfin reads this well."""
        if not is_inside(f.path, self.s.shows_dir):
            return False
        rel = f.path.parts[len(self.s.shows_dir.parts):]
        if len(rel) != 3 or not find_episode(rel[2]):
            return False
        sf = season_folder(rel[1])
        return bool(sf and sf[0] == season and not sf[1] and re.match(r"season|specials?$", rel[1], re.I)
                    and not STRONG_TAG_RE.search(rel[0]) and not RESOLUTION_RE.search(rel[0]))

    # -- movies --
    def _movie_in_place(self, f) -> bool:
        """moviesDir/Title (Year)/Title (Year)[ - something].ext"""
        if not is_inside(f.path, self.s.movies_dir):
            return False
        rel = f.path.parts[len(self.s.movies_dir.parts):]
        if len(rel) != 2 or STRONG_TAG_RE.search(rel[0]) or RESOLUTION_RE.search(rel[0]):
            return False
        folder, stem = path_key(rel[0]), path_key(f.path.stem)
        return stem == folder or stem.startswith(folder + " - ")

    def _movie(self, f, stem, parents) -> Item:
        title, year, brackets, rest = movie_title(stem)
        if self._movie_in_place(f):
            title, year, *_ = movie_title(f.path.parent.name)
            return Item(f, MOVIE, title=title, year=year, in_place=True)

        name = stem
        part = CD_RE.search(stem) or PART_RE.search(rest)
        part = int(part.group(1)) if part else None
        folder = parents[0] if parents else None
        if folder and part is None and (m := re.fullmatch(r"(?:cd|dis[ck])[ ._-]*([1-9])", folder.name, re.I)):
            part = int(m.group(1))
            folder = parents[1] if len(parents) > 1 else None
        in_movie_folder = is_inside(f.path, self.s.movies_dir) or any(
            MOVIE_FOLDER_RE.search(p.name) and not NOT_MOVIE_FOLDER_RE.search(p.name) for p in parents)

        if not brackets and folder and not is_generic(folder.name):
            # "Inception (2010)/inception.mkv": take the year from the film's own folder.
            videos = self._videos_in(f.path.parent)
            only_film = len(videos) == 1 or all(CD_RE.search(v.path.stem) for v in videos)
            f_title, f_year, f_brackets, _ = movie_title(folder.name)
            ours, theirs = title_key(title), title_key(f_title)
            related = bool(ours) and (theirs.startswith(ours) or ours.startswith(theirs))
            has_tags = STRONG_TAG_RE.search(folder.name) or RESOLUTION_RE.search(folder.name)
            if year:
                # "Heat (1995)/heat.1995.avi": the folder confirms the year.
                brackets = related and f_year == year and f_brackets
            elif f_year and theirs and only_film and (related or has_tags or in_movie_folder):
                title, year, brackets, name = f_title, f_year, f_brackets, f"{folder.name} {stem}"

        strong = bool(STRONG_TAG_RE.search(name))
        tagged = strong or bool(RESOLUTION_RE.search(name))
        letters = sum(unicodedata.category(c)[0] == "L" for c in title)

        def unsure(reason):
            return Item(f, UNSURE, reason)

        if not title_key(title):
            return unsure("no title in the name")
        if HOME_WORDS_RE.search(name) and not strong and not in_movie_folder:
            return unsure("may be a home video (wedding, birthday, trip...)")
        if FULL_DATE_RE.search(stem) and not year:
            return unsure("has a full date: a daily TV show or a home video")
        if year:
            # "Goa 2019.mp4" can be a film or a holiday. Ask for one more sign.
            if not (brackets or tagged or in_movie_folder or f.ext == ".mkv"):
                return unsure("only a name and a year; could be a film or a home video")
            return Item(f, MOVIE, title=title, year=year, part=part)

        # From here on: no year.
        if re.match(r"(?:19|20)\d{2}[ ._]*-", stem):
            return unsure("name starts with a year, not clear if it belongs to the title")
        if re.search(rf"{B}(?:episode|ep|e)[ ._-]*\d{{1,4}}{E}|[ ._]-[ ._]\d{{1,4}}(?:[ ._\[(]|$)", stem, re.I):
            return unsure("looks like an episode, but the season number is missing")
        if f.size < self.s.min_movie_mb * 1024 * 1024:
            return unsure(f"no year in the name and smaller than {self.s.min_movie_mb:g} MB")
        if letters < 2:
            return unsure("no year in the name and a very short or odd title")
        if ANY_PART_RE.search(stem):
            return unsure("no year, and 'part/vol' can mean a sequel or one half of the same film")
        if not (strong or in_movie_folder):
            return unsure("no year in the name and nothing else shows that it is a film")
        return Item(f, MOVIE, "no year in the name, Jellyfin may pick the wrong film", title=title, part=part)
