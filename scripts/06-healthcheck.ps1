<#
.SYNOPSIS
    Checks the media server and prints PASS, WARN or FAIL for each point.
.DESCRIPTION
    Read-only: it changes nothing. Use it after the setup, and while you test a TV or a
    phone: play something, run this script, and look at "Playing now". "DirectPlay" is the
    best result. A transcode is fine when it runs on the graphics card.

    The server checks use the web API and work from any PC. The Windows checks (service,
    graphics card, disks, firewall, power plan) run only on Windows, and only make sense
    on the media server PC itself.
    Exit code: 0 = no FAIL, 1 = at least one FAIL.
.PARAMETER SettingsPath
    Settings file. Default: config\settings.json in the kit folder.
.EXAMPLE
    .\06-healthcheck.ps1
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Report for a person at the console.')]
# WhatIf is accepted because all kit scripts have it. This script never changes anything.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Read-only script.')]
[CmdletBinding(SupportsShouldProcess = $true)]
param([string]$SettingsPath)

. (Join-Path (Join-Path $PSScriptRoot 'lib') 'Common.ps1')

$DlnaGuid = '33eba9cd7da14720967fdd7dae7b74a1'
$script:Count = @{ PASS = 0; WARN = 0; FAIL = 0 }

function Write-Check {
    param([ValidateSet('PASS', 'WARN', 'FAIL')][string]$Result, [string]$Name, [string]$Detail)
    $colors = @{ PASS = 'Green'; WARN = 'Yellow'; FAIL = 'Red' }
    $script:Count[$Result]++
    Write-Host "[$Result] " -ForegroundColor $colors[$Result] -NoNewline
    Write-Host ('{0}: {1}' -f $Name, $Detail)
}

# WHY: strict mode throws when a JSON field is absent, and Jellyfin leaves out empty fields.
function Get-Prop {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }
    return $property.Value
}

# WHY: one broken check must not stop the report.
function Invoke-Check {
    param([string]$Name, [scriptblock]$Action)
    try { & $Action }
    catch { Write-Check FAIL $Name $_.Exception.Message }
}

function Read-Jellyfin {
    param([string]$Path)
    Invoke-Jellyfin -Method GET -Path $Path -Settings $settings
}

try { $settings = Get-KitSettings -Path $SettingsPath }
catch { Write-Check FAIL 'Settings file' $_.Exception.Message; exit 1 }
$jf = $settings.jellyfin

# ---------------------------------------------------------------------------
# Server checks (web API)
# ---------------------------------------------------------------------------
Write-Step 'Jellyfin server'
$reachable = $false
$authorized = $false
try {
    $public = Read-Jellyfin '/System/Info/Public'
    $reachable = $true
    $major = $public.Version.Split('.')[0]
    if ($major -eq '12') { Write-Check PASS 'Server' "'$($public.ServerName)' version $($public.Version) at $($jf.url)" }
    else { Write-Check WARN 'Server' "version $($public.Version). This kit was tested with version 12." }
    if (-not $public.StartupWizardCompleted) { Write-Check FAIL 'Start wizard' 'not done. Run 03-configure-jellyfin.ps1 -AdminUser <name>.' }
}
catch { Write-Check FAIL 'Server' $_.Exception.Message }

if ($reachable) {
    if (-not (Get-Prop $jf 'apiKey')) { Write-Check FAIL 'API key' 'is empty in the settings file. Run 03-configure-jellyfin.ps1.' }
    else {
        try {
            $info = Read-Jellyfin '/System/Info'
            $authorized = $true
            Write-Check PASS 'API key' 'is valid'
            if (Get-Prop $info 'HasPendingRestart' $false) { Write-Check WARN 'Restart' 'Jellyfin waits for a restart (Dashboard > Restart).' }
        }
        catch { Write-Check FAIL 'API key' $_.Exception.Message }
    }
}

