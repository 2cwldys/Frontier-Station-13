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
    central_dbconfig_admin.txt, api_token.txt and authconfig.txt are replaced
    by their config\example\ versions where one exists and dropped otherwise,
    so the host fills in its own. config.txt is copied as-is (review it).

    With -Client a second folder is made for players who do not use the SS14
    launcher:

      <Output>\client\OpenDreamClient\     the engine client (OpenDreamPackageTool --client)
                                           plus FS13.Login (tools\auth), the sign-in tool
                                           that starts it against your account service,
                                           and fs13-login.txt pre-filled with the service
                                           address from config\authconfig.txt (PUBLIC_URL)

.PARAMETER Output
    Package folder. Default: exports\opendream-<yyyyMMdd-HHmm> under the repo
    (exports\ is gitignored).

.PARAMETER Platform
    win-x64 (default) or linux-x64 (server package; the client package is the
    engine's portable build and runs on both with the .NET runtime).

.PARAMETER SkipEngine
    Reuse an engine package already present in <Output>\engine (skips the
    multi-minute engine build).

.PARAMETER Client
    Also build the player download described above.

.PARAMETER GameServer
    host:port written into the client package's fs13-login.txt as the default
    server, so players only type their password. Optional.

.EXAMPLE
    .\export-opendream.ps1
    .\export-opendream.ps1 -Platform linux-x64 -Output D:\deploy\fs13-od
    .\export-opendream.ps1 -Client -GameServer play.example.org:1212
#>
param(
    [string]$Output = '',
    [ValidateSet('win-x64', 'linux-x64')]
    [string]$Platform = 'win-x64',
    [switch]$SkipEngine,
    [switch]$Client,
    [string]$GameServer = ''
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
foreach ($secret in @('dbconfig.txt', 'central_dbconfig.txt', 'central_dbconfig_admin.txt', 'api_token.txt', 'authconfig.txt')) {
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

# ---- 3b. player download: engine client + FS13.Login ----
if ($Client) {
    $engineSrc = Find-EngineSource
    if (-not $engineSrc) {
        throw 'Engine sources not found for the client package (need OpenDreamPackageTool + RobustToolbox). Run: git submodule update --init --recursive, or set OPENDREAM_ENGINE_DIR.'
    }
    $clientOut = Join-Path $Output 'client'
    Write-Host ">>> Packaging the engine client from $engineSrc"
    Push-Location $engineSrc
    try {
        & $dotnet run --project OpenDreamPackageTool -c Release -- --client --configuration Release --output $clientOut
        if ($LASTEXITCODE -ne 0) { throw "OpenDreamPackageTool --client failed ($LASTEXITCODE)" }
    }
    finally { Pop-Location }
    $clientDir = Join-Path $clientOut 'OpenDreamClient'
    if (-not (Test-Path $clientDir)) { throw "Client package not found at $clientDir" }

    Write-Host '>>> Adding FS13.Login (tools\auth) beside the client'
    & $dotnet publish (Join-Path $RepoRoot 'tools\auth\FS13.Login\FS13.Login.csproj') -c Release -o $clientDir -nodeReuse:false
    if ($LASTEXITCODE -ne 0) { throw 'dotnet publish FS13.Login failed' }

    # The service address players sign in against: PUBLIC_URL of this checkout's authconfig.txt.
    $authUrl = ''
    $authConfig = Join-Path $RepoRoot 'config\authconfig.txt'
    if (Test-Path $authConfig) {
        foreach ($line in Get-Content $authConfig) {
            if ($line -match '^\s*PUBLIC_URL\s+(\S+)') { $authUrl = $Matches[1] }
        }
    }
    $loginDefaults = @("# FS13.Login reads these when no --auth / --server is given.")
    if ($authUrl)    { $loginDefaults += "AUTH $authUrl" } else { $loginDefaults += '#AUTH https://auth.example.org/' }
    if ($GameServer) { $loginDefaults += "SERVER $GameServer" } else { $loginDefaults += '#SERVER play.example.org:1212' }
    $loginDefaults | Set-Content -Path (Join-Path $clientDir 'fs13-login.txt') -Encoding ASCII

    @"
Frontier Station 13 -- player download (no launcher needed), built $(Get-Date -Format 'yyyy-MM-dd HH:mm')

  1. Install the .NET $((Get-Content (Join-Path $RepoRoot 'dependencies.sh') | Where-Object { $_ -match 'DOTNET_SDK_VERSION=(\d+)' } | ForEach-Object { $Matches[1] } | Select-Object -First 1)) runtime (free, from Microsoft) if you do not have it.
  2. Run FS13.Login (FS13.Login.exe on Windows, "dotnet FS13.Login.dll" elsewhere).
     First time: FS13.Login --register   to create your account.
     It asks for the account server and game server unless fs13-login.txt
     already names them, signs you in, and starts OpenDreamClient on the server.
  3. Your username is your in-game ckey. Keep your password to yourself; the
     server never sees it, only the account service does.

The Space Station 14 launcher works too: set the environment variable
SS14_LAUNCHER_OVERRIDE_AUTH_URL to the account server address, then add the
game server under direct connect.
"@ | Set-Content -Path (Join-Path $clientOut 'README.txt') -Encoding ASCII
}

# ---- 4. start scripts + README ----
$exe = if ($Platform -eq 'win-x64') { 'Robust.Server.exe' } else { 'Robust.Server' }
@"
@echo off
:: Frontier Station 13 on OpenDream -- start the server.
:: Players join with the SS14 launcher or FS13.Login using this machine's
:: address and port (default 1212); the launcher downloads the matching
:: client from this server.
::
:: AUTH_SERVER: the account service players log in to (scripts\auth-server
:: in the repository, or any Robust-compatible auth server). Empty = the
:: engine's default, Space Station 14's public auth server.
set AUTH_SERVER=
set AUTH_ARGS=
if not "%AUTH_SERVER%"=="" set AUTH_ARGS=--cvar auth.server=%AUTH_SERVER%
cd /d "%~dp0engine\OpenDreamServer_$Platform"
$exe --cvar opendream.json_path="%~dp0game\aurorastation.json" %AUTH_ARGS% %*
"@ | Set-Content -Path (Join-Path $Output 'start-server.bat') -Encoding ASCII

@"
#!/usr/bin/env bash
# Frontier Station 13 on OpenDream -- start the server.
# Players join with the SS14 launcher or FS13.Login using this machine's
# address and port (default 1212); the launcher downloads the matching
# client from this server.
#
# AUTH_SERVER: the account service players log in to (scripts/auth-server.sh
# in the repository, or any Robust-compatible auth server). Empty = the
# engine's default, Space Station 14's public auth server.
AUTH_SERVER="`${AUTH_SERVER:-}"
AUTH_ARGS=()
[ -n "`$AUTH_SERVER" ] && AUTH_ARGS=(--cvar "auth.server=`$AUTH_SERVER")
HERE="`$(cd "`$(dirname "`${BASH_SOURCE[0]}")" && pwd)"
cd "`$HERE/engine/OpenDreamServer_$Platform"
chmod +x ./$exe 2>/dev/null
./$exe --cvar opendream.json_path="`$HERE/game/aurorastation.json" "`${AUTH_ARGS[@]}" "`$@"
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
  4. Accounts: by default players log in with Space Station 14 accounts. To run
     your own account service instead (the repository's tools\auth, started by
     scripts\auth-server), set AUTH_SERVER at the top of start-server.bat/.sh to
     its address and give players the client download made with
     export-opendream.ps1 -Client (or tell them to point the SS14 launcher at it).

WHAT PLAYERS NEED
  Either the Space Station 14 launcher (direct connect to this server's address and
  port; the launcher fetches the client from the server itself), or the player
  download from export-opendream.ps1 -Client (FS13.Login + the client, no launcher,
  logs in against your account service). BYOND's Dream Seeker cannot connect to
  an OpenDream server.

LICENSES
  See game\THIRD_PARTY_LICENSES.md and game\LICENSE (AGPL-3.0). The engine is MIT;
  its own notices are inside engine\.
"@ | Set-Content -Path (Join-Path $Output 'README.txt') -Encoding ASCII

Write-Host ''
Write-Host '===== EXPORT-OPENDREAM SUMMARY ====='
Write-Host "Package:   $Output"
Write-Host "Engine:    $serverDir"
Write-Host "Game:      $gameOut  (aurorastation.json + runtime resources, secrets replaced by examples)"
if ($Client) { Write-Host "Players:   $(Join-Path $Output 'client')  (OpenDreamClient + FS13.Login + fs13-login.txt + README.txt)" }
Write-Host "Start:     start-server.bat / start-server.sh"
Write-Host '===================================='
