<#
.SYNOPSIS
    Sets up a Jellyfin server for the home: libraries, GPU transcoding, tasks, DLNA, theme and users.
.DESCRIPTION
    Uses only the Jellyfin web API, so it can also run from another PC.
    It reads each setting first and writes only what is different. You can run it
    again at any time: when all is good it prints "already ok" and changes nothing.
    It never deletes a library, a folder, a user or a media file.

    First time: give -AdminUser. The script then completes the Jellyfin start wizard,
    makes an API key named "home-media-kit" and saves it in config\settings.json.
.PARAMETER SettingsPath
    Settings file. Default: config\settings.json in the kit folder.
.PARAMETER AdminUser
    Jellyfin admin name. Needed only while jellyfin.apiKey in the settings file is empty or not valid.
.PARAMETER AdminPassword
    Admin password as a SecureString. The script asks for it when it is needed and missing.
.PARAMETER HardwareAcceleration
    "nvenc" (default, NVIDIA card) or "none" (processor only).
.PARAMETER AllowAv1Encoding
    Also allow the GPU to encode AV1. Off by default: many TVs and older iPhones cannot play it.
.PARAMETER RestartServer
    Restart Jellyfin at the end if a new plugin needs it. This stops running playback.
.PARAMETER AddUser
    One or more extra users without admin rights. Example: -AddUser Asha,Ravi
.PARAMETER AddUserPassword
    Password for all the new users of this run. The script asks per user when it is missing.
.PARAMETER ScanNow
    Start a library scan even when no library changed.
.PARAMETER SkipLibraries
    Skip the library step. The other -Skip switches work the same way for their step.
.EXAMPLE
    .\03-configure-jellyfin.ps1 -AdminUser admin -WhatIf
    Shows what would change. Changes nothing.
.EXAMPLE
    .\03-configure-jellyfin.ps1 -AdminUser admin -RestartServer
    First full setup.
.EXAMPLE
    .\03-configure-jellyfin.ps1 -AddUser Asha,Ravi
    Adds two family users.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Report for a person at the console.')]
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$SettingsPath,
    [string]$AdminUser,
    [System.Security.SecureString]$AdminPassword,
    [ValidateSet('nvenc', 'none')][string]$HardwareAcceleration = 'nvenc',
    [switch]$AllowAv1Encoding,
    [switch]$RestartServer,
    [string[]]$AddUser = @(),
    [System.Security.SecureString]$AddUserPassword,
    [switch]$ScanNow,
    [switch]$SkipLibraries,
    [switch]$SkipTranscoding,
    [switch]$SkipServerConfig,
    [switch]$SkipTasks,
    [switch]$SkipDlna,
    [switch]$SkipTheme,
    [switch]$SkipUsers,
    [switch]$SkipScan
)

. (Join-Path (Join-Path $PSScriptRoot 'lib') 'Common.ps1')

$KitName = 'home-media-kit'
$DlnaGuid = '33eba9cd-7da1-4720-967f-dd7dae7b74a1'
$TicksPerHour = 36000000000
$KitRoot = Split-Path -Parent $PSScriptRoot
if (-not $SettingsPath) { $SettingsPath = Join-Path (Join-Path $KitRoot 'config') 'settings.json' }

$script:ChangeCount = 0
$script:FailCount = 0
$script:LibrariesChanged = $false
$script:RestartNeeded = $false
# "Offline" = -WhatIf on a server that we cannot read yet (wizard not done).
$script:Offline = $false

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

# WHY: strict mode throws when a JSON field is absent, and Jellyfin leaves out empty fields.
function Get-Prop {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }
    # PowerShell unrolls lists here. Callers that need a list wrap the call in @().
    return $property.Value
}

# WHY: normal assignment fails for a field that is not there yet.
function Set-Prop {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Changes only an in-memory object.')]
    param($Object, [string]$Name, $Value)
    if ($Object.PSObject.Properties[$Name]) { $Object.$Name = $Value }
    else { $Object | Add-Member -MemberType NoteProperty -Name $Name -Value $Value }
}

# WHY: turn any value into text, so old and new can be compared and printed the same way.
# Lists are sorted because their order has no meaning for the fields used here.
function ConvertTo-CompareText {
    param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [bool]) { return $Value.ToString().ToLowerInvariant() }
    if ($Value -is [array]) {
        return (@($Value | ForEach-Object { ConvertTo-CompareText $_ } | Sort-Object) -join ', ')
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        return (ConvertTo-Json -InputObject $Value -Depth 20 -Compress)
    }
    return [System.Convert]::ToString($Value, [System.Globalization.CultureInfo]::InvariantCulture)
}

# WHY: one place for "read, compare, change only what differs". Returns the list of
# differences and puts the new values into $Object (in memory, not on the server).
function Merge-Field {
    param($Object, $Desired)
    $changes = @()
    foreach ($name in $Desired.Keys) {
        $before = ConvertTo-CompareText (Get-Prop $Object $name)
        $after = ConvertTo-CompareText $Desired[$name]
        if ($before -cne $after) {
            if ($script:Offline) { $before = '(not known yet)' }
            $changes += [pscustomobject]@{ Field = $name; Before = $before; After = $after }
            Set-Prop $Object $name $Desired[$name]
        }
    }
    return $changes
}

