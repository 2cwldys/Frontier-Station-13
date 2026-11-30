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
        start-server.bat / start-server.sh   runs the server on the game, and the
                                             Discord status bot beside it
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
    so the host fills in its own. config\discord_status_bot.json (the Discord
    bot's token) is dropped. config.txt is copied as-is (review it).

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
    Package folder. Default: dist\fs13-server-<platform> in this repository
    (dist\ is gitignored; each run replaces the folder).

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
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $Output) {
    $Output = Join-Path $RepoRoot "dist\fs13-server-$Platform"
}

# dotnet: the pinned SDK, installed or downloaded into .dotnet\ (scripts\opendream\opendream-env.ps1).
. (Join-Path $PSScriptRoot 'opendream-env.ps1')
function Find-Dotnet {
    try { return (Get-OpenDreamDotnet) } catch { Write-Host "ERROR: $($_.Exception.Message)"; return $null }
}

function Find-EngineSource {
    try { return (Get-OpenDreamEngineSource) } catch { Write-Host "ERROR: $($_.Exception.Message)"; return $null }
}

function Add-ClientBranding {
    # Frontier Station 13's window title, taskbar icons and loading logo: tools\branding\generated,
    # laid out like the client's Resources folder (regenerate with tools\branding\make_icons.py).
    param([string]$ResourcesDir)
    & robocopy (Join-Path $RepoRoot 'tools\branding\generated') $ResourcesDir /E /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw 'copying tools\branding\generated failed' }
    $global:LASTEXITCODE = 0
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
# The Discord status bot's config holds this machine's bot token, and its presence is what makes
# start-server start the bot: dropped, so a host sets up its own bot from config\example\.
$botConfig = Join-Path $gameOut 'config\discord_status_bot.json'
if (Test-Path $botConfig) {
    Remove-Item $botConfig -Force
    Write-Host '    config\discord_status_bot.json -> removed (it holds the bot token; the host makes its own from config\example\)'
}
# Nothing from this checkout's live data belongs in a package.
Remove-Item -Recurse -Force (Join-Path $gameOut 'data') -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $gameOut 'data') | Out-Null

