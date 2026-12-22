<#
.SYNOPSIS
    Makes a Windows PC behave like a media server.
.DESCRIPTION
    1. Power: on mains power, never sleep or hibernate, never stop the hard
       disk, no USB selective suspend. The screen timeout is not changed.
       Old values are saved to scripts\.state\power-before.txt.
    2. Firewall: allows Jellyfin from your home network ("Private" profile)
       only: TCP 8096, UDP 7359 and UDP 1900.
    3. Network profile: only warns if not Private (see -SetNetworkPrivate).
    4. Optional: Defender exclusions (see -AddDefenderExclusions).
    Safe to run again. Use -WhatIf to see changes without making them.
.PARAMETER SkipPower
    Do not change sleep, hibernate or disk settings.
.PARAMETER SkipUsbSuspend
    Do not change USB selective suspend.
.PARAMETER SkipFirewall
    Do not change firewall rules.
.PARAMETER SetNetworkPrivate
    Set the current network to Private. Use only on your own home network.
.PARAMETER AddDefenderExclusions
    Stop Defender from scanning the Jellyfin transcode and cache folders.
    Transcoding writes thousands of small temporary video pieces, and
    scanning each one costs speed. Media and the database are still scanned.
.PARAMETER UndoAll
    Remove the firewall rules and the Defender exclusions added by this
    script, and restore the saved power values. The network profile stays.
.EXAMPLE
    .\scripts\02-windows-tuning.ps1 -WhatIf
.EXAMPLE
    .\scripts\02-windows-tuning.ps1 -SetNetworkPrivate -AddDefenderExclusions
.EXAMPLE
    .\scripts\02-windows-tuning.ps1 -UndoAll
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$SkipPower,
    [switch]$SkipUsbSuspend,
    [switch]$SkipFirewall,
    [switch]$SetNetworkPrivate,
    [switch]$AddDefenderExclusions,
    [switch]$UndoAll
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Join-Path $PSScriptRoot 'lib') 'Common.ps1')

if (-not (Test-IsWindows)) {
    Write-Fail 'This script only runs on Windows. Run it on the media server PC.'
    exit 1
}

$groupName = 'Home Media Server'
$stateDir = Join-Path $PSScriptRoot '.state'
$powerFile = Join-Path $stateDir 'power-before.txt'
$defenderFile = Join-Path $stateDir 'defender-added.txt'

# The power settings we change. Value 0 means "never" or "disabled".
# IDs are used because the names powercfg prints depend on the Windows language.
$powerSettings = @()
if (-not $SkipPower) {
    $powerSettings += @{ Label = 'Sleep after'; Sub = 'SUB_SLEEP'; Setting = 'STANDBYIDLE' }
    $powerSettings += @{ Label = 'Hibernate after'; Sub = 'SUB_SLEEP'; Setting = 'HIBERNATEIDLE' }
    $powerSettings += @{ Label = 'Turn off hard disk after'; Sub = 'SUB_DISK'; Setting = 'DISKIDLE' }
}
if (-not $SkipUsbSuspend) {
    $powerSettings += @{ Label = 'USB selective suspend'; Sub = '2a737441-1930-4402-8d77-b2bebba308a3'; Setting = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226' }
}

# WHY "-ErrorAction Stop" on the firewall, network and Defender commands below: they come from
# script modules, which do not see this script's $ErrorActionPreference. Without it a failure
# would still be followed by an "OK" message.

# Runs powercfg and returns its text. Throws if powercfg reports an error.
function Invoke-PowerCfg {
    param([string[]]$Arguments)
    # 'Continue': PowerShell 5.1 would crash on any error text before we can read it.
    $ErrorActionPreference = 'Continue'
    $output = & powercfg.exe $Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "powercfg $($Arguments -join ' ') failed: $(@($output) -join ' ')" }
    return (@($output) -join "`n")
}

