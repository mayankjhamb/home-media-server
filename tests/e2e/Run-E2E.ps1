<#
.SYNOPSIS
    Runs the whole kit on a throwaway Windows machine and reports pass or fail for each step.
.DESCRIPTION
    THIS CHANGES THE MACHINE: it installs Jellyfin (and maybe ImageMagick), changes power and
    firewall settings, sets the network to Private and creates and removes scheduled tasks.
    Use it only on a CI runner or on a spare virtual machine with a snapshot.

    It makes its own small media tree below -WorkRoot and never looks at your own folders.
    It refuses to run when this kit folder has a real config\settings.json, when -WorkRoot
    already exists, or when Jellyfin is already installed.

    The kit scripts run as child processes in the SAME PowerShell that runs this file, so start
    it once with powershell.exe (5.1) and once, on a clean machine, with pwsh.exe (7).
    One failed check never stops the run. A step is skipped only when it cannot work at all.
    Exit code: 0 = no FAIL, 1 = at least one FAIL, 2 = refused to start.
.PARAMETER IUnderstandThisChangesTheMachine
    Needed outside CI.
.PARAMETER WorkRoot
    New folder for all test data. Default: C:\hms. Keep it short (path length) and on an NTFS drive.
.PARAMETER LogDir
    Folder for the logs. Default: <WorkRoot>\logs.
.PARAMETER JellyfinVersion
    Version to install.
.PARAMETER ForceInstallerFile
    Do not use winget, even when it is there. The step "01-install with winget" is skipped. The next
    step downloads the Jellyfin installer from https://repo.jellyfin.org , checks it and gives it to
    01-install.ps1 with -InstallerPath. Use it to test the way a PC without winget takes.
.PARAMETER ExpectedEdition
    "Desktop" (Windows PowerShell 5.1) or "Core" (PowerShell 7). Fails when the wrong one runs.
.PARAMETER RebootTest
    At the very end: restart this PC and check, without a login, that Jellyfin answers.
    Read <WorkRoot>\reboot-test.txt afterwards. Not possible on a CI runner.
.PARAMETER JellyfinUrl
    Only for work on this test itself, on Linux: use this empty Jellyfin server. All steps that need Windows are skipped.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\e2e\Run-E2E.ps1 -IUnderstandThisChangesTheMachine
