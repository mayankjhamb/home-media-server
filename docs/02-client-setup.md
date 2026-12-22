# Set up TVs, iPhone and iPad

All devices must be on the same home network as the PC. Do not use the guest Wi-Fi, which usually blocks access to other devices.

Your address is `http://<pc-ip>:8096`, for example `http://192.168.1.50:8096`.
Use the IP you reserved in the router. `00-preflight.ps1` also prints it. Type `http`, not `https`.

Menu names on TVs and phones change with versions. The names below may differ a little on your device.

## LG TV (webOS)

### Jellyfin app (recommended)

1. Open the LG Content Store on the TV.
2. Search "Jellyfin" and install it.
3. Open it. If your server is listed, select it. Else type `http://<pc-ip>:8096`.
4. Log in with your user.

If HDR films in MKV files play badly, look in the app's playback settings for an option to remux MKV to MP4.
HDR is video with brighter and richer colours. Remux means changing the file's wrapper without converting the video.

Old webOS versions may not show parts of the theme properly.

### DLNA fallback (TV's own media list)

DLNA is a simple standard by which the TV lists videos from the PC without any app.

1. Press Home and open the home dashboard or input list.
2. Look for your server name under connected devices or media servers. The menu differs by model year.
3. Open it and browse the folders.

## Android TV / Google TV

### Jellyfin app (recommended)

1. Open the Play Store on the TV.
2. Install "Jellyfin" (the Android TV version).
3. Select your server, or type `http://<pc-ip>:8096`.
4. Log in.

No special playback settings are needed to start. This app has its own look; the kit's theme does not apply to it.

### DLNA fallback

Some TVs have a built-in "Media Server" list. Many Google TVs do not. In that case install a DLNA capable player app, or use the Jellyfin app.

## iPhone and iPad

### Add to Home Screen

This gives an app-like icon without installing anything.

1. Open **Safari** and go to `http://<pc-ip>:8096`.
2. Log in.
3. Tap the Share button, then "Add to Home Screen", then "Add".

### Set quality to maximum

A lower limit makes the server convert the video for no reason.

1. In Jellyfin, open your user settings > Playback.
2. Set the video quality for home network to the highest value (or "Auto" if it plays well).
3. In the player, the gear icon has "Quality". You should see the same choice there.

### What plays directly and what gets converted

Direct play means the file is sent as it is. Transcoding means the PC converts it while you watch.

| File | On iPhone / iPad |
|---|---|
| MP4 or MOV with H.264 8-bit | Direct play |
| MP4 with HEVC (8 or 10-bit) | Direct play in most cases |
| MKV | Usually repackaged (remux). Very light; video is not converted |
| H.264 10-bit | Video is transcoded |
| DTS or TrueHD sound | Sound is converted |
| AAC, AC3, EAC3, MP3, FLAC sound | Plays as it is |

H.264 and HEVC are video formats. DTS and TrueHD are cinema sound formats.

## Which method shows what

The DLNA column is a general expectation. It depends on the TV and was not tested.

| | Jellyfin app (LG) / Safari | Jellyfin app (Android TV) | DLNA list |
|---|---|---|---|
| Netflix-like screen with posters | Yes, with the kit theme | Posters, app's own look | No, mostly folders |
| Continue watching / resume | Yes | Yes | No |
| Choose subtitles and audio track | Yes | Yes | Limited |
| Converts video when needed | Yes | Yes | Not reliable |
| Login per person | Yes | Yes | Usually no login |

## Check: direct play or transcode?

Play something, then on the PC run:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\06-healthcheck.ps1
```

Read the "Playing on ..." line.

| You see | Meaning |
|---|---|
| `DirectPlay` | Best. No work for the PC |
| `Video is copied, only sound or container is converted` | Fine. Very light |
| `... on nvenc` | Video converted by the graphics card (NVENC is its video converter). Fine |
| `on none` / `uses the PROCESSOR` | Problem. See [troubleshooting](04-troubleshooting.md#gpu-is-not-used) |

The reason for conversion is printed on the same line.
You can also open the Jellyfin Dashboard while playing. You should see the device under active devices, with its play method.
