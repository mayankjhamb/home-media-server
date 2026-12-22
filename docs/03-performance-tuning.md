# Performance tuning

The scripts already set everything here. Use this page to understand and check.
Hard disk reading is usually not the slow part, because video is read slowly and in order.

## 1. Jellyfin data on the SSD

- What: database, posters, previews and temporary files stay on the SSD.
- Why: menus read thousands of small files. A hard disk is slow at that.
- Set in: `jellyfin.dataDir` and `jellyfin.transcodeDir` in `settings.json`; applied by `01-install.ps1` (data) and `03-configure-jellyfin.ps1` (transcode). Dashboard > Playback > Transcoding > Transcode path.
- Keep `jellyfin.cacheDir` as `<dataDir>\cache`, which is Jellyfin's default place.
- Check: `06-healthcheck.ps1` shows "SSD" for the data and transcoding drives.

## 2. Warm cache

- What: a script asks for the home screen and posters before anyone opens them.
- Why: Jellyfin makes each poster size on first request. Doing it early avoids that wait.
- Set in: `04-warm-cache.ps1 -Register` (3 minutes after start and daily 06:00). Windows Task Scheduler, task "Home Media Server - Warm cache".
- Check: the home screen opens quickly on a device you have not used that day.
- The default sizes cover LG TV, common iPhones (upright), iPads, a full-HD browser and Android TV. For another screen size use `-Screen`, for example `-Screen "390x664@3,1920x1080@1tv"` (this replaces the default list).

## 3. Direct play

- What: the file is sent as it is.
- Why: no conversion, no quality loss, starts fast.
- Set in: on each device, keep quality at maximum ([client setup](02-client-setup.md)).
- Check: "Playing on ..." in the healthcheck shows `DirectPlay`.

## 4. GPU transcoding

- What: when a device cannot play a file, the graphics card converts it. NVENC is the video converter inside NVIDIA cards.
- Why: the processor stays free and playback does not stutter.
- Set in: `03-configure-jellyfin.ps1`. Dashboard > Playback > Transcoding.
- Check: choose 720p in a player, then run the healthcheck. It should say `on nvenc`.

Main values (all fields and reasons are in [encoding.reference.md](../config/encoding.reference.md)):

| Item | Summary |
|---|---|
| Hardware acceleration | NVENC, with hardware decode and encode |
| HEVC output | On. AV1 output off, as many devices cannot play it |
| HDR tone mapping | On. It converts HDR colours for a normal screen, so the picture is not grey |
| Encoding preset | medium (better quality than Auto) |
| Throttle and delete segments | On, so temporary files do not fill the SSD |

## 5. Trickplay made in advance

- What: trickplay is the small preview pictures above the seek bar.
- Why: made at night, so seeking is instant and playback is not disturbed.
- Set in: script 03. Task at 02:00. Dashboard > Playback > Trickplay, and Dashboard > Scheduled Tasks > Generate Trickplay Images.
- Check: the healthcheck shows the task completed; the seek bar shows pictures.

## 6. Disk and PC never sleep

- What: sleep, hibernate and disk timeout off, on mains power.
- Why: a stopped hard disk takes 5 to 10 seconds to start.
- Set in: `02-windows-tuning.ps1`. Windows power plan settings.
- Check: healthcheck line "Power plan: hard disk never turns off".
- Some USB disk boxes sleep on their own. Windows settings cannot stop that.

## 7. New files without full scans

- What: real-time monitoring notices new files by itself. A full scan runs every 12 hours as a safety net.
- Why: full scans keep the disk busy.
- Set in: script 03. Dashboard > Libraries > (library) > Manage library.
- Check: copy a film into `Movies`; it should appear after about a minute. Needs NTFS; not available on exFAT or FAT32.

## 8. Defender exclusions (optional)

- What: Windows Defender skips the transcode and cache folders.
- Why: transcoding writes many small files, and scanning each costs speed. Media and database are still scanned.
- Set in:
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\scripts\02-windows-tuning.ps1 -AddDefenderExclusions
  ```
- Check: Windows Security > Virus & threat protection > Settings > Exclusions.

## 9. Network

Bitrate is how much data one second of video needs. The network must carry more than that.
These numbers are approximate.

| Video | Approximate bitrate |
|---|---|
| 720p | 3 to 8 Mbps |
| 1080p | 5 to 20 Mbps |
| 1080p Blu-ray copy | 20 to 40 Mbps |
| 4K | 25 to 80 Mbps or more |

1. Connect the PC to the router with a cable, so only one Wi-Fi hop remains.
2. Use a cable for the TV if possible, else 5 GHz Wi-Fi. 2.4 GHz often cannot carry 4K.
3. Some TVs have only a 100 Mbps cable port; good 5 GHz can be faster than that for heavy 4K.

Check: `00-preflight.ps1` warns if the PC is on Wi-Fi or below 1 Gbps.

## What does not help

- **RAM disk for transcodes:** 16 GB is not much, and the SSD is fast enough.
- **Manually loading films into RAM:** Windows already keeps recently read file data in spare RAM by itself.
- **Frequent library scans:** real-time monitoring does the job.
- **Freeing RAM with cleaner tools:** they throw away that file cache.
