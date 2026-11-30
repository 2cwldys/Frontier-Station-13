<#
.SYNOPSIS
    Produces a self-contained, deployable OpenDream server package of this game.

.DESCRIPTION
    Everything a host machine needs, in one folder, with nothing from this
    checkout's working state leaking into it:

      <Output>\
        engine\OpenDreamServer_<platform>\   the published engine server
                                             (Robust.Server + OpenDream runtime
                                             + Content.Client.zip, so the SS14
                                             launcher downloads the matching
                                             client straight from this server:
                                             "hybrid ACZ")
        game\                                the game: compiled aurorastation.json
                                             plus every runtime resource it loads
                                             from disk (icons, sounds, maps, html,
                                             tgui bundles, interface, config, ...)
                                             and rust_g64.dll / librust_g64.so
        start-server.bat / start-server.sh   runs the server on the game
        README.txt                           what this is, how to start it, what
                                             to tell players

    Steps: (1) `OpenDreamPackageTool --server --hybrid-acz` from the engine
    sources (engine\ submodule with RobustToolbox initialized, or a sibling
    checkout) -- this builds and publishes the engine, so it takes a few
    minutes; (2) build-opendream.ps1 -CompileOnly for a fresh
    aurorastation.json; (3) copy the game tree minus development-only folders.

    Credentials never ship: config\dbconfig.txt, central_dbconfig.txt,
    central_dbconfig_admin.txt and api_token.txt are replaced by their
    config\example\ versions where one exists and dropped otherwise, so the
    host fills in its own. config.txt is copied as-is (review it).

.PARAMETER Output
    Package folder. Default: exports\opendream-<yyyyMMdd-HHmm> under the repo
    (exports\ is gitignored).

.PARAMETER Platform
    win-x64 (default) or linux-x64.

.PARAMETER SkipEngine
    Reuse an engine package already present in <Output>\engine (skips the
    multi-minute engine build).

.EXAMPLE
    .\export-opendream.ps1
    .\export-opendream.ps1 -Platform linux-x64 -Output D:\deploy\fs13-od
#>
param(
    [string]$Output = '',
    [ValidateSet('win-x64', 'linux-x64')]
    [string]$Platform = 'win-x64',
    [switch]$SkipEngine
)

$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $Output) {
    $Output = Join-Path $RepoRoot ("exports\opendream-" + (Get-Date -Format 'yyyyMMdd-HHmm'))
}

function Find-Dotnet {
    if ($env:DOTNET_EXE -and (Test-Path $env:DOTNET_EXE)) { return $env:DOTNET_EXE }
    if ($env:DOTNET_ROOT) {
        $candidate = Join-Path $env:DOTNET_ROOT 'dotnet.exe'
        if (Test-Path $candidate) { return $candidate }
    }
    $sibling = Join-Path (Split-Path $RepoRoot -Parent) 'dotnet\dotnet.exe'
    if (Test-Path $sibling) { return $sibling }
    $onPath = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }
    return $null
}

function Find-EngineSource {
    # Needs the package tool AND the RobustToolbox submodule sources.
    $dirs = @()
    if ($env:OPENDREAM_ENGINE_DIR) { $dirs += $env:OPENDREAM_ENGINE_DIR }
    $dirs += (Join-Path $RepoRoot 'engine')
    $dirs += (Join-Path (Split-Path $RepoRoot -Parent) 'Frontier-Station-13-OpenDream')
    $dirs += (Join-Path (Split-Path $RepoRoot -Parent) 'OpenDream')
    foreach ($dir in $dirs) {
        if ((Test-Path (Join-Path $dir 'OpenDreamPackageTool\OpenDreamPackageTool.csproj')) -and
            (Test-Path (Join-Path $dir 'RobustToolbox\Robust.Server\Robust.Server.csproj'))) {
            return (Resolve-Path $dir).Path
        }
    }
    return $null
}

$dotnet = Find-Dotnet
if (-not $dotnet) { throw 'dotnet not found. Install the .NET SDK pinned in dependencies.sh (DOTNET_SDK_VERSION), or set DOTNET_ROOT / DOTNET_EXE.' }

New-Item -ItemType Directory -Force -Path $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$engineOut = Join-Path $Output 'engine'
$gameOut   = Join-Path $Output 'game'
Write-Host ">>> Export folder: $Output"

# ---- 1. engine package ----
if (-not $SkipEngine) {
    $engineSrc = Find-EngineSource
    if (-not $engineSrc) {
        throw 'Engine sources not found (need OpenDreamPackageTool + RobustToolbox). Run: git submodule update --init --recursive, or set OPENDREAM_ENGINE_DIR.'
    }
    Write-Host ">>> Packaging engine ($Platform, hybrid ACZ) from $engineSrc -- this builds the engine and takes a few minutes"
    Push-Location $engineSrc
    try {
        & $dotnet run --project OpenDreamPackageTool -c Release -- --server --hybrid-acz --configuration Release --platform $Platform --output $engineOut
        if ($LASTEXITCODE -ne 0) { throw "OpenDreamPackageTool failed ($LASTEXITCODE)" }
    }
    finally { Pop-Location }
} else {
    Write-Host '>>> -SkipEngine: reusing the engine package already in the export folder'
}
$serverDir = Join-Path $engineOut "OpenDreamServer_$Platform"
if (-not (Test-Path $serverDir)) { throw "Engine package not found at $serverDir" }

