# Media organizer

This tool sorts films and TV shows on the hard disk into the folders Jellyfin needs:

```
D:\Movies\Inception (2010)\Inception (2010).mkv
D:\Shows\Breaking Bad\Season 01\Breaking Bad S01E02.mkv
```

What it promises:

- It never deletes a file and never overwrites a file.
- It only renames inside one drive. It never copies and deletes.
- Photos and home videos stay exactly where they are.
- `scan` moves nothing. You see the full plan first.
- Every move is written to a journal, so you can undo it.

This is not a backup. If this disk is your only copy, make a backup first.

## Install (once)

In PowerShell, in this folder:

```powershell
python -m pip install -r requirements.txt
```

The tool reads `..\config\settings.json`. Copy `settings.example.json` to that name and change the paths.
You can also give each path on the command line; see `python organize.py scan --help`.

## 1. Scan

```powershell
python organize.py scan
```

This writes a report to the journal folder. Open the `.html` file and read it. `scan` also prints the exact command for the next step.

## 2. Apply

Close Jellyfin and other programs that use the disk. First try it without moving anything:

```powershell
python organize.py apply "D:\_OrganizerJournal\plan-20260101-120000.json" --dry-run
```

Then run it for real. You must type `MOVE` to confirm:

```powershell
python organize.py apply "D:\_OrganizerJournal\plan-20260101-120000.json"
```

If a move in the report is wrong, leave it out with its number: `--skip 4,17`.

Before each move the tool checks the file again. If the file changed, or the new name is already used, that file is not moved.
Old folders stay on the disk, even when they are empty now.

## 3. Undo

```powershell
python organize.py status
python organize.py undo "D:\_OrganizerJournal\journal-20260101-121500.jsonl"
```

`status` shows the last journals. `undo` puts the files back. It also works if the PC was switched off in the middle of `apply`.
If you ran `apply` more than once, undo the newest journal first.

## Words in the report

| Word | Meaning |
|---|---|
| move | will be moved by `apply` |
| unsure | the tool does not know what it is. It is **not** moved. The reason is next to it |
| refused | cannot be moved safely, for example the new place is on another drive |
| duplicate | looks like a second copy of a file. It stays where it is |
| ok | already in the right place |
| left | photos, home videos and other files. They stay |

To fix an "unsure" film, give it a clear name with the year in brackets, like `Sholay (1975).mp4`, and scan again.
For an episode use `Show Name S01E02.mkv`.

If you want all unsure videos in one folder, use `python organize.py scan --move-unsure`. They then go to `reviewDir` when you run `apply`.

## Tests

```powershell
python -m pytest tests
```
