<#
.SYNOPSIS
    Preloads the Jellyfin home screen, so it opens fast on TVs, iPhones and iPads.
.DESCRIPTION
    Jellyfin makes a small copy of a poster the first time a device asks for that exact
    size, and keeps it in its cache folder on the SSD. This script asks for the pictures
    before you do. It also makes Windows keep the library database and the small pictures in RAM.

    It calls the same addresses as the home screen (libraries, continue watching, next up,
    latest) for every user, then loads the pictures in the sizes that the devices ask for.
    Jellyfin deletes cached files after 30 days, so run it regularly (see -Register).
.PARAMETER SettingsPath
    Settings file. Default: config\settings.json in the kit folder.
.PARAMETER User
    Only these users. Default: all users that are not disabled.
.PARAMETER Deep
    Also load the posters of every movie, series and season. Use it once after the first
    scan. It can take many minutes for a big library.
.PARAMETER Screen
    Screens to prepare for, as WIDTHxHEIGHT@SCALE, with "tv" at the end for an LG TV.
    The default list covers LG TVs, common iPhones (upright), iPads (both ways) and a full-HD PC browser.
    To see the values of a device, open a site such as "what is my viewport" on it.
.PARAMETER SkipAndroidTv
    Do not load the sizes of the Android TV app.
.PARAMETER Concurrency
    How many pictures to load at the same time (1-16). Default 4, so playback is not disturbed.
.PARAMETER WaitMinutes
    Wait this long for Jellyfin to answer. Used by the Windows task, because the PC may still be starting.
.PARAMETER Register
    Create a Windows task that runs this script 3 minutes after the PC starts and daily at 06:00.
    Needs an administrator window. Add -Deep to use it in the task too.
.PARAMETER Unregister
    Remove the Windows task.
.EXAMPLE
    .\04-warm-cache.ps1 -Deep
.EXAMPLE
    .\04-warm-cache.ps1 -Register
.EXAMPLE
    .\04-warm-cache.ps1 -Screen '390x664@3','1920x1080@1tv'
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Report for a person at the console.')]
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$SettingsPath,
    [string[]]$User = @(),
    [switch]$Deep,
    [string[]]$Screen = @(
        '1920x1080@1tv',                                               # LG webOS TV
        # iPhone 12 to 17, Plus and Pro Max. The height is what Safari leaves for the page.
        '390x664@3', '393x659@3', '402x714@3', '430x739@3', '440x763@3',
        '810x1080@2', '820x1180@2', '834x1194@2', '1024x1366@2',       # iPad, Air, Pro: upright
        '1080x810@2', '1180x820@2', '1194x834@2', '1366x1024@2',       # the same iPads on their side
        '1920x1080@1'                                                  # PC browser, full screen
    ),
    [switch]$SkipAndroidTv,
    [ValidateRange(1, 16)][int]$Concurrency = 4,
    [ValidateRange(0, 240)][int]$WaitMinutes = 0,
    [switch]$Register,
    [switch]$Unregister
)

. (Join-Path (Join-Path $PSScriptRoot 'lib') 'Common.ps1')

$TaskName = 'Home Media Server - Warm cache'
$Invariant = [System.Globalization.CultureInfo]::InvariantCulture

# WHY: strict mode throws when a JSON field is absent, and Jellyfin leaves out empty fields.
function Get-Prop {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }
    return $property.Value
}

