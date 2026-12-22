<#
.SYNOPSIS
    Makes a .jpg copy of every iPhone .heic/.heif photo, so Jellyfin can show it.
.DESCRIPTION
    Jellyfin 12.4 does not show HEIC photos. For each one this script creates a
    .jpg with the same name in the same folder (quality 92, photo information
    kept, same "modified" date).
    Originals are never changed, moved or deleted. An existing .jpg is never
    overwritten. Live Photo videos (.mov) are left alone.
    Needs ImageMagick (01-install.ps1 -InstallImageMagick). Safe to run again,
    for example after copying new photos from your phone.
    The list of .jpg files made by this script is kept in
    scripts\.state\heic-converted.txt; failures go to heic-failed-<date>.log.
.PARAMETER Path
    Folder(s) to convert, including sub-folders.
    Default: media.homeMediaDirs from settings.json.
.PARAMETER SettingsPath
    Settings file to use. Default: config\settings.json.
.EXAMPLE
    .\scripts\07-convert-heic.ps1 -WhatIf
.EXAMPLE
    .\scripts\07-convert-heic.ps1
.EXAMPLE
    .\scripts\07-convert-heic.ps1 -Path "D:\Photos\2025"
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string[]]$Path,
    [string]$SettingsPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Join-Path $PSScriptRoot 'lib') 'Common.ps1')

# A window opened before ImageMagick was installed does not see it on PATH yet,
# so also look in Program Files.
function Find-Magick {
    $command = Get-Command magick -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Path }
    if ($env:ProgramFiles) {
        $file = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'ImageMagick*\magick.exe') -ErrorAction SilentlyContinue |
            Sort-Object FullName -Descending | Select-Object -First 1
        if ($file) { return $file.FullName }
    }
    return $null
}

# Runs magick and returns its exit code and messages.
function Invoke-Magick {
    param([string]$MagickPath, [string[]]$Arguments)
    # 'Continue': PowerShell 5.1 would crash on a harmless warning otherwise.
    $ErrorActionPreference = 'Continue'
    $output = & $MagickPath $Arguments 2>&1
    return New-Object PSObject -Property @{
        ExitCode = $LASTEXITCODE
        Text     = (@($output | ForEach-Object { "$_" }) -join ' ')
    }
}

# Converts ONE photo. It writes to a temporary file first and renames it only
# after checking it, so a half-written .jpg can never appear.
# $Converter gets (source, temporary file); $Verifier gets (temporary file).
# Both throw on failure.
function Convert-OneHeic {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [System.IO.FileInfo]$Source,
        [hashtable]$Made,
        [scriptblock]$Converter,
        [scriptblock]$Verifier
    )
    $target = [System.IO.Path]::ChangeExtension($Source.FullName, '.jpg')
    $result = New-Object PSObject -Property @{ Status = ''; Target = $target; Message = '' }

    if (Test-Path -LiteralPath $target) {
        if ($Made.ContainsKey($target)) { $result.Status = 'AlreadyDone' }
        else { $result.Status = 'NameTaken' }
        return $result
    }
    if (-not $PSCmdlet.ShouldProcess($Source.FullName, "Create $target")) {
        $result.Status = 'WouldConvert'
        return $result
    }

    # A random name: it cannot collide with any file of yours.
    $temp = Join-Path $Source.DirectoryName ('heic2jpg-{0}.tmp' -f [guid]::NewGuid().ToString('N'))
    try {
        & $Converter $Source.FullName $temp | Out-Null
        if (-not (Test-Path -LiteralPath $temp) -or (Get-Item -LiteralPath $temp -Force).Length -eq 0) {
            throw 'No output, or an empty file, was produced.'
        }
        & $Verifier $temp | Out-Null
        [System.IO.File]::SetLastWriteTimeUtc($temp, $Source.LastWriteTimeUtc)
        # Move fails if the .jpg appeared meanwhile, so nothing is overwritten.
        [System.IO.File]::Move($temp, $target)
        $result.Status = 'Converted'
    }
    catch {
        $result.Status = 'Failed'
        $result.Message = $_.Exception.Message
    }
    finally {
        # Only our own temporary file from this run can be deleted here.
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }
    return $result
}

