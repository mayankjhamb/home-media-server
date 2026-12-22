<#
.SYNOPSIS
    Installs Jellyfin and prepares it to start with the PC.
.DESCRIPTION
    1. Installs Jellyfin with winget (skipped if it is already installed).
    2. Creates the data, cache and transcode folders from config\settings.json.
    3. If Jellyfin runs as a Windows service: sets "Automatic (Delayed Start)"
       and moves a NOT YET SET UP server to jellyfin.dataDir. Existing data is
       never moved or deleted.
    4. Checks that the service account can read your media folders.
    5. Checks the NVIDIA driver and waits for Jellyfin to answer.
    Safe to run again. Use -WhatIf to see changes without making them.
    It does not edit Jellyfin's XML files. The transcode path is set inside
    Jellyfin by 03-configure-jellyfin.ps1. The cache is always dataDir\cache.
.PARAMETER SettingsPath
    Settings file to use. Default: config\settings.json.
.PARAMETER InstallerPath
    Use an installer you already downloaded (jellyfin_..._windows-x64.exe)
    instead of winget.
.PARAMETER Version
    Install this exact version with winget, for example 12.4.
.PARAMETER GrantMediaAccess
    Give the Jellyfin service account read access to your movie, show and home
    media folders. Without this switch the script only reports.
.PARAMETER InstallPython
    Also install Python 3.12 (needed by the organizer tool).
.PARAMETER InstallImageMagick
    Also install ImageMagick (needed by 07-convert-heic.ps1).
.EXAMPLE
    .\scripts\01-install.ps1 -WhatIf
.EXAMPLE
    .\scripts\01-install.ps1 -Version 12.4 -InstallPython -InstallImageMagick
.EXAMPLE
    .\scripts\01-install.ps1 -GrantMediaAccess
.EXAMPLE
    .\scripts\01-install.ps1 -InstallerPath "$env:USERPROFILE\Downloads\jellyfin_12.4_windows-x64.exe"
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$SettingsPath,
    [string]$InstallerPath,
    [string]$Version,
    [switch]$GrantMediaAccess,
    [switch]$InstallPython,
    [switch]$InstallImageMagick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Join-Path $PSScriptRoot 'lib') 'Common.ps1')

if (-not (Test-IsWindows)) {
    Write-Fail 'This script only runs on Windows. Run it on the media server PC.'
    exit 1
}

$serviceName = 'JellyfinServer'
$localUrl = 'http://localhost:8096'
$minimumDriver = [version]'522.25'
# The installer is a 32-bit program, so its registry key is under WOW6432Node.
$registryKeys = @('HKLM:\SOFTWARE\WOW6432Node\Jellyfin\Server', 'HKLM:\SOFTWARE\Jellyfin\Server')

# --- Detection helpers. All of these only read. ---

# The "public info" page needs no login. $null means nothing answered.
function Get-ServerInfo {
    try {
        $info = Invoke-RestMethod -Uri "$localUrl/System/Info/Public" -Method GET -TimeoutSec 5
        if ($info -and $info.PSObject.Properties['Version']) { return $info }
    }
    catch { Write-Verbose "Jellyfin does not answer yet: $($_.Exception.Message)" }
    return $null
}

function Wait-ServerInfo {
    param([int]$Seconds = 120)
    $end = (Get-Date).AddSeconds($Seconds)
    do {
        $info = Get-ServerInfo
        if ($info) { return $info }
        Start-Sleep -Seconds 3
    } while ((Get-Date) -lt $end)
    return $null
}

function Get-RegistryValue {
    param([string]$Key, [string]$Name)
    $item = Get-ItemProperty -LiteralPath $Key -ErrorAction SilentlyContinue
    if ($item -and $item.PSObject.Properties[$Name]) { return $item.$Name }
    return $null
}

# Looks in Program Files and in the folder the installer recorded.
function Find-JellyfinFile {
    param([string]$FileName)
    $folders = @(Join-Path $env:ProgramFiles 'Jellyfin')
    foreach ($key in $registryKeys) {
        $folder = Get-RegistryValue $key 'InstallFolder'
        if ($folder) { $folders += $folder }
    }
    foreach ($folder in $folders) {
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        $file = Get-ChildItem -LiteralPath $folder -Filter $FileName -Recurse -File -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($file) { return $file.FullName }
    }
    return $null
}

