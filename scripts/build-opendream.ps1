<#
.SYNOPSIS
    Builds the game for OpenDream -- the OpenDream counterpart of debug-compile.ps1.
    Never touches the BYOND build.

.DESCRIPTION
    1. Finds the OpenDream engine binaries: $env:OPENDREAM_BIN_DIR, then the
       engine\ submodule's own build output (engine\bin), then a sibling checkout
       (..\Frontier-Station-13-OpenDream\bin or ..\OpenDream\bin). With
       -BuildEngine it first runs `dotnet build` on the engine's DMCompiler and
       OpenDreamServer projects (needs the engine submodule initialized).
    2. Builds the tgui bundles through the normal Juke chain if they are missing
       (or always, with -Tgui); skipped with -CompileOnly.
    3. Compiles aurorastation.dme with DMCompiler, pinned to the same
       DM_VERSION/DM_BUILD as the BYOND build (dependencies.sh) plus the CBT
       define, tees everything to scripts\build-opendream.log and prints every
       error and a count per warning category. Output is aurorastation.json
       beside the .dme, which is what the OpenDream server loads.

    dotnet is taken from $env:DOTNET_EXE, then $env:DOTNET_ROOT, then PATH.

.PARAMETER BuildEngine
    Build the engine (DMCompiler + OpenDreamServer, Release) in engine\ first.

.PARAMETER Tgui
    Always rebuild the tgui bundles (default: only when tgui\public\tgui.bundle.js is missing).

.PARAMETER CompileOnly
    Skip the tgui step entirely; just run DMCompiler.

.PARAMETER Suppress
    Pass --suppress-unimplemented, hiding warnings about BYOND procs OpenDream
    has not implemented (what CI's lint job does). Off by default on purpose:
    each of those warnings is a real runtime gap to shim or fix.

.PARAMETER WarningLines
    How many individual warning lines to print after the per-category counts.
    Default 0 (counts only).

.EXAMPLE
    .\build-opendream.ps1
    .\build-opendream.ps1 -BuildEngine
    .\build-opendream.ps1 -CompileOnly -WarningLines 40
#>
param(
    [switch]$BuildEngine,
    [switch]$Tgui,
    [switch]$CompileOnly,
    [switch]$Suppress,
    [int]$WarningLines = 0
)

$ErrorActionPreference = 'Continue'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$LogFile  = Join-Path $PSScriptRoot 'build-opendream.log'

function Find-Dotnet {
    if ($env:DOTNET_EXE -and (Test-Path $env:DOTNET_EXE)) { return $env:DOTNET_EXE }
    if ($env:DOTNET_ROOT) {
        $candidate = Join-Path $env:DOTNET_ROOT 'dotnet.exe'
        if (Test-Path $candidate) { return $candidate }
    }
    # A self-contained SDK beside the checkouts (e.g. D:\FS13\dotnet) wins over an
    # older dotnet on PATH, which cannot build the engine anyway.
    $sibling = Join-Path (Split-Path $RepoRoot -Parent) 'dotnet\dotnet.exe'
    if (Test-Path $sibling) { return $sibling }
    $onPath = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }
    return $null
}

function Find-EngineBin {
    $dirs = @()
    if ($env:OPENDREAM_BIN_DIR) { $dirs += $env:OPENDREAM_BIN_DIR }
    $dirs += (Join-Path $RepoRoot 'engine\bin')
    $dirs += (Join-Path (Split-Path $RepoRoot -Parent) 'Frontier-Station-13-OpenDream\bin')
    $dirs += (Join-Path (Split-Path $RepoRoot -Parent) 'OpenDream\bin')
    foreach ($dir in $dirs) {
        if (Test-Path (Join-Path $dir 'DMCompiler\DMCompiler.dll')) { return (Resolve-Path $dir).Path }
    }
    return $null
}

function Get-PinnedDmVersion {
    # BYOND_MAJOR / BYOND_MINOR from dependencies.sh, same pins the BYOND build uses.
    $deps = Get-Content (Join-Path $RepoRoot 'dependencies.sh')
    $major = ($deps | Where-Object { $_ -match '^export BYOND_MAJOR=(\d+)' } | ForEach-Object { $Matches[1] } | Select-Object -First 1)
    $minor = ($deps | Where-Object { $_ -match '^export BYOND_MINOR=(\d+)' } | ForEach-Object { $Matches[1] } | Select-Object -First 1)
    if ($major -and $minor) { return "$major.$minor" }
    return $null
}

