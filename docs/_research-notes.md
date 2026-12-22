# Research notes: Jellyfin on Windows 11 + RTX 5060 Ti (researched 2026-12-22)

Tags: **VERIFIED** = read in source/docs on GitHub today. **INFERRED** = deduced from source, never executed. **NOT VERIFIED (memory)** = from model memory.
Nothing below was run against a live server.

Source shorthand (all read from shallow clones at the stated ref):
- `S:` https://github.com/jellyfin/jellyfin/blob/v12.4/
- `W:` https://github.com/jellyfin/jellyfin-web/blob/v12.4/
- `D:` https://github.com/jellyfin/jellyfin.org/blob/master/
- `WIN:` https://github.com/jellyfin/jellyfin-server-windows/blob/master/

---

## 1. Version and Windows install

- **VERIFIED** Latest stable server: **12.4**, released **2026-10-26**. Jellyfin dropped the leading "10.": 10.11.x -> **12.0** (blog 2026-09-07). The server reports `12.x.y` style versions. Sources: tags of https://github.com/jellyfin/jellyfin ; `D:blog/2026/09-07-jellyfin-release-12.0/index.mdx` ; winget manifest.
- **VERIFIED** winget id `Jellyfin.Server`, version string `"12.4"`, `InstallerType: nullsoft`, `Scope: machine`, `ElevationRequirement: elevationRequired`, default location `%ProgramFiles%\Jellyfin\Server`. https://github.com/microsoft/winget-pkgs/tree/master/manifests/j/Jellyfin/Server/12.4
- **VERIFIED** Installer: `https://repo.jellyfin.org/files/server/windows/stable/v12.4/amd64/jellyfin_12.4_windows-x64.exe`
  - SHA256 `52085AD1156450146FFDBDA16C783683218BFCF9A6FA70B8232C7B6A36B4A9C6`
  - Name pattern `jellyfin_{version}_windows-x64.exe`. ffmpeg (jellyfin-ffmpeg) is bundled.
- **VERIFIED** Two install types (`WIN:nsis/jellyfin.nsi`, `WIN:nsis/dialogs/setuptype.nsdinc`):
  - Interactive default: "Basic" = **tray app**, no service (docs: service is "not recommended" for most users).
  - "Install as a Service" = NSSM service **`JellyfinServer`**, account NetworkService by default, args `--service --datadir "<data>"`.
  - **INFERRED, important:** `.onInit` defaults are `_INSTALLSERVICE_="Yes"`, `NetworkService`, and custom pages are skipped in silent mode. So **`/S` (which `winget install` uses) installs a Windows SERVICE**, not the tray app. For the tray app, run `winget install Jellyfin.Server --interactive` (or run the exe normally). Test this on the real PC.
