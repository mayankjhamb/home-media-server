<#
.SYNOPSIS
    Checks all .ps1 files of the kit without running them.
.DESCRIPTION
    1. Reads every script with the parser of the PowerShell that runs this file.
    2. Checks that scripts are plain ASCII, or have a BOM: Windows PowerShell 5.1 misreads other files.
    3. With -Analyze: runs PSScriptAnalyzer. Errors fail, warnings are only printed.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\e2e\Test-Scripts.ps1
#>
[CmdletBinding()]
param([switch]$Analyze)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$kit = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$files = @('scripts', 'tests' | ForEach-Object { Get-ChildItem -LiteralPath (Join-Path $kit $_) -Filter '*.ps1' -Recurse -File })
if ($files.Count -lt 11) { throw "Only $($files.Count) scripts found below $kit" }
$bad = 0

Write-Host "Parser of PowerShell $($PSVersionTable.PSVersion)"
foreach ($file in $files) {
    $tokens = $null
    $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
    $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $other = @($bytes | Where-Object { $_ -gt 127 }).Count
    if (@($errors).Count -eq 0 -and ($bom -or $other -eq 0)) { Write-Host "  ok    $($file.Name)"; continue }
    $bad++
    Write-Host "  BAD   $($file.FullName)" -ForegroundColor Red
    foreach ($e in $errors) { Write-Host "        line $($e.Extent.StartLineNumber): $($e.Message)" -ForegroundColor Red }
    if (-not $bom -and $other -gt 0) { Write-Host "        $other bytes are not ASCII and the file has no BOM" -ForegroundColor Red }
}

if ($Analyze) {
    if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
        Install-Module -Name PSScriptAnalyzer -Repository PSGallery -Scope CurrentUser -Force -ErrorAction Stop
    }
    Import-Module PSScriptAnalyzer
    Write-Host "PSScriptAnalyzer $((Get-Module PSScriptAnalyzer).Version)"
    $found = @($files | ForEach-Object { Invoke-ScriptAnalyzer -Path $_.FullName -Severity Error, ParseError, Warning })
    foreach ($item in $found) { Write-Host "  $($item.Severity): $($item.ScriptName):$($item.Line) $($item.RuleName) - $($item.Message)" }
    $serious = @($found | Where-Object { "$($_.Severity)" -ne 'Warning' }).Count
    Write-Host "$serious error(s), $($found.Count - $serious) warning(s)"
    $bad += $serious
}

if ($bad -gt 0) { Write-Host "$bad problem(s)" -ForegroundColor Red; exit 1 }
Write-Host 'All scripts are fine.'
exit 0