function Show-ChangeTable {
    param($Changes)
    $text = $Changes | Format-Table -Property Field, Before, After -AutoSize -Wrap | Out-String
    Write-Host $text.TrimEnd()
}

# WHY: every write goes through here, so -WhatIf is always respected and changes are counted.
# Returns $true when the change was made.
function Invoke-Change {
    param([string]$Message, [scriptblock]$Action)
    if (-not $PSCmdlet.ShouldProcess($Message, "$Message`nDo it?", 'Change')) { return $false }
    $null = & $Action
    $script:ChangeCount++
    Write-Ok $Message
    return $true
}

# WHY: short name for a write call. Confirm is off because Invoke-Change has asked already.
function Send-Jellyfin {
    param([string]$Path, $Body)
    $call = @{ Method = 'POST'; Path = $Path; Settings = $settings; Confirm = $false }
    if ($PSBoundParameters.ContainsKey('Body')) { $call.Body = $Body }
    Invoke-Jellyfin @call
}

function Read-Jellyfin {
    param([string]$Path)
    Invoke-Jellyfin -Method GET -Path $Path -Settings $settings
}

# WHY: a failing step (for example DLNA without internet) must not stop the other steps.
function Invoke-KitStep {
    param([string]$Title, [switch]$Skip, [scriptblock]$Action)
    Write-Host ''
    if ($Skip) { Write-Step "$Title - skipped"; return }
    Write-Step $Title
    try { & $Action }
    catch {
        $script:FailCount++
        Write-Fail $_.Exception.Message
    }
}