- **VERIFIED** The installer has **no data-dir command-line flag**. Only stock NSIS `/S` and `/D=<installdir>` (`/D=` is stock NSIS behaviour, memory). Data dir is chosen in the GUI, or read from registry `HKLM\SOFTWARE\WOW6432Node\Jellyfin\Server` value `DataFolder` (plus `InstallFolder`, `ServiceAccountType`). Pre-seeding these to drive a silent tray install is an **INFERRED** hack; do not rely on it.
- **VERIFIED** Data dir precedence (`D:docs/general/administration/configuration.md`):
  1. `--datadir`  2. env `JELLYFIN_DATA_DIR`  3. `%ProgramData%\Jellyfin\Server` (tray)  4. `%LocalAppData%\jellyfin` (jellyfin.exe run directly).
  - Basic install reuses `%LOCALAPPDATA%\Jellyfin\` if it already exists (nsis dialog).
  - Config: `--configdir` / `JELLYFIN_CONFIG_DIR` / `<data>\config`
  - Cache: `--cachedir` / `JELLYFIN_CACHE_DIR` / `<data>\cache`
  - Log: `--logdir` / `JELLYFIN_LOG_DIR` / `<data>\log`
  - Web: `--webdir` / `JELLYFIN_WEB_DIR`
- **VERIFIED** The tray app (`WIN:Jellyfin.Windows.Tray/TrayApplicationContext.cs`) starts `jellyfin.exe --datadir "<DataFolder>"` only. It passes no `--cachedir`. Autostart = `HKCU\...\CurrentVersion\Run` value `JellyfinTray`, set on first run while the wizard is incomplete. So it starts at **user logon**, not at boot.
- Moving cache/transcodes without flags:
  - **VERIFIED** `CachePath` field in `/System/Configuration` (ServerConfiguration) `S:MediaBrowser.Model/Configuration/BaseApplicationConfiguration.cs`
  - **VERIFIED** `TranscodingTempPath` in `/System/Configuration/encoding` (default `<cache>\transcodes`)
  - **VERIFIED** `MetadataPath` in ServerConfiguration
  - Restart after changing.
- **VERIFIED (docs)** Service account needs NTFS read on media folders (`D:docs/general/installation/advanced/windows.md`). Same doc says to add an inbound firewall rule for TCP 8096. No firewall rule appears in the nsis script. UDP 7359 (discovery) and UDP 1900 (DLNA) rules: **NOT VERIFIED (memory)**.

## 2. DLNA

- **VERIFIED** Separate official plugin. Name **`DLNA`**, guid `33EBA9CD-7DA1-4720-967F-DD7DAE7B74A1`, latest tag **v14** (`targetAbi: "12.1.0.0"`, net10.0). https://github.com/jellyfin/jellyfin-plugin-dlna/blob/master/build.yaml
- **VERIFIED** Official repo manifest: `https://repo.jellyfin.org/files/plugin/manifest.json` (`S:Jellyfin.Server/Migrations/Routines/20250420170000_UpdateDefaultPluginRepository.cs`). Host blocked here, so manifest content NOT VERIFIED.
- **VERIFIED** REST (`S:Jellyfin.Api/Controllers/PackageController.cs`, all admin):
  - `GET /Repositories` ; `POST /Repositories` body = **full replacement** array `[{"Name":"...","Url":"...","Enabled":true}]`
  - `GET /Packages` ; `GET /Packages/{name}?assemblyGuid=`
  - `POST /Packages/Installed/{name}?assemblyGuid=&version=&repositoryUrl=` e.g. `POST /Packages/Installed/DLNA?assemblyGuid=33eba9cd-7da1-4720-967f-dd7dae7b74a1`
  - `DELETE /Packages/Installing/{packageId}`
  - Then `POST /System/Restart` (restart is an in-process loop, `S:Jellyfin.Server/Program.cs`).
- Installation is asynchronous; poll before restarting (**NOT VERIFIED, memory**: `GET /Plugins` lists installed plugins).

## 3. REST API (tag v12.4)

JSON is **PascalCase**; enums are **strings**.

### Auth (`S:Jellyfin.Server.Implementations/Security/AuthorizationContext.cs`) VERIFIED
- Header: `Authorization: MediaBrowser Token="<apikey-or-token>"` (optional parts `Client="x", Device="y", DeviceId="z", Version="1"`; values URL-decoded).
- Query alternative: `?ApiKey=<key>`.
- **Legacy auth is disabled in 12.x** (`EnableLegacyAuthorization=false`): `X-Emby-Token`, `X-MediaBrowser-Token`, `api_key=`, `Emby` scheme and `X-Emby-Authorization` do not work. `/emby/` and `/mediabrowser/` prefixes are removed.
- Login: `POST /Users/AuthenticateByName` body `{"Username":"..","Pw":".."}` with the header `Authorization: MediaBrowser Client="Setup", Device="PC", DeviceId="setup-1", Version="1.0"`. Response holds `AccessToken`, `User.Id` (response field names **NOT VERIFIED**, memory).
- API keys (admin): `POST /Auth/Keys?app=<name>` (204, no body), `GET /Auth/Keys` -> `Items[]` with `AccessToken`, `AppName` (item field names **NOT VERIFIED**, memory).
- An API key has **no user**: pass `userId=` on user-scoped calls. `GET /Users` lists ids.

