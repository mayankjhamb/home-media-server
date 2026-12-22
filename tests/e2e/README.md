# End-to-end test on Windows

This test runs the whole kit on a real Windows machine: install, tuning, organizer, Jellyfin set-up, HEIC photos, warm cache, backup and healthcheck.
GitHub runs it on every push, once with Windows PowerShell 5.1 and once with PowerShell 7.
It makes its own small test videos and photos. It never looks at your own files.

## What it does not test

- **No graphics card.** NVENC, tone mapping and the speed of transcoding are not tested. The settings are only written and read back. Video is converted by the processor.
- **No TVs or phones.** Nobody plays anything on a real device, and DLNA discovery over a home network is not tested. The test only checks that the DLNA plugin is active.
- **No restart without login** (only by hand, see below).
- **No real, big, messy library.** There are about 20 small files. Wrong guesses of the organizer on your own names are not found here.
- **Not Windows 11.** GitHub uses Windows Server. Power settings and `winget` can behave differently on a home PC.
- ImageMagick is already on the GitHub machine, so its installation is not tested there.

So a green run is a good sign, but still follow the "First run on the real PC" list in the [install guide](../../docs/01-install-guide.md). Copy your photos to a second disk first.

## Read the result

On GitHub open **Actions**, then the run, then **Summary**.

| Result | Meaning |
|---|---|
| PASS | All checks were good |
| FAIL | At least one check was wrong. The table "Failed checks" shows what was expected and what came |
| EXPECTEDFAIL | The script reports a problem which is normal here, for example no NVIDIA card |
| SKIP | Could not run. The reason is next to it, often an earlier FAIL |

Look at the **first** FAIL first. Later ones often come from it.
"INSTALL MODE" in the notes says if the silent install made a Windows service or the tray app.

Every command has its own log file. Download `e2e-powershell` or `e2e-pwsh` at the bottom of the Summary page:

- `driver.log`: everything in order.
- `NNN-name.log`: full output of one command. The table names the file.
- `jellyfin-log`, `organizer-journal`, `kit-state`: files of Jellyfin, the organizer and the scripts.

## Run it by hand

**Only on a spare virtual machine. Never on your media PC.**
It installs programs, changes power and firewall settings, and does not clean up.

1. Install Windows 11 in a virtual machine, with internet, Python 3.11 or newer, and 10 GB free on `C:`.
2. Make a snapshot.
3. Copy the kit into it, without your `config\settings.json`.
4. Open PowerShell as Administrator in the kit folder and run:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\e2e\Run-E2E.ps1 -IUnderstandThisChangesTheMachine
   ```
5. The logs are in `C:\hms\logs`.
6. Go back to the snapshot before the next run. For PowerShell 7 use `pwsh` in place of `powershell`.

The test stops at once if it finds Jellyfin, a real `settings.json` or the folder `C:\hms`.

Add `-RebootTest` to restart the machine at the end. Do not log in for 15 minutes, then read `C:\hms\reboot-test.txt`. It must say `PASS` and `Logged in: nobody`.

## Files

- `Run-E2E.ps1`: the test. `lib\E2E-Helpers.ps1`: its helper functions.
- `Test-Scripts.ps1`: checks all scripts for syntax errors without running them.
- `fixtures\sample.heic`: a small made-up HEIC picture.
- `..\windows_file_times.py`: needed for the organizer's own tests on Windows. Run them from the kit folder:
  ```powershell
  python -m pip install -r organizer\requirements.txt
  $env:PYTHONPATH = 'tests'
  python -m pytest -p windows_file_times organizer\tests
  ```
