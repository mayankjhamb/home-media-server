<#
.SYNOPSIS
    Checks if this PC is ready to become a Jellyfin media server.
.DESCRIPTION
    Read-only: nothing is changed. Prints a table with PASS, WARN, FAIL or
    INFO per check. Exit code is 1 if any check FAILs, otherwise 0.
    Needs config\settings.json (copy settings.example.json first).
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\00-preflight.ps1
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Join-Path $PSScriptRoot 'lib') 'Common.ps1')

# All checks use Windows-only tools, so stop politely elsewhere.
if (-not (Test-IsWindows)) {
    Write-Fail 'This script only runs on Windows. Run it on the media server PC.'
    exit 1
}

$results = New-Object System.Collections.ArrayList

function Add-Result {
    param(
        [ValidateSet('PASS', 'WARN', 'FAIL', 'INFO')][string]$Status,
        [string]$Check,
        [string]$Detail
    )
    [void]$results.Add((New-Object PSObject -Property @{ Status = $Status; Check = $Check; Detail = $Detail }))
}

# One broken check must not hide the results of the others.
function Invoke-Check {
    param([string]$Name, [scriptblock]$Script)
    try { & $Script }
    catch { Add-Result WARN $Name "Could not check: $($_.Exception.Message)" }
}

# Runs a program and returns its text, or $null if it failed.
# 'Continue' is needed: PowerShell 5.1 treats any error text as a crash.
function Get-ProgramOutput {
    param([string]$Name, [string[]]$Arguments)
    $command = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { return $null }
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $command.Path $Arguments 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        return (@($output) -join "`n").Trim()
    }
    catch { return $null }
}

Write-Step 'Checking this PC (read-only)...'

# Settings are needed for the folder checks.
$settings = $null
try {
    $settings = Get-KitSettings
    Add-Result PASS 'Settings file' 'config\settings.json loaded.'
}
catch {
    Add-Result FAIL 'Settings file' $_.Exception.Message
}

# Windows 11 is build 22000 or newer.
Invoke-Check 'Windows version' {
    $os = Get-CimInstance Win32_OperatingSystem
    $build = [int]$os.BuildNumber
    $text = "$($os.Caption), build $build"
    if ($build -ge 22000) { Add-Result PASS 'Windows version' $text }
    elseif ($build -ge 17763) { Add-Result WARN 'Windows version' "$text. The kit is made for Windows 11." }
    else { Add-Result FAIL 'Windows version' "$text. Too old, please upgrade to Windows 11." }
}

# The other scripts change system settings, which needs Administrator.
Invoke-Check 'Administrator' {
    try {
        Assert-Admin
        Add-Result PASS 'Administrator' 'Running as Administrator.'
    }
    catch { Add-Result FAIL 'Administrator' $_.Exception.Message }
}

# The NVIDIA card converts video for devices that cannot play the original.
Invoke-Check 'NVIDIA GPU' {
    $gpus = @(Get-CimInstance Win32_VideoController | Where-Object { $_.Name -match 'NVIDIA' })
    if ($gpus.Count -eq 0) {
        Add-Result FAIL 'NVIDIA GPU' 'No NVIDIA GPU found. Install the driver from nvidia.com.'
    }
    else {
        Add-Result PASS 'NVIDIA GPU' "$($gpus[0].Name), Windows driver $($gpus[0].DriverVersion)"
    }
    $smi = Get-ProgramOutput 'nvidia-smi' @('--query-gpu=name,driver_version', '--format=csv,noheader')
    if ($smi) { Add-Result PASS 'nvidia-smi' $smi }
    else { Add-Result WARN 'nvidia-smi' 'Not found or failed. Install or update the NVIDIA driver.' }
}

Invoke-Check 'Memory (RAM)' {
    $gb = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
    if ($gb -ge 15) { Add-Result PASS 'Memory (RAM)' "$gb GB" }
    else { Add-Result WARN 'Memory (RAM)' "$gb GB. 16 GB is recommended for good caching." }
}