### Startup wizard (`S:Jellyfin.Api/Controllers/StartupController.cs`) VERIFIED
No auth needed while the wizard is incomplete (policy `FirstTimeSetupOrElevated`). Order:
1. `POST /Startup/Configuration` `{"ServerName":"","UICulture":"en-US","MetadataCountryCode":"US","PreferredMetadataLanguage":"en"}` (marked Obsolete, still present)
2. `GET /Startup/User` (**must be called first**: it creates the initial user; obsolete but present) -> `{"Name":..}`
3. `POST /Startup/User` `{"Name":"admin","Password":"..."}` (password must be non-empty; 403 if already set)
4. `POST /Startup/RemoteAccess` `{"EnableRemoteAccess":true}` (obsolete but present)
5. `POST /Startup/Complete` (no body)

### System info
`GET /System/Info/Public` (anonymous) -> `LocalAddress, ServerName, Version, ProductName, OperatingSystem, Id, StartupWizardCompleted`. VERIFIED
Also `GET /System/Info`, `GET /System/Info/Storage`, `GET|POST /System/Ping`, `POST /System/Restart`.

### Libraries (`S:Jellyfin.Api/Controllers/LibraryStructureController.cs`) VERIFIED
- `GET /Library/VirtualFolders`
- `POST /Library/VirtualFolders?name=Movies&collectionType=movies&refreshLibrary=false` body `{"LibraryOptions":{...}}`
  - `paths=` query is comma-delimited and **overwrites** `PathInfos`. Safer: omit `paths`, send `"PathInfos":[{"Path":"E:\\Media\\Movies"}]` in the body.
  - `name` must not have leading/trailing spaces.
- `POST /Library/VirtualFolders/LibraryOptions` `{"Id":"<folder ItemId>","LibraryOptions":{...}}` (send the full options object)
- `DELETE /Library/VirtualFolders?name=..` ; `POST /Library/Refresh`
- `collectionType` values: `movies, tvshows, music, musicvideos, homevideos, boxsets, books, mixed`. Home videos **and photos** = `homevideos` with `EnablePhotos: true`.

`LibraryOptions` fields (`S:MediaBrowser.Model/Configuration/LibraryOptions.cs`):
`Enabled, EnablePhotos, EnableRealtimeMonitor, EnableLUFSScan, EnableChapterImageExtraction, ExtractChapterImagesDuringLibraryScan, EnableTrickplayImageExtraction, ExtractTrickplayImagesDuringLibraryScan, SaveTrickplayWithMedia, PathInfos, SaveLocalMetadata, EnableInternetProviders (obsolete), EnableAutomaticSeriesGrouping, EnableEmbeddedTitles, EnableEmbeddedExtrasTitles, EnableEmbeddedEpisodeInfos, AutomaticRefreshIntervalDays, PreferredMetadataLanguage, MetadataCountryCode, SeasonZeroDisplayName, MetadataSavers, DisabledLocalMetadataReaders, LocalMetadataReaderOrder, DisabledSubtitleFetchers, SubtitleFetcherOrder, DisabledMediaSegmentProviders, MediaSegmentProviderOrder, SkipSubtitlesIfEmbeddedSubtitlesPresent, SkipSubtitlesIfAudioTrackMatches, SubtitleDownloadLanguages, RequirePerfectSubtitleMatch, SaveSubtitlesWithMedia, SaveLyricsWithMedia, DisabledLyricFetchers, LyricFetcherOrder, PreferNonstandardArtistsTag, UseCustomTagDelimiters, CustomTagDelimiters, DelimiterWhitelist, AutomaticallyAddToCollection, AllowEmbeddedSubtitles, TypeOptions`

`TypeOptions[]` item: `Type` ("Movie","Series","Season","Episode",...), `MetadataFetchers[], MetadataFetcherOrder[], ImageFetchers[], ImageFetcherOrder[], ImageOptions[] {Type, Limit, MinWidth}, SimilarItemProviders[], SimilarItemProviderOrder[]`.
Provider names: `"TheMovieDb"`, `"The Open Movie Database"`. (Subtitle settings are per-library since 12.0.)

