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

    With -Client a player download is made for people who do not use the SS14
    launcher (the game's icons, sounds and interface are streamed by the server
    at connect, so this is the engine client only, which changes rarely):

      <Output>\client\                      the folder a player unzips and keeps
        FS13.Login.exe (+ .dll, .json)      the sign-in tool (tools\auth\FS13.Login)
        fs13-login.txt                      AUTH = your account service (PUBLIC_URL of
                                            config\authconfig.txt), SERVER = -GameServer,
                                            CLIENT_URL = -ClientUrl (where updates come from)
        README.txt                          what to do, in player words
        client\                             the engine client laid out as in a source checkout:
          bin\Content.Client\               OpenDreamClient.exe and the engine
          Resources\, RobustToolbox\Resources\  the engine's own resources
          client-version.txt                "fs13-<engine commit>", compared with the
                                            server's build.fork_id by FS13.Login
      <Output>\fs13-client-<rid>.zip        the whole folder above: the first download
      <Output>\fs13-client-update-<rid>.zip client\ only: what CLIENT_URL should serve;
                                            FS13.Login swaps it in when the server reports a
                                            newer build

    The server package's start scripts pass --cvar build.fork_id=fs13-<engine commit>
    for the same engine checkout, which is what makes that comparison work.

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

.PARAMETER ClientPlatform
    Runtime of the player download: win-x64 (default) or linux-x64.

.PARAMETER GameServer
    host:port written into the client package's fs13-login.txt as the default
    server, so players only type their password. Optional.

.PARAMETER ClientUrl
    Where you will host fs13-client-update-<rid>.zip (for example a GitHub
    release asset URL). Written into fs13-login.txt as CLIENT_URL; without it
    FS13.Login never updates the client on its own. Optional.

.EXAMPLE
    .\export-opendream.ps1
    .\export-opendream.ps1 -Platform linux-x64 -Output D:\deploy\fs13-od
    .\export-opendream.ps1 -Client -GameServer play.example.org:1212 -ClientUrl https://github.com/you/Frontier-Station-13/releases/latest/download/fs13-client-update-win-x64.zip