if ($authorized) {
    # WHY: an empty library usually means a wrong path or missing read rights.
    Invoke-Check 'Libraries' {
        $folders = @(Read-Jellyfin '/Library/VirtualFolders')
        $names = Get-Prop $jf 'libraryNames'
        $plan = @(
            @{ Name = (Get-Prop $names 'movies' 'Movies'); Types = @('Movie') }
            @{ Name = (Get-Prop $names 'shows' 'Shows'); Types = @('Series', 'Episode') }
            @{ Name = (Get-Prop $names 'homeMedia' 'Home Videos & Photos'); Types = @('Video', 'Photo') }
        )
        foreach ($item in $plan) {
            $label = "Library '$($item.Name)'"
            $folder = @($folders | Where-Object { $_.Name -eq $item.Name })
            if ($folder.Count -eq 0) { Write-Check FAIL $label 'does not exist. Run 03-configure-jellyfin.ps1.'; continue }
            $parts = @()
            $sum = 0
            foreach ($type in $item.Types) {
                $number = (Read-Jellyfin "/Items?parentId=$($folder[0].ItemId)&recursive=true&includeItemTypes=$type&limit=0&enableTotalRecordCount=true").TotalRecordCount
                $sum += $number
                $parts += "$number $type"
            }
            $detail = $parts -join ', '
            if ($sum -eq 0) { Write-Check WARN $label "is empty ($detail). Folders: $(@($folder[0].Locations) -join ', ')" }
            elseif (-not $folder[0].LibraryOptions.EnableRealtimeMonitor) { Write-Check WARN $label "$detail. Real-time monitoring is off." }
            else { Write-Check PASS $label $detail }
        }
    }

    # WHY: without the graphics card, one 4K transcode can use the whole processor.
    Invoke-Check 'Hardware acceleration' {
        $encoding = Read-Jellyfin '/System/Configuration/encoding'
        if ($encoding.HardwareAccelerationType -ne 'nvenc') {
            Write-Check FAIL 'Hardware acceleration' "is '$($encoding.HardwareAccelerationType)', should be 'nvenc'. Run 03-configure-jellyfin.ps1."
        }
        elseif (-not $encoding.EnableHardwareEncoding) { Write-Check WARN 'Hardware acceleration' 'is nvenc, but hardware encoding is off.' }
        else { Write-Check PASS 'Hardware acceleration' 'nvenc, hardware encoding on' }
    }

    # WHY: tasks fail silently. This is the place where you see it.
    Invoke-Check 'Tasks' {
        $tasks = @(Read-Jellyfin '/ScheduledTasks')
        foreach ($key in 'RefreshLibrary', 'RefreshTrickplayImages', 'RefreshChapterImages') {
            $task = @($tasks | Where-Object { $_.Key -eq $key })
            if ($task.Count -eq 0) { Write-Check WARN "Task $key" 'was not found'; continue }
            $label = "Task '$($task[0].Name)'"
            $last = Get-Prop $task[0] 'LastExecutionResult'
            if ($task[0].State -ne 'Idle') {
                Write-Check PASS $label ('{0}, {1:N0} percent done' -f $task[0].State.ToLowerInvariant(), [double](Get-Prop $task[0] 'CurrentProgressPercentage' 0))
                continue
            }
            if (-not $last) { Write-Check WARN $label 'has not run yet'; continue }
            # PowerShell 7 gives a date here, 5.1 gives text. This works for both.
            $when = ([datetime]$last.EndTimeUtc).ToLocalTime().ToString('yyyy-MM-dd HH:mm')
            if ($last.Status -eq 'Completed') { Write-Check PASS $label "completed at $when" }
            elseif ($key -eq 'RefreshLibrary' -and $last.Status -eq 'Failed') { Write-Check FAIL $label "failed at $when. $(Get-Prop $last 'ErrorMessage' '')" }
            else { Write-Check WARN $label "$($last.Status) at $when. $(Get-Prop $last 'ErrorMessage' '')" }
        }
    }

    # WHY: this shows if a device plays the file as it is, or if the PC must convert it.
    Invoke-Check 'Playing now' {
        $playing = @(Read-Jellyfin '/Sessions' | Where-Object { Get-Prop $_ 'NowPlayingItem' })
        if ($playing.Count -eq 0) { Write-Check PASS 'Playing now' 'nothing' }
        foreach ($session in $playing) {
            $label = "Playing on $($session.DeviceName) ($($session.Client), user $(Get-Prop $session 'UserName' '-'))"
            $title = $session.NowPlayingItem.Name
            $method = Get-Prop $session.PlayState 'PlayMethod' 'unknown'
            $job = Get-Prop $session 'TranscodingInfo'
            if (-not $job -or $method -eq 'DirectPlay') { Write-Check PASS $label "'$title' - $method"; continue }
            $why = @(Get-Prop $job 'TranscodeReasons' @()) -join ', '
            if (-not $why) { $why = 'not given' }
            if (Get-Prop $job 'IsVideoDirect' $false) {
                Write-Check PASS $label "'$title' - $method. Video is copied, only sound or container is converted. Reason: $why"
                continue
            }
            $gpu = "$(Get-Prop $job 'HardwareAccelerationType' 'none')"
            $detail = "'{0}' - {1} to {2} {3}x{4}, on {5}. Reason: {6}" -f $title, $method, (Get-Prop $job 'VideoCodec' '?'),
                (Get-Prop $job 'Width' '?'), (Get-Prop $job 'Height' '?'), $gpu, $why
            if ($gpu -eq 'none') { Write-Check WARN $label "$detail. This uses the PROCESSOR, not the graphics card." }
            else { Write-Check PASS $label $detail }
        }
    }

    # DLNA is only a fallback, so a missing plugin is no FAIL.
    Invoke-Check 'DLNA plugin' {
        $plugin = @(Read-Jellyfin '/Plugins' | Where-Object { "$($_.Id)".Replace('-', '') -eq $DlnaGuid })
        $states = @($plugin | ForEach-Object { $_.Status })
        if ($plugin.Count -eq 0) { Write-Check WARN 'DLNA plugin' 'is not installed (needed only for TVs without the Jellyfin app)' }
        elseif ($states -contains 'Active') { Write-Check PASS 'DLNA plugin' 'is active' }
        elseif ($states -contains 'Restart') { Write-Check WARN 'DLNA plugin' 'is installed and starts after a Jellyfin restart' }
        else { Write-Check WARN 'DLNA plugin' "has state '$($states -join ', ')'" }
    }
}