if ($settings) {
    # The database, posters and seek previews are many small files: use an SSD.
    Invoke-Check 'Data folder drive' {
        $info = Get-DriveInfoForPath -Path $settings.jellyfin.dataDir
        $text = "$($settings.jellyfin.dataDir): type $($info.MediaType), free $($info.FreeGB) GB"
        if ($null -eq $info.FreeGB) {
            Add-Result FAIL 'Data folder drive' "Cannot read the drive for $($settings.jellyfin.dataDir). Use a local drive."
        }
        elseif ($info.FreeGB -lt 30) {
            Add-Result FAIL 'Data folder drive' "$text. At least 30 GB free is needed."
        }
        elseif ($info.MediaType -ne 'SSD') {
            Add-Result WARN 'Data folder drive' "$text. Image cache and trickplay (seek previews) need a fast disk (SSD)."
        }
        else { Add-Result PASS 'Data folder drive' $text }
    }

    # Media folders: scan roots must exist; other folders may be created later.
    Invoke-Check 'Media folders' {
        foreach ($path in @($settings.media.scanRoots)) {
            if (Test-Path -LiteralPath $path) { Add-Result PASS 'Scan root' $path }
            else { Add-Result FAIL 'Scan root' "$path does not exist. Is the disk connected? Fix media.scanRoots." }
        }
        foreach ($path in @($settings.media.moviesDir, $settings.media.showsDir)) {
            if (Test-Path -LiteralPath $path) { Add-Result PASS 'Library folder' $path }
            else { Add-Result INFO 'Library folder' "$path does not exist yet." }
        }
        foreach ($path in @($settings.media.homeMediaDirs)) {
            if (Test-Path -LiteralPath $path) { Add-Result PASS 'Home media folder' $path }
            else { Add-Result WARN 'Home media folder' "$path does not exist. Create it or remove it from settings." }
        }
    }

    # NTFS supports instant "new file" detection and very large files.
    Invoke-Check 'Media drive format' {
        $seen = @{}
        foreach ($path in @($settings.media.scanRoots)) {
            $info = Get-DriveInfoForPath -Path $path
            if (-not $info.DriveLetter) {
                Add-Result WARN 'Media drive format' "$path has no drive letter (network path?). A local disk is better."
                continue
            }
            if ($seen.ContainsKey($info.DriveLetter)) { continue }
            $seen[$info.DriveLetter] = $true
            $label = "Drive $($info.DriveLetter): $($info.FileSystem)"
            if (-not $info.FileSystem) { Add-Result WARN 'Media drive format' "Drive $($info.DriveLetter): cannot be read." }
            elseif ($info.FileSystem -eq 'NTFS') { Add-Result PASS 'Media drive format' $label }
            elseif ($info.FileSystem -eq 'FAT32') { Add-Result WARN 'Media drive format' "$label. No real-time monitoring, and files cannot be over 4 GB." }
            elseif ($info.FileSystem -eq 'exFAT') { Add-Result WARN 'Media drive format' "$label. No real-time monitoring; use scheduled library scans." }
            else { Add-Result WARN 'Media drive format' "$label. NTFS is recommended." }
        }
    }
}

