<#
.SYNOPSIS
    Backs up the Jellyfin settings and database to a zip file.
.DESCRIPTION
    Saves the folders config, data, root and plugins from jellyfin.dataDir to
    backup.targetDir as jellyfin-backup-YYYYMMDD-HHMMSS.zip. Keeps the newest
    backup.keepLast files. Only files with that exact name pattern are deleted.
    Not saved: cache, transcodes, logs, seek previews, extracted subtitles
    (Jellyfin makes them again), and metadata images unless -IncludeMetadata.
    Media files are NOT backed up. The zip holds password hashes and API
    keys, so keep it private. A backup on the same disk as the media does not
    protect you if that disk dies: copy it elsewhere sometimes.

    HOW TO RESTORE (use the same Jellyfin version as when backed up):
      1. Stop Jellyfin (tray icon > Exit, or: Stop-Service JellyfinServer).
      2. In jellyfin.dataDir rename config, data, root and plugins
         (for example data -> data.old). Do not mix old and restored files.
      3. Right-click the zip > Extract All, into jellyfin.dataDir.
      4. Start Jellyfin. Delete the .old folders when all works.
.PARAMETER StopServer
    Stop Jellyfin during the copy (safest) and start it again afterwards.
.PARAMETER IncludeMetadata
    Also save the metadata folder (posters, images). Can be many GB.
.PARAMETER Register
    Create a weekly Windows task (Sunday 04:00) that runs this script. Add
    -StopServer and/or -IncludeMetadata to use them in the weekly run.
    If Jellyfin is not a Windows service, you must be logged in at that time.
.PARAMETER Unregister
    Remove the weekly task.
.EXAMPLE
    .\scripts\05-backup.ps1 -StopServer
.EXAMPLE
    .\scripts\05-backup.ps1 -Register -StopServer
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$StopServer,
    [switch]$IncludeMetadata,
    [switch]$Register,
    [switch]$Unregister
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Join-Path $PSScriptRoot 'lib') 'Common.ps1')

if (-not (Test-IsWindows)) {
    Write-Fail 'This script only runs on Windows. Run it on the media server PC.'
    exit 1
}

$taskName = 'Home Media Server - Jellyfin backup'
$serviceName = 'JellyfinServer'
$filePattern = '^jellyfin-backup-\d{8}-\d{6}\.zip$'

# A weekly task means backups happen without you remembering them.
function Register-BackupTask {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    $arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $PSScriptRoot '05-backup.ps1')
    if ($StopServer) { $arguments += ' -StopServer' }
    if ($IncludeMetadata) { $arguments += ' -IncludeMetadata' }
    if (-not $PSCmdlet.ShouldProcess($taskName, 'Create or replace weekly task (Sunday 04:00)')) { return }

    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $action = New-ScheduledTaskAction -Execute $exe -Argument $arguments
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '04:00'
    # If the PC was off on Sunday, run at the next chance.
    $options = New-ScheduledTaskSettingsSet -StartWhenAvailable
    # A service can be handled by SYSTEM. A tray app must be restarted as you,
    # otherwise it would come back under the wrong account.
    if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    }
    else {
        $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    }
    # -Force replaces an existing task, so re-running is safe.
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $options -Principal $principal -Force -ErrorAction Stop | Out-Null
    Write-Ok "Task created: $taskName"
}

function Unregister-BackupTask {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    if (-not (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue)) {
        Write-Ok 'The weekly task does not exist. Nothing to remove.'
        return
    }
    if ($PSCmdlet.ShouldProcess($taskName, 'Remove scheduled task')) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction Stop
        Write-Ok "Task removed: $taskName"
    }
}

# Remembers how Jellyfin is running now, so it can be started the same way.
function Get-ServerState {
    $service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
    return New-Object PSObject -Property @{
        Service = [bool]($service -and "$($service.Status)" -ne 'Stopped')
        Tray    = @(Get-CimInstance Win32_Process -Filter "Name='Jellyfin.Windows.Tray.exe'")
        Server  = @(Get-CimInstance Win32_Process -Filter "Name='jellyfin.exe'")
    }
}

