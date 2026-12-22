# Home media server setup kit

[![Windows end-to-end](https://github.com/mayankjhamb/home-media-server/actions/workflows/windows-e2e.yml/badge.svg?branch=main)](https://github.com/mayankjhamb/home-media-server/actions/workflows/windows-e2e.yml)
[![License: MIT](https://img.shields.io/github/license/mayankjhamb/home-media-server)](LICENSE)

Scripts and guides that turn a spare Windows 11 PC into a Jellyfin 12.4 media server for your home Wi-Fi.
Jellyfin is a free server program which shows your movies, shows and photos on TVs and phones.
It works only inside your home network. Nothing is opened to the internet.

## Tested and not tested

**The kit is tested on real Windows by GitHub, but not yet on a home Windows 11 PC.**

Tested on every push to `main` and every pull request, by the "Windows end-to-end" workflow:

- The whole kit runs on GitHub's Windows Server 2025 machine: install, tuning, organizer, Jellyfin set-up, HEIC photos, warm cache, backup and healthcheck.
- It runs twice, once with Windows PowerShell 5.1 and once with PowerShell 7.
- Each run has 40 steps. None fails: 37 pass, 2 report the missing graphics card as expected (`00-preflight` and `06-healthcheck`), and 1 is skipped (the install from an installer file, because `winget` has already installed Jellyfin).
- Jellyfin is installed with `winget` and runs as a Windows service. The DLNA plugin is active.
- The organizer's tests pass on Windows and on Linux.

Not tested:

- **Windows 11 itself.** GitHub uses Windows Server. Power settings and `winget` can behave differently on a home PC.
- **The graphics card.** The GitHub machine has none, so NVENC and tone mapping are not tested.
- **Real TVs and phones.** Nobody plays anything on a real device.
- **Restart without login.**
- **Install from an installer file, without `winget`.**
- **A real, messy disk.** The test makes its own small files. It never sees names like yours.

Details: [tests/e2e/README.md](tests/e2e/README.md).

So run every script with `-WhatIf` first. It shows what would change, without changing it.
Copy your photos to a second disk before you start.
If something fails, keep the full output.

## How it fits together

```
            Windows PC (wired to router if possible)
 +------------------------------------------------------+
 | Jellyfin Server :8096                                |
 |  +- jellyfin-ffmpeg + NVENC (RTX 5060 Ti)            |
 |  +- DLNA plugin   -> TV "Media Server" list          |
 |  +- Netflix-like theme (custom CSS)                  |
 |  +- data / cache / transcode  -> internal SSD        |
 | HDD (media, read mostly)                             |
 |  Movies\  Shows\  Home Videos\  Photos\              |
 +------------------------------------------------------+
     |                    |                     |
 LG TV               Android TV           iPhone / iPad
 Jellyfin app        Jellyfin app         Safari -> Add to Home Screen
 (DLNA fallback)     (DLNA fallback)
```

## What you need

- Windows 11 PC, 16 GB RAM, NVIDIA card (here RTX 5060 Ti), latest NVIDIA driver.
- Windows on an SSD with at least 30 GB free. The media can stay on the hard disk (NTFS is best).
- A router. A network cable from PC to router is better than Wi-Fi.
- Internet on the PC.
- A second disk for a copy of your media. Strongly recommended: **the kit does not back up media files.**

## Quick start

Read the [install guide](docs/01-install-guide.md) once before you run these.
Keep the kit on the SSD, in `C:\home-media-server`, not on the media disk. The commands below use this path.
Open PowerShell with "Run as administrator" and `cd` to the kit folder.
Scripts need `-ExecutionPolicy Bypass` because Windows blocks downloaded scripts by default.
For each script, first run the same command with `-WhatIf` added.

0. Get the kit. Download `home-media-server-<version>.zip` from the [Releases page](https://github.com/mayankjhamb/home-media-server/releases).
   Until the first release exists, "Code > Download ZIP" on the GitHub page works too.
   Unzip it into `C:\`: right-click the zip, "Extract All", and type `C:\` as the place.
   The release zip has its own folder `home-media-server`, so you get `C:\home-media-server`.
   The folder from "Download ZIP" is named `home-media-server-main`: rename it to `home-media-server`.
   Check: the file `C:\home-media-server\scripts\00-preflight.ps1` must exist. If you see `C:\home-media-server\home-media-server`, move the inner folder up.
   Windows marks downloaded files as blocked. Unblock them in an Administrator PowerShell:
   ```powershell
   Get-ChildItem C:\home-media-server -Recurse | Unblock-File
   ```
1. Make your settings file and edit the paths.
   ```powershell
   Copy-Item .\config\settings.example.json .\config\settings.json
   notepad .\config\settings.json
   ```
2. Check the PC.
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\00-preflight.ps1
   ```
3. Install Jellyfin, Python and ImageMagick.
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\01-install.ps1 -Version 12.4 -InstallPython -InstallImageMagick
   ```
4. Stop the PC and disk from sleeping, and open the firewall for your home network.
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\02-windows-tuning.ps1 -SetNetworkPrivate
   ```
5. Sort films and shows. Open a **new** Administrator PowerShell, so that Python is found.
   ```powershell
   cd C:\home-media-server\organizer
   python -m pip install -r requirements.txt
   python organize.py scan
   ```
   Read the HTML report. Then use the plan file name which `scan` printed:
   ```powershell
   python organize.py apply "D:\_OrganizerJournal\plan-YYYYMMDD-HHMMSS.json" --dry-run
   python organize.py apply "D:\_OrganizerJournal\plan-YYYYMMDD-HHMMSS.json"
   cd ..
   ```
   For the first real run, [try one small folder](docs/01-install-guide.md#5-sort-the-disk).
6. Open `http://localhost:8096` in a browser. You should see the setup wizard. Close it; the next step completes it.
7. Configure Jellyfin. It asks for a new admin password.
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\03-configure-jellyfin.ps1 -AdminUser admin -RestartServer
   ```
8. When the library scan is done: make JPG copies of iPhone HEIC photos, preload posters, register the daily preload and weekly backup tasks, and check everything.
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\07-convert-heic.ps1
   powershell -ExecutionPolicy Bypass -File .\scripts\04-warm-cache.ps1 -Deep
   powershell -ExecutionPolicy Bypass -File .\scripts\04-warm-cache.ps1 -Register
   powershell -ExecutionPolicy Bypass -File .\scripts\05-backup.ps1 -Register -StopServer
   powershell -ExecutionPolicy Bypass -File .\scripts\06-healthcheck.ps1
   ```

## Folders

`scripts\` numbered PowerShell scripts. `config\` your settings, [naming rules](config/naming-rules.md), [transcoding values](config/encoding.reference.md). `organizer\` sorts films and shows ([guide](organizer/README.md)). `theme\` Netflix-like look ([guide](theme/README.md)). `docs\` the guides.

## Guides

1. [Install guide](docs/01-install-guide.md)
2. [Set up TVs, iPhone and iPad](docs/02-client-setup.md)
3. [Performance tuning](docs/03-performance-tuning.md)
4. [Troubleshooting](docs/04-troubleshooting.md)

Jellyfin's photo view is basic (folders and slideshow); Immich can be added later if you want a timeline view.

## Contributing and security

- How to help: [CONTRIBUTING.md](CONTRIBUTING.md)
- How the Claude agents plan, build and check changes: [docs/agent-factory.md](docs/agent-factory.md)
- Report a security problem privately: [SECURITY.md](SECURITY.md)
- Behaviour in this project: [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)

## License

[MIT](LICENSE)
