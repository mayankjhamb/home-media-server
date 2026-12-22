# Changelog

All important changes to this kit are written here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the version numbers follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - Unreleased

First release. The kit turns a spare Windows 11 PC into a Jellyfin 12.4 media server for the home network.
It is tested on GitHub's Windows Server machine, but not yet on a home Windows 11 PC. See "Tested and not tested" in `README.md`.

### Added

- Release zip: `home-media-server-<version>.zip` with a SHA-256 file, built by `tools/build-release.sh`.
  It holds only what a home user needs: `README.md`, `LICENSE`, `CHANGELOG.md`, `scripts/`, `config/`, `organizer/`, `theme/` and `docs/`.
- PowerShell scripts in `scripts/`. They work in Windows PowerShell 5.1 and PowerShell 7, support `-WhatIf`, and are safe to run again.
  - `00-preflight.ps1` checks if the PC is ready. It changes nothing.
  - `01-install.ps1` installs Jellyfin with `winget` or from an installer file, makes the data, cache and transcode folders, and sets the service to start with the PC. It can also install Python and ImageMagick.
  - `02-windows-tuning.ps1` stops the PC and the hard disk from sleeping, and opens the firewall for Jellyfin on the home ("Private") network only. Defender exclusions are optional.
  - `03-configure-jellyfin.ps1` sets up libraries, GPU transcoding (NVENC), tasks, DLNA, the theme and users through the Jellyfin web API.
  - `04-warm-cache.ps1` preloads the home screen and posters, so they open fast on TVs, iPhones and iPads. It can register a daily task.
  - `05-backup.ps1` saves the Jellyfin settings and database to a zip file and keeps the newest ones. It can register a weekly task. It does not back up media files.
  - `06-healthcheck.ps1` checks the server and prints PASS, WARN or FAIL for each point. It changes nothing.
  - `07-convert-heic.ps1` makes a `.jpg` copy of every iPhone `.heic`/`.heif` photo, so Jellyfin can show it. Originals are never changed.
- Settings in `config/`: `settings.example.json` to copy and fill in, naming rules for files, and a reference of the transcoding values.
- Media organizer in `organizer/` (Python). It sorts films and TV shows into the folders Jellyfin needs, with `scan`, `apply` and `undo`.
  It never deletes or overwrites a file, shows the full plan first, and writes every move to a journal.
- Theme in `theme/`: `netflix.css`, an original dark look for the Jellyfin web interface, with screenshots.
- Guides in `docs/`: install guide, set-up of TVs, iPhone and iPad, performance tuning, and troubleshooting.

[1.0.0]: https://github.com/mayankjhamb/home-media-server/releases/tag/v1.0.0