#>
param(
    [string]$Output = '',
    [ValidateSet('win-x64', 'linux-x64')]
    [string]$Platform = 'win-x64',
    [switch]$SkipEngine,
    [switch]$Client,
    [ValidateSet('win-x64', 'linux-x64')]
    [string]$ClientPlatform = 'win-x64',
    [string]$GameServer = '',
    [string]$ClientUrl = ''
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

function Add-ClientBranding {
    # Frontier Station 13's window title, taskbar icon set and loading logo, from tools\branding
    # (replace tools\branding\logo.png with the real logo; make_icons.py derives everything else).
    param([string]$ResourcesDir)
    $python = Get-Command python -ErrorAction SilentlyContinue
    if (-not $python) { $python = Get-Command python3 -ErrorAction SilentlyContinue }
    if (-not $python) { throw 'python (with Pillow) is needed for the client branding: pip install pillow' }
    & $python.Source -I (Join-Path $RepoRoot 'tools\branding\make_icons.py') (Join-Path $RepoRoot 'tools\branding\logo.png') $ResourcesDir
    if ($LASTEXITCODE -ne 0) { throw 'tools\branding\make_icons.py failed' }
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
# Launcher players get the client from this zip, so it carries the branding too.
$aczZip = Join-Path $serverDir 'Content.Client.zip'
if (Test-Path $aczZip) {
    Write-Host '>>> Branding Content.Client.zip (what the SS14 launcher downloads from this server)'
    $aczWork = Join-Path $Output 'acz-branding'
    if (Test-Path $aczWork) { Remove-Item -Recurse -Force $aczWork }
    Expand-Archive -Path $aczZip -DestinationPath $aczWork -Force
    Add-ClientBranding -ResourcesDir $aczWork
    Remove-Item $aczZip -Force
    Compress-Archive -Path (Join-Path $aczWork '*') -DestinationPath $aczZip -Force
    Remove-Item -Recurse -Force $aczWork
}
# The engine commit this package was built from: the server advertises it (build.fork_id) and
# the client package carries it (client-version.txt), so FS13.Login can tell when they differ.
$engineStamp = 'unknown'
$engineForStamp = Find-EngineSource
if ($engineForStamp) {
    $sha = (git -C $engineForStamp rev-parse --short HEAD 2>$null)
    if ($sha) { $engineStamp = $sha.Trim() }
}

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
foreach ($secret in @('dbconfig.txt', 'central_dbconfig.txt', 'central_dbconfig_admin.txt', 'api_token.txt', 'authconfig.txt', 'auth_dbconfig.txt')) {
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
    $clientOut  = Join-Path $Output 'client'          # the folder a player keeps
    $clientTree = Join-Path $clientOut 'client'       # the engine client inside it (what updates replace)
    if (Test-Path $clientOut) { Remove-Item -Recurse -Force $clientOut }
    New-Item -ItemType Directory -Force -Path $clientTree | Out-Null

    # Same recipe as the engine's own package tool: a FULL_RELEASE build mounts Resources\ next
    # to the executable and loads the content assemblies from Resources\Assemblies\, so the
    # folder is self-describing and runs from anywhere.
    Write-Host ">>> Publishing the engine client ($ClientPlatform, FULL_RELEASE) from $engineSrc"
    Push-Location $engineSrc
    try {
        & $dotnet publish OpenDreamClient/OpenDreamClient.csproj -c Release -r $ClientPlatform --self-contained false /p:FullRelease=True -o $clientTree -nodeReuse:false
        if ($LASTEXITCODE -ne 0) { throw "dotnet publish OpenDreamClient failed ($LASTEXITCODE)" }
        # The runtime-specific publish also leaves bin\Content.Client\<rid>\; a source-tree client mounts
        # bin\Content.Client recursively and then finds the content assemblies twice and refuses to start.
        $leftover = Join-Path $PWD "bin\Content.Client\$ClientPlatform"
        if (Test-Path $leftover) { Remove-Item -Recurse -Force $leftover }
        # Resources\ = the engine's own (RobustToolbox\Resources) plus OpenDream's, merged, as the engine expects.
        foreach ($resourceDir in @('RobustToolbox\Resources', 'Resources')) {
            & robocopy $resourceDir (Join-Path $clientTree 'Resources') /E /NFL /NDL /NJH /NJS /NP | Out-Null
            if ($LASTEXITCODE -ge 8) { throw "robocopy of $resourceDir failed ($LASTEXITCODE)" }
        }
        New-Item -ItemType Directory -Force -Path (Join-Path $clientTree 'Resources\Assemblies') | Out-Null
        foreach ($assembly in @('OpenDreamClient', 'OpenDreamShared')) {
            foreach ($ext in @('dll', 'pdb')) {
                $src = Join-Path $clientTree "$assembly.$ext"
                if (Test-Path $src) { Copy-Item $src (Join-Path $clientTree "Resources\Assemblies\$assembly.$ext") -Force }
            }
        }
        # A runtime-specific publish flattens the native files but drops the embedded browser's
        # cef_resources directory, which the client refuses to start without. Take it from the
        # client build output, else from the NuGet cache the publish just restored into.
        $cefCandidates = @((Join-Path $PWD "bin\Content.Client\runtimes\$ClientPlatform\native\cef_resources"))
        foreach ($cache in @($env:NUGET_PACKAGES, (Join-Path $HOME '.nuget\packages'))) {
            if ($cache -and (Test-Path $cache)) {
                $cefCandidates += Get-ChildItem -Path $cache -Directory -Filter 'robust.natives.cef*' -ErrorAction SilentlyContinue |
                    ForEach-Object { Get-ChildItem -Path $_.FullName -Recurse -Directory -Filter 'cef_resources' -ErrorAction SilentlyContinue } |
                    Where-Object { $_.FullName -like "*$ClientPlatform*" } | ForEach-Object { $_.FullName }
            }
        }
        $cefResources = $cefCandidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
        if (-not $cefResources) { throw "cef_resources not found for $ClientPlatform (build the client once: dotnet build OpenDreamClient/OpenDreamClient.csproj -c Release)" }
        & robocopy $cefResources (Join-Path $clientTree 'cef_resources') /E /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy of cef_resources failed ($LASTEXITCODE)" }
        $engineSha = (git rev-parse --short HEAD).Trim()
    }
    finally { Pop-Location }
    Add-ClientBranding -ResourcesDir (Join-Path $clientTree 'Resources')
    "fs13-$engineSha" | Set-Content -Path (Join-Path $clientTree 'client-version.txt') -Encoding ASCII

    Write-Host '>>> Adding FS13.Login (tools\auth) beside the client folder'
    & $dotnet publish (Join-Path $RepoRoot 'tools\auth\FS13.Login\FS13.Login.csproj') -c Release -r $ClientPlatform --self-contained false -o $clientOut -nodeReuse:false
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
    if ($ClientUrl)  { $loginDefaults += "CLIENT_URL $ClientUrl" } else { $loginDefaults += "#CLIENT_URL https://example.org/fs13-client-update-$ClientPlatform.zip" }
    $loginDefaults | Set-Content -Path (Join-Path $clientOut 'fs13-login.txt') -Encoding ASCII

    @"
Frontier Station 13 -- player download (no launcher needed), built $(Get-Date -Format 'yyyy-MM-dd HH:mm'), client build fs13-$engineSha

  1. Install the .NET $((Get-Content (Join-Path $RepoRoot 'dependencies.sh') | Where-Object { $_ -match 'DOTNET_SDK_VERSION=(\d+)' } | ForEach-Object { $Matches[1] } | Select-Object -First 1)) runtime (free, from Microsoft) if you do not have it.
  2. Run FS13.Login (FS13.Login.exe on Windows, "dotnet FS13.Login.dll" elsewhere).
     The first run asks whether you have a Frontier Station 13 account, a Space
     Station 14 account, or want to create a Frontier Station 13 account, then
     your username and password. It signs you in, remembers that for about a
     month, and starts the game client on the server named in fs13-login.txt.
  3. Your username is your in-game ckey. Keep your password to yourself; the
     game server never sees it, only the account service does.

Updates: the game itself (icons, sounds, interface) comes from the server every
time you connect, so there is nothing to patch for game updates. When the server
has moved to a newer client build, FS13.Login fetches it from the address in
fs13-login.txt (CLIENT_URL) and swaps the client\ folder before starting.

The Space Station 14 launcher works too: set the environment variable
SS14_LAUNCHER_OVERRIDE_AUTH_URL to the account server address (or just use your
SS14 account), then add the game server under direct connect.
"@ | Set-Content -Path (Join-Path $clientOut 'README.txt') -Encoding ASCII

    Write-Host '>>> Zipping the player download and the update package'
    Compress-Archive -Path (Join-Path $clientOut '*') -DestinationPath (Join-Path $Output "fs13-client-$ClientPlatform.zip") -Force
    Compress-Archive -Path (Join-Path $clientTree '*') -DestinationPath (Join-Path $Output "fs13-client-update-$ClientPlatform.zip") -Force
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
:: build.fork_id names the client build this server belongs to; FS13.Login compares it
:: with the player's client\client-version.txt and updates the client when they differ.
cd /d "%~dp0engine\OpenDreamServer_$Platform"
$exe --cvar opendream.json_path="%~dp0game\aurorastation.json" --cvar build.fork_id=fs13-$engineStamp %AUTH_ARGS% %*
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
# build.fork_id names the client build this server belongs to; FS13.Login compares it
# with the player's client/client-version.txt and updates the client when they differ.
HERE="`$(cd "`$(dirname "`${BASH_SOURCE[0]}")" && pwd)"
cd "`$HERE/engine/OpenDreamServer_$Platform"
chmod +x ./$exe 2>/dev/null
./$exe --cvar opendream.json_path="`$HERE/game/aurorastation.json" --cvar build.fork_id=fs13-$engineStamp "`${AUTH_ARGS[@]}" "`$@"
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