# ---- 3b. player download: the same package make-client-package.ps1 builds into dist\ ----
if ($Client) {
    & (Join-Path $PSScriptRoot 'make-client-package.ps1') -Platform $ClientPlatform -GameServer $GameServer -ClientUrl $ClientUrl -OutDir $Output
    if ($LASTEXITCODE -ne 0) { throw 'make-client-package.ps1 failed' }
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
:: AUTH_SERVER: the account service players log in to (scripts\opendream\auth-server
:: in the repository, or any Robust-compatible auth server). Empty = the
:: engine's default, Space Station 14's public auth server.
set AUTH_SERVER=
set AUTH_ARGS=
if not "%AUTH_SERVER%"=="" set AUTH_ARGS=--cvar auth.server=%AUTH_SERVER%
:: The Discord status bot (game\scripts\discord_status_bot.py) is started just before the
:: server and stopped when it exits; discord-bot.ps1 says why when it starts none.
set "DISCORD_BOT=%~dp0game\scripts\opendream\discord-bot.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%DISCORD_BOT%" -Action Start
set "DISCORD_BOT_STARTED=%ERRORLEVEL%"
:: build.fork_id names the client build this server belongs to; FS13.Login compares it
:: with the player's client\client-version.txt and updates the client when they differ.
cd /d "%~dp0engine\OpenDreamServer_$Platform"
$exe --cvar opendream.json_path="%~dp0game\aurorastation.json" --cvar build.fork_id=fs13-$engineStamp %AUTH_ARGS% %*
set "SERVER_EXIT=%ERRORLEVEL%"
if "%DISCORD_BOT_STARTED%"=="0" powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%DISCORD_BOT%" -Action Stop
exit /b %SERVER_EXIT%
"@ | Set-Content -Path (Join-Path $Output 'start-server.bat') -Encoding ASCII

# start-server.sh's Discord status bot block: bash as written, no PowerShell expansion.
$discordBotSh = @'
# The Discord status bot (game/scripts/discord_status_bot.py) is started just before the server,
# as the game itself does on BYOND, and stopped when this script exits. It starts only with
# game/config/discord_status_bot.json present and DISCORD_STATUS_BOT_AUTOSTART defined in
# game/code/_compile_options.dm, and not while another copy runs on this machine; a --managed bot
# left running by an earlier start of this server is stopped first.
BOT_DIR="$HERE/game"
BOT_PIDFILE="$BOT_DIR/data/discord_status_bot.pid"
BOT_LOCKFILE="$BOT_DIR/data/discord_status_bot.lock"
BOT_PID=""
if [ ! -f "$BOT_DIR/config/discord_status_bot.json" ]; then
    echo "Discord status bot: no game/config/discord_status_bot.json -- not starting."
elif ! grep -Eq '^[[:space:]]*#define[[:space:]]+DISCORD_STATUS_BOT_AUTOSTART([[:space:]]|$)' "$BOT_DIR/code/_compile_options.dm" 2>/dev/null; then
    echo "Discord status bot: DISCORD_STATUS_BOT_AUTOSTART is not defined in game/code/_compile_options.dm -- not starting."
elif ! command -v python3 >/dev/null 2>&1; then
    echo "Discord status bot: python3 not found (Python with discord.py is needed) -- not starting."
else
    OLD_PID="$(cat "$BOT_PIDFILE" 2>/dev/null)"
    if [ -n "$OLD_PID" ] && [ -r "/proc/$OLD_PID/cmdline" ] && tr '\0' ' ' < "/proc/$OLD_PID/cmdline" | grep -q 'discord_status_bot\.py.*--managed'; then
        kill "$OLD_PID" 2>/dev/null; sleep 1; kill -9 "$OLD_PID" 2>/dev/null
        echo "Discord status bot: stopped PID $OLD_PID, left running by an earlier start of this server."
    fi
    if pgrep -f 'discord_status_bot\.py' >/dev/null 2>&1; then
        echo "Discord status bot: another copy is running on this machine -- not starting a second one."
    else
        rm -f "$BOT_PIDFILE" "$BOT_LOCKFILE"
        mkdir -p "$BOT_DIR/data"
        nohup python3 "$BOT_DIR/scripts/discord_status_bot.py" --managed --engine opendream >> "$BOT_DIR/data/discord_status_bot.log" 2>&1 &
        BOT_PID=$!
        echo "Discord status bot: launch requested. Check game/data/discord_status_bot.log for whether it connected."
    fi
fi
stop_discord_bot() {
    [ -n "$BOT_PID" ] || return 0
    kill "$BOT_PID" 2>/dev/null && echo "Discord status bot: stopped PID $BOT_PID."
    for f in "$BOT_PIDFILE" "$BOT_LOCKFILE"; do
        [ "$(cat "$f" 2>/dev/null)" = "$BOT_PID" ] && rm -f "$f"
    done
    return 0
}
trap stop_discord_bot EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
'@

@"
#!/usr/bin/env bash
# Frontier Station 13 on OpenDream -- start the server.
# Players join with the SS14 launcher or FS13.Login using this machine's
# address and port (default 1212); the launcher downloads the matching
# client from this server.
#
# AUTH_SERVER: the account service players log in to (scripts/opendream/auth-server.sh
# in the repository, or any Robust-compatible auth server). Empty = the
# engine's default, Space Station 14's public auth server.
AUTH_SERVER="`${AUTH_SERVER:-}"
AUTH_ARGS=()
[ -n "`$AUTH_SERVER" ] && AUTH_ARGS=(--cvar "auth.server=`$AUTH_SERVER")
HERE="`$(cd "`$(dirname "`${BASH_SOURCE[0]}")" && pwd)"
$discordBotSh
# build.fork_id names the client build this server belongs to; FS13.Login compares it
# with the player's client/client-version.txt and updates the client when they differ.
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
     scripts\opendream\auth-server), set AUTH_SERVER at the top of start-server.bat/.sh to
     its address and give players the client download made with
     export-opendream.ps1 -Client (or tell them to point the SS14 launcher at it).
  5. Discord status bot (optional): copy game\config\example\discord_status_bot.json to
     game\config\discord_status_bot.json and put your bot's token in it. start-server.bat/.sh
     then start the bot just before the server and stop it when the server exits. It needs
     Python 3 with discord.py (pip install discord.py) and runs on this machine: OpenDream
     answers its status queries on 127.0.0.1 only. This package carries no bot token.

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
if ($Client) { Write-Host "Players:   $(Join-Path $Output "fs13-client-$ClientPlatform.zip")  (the player download)" }
Write-Host "Start:     start-server.bat / start-server.sh"
Write-Host '===================================='
