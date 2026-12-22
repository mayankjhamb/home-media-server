<#
.SYNOPSIS
    Shared helper functions for the Home Media Server setup kit.
.DESCRIPTION
    Do not run this file. Each kit script loads it by "dot-sourcing" it.
    It has no param() block on purpose: a param block in a dot-sourced file
    would overwrite variables (such as $PSCmdlet) of the calling script.
.EXAMPLE
    . (Join-Path (Join-Path $PSScriptRoot 'lib') 'Common.ps1')
    $settings = Get-KitSettings
#>

# Strict mode and "stop on error" catch typos and stop before a half-done change.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Messages: one prefix and colour per kind, so output is easy to scan. ---
function Write-Step {
    param([Parameter(Mandatory = $true, Position = 0)][string]$Message)
    Write-Host "[STEP] $Message" -ForegroundColor Cyan
}

function Write-Ok {
    param([Parameter(Mandatory = $true, Position = 0)][string]$Message)
    Write-Host "[ OK ] $Message" -ForegroundColor Green
}

function Write-Warn {
    param([Parameter(Mandatory = $true, Position = 0)][string]$Message)
    Write-Host "[WARN] $Message" -ForegroundColor Yellow
}

function Write-Fail {
    param([Parameter(Mandatory = $true, Position = 0)][string]$Message)
    Write-Host "[FAIL] $Message" -ForegroundColor Red
}

# --- Platform and rights checks. ---
# $IsWindows does not exist in Windows PowerShell 5.1, so ask .NET instead.
function Test-IsWindows {
    return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

# Most system changes fail half-way without Administrator rights, so check first.
function Assert-Admin {
    if (-not (Test-IsWindows)) {
        throw 'This script only runs on Windows.'
    }
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Administrator rights are needed. Right-click PowerShell, choose "Run as administrator", then run this script again.'
    }
}

# --- Settings. ---
# Keys that start with "_" are comments in settings.json, so drop them.
function Remove-CommentKey {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Changes only an in-memory object.')]
    param($Node)
    if ($Node -isnot [System.Management.Automation.PSCustomObject]) { return }
    foreach ($name in @($Node.PSObject.Properties | ForEach-Object { $_.Name })) {
        if ($name.StartsWith('_')) {
            $Node.PSObject.Properties.Remove($name)
        }
        else {
            Remove-CommentKey -Node $Node.$name
        }
    }
}