# Current value on mains (AC) power, or $null if it cannot be read.
function Get-AcValue {
    param([string]$Scheme, [string]$Sub, [string]$Setting)
    try { $text = Invoke-PowerCfg @('/qh', $Scheme, $Sub, $Setting) }
    catch { return $null }
    # The last two hex numbers are always: AC value, then battery value.
    $found = [regex]::Matches($text, '0x[0-9a-fA-F]{8}')
    if ($found.Count -lt 2) { return $null }
    return [Convert]::ToUInt32($found[$found.Count - 2].Value, 16)
}

# Saved lines look like: scheme|subgroup|setting|value|label
function Get-SavedPower {
    if (-not (Test-Path -LiteralPath $powerFile)) { return @() }
    return @(Get-Content -LiteralPath $powerFile | Where-Object { $_ -match '^[^#].*\|' })
}

function Set-ServerPower {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    if ($powerSettings.Count -eq 0) { return }
    Write-Step 'Power settings (mains power only)'
    $schemeText = Invoke-PowerCfg @('/getactivescheme')
    if ($schemeText -notmatch '([0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})') {
        throw "Could not find the active power plan in: $schemeText"
    }
    $scheme = $Matches[1]

    # Print and save old values BEFORE changing. A value that is already
    # saved is never overwritten, so a second run keeps your real originals.
    $saved = @(Get-SavedPower)
    $newLines = @()
    foreach ($item in $powerSettings) {
        $old = Get-AcValue $scheme $item.Sub $item.Setting
        if ($null -eq $old) {
            Write-Warn "$($item.Label): old value cannot be read, so -UndoAll cannot restore it."
            continue
        }
        Write-Host "       Now: $($item.Label) = $old (seconds or option number; 0 = never/off)"
        $prefix = "$scheme|$($item.Sub)|$($item.Setting)|"
        if (@($saved | Where-Object { $_.StartsWith($prefix) }).Count -eq 0) {
            $newLines += "$prefix$old|$($item.Label)"
        }
    }
    if ($newLines.Count -gt 0 -and $PSCmdlet.ShouldProcess($powerFile, 'Save old power values')) {
        if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
        Add-Content -LiteralPath $powerFile -Value $newLines -Encoding ASCII
        Write-Ok "Old values saved to $powerFile"
    }

    $changed = $false
    foreach ($item in $powerSettings) {
        if (-not $PSCmdlet.ShouldProcess($item.Label, 'Set to 0 (never/off) on mains power')) { continue }
        try {
            Invoke-PowerCfg @('/setacvalueindex', $scheme, $item.Sub, $item.Setting, '0') | Out-Null
            $changed = $true
            Write-Ok "$($item.Label): never/off"
        }
        catch { Write-Warn "$($item.Label): not changed. $($_.Exception.Message)" }
    }
    # New values only take effect after the plan is activated again.
    if ($changed) { Invoke-PowerCfg @('/setactive', $scheme) | Out-Null }
}

function Restore-ServerPower {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    Write-Step 'Restoring power settings'
    $saved = @(Get-SavedPower)
    if ($saved.Count -eq 0) {
        Write-Warn "No saved values found in $powerFile. Power settings not changed."
        return
    }
    $failed = $false
    foreach ($line in $saved) {
        $scheme, $sub, $setting, $value, $label = $line.Split('|')
        if (-not $PSCmdlet.ShouldProcess($label, "Restore value $value")) { continue }
        try {
            Invoke-PowerCfg @('/setacvalueindex', $scheme, $sub, $setting, $value) | Out-Null
            Write-Ok "$label restored to $value"
        }
        catch {
            $failed = $true
            Write-Warn "${label}: not restored. $($_.Exception.Message)"
        }
    }
    if ($PSCmdlet.ShouldProcess('Active power plan', 'Apply restored values')) {
        $active = Invoke-PowerCfg @('/getactivescheme')
        if ($active -match '([0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})') {
            Invoke-PowerCfg @('/setactive', $Matches[1]) | Out-Null
        }
    }
    # Keep a copy, so the next tuning run records fresh values.
    if (-not $failed -and $PSCmdlet.ShouldProcess($powerFile, 'Rename to power-before.restored.txt')) {
        Move-Item -LiteralPath $powerFile -Destination (Join-Path $stateDir 'power-before.restored.txt') -Force
    }
}