function Test-WingetPackage {
    param([string]$Id)
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { return $false }
    # 'Continue': PowerShell 5.1 would crash on any error text from winget.
    $ErrorActionPreference = 'Continue'
    & winget list --id $Id --exact --accept-source-agreements 2>&1 | Out-Null
    return ($LASTEXITCODE -eq 0)
}

function Get-JellyfinState {
    $state = New-Object PSObject -Property @{
        Service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
        TrayExe = Find-JellyfinFile 'Jellyfin.Windows.Tray.exe'
        Exe     = Find-JellyfinFile 'jellyfin.exe'
        Info    = Get-ServerInfo
        Winget  = $false
    }
    # winget is slow, so ask it only when nothing else was found.
    if (-not ($state.Service -or $state.TrayExe -or $state.Exe -or $state.Info)) {
        $state.Winget = Test-WingetPackage 'Jellyfin.Server'
    }
    return $state
}

function Test-Installed {
    param($State)
    return [bool]($State.Service -or $State.TrayExe -or $State.Exe -or $State.Info -or $State.Winget)
}

function Get-InstalledVersion {
    param($State)
    if ($State.Info) { return "$($State.Info.Version)" }
    if ($State.Exe) { return "$((Get-Item -LiteralPath $State.Exe).VersionInfo.FileVersion)" }
    return 'unknown'
}

# --- Installing. ---

function Install-WingetPackage {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Id, [string]$PackageVersion)
    if (-not $PSCmdlet.ShouldProcess($Id, 'Install with winget')) { return }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'winget was not found. Install "App Installer" from the Microsoft Store, then run this again.'
    }
    $arguments = @('install', '--id', $Id, '--exact', '--source', 'winget', '--silent',
        '--accept-package-agreements', '--accept-source-agreements')
    if ($PackageVersion) { $arguments += @('--version', $PackageVersion) }
    & winget $arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "winget could not install $Id (exit code $LASTEXITCODE). Read the messages above." }
    Write-Ok "Installed $Id"
}

# /S = silent install, the same switch winget uses for this installer.
# Unverified inference from the installer source: silent mode installs a service.
# Step 3 below checks what really happened.
function Install-FromFile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$File)
    if (-not $PSCmdlet.ShouldProcess($File, 'Run Jellyfin installer silently (/S)')) { return }
    $process = Start-Process -FilePath $File -ArgumentList '/S' -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "The installer failed with exit code $($process.ExitCode)." }
    Write-Ok 'Installer finished.'
}

# --- Folders and permissions. ---

function Get-CleanPath {
    param([string]$Path)
    return [System.IO.Path]::GetFullPath([System.Environment]::ExpandEnvironmentVariables($Path)).TrimEnd('\')
}

# Which account the service runs as, as a SID (works on any Windows language).
function Get-ServiceAccount {
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
    $name = "$($service.StartName)"
    if ($name -eq 'LocalSystem') { $sid = 'S-1-5-18' }
    elseif ($name -match '\\NetworkService$') { $sid = 'S-1-5-20' }
    elseif ($name -match '\\LocalService$') { $sid = 'S-1-5-19' }
    else {
        $full = $name -replace '^\.\\', "$env:COMPUTERNAME\"
        $sid = (New-Object System.Security.Principal.NTAccount($full)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    }
    return New-Object PSObject -Property @{ Name = $name; Sid = $sid }
}

# Simple check of the folder's own permission list (not every file below it).
# Counts the account itself and the built-in groups it normally belongs to.
function Test-FolderAccess {
    param([string]$Path, [string]$Sid, [System.Security.AccessControl.FileSystemRights]$Rights)
    $sids = @($Sid, 'S-1-1-0', 'S-1-5-11')
    if ($Sid -eq 'S-1-5-18') { $sids += 'S-1-5-32-544' }
    else { $sids += @('S-1-5-32-545', 'S-1-5-6') }

    $allowed = 0
    $denied = 0
    $rules = (Get-Acl -LiteralPath $Path).GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])
    foreach ($rule in $rules) {
        # "Inherit only" rules apply to children, not to this folder.
        if (([int]$rule.PropagationFlags -band [int][System.Security.AccessControl.PropagationFlags]::InheritOnly) -ne 0) { continue }
        if ($sids -notcontains $rule.IdentityReference.Value) { continue }
        if ("$($rule.AccessControlType)" -eq 'Allow') { $allowed = $allowed -bor [int]$rule.FileSystemRights }
        else { $denied = $denied -bor [int]$rule.FileSystemRights }
    }
    $needed = [int]$Rights
    return ((($allowed -band (-bnot $denied)) -band $needed) -eq $needed)
}