#>
[CmdletBinding()]
param(
    [switch]$IUnderstandThisChangesTheMachine,
    [string]$WorkRoot,
    [string]$LogDir,
    [string]$JellyfinVersion = '12.4',
    [switch]$ForceInstallerFile,
    [ValidateSet('', 'Desktop', 'Core')][string]$ExpectedEdition = '',
    [switch]$RebootTest,
    [string]$JellyfinUrl = 'http://localhost:8096'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
# The helper file sets $script:LogDir, which is the same variable as the -LogDir parameter here.
# Keep the wanted folder under another name first.
$WantedLogDir = $LogDir
. (Join-Path (Join-Path $PSScriptRoot 'lib') 'E2E-Helpers.ps1')

# ---------------------------------------------------------------------------
# Refuse to run in the wrong place
# ---------------------------------------------------------------------------
$KitRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$SettingsFile = Join-Path (Join-Path $KitRoot 'config') 'settings.json'
$ServiceName = 'JellyfinServer'
$OnWindows = Test-OnWindows
if (-not $WorkRoot) {
    if ($OnWindows) { $WorkRoot = "$env:SystemDrive\hms" } else { $WorkRoot = '/tmp/hms' }
}
$WorkRoot = [System.IO.Path]::GetFullPath($WorkRoot)

$refuse = @()
if (-not $IUnderstandThisChangesTheMachine -and $env:CI -ne 'true') {
    $refuse += 'This test installs software and changes power and firewall settings. Use a spare virtual machine and add -IUnderstandThisChangesTheMachine.'
}
# (On Linux the test server already keeps its data there.)
if ($OnWindows -and (Test-Path -LiteralPath $WorkRoot)) { $refuse += "$WorkRoot already exists. Delete it or give another -WorkRoot." }
if ((Test-Path -LiteralPath $SettingsFile) -and [System.IO.File]::ReadAllText($SettingsFile) -notmatch '"_e2e"') {
    $refuse += "$SettingsFile exists and was not made by this test. Use a fresh copy of the kit."
}
if ($OnWindows -and ((Get-Service -Name $ServiceName -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Jellyfin')))) {
    $refuse += 'Jellyfin is already installed here. This test needs a clean machine (go back to the snapshot).'
}
if ($refuse.Count -gt 0) {
    foreach ($text in $refuse) { Write-Host "[REFUSED] $text" -ForegroundColor Red }
    exit 2
}

$null = New-Item -ItemType Directory -Path $WorkRoot -Force
$LogDir = $WantedLogDir
if (-not $LogDir) { $LogDir = Join-Path $WorkRoot 'logs' }
$null = New-Item -ItemType Directory -Path $LogDir -Force
$script:LogDir = (Get-Item -LiteralPath $LogDir).FullName

# ---------------------------------------------------------------------------
# Shared values
# ---------------------------------------------------------------------------
$Shell = (Get-Process -Id $PID).Path
$MediaRoot = Join-Path $WorkRoot 'media'
$SsdRoot = Join-Path $WorkRoot 'ssd'
$P = @{
    Movies    = Join-Path $MediaRoot 'Movies'
    Shows     = Join-Path $MediaRoot 'Shows'
    HomeVideo = Join-Path $MediaRoot 'Home Videos'
    Photos    = Join-Path $MediaRoot 'Photos'
    Review    = Join-Path $MediaRoot '_Review'
    Journal   = Join-Path $MediaRoot '_OrganizerJournal'
    Data      = Join-Path $SsdRoot 'JellyfinData'
    Cache     = Join-Path (Join-Path $SsdRoot 'JellyfinData') 'cache'
    Transcode = Join-Path (Join-Path $SsdRoot 'JellyfinData') 'transcodes'
    Backup    = Join-Path $SsdRoot 'JellyfinBackup'
    Temp      = Join-Path $WorkRoot 'tmp'
}
$KeepLast = 2
$LibraryNames = @{ Movies = 'Movies'; Shows = 'Shows'; HomeMedia = 'Home Videos & Photos' }
$AdminName = 'admin'
$DlnaGuid = '33eba9cd7da14720967fdd7dae7b74a1'
$FirewallGroup = 'Home Media Server'
$WarmTask = 'Home Media Server - Warm cache'
$BackupTask = 'Home Media Server - Jellyfin backup'
# A new password per run. The child process reads it from the environment, so it is not in any log.
$env:HMS_E2E_PASSWORD = 'E2e-' + [guid]::NewGuid().ToString('N')
$SecurePassword = '(New-Object System.Net.NetworkCredential('''', $env:HMS_E2E_PASSWORD)).SecurePassword'

# What earlier steps delivered. Later steps ask for these with -Needs.
$script:Have = @{ Settings = $false; Jellyfin = $false; Service = $false; Python = $false; Media = $false; Organized = $false; Configured = $false; Magick = $false }
# Values that steps hand to later steps.
$Ctx = @{ Ffmpeg = $null; Ffprobe = $null; Python = $null; RealClips = $false; Original = @(); Applied = @(); PowerBefore = @{}; PlanFile = $null; HevcPath = $null }

# ---------------------------------------------------------------------------
# Helpers that know the kit
# ---------------------------------------------------------------------------
# The way a user runs it, plus -NonInteractive: a question gives an error instead of a hang.
function Invoke-Kit {
    param([string]$Script, [string[]]$Arguments = @(), [int]$TimeoutSeconds = 300, [string]$Title)
    if (-not $Title) { $Title = "$Script $($Arguments -join ' ')" }
    $file = Join-Path (Join-Path $KitRoot 'scripts') $Script
    $run = Invoke-Program -Title $Title -File $Shell -TimeoutSeconds $TimeoutSeconds -WorkingDirectory $KitRoot `
        -Arguments (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $file) + $Arguments)
    Assert-NoCrash $run
    return $run
}

# "-File" can only pass text, and -AdminPassword is a SecureString. So this one uses "-Command".
# 99 stays when the script could not even start.
function Invoke-KitWithPassword {
    param([string]$Script, [string]$Arguments, [int]$TimeoutSeconds = 600, [string]$Title)
    $file = Join-Path (Join-Path $KitRoot 'scripts') $Script
    $command = "`$global:LASTEXITCODE = 99; & '{0}' {1}; exit `$global:LASTEXITCODE" -f $file.Replace("'", "''"), $Arguments
    $run = Invoke-Program -Title $Title -File $Shell -TimeoutSeconds $TimeoutSeconds -WorkingDirectory $KitRoot `
        -Arguments @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $command)
    Assert-NoCrash $run
    return $run
}

function Assert-Exit {
    param($Run, [int]$Code = 0)
    Assert-That "$($Run.Title): exit code $Code" ($Run.ExitCode -eq $Code) $Code "$($Run.ExitCode), last lines: $(Get-Tail $Run.Output 4)"
}

function Read-Settings { return ([System.IO.File]::ReadAllText($SettingsFile) | ConvertFrom-Json) }

# Raw text of an API answer. Checked for the 5.1 array bug before it is parsed.
function Get-ApiText {
    param([string]$Path, [string]$Method = 'GET')
    $headers = @{ Authorization = 'MediaBrowser Token="{0}"' -f (Read-Settings).jellyfin.apiKey }
    $answer = Invoke-WebRequest -Uri ($JellyfinUrl + $Path) -Method $Method -Headers $headers -UseBasicParsing -TimeoutSec 60
    if ($null -eq $answer.Content) { return '' }
    if ($answer.Content -is [byte[]]) { return $script:Utf8.GetString($answer.Content) }
    # 5.1 may read the text with the wrong code page, so decode the bytes again.
    if ($answer.RawContentStream) { return $script:Utf8.GetString($answer.RawContentStream.ToArray()) }
    return $answer.Content
}

function Get-Api {
    param([string]$Path)
    $value = Get-ApiText $Path | ConvertFrom-Json
    # Lists are unrolled here: callers wrap the call in @().
    return $value
}

function Get-Field {
    param($Object, [string]$Name)
    if ($null -eq $Object -or $null -eq $Object.PSObject.Properties[$Name]) { return $null }
    return $Object.$Name
}

# Windows PowerShell 5.1 can write a list as {"value":[...],"Count":n}. The server would keep junk.
function Assert-RealArray {
    param([string]$Name, [string]$Json)
    Assert-NoMatch "$Name has no 5.1 array damage" '"value"\s*:\s*\[[^\]]*\]\s*,\s*"Count"' $Json
}

function Get-PublicInfo {
    try { return Invoke-RestMethod -Uri "$JellyfinUrl/System/Info/Public" -TimeoutSec 5 }
    catch { return $null }
}

function Wait-Jellyfin {
    param([int]$Seconds = 180)
    $end = (Get-Date).AddSeconds($Seconds)
    do {
        $info = Get-PublicInfo
        if ($info -and (Get-Field $info 'Version')) { return $info }
        Start-Sleep -Seconds 2
    } while ((Get-Date) -lt $end)
    return $null
}

function Test-PortOpen {
    $client = New-Object System.Net.Sockets.TcpClient
    try { $client.Connect('127.0.0.1', ([uri]$JellyfinUrl).Port); return $true }
    catch { return $false }
    finally { $client.Dispose() }
}

function Get-RegistryText {
    param([string]$Key, [string]$Name)
    $item = Get-ItemProperty -LiteralPath $Key -ErrorAction SilentlyContinue
    return "$(Get-Field $item $Name)"
}

# Everything that a second run of 01-install.ps1 must leave alone.
function Get-InstallSnapshot {
    $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
    $lines = @(
        "AppParameters=$(Get-RegistryText "$key\Parameters" 'AppParameters')"
        "Start=$(Get-RegistryText $key 'Start')"
        "DelayedAutostart=$(Get-RegistryText $key 'DelayedAutostart')"
        "Account=$(Get-RegistryText $key 'ObjectName')"
        "DataFolder=$(Get-RegistryText 'HKLM:\SOFTWARE\WOW6432Node\Jellyfin\Server' 'DataFolder')"
        "JellyfinPid=$(@(Get-Process -Name 'jellyfin' -ErrorAction SilentlyContinue | ForEach-Object { $_.Id } | Sort-Object) -join ',')"
    )
    foreach ($folder in $P.Data, $P.Cache, $P.Transcode) {
        if (Test-Path -LiteralPath $folder) { $lines += "Rights of ${folder}=$((Get-Acl -LiteralPath $folder).Sddl)" }
    }
    return $lines
}

# Value on mains power per setting, or '' when Windows does not show it (common in virtual machines).
function Get-PowerValue {
    $settings = [ordered]@{
        Sleep     = @('SUB_SLEEP', 'STANDBYIDLE')
        Hibernate = @('SUB_SLEEP', 'HIBERNATEIDLE')
        Disk      = @('SUB_DISK', 'DISKIDLE')
        Usb       = @('2a737441-1930-4402-8d77-b2bebba308a3', '48e6b7a6-50f5-4782-a5d4-53bb8f07e226')
    }
    $result = [ordered]@{}
    foreach ($name in $settings.Keys) {
        $run = Invoke-Program -Title "powercfg-$name" -File 'powercfg.exe' -Arguments (@('/qh', 'SCHEME_CURRENT') + $settings[$name]) -Quiet
        $found = [regex]::Matches($run.Output, '0x[0-9a-fA-F]{8}')
        $result[$name] = ''
        if ($run.ExitCode -eq 0 -and $found.Count -ge 2) { $result[$name] = "$([Convert]::ToUInt32($found[$found.Count - 2].Value, 16))" }
    }
    return $result
}

function Get-KitFirewallRule { return @(Get-NetFirewallRule -Group $FirewallGroup -ErrorAction SilentlyContinue) }

function Assert-FirewallRule {
    $rules = @(Get-KitFirewallRule)
    Assert-Equal 'exactly three firewall rules (no duplicates)' 3 $rules.Count
    $seen = @(foreach ($rule in $rules) {
            $port = $rule | Get-NetFirewallPortFilter
            $address = $rule | Get-NetFirewallAddressFilter
            '{0} {1} {2} {3} {4} {5} {6}' -f $port.Protocol, (@($port.LocalPort) -join ','), $rule.Direction, $rule.Action, $rule.Enabled, $rule.Profile, (@($address.RemoteAddress) -join ',')
        }) | Sort-Object
    $wanted = @('TCP 8096 Inbound Allow True Private LocalSubnet', 'UDP 1900 Inbound Allow True Private LocalSubnet', 'UDP 7359 Inbound Allow True Private LocalSubnet')
    Assert-Equal 'ports, profile Private and remote address LocalSubnet' $wanted @($seen)
}

function Assert-PowerOff {
    $now = Get-PowerValue
    foreach ($name in $now.Keys) {
        if ($now[$name] -eq '') { Write-Info "power value $name is not visible on this machine, not checked" }
        else { Assert-Equal "power: $name is 0 (never)" '0' $now[$name] }
    }
}

# Runs a scheduled task now and waits for its end. Returns the result code.
function Invoke-TaskNow {
    param([string]$Name, [int]$TimeoutSeconds = 600)
    $before = (Get-ScheduledTaskInfo -TaskName $Name).LastRunTime
    Start-ScheduledTask -TaskName $Name -ErrorAction Stop
    $end = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $end) {
        Start-Sleep -Seconds 3
        $state = "$((Get-ScheduledTask -TaskName $Name).State)"
        $info = Get-ScheduledTaskInfo -TaskName $Name
        # 267009 = still running, 267011 = has not run yet.
        if ($state -ne 'Running' -and $state -ne 'Queued' -and @(267009, 267011) -notcontains $info.LastTaskResult -and $info.LastRunTime -ne $before) { return $info.LastTaskResult }
    }
    return "still '$state' after $TimeoutSeconds s, result $($info.LastTaskResult)"
}

# Starts a Jellyfin task by its key (when -Start) and waits until it is idle.
function Wait-JellyfinTask {
    param([string]$Key, [switch]$Start, [int]$TimeoutSeconds = 600)
    $task = @(Get-Api '/ScheduledTasks' | Where-Object { $_.Key -eq $Key })[0]
    $before = "$(Get-Field (Get-Field $task 'LastExecutionResult') 'EndTimeUtc')"
    if ($Start) { $null = Get-ApiText "/ScheduledTasks/Running/$($task.Id)" 'POST'; Start-Sleep -Seconds 1 }
    $end = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Seconds 2
        $task = @(Get-Api '/ScheduledTasks' | Where-Object { $_.Key -eq $Key })[0]
        $last = Get-Field $task 'LastExecutionResult'
        if ($task.State -eq 'Idle' -and $last -and (-not $Start -or "$($last.EndTimeUtc)" -ne $before)) { return $last.Status }
    } while ((Get-Date) -lt $end)
    return "still $($task.State) after $TimeoutSeconds s"
}

function Get-FileCount {
    param([string]$Folder)
    if (-not (Test-Path -LiteralPath $Folder)) { return 0 }
    return @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue).Count
}

function Get-MediaListing { return @(Get-TreeListing -Root $MediaRoot -Exclude @('_OrganizerJournal')) }

function Invoke-Organizer {
    param([string[]]$Arguments, [string]$Title, [int]$TimeoutSeconds = 300)
    $run = Invoke-Program -Title $Title -File $Ctx.Python -Arguments (@('organize.py') + $Arguments) -WorkingDirectory (Join-Path $KitRoot 'organizer') -TimeoutSeconds $TimeoutSeconds
    Assert-NoCrash $run
    return $run
}

function Get-NewestFile {
    param([string]$Folder, [string]$Filter)
    # Sorted by time, because "plan-...-2.json" (two in one second) sorts before "plan-....json".
    $file = Get-ChildItem -LiteralPath $Folder -Filter $Filter -File | Sort-Object LastWriteTimeUtc, Name | Select-Object -Last 1
    if (-not $file) { throw "No $Filter in $Folder" }
    return $file.FullName
}

function Get-PlanMove {
    $plan = [System.IO.File]::ReadAllText($Ctx.PlanFile) | ConvertFrom-Json
    return @($plan.moves | Where-Object { $_ })
}

function ConvertTo-MediaPath {
    param([string]$Relative)
    return Join-Path $MediaRoot ($Relative.Replace('\', [string][System.IO.Path]::DirectorySeparatorChar))
}

# Names with other letters, written as codes because this file must stay plain ASCII.
$Amelie = 'Am' + [char]0x00E9 + 'lie'
$Dangal = -join ([char[]](0x0926, 0x0902, 0x0917, 0x0932))
# Filled in by the media step: about 235 characters in total.
$DeepFolder = ''

# ---------------------------------------------------------------------------
# Steps
# ---------------------------------------------------------------------------
Invoke-Step 'About this machine' {
    Write-Info "PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)), $Shell"
    if ($ExpectedEdition) { Assert-Equal 'the wanted PowerShell runs this test' $ExpectedEdition $PSVersionTable.PSEdition }
    if ($OnWindows) {
        $os = Get-CimInstance Win32_OperatingSystem
        Write-Info "$($os.Caption), build $($os.BuildNumber), language $((Get-Culture).Name)"
        $drive = New-Object System.IO.DriveInfo($WorkRoot.Substring(0, 1))
        Write-Info "Work folder $WorkRoot on $($drive.DriveFormat), $([math]::Round($drive.AvailableFreeSpace / 1GB)) GB free"
        Assert-Equal 'the work folder is on NTFS, like the real media disk' 'NTFS' $drive.DriveFormat
        $winget = Get-Command winget -ErrorAction SilentlyContinue
        if ($winget) { Write-Info "winget: $($winget.Source)" } else { Write-Info 'winget: not found' }
        $magick = Get-Command magick -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($magick) { Write-Info "ImageMagick before the test: $($magick.Path)" }
        $me = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
        Assert-That 'running as Administrator' ($me.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator))
        foreach ($item in @(Get-NetConnectionProfile -ErrorAction SilentlyContinue)) { Write-Info "network '$($item.Name)' is $($item.NetworkCategory)" }
    }
    foreach ($name in 'python', 'python3', 'py') {
        if ($Ctx.Python) { break }
        $command = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $command) { continue }
        $run = Invoke-Program -Title "$name-version" -File $command.Path -Arguments @('--version') -Quiet
        if ($run.Output -match 'Python (\d+\.\d+)' -and [version]$Matches[1] -ge [version]'3.11') { $Ctx.Python = $command.Path; Write-Info "$($run.StdOut.Trim()): $($command.Path)" }
    }
    Assert-That 'Python 3.11 or newer is on PATH' ([bool]$Ctx.Python)
    $Have.Python = [bool]$Ctx.Python
}

Invoke-Step 'Make folders and settings.json' {
    foreach ($folder in $MediaRoot, $SsdRoot, $P.HomeVideo, $P.Photos, $P.Temp) { $null = New-Item -ItemType Directory -Path $folder -Force }
    $settings = [System.IO.File]::ReadAllText((Join-Path (Join-Path $KitRoot 'config') 'settings.example.json')) | ConvertFrom-Json
    $settings.media.scanRoots = @($MediaRoot)
    $settings.media.moviesDir = $P.Movies
    $settings.media.showsDir = $P.Shows
    $settings.media.homeMediaDirs = @($P.HomeVideo, $P.Photos)
    $settings.media.reviewDir = $P.Review
    $settings.media.journalDir = $P.Journal
    $settings.jellyfin.url = $JellyfinUrl
    $settings.jellyfin.dataDir = $P.Data
    $settings.jellyfin.cacheDir = $P.Cache
    $settings.jellyfin.transcodeDir = $P.Transcode
    $settings.backup.targetDir = $P.Backup
    $settings.backup.keepLast = $KeepLast
    # Marks the file as ours. The scripts ignore names that start with "_".
    $settings | Add-Member -MemberType NoteProperty -Name '_e2e' -Value 'made by tests/e2e/Run-E2E.ps1'
    [System.IO.File]::WriteAllText($SettingsFile, (ConvertTo-Json -InputObject $settings -Depth 10), $script:Utf8)
    $back = Read-Settings
    Assert-Equal 'scanRoots is a list with one folder' @($MediaRoot) @($back.media.scanRoots)
    Assert-Equal 'homeMediaDirs is a list with two folders' @($P.HomeVideo, $P.Photos) @($back.media.homeMediaDirs)
    $Have.Settings = $true
}

Invoke-Step '00-preflight (GPU checks may fail here)' -Needs Settings -WindowsOnly {
    $run = Invoke-Kit '00-preflight.ps1'
    Assert-NoMatch 'no check broke with "Could not check"' 'Could not check:.{0,200}' ([regex]::Replace($run.Output, '\s+', ' '))
    Assert-Match 'the result table is printed' 'Settings file' $run.Output
    Assert-That 'exit code is 0 or 1' (@(0, 1) -contains $run.ExitCode) '0 or 1' $run.ExitCode
    if ($run.ExitCode -eq 1) { Set-ExpectedFail 'exit code 1 is normal without an NVIDIA card' }
}

Invoke-Step '01-install -WhatIf installs nothing' -Needs Settings -WindowsOnly {
    $run = Invoke-Kit '01-install.ps1' @('-Version', $JellyfinVersion, '-WhatIf')
    Assert-Exit $run
    Assert-Match 'says that nothing was changed' 'nothing was changed' $run.Output
    Assert-That 'no Jellyfin service' (-not (Get-Service -Name $ServiceName -ErrorAction SilentlyContinue))
    Assert-That 'no Jellyfin program folder' (-not (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Jellyfin')))
    Assert-That 'port 8096 is closed' (-not (Test-PortOpen))
    Assert-That 'data folder was not created' (-not (Test-Path -LiteralPath $P.Data))
}

function Get-JellyfinInstaller {
    # Pattern and checksum: docs\_research-notes.md, section 1. The checksum is the InstallerSha256
    # of the winget manifest for this version. Jellyfin has no checksum file next to the installer.
    $knownHash = @{ '12.4' = '52085AD1156450146FFDBDA16C783683218BFCF9A6FA70B8232C7B6A36B4A9C6' }
    $url = "https://repo.jellyfin.org/files/server/windows/stable/v$JellyfinVersion/amd64/jellyfin_$($JellyfinVersion)_windows-x64.exe"
    $file = Join-Path $P.Temp "jellyfin_$($JellyfinVersion)_windows-x64.exe"
    # -JellyfinVersion is part of the address, so check what came out of it before any download.
    $address = [uri]$url
    $addressGood = ($address.Scheme -eq 'https') -and ($address.Host -eq 'repo.jellyfin.org')
    Assert-That 'installer address uses HTTPS and the host repo.jellyfin.org' $addressGood 'https://repo.jellyfin.org/...' $url
    if (-not $addressGood) { throw "Wrong installer address, so nothing was downloaded: $url" }
    Write-Line "  download $url"
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    # repo.jellyfin.org sends the download on to a mirror (*.mirror.jellyfin.org). The checks below are
    # made on the file itself, so they hold for every mirror.
    try { Invoke-WebRequest -Uri $url -OutFile $file -UseBasicParsing -TimeoutSec 600 }
    catch { throw "The Jellyfin installer could not be downloaded from $url . Check this address in a browser; the pattern may have changed. $($_.Exception.Message)" }
    $signature = $null
    try { $signature = Get-AuthenticodeSignature -LiteralPath $file }
    catch { Write-Info "installer signature could not be read: $($_.Exception.Message)" }
    $signatureStatus = 'unknown'
    $signer = 'none'
    if ($signature) {
        $signatureStatus = "$($signature.Status)"
        if ($signature.SignerCertificate) { $signer = "$($signature.SignerCertificate.Subject)" }
    }
    Write-Info "installer Authenticode signature: $signatureStatus, signer: $signer"
    if ($knownHash.ContainsKey($JellyfinVersion)) {
        $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
        Assert-Equal 'installer checksum' $knownHash[$JellyfinVersion] $hash
        if ($hash -ne $knownHash[$JellyfinVersion]) { throw 'Wrong checksum, so the installer was not started.' }
    }
    else {
        # No checksum is known for this version: the file must have a valid signature.
        Assert-Equal "installer has a valid signature (no checksum is known for version $JellyfinVersion)" 'Valid' $signatureStatus
        if ($signatureStatus -ne 'Valid') { throw "No checksum is known for version $JellyfinVersion and the signature is not valid, so the installer was not started." }
    }
    return $file
}

Invoke-Step '01-install with winget' -Needs Settings -WindowsOnly {
    if ($ForceInstallerFile) { Skip-Step '-ForceInstallerFile was given, so winget is not used. The next step uses the installer file.' }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { Skip-Step 'winget is not on this machine. The next step uses the installer file.' }
    $run = Invoke-Kit '01-install.ps1' @('-Version', $JellyfinVersion) -TimeoutSeconds 1200
    Assert-Exit $run
    Assert-That 'Jellyfin program files are there' (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Jellyfin'))
}

Invoke-Step '01-install with -InstallerPath' -Needs Settings -WindowsOnly {
    if (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Jellyfin')) { Skip-Step 'not needed, winget has installed Jellyfin' }
    $run = Invoke-Kit '01-install.ps1' @('-InstallerPath', (Get-JellyfinInstaller)) -TimeoutSeconds 1200
    Assert-Exit $run
    Assert-That 'Jellyfin program files are there' (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Jellyfin'))
}

Invoke-Step 'What the installer really did' -WindowsOnly {
    $service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    $exe = Get-ChildItem -LiteralPath (Join-Path $env:ProgramFiles 'Jellyfin') -Filter 'jellyfin.exe' -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($exe) { Write-Info "jellyfin.exe: $($exe.FullName)" }
    if ($service) { Write-Info 'INSTALL MODE: Windows service' }
    elseif ($exe) { Write-Info 'INSTALL MODE: tray app (no service)' }
    else { Write-Info 'INSTALL MODE: nothing was installed' }
    Assert-That 'a silent install makes a Windows service (the kit needs this)' ([bool]$service)
    if ($service) {
        $Have.Service = $true
        $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
        $parameters = Get-RegistryText "$key\Parameters" 'AppParameters'
        Write-Info "service arguments: $parameters"
        Write-Info "service account: $(Get-RegistryText $key 'ObjectName')"
        Assert-Equal 'service is running' 'Running' "$($service.Status)"
        Assert-Equal 'start type 2 (Automatic)' '2' (Get-RegistryText $key 'Start')
        Assert-Equal 'delayed start is on' '1' (Get-RegistryText $key 'DelayedAutostart')
        Assert-That '--datadir points to our data folder' ($parameters.Contains("--datadir `"$($P.Data)`"")) "--datadir `"$($P.Data)`"" $parameters
    }
    elseif ($exe) {
        # Start it by hand, so that the later steps still tell us something.
        Write-Info 'Starting jellyfin.exe by hand for the later steps'
        $null = New-Item -ItemType Directory -Path $P.Data -Force
        $null = Start-Process -FilePath $exe.FullName -ArgumentList "--datadir `"$($P.Data)`"" -WorkingDirectory $exe.DirectoryName -WindowStyle Hidden -PassThru
    }
    if ($exe) {
        $info = Wait-Jellyfin 180
        Assert-That 'Jellyfin answers' ([bool]$info)
        if ($info) {
            $Have.Jellyfin = $true
            Write-Info "Jellyfin $($info.Version)"
            Assert-That "version is $JellyfinVersion" ("$($info.Version).".StartsWith("$JellyfinVersion.")) $JellyfinVersion $info.Version
        }
        foreach ($folder in 'config', 'data', 'log') { Assert-That "Jellyfin writes to our data folder: $folder" (Test-Path -LiteralPath (Join-Path $P.Data $folder)) }
        foreach ($name in 'ffmpeg', 'ffprobe') {
            $tool = Get-ChildItem -LiteralPath $exe.DirectoryName -Filter "$name.exe" -Recurse -File | Select-Object -First 1
            Assert-That "$name.exe comes with Jellyfin" ([bool]$tool)
            if ($tool) { if ($name -eq 'ffmpeg') { $Ctx.Ffmpeg = $tool.FullName } else { $Ctx.Ffprobe = $tool.FullName } }
        }
    }
}
if (-not $OnWindows) {
    # Developer mode only, see -JellyfinUrl.
    $Have.Jellyfin = [bool](Get-PublicInfo)
    foreach ($name in 'ffmpeg', 'ffprobe') {
        $tool = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($tool) { $Ctx[$name] = $tool.Path }
    }
}

Invoke-Step '01-install again changes nothing' -Needs Service -WindowsOnly {
    $before = @(Get-InstallSnapshot)
    $run = Invoke-Kit '01-install.ps1' @('-Version', $JellyfinVersion)
    Assert-Exit $run
    Assert-Equal 'service, registry, rights and process are the same' $before @(Get-InstallSnapshot)
    Assert-Match 'says it is already installed' 'already installed' $run.Output
    Assert-Match 'says the data folder is already used' 'Service already uses the data folder' $run.Output
    Assert-NoMatch 'no "created", "added" or "started" message' '(Folder created|Access added|Service started|Service now uses).*' $run.Output
}

# --- Windows tuning -------------------------------------------------------
Invoke-Step '02-windows-tuning -WhatIf changes nothing' -WindowsOnly {
    $Ctx.PowerBefore = Get-PowerValue
    Write-Info "power values before: $(@($Ctx.PowerBefore.Keys | ForEach-Object { "$_=$($Ctx.PowerBefore[$_])" }) -join ', ')"
    $run = Invoke-Kit '02-windows-tuning.ps1' @('-SetNetworkPrivate', '-WhatIf')
    Assert-Exit $run
    Assert-Equal 'no kit firewall rules' 0 @(Get-KitFirewallRule).Count
    $now = Get-PowerValue
    Assert-Equal 'power values are the same' @($Ctx.PowerBefore.Values) @($now.Values)
}

Invoke-Step '02-windows-tuning' -Needs Settings -WindowsOnly {
    $run = Invoke-Kit '02-windows-tuning.ps1' @('-SetNetworkPrivate', '-AddDefenderExclusions')
    Assert-Exit $run
    Assert-NoMatch 'no power value was refused' '\[WARN\][^\r\n]*not changed\.' $run.Output
    Assert-FirewallRule
    Assert-PowerOff
    $saved = Join-Path (Join-Path (Join-Path $KitRoot 'scripts') '.state') 'power-before.txt'
    Assert-That 'old power values are saved' (Test-Path -LiteralPath $saved)
    if (Test-Path -LiteralPath $saved) { Write-Info "saved: $(@(Get-Content -LiteralPath $saved) -join ' ; ')" }
    $public = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { "$($_.NetworkCategory)" -eq 'Public' } | ForEach-Object { $_.Name })
    if ($public.Count -gt 0) { Write-Info "still Public: $($public -join ', ')" }
}

Invoke-Step '02-windows-tuning again makes no duplicates' -Needs Settings -WindowsOnly {
    $saved = Join-Path (Join-Path (Join-Path $KitRoot 'scripts') '.state') 'power-before.txt'
    $before = [System.IO.File]::ReadAllText($saved)
    Assert-Exit (Invoke-Kit '02-windows-tuning.ps1' @('-SetNetworkPrivate', '-AddDefenderExclusions') -Title '02-windows-tuning.ps1 second run')
    Assert-FirewallRule
    Assert-Equal 'the saved original power values are not overwritten' $before ([System.IO.File]::ReadAllText($saved))
}

Invoke-Step '02-windows-tuning -UndoAll' -WindowsOnly {
    Assert-Exit (Invoke-Kit '02-windows-tuning.ps1' @('-UndoAll'))
    Assert-Equal 'firewall rules are gone' 0 @(Get-KitFirewallRule).Count
    $now = Get-PowerValue
    foreach ($name in $now.Keys) { Assert-Equal "power: $name is back" $Ctx.PowerBefore[$name] $now[$name] }
    try { $left = @((Get-MpPreference -ErrorAction Stop).ExclusionPath | Where-Object { $_ -and $_.StartsWith($SsdRoot, [System.StringComparison]::OrdinalIgnoreCase) }) }
    catch { $left = @(); Write-Info 'Defender cannot be read here' }
    Assert-Equal 'Defender exclusions are gone' 0 $left.Count
}

Invoke-Step '02-windows-tuning after undo works again' -WindowsOnly {
    Assert-Exit (Invoke-Kit '02-windows-tuning.ps1' @('-SetNetworkPrivate') -Title '02-windows-tuning.ps1 after undo')
    Assert-FirewallRule
    Assert-PowerOff
}

# --- Media ----------------------------------------------------------------
# Makes the clip once per kind. Each copy gets its own comment, else all files are "duplicates".
function New-Clip {
    param([string]$Kind, [string]$Target, [int]$Number)
    $null = New-Item -ItemType Directory -Path ([System.IO.Path]::GetDirectoryName($Target)) -Force
    if (-not $Ctx.RealClips) {
        # No ffmpeg: the organizer never looks inside a file, so random bytes are enough for it.
        $bytes = New-Object byte[] (200000 + $Number)
        (New-Object System.Random($Number)).NextBytes($bytes)
        [System.IO.File]::WriteAllBytes($Target, $bytes)
        return
    }
    $ext = @{ h264 = 'mp4'; mkv = 'mkv'; hevc = 'mkv'; jpg = 'jpg' }[$Kind]
    $master = Join-Path $P.Temp "master-$Kind.$ext"
    $common = @('-hide_banner', '-loglevel', 'error', '-y')
    if ($Kind -eq 'jpg') { $arguments = $common + @('-f', 'lavfi', '-i', "testsrc2=size=1280x960:rate=1,hue=h=$($Number * 40)", '-frames:v', '1', '-update', '1', "$master") }
    else {
        if (-not (Test-Path -LiteralPath $master)) {
            $codec = @('-c:v', 'libx264', '-preset', 'veryfast')
            if ($Kind -eq 'hevc') { $codec = @('-c:v', 'libx265', '-preset', 'ultrafast', '-x265-params', 'log-level=error') }
            $make = $common + @('-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=24', '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000', '-t', '15') +
            $codec + @('-g', '48', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-ac', '2', $master)
            $run = Invoke-Program -Title "ffmpeg-$Kind" -File $Ctx.Ffmpeg -Arguments $make
            Assert-Exit $run
        }
        $arguments = $common + @('-i', $master, '-c', 'copy', '-metadata', "comment=clip $Number", (Join-Path $P.Temp "copy.$ext"))
    }
    $made = $arguments[-1]
    $run = Invoke-Program -Title "ffmpeg-copy-$Number" -File $Ctx.Ffmpeg -Arguments $arguments -Quiet
    if ($run.ExitCode -ne 0) { throw "ffmpeg failed for $Target : $(Get-Tail $run.Output 4)" }
    # .NET moves the file, so brackets and other letters in the name cannot be misread.
    [System.IO.File]::Move($made, $Target)
}

# The organizer skips files that are under a minute old. Windows also has a "created" time.
function Set-OldTime {
    param([string]$Path, [int]$Number)
    $time = (New-Object DateTime(2023, 5, 1, 10, 0, 0, [System.DateTimeKind]::Utc)).AddDays($Number)
    [System.IO.File]::SetCreationTimeUtc($Path, $time)
    [System.IO.File]::SetLastWriteTimeUtc($Path, $time)
}

Invoke-Step 'Make a messy media folder' -Needs Settings {
    $Ctx.RealClips = [bool]$Ctx.Ffmpeg
    if (-not $Ctx.RealClips) { Write-Info 'ffmpeg was not found, so the clips are random bytes. Playback steps will be skipped.' }
    # Fill up to about 235 characters: near the Windows limit of 260, and below 248 for the folder.
    $tail = '\Charade.1963.720p.BluRay.x264.mkv'
    $deep = 'Downloads\deep'
    while (($MediaRoot.Length + 1 + $deep.Length + $tail.Length) -lt 235) {
        $room = 235 - ($MediaRoot.Length + 1 + $deep.Length + $tail.Length) - 1
        if ($room -lt 1) { break }
        $deep += '\' + ('long folder name ' * 3).Substring(0, [math]::Min(40, $room)).TrimEnd().PadRight([math]::Min(40, $room), 'x')
    }
    $script:DeepFolder = $deep
    # The comma in front keeps each pair together.
    $clips = @(
        , @('mkv', 'Downloads\Night.of.the.Living.Dead.1968.1080p.BluRay.x264-GROUP.mkv')
        , @('hevc', 'Downloads\Sintel.2010.2160p.WEB-DL.HEVC.x265.mkv')
        , @('h264', 'Downloads\[Group] Big Buck Bunny (2008) [1080p].mp4')
        , @('mkv', "Hindi Movies\$Dangal (2016).mkv")
        , @('mkv', "New Folder\$Amelie (2001).mkv")
        # "Aux" is a reserved name on Windows, so the organizer must leave it. "What If..." ends with dots.
        , @('h264', 'New Folder\Aux (2018).mp4')
        , @('h264', 'New Folder\What If... (2013).mp4')
        , @('h264', 'New Folder\Sholay.mp4')
        , @('mkv', ($deep + $tail))
        , @('mkv', 'Downloads\Pioneer.One.S01E01.720p.WEB-DL.x264.mkv')
        , @('h264', 'Downloads\Pioneer One - 1x02.mp4')
        , @('mkv', 'TV\The Lucy Show\Season 1\03 - Lucy Is a Referee.mkv')
        , @('h264', 'TV\S.W.A.T.S01E01.720p.HDTV.x264.mp4')
        , @('h264', 'Photos\Goa Trip 2023\VID_20230512_183012.mp4')
        , @('h264', 'Home Videos\Birthday\Ravi birthday 2019.mp4')
        , @('jpg', 'Photos\Goa Trip 2023\IMG_20230512_183000.jpg')
        , @('jpg', 'Photos\Goa Trip 2023\IMG_0002.jpg')
    )
    $number = 0
    foreach ($clip in $clips) {
        $number++
        $target = ConvertTo-MediaPath $clip[1]
        New-Clip -Kind $clip[0] -Target $target -Number $number
        Set-OldTime $target $number
    }
    # A second copy of a film, and a subtitle next to a film.
    $copy = ConvertTo-MediaPath 'Old copy\Night.of.the.Living.Dead.1968.1080p.BluRay.x264-GROUP.mkv'
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $copy) -Force
    [System.IO.File]::Copy((ConvertTo-MediaPath $clips[0][1]), $copy)
    Set-OldTime $copy 40
    $subtitle = ConvertTo-MediaPath 'Downloads\Night.of.the.Living.Dead.1968.1080p.BluRay.x264-GROUP.en.srt'
    [System.IO.File]::WriteAllText($subtitle, "1`r`n00:00:01,000 --> 00:00:04,000`r`nHello from the test`r`n")
    Set-OldTime $subtitle 41

    $longest = @(Get-ChildItem -LiteralPath $MediaRoot -Recurse -File | ForEach-Object { $_.FullName.Length } | Measure-Object -Maximum)[0].Maximum
    Write-Info "longest path: $longest characters"
    Assert-That 'a path of 225 to 245 characters exists' ($longest -ge 225 -and $longest -le 245) '225 to 245' $longest
    $Ctx.Original = @(Get-MediaListing)
    Assert-Equal 'number of files' ($clips.Count + 2) @($Ctx.Original | Where-Object { $_ -notlike '*|folder' }).Count
    $Have.Media = $true
}

# --- Organizer --------------------------------------------------------------
$ExpectedMoves = @(
    'Movies\Night of the Living Dead (1968)\Night of the Living Dead (1968).mkv'
    'Movies\Night of the Living Dead (1968)\Night of the Living Dead (1968).en.srt'
    'Movies\Sintel (2010)\Sintel (2010).mkv'
    'Movies\Big Buck Bunny (2008)\Big Buck Bunny (2008).mp4'
    "Movies\$Dangal (2016)\$Dangal (2016).mkv"
    "Movies\$Amelie (2001)\$Amelie (2001).mkv"
    'Movies\What If (2013)\What If (2013).mp4'
    'Movies\Charade (1963)\Charade (1963).mkv'
    'Shows\Pioneer One\Season 01\Pioneer One S01E01.mkv'
    'Shows\Pioneer One\Season 01\Pioneer One S01E02.mp4'
    'Shows\The Lucy Show\Season 01\The Lucy Show S01E03.mkv'
    'Shows\S.W.A.T\Season 01\S.W.A.T S01E01.mp4'
)
$ExpectedStay = @(
    'New Folder\Aux (2018).mp4'
    'New Folder\Sholay.mp4'
    'Old copy\Night.of.the.Living.Dead.1968.1080p.BluRay.x264-GROUP.mkv'
    'Photos\Goa Trip 2023\VID_20230512_183012.mp4'
    'Photos\Goa Trip 2023\IMG_20230512_183000.jpg'
    'Photos\Goa Trip 2023\IMG_0002.jpg'
    'Home Videos\Birthday\Ravi birthday 2019.mp4'
)

function Assert-Organized {
    foreach ($relative in $ExpectedMoves) { Assert-That "moved to $relative" (Test-Path -LiteralPath (ConvertTo-MediaPath $relative)) }
    foreach ($relative in $ExpectedStay) { Assert-That "still at $relative" (Test-Path -LiteralPath (ConvertTo-MediaPath $relative)) }
    # A move must not change the content: same hashes before and after.
    $hashes = { param($Lines) @($Lines | Where-Object { $_ -notlike '*|folder' } | ForEach-Object { $_.Split('|')[-1] } | Sort-Object) }
    Assert-Equal 'every file still has the same content' @(& $hashes $Ctx.Original) @(& $hashes (Get-MediaListing))
}

Invoke-Step 'Organizer: pip install' -Needs Python {
    $run = Invoke-Program -Title 'pip-install' -File $Ctx.Python -Arguments @('-m', 'pip', 'install', '--disable-pip-version-check', '-r', 'requirements.txt') -WorkingDirectory (Join-Path $KitRoot 'organizer')
    Assert-Exit $run
}

Invoke-Step 'Organizer: scan moves nothing' -Needs Media, Python {
    $run = Invoke-Organizer @('scan') 'organize-scan'
    Assert-Exit $run
    Assert-SameListing 'the media folder is unchanged (path, size, time, content)' $Ctx.Original (Get-MediaListing)
    $Ctx.PlanFile = Get-NewestFile $P.Journal 'plan-*.json'
    $planned = @(Get-PlanMove | ForEach-Object { $_.dst.Substring($MediaRoot.Length + 1).Replace('/', '\') } | Sort-Object)
    Assert-Equal 'planned moves' @($ExpectedMoves | Sort-Object) $planned
    Assert-That 'the HTML report exists' ([bool](Get-NewestFile $P.Journal 'report-*.html'))
}

Invoke-Step 'Organizer: apply --dry-run, and apply without "MOVE"' -Needs Media, Python {
    if (-not $Ctx.PlanFile) { Skip-Step 'the scan made no plan' }
    Assert-Exit (Invoke-Organizer @('apply', $Ctx.PlanFile, '--dry-run') 'organize-dry-run')
    Assert-SameListing 'dry run: the media folder is unchanged' $Ctx.Original (Get-MediaListing)
    $run = Invoke-Organizer @('apply', $Ctx.PlanFile) 'organize-apply-not-confirmed'
    Assert-Exit $run 1
    Assert-SameListing 'not confirmed: the media folder is unchanged' $Ctx.Original (Get-MediaListing)
}

Invoke-Step 'Organizer: apply' -Needs Media, Python {
    if (-not $Ctx.PlanFile) { Skip-Step 'the scan made no plan' }
    Assert-Exit (Invoke-Organizer @('apply', $Ctx.PlanFile, '--yes') 'organize-apply')
    Assert-Organized
    $Ctx.Applied = @(Get-MediaListing)
}

Invoke-Step 'Organizer: a second scan plans no moves' -Needs Media, Python {
    if (-not $Ctx.PlanFile) { Skip-Step 'the scan made no plan' }
    Assert-Exit (Invoke-Organizer @('scan') 'organize-second-scan')
    $Ctx.PlanFile = Get-NewestFile $P.Journal 'plan-*.json'
    Assert-Equal 'planned moves' 0 @(Get-PlanMove).Count
}

Invoke-Step 'Organizer: undo puts everything back' -Needs Media, Python {
    $journal = Get-NewestFile $P.Journal 'journal-*.jsonl'
    Assert-Exit (Invoke-Organizer @('undo', $journal, '--yes') 'organize-undo')
    Assert-SameListing 'exactly the original files and folders' $Ctx.Original (Get-MediaListing)
}

Invoke-Step 'Organizer: scan and apply again' -Needs Media, Python {
    Assert-Exit (Invoke-Organizer @('scan') 'organize-third-scan')
    $Ctx.PlanFile = Get-NewestFile $P.Journal 'plan-*.json'
    Assert-Exit (Invoke-Organizer @('apply', $Ctx.PlanFile, '--yes') 'organize-apply-again')
    Assert-Organized
    if ($Ctx.Applied.Count -gt 0) { Assert-SameListing 'the same result as the first time' $Ctx.Applied (Get-MediaListing) }
    $Have.Organized = (Test-Path -LiteralPath $P.Movies) -and (Test-Path -LiteralPath $P.Shows)
}

# --- Jellyfin set-up --------------------------------------------------------
Invoke-Step '01-install -GrantMediaAccess' -Needs Service -WindowsOnly {
    Assert-Exit (Invoke-Kit '01-install.ps1' @('-GrantMediaAccess'))
    $run = Invoke-Kit '01-install.ps1' -Title '01-install.ps1 check access'
    Assert-NoMatch 'the service can read all media folders' '\[WARN\][^\r\n]*(may not be able to read|Cannot read the permissions)[^\r\n]*' $run.Output
}

Invoke-Step '03-configure -WhatIf changes nothing' -Needs Jellyfin {
    $before = (Get-FileHash -LiteralPath $SettingsFile).Hash
    $run = Invoke-Kit '03-configure-jellyfin.ps1' @('-AdminUser', $AdminName, '-HardwareAcceleration', 'none', '-WhatIf')
    Assert-Exit $run
    Assert-Match 'says that nothing was changed' 'WhatIf run: nothing was changed' $run.Output
    Assert-Equal 'the start wizard is still open' 'False' "$((Get-PublicInfo).StartupWizardCompleted)"
    Assert-Equal 'settings.json is unchanged' $before (Get-FileHash -LiteralPath $SettingsFile).Hash
}

Invoke-Step '03-configure, first real run' -Needs Jellyfin {
    # "none": there is no NVIDIA card here, and later steps really convert video.
    $run = Invoke-KitWithPassword '03-configure-jellyfin.ps1' "-AdminUser '$AdminName' -AdminPassword $SecurePassword -HardwareAcceleration none -RestartServer" -Title '03-configure first run'
    Assert-Exit $run
    Assert-Match 'reports changes' '\d+ change\(s\) made' $run.Output
    $info = Wait-Jellyfin
    Assert-That 'the start wizard is done' ([bool]($info -and $info.StartupWizardCompleted))
    $key = "$((Read-Settings).jellyfin.apiKey)"
    Assert-That 'an API key is saved in settings.json' ($key.Length -ge 16) '16 or more characters' "$($key.Length) characters"
    try { $null = Get-Api '/System/Info'; $Have.Configured = $true }
    catch { Assert-That 'the saved API key works' $false 'an answer' $_.Exception.Message }
}

Invoke-Step '03-configure, second run changes nothing' -Needs Configured {
    # No password is needed now, so this one runs with -File, as in the guide.
    $run = Invoke-Kit '03-configure-jellyfin.ps1' @('-AdminUser', $AdminName, '-HardwareAcceleration', 'none', '-RestartServer') -Title '03-configure second run'
    Assert-Exit $run
    Assert-Match 'says that nothing was changed' 'Everything was already ok\. Nothing was changed' $run.Output
}

Invoke-Step 'Jellyfin settings, read back from the server' -Needs Configured {
    $text = Get-ApiText '/Library/VirtualFolders'
    Assert-RealArray 'library list' $text
    $libraries = @($text | ConvertFrom-Json | ForEach-Object { $_ })
    Assert-Equal 'number of libraries' 3 $libraries.Count
    foreach ($plan in @(
            @{ Name = $LibraryNames.Movies; Type = 'movies'; Paths = @($P.Movies) }
            @{ Name = $LibraryNames.Shows; Type = 'tvshows'; Paths = @($P.Shows) }
            @{ Name = $LibraryNames.HomeMedia; Type = 'homevideos'; Paths = @($P.HomeVideo, $P.Photos) })) {
        $library = @($libraries | Where-Object { $_.Name -eq $plan.Name })
        Assert-Equal "library '$($plan.Name)' exists once" 1 $library.Count
        if ($library.Count -ne 1) { continue }
        Assert-Equal "library '$($plan.Name)': type" $plan.Type $library[0].CollectionType
        Assert-Equal "library '$($plan.Name)': folders" @($plan.Paths | Sort-Object) @($library[0].Locations | Sort-Object)
        Assert-Equal "library '$($plan.Name)': PathInfos" @($plan.Paths | Sort-Object) @($library[0].LibraryOptions.PathInfos | ForEach-Object { $_.Path } | Sort-Object)
        Assert-Equal "library '$($plan.Name)': real-time monitor" 'True' "$($library[0].LibraryOptions.EnableRealtimeMonitor)"
        $types = @($library[0].LibraryOptions.TypeOptions)
        if ($plan.Type -eq 'movies') {
            $movie = @($types | Where-Object { $_.Type -eq 'Movie' })
            Assert-That 'Movies: TheMovieDb is on' ($movie.Count -eq 1 -and @($movie[0].MetadataFetchers) -contains 'TheMovieDb') 'TheMovieDb in MetadataFetchers' (ConvertTo-Json -InputObject $types -Depth 5 -Compress)
        }
    }

    $text = Get-ApiText '/System/Configuration/encoding'
    Assert-RealArray 'encoding options' $text
    $encoding = $text | ConvertFrom-Json
    Assert-Equal 'hardware acceleration' 'none' $encoding.HardwareAccelerationType
    Assert-Equal 'throttling' 'True' "$($encoding.EnableThrottling)"
    Assert-Equal 'segment deletion' 'True' "$($encoding.EnableSegmentDeletion)"
    Assert-Equal 'transcode folder' $P.Transcode $encoding.TranscodingTempPath

    $text = Get-ApiText '/ScheduledTasks'
    Assert-RealArray 'task list' $text
    $tasks = @($text | ConvertFrom-Json | ForEach-Object { $_ })
    foreach ($plan in @(
            @{ Key = 'RefreshLibrary'; Text = 'IntervalTrigger 432000000000' }
            @{ Key = 'RefreshTrickplayImages'; Text = 'DailyTrigger 72000000000' }
            @{ Key = 'RefreshChapterImages'; Text = 'DailyTrigger 72000000000' })) {
        $triggers = @($tasks | Where-Object { $_.Key -eq $plan.Key } | ForEach-Object { $_.Triggers } | Where-Object { $_ })
        $got = @($triggers | ForEach-Object { "$(Get-Field $_ 'Type') $(Get-Field $_ 'IntervalTicks')$(Get-Field $_ 'TimeOfDayTicks')" })
        Assert-Equal "task $($plan.Key): one trigger" @($plan.Text) $got
    }

    $config = Get-Api '/System/Configuration'
    Assert-Equal 'server name' (Read-Settings).jellyfin.serverName $config.ServerName
    Assert-Equal 'trickplay without GPU' 'False' "$($config.TrickplayOptions.EnableHwAcceleration)"

    $cssFile = Join-Path (Join-Path $KitRoot 'theme') 'netflix.css'
    if (Test-Path -LiteralPath $cssFile) {
        $css = [System.IO.File]::ReadAllText($cssFile).Replace("`r`n", "`n").Trim()
        $live = "$((Get-Api '/Branding/Configuration').CustomCss)".Replace("`r`n", "`n").Trim()
        Assert-That 'the theme on the server equals theme\netflix.css' ($live -ceq $css) "$($css.Length) characters" "$($live.Length) characters"
    }
    else { Write-Info 'theme\netflix.css does not exist, not checked' }
}

Invoke-Step 'DLNA plugin is active' -Needs Configured {
    $plugins = @(Get-Api '/Plugins')
    Write-Info "plugins: $(@($plugins | ForEach-Object { "$($_.Name) $($_.Version) $($_.Status)" }) -join ', ')"
    $dlna = @($plugins | Where-Object { "$($_.Id)".Replace('-', '') -eq $DlnaGuid })
    Assert-Equal 'DLNA is installed once' 1 $dlna.Count
    if ($dlna.Count -gt 0) { Assert-Equal 'DLNA state' 'Active' $dlna[0].Status }
}

Invoke-Step '03-configure with nvenc, read back, then back to none' -Needs Configured {
    $only = @('-SkipLibraries', '-SkipServerConfig', '-SkipTasks', '-SkipDlna', '-SkipTheme', '-SkipUsers', '-SkipScan')
    Assert-Exit (Invoke-Kit '03-configure-jellyfin.ps1' $only -Title '03-configure nvenc (default)')
    $text = Get-ApiText '/System/Configuration/encoding'
    Assert-RealArray 'encoding options' $text
    $encoding = $text | ConvertFrom-Json
    Assert-Equal 'hardware acceleration' 'nvenc' $encoding.HardwareAccelerationType
    Assert-Equal 'hardware decoding codecs' @('av1', 'h264', 'hevc', 'mpeg2video', 'mpeg4', 'vc1', 'vp8', 'vp9') @($encoding.HardwareDecodingCodecs | Sort-Object)
    Assert-Equal 'hardware encoding, tone mapping, preset' 'True True medium' "$($encoding.EnableHardwareEncoding) $($encoding.EnableTonemapping) $($encoding.EncoderPreset)"
    Assert-Exit (Invoke-Kit '03-configure-jellyfin.ps1' (@('-HardwareAcceleration', 'none') + $only) -Title '03-configure back to none')
    Assert-Equal 'hardware acceleration' 'none' (Get-Api '/System/Configuration/encoding').HardwareAccelerationType
}

Invoke-Step '03-configure -AddUser' -Needs Configured {
    $arguments = "-AddUser Asha,Ravi -AddUserPassword $SecurePassword -HardwareAcceleration none"
    Assert-Exit (Invoke-KitWithPassword '03-configure-jellyfin.ps1' $arguments -Title '03-configure add users')
    $users = @(Get-Api '/Users')
    Assert-Equal 'users' @('Asha', 'Ravi', $AdminName | Sort-Object) @($users | ForEach-Object { $_.Name } | Sort-Object)
    Assert-Equal 'admins' @($AdminName) @($users | Where-Object { $_.Policy.IsAdministrator } | ForEach-Object { $_.Name })
    $body = ConvertTo-Json -InputObject @{ Username = 'Asha'; Pw = $env:HMS_E2E_PASSWORD }
    $headers = @{ Authorization = 'MediaBrowser Client="e2e", Device="e2e", DeviceId="e2e", Version="1.0"' }
    try { $token = (Invoke-RestMethod -Uri "$JellyfinUrl/Users/AuthenticateByName" -Method POST -Headers $headers -ContentType 'application/json' -Body $body).AccessToken }
    catch { $token = ''; Write-Info $_.Exception.Message }
    Assert-That 'the new user can log in' ([bool]$token)
}

Invoke-Step 'Library scan finds the films and episodes' -Needs Configured, Organized {
    if (-not $Ctx.RealClips) { Skip-Step 'the clips are random bytes' }
    $movies = @(Get-ChildItem -LiteralPath $P.Movies -Directory).Count
    $episodes = @(Get-ChildItem -LiteralPath $P.Shows -Recurse -File | Where-Object { $_.Extension -match '^\.(mkv|mp4)$' }).Count
    $end = (Get-Date).AddMinutes(10)
    do {
        $status = Wait-JellyfinTask 'RefreshLibrary'
        $counts = Get-Api '/Items/Counts'
        if ($counts.MovieCount -ge $movies -and $counts.EpisodeCount -ge $episodes) { break }
        Start-Sleep -Seconds 5
    } while ((Get-Date) -lt $end)
    Assert-Equal 'the scan task ended well' 'Completed' $status
    Assert-That 'some movies' ($counts.MovieCount -gt 0) 'more than 0' $counts.MovieCount
    Assert-That 'some episodes' ($counts.EpisodeCount -gt 0) 'more than 0' $counts.EpisodeCount
    Assert-Equal 'all movies' $movies $counts.MovieCount
    Assert-Equal 'all episodes' $episodes $counts.EpisodeCount
    $items = @((Get-Api '/Items?recursive=true&includeItemTypes=Movie,Series&fields=ProviderIds').Items)
    foreach ($item in $items) {
        $tmdb = Get-Field (Get-Field $item 'ProviderIds') 'Tmdb'
        Write-Line "        $($item.Type) '$($item.Name)' ($(Get-Field $item 'ProductionYear')) TheMovieDb: $tmdb"
    }
    Write-Info "found on TheMovieDb: $(@($items | Where-Object { Get-Field (Get-Field $_ 'ProviderIds') 'Tmdb' }).Count) of $($items.Count)"
    $photos = @((Get-Api '/Items?recursive=true&includeItemTypes=Photo&limit=50').Items)
    Assert-Equal 'photos in the home library' 2 $photos.Count
}

Invoke-Step 'Seek-bar previews (trickplay) with the processor' -Needs Configured, Organized {
    if (-not $Ctx.RealClips) { Skip-Step 'the clips are random bytes' }
    Assert-Equal 'the trickplay task ended well' 'Completed' (Wait-JellyfinTask 'RefreshTrickplayImages' -Start -TimeoutSeconds 900)
    $folder = Join-Path (Join-Path $P.Data 'data') 'trickplay'
    $count = Get-FileCount $folder
    Assert-That 'preview pictures were made' ($count -gt 0) "files in $folder" $count
}

# --- Playback -----------------------------------------------------------------
Invoke-Step 'Play the HEVC film: original file, then converted (HLS)' -Needs Configured, Organized {
    if (-not $Ctx.RealClips) { Skip-Step 'the clips are random bytes' }
    $file = ConvertTo-MediaPath 'Movies\Sintel (2010)\Sintel (2010).mkv'
    $item = @((Get-Api '/Items?recursive=true&includeItemTypes=Movie&fields=Path,MediaSources').Items | Where-Object { $_.Path -eq $file })
    Assert-Equal 'Jellyfin has the film' 1 $item.Count
    if ($item.Count -eq 0) { return }
    $id = $item[0].Id
    $source = @($item[0].MediaSources)[0]
    Assert-Equal 'its video format' 'hevc' @($source.MediaStreams | Where-Object { $_.Type -eq 'Video' })[0].Codec
    $key = (Read-Settings).jellyfin.apiKey

    $direct = Join-Path $P.Temp 'direct.mkv'
    Invoke-WebRequest -Uri "$JellyfinUrl/Videos/$id/stream?static=true&mediaSourceId=$($source.Id)&ApiKey=$key" -OutFile $direct -UseBasicParsing -TimeoutSec 120
    Assert-Equal 'direct play sends the exact file' (Get-FileHash -LiteralPath $file).Hash (Get-FileHash -LiteralPath $direct).Hash

    $session = 'e2e' + [guid]::NewGuid().ToString('N')
    $query = "DeviceId=e2e&MediaSourceId=$($source.Id)&VideoCodec=h264&AudioCodec=aac&VideoBitrate=800000&AudioBitrate=128000&MaxWidth=320" +
    "&TranscodingMaxAudioChannels=2&SegmentContainer=ts&MinSegments=1&AllowVideoStreamCopy=false&AllowAudioStreamCopy=false&PlaySessionId=$session&ApiKey=$key"
    $master = Get-ApiText "/Videos/$id/master.m3u8?$query"
    Assert-Match 'master playlist' '(?s)#EXTM3U.*main\.m3u8' $master
    $variant = @($master -split "`r?`n" | Where-Object { $_ -match 'main\.m3u8' })[0]
    $list = Get-ApiText "/Videos/$id/$variant"
    $first = @($list -split "`r?`n" | Where-Object { $_ -and $_ -notlike '#*' })[0]
    Assert-That 'media playlist has segments' ([bool]$first) 'a segment line' (Get-Tail $list 5)
    $segment = Join-Path $P.Temp 'segment.ts'
    try {
        # Starts ffmpeg on the server and waits for its first piece.
        Invoke-WebRequest -Uri "$JellyfinUrl/Videos/$id/$first" -OutFile $segment -UseBasicParsing -TimeoutSec 180
        $size = (Get-Item -LiteralPath $segment).Length
        Assert-That 'the first converted piece arrives' ($size -gt 10000) 'more than 10000 bytes' $size
        Assert-That 'the transcode folder from settings.json is in use' ((Get-FileCount $P.Transcode) -gt 0) "files in $($P.Transcode)" (Get-FileCount $P.Transcode)
        if ($Ctx.Ffprobe) {
            $probe = Invoke-Program -Title 'ffprobe-segment' -File $Ctx.Ffprobe -Arguments @('-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=codec_name,width', '-of', 'csv=p=0', $segment)
            Assert-Match 'the piece is H.264 video, 320 wide' 'h264,320' $probe.StdOut
        }
    }
    finally { $null = Get-ApiText "/Videos/ActiveEncodings?deviceId=e2e&playSessionId=$session" 'DELETE' }
}

# --- HEIC ----------------------------------------------------------------------
Invoke-Step '01-install -InstallPython -InstallImageMagick' -Needs Jellyfin -WindowsOnly {
    $already = [bool](Get-Command magick -CommandType Application -ErrorAction SilentlyContinue)
    if (-not $already -and -not (Get-Command winget -ErrorAction SilentlyContinue)) { Skip-Step 'no ImageMagick and no winget on this machine' }
    if ($already) { Write-Info 'ImageMagick was here before the test, so its winget install is NOT tested' }
    $run = Invoke-Kit '01-install.ps1' @('-InstallPython', '-InstallImageMagick') -TimeoutSeconds 900
    Assert-Exit $run
    Assert-Match 'Python message' 'Python 3\.\d+ (or newer )?is already installed|Installed Python' $run.Output
    Assert-Match 'ImageMagick message' 'ImageMagick is already installed|Installed ImageMagick' $run.Output
    $Have.Magick = $run.ExitCode -eq 0
}

Invoke-Step '07-convert-heic' -Needs Magick, Settings -WindowsOnly {
    $folder = Join-Path $P.Photos 'iPhone [2023]'
    $null = New-Item -ItemType Directory -Path $folder -Force
    $sample = Join-Path (Join-Path $PSScriptRoot 'fixtures') 'sample.heic'
    $one = Join-Path $folder 'IMG_0101.HEIC'
    $two = Join-Path $folder "Caf$([char]0x00E9) 2.heic"
    $three = Join-Path $folder 'IMG_0103.HEIC'
    foreach ($file in $one, $two, $three) { [System.IO.File]::Copy($sample, $file); Set-OldTime $file 60 }
    # A .jpg of the user with the same name must survive.
    $taken = Join-Path $folder 'IMG_0103.jpg'
    [System.IO.File]::WriteAllText($taken, 'my own picture')
    $before = @(Get-MediaListing)

    Assert-Exit (Invoke-Kit '07-convert-heic.ps1' @('-WhatIf'))
    Assert-SameListing '-WhatIf changes nothing' $before (Get-MediaListing)

    $run = Invoke-Kit '07-convert-heic.ps1'
    Assert-Exit $run
    Assert-Match 'two photos converted' 'Converted:\s+2\b' $run.Output
    Assert-Match 'one name in use' 'jpg name in use:\s+1\b' $run.Output
    $after = @(Get-MediaListing)
    Assert-Equal 'nothing that existed was changed' 0 @($before | Where-Object { $after -cnotcontains $_ }).Count
    Assert-Equal 'exactly two new files' 2 @($after | Where-Object { $before -cnotcontains $_ }).Count
    foreach ($file in $one, $two) {
        $jpg = [System.IO.Path]::ChangeExtension($file, '.jpg')
        $exists = Test-Path -LiteralPath $jpg
        Assert-That "created: $(Split-Path -Leaf $jpg)" $exists
        if (-not $exists) { continue }
        $bytes = [System.IO.File]::ReadAllBytes($jpg)
        Assert-That 'it is a real JPEG' ($bytes.Length -gt 1000 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xD8) 'starts with FF D8' "$($bytes.Length) bytes"
        Assert-Equal 'it keeps the date of the photo' ([System.IO.File]::GetLastWriteTimeUtc($file)) ([System.IO.File]::GetLastWriteTimeUtc($jpg))
    }

    $run = Invoke-Kit '07-convert-heic.ps1' -Title '07-convert-heic.ps1 second run'
    Assert-Exit $run
    Assert-Match 'second run converts nothing' 'Converted:\s+0\b' $run.Output
    Assert-Match 'second run skips the two' 'done earlier:\s+2\b' $run.Output
    Assert-SameListing 'second run changes nothing' $after (Get-MediaListing)
}

# --- Warm cache -----------------------------------------------------------------
Invoke-Step '04-warm-cache -Deep' -Needs Configured, Organized {
    if (-not $Ctx.RealClips) { Skip-Step 'the clips are random bytes, so there are no pictures' }
    $before = Get-FileCount $P.Cache
    Assert-Exit (Invoke-Kit '04-warm-cache.ps1' @('-Deep', '-WhatIf'))
    $run = Invoke-Kit '04-warm-cache.ps1' @('-Deep') -TimeoutSeconds 900
    Assert-Exit $run
    Assert-Match 'pictures are ready, none skipped' '[1-9]\d* pictures ready \([^)]*\), 0 skipped' $run.Output
    $after = Get-FileCount $P.Cache
    Assert-That 'the cache folder grows' ($after -gt $before) "more than $before files" $after
}

Invoke-Step '04-warm-cache -Register, run the task, -Unregister' -Needs Configured -WindowsOnly {
    Assert-Exit (Invoke-Kit '04-warm-cache.ps1' @('-Register', '-WhatIf'))
    Assert-That '-WhatIf makes no task' (-not (Get-ScheduledTask -TaskName $WarmTask -ErrorAction SilentlyContinue))
    Assert-Exit (Invoke-Kit '04-warm-cache.ps1' @('-Register'))
    $task = Get-ScheduledTask -TaskName $WarmTask -ErrorAction SilentlyContinue
    Assert-That 'the task exists' ([bool]$task)
    if ($task) {
        Assert-Equal 'two triggers (start and daily)' 2 @($task.Triggers).Count
        Write-Info "task runs as $($task.Principal.UserId), $($task.Principal.LogonType): $($task.Actions[0].Execute) $($task.Actions[0].Arguments)"
        Assert-Equal 'the task really works (result 0)' '0' "$(Invoke-TaskNow $WarmTask 900)"
        Assert-Match 'registering again says already ok' 'already ok' (Invoke-Kit '04-warm-cache.ps1' @('-Register') -Title '04-warm-cache.ps1 -Register second run').Output
    }
    Assert-Exit (Invoke-Kit '04-warm-cache.ps1' @('-Unregister'))
    Assert-That 'the task is gone' (-not (Get-ScheduledTask -TaskName $WarmTask -ErrorAction SilentlyContinue))
}

# --- Backup ---------------------------------------------------------------------
function Get-BackupZip {
    if (-not (Test-Path -LiteralPath $P.Backup)) { return @() }
    return @(Get-ChildItem -LiteralPath $P.Backup -File | Where-Object { $_.Name -match '^jellyfin-backup-\d{8}-\d{6}\.zip$' } | Sort-Object Name)
}

# Opens the zip, looks for the important files and asks SQLite if the database is healthy.
function Assert-BackupZip {
    param([string]$Name, [string]$Path)
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $folder = Join-Path $P.Temp ([System.IO.Path]::GetFileNameWithoutExtension($Path))
    $null = New-Item -ItemType Directory -Path $folder -Force
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $names = @($zip.Entries | ForEach-Object { $_.FullName })
        foreach ($entry in 'data/jellyfin.db', 'config/system.xml') { Assert-That "${Name}: contains $entry" ($names -ccontains $entry) $entry "$($names.Count) entries, first: $(@($names | Select-Object -First 5) -join ', ')" }
        Assert-Equal "${Name}: no cache or transcode files" 0 @($names | Where-Object { $_ -match '^(cache|transcodes)/' }).Count
        foreach ($entry in @($zip.Entries | Where-Object { $_.FullName -match '^data/jellyfin\.db' })) {
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $folder $entry.Name), $true)
        }
    }
    finally { $zip.Dispose() }
    if (-not $Ctx.Python) { return }
    $check = Join-Path $P.Temp 'check_db.py'
    [System.IO.File]::WriteAllText($check, "import sqlite3, sys`nprint(sqlite3.connect(sys.argv[1]).execute('PRAGMA integrity_check').fetchone()[0])`n")
    $run = Invoke-Program -Title "integrity-$Name" -File $Ctx.Python -Arguments @($check, (Join-Path $folder 'jellyfin.db'))
    Assert-Equal "${Name}: the database in the zip is healthy" 'ok' $run.StdOut.Trim()
}

Invoke-Step '05-backup -StopServer' -Needs Jellyfin -WindowsOnly {
    $null = New-Item -ItemType Directory -Path $P.Backup -Force
    foreach ($name in 'my-notes.zip', 'jellyfin-backup-old.zip') { [System.IO.File]::WriteAllText((Join-Path $P.Backup $name), 'not a kit backup') }
    Assert-Exit (Invoke-Kit '05-backup.ps1' @('-StopServer', '-WhatIf'))
    Assert-Equal '-WhatIf writes no backup' 0 @(Get-BackupZip).Count
    Assert-That '-WhatIf does not stop Jellyfin' ([bool](Wait-Jellyfin 10))

    Assert-Exit (Invoke-Kit '05-backup.ps1' @('-StopServer') -TimeoutSeconds 600)
    Assert-That 'Jellyfin answers again' ([bool](Wait-Jellyfin 180))
    $zips = @(Get-BackupZip)
    Assert-Equal 'one backup' 1 $zips.Count
    if ($zips.Count -gt 0) { Assert-BackupZip 'stopped' $zips[-1].FullName }
}

Invoke-Step '05-backup -Register, run the task, -Unregister' -Needs Jellyfin -WindowsOnly {
    Assert-Exit (Invoke-Kit '05-backup.ps1' @('-Register', '-StopServer'))
    $task = Get-ScheduledTask -TaskName $BackupTask -ErrorAction SilentlyContinue
    Assert-That 'the task exists' ([bool]$task)
    if ($task) {
        Write-Info "task runs as $($task.Principal.UserId): $($task.Actions[0].Execute) $($task.Actions[0].Arguments)"
        $before = @(Get-BackupZip | ForEach-Object { $_.Name })
        Assert-Equal 'the task really works (result 0)' '0' "$(Invoke-TaskNow $BackupTask 600)"
        $new = @(Get-BackupZip | Where-Object { $before -notcontains $_.Name })
        Assert-Equal 'the task wrote one backup' 1 $new.Count
        if ($new.Count -gt 0) { Assert-BackupZip 'task' $new[0].FullName }
        Assert-That 'Jellyfin answers again' ([bool](Wait-Jellyfin 180))
    }
    Assert-Exit (Invoke-Kit '05-backup.ps1' @('-Unregister'))
    Assert-That 'the task is gone' (-not (Get-ScheduledTask -TaskName $BackupTask -ErrorAction SilentlyContinue))
}

Invoke-Step "05-backup keeps only the newest $KeepLast" -Needs Jellyfin -WindowsOnly {
    # While Jellyfin runs: this also tests copying a database that is open.
    for ($i = 0; $i -lt ($KeepLast + 1); $i++) {
        Assert-Exit (Invoke-Kit '05-backup.ps1' -TimeoutSeconds 600 -Title "05-backup.ps1 running server $($i + 1)")
        Start-Sleep -Seconds 1
    }
    $zips = @(Get-BackupZip)
    Assert-Equal 'number of backups' $KeepLast $zips.Count
    if ($zips.Count -gt 0) {
        Assert-BackupZip 'running' $zips[-1].FullName
        Assert-That 'the newest one was kept' (((Get-Date) - $zips[-1].LastWriteTime).TotalMinutes -lt 5) 'less than 5 minutes old' $zips[-1].Name
    }
    foreach ($name in 'my-notes.zip', 'jellyfin-backup-old.zip') { Assert-That "other file survives: $name" (Test-Path -LiteralPath (Join-Path $P.Backup $name)) }
    Assert-Equal 'no half-written files' 0 @(Get-ChildItem -LiteralPath $P.Backup -Filter '*.partial').Count
}

# --- Healthcheck -----------------------------------------------------------------
Invoke-Step '06-healthcheck (only GPU checks may fail)' -Needs Configured {
    $run = Invoke-Kit '06-healthcheck.ps1'
    Assert-Match 'the result line is printed' 'Result: \d+ PASS, \d+ WARN, \d+ FAIL' $run.Output
    $fails = @($run.Output -split "`r?`n" | Where-Object { $_ -match '^\s*\[FAIL\]' })
    $other = @($fails | Where-Object { $_ -notmatch '^\s*\[FAIL\] (Hardware acceleration|Graphics card):' })
    Assert-Equal 'FAIL lines that are not about the graphics card' @() $other
    $expected = 0
    if ($fails.Count -gt 0) { $expected = 1 }
    Assert-Equal 'exit code fits the result' $expected $run.ExitCode
    if ($fails.Count -gt 0) { Set-ExpectedFail 'only the graphics card checks fail, there is no NVIDIA card here' }
}

# --- Restart without login ---------------------------------------------------------
$restartNow = $false
if ($RebootTest) {
    Invoke-Step 'Restart test (result comes later in reboot-test.txt)' -Needs Service -WindowsOnly {
        if ($env:CI -eq 'true') { Skip-Step 'a CI runner cannot be restarted' }
        $result = Join-Path $WorkRoot 'reboot-test.txt'
        $probe = Join-Path $WorkRoot 'reboot-probe.ps1'
        # Runs as SYSTEM at the next start, before anybody logs in.
        $code = @(
            "`$end = (Get-Date).AddMinutes(15); `$text = 'FAIL: Jellyfin did not answer in 15 minutes'"
            'while ((Get-Date) -lt $end) {'
            "    try { `$i = Invoke-RestMethod -Uri '$JellyfinUrl/System/Info/Public' -TimeoutSec 5; `$text = 'PASS: Jellyfin ' + `$i.Version + ' answers'; break } catch { Start-Sleep -Seconds 5 }"
            '}'
            '$up = [math]::Round(((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).TotalSeconds)'
            '$user = (Get-CimInstance Win32_ComputerSystem).UserName; if (-not $user) { $user = "nobody" }'
            "`$text + ', ' + `$up + ' seconds after the start. Logged in: ' + `$user | Set-Content -LiteralPath '$result' -Encoding ASCII"
            "Unregister-ScheduledTask -TaskName 'Home Media Server - E2E restart test' -Confirm:`$false"
        )
        [System.IO.File]::WriteAllLines($probe, $code)
        $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$probe`""
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        $null = Register-ScheduledTask -TaskName 'Home Media Server - E2E restart test' -Action $action -Trigger (New-ScheduledTaskTrigger -AtStartup) -Principal $principal -Force -ErrorAction Stop
        Write-Info "This PC restarts at the end. Do NOT log in for 15 minutes, then read $result"
        $script:restartNow = $true
    }
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
# Everything that helps after a failure goes into the one log folder.
$collect = @(
    @{ To = 'jellyfin-log'; From = (Join-Path $P.Data 'log') }
    @{ To = 'organizer-journal'; From = $P.Journal }
    @{ To = 'kit-state'; From = (Join-Path (Join-Path $KitRoot 'scripts') '.state') }
)
if ($OnWindows) { $collect += @{ To = 'jellyfin-log-default-folder'; From = (Join-Path $env:ProgramData 'Jellyfin\Server\log') } }
foreach ($item in $collect) {
    if (-not (Test-Path -LiteralPath $item.From)) { continue }
    $target = Join-Path $script:LogDir $item.To
    $null = New-Item -ItemType Directory -Path $target -Force
    Get-ChildItem -LiteralPath $item.From -Force | Copy-Item -Destination $target -Recurse -Force -ErrorAction SilentlyContinue
}
foreach ($line in (Format-SummaryText $script:Steps)) { Write-Line $line }
Write-Line "Logs: $($script:LogDir)"
$markdown = (Format-SummaryMarkdown $script:Steps "Kit on Windows, PowerShell $($PSVersionTable.PSVersion)") -join "`n"
[System.IO.File]::WriteAllText((Join-Path $script:LogDir 'summary.md'), $markdown, $script:Utf8)
if ($env:GITHUB_STEP_SUMMARY) { [System.IO.File]::AppendAllText($env:GITHUB_STEP_SUMMARY, $markdown + "`n", $script:Utf8) }

if ($restartNow) { Restart-Computer -Force }
if (@($script:Steps | Where-Object { $_.Status -eq 'FAIL' }).Count -gt 0) { exit 1 }
exit 0