# ---- 2. compile the game ----
Write-Host '>>> Compiling the game for OpenDream'
& (Join-Path $PSScriptRoot 'build-opendream.ps1') -CompileOnly
if ($LASTEXITCODE -ne 0) { throw 'build-opendream.ps1 failed' }
if (-not (Test-Path (Join-Path $RepoRoot 'aurorastation.json'))) { throw 'aurorastation.json missing after compile' }

# ---- 3. game tree ----
Write-Host '>>> Copying the game tree'
if (Test-Path $gameOut) { Remove-Item -Recurse -Force $gameOut }
New-Item -ItemType Directory -Force -Path $gameOut | Out-Null
# Development-only or BYOND-only material that the running server never reads.
$excludeDirs = @('.git', '.github', '.vscode', 'engine', 'exports', 'node_modules', 'tools', 'SQL', 'backups', 'shards', 'tgui\node_modules', 'tgui\packages', 'tgui\docs')
$excludeFiles = @('*.dmb', '*.rsc', '*.dme', '*.pdb', '*.lk', '*.log', 'bapi.dll', 'tracy-disk.dll', 'libprof-disk.so', 'rust_g.dll', 'librust_g.so')
$robocopyArgs = @($RepoRoot, $gameOut, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1')
$robocopyArgs += '/XD'
$robocopyArgs += ($excludeDirs | ForEach-Object { Join-Path $RepoRoot $_ })
$robocopyArgs += '/XF'
$robocopyArgs += $excludeFiles
& robocopy @robocopyArgs | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE)" }

# Credentials never leave this machine: replace the per-host secret files with
# their examples (or drop them) so the host fills in its own.
foreach ($secret in @('dbconfig.txt', 'central_dbconfig.txt', 'central_dbconfig_admin.txt', 'api_token.txt')) {
    $target  = Join-Path $gameOut "config\$secret"
    $example = Join-Path $RepoRoot "config\example\$secret"
    if (Test-Path $example) {
        Copy-Item $example $target -Force
        Write-Host "    config\$secret -> replaced with config\example\$secret"
    } elseif (Test-Path $target) {
        Remove-Item $target -Force
        Write-Host "    config\$secret -> removed (no example to substitute; the host creates its own)"
    }
}
# Nothing from this checkout's live data belongs in a package.
Remove-Item -Recurse -Force (Join-Path $gameOut 'data') -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $gameOut 'data') | Out-Null

# ---- 4. start scripts + README ----
$exe = if ($Platform -eq 'win-x64') { 'Robust.Server.exe' } else { 'Robust.Server' }
@"
@echo off
:: Frontier Station 13 on OpenDream -- start the server.
:: Players join with the SS14 launcher using this machine's address and port
:: (default 1212); the launcher downloads the matching client from this server.
cd /d "%~dp0engine\OpenDreamServer_$Platform"
$exe --cvar opendream.json_path="%~dp0game\aurorastation.json" %*
"@ | Set-Content -Path (Join-Path $Output 'start-server.bat') -Encoding ASCII

@"
#!/usr/bin/env bash
# Frontier Station 13 on OpenDream -- start the server.
# Players join with the SS14 launcher using this machine's address and port
# (default 1212); the launcher downloads the matching client from this server.
HERE="`$(cd "`$(dirname "`${BASH_SOURCE[0]}")" && pwd)"
cd "`$HERE/engine/OpenDreamServer_$Platform"
chmod +x ./$exe 2>/dev/null
./$exe --cvar opendream.json_path="`$HERE/game/aurorastation.json" "`$@"
"@ -replace "`r`n", "`n" | Set-Content -Path (Join-Path $Output 'start-server.sh') -Encoding ASCII -NoNewline

@"
Frontier Station 13 -- OpenDream server package ($Platform), built $(Get-Date -Format 'yyyy-MM-dd HH:mm')

WHAT THIS IS
  engine\OpenDreamServer_$Platform\  the OpenDream engine server (MIT) with the matching client
                                    bundled as Content.Client.zip (hybrid ACZ)
  game\                             Frontier Station 13 (AGPL-3.0): compiled aurorastation.json
                                    and every resource the server loads at runtime
  start-server.bat / .sh            starts the server on the game

BEFORE FIRST START
  1. game\config\dbconfig.txt: point it at your MariaDB/MySQL (the FS13 database
     scripts in the repository set that up; this package ships the example file only).
  2. game\config\config.txt: review SERVERNAME, ports, SQL_ENABLED and, for a server
     that shares characters with others, CENTRAL_SQL_ENABLED / central_dbconfig.txt.
  3. The host needs the .NET runtime version this engine was built with (see
     engine\OpenDreamServer_$Platform\*.runtimeconfig.json).

WHAT PLAYERS NEED
  Nothing to install beyond the Space Station 14 launcher: they add this server's
  address and port (direct connect) and the launcher fetches the client from the
  server itself. BYOND's Dream Seeker cannot connect to an OpenDream server.

LICENSES
  See game\THIRD_PARTY_LICENSES.md and game\LICENSE (AGPL-3.0). The engine is MIT;
  its own notices are inside engine\.
"@ | Set-Content -Path (Join-Path $Output 'README.txt') -Encoding ASCII

Write-Host ''
Write-Host '===== EXPORT-OPENDREAM SUMMARY ====='
Write-Host "Package:   $Output"
Write-Host "Engine:    $serverDir"
Write-Host "Game:      $gameOut  (aurorastation.json + runtime resources, secrets replaced by examples)"
Write-Host "Start:     start-server.bat / start-server.sh"
Write-Host '===================================='
