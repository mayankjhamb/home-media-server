<#
.SYNOPSIS
    Helper functions for Run-E2E.ps1: steps, assertions, child processes, file listings, summary.
.DESCRIPTION
    Loaded by dot-sourcing. Nothing in this file needs Windows, so it can also be tested on Linux.
    Must work in Windows PowerShell 5.1. ASCII only.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Steps = New-Object System.Collections.ArrayList
$script:CurrentStep = $null
# What earlier steps delivered, for -Needs. The driver fills it.
$script:Have = @{}
$script:LogDir = $null
$script:LogNumber = 0
$script:SkipMark = 'E2E-SKIP: '
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)

function Test-OnWindows {
    return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

# --- Output: everything goes to the console and to driver.log. ---
function Write-Line {
    param([string]$Text = '', [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
    if ($script:LogDir) {
        [System.IO.File]::AppendAllText((Join-Path $script:LogDir 'driver.log'), $Text + "`r`n", $script:Utf8)
    }
}

function Write-Info {
    param([string]$Text)
    Write-Line "  info  $Text"
    if ($script:CurrentStep) { $null = $script:CurrentStep.Notes.Add($Text) }
}

function Format-Value {
    param($Value)
    if ($null -eq $Value) { return '<null>' }
    if ($Value -is [array]) { return '[' + (@($Value | ForEach-Object { "$_" }) -join ' | ') + ']' }
    return "$Value"
}

# --- Raw disk facts for step 1 (issue 7: drive type 'Unknown' under Windows PowerShell 5.1). ---
# Returns text lines. It never throws: an error becomes a line.
function Get-DiskFactText {
    param([Parameter(Mandatory = $true)][string]$DriveLetter)
    $lines = New-Object System.Collections.Generic.List[string]
    $number = $null
    try {
        $partition = @(Get-Partition -DriveLetter $DriveLetter -ErrorAction Stop)
        $number = $partition[0].DiskNumber
        $numberType = '<null>'
        if ($null -ne $number) { $numberType = $number.GetType().FullName }
        $lines.Add("disk facts: drive ${DriveLetter}: is on disk number $(Format-Value $number) ($numberType), partitions found: $($partition.Count)")
    }
    catch {
        $lines.Add("disk facts: Get-Partition for drive ${DriveLetter}: failed: $($_.Exception.Message)")
    }
    try {
        $disks = @(Get-PhysicalDisk -ErrorAction Stop)
        $same = @($disks | Where-Object { "$($_.DeviceId)" -eq "$number" })
        $lines.Add("disk facts: Get-PhysicalDisk gave $($disks.Count) disk(s), $($same.Count) with DeviceId '$number'")
        foreach ($disk in $disks) {
            $media = $disk.MediaType
            $mediaType = '<null>'
            if ($null -ne $media) { $mediaType = $media.GetType().FullName }
            # The value before the type data of the Storage module turns it into text.
            $raw = '<not read>'
            try {
                $property = $disk.CimInstanceProperties['MediaType']
                if ($property) {
                    $raw = Format-Value $property.Value
                    if ($null -ne $property.Value) { $raw = "$raw ($($property.Value.GetType().FullName))" }
                }
            }
            catch { $raw = "failed: $($_.Exception.Message)" }
            $lines.Add("disk facts: DeviceId '$($disk.DeviceId)', MediaType '$(Format-Value $media)' ($mediaType), raw MediaType $raw, BusType '$($disk.BusType)', FriendlyName '$($disk.FriendlyName)'")
        }
    }
    catch {
        $lines.Add("disk facts: Get-PhysicalDisk failed: $($_.Exception.Message)")
    }
    return $lines.ToArray()
}

# --- Assertions. They never throw: the rest of the step still runs. ---
function Assert-That {
    param([string]$Name, [bool]$Ok, $Expected = 'true', $Actual = $null)
    if ($null -eq $Actual) { $Actual = "$Ok".ToLowerInvariant() }
    $wanted = Format-Value $Expected
    $got = Format-Value $Actual
    if ($Ok) { Write-Line "  ok    $Name" 'Green' }
    else {
        Write-Line "  BAD   $Name" 'Red'
        Write-Line "          expected: $wanted" 'Red'
        Write-Line "          actual:   $got" 'Red'
    }
    if ($script:CurrentStep) {
        $script:CurrentStep.Checked++
        if (-not $Ok) {
            $null = $script:CurrentStep.Failures.Add([pscustomobject]@{ Name = $Name; Expected = $wanted; Actual = $got })
        }
    }
}

function Assert-Equal {
    param([string]$Name, $Expected, $Actual)
    # As text, so that numbers and dates from 5.1 and 7 compare the same way. Lists keep their order.
    $a = Format-Value $Expected
    $b = Format-Value $Actual
    Assert-That $Name ($a -ceq $b) $Expected $b
}

function Assert-Match {
    param([string]$Name, [string]$Pattern, [string]$Text)
    Assert-That $Name ($Text -match $Pattern) "text that matches: $Pattern" (Get-Tail $Text 6)
}

function Assert-NoMatch {
    param([string]$Name, [string]$Pattern, [string]$Text)
    $found = [regex]::Match($Text, $Pattern)
    Assert-That $Name (-not $found.Success) "no text that matches: $Pattern" "found: $($found.Value)"
}

function Get-Tail {
    param([string]$Text, [int]$Count)
    $lines = @($Text.TrimEnd() -split "`r?`n" | Where-Object { $_.Trim() })
    return (@($lines | Select-Object -Last $Count) -join ' / ')
}

# --- Crash detection. ---
# The kit scripts catch most errors and print only the message, so also look for the messages
# of typical script bugs, not only for a stack trace.
$script:CrashPatterns = @(
    'At (line:\d+|\S.{0,300}?\.ps1:\d+) char:\d+', '\+ CategoryInfo', 'FullyQualifiedErrorId', 'ParserError', '\bLine \| \d*',
    'cannot be found on this object', 'cannot be retrieved because it has not been set',
    'is not recognized as (the|a) name of a cmdlet', 'You cannot call a method on a null-valued expression',
    'Cannot index into a null array', 'A parameter cannot be found that matches', 'A positional parameter cannot be found',
    'Cannot bind argument to parameter', 'Cannot process argument transformation', 'Cannot convert value',
    'Read and Prompt functionality is not available', 'Traceback \(most recent call last\)'
)

# Returns the text around the first sign of a crash, or ''.
function Get-CrashText {
    param([string]$Text)
    # Tables wrap long messages, so compare with all white space made equal.
    $flat = [regex]::Replace($Text, '\s+', ' ')
    foreach ($pattern in $script:CrashPatterns) {
        $m = [regex]::Match($flat, $pattern)
        if ($m.Success) {
            $from = [math]::Max(0, $m.Index - 150)
            return $flat.Substring($from, [math]::Min(400, $flat.Length - $from))
        }
    }
    return ''
}

function Assert-NoCrash {
    param($Run)
    $crash = Get-CrashText $Run.Output
    Assert-That "$($Run.Title): no script error or stack trace" ($crash -eq '') 'none' $crash
    Assert-That "$($Run.Title): finished in time" (-not $Run.TimedOut) "less than $($Run.Limit) s" "stopped after $($Run.Seconds) s"
}

# --- Steps. ---
function Skip-Step {
    param([string]$Reason)
    throw ($script:SkipMark + $Reason)
}

function Set-ExpectedFail {
    param([string]$Reason)
    $script:CurrentStep.Expected = $Reason
}

function Invoke-Step {
    param(
        [Parameter(Position = 0)][string]$Name,
        [Parameter(Position = 1)][scriptblock]$Action,
        [string[]]$Needs = @(),
        [switch]$WindowsOnly
    )
    $step = [pscustomobject]@{
        Number = $script:Steps.Count + 1; Name = $Name; Status = ''; Seconds = 0; Expected = ''; Checked = 0; Reason = ''
        Failures = New-Object System.Collections.ArrayList
        Notes    = New-Object System.Collections.ArrayList
        ExitCodes = New-Object System.Collections.ArrayList
        Logs     = New-Object System.Collections.ArrayList
    }
    $null = $script:Steps.Add($step)
    $script:CurrentStep = $step
    Write-Line ''
    Write-Line ('=' * 78) 'Cyan'
    Write-Line "STEP $($step.Number): $Name" 'Cyan'
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $missing = @($Needs | Where-Object { -not $script:Have[$_] })
    if ($WindowsOnly -and -not (Test-OnWindows)) { $step.Status = 'SKIP'; $step.Reason = 'needs Windows' }
    elseif ($missing.Count -gt 0) { $step.Status = 'SKIP'; $step.Reason = "an earlier step did not deliver: $($missing -join ', ')" }
    else {
        try { $null = & $Action }
        catch {
            $message = $_.Exception.Message
            if ($message.StartsWith($script:SkipMark)) { $step.Status = 'SKIP'; $step.Reason = $message.Substring($script:SkipMark.Length) }
            else { Assert-That 'the test step itself ran to the end' $false 'no error' "$message  ($($_.InvocationInfo.PositionMessage -replace '\s+', ' '))" }
        }
        if ($step.Failures.Count -gt 0) { $step.Status = 'FAIL' }
        elseif (-not $step.Status) {
            if ($step.Expected) { $step.Status = 'EXPECTEDFAIL'; $step.Reason = $step.Expected }
            else { $step.Status = 'PASS' }
        }
    }
    $step.Seconds = [math]::Round($watch.Elapsed.TotalSeconds, 1)
    $color = 'Green'
    if ($step.Status -eq 'FAIL') { $color = 'Red' } elseif ($step.Status -ne 'PASS') { $color = 'Yellow' }
    $line = "RESULT $($step.Status): $Name ($($step.Seconds) s)"
    if ($step.Reason) { $line += " - $($step.Reason)" }
    Write-Line $line $color
    if ($step.Status -eq 'FAIL' -and $env:GITHUB_ACTIONS -eq 'true') {
        # Shows the failure on the run page. Line ends must be written as %0A there.
        $first = $step.Failures[0]
        $text = "$($first.Name) - expected: $($first.Expected) - actual: $($first.Actual)"
        Write-Host ('::error title=E2E step {0}::{1}' -f ($Name -replace '[:,]', ' '), ($text -replace '%', '%25' -replace "`r", '' -replace "`n", '%0A'))
    }
    $script:CurrentStep = $null
}

# --- Child processes. ---
# Windows rule for one argument: quotes around it, backslash before inner quotes, and the
# backslashes just before a quote doubled.
function ConvertTo-Argument {
    param([string]$Text)
    if ($Text -ne '' -and $Text -notmatch '[\s"]') { return $Text }
    $escaped = [regex]::Replace($Text, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return '"' + $escaped + '"'
}

# Runs a program with empty input (a question would fail, not hang), saves all output to a log
# file and returns ExitCode, Output, Log, Seconds, TimedOut.
function Invoke-Program {
    param([string]$Title, [string]$File, [string[]]$Arguments = @(), [int]$TimeoutSeconds = 300, [string]$WorkingDirectory, [switch]$Quiet)
    $script:LogNumber++
    $base = '{0:000}-{1}' -f $script:LogNumber, ($Title -replace '[^A-Za-z0-9._-]+', '-').Trim('-')
    $log = Join-Path $script:LogDir "$base.log"
    $outFile = "$log.out"
    $errFile = "$log.err"
    $inFile = Join-Path $script:LogDir 'empty-input.txt'
    if (-not (Test-Path -LiteralPath $inFile)) { [System.IO.File]::WriteAllText($inFile, '') }
    if (-not $WorkingDirectory) { $WorkingDirectory = (Get-Location).ProviderPath }
    $line = @($Arguments | ForEach-Object { ConvertTo-Argument $_ }) -join ' '
    if (-not $Quiet) { Write-Line "  run   $File $line" }

    $start = @{
        FilePath = $File; NoNewWindow = $true; PassThru = $true; WorkingDirectory = $WorkingDirectory
        RedirectStandardInput = $inFile; RedirectStandardOutput = $outFile; RedirectStandardError = $errFile
    }
    if ($line) { $start.ArgumentList = $line }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $process = Start-Process @start
    # Without this, Windows PowerShell 5.1 forgets the exit code.
    $null = $process.Handle
    $timedOut = -not $process.WaitForExit($TimeoutSeconds * 1000)
    if ($timedOut) {
        if (Test-OnWindows) { $null = Start-Process -FilePath 'taskkill.exe' -ArgumentList "/PID $($process.Id) /T /F" -NoNewWindow -Wait -PassThru }
        else { $process.Kill() }
        Start-Sleep -Seconds 1
        $code = -1
    }
    else {
        $process.WaitForExit()
        $code = $process.ExitCode
    }
    $seconds = [math]::Round($watch.Elapsed.TotalSeconds, 1)

    $output = Read-SharedText $outFile
    $errors = Read-SharedText $errFile
    $all = $output
    if ($errors.Trim()) { $all = $output.TrimEnd() + "`r`n--- error output ---`r`n" + $errors }
    # Colour codes would break the text checks.
    $all = [regex]::Replace($all, "$([char]27)\[[0-9;?]*[A-Za-z]", '')
    [System.IO.File]::WriteAllText($log, "$File $line`r`nexit code $code, $seconds s`r`n`r`n$all", $script:Utf8)
    foreach ($file in $outFile, $errFile) { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }

    if (-not $Quiet) {
        if ($env:GITHUB_ACTIONS -eq 'true') { Write-Host "::group::output of $Title (exit code $code, $seconds s)" }
        foreach ($text in ($all.TrimEnd() -split "`r?`n")) { Write-Line "      | $text" 'DarkGray' }
        if ($env:GITHUB_ACTIONS -eq 'true') { Write-Host '::endgroup::' }
        Write-Line "  exit  $code after $seconds s, log $base.log"
        if ($script:CurrentStep) {
            $null = $script:CurrentStep.ExitCodes.Add($code)
            $null = $script:CurrentStep.Logs.Add("$base.log")
        }
    }
    return [pscustomobject]@{ Title = $Title; ExitCode = $code; Output = $all; StdOut = $output; Log = $log; Seconds = $seconds; TimedOut = $timedOut; Limit = $TimeoutSeconds }
}

# A background program may still hold the file, so open it with sharing.
function Read-SharedText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
    try {
        $reader = New-Object System.IO.StreamReader($stream, $script:Utf8, $true)
        return $reader.ReadToEnd()
    }
    finally { $stream.Dispose() }
}

# --- File listings, to prove that nothing changed. ---
# "relative path|size|modified ticks|SHA256" for files, "relative path|folder" for folders.
function Get-TreeListing {
    param([string]$Root, [string[]]$Exclude = @())
    $rootFull = (Get-Item -LiteralPath $Root -Force).FullName.TrimEnd('\', '/')
    $lines = foreach ($item in @(Get-ChildItem -LiteralPath $rootFull -Recurse -Force)) {
        $relative = $item.FullName.Substring($rootFull.Length + 1)
        if (@($Exclude | Where-Object { $relative -eq $_ -or $relative.StartsWith($_ + [System.IO.Path]::DirectorySeparatorChar) }).Count -gt 0) { continue }
        if ($item.PSIsContainer) { "$relative|folder" }
        else { '{0}|{1}|{2}|{3}' -f $relative, $item.Length, $item.LastWriteTimeUtc.Ticks, (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash }
    }
    return @($lines | Sort-Object)
}

function Assert-SameListing {
    param([string]$Name, [string[]]$Before, [string[]]$After)
    $gone = @($Before | Where-Object { $After -cnotcontains $_ })
    $new = @($After | Where-Object { $Before -cnotcontains $_ })
    $detail = 'same'
    if ($gone.Count + $new.Count -gt 0) {
        $detail = "missing or changed: $(@($gone | Select-Object -First 8) -join ' ; ')  new or changed: $(@($new | Select-Object -First 8) -join ' ; ')"
    }
    Assert-That $Name ($gone.Count + $new.Count -eq 0) "the same $($Before.Count) entries" $detail
}

# --- Summary. ---
function Format-SummaryText {
    param($StepList)
    $lines = @('', ('{0,-3} {1,-13} {2,8}  {3,-14} {4}' -f '#', 'RESULT', 'SECONDS', 'EXIT CODES', 'STEP'), ('-' * 100))
    foreach ($s in $StepList) {
        $lines += '{0,-3} {1,-13} {2,8}  {3,-14} {4}' -f $s.Number, $s.Status, $s.Seconds, (@($s.ExitCodes) -join ','), $s.Name
        if ($s.Reason) { $lines += (' ' * 43) + $s.Reason }
        foreach ($f in $s.Failures) { $lines += (' ' * 43) + "BAD: $($f.Name)" }
    }
    $lines += ''
    $lines += Get-TotalText $StepList
    return $lines
}

function Get-TotalText {
    param($StepList)
    $parts = foreach ($status in 'PASS', 'FAIL', 'EXPECTEDFAIL', 'SKIP') { '{0} {1}' -f @($StepList | Where-Object { $_.Status -eq $status }).Count, $status }
    return ($parts -join ', ')
}

function ConvertTo-MarkdownCell {
    param([string]$Text, [int]$Max = 600)
    if ($Text.Length -gt $Max) { $Text = $Text.Substring(0, $Max) + ' ...' }
    # "<" would be read as HTML, "|" would start a new cell.
    return ($Text -replace '&', '&amp;' -replace '<', '&lt;' -replace '\|', '\|' -replace "`r?`n", '<br>')
}

function Format-SummaryMarkdown {
    param($StepList, [string]$Title)
    $icons = @{ PASS = ':white_check_mark: PASS'; FAIL = ':x: FAIL'; EXPECTEDFAIL = ':warning: EXPECTEDFAIL'; SKIP = ':fast_forward: SKIP' }
    $lines = @("## $Title", '', "**$(Get-TotalText $StepList)**", '')
    $failed = @($StepList | Where-Object { $_.Status -eq 'FAIL' })
    if ($failed.Count -gt 0) {
        $lines += @('### Failed checks', '', '| Step | Check | Expected | Actual | Log |', '|---|---|---|---|---|')
        foreach ($s in $failed) {
            foreach ($f in $s.Failures) {
                $lines += '| {0}. {1} | {2} | {3} | {4} | {5} |' -f $s.Number, (ConvertTo-MarkdownCell $s.Name), (ConvertTo-MarkdownCell $f.Name),
                    (ConvertTo-MarkdownCell $f.Expected), (ConvertTo-MarkdownCell $f.Actual), (@($s.Logs) -join '<br>')
            }
        }
        $lines += ''
    }
    $lines += @('### All steps', '', '| # | Step | Result | Checks | Exit codes | Seconds | Notes |', '|---|---|---|---|---|---|---|')
    foreach ($s in $StepList) {
        $notes = @(@($s.Reason) + @($s.Notes) | Where-Object { $_ }) -join "`n"
        $lines += '| {0} | {1} | {2} | {3} | {4} | {5} | {6} |' -f $s.Number, (ConvertTo-MarkdownCell $s.Name), $icons[$s.Status], $s.Checked,
            (@($s.ExitCodes) -join ', '), $s.Seconds, (ConvertTo-MarkdownCell $notes 1200)
    }
    $lines += ''
    return $lines
}