### Server configuration (`S:Jellyfin.Api/Controllers/ConfigurationController.cs`) VERIFIED
- `GET /System/Configuration`, `POST /System/Configuration` (admin, **whole object**: GET, modify, POST)
- `GET|POST /System/Configuration/{key}` e.g. `encoding`, `network` (also whole object)
- Useful ServerConfiguration fields: `ServerName, CachePath, MetadataPath, LibraryMonitorDelay (60), LibraryUpdateDuration (30), CacheSize (cores*100), ParallelImageEncodingLimit, LibraryScanFanoutConcurrency, LibraryMetadataRefreshConcurrency, ChapterImageResolution, DummyChapterDuration, MinResumePct, MaxResumePct, MinResumeDurationSeconds, EnableFolderView, EnableSlowResponseWarning, SlowResponseThresholdMs, PluginRepositories, TrickplayOptions, IsStartupWizardCompleted`
- SQLite tuning file `<config>\database.xml` (cacheSize, `#PRAGMA:mmap_size`) is documented as advanced/unstable: `D:docs/general/administration/configuration.md`.

### Encoding: `GET|POST /System/Configuration/encoding` VERIFIED (`S:MediaBrowser.Model/Configuration/EncodingOptions.cs`)
All fields (defaults):
`EncodingThreadCount(-1), TranscodingTempPath, FallbackFontPath, EnableFallbackFont, EnableAudioVbr(false), DownMixAudioBoost(2), DownMixStereoAlgorithm(None|Dave750|NightmodeDialogue|Rfc7845|Ac4), MaxMuxingQueueSize(2048), EnableThrottling(false), ThrottleDelaySeconds(180), EnableSegmentDeletion(false), SegmentKeepSeconds(720), HardwareAccelerationType(none|amf|qsv|nvenc|v4l2m2m|vaapi|videotoolbox|rkmpp), EncoderAppPath, EncoderAppPathDisplay, VaapiDevice, QsvDevice, EnableTonemapping(false), EnableVppTonemapping, EnableVideoToolboxTonemapping, TonemappingAlgorithm(none|clip|linear|gamma|reinhard|hable|mobius|bt2390), TonemappingMode(auto|max|rgb|lum|itp), TonemappingRange(auto|tv|pc), TonemappingDesat(0), TonemappingPeak(100), TonemappingParam(0), VppTonemappingBrightness(16), VppTonemappingContrast(1), H264Crf(23), H265Crf(28), EncoderPreset(auto|placebo|veryslow|slower|slow|medium|fast|faster|veryfast|superfast|ultrafast), DeinterlaceDoubleRate, DeinterlaceMethod(yadif|bwdif), EnableDecodingColorDepth10Hevc(true), EnableDecodingColorDepth10Vp9(true), EnableDecodingColorDepth10HevcRext(false), EnableDecodingColorDepth12HevcRext(false), EnableEnhancedNvdecDecoder(true), PreferSystemNativeHwDecoder(true), EnableIntelLowPowerH264HwEncoder, EnableIntelLowPowerHevcHwEncoder, EnableHardwareEncoding(true), AllowHevcEncoding(false), AllowAv1Encoding(false), EnableSubtitleExtraction(true), SubtitleExtractionTimeoutMinutes(30), HardwareDecodingCodecs(["h264","vc1"]), AllowOnDemandMetadataBasedKeyframeExtractionForExtensions(["mkv"]), HlsAudioSeekStrategy`
`HardwareDecodingCodecs` values (`W:src/apps/dashboard/features/playback/constants/codecs.ts`): `h264, hevc, mpeg1video, mpeg2video, mpeg4, vc1, vp8, vp9, av1`. For nvenc all except `mpeg1video` are offered.