# ---------------------------------------------------------------------------
# Windows task
# ---------------------------------------------------------------------------
if ($Register -and $Unregister) { Write-Fail 'Use -Register or -Unregister, not both.'; exit 1 }
if ($Register -or $Unregister) {
    if (-not (Test-IsWindows)) { Write-Fail 'The scheduled task needs Windows. Run this on the media server PC.'; exit 1 }
    try {
        # -WhatIf changes nothing, so it does not need the rights.
        if (-not $WhatIfPreference) { Assert-Admin }
        $old = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($Unregister) {
            if (-not $old) { Write-Ok 'The Windows task does not exist. Nothing to remove.'; exit 0 }
            if ($PSCmdlet.ShouldProcess($TaskName, 'Remove Windows task')) {
                Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
                Write-Ok 'Windows task removed.'
            }
            exit 0
        }
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -WaitMinutes 30' -f $PSCommandPath
        if ($SettingsPath) { $arguments += ' -SettingsPath "{0}"' -f (Resolve-Path -LiteralPath $SettingsPath).ProviderPath }
        if ($Deep) { $arguments += ' -Deep' }
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        if ($old -and $old.Actions[0].Arguments -eq $arguments) { Write-Ok 'Windows task: already ok'; exit 0 }

        $action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Argument $arguments
        # WHY: Jellyfin needs some minutes after a start before it answers fast.
        $atStart = New-ScheduledTaskTrigger -AtStartup
        $atStart.Delay = 'PT3M'
        $daily = New-ScheduledTaskTrigger -Daily -At '06:00'
        $options = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 4)
        # WHY: S4U = runs as you, without a stored password and without a login. The script needs no admin rights.
        $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType S4U -RunLevel Limited
        if ($PSCmdlet.ShouldProcess($TaskName, 'Create Windows task (3 minutes after start, and daily at 06:00)')) {
            $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($atStart, $daily) -Settings $options -Principal $principal `
                -Description 'Preloads the Jellyfin home screen and posters.' -Force -ErrorAction Stop
            Write-Ok "Windows task created: '$TaskName' (3 minutes after start, and daily at 06:00)"
        }
        exit 0
    }
    catch { Write-Fail $_.Exception.Message; exit 1 }
}

# ---------------------------------------------------------------------------
# Picture sizes
# WHY: a cached picture is used only when the size is EXACTLY the same. So these functions
# repeat the maths of the Jellyfin 12.4 web app (cardbuilder/utils/builder.ts and url.ts).
# If a later version changes it, the script still works but helps less.
# ---------------------------------------------------------------------------

# JavaScript rounds .5 up. PowerShell rounds .5 to the even number. Use the JavaScript way.
function Get-Rounded { param([double]$Value) return [int][math]::Floor($Value + 0.5) }

function ConvertTo-ScreenProfile {
    param([string]$Text)
    if ($Text -notmatch '^\s*(\d+)x(\d+)@(\d+(?:\.\d+)?)\s*(tv)?\s*$') {
        throw "Screen '$Text' is not valid. Use WIDTHxHEIGHT@SCALE, for example 390x664@3 or 1920x1080@1tv."
    }
    $w = [int]$Matches[1]; $h = [int]$Matches[2]
    $scale = [double]::Parse($Matches[3], $Invariant)
    $tv = $Matches.ContainsKey(4)
    $wide = $w -gt ($h * 1.3)

    # Share of the screen width (in percent) of one card in a home screen row.
    if ($tv) { $poster = 15.5; $square = 15.5; $thumb = 23.3 }
    elseif ($wide) {
        if ($w -ge 1700) { $poster = 11.6; $thumb = 18.5 } else { $poster = 15.5; $thumb = 23.3 }
        $square = $poster
    }
    else {
        if ($w -ge 1400) { $poster = 15 } elseif ($w -ge 1200) { $poster = 18 } elseif ($w -ge 760) { $poster = 23 }
        elseif ($w -ge 400) { $poster = 31.5 } else { $poster = 42 }
        $square = $poster
        if ($w -ge 400 -and $w -lt 540) { $square = 42 }
        if ($w -ge 1800) { $thumb = 23.5 } elseif ($w -ge 1400) { $thumb = 30 } elseif ($w -ge 760) { $thumb = 40 }
        elseif ($w -ge 640) { $thumb = 56 } else { $thumb = 72 }
    }
    # Posters per row on a library page.
    if ($tv) { $perRow = 100 / 16.66666667 }
    elseif ($w -ge 2200) { $perRow = 10 } elseif ($w -ge 1920) { $perRow = 100 / 11.1111111111 } elseif ($w -ge 1600) { $perRow = 8 }
    elseif ($w -ge 1400) { $perRow = 100 / 14.28571428571 } elseif ($w -ge 1200) { $perRow = 100 / 16.66666667 }
    elseif ($w -ge 800) { $perRow = 5 } elseif ($w -ge 700) { $perRow = 4 } else { $perRow = 100 / 33.33333333 }

    # Background picture on a detail page: the nearest standard width. The TV layout does not ask for one.
    $backdrop = 0
    if (-not $tv) {
        $size = [double]$w
        if ($h -gt $w) { $size = $h * (16.0 / 9.0) }
        $near = @(480, 720, 1280, 1440, 1920, 2560, 3840) | Sort-Object -Property @{ Expression = { [math]::Abs($size - $_) } } | Select-Object -First 1
        $backdrop = Get-Rounded ($near * $scale)
    }
    return [pscustomobject]@{
        Scale    = $scale
        Poster   = Get-Rounded ($w / (100 / $poster))
        Square   = Get-Rounded ($w / (100 / $square))
        Thumb    = Get-Rounded ($w / (100 / $thumb))
        Grid     = Get-Rounded ($w / $perRow)
        Detail   = $w / 4
        Backdrop = $backdrop
    }
}

# ---------------------------------------------------------------------------
# Work list
# ---------------------------------------------------------------------------
$script:Jobs = New-Object System.Collections.ArrayList
$script:Seen = @{}

# WHY: many users and devices need the same picture. Ask for each one only once.
function Add-Job {
    param([string]$Path, [string]$Accept)
    $key = "$Accept $Path"
    if ($script:Seen.ContainsKey($key)) { return }
    $script:Seen[$key] = $true
    $null = $script:Jobs.Add([pscustomobject]@{ Path = $Path; Accept = $Accept })
}

# Browsers say "I can read WebP". The Android TV app does not, so it gets JPEG: another cache file.
$WebAccept = 'image/avif,image/webp,image/apng,*/*;q=0.8'

function Add-WebCard {
    param($Picture, [double]$Width, [double]$Aspect, [double]$Scale)
    if (-not $Picture) { return }
    if ($Picture.Aspect) { $Aspect = $Picture.Aspect }
    $fillH = [int][math]::Ceiling(($Width / $Aspect) * $Scale)
    $fillW = [int][math]::Ceiling($Width * $Scale)
    Add-Job "/Items/$($Picture.Id)/Images/$($Picture.Type)?fillHeight=$fillH&fillWidth=$fillW&quality=96&tag=$($Picture.Tag)" $WebAccept
}

# The shape of an item's own poster. Text first: PowerShell 5.1 reads JSON numbers as
# "decimal", and a tiny rounding difference would give a picture that is 1 pixel off.
function Get-Aspect {
    param($Item)
    $value = Get-Prop $Item 'PrimaryImageAspectRatio'
    if (-not $value) { return $null }
    return [double]::Parse([System.Convert]::ToString($value, $Invariant), $Invariant)
}

function New-Picture {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Makes only an in-memory object.')]
    param([string]$Id, [string]$Type, [string]$Tag, $Aspect)
    return [pscustomobject]@{ Id = $Id; Type = $Type; Tag = $Tag; Aspect = $Aspect }
}

# WHY: the web app picks thumb, background or poster, in a fixed order. This is the same order.
function Select-CardPicture {
    param($Item, [switch]$PreferThumb)
    $tags = Get-Prop $Item 'ImageTags'
    $isEpisode = $Item.Type -eq 'Episode'
    $own = Get-Prop $tags 'Primary'
    $ownBackdrop = @(Get-Prop $Item 'BackdropImageTags' @())
    $parentBackdrop = @(Get-Prop $Item 'ParentBackdropImageTags' @())
    $seriesTag = Get-Prop $Item 'SeriesPrimaryImageTag'

    if ($PreferThumb) {
        if (Get-Prop $tags 'Thumb') { return New-Picture $Item.Id 'Thumb' $tags.Thumb }
        if (Get-Prop $Item 'SeriesThumbImageTag') { return New-Picture $Item.SeriesId 'Thumb' $Item.SeriesThumbImageTag }
        if ((Get-Prop $Item 'ParentThumbItemId') -and (Get-Prop $Item 'MediaType') -ne 'Photo') {
            return New-Picture $Item.ParentThumbItemId 'Thumb' (Get-Prop $Item 'ParentThumbImageTag')
        }
        if ($ownBackdrop.Count -gt 0) { return New-Picture $Item.Id 'Backdrop' $ownBackdrop[0] }
        if ($isEpisode -and $parentBackdrop.Count -gt 0) { return New-Picture $Item.ParentBackdropItemId 'Backdrop' $parentBackdrop[0] }
    }
    elseif ($isEpisode) {
        if ((Get-Prop $Item 'ParentPrimaryImageTag') -and (Get-Prop $Item 'ParentPrimaryImageItemId')) {
            return New-Picture $Item.ParentPrimaryImageItemId 'Primary' $Item.ParentPrimaryImageTag
        }
        if ($seriesTag) { return New-Picture $Item.SeriesId 'Primary' $seriesTag }
    }
    if ($own) { return New-Picture $Item.Id 'Primary' $own (Get-Aspect $Item) }
    if ($seriesTag -and -not ($PreferThumb -and $isEpisode)) { return New-Picture $Item.SeriesId 'Primary' $seriesTag }
    if ($ownBackdrop.Count -gt 0) { return New-Picture $Item.Id 'Backdrop' $ownBackdrop[0] }
    if (Get-Prop $tags 'Thumb') { return New-Picture $Item.Id 'Thumb' $tags.Thumb }
    return $null
}

# WHY: the native Android TV app has its own sizes: 150 units high for posters and 130 for
# wide pictures, times 2 on a normal full-HD Android TV screen.
function Add-AndroidCard {
    param($Item, [switch]$IsLibrary)
    if ($SkipAndroidTv) { return }
    $tag = Get-Prop (Get-Prop $Item 'ImageTags') 'Primary'
    if (-not $tag) { return }
    if ($IsLibrary) { $aspect = 16.0 / 9.0; $height = 126 }
    else {
        $aspect = Get-Aspect $Item
        if (-not $aspect) { $aspect = 7.0 / 9.0 }
        if (@('Movie', 'Series', 'Season', 'Video') -contains $Item.Type) { $aspect = 2.0 / 3.0 }
        elseif ($Item.Type -eq 'Episode') { $aspect = 16.0 / 9.0 }
        $height = 150
        if ($aspect -gt 1) { $height = 130 }
    }
    $maxW = Get-Rounded ($height * $aspect * 2)
    Add-Job "/Items/$($Item.Id)/Images/Primary?tag=$tag&maxWidth=$maxW&maxHeight=$($height * 2)" ''
}

# Poster and background of the detail page: what opens after a click on a home screen card.
function Add-DetailPage {
    param($Item, [switch]$PosterOnly)
    $tag = Get-Prop (Get-Prop $Item 'ImageTags') 'Primary'
    $backdrops = @(Get-Prop $Item 'BackdropImageTags' @())
    foreach ($s in $screens) {
        if ($tag) { Add-WebCard (New-Picture $Item.Id 'Primary' $tag (Get-Aspect $Item)) $s.Detail (2.0 / 3.0) $s.Scale }
        if (-not $PosterOnly -and $s.Backdrop -gt 0 -and $backdrops.Count -gt 0) {
            Add-Job "/Items/$($Item.Id)/Images/Backdrop/0?tag=$($backdrops[0])&maxWidth=$($s.Backdrop)&quality=80" $WebAccept
        }
    }
}

function Read-Jellyfin {
    param([string]$Path)
    Invoke-Jellyfin -Method GET -Path $Path -Settings $settings
}

# The rows of the home screen, with the same requests as the web app.
function Add-HomeScreen {
    param($Person)
    $id = $Person.Id
    $common = 'imageTypeLimit=1&enableImageTypes=Primary&enableImageTypes=Backdrop&enableImageTypes=Thumb'
    $views = @((Read-Jellyfin "/UserViews?userId=$id").Items)
    $resume = @((Read-Jellyfin "/UserItems/Resume?userId=$id&limit=12&fields=PrimaryImageAspectRatio&mediaTypes=Video&$common&enableTotalRecordCount=false").Items)
    $cutoff = (Get-Date).AddDays(-365).ToString('yyyy-MM-dd', $Invariant)
    $next = @((Read-Jellyfin ("/Shows/NextUp?userId=$id&limit=24&fields=PrimaryImageAspectRatio&fields=DateCreated&fields=Path&fields=MediaSourceCount" +
                "&$common&nextUpDateCutoff=$cutoff&enableTotalRecordCount=false&enableResumable=false&enableRewatching=false")).Items)

    foreach ($view in $views) {
        $picture = Select-CardPicture $view
        foreach ($s in $screens) { Add-WebCard $picture $s.Thumb (16.0 / 9.0) $s.Scale }
        Add-AndroidCard $view -IsLibrary
    }
    foreach ($item in @($resume) + @($next)) {
        if (-not $item) { continue }
        $picture = Select-CardPicture $item -PreferThumb
        foreach ($s in $screens) { Add-WebCard $picture $s.Thumb (16.0 / 9.0) $s.Scale }
        Add-AndroidCard $item
        Add-DetailPage $item
    }
    $latestCount = 0
    foreach ($view in $views) {
        $kind = Get-Prop $view 'CollectionType' ''
        # These have no "latest" row on the home screen.
        if (@('playlists', 'livetv', 'boxsets', 'channels') -contains $kind) { continue }
        $latest = @(Read-Jellyfin "/Items/Latest?userId=$id&parentId=$($view.Id)&fields=PrimaryImageAspectRatio&fields=Path&$common&limit=16")
        foreach ($item in $latest) {
            if (-not $item) { continue }
            $latestCount++
            foreach ($s in $screens) {
                if (@('movies', 'tvshows', 'books') -contains $kind) { Add-WebCard (Select-CardPicture $item) $s.Poster (2.0 / 3.0) $s.Scale }
                elseif (@('music', 'homevideos') -contains $kind) { Add-WebCard (Select-CardPicture $item) $s.Square 1.0 $s.Scale }
                else { Add-WebCard (Select-CardPicture $item -PreferThumb) $s.Thumb (16.0 / 9.0) $s.Scale }
            }
            Add-AndroidCard $item
            if ($item.Type -ne 'Photo') { Add-DetailPage $item }
        }
    }
    Write-Ok ("Home screen of '{0}': {1} libraries, {2} to continue, {3} next up, {4} latest" -f $Person.Name, $views.Count,
        @($resume | Where-Object { $_ }).Count, @($next | Where-Object { $_ }).Count, $latestCount)
}

# Every poster on the library pages.
function Add-AllPosters {
    $start = 0
    $page = 200
    do {
        $answer = Read-Jellyfin ("/Items?recursive=true&includeItemTypes=Movie,Series,Season,BoxSet&fields=PrimaryImageAspectRatio" +
            "&enableImageTypes=Primary&imageTypeLimit=1&enableUserData=false&sortBy=SortName&startIndex=$start&limit=$page")
        $items = @($answer.Items)
        foreach ($item in $items) {
            $picture = Select-CardPicture $item
            foreach ($s in $screens) {
                # Seasons are shown in a row on the series page. The rest is on a library page.
                $width = $s.Grid
                if ($item.Type -eq 'Season') { $width = $s.Poster }
                Add-WebCard $picture $width (2.0 / 3.0) $s.Scale
            }
            Add-AndroidCard $item
            Add-DetailPage $item -PosterOnly
        }
        $start += $page
    } while ($items.Count -gt 0 -and $start -lt $answer.TotalRecordCount)
    Write-Ok "All libraries: $($answer.TotalRecordCount) movies, series, seasons and collections"
}

# ---------------------------------------------------------------------------
# Load the pictures
# WHY HttpClient: it can load some pictures at the same time in PowerShell 5.1 and 7,
# and it can send the "I can read WebP" header, which decides the kind of cache file.
# ---------------------------------------------------------------------------
function Invoke-PictureLoad {
    param($List)
    Add-Type -AssemblyName System.Net.Http
    # Windows PowerShell allows only 2 connections per server unless told otherwise.
    [System.Net.ServicePointManager]::DefaultConnectionLimit = [math]::Max(16, [System.Net.ServicePointManager]::DefaultConnectionLimit)
    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(60)
    $null = $client.DefaultRequestHeaders.TryAddWithoutValidation('Authorization', ('MediaBrowser Token="{0}"' -f $settings.jellyfin.apiKey))
    $base = $settings.jellyfin.url.TrimEnd('/')
    $result = @{ Good = 0; Bad = 0; Bytes = [long]0 }
    $running = New-Object System.Collections.ArrayList
    $index = 0
    try {
        while ($index -lt $List.Count -or $running.Count -gt 0) {
            while ($index -lt $List.Count -and $running.Count -lt $Concurrency) {
                $job = $List[$index]
                $request = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, ($base + $job.Path))
                if ($job.Accept) { $null = $request.Headers.TryAddWithoutValidation('Accept', $job.Accept) }
                $null = $running.Add([pscustomobject]@{ Task = $client.SendAsync($request); Path = $job.Path })
                $index++
            }
            $tasks = [System.Threading.Tasks.Task[]]@($running | ForEach-Object { $_.Task })
            $first = [System.Threading.Tasks.Task]::WaitAny($tasks)
            $done = $running[$first]
            $running.RemoveAt($first)
            # One bad picture (deleted file, broken JPEG) must not stop the rest.
            $problem = ''
            if ($done.Task.Status -ne 'RanToCompletion') { $problem = 'no answer' }
            else {
                $response = $done.Task.Result
                if ($response.IsSuccessStatusCode) {
                    $result.Good++
                    if ($response.Content.Headers.ContentLength) { $result.Bytes += $response.Content.Headers.ContentLength }
                }
                else { $problem = "HTTP $([int]$response.StatusCode)" }
                $response.Dispose()
            }
            if ($problem) {
                $result.Bad++
                if ($result.Bad -le 5) { Write-Warn "Picture skipped ($problem): $(($done.Path -split '\?')[0])" }
            }
            $total = $result.Good + $result.Bad
            if ($total % 250 -eq 0) { Write-Host "       $total of $($List.Count) pictures" }
        }
    }
    finally { $client.Dispose() }
    return $result
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
try {
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $settings = Get-KitSettings -Path $SettingsPath
    if (-not (Get-Prop $settings.jellyfin 'apiKey')) { throw 'jellyfin.apiKey is empty in the settings file. Run 03-configure-jellyfin.ps1 first.' }
    # "powershell -File" passes a,b as one text, so split it here.
    $screens = @($Screen | ForEach-Object { $_ -split ',' } | Where-Object { $_.Trim() } | ForEach-Object { ConvertTo-ScreenProfile $_ })
    $wantedUsers = @($User | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

    Write-Step 'Connect to Jellyfin'
    $limit = (Get-Date).AddMinutes($WaitMinutes)
    while ($true) {
        try { $public = Read-Jellyfin '/System/Info/Public'; break }
        catch {
            if ((Get-Date) -ge $limit) { throw }
            Start-Sleep -Seconds 15
        }
    }
    Write-Ok "Jellyfin $($public.Version) at $($settings.jellyfin.url)"

    Write-Step 'Read the home screen data'
    $people = @(Read-Jellyfin '/Users' | Where-Object { -not $_.Policy.IsDisabled })
    if ($wantedUsers.Count -gt 0) {
        foreach ($name in $wantedUsers) {
            if (@($people | Where-Object { $_.Name -eq $name }).Count -eq 0) { Write-Warn "User '$name' was not found or is disabled." }
        }
        $people = @($people | Where-Object { $wantedUsers -contains $_.Name })
    }
    if ($people.Count -eq 0) { throw 'No user to work for.' }
    foreach ($person in $people) {
        # A problem with one user must not stop the others.
        try { Add-HomeScreen $person }
        catch { Write-Warn "Home screen of '$($person.Name)' could not be read: $($_.Exception.Message)" }
    }
    if ($Deep) { Add-AllPosters }
    $readSeconds = $watch.Elapsed.TotalSeconds

    Write-Step "Load $($script:Jobs.Count) pictures for $($screens.Count) screen size(s), $Concurrency at a time"
    if ($script:Jobs.Count -eq 0) { Write-Warn 'There are no pictures yet. Is the library scan done?'; exit 0 }
    if (-not $PSCmdlet.ShouldProcess("$($script:Jobs.Count) pictures", 'Load into the Jellyfin cache')) { exit 0 }
    $result = Invoke-PictureLoad $script:Jobs

    Write-Ok ('{0} pictures ready ({1:N1} MB), {2} skipped. Data {3:N1} s, pictures {4:N1} s.' -f $result.Good, ($result.Bytes / 1MB),
        $result.Bad, $readSeconds, ($watch.Elapsed.TotalSeconds - $readSeconds))
    if ($result.Good -eq 0) { Write-Fail 'No picture could be loaded.'; exit 1 }
    exit 0
}
catch { Write-Fail $_.Exception.Message; exit 1 }