# Is $Child the same folder as $Parent, or somewhere below it?
function Test-PathInside {
    param([string]$Child, [string]$Parent)
    $full = @($Child, $Parent | ForEach-Object {
            $text = $_
            # Windows only: removes ".." and "." parts, so they cannot hide the real folder.
            if (Test-IsWindows) { $text = [System.IO.Path]::GetFullPath($text) }
            $text.Replace('/', '\').TrimEnd('\') + '\'
        })
    return $full[0].StartsWith($full[1], [System.StringComparison]::OrdinalIgnoreCase)
}

# Jellyfin DELETES the files below its transcode folder: older than 1 day at every start and
# once a day, and ALL of them at the first playback. In its cache folder: older than 30 days.
# A typo there could wipe your photos, so stop at once.
function Assert-SafeTempFolder {
    param($Settings)
    $keep = @()
    foreach ($name in 'scanRoots', 'moviesDir', 'showsDir', 'homeMediaDirs', 'reviewDir', 'journalDir') {
        $property = $Settings.media.PSObject.Properties[$name]
        if ($property) { $keep += @($property.Value) }
    }
    $keep += @($Settings.backup.targetDir, $Settings.jellyfin.dataDir)
    foreach ($name in 'transcodeDir', 'cacheDir') {
        $folder = "$($Settings.jellyfin.$name)"
        if ($folder -match '^[A-Za-z]:[\\/]*$' -or $folder -match '^[\\/]+$') {
            throw "jellyfin.$name in the settings file is a whole drive ($folder). Jellyfin deletes files in this folder. Use a separate, empty folder."
        }
        $inside = @($keep)
        # The cache folder may hold the transcode folder, but not the other way round.
        if ($name -eq 'transcodeDir') { $inside += $Settings.jellyfin.cacheDir }
        foreach ($item in $inside) {
            if ($item -and (Test-PathInside -Child $item -Parent $folder)) {
                throw "jellyfin.$name in the settings file ($folder) contains $item. Jellyfin deletes files in this folder. Use a separate, empty folder."
            }
        }
    }
}

function Get-KitSettings {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Name is shared by all kit scripts.')]
    [CmdletBinding()]
    param([string]$Path)

    # Default: <kit>\config\settings.json (this file is in <kit>\scripts\lib).
    if (-not $Path) {
        $kitRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
        $Path = Join-Path (Join-Path $kitRoot 'config') 'settings.json'
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Settings file not found: $Path`nCopy config\settings.example.json to config\settings.json and change the paths."
    }
    try {
        $settings = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        throw "Settings file is not valid JSON: $Path`nTip: Windows paths need double backslashes, like D:\\Movies.`n$($_.Exception.Message)"
    }
    Remove-CommentKey -Node $settings

    # Check required keys now, so scripts do not fail half-way later.
    $required = @(
        'media.scanRoots', 'media.moviesDir', 'media.showsDir', 'media.homeMediaDirs',
        'jellyfin.url', 'jellyfin.dataDir', 'jellyfin.cacheDir', 'jellyfin.transcodeDir',
        'backup.targetDir', 'backup.keepLast'
    )
    $missing = @()
    foreach ($key in $required) {
        $node = $settings
        foreach ($part in $key.Split('.')) {
            if ($null -eq $node -or $null -eq $node.PSObject.Properties[$part]) {
                $node = $null
                break
            }
            $node = $node.PSObject.Properties[$part].Value
        }
        if ($null -eq $node -or "$node".Trim() -eq '') { $missing += $key }
    }
    if ($missing.Count -gt 0) {
        throw "Settings file $Path is missing these keys (see settings.example.json): $($missing -join ', ')"
    }
    Assert-SafeTempFolder -Settings $settings
    return $settings
}

# --- File systems. ---
# Tells if a disk format keeps permissions (who may read a file) for files and folders.
# 'Yes': NTFS and ReFS (ReFS is used by a Windows 11 Dev Drive).
# 'No': the FAT family; every account can read everything there.
# 'Unknown': any other name, or no name. The caller must not treat that as "all is fine".
function Get-FileSystemPermissionSupport {
    param([string]$FileSystem)
    $name = "$FileSystem".Trim()
    if ($name -eq '') { return 'Unknown' }
    if (@('NTFS', 'ReFS') -contains $name) { return 'Yes' }
    if (@('FAT', 'FAT12', 'FAT16', 'FAT32', 'exFAT') -contains $name) { return 'No' }
    return 'Unknown'
}

# --- Drives. ---
# Tells which drive a path is on, its free space, and if it is an SSD or HDD.
# The path does not need to exist yet. Values that cannot be read stay empty.
function Get-DriveInfoForPath {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $result = New-Object PSObject -Property @{
        Path        = $Path
        DriveLetter = $null
        FreeGB      = $null
        MediaType   = 'Unknown'
        FileSystem  = $null
    }
    # Network (\\server\share) and relative paths have no drive letter.
    if ($Path -notmatch '^([A-Za-z]):') { return $result }
    $letter = $Matches[1].ToUpperInvariant()
    $result.DriveLetter = $letter

    try {
        $drive = New-Object System.IO.DriveInfo($letter)
        if ($drive.IsReady) {
            $result.FreeGB = [math]::Round($drive.AvailableFreeSpace / 1GB, 1)
            $result.FileSystem = $drive.DriveFormat
        }
    }
    catch {
        Write-Verbose "Could not read drive ${letter}: $($_.Exception.Message)"
    }

    # Drive letter -> partition -> disk number -> physical disk.
    # USB disk cases often do not report a type; then it stays "Unknown".
    try {
        $number = (Get-Partition -DriveLetter $letter -ErrorAction Stop).DiskNumber
        $disk = @(Get-PhysicalDisk -ErrorAction Stop | Where-Object { "$($_.DeviceId)" -eq "$number" })
        if ($disk.Count -eq 1) {
            $type = "$($disk[0].MediaType)"
            if ($type -eq 'SSD' -or $type -eq '4') { $result.MediaType = 'SSD' }
            elseif ($type -eq 'HDD' -or $type -eq '3') { $result.MediaType = 'HDD' }
        }
    }
    catch {
        Write-Verbose "Could not read disk type for ${letter}: $($_.Exception.Message)"
    }
    return $result
}

# --- Network. ---
# Returns the adapter that carries the default route (the one your home
# network uses), or $null. Real network cards win over VPN/virtual adapters.
function Get-PrimaryNetworkAdapter {
    [CmdletBinding()]
    param()

    $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue)
    if ($routes.Count -eq 0) { return $null }
    $physical = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object { $_.ifIndex })
    $preferred = @($routes | Where-Object { $physical -contains $_.ifIndex })
    if ($preferred.Count -gt 0) { $routes = $preferred }

    # Windows picks the lowest (route metric + interface metric).
    $best = $routes | Sort-Object -Property @{ Expression = {
            $ip = Get-NetIPInterface -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
            if ($ip) { $_.RouteMetric + $ip.InterfaceMetric } else { $_.RouteMetric }
        }
    } | Select-Object -First 1
    return (Get-NetAdapter -InterfaceIndex $best.ifIndex -ErrorAction SilentlyContinue)
}

# --- Jellyfin API. ---
# Thin wrapper so every script sends the same header, encoding and errors.
# Anything except GET changes the server, so -WhatIf skips it (returns nothing).
# Lists with 0 or 1 items are unrolled by PowerShell: wrap the call in @().
function Invoke-Jellyfin {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param(
        [Parameter(Mandatory = $true)][string]$Method,
        [Parameter(Mandatory = $true)][string]$Path,
        $Body,
        $Settings
    )

    if (-not $Settings) { $Settings = Get-KitSettings }
    $uri = $Settings.jellyfin.url.TrimEnd('/') + '/' + $Path.TrimStart('/')

    $request = @{ Method = $Method; Uri = $uri; Headers = @{} }

    # The key is empty before the first setup; then send no header at all.
    $keyProperty = $Settings.jellyfin.PSObject.Properties['apiKey']
    if ($keyProperty -and $keyProperty.Value) {
        $request.Headers['Authorization'] = 'MediaBrowser Token="{0}"' -f $keyProperty.Value
    }

    # Send bytes: Windows PowerShell 5.1 would otherwise break non-English names.
    if ($PSBoundParameters.ContainsKey('Body') -and $null -ne $Body) {
        $json = ConvertTo-Json -InputObject $Body -Depth 20
        $request.Body = [System.Text.Encoding]::UTF8.GetBytes($json)
        $request.ContentType = 'application/json; charset=utf-8'
    }

    if ($Method -ne 'GET' -and -not $PSCmdlet.ShouldProcess($uri, "Jellyfin API $Method")) { return }

    try {
        $response = Invoke-RestMethod @request
    }
    catch {
        $status = ''
        $detail = ''
        $responseProperty = $_.Exception.PSObject.Properties['Response']
        if ($responseProperty -and $responseProperty.Value) {
            $status = "HTTP $([int]$responseProperty.Value.StatusCode). "
        }
        if ($_.ErrorDetails) { $detail = $_.ErrorDetails.Message }
        $hint = 'Is Jellyfin running? Check jellyfin.url in settings.json.'
        if ($status -like 'HTTP 401*' -or $status -like 'HTTP 403*') {
            $hint = 'Check jellyfin.apiKey in settings.json.'
        }
        elseif ($status) {
            $hint = ''
        }
        throw "Jellyfin request failed: $Method $uri. $status$($_.Exception.Message) $detail $hint"
    }
    return $response
}