### Branding / custom CSS VERIFIED
- Read: `GET /Branding/Configuration` (-> `LoginDisclaimer, CustomCss, SplashscreenEnabled`); `GET /Branding/Css` (`/Branding/Css.css`)
- Write: `POST /System/Configuration/Branding` (admin) body `{"LoginDisclaimer":"","CustomCss":"...","SplashscreenEnabled":false}`
- Web renders CSS as an inline `<style>` in both Modern and Legacy layouts (`W:src/components/CustomCss.tsx`). Users can disable it or add their own under Settings > Display.

### Trickplay VERIFIED (`S:MediaBrowser.Model/Configuration/TrickplayOptions.cs`)
Lives in `/System/Configuration` -> `TrickplayOptions`:
`EnableHwAcceleration(false), EnableHwEncoding(false), EnableKeyFrameOnlyExtraction(false), ScanBehavior("NonBlocking"; other value "Blocking" = memory), ProcessPriority("BelowNormal"), Interval(10000 ms), WidthResolutions([320]), TileWidth(10), TileHeight(10), Qscale(4), JpegQuality(90), ProcessThreads(1)`
Also set per library `EnableTrickplayImageExtraction`.

### Scheduled tasks VERIFIED (`S:Jellyfin.Api/Controllers/ScheduledTasksController.cs`, admin)
- `GET /ScheduledTasks` -> `Name, State, CurrentProgressPercentage, Id, LastExecutionResult, Triggers, Description, Category, IsHidden, Key`
- `GET /ScheduledTasks/{taskId}` ; `POST /ScheduledTasks/Running/{taskId}` (run) ; `DELETE /ScheduledTasks/Running/{taskId}` (stop)
- `POST /ScheduledTasks/{taskId}/Triggers` body = array of `{"Type":"DailyTrigger|WeeklyTrigger|IntervalTrigger|StartupTrigger","TimeOfDayTicks":n,"IntervalTicks":n,"DayOfWeek":"Sunday","MaxRuntimeTicks":n}` (ticks: 1 s = 10,000,000)
- Look up `Id` by `Key`: `RefreshLibrary, RefreshTrickplayImages, RefreshChapterImages, KeyframeExtraction, TaskExtractMediaSegments, OptimizeDatabaseTask, DeleteCacheFiles, DeleteTranscodeFiles, CleanActivityLog, CleanLogFiles, PluginUpdates, RefreshPeople, AudioNormalization, DownloadSubtitles, DownloadLyrics`

### Home screen warm-up VERIFIED (routes; `UserLibraryController`, `ItemsController`, `TvShowsController`, `ImageController`, `UserViewsController`)
- `GET /UserViews?userId=` (old `/Users/{userId}/Views` still routed)
- `GET /Items/Latest?userId=&parentId=&limit=20&fields=&includeItemTypes=&enableImageTypes=&imageTypeLimit=&groupItems=true` (old `/Users/{userId}/Items/Latest`: obsolete, hidden from spec)
- `GET /UserItems/Resume?userId=&limit=&parentId=&mediaTypes=Video` (old `/Users/{userId}/Items/Resume`: obsolete)
- `GET /Shows/NextUp?userId=&limit=&parentId=&fields=&enableResumable=`
- `GET|HEAD /Items/{itemId}/Images/{imageType}?fillWidth=&fillHeight=&maxWidth=&maxHeight=&width=&height=&quality=&tag=&format=&imageIndex=` (`imageType`: Primary, Backdrop, Thumb, Logo, ...). No `[Authorize]` on this route.
- Resized images are cached on disk by size/quality, so warming only helps if the parameters match what clients request (**INFERRED**). Clients choose sizes by screen width. There is no server setting that preloads into RAM; Windows file cache does that once files have been read (**memory**).

## 4. NVIDIA NVENC