# (OI)(CI) = files and sub-folders inherit the right. Nothing is removed.
function Grant-FolderAccess {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Path, [string]$Sid, [string]$Right)
    if (-not $PSCmdlet.ShouldProcess($Path, "Allow account $Sid ($Right) with icacls")) { return }
    # A trailing backslash would break the quoting, except on "D:\" itself.
    $target = $Path
    if ($target -notmatch '^[A-Za-z]:\\$') { $target = $target.TrimEnd('\') }
    & icacls.exe $target /grant "*${Sid}:(OI)(CI)$Right" | Out-Host
    if ($LASTEXITCODE -ne 0) { Write-Warn "icacls failed for $Path (exit code $LASTEXITCODE)." }
    else { Write-Ok "Access added: $Path" }
}

function New-KitFolder {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Container) {
        Write-Ok "Folder exists: $Path"
    }
    elseif ($PSCmdlet.ShouldProcess($Path, 'Create folder')) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
        Write-Ok "Folder created: $Path"
    }
    $drive = Get-DriveInfoForPath -Path $Path
    if ($drive.MediaType -eq 'HDD') {
        Write-Warn "$Path is on a hard disk. Use a folder on the SSD, or menus and seeking will be slow."
    }
    elseif ($drive.MediaType -ne 'SSD') {
        Write-Warn "$Path : cannot tell if this drive is an SSD. Make sure it is the fast internal drive."
    }
}

# --- Service setup. ---

# Has somebody already set up the server that uses this data folder?
# When in doubt the answer is yes, so that nothing is switched by mistake.
function Test-JellyfinSetUp {
    param([string]$DataDir, $Info)
    if ($Info -and $Info.PSObject.Properties['StartupWizardCompleted'] -and $Info.StartupWizardCompleted) { return $true }
    if (-not (Test-Path -LiteralPath $DataDir)) { return $false }
    # Read only. The service creates files on its first start, before you set
    # anything up, so "folder is not empty" alone does not mean it was set up.
    $configFile = Join-Path (Join-Path $DataDir 'config') 'system.xml'
    if (Test-Path -LiteralPath $configFile) {
        try {
            $xml = [xml](Get-Content -LiteralPath $configFile -Raw -Encoding UTF8)
            $node = $xml.SelectSingleNode('//IsStartupWizardCompleted')
            if ($node) { return ($node.InnerText -ne 'false') }
        }
        catch { Write-Verbose "Could not read ${configFile}: $($_.Exception.Message)" }
        return $true
    }
    $database = Join-Path $DataDir 'data'
    return ((Test-Path -LiteralPath (Join-Path $database 'jellyfin.db')) -or
        (Test-Path -LiteralPath (Join-Path $database 'library.db')))
}

function Set-DelayedAutoStart {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$serviceName"
    # Start 2 = Automatic. DelayedAutostart 1 gives a USB disk time to appear.
    if ((Get-RegistryValue $key 'Start') -eq 2 -and (Get-RegistryValue $key 'DelayedAutostart') -eq 1) {
        Write-Ok 'Service start type is already Automatic (Delayed Start).'
        return
    }
    if (-not $PSCmdlet.ShouldProcess($serviceName, 'Set start type to Automatic (Delayed Start)')) { return }
    & sc.exe config $serviceName start= delayed-auto | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Warn "Could not change the start type (sc.exe exit code $LASTEXITCODE)." }
    else { Write-Ok 'Service start type: Automatic (Delayed Start).' }
}