# Converts every HEIC/HEIF file below the folders and counts what happened.
function Invoke-HeicConversion {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string[]]$Folders,
        [string]$StateDir,
        [scriptblock]$Converter,
        [scriptblock]$Verifier
    )
    $count = @{ Converted = 0; WouldConvert = 0; AlreadyDone = 0; NameTaken = 0; Failed = 0 }
    $manifest = Join-Path $StateDir 'heic-converted.txt'
    $log = Join-Path $StateDir ('heic-failed-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

    # Remembers which .jpg files are ours, to report skips correctly.
    $made = @{}
    if (Test-Path -LiteralPath $manifest) {
        foreach ($line in @(Get-Content -LiteralPath $manifest -Encoding UTF8)) {
            if ($line) { $made[$line] = $true }
        }
    }
    if (-not (Test-Path -LiteralPath $StateDir) -and $PSCmdlet.ShouldProcess($StateDir, 'Create folder')) {
        New-Item -ItemType Directory -Path $StateDir -Force | Out-Null
    }

    $seen = @{}
    foreach ($folder in $Folders) {
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
            Write-Warn "Folder not found, skipped: $folder"
            continue
        }
        Write-Step "Looking in $folder"
        # "._name" files are small leftovers from Mac computers, not photos.
        $files = @(Get-ChildItem -LiteralPath $folder -Recurse -File -ErrorAction SilentlyContinue -ErrorVariable scanErrors |
                Where-Object { $_.Extension -match '^\.(heic|heif)$' -and -not $_.Name.StartsWith('._') })
        foreach ($problem in $scanErrors) { Write-Warn "Could not look inside: $($problem.Exception.Message)" }
        Write-Host "       Found $($files.Count) HEIC/HEIF file(s)."

        $index = 0
        foreach ($file in $files) {
            $index++
            # The same folder may be listed twice (or one inside another).
            if ($seen.ContainsKey($file.FullName)) { continue }
            $seen[$file.FullName] = $true
            Write-Progress -Activity 'Converting HEIC photos' -Status "$index of $($files.Count): $($file.Name)" -PercentComplete (100 * $index / $files.Count)

            $result = Convert-OneHeic -Source $file -Made $made -Converter $Converter -Verifier $Verifier
            $count[$result.Status]++
            if ($result.Status -eq 'Converted') {
                $made[$result.Target] = $true
                # Saved at once, so stopping the script loses nothing.
                Add-Content -LiteralPath $manifest -Value $result.Target -Encoding UTF8
            }
            elseif ($result.Status -eq 'Failed') {
                Write-Warn "Failed: $($file.FullName)"
                Add-Content -LiteralPath $log -Value "$($file.FullName)`t$($result.Message)" -Encoding UTF8
            }
        }
        Write-Progress -Activity 'Converting HEIC photos' -Completed
    }

    Write-Step 'Summary'
    if ($count.WouldConvert -gt 0) { Write-Host "       Would convert:             $($count.WouldConvert)" }
    Write-Host "       Converted:                 $($count.Converted)"
    Write-Host "       Skipped, done earlier:     $($count.AlreadyDone)"
    Write-Host "       Skipped, .jpg name in use: $($count.NameTaken)"
    Write-Host "       Failed:                    $($count.Failed)"
    if ($count.Failed -gt 0) { Write-Warn "List of failed files: $log" }
    return $count
}

# --- Main. ---
if (-not (Test-IsWindows)) {
    Write-Fail 'This script only runs on Windows. Run it on the media server PC.'
    exit 1
}

try {
    $magick = Find-Magick
    if (-not $magick) {
        throw 'ImageMagick ("magick") is not installed. Run .\scripts\01-install.ps1 -InstallImageMagick  (or: winget install ImageMagick.ImageMagick), then run this again.'
    }
    # Without HEIC support every file would fail, so check once up front.
    $formats = Invoke-Magick $magick @('-list', 'format')
    if ($formats.Text -notmatch 'HEIC\*?\s+(HEIC\s+)?r[w\-][+\-]') {
        throw "This ImageMagick cannot read HEIC files: $magick. Install the current version: winget install ImageMagick.ImageMagick"
    }

    $folders = $Path
    if (-not $folders) { $folders = @((Get-KitSettings -Path $SettingsPath).media.homeMediaDirs) }

    # [0] = the main picture only. ImageMagick turns the photo upright itself and
    # keeps the camera information, so no rotate or strip options are used.
    $converter = {
        param($Source, $Target)
        $run = Invoke-Magick $magick @("$Source[0]", '-quality', '92', "jpg:$Target")
        if ($run.ExitCode -ne 0) { throw "magick failed: $($run.Text)" }
    }
    $verifier = {
        param($Target)
        $run = Invoke-Magick $magick @('identify', "jpg:$Target")
        if ($run.ExitCode -ne 0) { throw "The new file cannot be read: $($run.Text)" }
    }

    $count = Invoke-HeicConversion -Folders $folders -StateDir (Join-Path $PSScriptRoot '.state') -Converter $converter -Verifier $verifier
    if ($count.Failed -gt 0) { exit 1 }
    exit 0
}
catch {
    Write-Fail $_.Exception.Message
    exit 1
}
