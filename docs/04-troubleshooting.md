# Troubleshooting

First run the healthcheck. It only reads.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\06-healthcheck.ps1
```

Commands below are for an Administrator PowerShell in the kit folder.

## TV app cannot find the server

| Likely cause | Check | Fix |
|---|---|---|
| Auto search did not work | Type `http://<pc-ip>:8096` by hand | Use the typed address |
| Network is Public | `00-preflight.ps1` | `02-windows-tuning.ps1 -SetNetworkPrivate` |
| Firewall rules missing or a Block rule | Healthcheck "Firewall" | Run `02-windows-tuning.ps1`; remove Block rules it names |
| Jellyfin not running | Healthcheck "Jellyfin process" | `Start-Service JellyfinServer` |
| TV on guest Wi-Fi or another router | TV network settings | Join the same network. Turn off "AP isolation" in the router |
| IP changed | `ipconfig` | Reserve the IP in the router |

## DLNA server is not in the TV list

| Likely cause | Check | Fix |
|---|---|---|
| Plugin not installed | Healthcheck "DLNA plugin" | `03-configure-jellyfin.ps1 -RestartServer`, or Dashboard > Plugins, filter "Available" > DLNA, then restart |
| Waiting for restart | Healthcheck says it starts after restart | Dashboard > Restart |
| Network blocks discovery | Firewall and Public network as above | Fix them, then switch the TV off and on |
| TV has no media server list | TV manual | Use the Jellyfin app |

## Buffering (video keeps stopping)