function Remove-KitFirewallRule {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    $old = @(Get-NetFirewallRule -Group $groupName -ErrorAction SilentlyContinue)
    if ($old.Count -gt 0 -and $PSCmdlet.ShouldProcess("$($old.Count) rule(s) in group '$groupName'", 'Remove firewall rules')) {
        $old | Remove-NetFirewallRule -ErrorAction Stop
        Write-Ok "Removed $($old.Count) old firewall rule(s)."
    }
}

function Set-ServerFirewall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    Write-Step 'Firewall (Private networks only)'
    # Remove and create again, so repeated runs never leave duplicates.
    Remove-KitFirewallRule
    $rules = @(
        @{ Name = 'Jellyfin web and API (TCP 8096)'; Protocol = 'TCP'; Port = 8096 },
        @{ Name = 'Jellyfin app auto-discovery (UDP 7359)'; Protocol = 'UDP'; Port = 7359 },
        @{ Name = 'DLNA discovery (UDP 1900)'; Protocol = 'UDP'; Port = 1900 }
    )
    foreach ($rule in $rules) {
        if (-not $PSCmdlet.ShouldProcess($rule.Name, 'Create inbound allow rule')) { continue }
        # LocalSubnet: only devices on your own network may connect.
        New-NetFirewallRule -DisplayName $rule.Name -Group $groupName -Direction Inbound -Action Allow `
            -Protocol $rule.Protocol -LocalPort $rule.Port -Profile Private -RemoteAddress LocalSubnet -ErrorAction Stop | Out-Null
        Write-Ok "Allowed: $($rule.Name)"
    }
    # Windows may have its own Jellyfin rules (from a pop-up or installer).
    # A "Block" rule beats our "Allow" rule, so tell the user about them.
    $others = @(Get-NetFirewallRule -DisplayName '*jellyfin*' -ErrorAction SilentlyContinue |
            Where-Object { $_.Group -ne $groupName -and "$($_.Direction)" -eq 'Inbound' -and "$($_.Enabled)" -eq 'True' })
    foreach ($other in $others) {
        Write-Warn "Other Jellyfin rule found: '$($other.DisplayName)' action=$($other.Action) profile=$($other.Profile). Check it in 'Windows Defender Firewall with Advanced Security'; remove Block or Public rules."
    }
}

function Set-ServerNetworkProfile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    Write-Step 'Network profile'
    $adapter = Get-PrimaryNetworkAdapter
    $connection = $null
    if ($adapter) { $connection = Get-NetConnectionProfile -InterfaceIndex $adapter.ifIndex -ErrorAction SilentlyContinue }
    if (-not $connection) {
        Write-Warn 'No active network found. Connect to your router and run again.'
        return
    }
    $category = "$($connection.NetworkCategory)"
    if ($category -eq 'Private') {
        Write-Ok "'$($connection.Name)' is already Private."
    }
    elseif ($category -ne 'Public') {
        Write-Warn "'$($connection.Name)' is $category (managed by a domain). The firewall rules apply to Private only."
    }
    elseif (-not $SetNetworkPrivate) {
        Write-Warn "'$($connection.Name)' is Public, so other devices cannot connect. If this is your home network, run again with -SetNetworkPrivate."
    }
    elseif ($PSCmdlet.ShouldProcess($connection.Name, 'Set network profile to Private')) {
        Set-NetConnectionProfile -InterfaceIndex $adapter.ifIndex -NetworkCategory Private -ErrorAction Stop
        Write-Ok "'$($connection.Name)' is now Private."
    }
}

# Full folder path without a trailing backslash, for safe comparison.
function Get-CleanPath {
    param([string]$Path)
    return [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
}

function Add-ServerDefenderExclusion {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    Write-Step 'Defender exclusions (transcode and cache folders only)'
    $settings = Get-KitSettings

    # Refuse folders that would also hide media or the database from Defender.
    $protected = @($settings.jellyfin.dataDir) + @($settings.media.scanRoots) + @($settings.media.homeMediaDirs) +
    @($settings.media.moviesDir, $settings.media.showsDir)

    try { $current = @((Get-MpPreference -ErrorAction Stop).ExclusionPath | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') }) }
    catch {
        Write-Warn "Windows Defender is not available (other antivirus?). Skipped. $($_.Exception.Message)"
        return
    }
    foreach ($folder in @($settings.jellyfin.transcodeDir, $settings.jellyfin.cacheDir)) {
        $path = Get-CleanPath $folder
        $tooBroad = $path -match '^[A-Za-z]:$'
        foreach ($item in $protected) {
            if (((Get-CleanPath $item) + '\').StartsWith($path + '\', [System.StringComparison]::OrdinalIgnoreCase)) { $tooBroad = $true }
        }
        if ($tooBroad) {
            Write-Warn "$folder contains media or Jellyfin data. Not excluded. Use a separate folder."
            continue
        }
        if ($current -contains $path) {
            Write-Ok "Already excluded: $path"
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($path, 'Add Defender exclusion')) { continue }
        try {
            Add-MpPreference -ExclusionPath $path -ErrorAction Stop
            # Remember what we added, so -UndoAll removes only our entries.
            if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
            Add-Content -LiteralPath $defenderFile -Value $path -Encoding UTF8
            Write-Ok "Excluded: $path"
        }
        catch { Write-Warn "Could not exclude $path. $($_.Exception.Message)" }
    }
}

function Remove-ServerDefenderExclusion {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    Write-Step 'Removing Defender exclusions'
    if (-not (Test-Path -LiteralPath $defenderFile)) {
        Write-Ok 'This script added no exclusions.'
        return
    }
    $failed = $false
    foreach ($path in @(Get-Content -LiteralPath $defenderFile -Encoding UTF8 | Where-Object { $_ } | Select-Object -Unique)) {
        if (-not $PSCmdlet.ShouldProcess($path, 'Remove Defender exclusion')) { continue }
        try {
            Remove-MpPreference -ExclusionPath $path -ErrorAction Stop
            Write-Ok "Removed exclusion: $path"
        }
        catch {
            $failed = $true
            Write-Warn "Could not remove $path. $($_.Exception.Message)"
        }
    }
    if (-not $failed -and $PSCmdlet.ShouldProcess($defenderFile, 'Delete the record file')) {
        Remove-Item -LiteralPath $defenderFile -Force
    }
}

try {
    # -WhatIf changes nothing, so it may run without Administrator rights.
    if (-not $WhatIfPreference) { Assert-Admin }

    if ($UndoAll) {
        # -SkipFirewall and -SkipPower also work here, to undo only a part.
        if (-not $SkipFirewall) {
            Write-Step 'Removing firewall rules'
            Remove-KitFirewallRule
        }
        Remove-ServerDefenderExclusion
        if (-not $SkipPower) { Restore-ServerPower }
        Write-Ok 'Undo finished. The network profile (Private/Public) was not changed.'
    }
    else {
        Set-ServerPower
        if (-not $SkipFirewall) { Set-ServerFirewall }
        Set-ServerNetworkProfile
        if ($AddDefenderExclusions) { Add-ServerDefenderExclusion }
        Write-Ok 'Tuning finished.'
    }
}
catch {
    Write-Fail $_.Exception.Message
    exit 1
}
exit 0
