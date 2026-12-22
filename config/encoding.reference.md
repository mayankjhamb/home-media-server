# Transcoding and preview settings

Script `03-configure-jellyfin.ps1` sets these fields. Use this page to check them, or to set them by hand.
UI names are from the Jellyfin 12.4 dashboard in English. A field that is not listed keeps its Jellyfin default.

**Direct play** (the device plays the file as it is) does not use any of this, and it is always the best case.
These settings matter when a device cannot play a file.

## Dashboard > Playback > Transcoding

API: `GET` / `POST /System/Configuration/encoding` (always send the whole object back).

| Dashboard name | API field | Value | Why |
|---|---|---|---|
| Hardware acceleration | `HardwareAccelerationType` | `nvenc` (Nvidia NVENC) | The RTX card converts video, so the processor stays free. |
| Enable hardware decoding for: H264, HEVC, MPEG2, MPEG4, VC1, VP8, VP9, AV1 | `HardwareDecodingCodecs` | `h264, hevc, mpeg2video, mpeg4, vc1, vp8, vp9, av1` | Everything Jellyfin offers for NVIDIA. The card can read all of them. |
| ... HEVC 10bit | `EnableDecodingColorDepth10Hevc` | `true` | Most 4K HDR files are HEVC 10-bit. |
| ... VP9 10bit | `EnableDecodingColorDepth10Vp9` | `true` | HDR files in VP9 format. |
| ... HEVC RExt 8/10bit | `EnableDecodingColorDepth10HevcRext` | `true` | Files with extra color detail (4:2:2, 4:4:4), for example from newer cameras. |
| ... HEVC RExt 12bit | `EnableDecodingColorDepth12HevcRext` | `true` | Same, 12-bit. Turn both off if such a file does not play. |
| Enable enhanced NVDEC decoder | `EnableEnhancedNvdecDecoder` | `true` | Faster decoder. Needed for Dolby Vision and for fast seek-bar previews. |
| Enable hardware encoding | `EnableHardwareEncoding` | `true` | Without it the card only reads, and the processor must write. |
| Allow encoding in HEVC format | `AllowHevcEncoding` | `true` | Same quality with less data. Used only when the device can play HEVC. |
| Allow encoding in AV1 format | `AllowAv1Encoding` | `false` | Many TVs and older iPhones cannot play AV1. Turn on with `-AllowAv1Encoding`. |
| Enable Tone mapping | `EnableTonemapping` | `true` | HDR films look grey on a normal (SDR) screen without it. Runs on the card (CUDA). |
| Select the Tone mapping algorithm to use | `TonemappingAlgorithm` | `bt2390` | The value Jellyfin recommends. |
| Encoding preset | `EncoderPreset` | `medium` | NVENC preset p4. "Auto" is p1: fastest, but the lowest quality. This card has enough power for p4. |
| Throttle Transcodes | `EnableThrottling` | `true` | Stops working too far ahead, so the card and the disk get a rest. |
| Delete segments | `EnableSegmentDeletion` | `true` | Deletes parts you have watched. Else one film can use many GB on the SSD. |
| Transcode path | `TranscodingTempPath` | `jellyfin.transcodeDir` from `settings.json` | Temporary files go to the SSD. The folder must exist. |

With `-HardwareAcceleration none` the script sets only: Hardware acceleration = None, Throttle Transcodes,
Delete segments and Transcode path.

**Not on the graphics card:** H.264 10-bit files. Jellyfin 12.4 reads them with the processor.

## Dashboard > Playback > Trickplay

Trickplay = the small preview pictures above the seek bar.
API: `GET` / `POST /System/Configuration`, object `TrickplayOptions`.

| Dashboard name | API field | Value | Why |
|---|---|---|---|
| Enable hardware decoding | `EnableHwAcceleration` | `true` | The card reads the videos. Much faster for a big library. |
| Enable hardware accelerated MJPEG encoding | `EnableHwEncoding` | `true` | Has no effect on NVIDIA cards today (Jellyfin says so in the dashboard). Harmless. |
| Only generate images from key frames | `EnableKeyFrameOnlyExtraction` | `true` | Much faster. A preview can be a few seconds off. |
| Scan Behavior | `ScanBehavior` | `NonBlocking` | New files show up at once. Previews come later. |
| Process Priority | `ProcessPriority` | `BelowNormal` | Playback goes first. |
| FFmpeg Threads | `ProcessThreads` | `2` | Keeps the processor free while somebody watches. |

## Per library: Dashboard > Libraries > (library) > Manage library

API: `POST /Library/VirtualFolders/LibraryOptions`.

| Dashboard name | API field | Value | Why |
|---|---|---|---|
| Enable real time monitoring | `EnableRealtimeMonitor` | `true` | New files appear by themselves, after about one minute. |
| Enable trickplay image extraction | `EnableTrickplayImageExtraction` | `true` | Makes the seek-bar previews. |
| Extract trickplay images during the library scan | `ExtractTrickplayImagesDuringLibraryScan` | `false` | The nightly task (02:00) does it, so scans stay fast. |
| Enable chapter image extraction | `EnableChapterImageExtraction` | `true` | Pictures in the chapter list. |
| Extract chapter images during the library scan | `ExtractChapterImagesDuringLibraryScan` | `false` | The nightly task (02:00) does it. |

## Is it really using the graphics card?

1. Play a film on a phone and choose a low quality in the player, for example 720p. This forces a transcode.
2. Run `.\scripts\06-healthcheck.ps1`. "Playing on ..." must say `on nvenc`, and the encoder use must be above 0 %.
3. If playback fails: update the NVIDIA driver (522.25 or newer), then look at Dashboard > Logs, file `FFmpeg.Transcode-...log`.