# ---------------------------------------------------------------------------
# Windows checks
# ---------------------------------------------------------------------------
Write-Host ''
if (-not (Test-IsWindows)) { Write-Step 'Windows checks - skipped, this is not Windows' }
elseif (@('localhost', '127.0.0.1', '[::1]', [System.Environment]::MachineName) -notcontains ([uri]$jf.url).Host) {
    Write-Step 'Windows checks - skipped, Jellyfin runs on another PC. Run this script there.'
}
else {
    Write-Step 'Windows PC'

    Invoke-Check 'Jellyfin process' {
        $service = Get-Service -Name 'JellyfinServer' -ErrorAction SilentlyContinue
        $process = @(Get-Process -Name 'jellyfin' -ErrorAction SilentlyContinue)
        if ($service -and "$($service.Status)" -eq 'Running') { Write-Check PASS 'Jellyfin process' 'Windows service is running' }
        elseif ($process.Count -gt 0) { Write-Check PASS 'Jellyfin process' 'tray app is running (it starts only after you log in)' }
        else { Write-Check FAIL 'Jellyfin process' 'is not running' }
    }

    # WHY: if nvidia-smi does not work, the driver is missing and transcoding will fail too.
    Invoke-Check 'Graphics card' {
        $tool = Get-Command 'nvidia-smi.exe' -ErrorAction SilentlyContinue
        if (-not $tool) { Write-Check FAIL 'Graphics card' 'nvidia-smi was not found. Install the NVIDIA driver.'; return }
        # PowerShell 5.1 stops on any error text of a program unless this is "Continue".
        $ErrorActionPreference = 'Continue'
        $lines = @(& $tool.Source '--query-gpu=name,driver_version,utilization.encoder,utilization.decoder,memory.used,memory.total' '--format=csv,noheader,nounits' 2>&1)
        if ($LASTEXITCODE -ne 0) { Write-Check FAIL 'Graphics card' "nvidia-smi failed: $($lines -join ' ')"; return }
        foreach ($line in $lines) {
            $f = @("$line" -split '\s*,\s*')
            if ($f.Count -lt 6) { continue }
            Write-Check PASS 'Graphics card' ('{0}, driver {1}, encoder {2} %, decoder {3} %, memory {4} of {5} MB' -f $f[0], $f[1], $f[2], $f[3], $f[4], $f[5])
        }
    }

    # WHY: a full SSD stops the database and every transcode.
    Invoke-Check 'Disk space' {
        $done = @{}
        $places = @(
            @{ Label = 'Jellyfin data'; Path = $jf.dataDir; Fail = 5; Warn = 20 }
            @{ Label = 'Transcoding'; Path = $jf.transcodeDir; Fail = 5; Warn = 20 }
        )
        foreach ($path in @($settings.media.moviesDir, $settings.media.showsDir) + @($settings.media.homeMediaDirs)) {
            $places += @{ Label = 'Media'; Path = $path; Fail = 1; Warn = 20 }
        }
        foreach ($place in $places) {
            $drive = Get-DriveInfoForPath -Path $place.Path
            $key = "$($place.Label) $($drive.DriveLetter)"
            if ($done.ContainsKey($key)) { continue }
            $done[$key] = $true
            $label = "$($place.Label) drive $($drive.DriveLetter):"
            if ($null -eq $drive.FreeGB) { Write-Check FAIL $label "cannot be read ($($place.Path)). Is the disk connected?" }
            elseif ($drive.FreeGB -lt $place.Fail) { Write-Check FAIL $label "only $($drive.FreeGB) GB free" }
            elseif ($drive.FreeGB -lt $place.Warn) { Write-Check WARN $label "only $($drive.FreeGB) GB free" }
            elseif ($place.Label -ne 'Media' -and $drive.MediaType -eq 'HDD') { Write-Check WARN $label "$($drive.FreeGB) GB free, but it is a hard disk. An SSD is much faster." }
            else { Write-Check PASS $label "$($drive.FreeGB) GB free ($($drive.MediaType))" }
        }
    }

    # WHY: without the rules, TVs and phones cannot reach the server.
    Invoke-Check 'Firewall' {
        $rules = @(Get-NetFirewallRule -Group 'Home Media Server' -ErrorAction SilentlyContinue | Where-Object { "$($_.Enabled)" -eq 'True' })
        if ($rules.Count -gt 0) { Write-Check PASS 'Firewall' "$($rules.Count) rule(s) in group 'Home Media Server'" }
        else { Write-Check FAIL 'Firewall' "no rules in group 'Home Media Server'. Run 02-windows-tuning.ps1." }
        $public = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { "$($_.NetworkCategory)" -eq 'Public' })
        if ($public.Count -gt 0) { Write-Check WARN 'Network type' "'$($public[0].Name)' is set to Public. The firewall rules work only on a Private network." }
    }

    # WHY: a sleeping hard disk needs 5 to 10 seconds before the first picture or video comes.
    Invoke-Check 'Power plan' {
        $ErrorActionPreference = 'Continue'
        $text = @(& powercfg.exe /qh SCHEME_CURRENT SUB_DISK DISKIDLE 2>&1) -join "`n"
        # The last two hex numbers are always: value on mains power, then on battery.
        $found = [regex]::Matches($text, '0x[0-9a-fA-F]{8}')
        if ($LASTEXITCODE -ne 0 -or $found.Count -lt 2) { Write-Check WARN 'Power plan' 'the disk timeout could not be read'; return }
        $seconds = [Convert]::ToUInt32($found[$found.Count - 2].Value, 16)
        if ($seconds -eq 0) { Write-Check PASS 'Power plan' 'hard disk never turns off' }
        else { Write-Check WARN 'Power plan' ('hard disk turns off after {0:N0} minutes. Run 02-windows-tuning.ps1.' -f ($seconds / 60)) }
    }
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host "Result: $($script:Count.PASS) PASS, $($script:Count.WARN) WARN, $($script:Count.FAIL) FAIL"
if ($script:Count.FAIL -gt 0) { exit 1 }
exit 0