function Stop-Server {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($State, $Settings)
    if ($State.Service) {
        Stop-Service -Name $serviceName -Force
        return
    }
    # The tray app is stopped first so it does not restart the server.
    foreach ($item in $State.Tray) {
        if ($PSCmdlet.ShouldProcess($item.Name, 'Stop process')) { Stop-Process -Id $item.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    if ($State.Server.Count -eq 0) { return }
    # Ask Jellyfin to close cleanly; force it only if that does not work.
    $key = $Settings.jellyfin.PSObject.Properties['apiKey']
    if ($key -and $key.Value) {
        try {
            Invoke-Jellyfin -Method POST -Path '/System/Shutdown' -Settings $Settings | Out-Null
            Wait-Process -Id @($State.Server | ForEach-Object { $_.ProcessId }) -Timeout 60 -ErrorAction SilentlyContinue
        }
        catch { Write-Warn "Clean shutdown failed: $($_.Exception.Message)" }
    }
    foreach ($item in $State.Server) {
        if (Get-Process -Id $item.ProcessId -ErrorAction SilentlyContinue) {
            if ($PSCmdlet.ShouldProcess($item.Name, 'Force stop process')) {
                Stop-Process -Id $item.ProcessId -Force
                Wait-Process -Id $item.ProcessId -Timeout 30 -ErrorAction SilentlyContinue
            }
        }
    }
}

function Start-Server {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($State)
    if (-not $PSCmdlet.ShouldProcess('Jellyfin', 'Start again')) { return }
    if ($State.Service) {
        Start-Service -Name $serviceName
    }
    elseif ($State.Tray.Count -gt 0) {
        # The tray app starts the server itself.
        Start-Process -FilePath $State.Tray[0].ExecutablePath
    }
    else {
        foreach ($item in $State.Server) {
            # Reuse the old command line so the same folders are used.
            $arguments = ($item.CommandLine -replace '^\s*("[^"]*"|\S+)\s*', '')
            $start = @{ FilePath = $item.ExecutablePath; WorkingDirectory = (Split-Path -Parent $item.ExecutablePath); WindowStyle = 'Hidden' }
            if ($arguments) { $start.ArgumentList = $arguments }
            Start-Process @start
        }
    }
    Write-Ok 'Jellyfin started again.'
}

# Lists the files to save, leaving out things Jellyfin can create again.
function Get-BackupFile {
    param([string]$Root, [string[]]$Folders, [string[]]$Exclude)
    foreach ($folder in $Folders) {
        $path = Join-Path $Root $folder
        if (-not (Test-Path -LiteralPath $path)) { continue }
        Get-ChildItem -LiteralPath $path -Recurse -File -Force | Where-Object {
            $full = $_.FullName
            @($Exclude | Where-Object { $full.StartsWith($_ + '\', [System.StringComparison]::OrdinalIgnoreCase) }).Count -eq 0
        }
    }
}

function Add-ZipFile {
    param($Zip, [System.IO.FileInfo]$File, [string]$EntryName)
    # Allow other programs to keep writing while we read.
    $share = [System.IO.FileShare]'ReadWrite, Delete'
    $source = New-Object System.IO.FileStream($File.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    try {
        # -shm is a small helper file that SQLite may lock and can rebuild.
        if ($File.Name -like '*-shm') {
            $memory = New-Object System.IO.MemoryStream
            try { $source.CopyTo($memory) }
            catch {
                Write-Warn "Skipped locked file $($File.Name) (SQLite rebuilds it)."
                return
            }
            $source.Dispose()
            $source = $memory
            $source.Position = 0
        }
        $entry = $Zip.CreateEntry($EntryName, [System.IO.Compression.CompressionLevel]::Optimal)
        if ($File.LastWriteTime.Year -ge 1980) { $entry.LastWriteTime = [System.DateTimeOffset]$File.LastWriteTime }
        $target = $entry.Open()
        try { $source.CopyTo($target) }
        finally { $target.Dispose() }
    }
    finally { $source.Dispose() }
}

function New-BackupZip {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([System.IO.FileInfo[]]$Files, [string]$Root, [string]$Destination)
    if (-not $PSCmdlet.ShouldProcess($Destination, "Write backup of $($Files.Count) files")) { return }
    Add-Type -AssemblyName System.IO.Compression
    $folder = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }

    # Write to a .partial file first, so a broken run never looks like a backup.
    $partial = "$Destination.partial"
    try {
        $stream = New-Object System.IO.FileStream($partial, [System.IO.FileMode]::Create)
        try {
            $zip = New-Object System.IO.Compression.ZipArchive($stream, [System.IO.Compression.ZipArchiveMode]::Create)
            try {
                foreach ($file in $Files) {
                    $name = $file.FullName.Substring($Root.Length).TrimStart('\').Replace('\', '/')
                    Add-ZipFile -Zip $zip -File $file -EntryName $name
                }
            }
            finally { $zip.Dispose() }
        }
        finally { $stream.Dispose() }
        Move-Item -LiteralPath $partial -Destination $Destination -Force
    }
    finally {
        if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }
    }
    Write-Ok "Backup written: $Destination"
}

# Delete old backups, but only files that match our own name pattern.
function Remove-OldBackup {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Folder, [int]$Keep)
    if (-not (Test-Path -LiteralPath $Folder)) { return }
    $old = @(Get-ChildItem -LiteralPath $Folder -File | Where-Object { $_.Name -match $filePattern } |
            Sort-Object -Property Name -Descending | Select-Object -Skip $Keep)
    foreach ($file in $old) {
        if ($PSCmdlet.ShouldProcess($file.FullName, 'Delete old backup')) {
            Remove-Item -LiteralPath $file.FullName -Force
            Write-Ok "Deleted old backup: $($file.Name)"
        }
    }
}

function Invoke-Backup {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    $settings = Get-KitSettings
    $keep = [int]$settings.backup.keepLast
    if ($keep -lt 1) { throw 'backup.keepLast in settings.json must be 1 or more.' }

    $root = [System.IO.Path]::GetFullPath($settings.jellyfin.dataDir).TrimEnd('\')
    $targetDir = [System.IO.Path]::GetFullPath($settings.backup.targetDir)
    if (-not (Test-Path -LiteralPath $root)) { throw "jellyfin.dataDir does not exist: $root" }

    $folders = @('config', 'data', 'root', 'plugins')
    if ($IncludeMetadata) { $folders += 'metadata' }
    $exclude = @('data\trickplay', 'data\subtitles', 'data\attachments', 'data\keyframes', 'data\transcodes', 'data\backups') |
        ForEach-Object { Join-Path $root $_ }
    $exclude = @($exclude) + @($settings.jellyfin.cacheDir, $settings.jellyfin.transcodeDir, $targetDir |
            ForEach-Object { [System.IO.Path]::GetFullPath($_).TrimEnd('\') })

    $destination = Join-Path $targetDir ('jellyfin-backup-{0}.zip' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $state = Get-ServerState
    $running = $state.Service -or $state.Tray.Count -gt 0 -or $state.Server.Count -gt 0
    $stopped = $false
    try {
        if ($StopServer -and $running) {
            if ($PSCmdlet.ShouldProcess('Jellyfin', 'Stop during backup')) {
                Write-Step 'Stopping Jellyfin'
                # Set first, so a half-finished stop is still followed by a start.
                $stopped = $true
                Stop-Server -State $state -Settings $settings
            }
        }
        elseif ($running) {
            Write-Warn 'Jellyfin is running. The database is copied with its -wal/-shm files; this is usually fine, but -StopServer is safest.'
        }

        # Collect the list after stopping, because stopping changes the files.
        Write-Step "Collecting files from $root"
        $files = @(Get-BackupFile -Root $root -Folders $folders -Exclude $exclude)
        if (@($files | Where-Object { $_.Extension -eq '.db' }).Count -eq 0) {
            throw "No database (*.db) found under $root. Check jellyfin.dataDir in settings.json."
        }
        New-BackupZip -Files $files -Root $root -Destination $destination
    }
    finally {
        if ($stopped) { Start-Server -State $state }
    }
    Remove-OldBackup -Folder $targetDir -Keep $keep
}

try {
    if ($Register -and $Unregister) { throw 'Use -Register or -Unregister, not both.' }
    if (-not $WhatIfPreference) { Assert-Admin }

    if ($Register) { Register-BackupTask }
    elseif ($Unregister) { Unregister-BackupTask }
    else { Invoke-Backup }
}
catch {
    # A clear exit code lets Task Scheduler show that the backup failed.
    Write-Fail $_.Exception.Message
    exit 1
}
exit 0