Source: `D:docs/general/post-install/transcoding/hardware-acceleration/nvidia.md` and `known-issues.md`. VERIFIED unless tagged.
- Minimum Windows driver **522.25** (stated for 10.11). Consistent with jellyfin-ffmpeg 8.1.3 using nv-codec-headers 12.0.16.1 (https://github.com/jellyfin/jellyfin-ffmpeg/blob/v8.1.3-2/msys2/PKGBUILD/50-mingw-w64-ffnvcodec-headers/PKGBUILD). Use the latest driver.
- Only method on Windows: NVENC (with CUDA/NVDEC). Keep `EnableEnhancedNvdecDecoder: true` (required for Dolby Vision decode).
- Tone mapping: CUDA, works on any NVIDIA GPU with HEVC 10-bit decode, includes DoVi P5. Set `EnableTonemapping: true`.
- AV1 decode: Ampere+. AV1 encode: Ada+. Blackwell (RTX 50) is listed as best quality for H.264/HEVC/AV1. No other RTX 50-specific setting in the docs.
- H.264 10-bit hardware decode: "WIP, not currently enabled in Jellyfin" (will software decode).
- Concurrent NVENC sessions for GeForce: driver 590+ = **12**; 550-58x = 8.
- Suggested for RTX 5060 Ti (**INFERRED** from the above + GPU capability from memory):
  `HardwareAccelerationType:"nvenc"`, `HardwareDecodingCodecs:["h264","hevc","mpeg2video","mpeg4","vc1","vp8","vp9","av1"]`, `EnableHardwareEncoding:true`, `EnableEnhancedNvdecDecoder:true`, `EnableDecodingColorDepth10Hevc:true`, `EnableDecodingColorDepth10Vp9:true`, `EnableDecodingColorDepth10HevcRext:true`, `EnableDecodingColorDepth12HevcRext:true` (RExt support on 50-series: memory), `AllowHevcEncoding:true`, `AllowAv1Encoding:false` (iOS/TV AV1 support varies by device), `EnableTonemapping:true`, `TonemappingAlgorithm:"bt2390"`, `EnableThrottling:true`, `EnableSegmentDeletion:true`.
- Trickplay on GPU: `EnableHwAcceleration:true`, `EnableHwEncoding:true`. NVENC has no MJPEG encoder (**memory**), so `EnableHwEncoding` probably does nothing on NVIDIA.

## 5. Clients

### LG webOS
- **VERIFIED** Official app is in the LG Content Store (https://us.lgappstv.com/main/tvapp/detail?appId=1030579 ; link from https://github.com/jellyfin/jellyfin-webos README). appinfo version 1.2.2.
- **VERIFIED** It is a wrapper that loads the server's jellyfin-web in an iframe, so **server custom CSS applies**.
- **VERIFIED** TVs use the **TV layout, which runs on the Legacy app** (12.0 blog), not the new Modern layout.
- **VERIFIED** Release notes/docs: HDR supported; MKV HDR can have issues on webOS (workaround: client option to remux MKV to MP4; https://github.com/jellyfin/jellyfin-web/issues/4678). 12.0 added DoVi in MKV on webOS 25+. Web profile: webOS direct plays mkv, hevc, ac3/eac3.
- **VERIFIED (ElegantFin README)** Some older webOS versions fail to render newer icon fonts / CSS features.

### Android TV
- **VERIFIED** Native app (latest tag v0.20.3, https://github.com/jellyfin/jellyfin-androidtv). **Custom CSS does not apply**: docs say CSS only affects clients using Jellyfin Web (`D:docs/general/clients/css-customization.md`); the app has no CSS handling. Netflix-style CSS and web home plugins (media bar) will not show there. Whether Home Screen Sections rows appear in native apps: they will not, they are web injection (**INFERRED**).

### iPhone / iPad Safari (`W:src/scripts/browserDeviceProfile.js`, `D:docs/general/clients/codec-support.md`)
- **VERIFIED** Native HLS; fMP4-in-HLS on iOS >= 11. **HEVC goes in fMP4 HLS only, not TS** ("safari doesn't support hevc in TS-HLS"). H.264 in TS or fMP4.
- **VERIFIED** Direct play: MP4/MOV with H.264 8-bit; MP4 with HEVC 8/10-bit; AAC, MP3, AC3, EAC3, FLAC, ALAC; HDR10/HLG/DoVi on HDR devices. H.264 10-bit: not supported on iOS. DTS: not supported (audio transcode).
- MKV: Safari profile enables it only if `canPlayType` says so (VERIFIED code); Safari normally says no, so MKV is remuxed to HLS (cheap, no video re-encode) (**memory**). AV1 only on recent hardware (**memory**). HEVC in MP4 needs the `hvc1` tag (**memory**).
- **VERIFIED** 12.0 added iOS background playback with screen off.
- iOS uses the **Modern layout** by default (**VERIFIED**, 12.0 blog: desktop and mobile).

### PHOTOS: HEIC is not supported (important) VERIFIED
`S:src/Jellyfin.Drawing.Skia/SkiaEncoder.cs` `SupportedInputFormats` = jpeg, jpg, png, dng, webp, gif, bmp, ico, astc, ktx, pkm, wbmp, cr2, nef, arw, svg. **No heic/heif.** `PhotoResolver.IsImageFile` only accepts those extensions, so iPhone `.heic` photos will **not appear** in the library. Scripts should offer HEIC -> JPEG conversion (copies, keep originals).

## 6. Netflix-style themes and home plugins

**Key constraint (VERIFIED):** 12.x has two layouts (Modern = default on desktop/mobile; Legacy = TVs). Server CSS is shared by both. Themes tend to target only one. The theme CDNs (jsDelivr) are unreachable here, so none of the `@import` URLs were fetched or rendered.

| Theme | Last commit | Licence | 12.x status | Layout | Import |
|---|---|---|---|---|---|
| [ElegantFin](https://github.com/lscambo13/ElegantFin) | 2026-11-27 (tag v26.09.05) | GPL-2.0 | README "Tested on 10.11.11"; on v12 requires Display Mode **Legacy**; Modern not fully supported | Legacy (so OK for webOS TV; README says webOS works) | `@import url("https://cdn.jsdelivr.net/gh/lscambo13/ElegantFin@main/Theme/ElegantFin-jellyfin-theme-build-latest-minified.css");` |
| [Netflin](https://github.com/ahza-code/Netflin) (Netflix style) | 2026-11-12 (v1.2.5) | GPL-2.0 | "Jellyfin 12.0+", built for Modern | Modern; **TVs untested**, legacy "not fully supported" | `@import url("https://cdn.jsdelivr.net/gh/ahza-code/Netflin@latest/Theme/Netflin.min.css");` (repo holds `Netflin.css`; `.min.css` relies on jsDelivr auto-minify, INFERRED; prefer pinning `@v1.2.5`) |
| [tashifkhan/jellyfin-netflix-theme](https://github.com/tashifkhan/jellyfin-netflix-theme) | 2026-10-25 (one commit seen) | MIT | tested 12.3 Firefox/Chromium | 12.x web; TV not mentioned | `@import url('https://cdn.jsdelivr.net/gh/tashifkhan/jellyfin-netflix-theme@main/netflix.css');` |
| [NetFin](https://github.com/ya0903/NetFin) | 2026-10-30 (v1.0.2) | MIT | recent commit themes the 12 app bar | claims desktop/phone/TV | `@import url("https://cdn.jsdelivr.net/gh/ya0903/NetFin@main/netfin.css");` |
| [Ultrachromic](https://github.com/CTalvio/Ultrachromic) | 2026-12-08 | MIT | README: "quite old", best-effort; no version matrix | not stated | `@import url('https://cdn.jsdelivr.net/gh/CTalvio/Ultrachromic/presets/monochromic_preset.css');` |
| [JellyFlix](https://github.com/prayag17/JellyFlix) | **2023-03-14, abandoned** | none found | written for 10.8/9.x era | do not use | `@import url("https://cdn.jsdelivr.net/gh/prayag17/JellyFlix@latest/default.css");` |

- All VERIFIED from each repo's README/git log.
- [digodps/jellyfin-themes](https://github.com/digodps/jellyfin-themes) claims 12.x inline `<style>` cannot resolve `@import`. **Doubtful (INFERRED):** browsers honour `@import` in a `<style>` element as long as it comes before all other rules. Keep `@import` lines first; test.
- A self-contained CSS file in the kit (pasted into `CustomCss`, no @import) avoids CDN/internet dependency on TVs.

### Plugins
| Plugin | Last commit | Licence | 12.x | Manifest |
|---|---|---|---|---|
| [Home Screen Sections](https://github.com/IAmParadox27/jellyfin-plugin-home-sections) | 2026-11-29 | GPL-3.0 | csproj builds 12.x (default 12.1.0) | `https://www.iamparadox.dev/jellyfin/plugins/manifest.json` |
| [Media Bar (plugin)](https://github.com/IAmParadox27/jellyfin-plugin-media-bar) | 2026-10-28 | "Don't be a dick" | csproj builds 12.0.0 | same |
| [File Transformation](https://github.com/IAmParadox27/jellyfin-plugin-file-transformation) (dependency) | 2026-09-08 | GPL-3.0 | targets 12.0.0 | same |
| [Plugin Pages](https://github.com/IAmParadox27/jellyfin-plugin-pages) (dependency of HSS) | 2026-09-16 | GPL-3.0 | 12.x | same |
| [MakD/Jellyfin-Media-Bar](https://github.com/MakD/Jellyfin-Media-Bar) (script, not a plugin; edits index.html) | 2026-11-10 (v6.1.5) | "Don't be a dick" | not stated | `https://cdn.jsdelivr.net/gh/MakD/Jellyfin-Media-Bar@6/slideshowpure.js` |
| [Jellyfin Enhanced](https://github.com/n00bcodr/Jellyfin-Enhanced) | 2026-12-22 | GPL-3.0 | 12.x yes (manifest 12.19.0.0, targetAbi 12.0.0.0) | `https://raw.githubusercontent.com/n00bcodr/jellyfin-plugins/main/manifest.json` |

- n00bcodr manifest (VERIFIED, fetched) also has JavaScript Injector 4.2.0.0 and Jellyfin Tweaks 5.2.0.0 for 12.0 ABI.
- Jellyfin Enhanced is a feature pack, not a hero banner / Netflix rows.
- **NOT VERIFIED:** the iamparadox manifest is blocked here, so whether 12.4-loadable builds are published could not be checked. Its READMEs still describe 10.10.7/10.11 and say plugins are "strictly 1 version compatible". The script must check `GET /Packages` and skip gracefully.
- Dependencies (README, VERIFIED): HSS needs File Transformation + Plugin Pages; Media Bar needs File Transformation.
- These are web-only: visible in browsers, iOS Safari and likely webOS (TV behaviour NOT VERIFIED), not the Android TV app.

## 7. Linux test server reachability (from this container)

- `https://repo.jellyfin.org/` -> **403 by proxy (blocked)**. VERIFIED. So no official server tar.gz/.deb.
- `https://github.com/jellyfin/jellyfin/releases/download/v12.4/jellyfin_12.4-amd64.tar.gz` (guessed name) -> **404**. Server releases are not known to attach binaries (memory); asset list could not be read (GitHub API is restricted to session repos).
- `https://github.com/jellyfin/jellyfin-ffmpeg/releases/download/v8.1.3-2/jellyfin-ffmpeg_8.1.3-2_portable_linux64-gpl.tar.xz` -> **302 to release-assets.githubusercontent.com** (HEAD only; body download not tried). This is ffmpeg only, not the server.
- `git clone` of jellyfin/jellyfin and jellyfin-web works. Building from source would need the .NET 10 SDK and npm packages: availability **NOT VERIFIED**.
- Conclusion: no prebuilt Jellyfin server found reachable. Other hosts (Docker registries etc.) were not probed.
- Also blocked here: jellyfin.org, api.jellyfin.org, cdn.jsdelivr.net, www.iamparadox.dev.