function ConvertFrom-Secure {
    param([System.Security.SecureString]$Secure)
    $pointer = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

# WHY: login needs a header with a client name, which Invoke-Jellyfin does not send.
function Get-LoginToken {
    param([string]$User, [System.Security.SecureString]$Password)
    $json = ConvertTo-Json -InputObject @{ Username = $User; Pw = (ConvertFrom-Secure $Password) }
    $request = @{
        Method      = 'POST'
        Uri         = $settings.jellyfin.url.TrimEnd('/') + '/Users/AuthenticateByName'
        Headers     = @{ Authorization = "MediaBrowser Client=`"$KitName`", Device=`"Setup script`", DeviceId=`"$KitName`", Version=`"1.0`"" }
        ContentType = 'application/json; charset=utf-8'
        Body        = [System.Text.Encoding]::UTF8.GetBytes($json)
    }
    try { $answer = Invoke-RestMethod @request }
    catch { throw "Login as '$User' did not work. Check the name and the password. $($_.Exception.Message)" }
    if (-not $answer.User.Policy.IsAdministrator) { throw "User '$User' is not a Jellyfin admin." }
    return $answer.AccessToken
}

# WHY: write only the key value and keep the rest of the file (help text, layout) as it is.
function Save-ApiKey {
    param([string]$Key)
    $full = (Resolve-Path -LiteralPath $SettingsPath).ProviderPath
    $text = [System.IO.File]::ReadAllText($full)
    $pattern = '("apiKey"\s*:\s*")[^"]*(")'
    if ([regex]::Matches($text, $pattern).Count -ne 1) {
        throw "Could not find one `"apiKey`" line in $SettingsPath. Add  `"apiKey`": `"`"  to the jellyfin block and run again."
    }
    # The key is letters and digits only, so it is safe inside the replacement text.
    $text = [regex]::Replace($text, $pattern, ('${1}' + $Key + '${2}'))
    [System.IO.File]::WriteAllText($full, $text, (New-Object System.Text.UTF8Encoding($false)))
}

# WHY: only the server knows if IT can see a folder (it may be another PC, a container, or
# a service account without rights). This API call only looks, so it also runs with -WhatIf.
function Test-ServerPath {
    param([string]$Path)
    try {
        $null = Invoke-Jellyfin -Method POST -Path '/Environment/ValidatePath' -Settings $settings `
            -Body @{ Path = $Path; IsFile = $false } -WhatIf:$false -Confirm:$false
        return $true
    }
    catch {
        if ($_.Exception.Message -match 'HTTP 404') { return $false }
        throw
    }
}

function Test-ServerIsLocal {
    $names = @('localhost', '127.0.0.1', '::1', '[::1]', [System.Environment]::MachineName)
    return ($names -contains ([uri]$settings.jellyfin.url).Host)
}

# WHY: Jellyfin deletes the files below its transcode folder at every start and at the first
# playback. So never give it a folder that already has files, unless Jellyfin has marked it as its own.
function Test-TranscodeFolderSafe {
    param([string]$Path)
    if (-not (Test-ServerIsLocal) -or -not (Test-Path -LiteralPath $Path)) { return $true }
    if (Test-Path -LiteralPath (Join-Path $Path '.jellyfin-transcode')) { return $true }
    $file = Get-ChildItem -LiteralPath $Path -Recurse -File -Force | Select-Object -First 1
    if (-not $file) { return $true }
    Write-Warn "The transcode folder is not empty: $Path (for example $($file.Name))."
    Write-Warn '  Jellyfin would delete these files, so the transcode path was NOT set. Use an empty folder in jellyfin.transcodeDir.'
    return $false
}

# WHY: Jellyfin refuses a library or a transcode path that does not exist.
# Makes the folder only when Jellyfin runs on this PC and the drive is here.
# Returns $true when the server can use the path (or could after a real run).
function Confirm-ServerPath {
    param([string]$Path)
    if ($script:Offline) { return $true }
    if (Test-ServerPath $Path) { return $true }
    $isLocal = Test-ServerIsLocal
    $root = [System.IO.Path]::GetPathRoot($Path)
    if ($isLocal -and $root -and (Test-Path -LiteralPath $root) -and -not (Test-Path -LiteralPath $Path)) {
        $made = Invoke-Change "Create folder $Path" { New-Item -ItemType Directory -Path $Path -Force }
        if (-not $made) { return $true }
        if (Test-ServerPath $Path) { return $true }
    }
    Write-Warn "Jellyfin cannot see this folder: $Path"
    Write-Warn '  Create it on the server PC, or give the Jellyfin service account read rights, then run again.'
    return $false
}

# ---------------------------------------------------------------------------
# a. Connect
# ---------------------------------------------------------------------------
Write-Step 'Connect to Jellyfin'
$settings = Get-KitSettings -Path $SettingsPath
$jf = $settings.jellyfin
try { $public = Read-Jellyfin '/System/Info/Public' }
catch {
    Write-Fail $_.Exception.Message
    exit 1
}
Write-Ok "Jellyfin $($public.Version) at $($jf.url)"
# WHY: field names can change between major versions. This kit was tested with 12.
if ($public.Version.Split('.')[0] -ne '12') {
    Write-Warn "This kit was tested with Jellyfin 12. Your version is $($public.Version). Run with -WhatIf first."
}

# ---------------------------------------------------------------------------
# b. First run: wizard, login, API key
# ---------------------------------------------------------------------------
Write-Host ''
Write-Step 'Check the admin account and the API key'
$loginToken = $null
try {
    if (-not $public.StartupWizardCompleted) {
        # WHY: a new server has no user. The wizard makes the first admin.
        if (-not $AdminUser) {
            Write-Warn 'The Jellyfin start wizard is not done yet. Do one of these:'
            Write-Host '       1. Run this script again with  -AdminUser admin  (it asks for a new password), or'
            Write-Host "       2. Open $($jf.url) in a browser, finish the wizard, then run again with -AdminUser."
            exit 1
        }
        if ($WhatIfPreference) {
            $script:Offline = $true
            $null = Invoke-Change "Complete the start wizard with admin user '$AdminUser'" { }
            $null = Invoke-Change "Create API key '$KitName' and save it in $SettingsPath" { }
            Write-Warn 'The server cannot be read before the wizard is done. The list below is the full plan for a new server.'
        }
        else {
            if (-not $AdminPassword) { $AdminPassword = Read-Host -AsSecureString "New Jellyfin password for '$AdminUser'" }
            if ($AdminPassword.Length -eq 0) { throw 'The admin password must not be empty.' }
            $null = Invoke-Change "Complete the start wizard with admin user '$AdminUser'" {
                Send-Jellyfin '/Startup/Configuration' @{
                    ServerName                = (Get-Prop $jf 'serverName' 'Home Media')
                    UICulture                 = 'en-US'
                    MetadataCountryCode       = (Get-Prop $jf 'metadataCountry' 'US')
                    PreferredMetadataLanguage = (Get-Prop $jf 'metadataLanguage' 'en')
                }
                # This GET makes the first user record. Without it the next call can fail.
                Read-Jellyfin '/Startup/User'
                Send-Jellyfin '/Startup/User' @{ Name = $AdminUser; Password = (ConvertFrom-Secure $AdminPassword) }
                Send-Jellyfin '/Startup/Complete'
            }
            # An old key cannot be valid on a new server.
            Set-Prop $jf 'apiKey' ''
        }
    }

    if (-not $script:Offline) {
        # WHY: a key from an older install gives "401" on every call. Find out now.
        $keyWorks = $false
        if (Get-Prop $jf 'apiKey') {
            try { $null = Read-Jellyfin '/System/Info'; $keyWorks = $true }
            catch {
                if ($_.Exception.Message -notmatch 'HTTP 40[13]') { throw }
                Write-Warn 'The API key in the settings file is not valid on this server. A new one is needed.'
                Set-Prop $jf 'apiKey' ''
            }
        }
        if ($keyWorks) { Write-Ok 'API key: already ok' }
        else {
            if (-not $AdminUser) { $AdminUser = Read-Host 'Jellyfin admin name' }
            if (-not $AdminPassword) { $AdminPassword = Read-Host -AsSecureString "Jellyfin password for '$AdminUser'" }
            $loginToken = Get-LoginToken -User $AdminUser -Password $AdminPassword
            # The login token works like a key for this run. The saved key is made next.
            Set-Prop $jf 'apiKey' $loginToken
            $null = Invoke-Change "Create API key '$KitName' and save it in $SettingsPath" {
                $findKey = { @((Read-Jellyfin '/Auth/Keys').Items | Where-Object { $_.AppName -eq $KitName }) }
                $keys = @(& $findKey)
                if ($keys.Count -eq 0) {
                    Send-Jellyfin "/Auth/Keys?app=$KitName"
                    $keys = @(& $findKey)
                }
                Save-ApiKey $keys[0].AccessToken
                # Sign out, so the login does not stay in the device list.
                Send-Jellyfin '/Sessions/Logout'
                Set-Prop $jf 'apiKey' $keys[0].AccessToken
                $script:loginToken = $null
            }
        }
    }
}
catch {
    Write-Fail $_.Exception.Message
    exit 1
}

# ---------------------------------------------------------------------------
# c. Libraries
# ---------------------------------------------------------------------------

# WHY: Jellyfin must know per item type which internet sources to use.
# Movies/Shows: keep what is on, and make sure TheMovieDb is on for every type. Jellyfin's own
# default for a new library leaves it off for seasons and episodes and for show posters.
# Home media: no internet sources, else private clips get matched to random movies.
# Only fetchers that make a picture from the file itself stay on.
function Get-WantedTypeOption {
    param([string]$Kind, $Current)
    $wanted = @()
    $kinds = @{ movies = 'movies'; shows = 'tvshows'; homeMedia = 'homevideos' }
    $available = Read-Jellyfin "/Libraries/AvailableOptions?libraryContentType=$($kinds[$Kind])&isNewLibrary=true"
    $seen = @()
    foreach ($type in @($available.TypeOptions)) {
        $seen += $type.Type
        $existing = @($Current | Where-Object { $_.Type -eq $type.Type })
        $entry = [pscustomobject]@{ Type = $type.Type; MetadataFetchers = @(); ImageFetchers = @() }
        if ($existing.Count -gt 0) { $entry = $existing[0] }
        foreach ($field in 'MetadataFetchers', 'ImageFetchers') {
            $offered = @($type.$field)
            if ($existing.Count -gt 0) { $on = @(Get-Prop $entry $field @()) }
            else { $on = @($offered | Where-Object { $_.DefaultEnabled } | ForEach-Object { $_.Name }) }
            if ($Kind -eq 'homeMedia') {
                if ($field -eq 'MetadataFetchers') { $on = @() }
                else { $on = @($on | Where-Object { @('Screen Grabber', 'Embedded Image Extractor') -contains $_ }) }
            }
            elseif (@($offered | ForEach-Object { $_.Name }) -contains 'TheMovieDb' -and $on -notcontains 'TheMovieDb') {
                $on = @('TheMovieDb') + $on
            }
            Set-Prop $entry $field @($on)
            # The order list decides who is asked first. Fill it only when it is empty.
            if (@(Get-Prop $entry ($field.TrimEnd('s') + 'Order') @()).Count -eq 0) {
                Set-Prop $entry ($field.TrimEnd('s') + 'Order') @($on)
            }
        }
        $wanted += $entry
    }
    # Keep entries for types that this server version does not list.
    $wanted += @($Current | Where-Object { $_ -and $seen -notcontains $_.Type })
    return $wanted
}

function Get-NormalPath {
    param([string]$Path)
    return $Path.TrimEnd('\', '/').ToLowerInvariant()
}

function Set-KitLibrary {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Uses Invoke-Change.')]
    param([string]$Kind, [string]$Name, [string]$CollectionType, [string[]]$Paths, $Existing)

    # WHY: these options are the same for new and old libraries.
    $desired = [ordered]@{
        Enabled                                 = $true
        # New files show up within a minute, without waiting for the next scan.
        EnableRealtimeMonitor                   = $true
        # Preview pictures for the seek bar and chapters. Made at night by the
        # scheduled tasks, so a scan stays fast and playback is not disturbed.
        EnableTrickplayImageExtraction          = $true
        ExtractTrickplayImagesDuringLibraryScan = $false
        EnableChapterImageExtraction            = $true
        ExtractChapterImagesDuringLibraryScan   = $false
    }
    if ($Kind -eq 'homeMedia') {
        $desired.EnablePhotos = $true
    }
    else {
        $desired.PreferredMetadataLanguage = Get-Prop $jf 'metadataLanguage' 'en'
        $desired.MetadataCountryCode = Get-Prop $jf 'metadataCountry' 'US'
    }

    # Which of the wanted folders can the server really use?
    $usable = @($Paths | Where-Object { Confirm-ServerPath $_ })

    if (-not $Existing) {
        if ($usable.Count -eq 0) { Write-Warn "Library '$Name': not created, because no folder can be used."; return }
        $options = [pscustomobject]@{ PathInfos = @($usable | ForEach-Object { @{ Path = $_ } }) }
        $null = Merge-Field $options $desired
        if (-not $script:Offline) { Set-Prop $options 'TypeOptions' @(Get-WantedTypeOption $Kind @()) }
        $url = '/Library/VirtualFolders?name={0}&collectionType={1}&refreshLibrary=false' -f [uri]::EscapeDataString($Name), $CollectionType
        $done = Invoke-Change "Create library '$Name' ($CollectionType): $($usable -join ', ')" {
            Send-Jellyfin $url @{ LibraryOptions = $options }
        }
        if ($done) { $script:LibrariesChanged = $true }
        return
    }

    $changed = $false
    $type = Get-Prop $Existing 'CollectionType' 'mixed'
    if ($type -ne $CollectionType) {
        # The type cannot be changed later, and the kit never deletes a library.
        Write-Warn "Library '$Name' has type '$type', expected '$CollectionType'. Delete it in the dashboard and run again if you want the right type."
        return
    }

    # Add folders that are missing. Extra folders stay.
    $have = @(Get-Prop $Existing 'Locations' @() | ForEach-Object { Get-NormalPath $_ })
    foreach ($path in $usable) {
        if ($have -contains (Get-NormalPath $path)) { continue }
        $changed = $true
        $done = Invoke-Change "Library '$Name': add folder $path" {
            Send-Jellyfin '/Library/VirtualFolders/Paths?refreshLibrary=false' @{ Name = $Name; PathInfo = @{ Path = $path } }
        }
        if ($done) { $script:LibrariesChanged = $true }
    }

    # Read again, because adding a folder also changes the options object.
    $fresh = @(Read-Jellyfin '/Library/VirtualFolders' | Where-Object { $_.Name -eq $Name })[0]
    $options = $fresh.LibraryOptions
    $oldTypes = ConvertTo-CompareText @(Get-Prop $options 'TypeOptions' @())
    $newTypeOptions = @(Get-WantedTypeOption $Kind @(Get-Prop $options 'TypeOptions' @()))
    $changes = @(Merge-Field $options $desired)
    if ($oldTypes -cne (ConvertTo-CompareText $newTypeOptions)) {
        Set-Prop $options 'TypeOptions' $newTypeOptions
        $changes += [pscustomobject]@{ Field = 'TypeOptions'; Before = '(other)'; After = 'internet sources as the kit wants' }
    }
    if ($changes.Count -gt 0) {
        $changed = $true
        Show-ChangeTable $changes
        $done = Invoke-Change "Library '$Name': update $($changes.Count) option(s)" {
            Send-Jellyfin '/Library/VirtualFolders/LibraryOptions' @{ Id = $fresh.ItemId; LibraryOptions = $options }
        }
        if ($done) { $script:LibrariesChanged = $true }
    }
    if (-not $changed) { Write-Ok "Library '$Name': already ok" }
}

Invoke-KitStep 'Libraries' -Skip:$SkipLibraries {
    $names = Get-Prop $jf 'libraryNames'
    $existing = @()
    if (-not $script:Offline) { $existing = @(Read-Jellyfin '/Library/VirtualFolders') }
    $plan = @(
        @{ Kind = 'movies'; Type = 'movies'; Name = (Get-Prop $names 'movies' 'Movies'); Paths = @($settings.media.moviesDir) }
        @{ Kind = 'shows'; Type = 'tvshows'; Name = (Get-Prop $names 'shows' 'Shows'); Paths = @($settings.media.showsDir) }
        @{ Kind = 'homeMedia'; Type = 'homevideos'; Name = (Get-Prop $names 'homeMedia' 'Home Videos & Photos'); Paths = @($settings.media.homeMediaDirs) }
    )
    foreach ($item in $plan) {
        $match = @($existing | Where-Object { $_.Name -eq $item.Name })
        $current = $null
        if ($match.Count -gt 0) { $current = $match[0] }
        Set-KitLibrary -Kind $item.Kind -Name $item.Name -CollectionType $item.Type -Paths $item.Paths -Existing $current
    }
}

# ---------------------------------------------------------------------------
# d. Transcoding. Every field is explained in config\encoding.reference.md
# ---------------------------------------------------------------------------
Invoke-KitStep "Transcoding (hardware acceleration: $HardwareAcceleration)" -Skip:$SkipTranscoding {
    $desired = [ordered]@{ HardwareAccelerationType = $HardwareAcceleration }
    if ($HardwareAcceleration -eq 'nvenc') {
        # WHY: let the RTX card decode, scale, tone map and encode, so the CPU stays free.
        $desired.HardwareDecodingCodecs = @('h264', 'hevc', 'mpeg2video', 'mpeg4', 'vc1', 'vp8', 'vp9', 'av1')
        $desired.EnableDecodingColorDepth10Hevc = $true
        $desired.EnableDecodingColorDepth10Vp9 = $true
        $desired.EnableDecodingColorDepth10HevcRext = $true
        $desired.EnableDecodingColorDepth12HevcRext = $true
        $desired.EnableEnhancedNvdecDecoder = $true
        $desired.EnableHardwareEncoding = $true
        $desired.AllowHevcEncoding = $true
        $desired.AllowAv1Encoding = [bool]$AllowAv1Encoding
        $desired.EnableTonemapping = $true
        $desired.TonemappingAlgorithm = 'bt2390'
        # "auto" means NVENC preset p1 (fastest, lowest quality). "medium" is p4.
        $desired.EncoderPreset = 'medium'
    }
    elseif ($AllowAv1Encoding) {
        Write-Warn 'AV1 encoding on the processor is too slow for live playback. -AllowAv1Encoding is ignored.'
    }
    # WHY: without these, one movie can fill the disk with temporary files.
    $desired.EnableThrottling = $true
    $desired.EnableSegmentDeletion = $true
    # WHY: temporary files belong on the SSD. Jellyfin rejects a path that does not exist.
    $config = [pscustomobject]@{}
    if (-not $script:Offline) { $config = Read-Jellyfin '/System/Configuration/encoding' }
    $inUse = "$(Get-Prop $config 'TranscodingTempPath' '')" -eq $jf.transcodeDir
    if (($inUse -or (Test-TranscodeFolderSafe $jf.transcodeDir)) -and (Confirm-ServerPath $jf.transcodeDir)) { $desired.TranscodingTempPath = $jf.transcodeDir }

    $changes = @(Merge-Field $config $desired)
    if ($changes.Count -eq 0) { Write-Ok 'Transcoding settings: already ok'; return }
    Show-ChangeTable $changes
    $null = Invoke-Change "Write $($changes.Count) transcoding setting(s)" { Send-Jellyfin '/System/Configuration/encoding' $config }
}

# ---------------------------------------------------------------------------
# e. Trickplay (seek-bar previews), server name, auto-discovery
# ---------------------------------------------------------------------------
Invoke-KitStep 'Server name, seek-bar previews (trickplay) and network' -Skip:$SkipServerConfig {
    $useGpu = ($HardwareAcceleration -eq 'nvenc')
    $config = [pscustomobject]@{ TrickplayOptions = [pscustomobject]@{} }
    if (-not $script:Offline) { $config = Read-Jellyfin '/System/Configuration' }

    $changes = @(Merge-Field $config ([ordered]@{ ServerName = (Get-Prop $jf 'serverName' 'Home Media') }))
    # WHY: the first run reads every video once. Low priority, few threads and "key frames only"
    # keep the PC usable, so somebody can still watch a movie during it.
    $trickplay = @(Merge-Field $config.TrickplayOptions ([ordered]@{
                EnableHwAcceleration         = $useGpu
                EnableHwEncoding             = $useGpu
                EnableKeyFrameOnlyExtraction = $true
                ScanBehavior                 = 'NonBlocking'
                ProcessPriority              = 'BelowNormal'
                ProcessThreads               = 2
            }))
    foreach ($change in $trickplay) { $change.Field = 'Trickplay.' + $change.Field }
    $changes += $trickplay
    if ($changes.Count -eq 0) { Write-Ok 'Server name and trickplay: already ok' }
    else {
        Show-ChangeTable $changes
        $null = Invoke-Change "Write $($changes.Count) server setting(s)" { Send-Jellyfin '/System/Configuration' $config }
    }

    # WHY: with auto-discovery the TV apps find the server without typing an address.
    # Remote access and all other network fields stay as they are.
    $network = [pscustomobject]@{}
    if (-not $script:Offline) { $network = Read-Jellyfin '/System/Configuration/network' }
    $changes = @(Merge-Field $network ([ordered]@{ AutoDiscovery = $true }))
    if ($changes.Count -eq 0) { Write-Ok 'Auto-discovery: already ok' }
    else {
        $null = Invoke-Change 'Turn on auto-discovery' { Send-Jellyfin '/System/Configuration/network' $network }
    }
}

# ---------------------------------------------------------------------------
# f. Scheduled tasks
# ---------------------------------------------------------------------------
function Get-TriggerText {
    param($Triggers)
    $lines = @()
    foreach ($trigger in $Triggers) {
        $lines += '{0}|{1}|{2}|{3}|{4}' -f $trigger.Type, (Get-Prop $trigger 'TimeOfDayTicks' 0), (Get-Prop $trigger 'IntervalTicks' 0),
            (Get-Prop $trigger 'DayOfWeek' ''), (Get-Prop $trigger 'MaxRuntimeTicks' 0)
    }
    return ((@($lines) | Sort-Object) -join ';')
}

Invoke-KitStep 'Scheduled tasks' -Skip:$SkipTasks {
    # WHY: heavy disk work runs at night. The full scan is only a safety net, because
    # real-time monitoring finds new files by itself. Times are the server's local time.
    # The 4 hour limit for chapter pictures is the Jellyfin default.
    $plan = @(
        @{ Key = 'RefreshLibrary'; Text = 'library scan every 12 hours'; Trigger = [pscustomobject]@{ Type = 'IntervalTrigger'; IntervalTicks = 12 * $TicksPerHour } }
        @{ Key = 'RefreshTrickplayImages'; Text = 'seek-bar previews daily at 02:00'; Trigger = [pscustomobject]@{ Type = 'DailyTrigger'; TimeOfDayTicks = 2 * $TicksPerHour } }
        @{ Key = 'RefreshChapterImages'; Text = 'chapter pictures daily at 02:00'; Trigger = [pscustomobject]@{ Type = 'DailyTrigger'; TimeOfDayTicks = 2 * $TicksPerHour; MaxRuntimeTicks = 4 * $TicksPerHour } }
    )
    $tasks = @()
    if (-not $script:Offline) { $tasks = @(Read-Jellyfin '/ScheduledTasks') }
    foreach ($item in $plan) {
        $task = @($tasks | Where-Object { $_.Key -eq $item.Key })
        if (-not $script:Offline) {
            if ($task.Count -eq 0) { Write-Warn "Task '$($item.Key)' was not found on this server."; continue }
            if ((Get-TriggerText $task[0].Triggers) -eq (Get-TriggerText @($item.Trigger))) {
                Write-Ok "Task $($item.Key): already ok ($($item.Text))"
                continue
            }
        }
        $triggers = @($item.Trigger)
        $null = Invoke-Change "Set task $($item.Key): $($item.Text)" { Send-Jellyfin "/ScheduledTasks/$($task[0].Id)/Triggers" $triggers }
    }
}

# ---------------------------------------------------------------------------
# g. DLNA plugin
# ---------------------------------------------------------------------------
function Get-DlnaPlugin {
    # The server prints the id without dashes.
    return @(Read-Jellyfin '/Plugins' | Where-Object { "$($_.Id)".Replace('-', '') -eq $DlnaGuid.Replace('-', '') })
}

Invoke-KitStep 'DLNA plugin (fallback for TVs without the Jellyfin app)' -Skip:$SkipDlna {
    if ($script:Offline) { $null = Invoke-Change 'Install the DLNA plugin' { }; return }
    $plugin = @(Get-DlnaPlugin)
    if ($plugin.Count -gt 0) {
        $states = @($plugin | ForEach-Object { $_.Status })
        if ($states -contains 'Active') { Write-Ok 'DLNA plugin: already ok' }
        elseif ($states -contains 'Restart') { $script:RestartNeeded = $true; Write-Warn 'DLNA plugin is installed. It starts after a Jellyfin restart.' }
        else { Write-Warn "DLNA plugin is installed but its state is '$($states -join ', ')'. Check Dashboard > Plugins." }
        return
    }

    # WHY: the plugin list comes from the internet (repo.jellyfin.org). No internet is not an error here.
    $offered = @()
    try { $offered = @(Read-Jellyfin '/Packages' | Where-Object { $_ -and "$($_.guid)".Replace('-', '') -eq $DlnaGuid.Replace('-', '') }) }
    catch { Write-Verbose $_.Exception.Message }
    if ($offered.Count -eq 0) {
        Write-Warn 'Jellyfin could not get the DLNA plugin from its plugin list (no internet on the server?). Do it by hand later:'
        Write-Host '       1. Open the dashboard: Plugins, and choose the filter "Available".'
        Write-Host '       2. Open "DLNA" and choose Install.'
        Write-Host '       3. Restart Jellyfin (Dashboard > Restart).'
        Write-Host '       The Jellyfin apps on LG and Android TV work without DLNA.'
        return
    }
    $null = Invoke-Change 'Install the DLNA plugin (needs a Jellyfin restart)' {
        Send-Jellyfin "/Packages/Installed/DLNA?assemblyGuid=$DlnaGuid"
        # Wait until the plugin is really in the list, else a restart could come too early.
        for ($i = 0; $i -lt 30 -and @(Get-DlnaPlugin).Count -eq 0; $i++) { Start-Sleep -Seconds 2 }
        if (@(Get-DlnaPlugin).Count -eq 0) { throw 'The DLNA plugin did not install. Look at Dashboard > Logs.' }
        $script:RestartNeeded = $true
    }
}

# ---------------------------------------------------------------------------
# h. Theme
# ---------------------------------------------------------------------------
Invoke-KitStep 'Netflix-like theme' -Skip:$SkipTheme {
    $cssPath = Join-Path (Join-Path $KitRoot 'theme') 'netflix.css'
    if (-not (Test-Path -LiteralPath $cssPath)) { Write-Warn 'theme\netflix.css is not in the kit yet. Skipped.'; return }
    # WHY: Jellyfin stores line ends as LF. Use the same, else every run would see a difference.
    $css = [System.IO.File]::ReadAllText($cssPath).Replace("`r`n", "`n").Trim()
    $branding = [pscustomobject]@{}
    if (-not $script:Offline) { $branding = Read-Jellyfin '/Branding/Configuration' }
    $oldCss = "$(Get-Prop $branding 'CustomCss' '')".Replace("`r`n", "`n").Trim()
    $oldText = "$(Get-Prop $branding 'LoginDisclaimer' '')"
    if ($oldCss -ceq $css -and $oldText -eq '') { Write-Ok 'Theme: already ok'; return }
    # WHY: other CSS may be the user's own work. Keep a copy before it is replaced.
    if ($oldCss -and $oldCss -cne $css -and -not $WhatIfPreference) {
        $stateDir = Join-Path $PSScriptRoot '.state'
        $null = New-Item -ItemType Directory -Path $stateDir -Force
        $copy = Join-Path $stateDir ('custom-css-{0}.css' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
        [System.IO.File]::WriteAllText($copy, $oldCss, (New-Object System.Text.UTF8Encoding($false)))
        Write-Ok "Old custom CSS saved in $copy"
    }
    Set-Prop $branding 'CustomCss' $css
    Set-Prop $branding 'LoginDisclaimer' ''
    $null = Invoke-Change "Upload theme\netflix.css ($($css.Length) characters)" { Send-Jellyfin '/System/Configuration/Branding' $branding }
}

# ---------------------------------------------------------------------------
# i. Users
# ---------------------------------------------------------------------------
# WHY: "0" means no limit. With a limit, a device can get a needless transcode.
function Set-UserPolicy {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Uses Invoke-Change.')]
    param($User, $Desired)
    $policy = $User.Policy
    $changes = @(Merge-Field $policy $Desired)
    if ($changes.Count -eq 0) { Write-Ok "User '$($User.Name)': already ok"; return }
    Show-ChangeTable $changes
    $null = Invoke-Change "User '$($User.Name)': update $($changes.Count) setting(s)" { Send-Jellyfin "/Users/$($User.Id)/Policy" $policy }
}

Invoke-KitStep 'Users' -Skip:$SkipUsers {
    $users = @()
    if (-not $script:Offline) {
        $users = @(Read-Jellyfin '/Users')
        foreach ($admin in @($users | Where-Object { $_.Policy.IsAdministrator })) {
            Set-UserPolicy $admin ([ordered]@{ RemoteClientBitrateLimit = 0 })
        }
    }
    # "powershell -File" passes a,b as one text, so split it here.
    $wanted = @($AddUser | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    foreach ($name in $wanted) {
        if (@($users | Where-Object { $_.Name -eq $name }).Count -gt 0) { Write-Ok "User '$name': already there"; continue }
        $password = $AddUserPassword
        if (-not $password -and -not $WhatIfPreference) { $password = Read-Host -AsSecureString "Password for new user '$name'" }
        $done = Invoke-Change "Create user '$name' (no admin rights)" {
            Send-Jellyfin '/Users/New' @{ Name = $name; Password = (ConvertFrom-Secure $password) }
        }
        if ($done) {
            $new = @(Read-Jellyfin '/Users' | Where-Object { $_.Name -eq $name })[0]
            # Not hidden = the TV shows the user as a tile, like "Who is watching?".
            Set-UserPolicy $new ([ordered]@{ RemoteClientBitrateLimit = 0; IsHidden = $false })
        }
    }
}

# ---------------------------------------------------------------------------
# Restart, only when needed and allowed
# ---------------------------------------------------------------------------
if ($script:RestartNeeded) {
    Invoke-KitStep 'Restart Jellyfin' {
        if (-not $RestartServer) {
            Write-Warn 'Jellyfin needs a restart to load the new plugin. Run again with -RestartServer, or use Dashboard > Restart.'
            return
        }
        $null = Invoke-Change 'Restart Jellyfin and wait until it is back' {
            Send-Jellyfin '/System/Restart'
            # "HasPendingRestart" goes back to false only in the new process.
            $limit = (Get-Date).AddMinutes(3)
            $back = $false
            while (-not $back -and (Get-Date) -lt $limit) {
                Start-Sleep -Seconds 3
                try { $back = -not (Read-Jellyfin '/System/Info').HasPendingRestart }
                catch { Write-Verbose 'Not back yet.' }
            }
            if (-not $back) { throw 'Jellyfin did not come back in 3 minutes. Look at the Jellyfin tray icon or service.' }
        }
        if ($WhatIfPreference) { return }
        if (@(Get-DlnaPlugin | Where-Object { $_.Status -eq 'Active' }).Count -gt 0) { Write-Ok 'DLNA plugin is active' }
        else { Write-Warn 'Jellyfin is back, but the DLNA plugin is not active. Look at Dashboard > Plugins and Dashboard > Logs.' }
    }
}

# ---------------------------------------------------------------------------
# j. Library scan
# ---------------------------------------------------------------------------
Invoke-KitStep 'Library scan' -Skip:$SkipScan {
    # WHY: a second run should change nothing, so scan only when there is something new.
    if ($script:Offline -or $script:LibrariesChanged -or $ScanNow) {
        # This call also stops a scan that began before the new library was there, and starts again.
        $null = Invoke-Change 'Start a library scan' { Send-Jellyfin '/Library/Refresh' }
    }
    else { Write-Ok 'No library changed, so no scan is needed (use -ScanNow to force one)' }
}

# WHY: when the key was not created (for example "No" on a -Confirm question), sign out.
if ($loginToken) {
    try { $null = Invoke-Jellyfin -Method POST -Path '/Sessions/Logout' -Settings $settings -WhatIf:$false -Confirm:$false }
    catch { Write-Verbose $_.Exception.Message }
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
Write-Host ''
if ($script:FailCount -gt 0) {
    Write-Fail "$($script:FailCount) step(s) failed. Read the messages above, fix them and run again. Finished steps are not repeated."
    exit 1
}
if ($WhatIfPreference) { Write-Ok 'WhatIf run: nothing was changed.'; exit 0 }
if ($script:ChangeCount -eq 0) { Write-Ok 'Everything was already ok. Nothing was changed.' }
else { Write-Ok "$($script:ChangeCount) change(s) made." }
Write-Host ''
Write-Host 'What to do next:'
Write-Host "  1. Open $($jf.url) and check that your movies and shows appear. The first scan can take a while."
Write-Host '  2. Seek-bar previews are made at 02:00. To start now: Dashboard > Scheduled Tasks > Generate Trickplay Images.'
Write-Host '  3. When the scan is done, run  04-warm-cache.ps1 -Deep  (in the scripts folder) so posters open fast.'
Write-Host '  4. Run  06-healthcheck.ps1  to check everything.'
Write-Host '  5. On the TV, install the "Jellyfin" app. On iPhone and iPad, open the server address in Safari.'
exit 0
