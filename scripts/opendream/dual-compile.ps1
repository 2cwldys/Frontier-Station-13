<#
.SYNOPSIS
    Compiles the game with BOTH BYOND's DreamMaker and OpenDream's DMCompiler.

.DESCRIPTION
    The merge gate for the opendream branch while the codebase targets both
    engines: the same tree must produce a clean aurorastation.dmb (BYOND) and a
    clean aurorastation.json (OpenDream). Every OpenDream-specific change is
    meant to live behind #ifdef OPENDREAM, so a BYOND failure here means one of
    them leaked. Runs the BYOND side through debug-compile.ps1 -ReportOnly (the
    normal Juke chain, tgui included) and the OpenDream side through
    build-opendream.ps1 -CompileOnly (tgui is already built by then), then
    prints one combined verdict.

.PARAMETER SkipByond
    Only run the OpenDream compile (e.g. on a machine without BYOND).

.PARAMETER SkipOpenDream
    Only run the BYOND compile.

.EXAMPLE
    .\dual-compile.ps1
#>
param(
    [switch]$SkipByond,
    [switch]$SkipOpenDream
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'opendream-env.ps1')
# One heavy job at a time, four threads, idle priority (Invoke-HeavyJob, opendream-env.ps1).
$heavy = Invoke-HeavyJob $PSCommandPath $PSBoundParameters 'dual-compile'; if ($null -ne $heavy) { exit $heavy }
$byondResult = 'skipped'
$odResult = 'skipped'

if (-not $SkipByond) {
    Write-Host '################ BYOND (DreamMaker) ################'
    & (Join-Path $PSScriptRoot '..\debug-compile.ps1') -ReportOnly
    $byondResult = if ($LASTEXITCODE -eq 0) { 'CLEAN' } else { 'FAILED' }
}

if (-not $SkipOpenDream) {
    Write-Host '################ OPENDREAM (DMCompiler) ################'
    & (Join-Path $PSScriptRoot 'build-opendream.ps1') -CompileOnly
    $odResult = if ($LASTEXITCODE -eq 0) { 'CLEAN' } else { 'FAILED' }
}

Write-Host ''
Write-Host '===== DUAL-COMPILE SUMMARY ====='
Write-Host "BYOND:     $byondResult"
Write-Host "OpenDream: $odResult"
Write-Host '================================'
if ($byondResult -eq 'FAILED' -or $odResult -eq 'FAILED') { exit 1 } else { exit 0 }