# Network: firewall rules of this kit work on "Private" networks only.
Invoke-Check 'Network' {
    $adapter = Get-PrimaryNetworkAdapter
    if (-not $adapter) {
        Add-Result FAIL 'Network' 'No network connection with a gateway. Connect the PC to your router.'
        return
    }

    $connection = Get-NetConnectionProfile -InterfaceIndex $adapter.ifIndex -ErrorAction SilentlyContinue
    if (-not $connection) {
        Add-Result WARN 'Network profile' 'Could not read the network profile.'
    }
    elseif ("$($connection.NetworkCategory)" -eq 'Public') {
        Add-Result FAIL 'Network profile' "'$($connection.Name)' is Public, so TVs and phones are blocked. Fix (home network only): powershell -ExecutionPolicy Bypass -File .\scripts\02-windows-tuning.ps1 -SetNetworkPrivate"
    }
    elseif ("$($connection.NetworkCategory)" -eq 'Private') {
        Add-Result PASS 'Network profile' "'$($connection.Name)' is Private."
    }
    else {
        Add-Result WARN 'Network profile' "Profile is $($connection.NetworkCategory). The kit firewall rules apply to Private only."
    }

    # Wired gigabit avoids buffering with big video files.
    $bits = [double]0
    if ($adapter.PSObject.Properties['ReceiveLinkSpeed'] -and $adapter.ReceiveLinkSpeed) { $bits = [double]$adapter.ReceiveLinkSpeed }
    $text = "$($adapter.Name): $($adapter.InterfaceDescription), $($adapter.LinkSpeed)"
    if ("$($adapter.PhysicalMediaType)" -match '802\.11|Wireless') {
        Add-Result WARN 'Network adapter' "$text. Wi-Fi: use a cable to the router if you can."
    }
    elseif ($bits -gt 0 -and $bits -lt 1000000000) {
        Add-Result WARN 'Network adapter' "$text. Below 1 Gbps: check the cable and router port."
    }
    else { Add-Result PASS 'Network adapter' $text }

    $addresses = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    foreach ($address in $addresses) {
        if ("$($address.PrefixOrigin)" -eq 'Dhcp') {
            Add-Result INFO 'IPv4 address' "$($address.IPAddress) (from DHCP). Reserve it in your router so it never changes."
        }
        else {
            Add-Result INFO 'IPv4 address' "$($address.IPAddress) (set by hand: $($address.PrefixOrigin)). Make sure the router does not give it to another device."
        }
    }
}

# 8096 is Jellyfin's web port; another program on it would block Jellyfin.
Invoke-Check 'Port 8096' {
    $listeners = @(Get-NetTCPConnection -LocalPort 8096 -State Listen -ErrorAction SilentlyContinue)
    if ($listeners.Count -eq 0) {
        Add-Result PASS 'Port 8096' 'Free.'
        return
    }
    $process = Get-Process -Id $listeners[0].OwningProcess -ErrorAction SilentlyContinue
    $name = 'unknown'
    if ($process) { $name = $process.ProcessName }
    if ($name -like 'jellyfin*') { Add-Result PASS 'Port 8096' 'Used by Jellyfin.' }
    else { Add-Result FAIL 'Port 8096' "Used by another program: $name (process id $($listeners[0].OwningProcess)). Close it." }
}

# Tools used by the other kit scripts.
Invoke-Check 'winget' {
    if (Get-Command winget -ErrorAction SilentlyContinue) { Add-Result PASS 'winget' 'Available.' }
    else { Add-Result WARN 'winget' 'Not found. Install "App Installer" from the Microsoft Store.' }
}

Invoke-Check 'Python 3.11+' {
    $found = $null
    foreach ($candidate in @(@('python', '--version'), @('py', '-3', '--version'))) {
        $rest = @($candidate[1..($candidate.Count - 1)])
        $text = Get-ProgramOutput $candidate[0] $rest
        if ($text -and $text -match 'Python (\d+\.\d+\.\d+)' -and [version]$Matches[1] -ge [version]'3.11') {
            $found = $text
            break
        }
    }
    if ($found) { Add-Result PASS 'Python 3.11+' $found }
    else { Add-Result WARN 'Python 3.11+' 'Needed for the organizer. Run: winget install Python.Python.3.12  (then open a new window)' }
}

# Show the table and a short summary.
$results | Format-Table -Property Status, Check, Detail -AutoSize -Wrap | Out-Host
$fails = @($results | Where-Object { $_.Status -eq 'FAIL' }).Count
$warns = @($results | Where-Object { $_.Status -eq 'WARN' }).Count
if ($fails -gt 0) {
    Write-Fail "$fails check(s) failed, $warns warning(s). Fix the FAIL rows and run this again."
    exit 1
}
if ($warns -gt 0) { Write-Warn "No failures, $warns warning(s). You can continue; read the WARN rows." }
else { Write-Ok 'All checks passed.' }
exit 0