function Write-ManualDataDirStep {
    param([string]$Current, [string]$Wanted)
    Write-Warn "Jellyfin keeps its data in: $Current"
    Write-Warn "settings.json asks for:     $Wanted"
    Write-Host '       Nothing was changed, so your data is safe. Choose one:'
    Write-Host "       A) Keep it: set jellyfin.dataDir (and cacheDir, transcodeDir) in settings.json to match $Current"
    Write-Host "       B) Move it: stop the service (Stop-Service $serviceName), COPY the folder to $Wanted,"
    Write-Host "          change --datadir in the registry: HKLM\SYSTEM\CurrentControlSet\Services\$serviceName\Parameters\AppParameters,"
    Write-Host '          change DataFolder in HKLM\SOFTWARE\WOW6432Node\Jellyfin\Server, then start the service.'
    Write-Host '          Libraries may store full paths to the old data folder, so A is safer.'
}

# The installer has no data folder option. The service is run by a helper
# (NSSM) that reads "--datadir" from the registry, so we change that value.
# From the installer source, not tested on a real PC: hence the careful checks.
function Set-ServiceDataDir {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Wanted, $Info)

    $parameterKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$serviceName\Parameters"
    $arguments = Get-RegistryValue $parameterKey 'AppParameters'
    $pattern = '--datadir(\s+|=)("(?<dir>[^"]*)"|(?<dir>\S+))'
    if (-not $arguments -or $arguments -notmatch $pattern) {
        Write-Warn "Cannot find --datadir in the service settings ($parameterKey). The data folder was not changed."
        return
    }
    $found = [regex]::Match($arguments, $pattern)
    $current = Get-CleanPath $found.Groups['dir'].Value
    if ($current -eq $Wanted) {
        Write-Ok "Service already uses the data folder $Wanted"
        return
    }
    if (Test-JellyfinSetUp -DataDir $current -Info $Info) {
        Write-ManualDataDirStep -Current $current -Wanted $Wanted
        return
    }
    if (-not $PSCmdlet.ShouldProcess($serviceName, "Use data folder $Wanted instead of $current (old folder is kept)")) { return }

    $newArguments = $arguments.Substring(0, $found.Index) + "--datadir `"$Wanted`"" +
    $arguments.Substring($found.Index + $found.Length)
    Stop-Service -Name $serviceName -Force
    try {
        Set-ItemProperty -LiteralPath $parameterKey -Name 'AppParameters' -Value $newArguments -Type ExpandString
        Start-Service -Name $serviceName
    }
    catch {
        Set-ItemProperty -LiteralPath $parameterKey -Name 'AppParameters' -Value $arguments -Type ExpandString
        Start-Service -Name $serviceName
        throw "Jellyfin did not start with the new data folder, so the old setting was restored. $($_.Exception.Message)"
    }
    # A later upgrade rebuilds the service from this value, so change it too.
    foreach ($key in $registryKeys) {
        if (Get-RegistryValue $key 'DataFolder') {
            Set-ItemProperty -LiteralPath $key -Name 'DataFolder' -Value $Wanted -Type ExpandString
        }
    }
    Write-Ok "Service now uses $Wanted. The unused new folder $current was left in place."
}

function Set-ServerService {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($Settings, $Info)
    Set-DelayedAutoStart

    $account = Get-ServiceAccount
    Write-Ok "Service account: $($account.Name)"
    $wanted = Get-CleanPath $Settings.jellyfin.dataDir

    # Jellyfin's own folders: the service must be able to write them.
    foreach ($folder in @($Settings.jellyfin.dataDir, $Settings.jellyfin.cacheDir, $Settings.jellyfin.transcodeDir)) {
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        if (Test-FolderAccess -Path $folder -Sid $account.Sid -Rights Modify) {
            Write-Ok "Service can write: $folder"
        }
        else {
            Grant-FolderAccess -Path $folder -Sid $account.Sid -Right 'M'
        }
    }

    Set-ServiceDataDir -Wanted $wanted -Info $Info

    $service = Get-Service -Name $serviceName
    if ("$($service.Status)" -ne 'Running' -and $PSCmdlet.ShouldProcess($serviceName, 'Start service')) {
        Start-Service -Name $serviceName
        Write-Ok 'Service started.'
    }
}

function Test-MediaAccess {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($Settings)
    Write-Step 'Media folders: can the Jellyfin service read them?'
    $account = Get-ServiceAccount
    $folders = @($Settings.media.moviesDir, $Settings.media.showsDir) + @($Settings.media.homeMediaDirs)
    foreach ($folder in $folders) {
        if ($folder -match '^\\\\') {
            Write-Warn "$folder is a network folder. A service may not be able to open it; use a local disk."
            continue
        }
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
            Write-Warn "$folder does not exist yet. Run this script again after you create it."
            continue
        }
        # FAT and exFAT disks have no permissions, so everything can be read.
        # NTFS and ReFS (Dev Drive) have them, so they get the check and the grant below.
        $drive = Get-DriveInfoForPath -Path $folder
        $support = Get-FileSystemPermissionSupport -FileSystem $drive.FileSystem
        if ($support -eq 'No') {
            Write-Ok "$folder ($($drive.FileSystem) has no file permissions)"
            continue
        }
        # A format this script does not know: say so, and change nothing.
        # If the format cannot be read at all, the check below still runs, as before.
        if ($support -eq 'Unknown' -and $drive.FileSystem) {
            Write-Warn "$folder is on a $($drive.FileSystem) disk. This script does not know if $($drive.FileSystem) has file permissions, so access was not checked or changed. Check that the Jellyfin service can read the folder."
            continue
        }
        try { $readable = Test-FolderAccess -Path $folder -Sid $account.Sid -Rights ReadAndExecute }
        catch {
            Write-Warn "Cannot read the permissions of $folder. $($_.Exception.Message)"
            continue
        }
        if ($readable) { Write-Ok "Readable: $folder" }
        elseif ($GrantMediaAccess) { Grant-FolderAccess -Path $folder -Sid $account.Sid -Right 'RX' }
        else { Write-Warn "$($account.Name) may not be able to read $folder. Run again with -GrantMediaAccess." }
    }
}

# --- Graphics driver and extra tools. ---

function Test-NvidiaDriver {
    Write-Step 'NVIDIA driver'
    $command = Get-Command nvidia-smi -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) {
        Write-Warn 'nvidia-smi not found. Install the latest driver from nvidia.com.'
        return
    }
    $ErrorActionPreference = 'Continue'
    $output = @(& $command.Path '--query-gpu=driver_version' '--format=csv,noheader' 2>$null)
    if ($LASTEXITCODE -ne 0 -or $output.Count -eq 0 -or "$($output[0])".Trim() -notmatch '^\d+\.\d+') {
        Write-Warn 'nvidia-smi did not work. Update or reinstall the NVIDIA driver.'
        return
    }
    $found = "$($output[0])".Trim()
    if ([version]$found -lt $minimumDriver) {
        Write-Warn "NVIDIA driver $found is older than $minimumDriver. Update it from nvidia.com."
    }
    else { Write-Ok "NVIDIA driver $found (minimum $minimumDriver). Keeping it up to date is a good idea." }
}

function Test-Python {
    foreach ($candidate in @('python', 'py')) {
        if (-not (Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue)) { continue }
        # The Microsoft Store has a fake "python" that only prints an error.
        $ErrorActionPreference = 'Continue'
        $text = "$(& $candidate --version 2>$null)"
        if ($text -match 'Python (\d+\.\d+)' -and [version]$Matches[1] -ge [version]'3.11') { return $true }
    }
    return $false
}

# --- Main. ---
try {
    # -WhatIf changes nothing, so it may run without Administrator rights.
    if (-not $WhatIfPreference) { Assert-Admin }
    $settings = Get-KitSettings -Path $SettingsPath

    # Fail before installing anything if the data folder setting is unusable.
    if ($settings.jellyfin.dataDir -notmatch '^[A-Za-z]:\\[^\\]') {
        throw 'jellyfin.dataDir must be a folder on a local drive, for example C:\JellyfinData.'
    }

    Write-Step '1. Jellyfin'
    $state = Get-JellyfinState
    $justInstalled = $false
    if (Test-Installed $state) {
        $found = Get-InstalledVersion $state
        Write-Ok "Jellyfin is already installed (version: $found). Not installing again."
        if ($Version -and $found -ne 'unknown' -and -not "$found.".StartsWith("$Version.")) {
            Write-Warn "You asked for $Version. This script does not upgrade or downgrade."
        }
    }
    else {
        if ($InstallerPath) {
            if (-not (Test-Path -LiteralPath $InstallerPath -PathType Leaf)) { throw "Installer not found: $InstallerPath" }
            if ($Version) { Write-Warn '-Version is ignored when -InstallerPath is used.' }
            Install-FromFile -File (Resolve-Path -LiteralPath $InstallerPath).ProviderPath
        }
        else {
            Install-WingetPackage -Id 'Jellyfin.Server' -PackageVersion $Version
        }
        if (-not $WhatIfPreference) {
            $justInstalled = $true
            $state = Get-JellyfinState
        }
    }

    Write-Step '2. Data, cache and transcode folders'
    foreach ($folder in @($settings.jellyfin.dataDir, $settings.jellyfin.cacheDir, $settings.jellyfin.transcodeDir)) {
        New-KitFolder -Path $folder
    }
    Write-Host '       Jellyfin starts using the transcode folder after you run 03-configure-jellyfin.ps1.'
    Write-Host '       The cache folder is always <dataDir>\cache. Keep jellyfin.cacheDir set to that; another value is not applied.'

    Write-Step '3. Start with Windows'
    if ($state.Service) {
        # A brand new service needs a moment before its files can be judged.
        if ($justInstalled) { $state.Info = Wait-ServerInfo }
        Set-ServerService -Settings $settings -Info $state.Info
        Test-MediaAccess -Settings $settings
    }
    elseif ($state.TrayExe -or $state.Exe) {
        Write-Warn 'Jellyfin is installed, but NOT as a Windows service.'
        Write-Host '       The tray app starts only after someone logs in to Windows, and it keeps its own data folder.'
        Write-Host '       This script does not change that. Your options:'
        Write-Host '       A) Run the Jellyfin installer again, choose "Install as a Service", then run this script again.'
        Write-Host '          Close the tray app first. If you already set up Jellyfin, back up its data folder first.'
        Write-Host '       B) Keep the tray app and accept that someone must log in after every restart.'
        $trayData = $null
        foreach ($key in $registryKeys) {
            if (-not $trayData) { $trayData = Get-RegistryValue $key 'DataFolder' }
        }
        if ($trayData) { Write-Host "       Data folder now: $trayData" }
    }
    elseif ($WhatIfPreference) {
        Write-Host '       (-WhatIf) After installing, the script would set up the service and check media access.'
    }
    else {
        Write-Warn 'Could not find a Jellyfin service or program files. Check the messages above.'
    }

    Test-NvidiaDriver

    if ($InstallPython) {
        Write-Step 'Python'
        if (Test-Python) { Write-Ok 'Python 3.11 or newer is already installed.' }
        # A window opened before the install does not see it yet, and winget fails on a second install.
        elseif (Test-WingetPackage 'Python.Python.3.12') { Write-Ok 'Python 3.12 is already installed. Open a NEW PowerShell window to use it.' }
        else {
            Install-WingetPackage -Id 'Python.Python.3.12'
            Write-Host '       Open a NEW PowerShell window before using python (try "py" if "python" is not found).'
        }
    }
    if ($InstallImageMagick) {
        Write-Step 'ImageMagick'
        if ((Get-Command magick -ErrorAction SilentlyContinue) -or (Test-WingetPackage 'ImageMagick.ImageMagick')) {
            Write-Ok 'ImageMagick is already installed.'
        }
        else { Install-WingetPackage -Id 'ImageMagick.ImageMagick' }
    }

    if ($WhatIfPreference) {
        Write-Ok '-WhatIf: nothing was changed.'
        exit 0
    }

    Write-Step 'Waiting for Jellyfin (up to 2 minutes)'
    if (-not $state.Service -and -not (Get-Process -Name 'jellyfin' -ErrorAction SilentlyContinue)) {
        Write-Warn 'Jellyfin is not running. Start "Jellyfin" from the Start menu, then open http://localhost:8096'
        exit 1
    }
    $info = Wait-ServerInfo
    if (-not $info) {
        Write-Fail "Jellyfin does not answer at $localUrl. Check the log folder inside the data folder, then run this again."
        exit 1
    }
    Write-Ok "Jellyfin $($info.Version) is running."
    Write-Host "Next: open $localUrl in a browser to check it. Then run 02-windows-tuning.ps1, the organizer, and 03-configure-jellyfin.ps1 (see docs\01-install-guide.md)."
    exit 0
}
catch {
    Write-Fail $_.Exception.Message
    exit 1
}