function Invoke-Logged {
    # Runs a command, echoing + logging its output; returns the exit code.
    param([string]$Exe, [string[]]$Arguments, [string]$WorkDir)
    Push-Location $WorkDir
    try {
        & $Exe @Arguments 2>&1 | ForEach-Object {
            $line = "$_"
            Write-Host $line
            $line | Add-Content -Path $LogFile
        }
        return $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
}

Set-Content -Path $LogFile -Value "build-opendream started $(Get-Date -Format o)`n"

$dotnet = Find-Dotnet
if (-not $dotnet) {
    Write-Host 'ERROR: dotnet not found. Install the .NET SDK pinned in dependencies.sh (DOTNET_SDK_VERSION), or set DOTNET_ROOT / DOTNET_EXE.'
    exit 2
}

# ---- 1. engine ----
if ($BuildEngine) {
    $engineDir = Join-Path $RepoRoot 'engine'
    if (-not (Test-Path (Join-Path $engineDir 'DMCompiler\DMCompiler.csproj'))) {
        Write-Host 'ERROR: engine\ submodule is empty. Run: git submodule update --init --recursive'
        exit 2
    }
    foreach ($project in @('DMCompiler\DMCompiler.csproj', 'OpenDreamServer\OpenDreamServer.csproj')) {
        Write-Host ">>> dotnet build $project (Release)"
        $code = Invoke-Logged -Exe $dotnet -Arguments @('build', (Join-Path $engineDir $project), '-c', 'Release', '-nodeReuse:false') -WorkDir $engineDir
        if ($code -ne 0) {
            Write-Host "ERROR: engine build failed ($project). See $LogFile"
            exit 1
        }
    }
}

$engineBin = Find-EngineBin
if (-not $engineBin) {
    Write-Host 'ERROR: OpenDream binaries not found. Run with -BuildEngine (after git submodule update --init --recursive), or set OPENDREAM_BIN_DIR to a built engine''s bin folder.'
    exit 2
}
$compiler = Join-Path $engineBin 'DMCompiler\DMCompiler.dll'
Write-Host ">>> Engine binaries: $engineBin"

# ---- 2. tgui ----
if (-not $CompileOnly) {
    $bundle = Join-Path $RepoRoot 'tgui\public\tgui.bundle.js'
    if ($Tgui -or -not (Test-Path $bundle)) {
        Write-Host '>>> Building tgui bundles (Juke: tgui)'
        $code = Invoke-Logged -Exe 'cmd' -Arguments @('/c', "call `"tools\bootstrap\javascript.bat`" `"tools\build\build.ts`" tgui") -WorkDir $RepoRoot
        if ($code -ne 0) {
            Write-Host "ERROR: tgui build failed. See $LogFile"
            exit 1
        }
    } else {
        Write-Host '>>> tgui bundles present, skipping (use -Tgui to rebuild)'
    }
}

# ---- 3. compile ----
$compileArgs = @($compiler)
$dmVersion = Get-PinnedDmVersion
if ($dmVersion) { $compileArgs += "--version=$dmVersion" }
if ($Suppress) { $compileArgs += '--suppress-unimplemented' }
$compileArgs += '--define=CBT'
$compileArgs += 'aurorastation.dme'
Write-Host ">>> $dotnet $($compileArgs -join ' ')"

$output = New-Object System.Collections.Generic.List[string]
Push-Location $RepoRoot
try {
    & $dotnet @compileArgs 2>&1 | ForEach-Object {
        $line = "$_"
        Write-Host $line
        $output.Add($line)
    }
    $exitCode = $LASTEXITCODE
    $output | Add-Content -Path $LogFile
}
finally {
    Pop-Location
}

# DMCompiler lines: "Error OD1234 at path/file.dm:LINE:COL: message"
#                   "Warning OD1234 at path/file.dm:LINE:COL: message"
$errors   = @($output | Where-Object { $_ -match '^Error OD\d+' })
$warnings = @($output | Where-Object { $_ -match '^Warning OD\d+' })

Write-Host ''
Write-Host '===== BUILD-OPENDREAM SUMMARY ====='
if ($exitCode -eq 0 -and $errors.Count -eq 0) {
    Write-Host "RESULT: CLEAN ($($warnings.Count) warnings)"
} else {
    Write-Host "RESULT: FAILED ($($errors.Count) errors, $($warnings.Count) warnings)"
    $errors | ForEach-Object { Write-Host $_ }
}

if ($warnings.Count -gt 0) {
    Write-Host ''
    Write-Host 'Warnings by category:'
    # Strip the location so identical messages group together; keep the proc
    # name for "X is not implemented" so each missing builtin is its own row.
    $warnings |
        ForEach-Object { ($_ -replace '^Warning (OD\d+) at [^ ]+ ', '$1 ') } |
        Group-Object |
        Sort-Object Count -Descending |
        ForEach-Object { Write-Host ("{0,6}  {1}" -f $_.Count, $_.Name) }
    if ($WarningLines -gt 0) {
        Write-Host ''
        $warnings | Select-Object -First $WarningLines | ForEach-Object { Write-Host $_ }
        if ($warnings.Count -gt $WarningLines) {
            Write-Host "... and $($warnings.Count - $WarningLines) more (see log)"
        }
    }
}
Write-Host "Output: aurorastation.json"
Write-Host "Full log: $LogFile"
Write-Host '==================================='
Write-Host ''

if ($exitCode -eq 0 -and $errors.Count -eq 0) { exit 0 } else { exit 1 }
