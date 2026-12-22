# Install guide

Do the steps in this order. GitHub tests the kit on Windows Server, but nobody has run it on a home Windows 11 PC yet, so run each script with `-WhatIf` first and read the output.

All commands are for an **Administrator** PowerShell (Start, type `PowerShell`, "Run as administrator"), inside the kit folder.
`-ExecutionPolicy Bypass` is needed because Windows blocks downloaded scripts by default.

Script messages start with `[STEP]`, `[ OK ]`, `[WARN]` or `[FAIL]`. Read every `[WARN]`.

## 0. Before you start

### Router: fix the PC's IP address

An IP address is the PC's number on your home network.
Reserve a fixed one, because TVs and phones remember the address. If it changes, they cannot find the server.

1. Connect the PC to the router, with a cable if possible.
2. Run `ipconfig` and note the "IPv4 Address".
3. Open the router's admin page. Look for "DHCP reservation" or "Address reservation" (the name differs by router).
4. Reserve that address for this PC.

Do not set up port forwarding. The server is for home only.

### Driver and kit

1. Install the latest NVIDIA driver (minimum 522.25). The graphics card needs it to convert video.
2. Download `home-media-server-<version>.zip` from the [Releases page](https://github.com/mayankjhamb/home-media-server/releases).
3. Unzip it into `C:\` on the SSD: right-click the zip, "Extract All", and type `C:\` as the place.
   The zip has its own folder `home-media-server`, so you get `C:\home-media-server`.
   Do not keep the kit on the media disk, because the organizer scans that disk.
   - Until the first release exists, "Code > Download ZIP" on the GitHub page works too. Unzip it into `C:\` in the same way.
     Its folder is named `home-media-server-main`: rename it to `home-media-server`.
   - Check: the file `C:\home-media-server\scripts\00-preflight.ps1` must exist.
     If you see `C:\home-media-server\home-media-server`, move the inner folder up.
4. Windows marks downloaded files as blocked. Unblock them in an Administrator PowerShell:
   ```powershell
   Get-ChildItem C:\home-media-server -Recurse | Unblock-File
   ```
5. Do not move the folder later. The scheduled tasks remember its path.

### Copy your photos first

The disk has your only copy of the photos and home videos. Copy them to a second disk before you run anything.
The kit is tested on GitHub's Windows machine with small made-up files only. It has never seen a real disk like yours, so do not let it be the first thing to touch your only copy.

### Lock the kit folder (if other people have accounts on this PC)

The weekly backup task runs with full system rights from this folder.
Other Windows accounts can normally edit files under `C:\`, so they could change the script. Skip this if you are the only user.

```powershell
icacls C:\home-media-server /inheritance:r /grant:r "*S-1-5-32-544:(OI)(CI)F" "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-545:(OI)(CI)RX"
```

After this, only administrators can change the kit; others can read it. To edit `settings.json` later, open the editor as Administrator.
This command has not been tested on a real PC. Check with `icacls C:\home-media-server` that Administrators and SYSTEM show `(F)`.

## 1. Fill settings.json

All scripts read their paths from this one file.

```powershell
Copy-Item .\config\settings.example.json .\config\settings.json
notepad .\config\settings.json
```

Write Windows paths with double backslashes, like `D:\\Movies`. This example assumes the media disk is `D:`.

| Field | What to put |
|---|---|
| `media.scanRoots` | Folders the organizer looks through. `["D:\\"]` = whole disk |
| `media.moviesDir` | Where sorted films go. Must be on the same drive as the unsorted files |
| `media.showsDir` | Where sorted shows go. Same drive; separate from `moviesDir` |
| `media.homeMediaDirs` | Your home video and photo folders, as they are now. Nothing in them is moved |
| `media.reviewDir` | Used only if you ask the organizer to collect "unsure" videos |
| `media.journalDir` | Scan reports and the undo journals |
| `jellyfin.url` | Keep `http://localhost:8096` on the server PC |
| `jellyfin.serverName` | Name shown on TVs and phones |
| `jellyfin.apiKey` | Keep `""`. Script 03 fills it. An API key is a password for scripts |
| `jellyfin.dataDir` | Jellyfin database and images. Must be on the SSD |
| `jellyfin.cacheDir` | Keep it as `<dataDir>\\cache`. No script tells Jellyfin to use another cache folder |
| `jellyfin.transcodeDir` | Temporary converted video. On the SSD. Use an empty folder only for this |
| `jellyfin.libraryNames` | Names of the three libraries (`movies`, `shows`, `homeMedia`) |
| `jellyfin.metadataLanguage` | Language for titles and descriptions, `en` |
| `jellyfin.metadataCountry` | Country for ratings and release details, `IN` |
| `backup.targetDir` | Where backups go. The default is on the SSD |
| `backup.keepLast` | How many backup files to keep |

**Warning:** Jellyfin deletes files inside the transcode and cache folders. Never point them at a folder with your own files.
The scripts stop if either one is a whole drive or contains your media, backup or data folders.

## 2. Check the PC

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\00-preflight.ps1
```

- Changes: nothing. It only reads.
- Expect: a table of `PASS`, `WARN`, `FAIL`, `INFO`. Fix every `FAIL`.
- "Network profile ... Public" is fixed in step 4. Windows treats a Public network as unsafe and blocks other devices.
- A Python warning is normal now. Step 3 installs it.

## 3. Install Jellyfin

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\01-install.ps1 -Version 12.4 -InstallPython -InstallImageMagick -WhatIf
powershell -ExecutionPolicy Bypass -File .\scripts\01-install.ps1 -Version 12.4 -InstallPython -InstallImageMagick
```

- Changes:
  - Installs Jellyfin with `winget` (Windows' built-in app installer).
  - Creates the data, cache and transcode folders.
  - If Jellyfin is a Windows service (a program which starts with Windows, without login): sets delayed automatic start, gives the service account write access to these folders, and points a new server to `dataDir`.
  - Installs Python (for the organizer) and ImageMagick (for HEIC photos).
- Expect: `[ OK ] Jellyfin 12.4... is running.`
- The silent install should create a service. GitHub's test confirms this on Windows Server. On a home Windows 11 PC it is not checked yet, so look for the Jellyfin service in `services.msc`. If you see "installed, but NOT as a Windows service", follow option A printed there.
- If it prints that Jellyfin keeps its data elsewhere, do option A printed there: change `dataDir`, `cacheDir`, `transcodeDir` to match.
- If it says the service may not be able to read a media folder, run it again with `-GrantMediaAccess`.
- Without `winget`, download the Windows installer and pass `-InstallerPath "C:\...\jellyfin_12.4_windows-x64.exe"`.

Undo:

1. Uninstall Jellyfin from Windows Settings > Apps. Check afterwards whether the data folder is still there, and delete it only if you do not need it.
2. Python and ImageMagick can be uninstalled from the same place.
3. If you used `-GrantMediaAccess`, remove the right for each folder (this is the NetworkService account, the default):
   ```powershell
   icacls "D:\Movies" /remove:g "*S-1-5-20"
   ```

## 4. Windows tuning

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\02-windows-tuning.ps1 -SetNetworkPrivate -WhatIf
powershell -ExecutionPolicy Bypass -File .\scripts\02-windows-tuning.ps1 -SetNetworkPrivate
```

Use `-SetNetworkPrivate` only on your own home network.

- Changes, on mains power:
  - No sleep and no hibernate, so the server is always reachable.
  - Hard disk never turns off, so playback starts without a spin-up wait.
  - USB selective suspend off, so a USB disk is not cut off. The screen timeout is not changed.
- Firewall: allows TCP 8096 (web and apps), UDP 7359 (apps find the server) and UDP 1900 (DLNA), only on a Private network and only from your local network.
- Sets the network to Private if it was Public.
- Expect: `[ OK ] Tuning finished.` If it warns about another Jellyfin firewall rule, remove any "Block" or "Public" rule it names.

Undo (power values, firewall rules, Defender exclusions; the network stays Private):

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\02-windows-tuning.ps1 -UndoAll
```

## 5. Sort the disk

Jellyfin finds posters from file and folder names, so films and shows need a [standard layout](../config/naming-rules.md).
The organizer only renames inside one drive. It never deletes or overwrites. Still, it is not a backup. **Copy important files to a second disk first.**

Open a new Administrator PowerShell, so that Python is found.

```powershell
cd C:\home-media-server\organizer
python -m pip install -r requirements.txt
```

If `python` is not found, use `py` in its place.

### First, one small folder

1. Move (do not copy, else you get duplicates) a few videos into a new folder `D:\OrganizerTest`.
2. Scan only that folder:
   ```powershell
   python organize.py scan --scan-root "D:\OrganizerTest"
   ```
3. Open the `.html` report printed at the end. Check each "move" row.
4. Try without moving, then move. It asks you to type `MOVE`.
   ```powershell
   python organize.py apply "D:\_OrganizerJournal\plan-YYYYMMDD-HHMMSS.json" --dry-run
   python organize.py apply "D:\_OrganizerJournal\plan-YYYYMMDD-HHMMSS.json"
   ```
5. To put them back, use the journal name it printed:
   ```powershell
   python organize.py undo "D:\_OrganizerJournal\journal-YYYYMMDD-HHMMSS.jsonl"
   ```

A very new file (under a minute old) is skipped, because it may still be copying.

### Then the whole disk

Run `python organize.py scan`, then the same `--dry-run` and real `apply`.

- Expect a long "unsure" list. Films without a year in the name are mostly left alone.
- Check the report for wrong guesses. Known ones:
  - A year which is part of the title: `Wonder Woman 1984.mkv` is read as the film "Wonder Woman" of 1984.
  - A home video named like a film: `Goa (2019).mp4` is treated as a film.
- Leave a wrong move out with its number: add `--skip 4,17` to `apply`.
- A loose `poster.jpg` or `fanart.jpg` stays in the old folder. Empty old folders also stay.
- Unsure files outside your library folders will not show in Jellyfin. Rename them (`Sholay (1975).mp4`, `Show Name S01E02.mkv`) and scan again.

More details: [organizer guide](../organizer/README.md). Then go back:

```powershell
cd ..
```

## 6. First-run wizard

Open `http://localhost:8096`. You should see the Jellyfin setup wizard. This confirms that the server is up.

Choose one way:

- **Let the script do it (simpler):** close the browser and go to step 7. The script makes the admin user.
- **Do it yourself:** choose a language, create the admin user, and finish. Skip adding libraries, because the script adds them. Leave other options as they are. In step 7 give the same admin name and password.

## 7. Configure Jellyfin

If the PC has just started, wait a minute first. While Jellyfin is still starting, this script and the healthcheck can show a false error.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\03-configure-jellyfin.ps1 -AdminUser admin -WhatIf
powershell -ExecutionPolicy Bypass -File .\scripts\03-configure-jellyfin.ps1 -AdminUser admin -RestartServer
```

`-RestartServer` is needed because the DLNA plugin starts only after a restart. DLNA is a simple standard by which a TV lists videos from a PC without any app.

- Changes:
  - Creates an API key and saves it in `settings.json`.
  - Creates the libraries Movies, Shows and Home Videos & Photos.
  - Turns on GPU transcoding. Transcoding means converting a video while playing, for a device which cannot play the original.
  - Sets trickplay (small preview pictures on the seek bar), and scheduled tasks at night.
  - Installs the DLNA plugin and uploads the theme (`theme\netflix.css`).
  - Starts a library scan.
- Expect: tables of old and new values, then `[ OK ] ... change(s) made.` A second run should say that nothing was changed.
- It reads before writing, and never deletes a library, user or media file.

Undo: there is no single undo command. Use the dashboard (your name menu > Dashboard):

| Change | Undo |
|---|---|
| Libraries | Dashboard > Libraries, remove. Media files stay |
| GPU transcoding | Dashboard > Playback > Transcoding, Hardware acceleration = None |
| Theme | Dashboard > Branding (under General in some versions), clear the custom CSS. Older CSS is saved as `scripts\.state\custom-css-*.css` |
| DLNA | Dashboard > Plugins, uninstall DLNA |
| Users | Dashboard > Users |
| API key | Dashboard > API Keys, delete `home-media-kit` |

The first scan and preview generation can take some hours for 1 TB. Previews are made at 02:00.
To start now: Dashboard > Scheduled Tasks > Generate Trickplay Images.

## 8. Family users

One user per person keeps each one's "continue watching" separate.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\03-configure-jellyfin.ps1 -AddUser Asha,Ravi
```

It asks a password for each. They get no admin rights.
Sign in on TVs and phones with these users, not with `admin`. An admin user can probably delete media files from the apps.
For a child, open Dashboard > Users > (user) and look for the parental rating setting.

## 9. iPhone photos

iPhones save photos as `.heic`, which Jellyfin 12.4 does not show.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\07-convert-heic.ps1 -WhatIf
powershell -ExecutionPolicy Bypass -File .\scripts\07-convert-heic.ps1
```

- Changes: makes a `.jpg` copy next to each photo in `homeMediaDirs`. Originals are never touched. An existing `.jpg` is not overwritten.
- Expect: a summary of converted, skipped and failed. Run it again after you copy new photos.
- Undo: delete only the copies it made. Run with `-WhatIf` as below, then remove `-WhatIf`.
  ```powershell
  Get-Content .\scripts\.state\heic-converted.txt -Encoding UTF8 | ForEach-Object { Remove-Item -LiteralPath $_ -WhatIf }
  ```

## 10. Warm cache

Run after the first scan is done. It asks for posters in advance, so the home screen opens fast.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\04-warm-cache.ps1 -Deep
powershell -ExecutionPolicy Bypass -File .\scripts\04-warm-cache.ps1 -Register
```

- Changes: fills Jellyfin's picture cache; `-Register` adds a task which runs 3 minutes after PC start and daily at 06:00.
- Expect: `... pictures ready`, and `Windows task created`.
- Undo: `-Unregister`.

## 11. Backup

A backup lets you get back users, watch history and settings if the database breaks.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\05-backup.ps1 -StopServer
powershell -ExecutionPolicy Bypass -File .\scripts\05-backup.ps1 -Register -StopServer
```

- Changes: the first command writes one zip now (Jellyfin stops for that time). The second adds a task for Sunday 04:00.
- Expect: `Backup written: ...zip`, and `Task created`.
- Undo: `-Unregister`, then delete the zip files.
- Restore steps are in the help at the top of `scripts\05-backup.ps1`.
- The zip has password hashes and API keys. Keep it private.
- **Your movies and photos are not backed up.** Copy them to a second disk; if the media disk dies, they are gone.

## 12. Check

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\06-healthcheck.ps1
```

It only reads. Expect `0 FAIL`. Next: [set up your devices](02-client-setup.md).

## Final checklist

- [ ] `06-healthcheck.ps1` shows no FAIL.
- [ ] Restart the PC, do not log in, and open `http://<pc-ip>:8096` from a phone after a few minutes. It loads.
- [ ] Play an MKV with HEVC video (a newer video format) in iPhone Safari. It plays. The healthcheck shows "Playing on ...", and the video is either copied or converted `on nvenc`.
- [ ] In the same player, choose a low quality like 720p. The healthcheck shows `on nvenc`, and Task Manager > Performance > GPU shows activity under "Video Encode".
- [ ] Play an MP4 with H.264 video (the common format). The healthcheck shows `DirectPlay` (file sent as it is).
- [ ] LG TV: the Jellyfin app connects. The server also appears in the TV's media server (DLNA) list.
- [ ] Android TV: the Jellyfin app connects and plays.
- [ ] The home screen opens quickly the second time.
- [ ] After previews are generated, the seek bar shows small pictures.

## First run on the real PC: do it in this order

What GitHub tests on real Windows, on every push to `main` and every pull request:

- The whole kit runs on GitHub's Windows Server 2025 machine, once with Windows PowerShell 5.1 and once with PowerShell 7.
- Each run has 40 steps. None fails: 37 pass, 2 report the missing graphics card as expected (`00-preflight` and `06-healthcheck`), and 1 is skipped (the install from an installer file, because `winget` has already installed Jellyfin).
- Jellyfin is installed with `winget` as a Windows service, and the DLNA plugin is active.
- The organizer's tests pass on Windows and on Linux.

What is **not** tested:

- Windows 11 itself. GitHub uses Windows Server.
- The graphics card: NVENC and tone mapping. The GitHub machine has no graphics card.
- Real TVs and phones.
- Restart without login.
- Install from an installer file, without `winget`.
- A real, messy disk.

More about the test: [tests/e2e/README.md](../tests/e2e/README.md).

So a green test is a good sign, but your PC is still the first of its kind. Run every script with `-WhatIf` first, and go step by step the first time.

1. Copy the photos to a second disk. Check that `jellyfin.transcodeDir` is a new, empty folder on the SSD. Jellyfin deletes everything inside its transcode folder.
2. Run `00-preflight.ps1`, then `01-install.ps1 -WhatIf`, in Windows PowerShell.
3. After `01-install.ps1`: open `services.msc` and look for the Jellyfin service. Restart the PC and check that `http://localhost:8096` still opens.
4. After `02-windows-tuning.ps1`: open Jellyfin from a phone. Try `-UndoAll` once, then run the script again.
5. Organizer on one small folder: `scan`, `apply --dry-run`, `apply`, then `undo`. Only then do the whole disk.
6. Run `03-configure-jellyfin.ps1` twice. The second run must say everything was already ok. Then open Dashboard > Scheduled Tasks and Dashboard > Libraries and check they look right.
7. Run `07-convert-heic.ps1` on a folder with a few HEIC photos. Check the rotation and dates of the new `.jpg` files.
8. Run the backup task once by hand from Task Scheduler. Jellyfin must come back, and the zip must open and contain `data\jellyfin.db`.
9. Restart without logging in. The server should answer from a phone after a few minutes.

If a step fails, stop and note the full output of the script.