| Likely cause | Check | Fix |
|---|---|---|
| Weak Wi-Fi | Does a lower quality play fine? | Cable or 5 GHz ([network](03-performance-tuning.md#9-network)) |
| Transcoding on the processor | Healthcheck shows `on none` | See "GPU is not used" |
| Heavy night task running | Dashboard > Scheduled Tasks | Wait, or stop the task |
| SSD nearly full | Healthcheck disk lines | Free some space |
| Disk problem | Copy the file elsewhere; is it very slow? | Check the disk and cable. Copy your data off first |

## Video plays but no sound, or wrong audio

| Likely cause | Check | Fix |
|---|---|---|
| TV or speaker cannot play DTS / TrueHD (cinema sound formats) | Player's audio track list | Choose an AC3 or AAC track if there is one |
| App sends the format unchanged to a device which cannot play it | Healthcheck shows `DirectPlay` but silent | In the app's playback settings, turn off audio passthrough or limit the audio formats, if you see that option |
| Wrong language track | Player's audio list | Choose the track; set preferred audio language in user settings |
| DLNA cannot switch tracks | Same file in the Jellyfin app | Use the app |

## GPU is not used

| Likely cause | Check | Fix |
|---|---|---|
| Nothing needs converting | Healthcheck shows `DirectPlay` | Nothing to fix |
| Only sound or container is converted | Healthcheck says video is copied | Nothing to fix |
| Hardware acceleration off | Healthcheck "Hardware acceleration" | Run `03-configure-jellyfin.ps1` |
| Old driver | Run `nvidia-smi` | Update the driver (522.25 or newer) |
| H.264 10-bit file | File details in Jellyfin | Expected. The processor reads this format |
| Playback fails | Dashboard > Logs, `FFmpeg.Transcode-...log` | Update the driver. For a HEVC RExt file, turn off the RExt options in Dashboard > Playback > Transcoding (script 03 turns them on again) |

## HDR looks washed out (grey colours)

| Likely cause | Check | Fix |
|---|---|---|
| Tone mapping off (converting HDR colours for a normal screen) | Dashboard > Playback > Transcoding | Turn on "Tone mapping", or run script 03 |
| TV picture mode, when direct playing HDR | TV shows an HDR badge? | Change the TV picture mode |
| MKV HDR issue on LG | Only on the LG app | Try the app option to remux MKV to MP4 |

## Subtitles force a transcode

| Likely cause | Check | Fix |
|---|---|---|
| Picture or styled subtitles (PGS, VOBSUB, ASS) which the device cannot draw, so they are burnt into the video | Healthcheck reason mentions subtitles | Use an `.srt` (plain text) subtitle, or turn subtitles off. Naming: [naming rules](../config/naming-rules.md) |

## Photos are missing

| Likely cause | Check | Fix |
|---|---|---|
| iPhone `.heic` files | File extension | Run `07-convert-heic.ps1`, then Dashboard > Scan All Libraries |
| Folder not in `homeMediaDirs` | `settings.json` | Add it, run script 03 |
| Conversion failed | `scripts\.state\heic-failed-*.log` | Update ImageMagick |

## Movie is matched to the wrong title, or not matched

| Likely cause | Check | Fix |
|---|---|---|
| No year, or wrong name | File and folder name | `Title (Year)\Title (Year).mkv` ([naming rules](../config/naming-rules.md)) |
| Same name for several films | Title shown in Jellyfin | On the item: menu > Identify, pick the right one |
| Home video inside Movies | Where the file is | Move it to a home video folder |
| Organizer guessed wrong | Scan report | `python organize.py undo <journal file>`, or rename by hand |
| Not in any library folder | Is it under `Movies`, `Shows` or `homeMediaDirs`? | Organizer "unsure" files are not moved. Rename and scan again |

## Library does not update when files are added

| Likely cause | Check | Fix |
|---|---|---|
| Just copied | Wait a minute or two | |
| Disk is exFAT or FAT32 | `00-preflight.ps1` "Media drive format" | Scan by hand: Dashboard > Scan All Libraries |
| Monitoring off | Healthcheck library lines | Run script 03 |
| No read rights | Healthcheck says library is empty | `01-install.ps1 -GrantMediaAccess` |
| Disk letter changed | File Explorer | Give the old letter back in Disk Management |

## Server is not reachable after a reboot

| Likely cause | Check | Fix |
|---|---|---|
| Just started | Service start is delayed | Wait 2 to 3 minutes |
| Tray app, not service (starts only after login) | Healthcheck "Jellyfin process" | Run the Jellyfin installer again, choose "Install as a Service", run `01-install.ps1`. Back up first |
| PC is asleep | Power light, or healthcheck "Power plan" | Run `02-windows-tuning.ps1` |
| IP changed | `ipconfig` | Reserve the IP in the router |
| Network became Public | `00-preflight.ps1` | `02-windows-tuning.ps1 -SetNetworkPrivate` |

## Script errors

| Message or symptom | Cause | Fix |
|---|---|---|
| "running scripts is disabled on this system" | Execution policy blocks scripts | `powershell -ExecutionPolicy Bypass -File .\scripts\NN-name.ps1` |
| "Administrator rights are needed" | Normal window | Open PowerShell with "Run as administrator" |
| "Settings file not found" | No `config\settings.json` | Copy `settings.example.json` to it |
| "not valid JSON" | Single backslash or a missing comma | Write `D:\\Movies` |
| "Jellyfin deletes files in this folder" | `transcodeDir` or `cacheDir` is a drive, or contains your folders | Use the defaults under `C:\\JellyfinData` |
| "transcode folder is not empty" (script 03) | Other files are in `transcodeDir`, so it was not set | Give an empty folder, run script 03 again |
| "Network profile ... Public" | Windows marked the network unsafe | `02-windows-tuning.ps1 -SetNetworkPrivate`, only at home |
| "jellyfin.apiKey is empty" or HTTP 401 | No or old key | `03-configure-jellyfin.ps1 -AdminUser admin` |
| Backup says "No database (*.db) found" | `dataDir` is not where Jellyfin keeps data | Correct `jellyfin.dataDir` (run `01-install.ps1 -WhatIf` to see) |
| `python` is not found | Window opened before install | Open a new window, or use `py` |

## How to undo

| Script | Undo |
|---|---|
| `00-preflight.ps1`, `06-healthcheck.ps1` | Nothing to undo (read only) |
| `01-install.ps1` | [Install guide, step 3](01-install-guide.md#3-install-jellyfin) |
| `02-windows-tuning.ps1` | `02-windows-tuning.ps1 -UndoAll` (network profile stays Private) |
| `03-configure-jellyfin.ps1` | By hand: [install guide, step 7](01-install-guide.md#7-configure-jellyfin) |
| `04-warm-cache.ps1` | `04-warm-cache.ps1 -Unregister` |
| `05-backup.ps1` | `05-backup.ps1 -Unregister`, delete the zips |
| `07-convert-heic.ps1` | [Delete the listed copies](01-install-guide.md#9-iphone-photos) |
| Organizer | `python organize.py status`, then `python organize.py undo <journal file>` (newest first) |

## Where the logs are

| Log | Place |
|---|---|
| Jellyfin and FFmpeg (the video converter) | Dashboard > Logs, or `C:\JellyfinData\log` (your `dataDir` + `log`). A tray install may use `C:\ProgramData\Jellyfin\Server\log` |
| Warm cache and backup tasks | Task Scheduler, "Last Run Result". Run the script by hand to read the error |
| HEIC conversion | `scripts\.state\heic-failed-*.log` |
| Organizer | `media.journalDir` (reports and journals) |
| Other scripts | Only on screen. Copy the text before closing the window |
