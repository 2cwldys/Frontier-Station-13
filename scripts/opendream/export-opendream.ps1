<#
.SYNOPSIS
    Produces a self-contained, deployable OpenDream server package of this game.

.DESCRIPTION
    Everything a host machine needs, in one folder, with nothing from this
    checkout's working state leaking into it:

      <Output>\
        dotnet\                              the .NET runtime (ASP.NET Core runtime,
                                             which includes the base runtime) the
                                             engine and the account service run on:
                                             the host installs nothing
        auth\                                the account service (tools\auth\FS13.Auth)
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
        start-auth.bat / start-auth.sh       runs the account service
        auth-admin.bat / auth-admin.sh       adds, lists, locks accounts
        README.txt                           what this is, how to start it, what
                                             to tell players

    Steps: (1) `OpenDreamPackageTool --server --hybrid-acz` from the engine
    sources (engine\ submodule with RobustToolbox initialized, or a sibling
    checkout) -- this builds and publishes the engine, so it takes a few
    minutes; the .NET runtime is downloaded (once, kept in .dotnet\redist\,
    checked against Microsoft's SHA-512) and FS13.Auth is published;
    (2) build-opendream.ps1 -CompileOnly for a fresh aurorastation.json;
    (3) copy the game tree minus development-only folders.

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
        config.ini                          AUTH = your account service (PUBLIC_URL of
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
    (dist\ is gitignored; each run replaces the folder). With -Platform all,
    the folder that gets one fs13-server-<platform> folder per platform.

.PARAMETER Platform
    all (default: win-x64 and linux-x64, the game compiled once), win-x64 or
    linux-x64.

.PARAMETER SkipEngine
    Reuse an engine package already present in <Output>\engine (skips the
    multi-minute engine build).

.PARAMETER NoCompile
    Package aurorastation.json from the last compile instead of compiling first.

.PARAMETER Client
    Also build the player download described above.

.PARAMETER ClientPlatform
    Runtime of the player download: win-x64 (default) or linux-x64.

.PARAMETER GameServer
    host:port written into the client package's config.ini as the default
    server, so players only type their password. Optional.

.PARAMETER ClientUrl
    Where you will host fs13-client-update-<rid>.zip (for example a GitHub
    release asset URL). Written into config.ini as CLIENT_URL; without it
    FS13.Login never updates the client on its own. Optional.

.EXAMPLE
    .\export-opendream.ps1
    .\export-opendream.ps1 -NoCompile
    .\export-opendream.ps1 -Platform linux-x64 -Output D:\deploy\fs13-od
    .\export-opendream.ps1 -Client -GameServer play.example.org:1212 -ClientUrl https://github.com/you/Frontier-Station-13/releases/latest/download/fs13-client-update-win-x64.zip
#>
param(
    [string]$Output = '',
    [ValidateSet('all', 'win-x64', 'linux-x64')]
    [string]$Platform = 'all',
    [switch]$SkipEngine,
    [switch]$NoCompile,
    [switch]$Client,
    [ValidateSet('win-x64', 'linux-x64')]
    [string]$ClientPlatform = 'win-x64',
    [string]$GameServer = '',
    [string]$ClientUrl = ''
)

$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

. (Join-Path $PSScriptRoot 'opendream-env.ps1')
# One heavy job at a time, four threads, idle priority (Invoke-HeavyJob, opendream-env.ps1).
$heavy = Invoke-HeavyJob $PSCommandPath $PSBoundParameters 'export-opendream'; if ($null -ne $heavy) { exit $heavy }

# all: one package per platform, the game compiled once (for the first).
if ($Platform -eq 'all') {
    $first = $true
    foreach ($rid in @('win-x64', 'linux-x64')) {
        $sub = @{ Platform = $rid; SkipEngine = $SkipEngine; NoCompile = ($NoCompile -or -not $first) }
        if ($Output) { $sub.Output = Join-Path $Output "fs13-server-$rid" }
        if ($Client -and $first) {
            $sub.Client = $true; $sub.ClientPlatform = $ClientPlatform; $sub.GameServer = $GameServer; $sub.ClientUrl = $ClientUrl
        }
        & $PSCommandPath @sub
        $first = $false
    }
    exit 0
}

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
    finally {
        # The package tool builds for $Platform into the same bin\Content.Server and bin\Content.Client folders
        # this checkout runs from (run-opendream, opendream-connect), leaving them without their runtimeconfig.json:
        # build them again the ordinary way so packaging never breaks the local server and client.
        Write-Host '>>> Rebuilding the local engine (bin\Content.Server, bin\Content.Client) after packaging'
        foreach ($project in 'OpenDreamServer\OpenDreamServer.csproj', 'OpenDreamClient\OpenDreamClient.csproj') {
            & $dotnet build $project -c Release -nodeReuse:false /v:q | Out-Host
            if ($LASTEXITCODE -ne 0) { Write-Host "WARNING: rebuilding $project failed ($LASTEXITCODE); run scripts\opendream\build-opendream.ps1 -BuildEngine" }
        }
        Pop-Location
    }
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

if (-not (Test-Path (Join-Path $serverDir 'Robust.Server.dll'))) { throw "Robust.Server.dll not found in $serverDir" }

# ---- 1b. .NET runtime ----
# The engine server is published framework-dependent and FS13.Auth is an ASP.NET Core program, so the
# package carries the ASP.NET Core runtime (it includes the base .NET runtime) for this platform, in
# the version the SDK building this package runs on: the package runs what was built here.
$runtimeOptions = (Get-Content (Join-Path $serverDir 'Robust.Server.runtimeconfig.json') -Raw | ConvertFrom-Json).runtimeOptions
$engineFramework = if ($runtimeOptions.framework) { $runtimeOptions.framework.version } else { @($runtimeOptions.frameworks)[0].version }
$band = ($engineFramework -split '\.')[0..1] -join '.'
$runtimeVersion = & $dotnet --list-runtimes |
    Where-Object { $_ -match '^Microsoft\.AspNetCore\.App (\d+\.\d+\.\d+) ' } |
    ForEach-Object { $Matches[1] } |
    Where-Object { $_.StartsWith("$band.") } |
    Sort-Object { [version]$_ } | Select-Object -Last 1
if (-not $runtimeVersion) { throw "The .NET SDK in use ($dotnet) has no ASP.NET Core $band runtime to match the engine (framework $engineFramework)." }
$runtimeExt = if ($Platform -eq 'win-x64') { 'zip' } else { 'tar.gz' }
$runtimeName = "aspnetcore-runtime-$runtimeVersion-$Platform.$runtimeExt"
$redistDir = Join-Path $RepoRoot '.dotnet\redist'
$runtimeArchive = Join-Path $redistDir $runtimeName
# Microsoft's release list gives every file's SHA-512: a download that does not match is never used.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$releases = Invoke-RestMethod -UseBasicParsing "https://builds.dotnet.microsoft.com/dotnet/release-metadata/$band/releases.json"
$runtimeFile = $releases.releases | ForEach-Object { $_.'aspnetcore-runtime' } |
    Where-Object { $_ -and $_.version -eq $runtimeVersion } | ForEach-Object { $_.files } |
    Where-Object { $_.name -eq "aspnetcore-runtime-$Platform.$runtimeExt" } | Select-Object -First 1
if (-not $runtimeFile) { throw "$runtimeName is not in Microsoft's .NET $band release list." }
if ((Test-Path $runtimeArchive) -and (Get-FileHash $runtimeArchive -Algorithm SHA512).Hash -ne $runtimeFile.hash.ToUpperInvariant()) {
    Remove-Item $runtimeArchive -Force
}
if (-not (Test-Path $runtimeArchive)) {
    New-Item -ItemType Directory -Force -Path $redistDir | Out-Null
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (-not (Test-Path $curl)) { $curl = 'curl.exe' }
    Write-Host ">>> Downloading $runtimeName into .dotnet\redist\ (about 40 MB, once per version and platform)"
    & $curl -L --fail --retry 3 --progress-bar -C - -o "$runtimeArchive.part" $runtimeFile.url
    if ($LASTEXITCODE -ne 0) { throw "Downloading the .NET runtime failed: $($runtimeFile.url) (run again to resume)" }
    if ((Get-FileHash "$runtimeArchive.part" -Algorithm SHA512).Hash -ne $runtimeFile.hash.ToUpperInvariant()) {
        Remove-Item "$runtimeArchive.part" -Force
        throw "$runtimeName does not match the SHA-512 in Microsoft's release list; deleted, run again."
    }
    Move-Item "$runtimeArchive.part" $runtimeArchive -Force
}
$dotnetOut = Join-Path $Output 'dotnet'
if (Test-Path $dotnetOut) { Remove-Item -Recurse -Force $dotnetOut }
New-Item -ItemType Directory -Force -Path $dotnetOut | Out-Null
Write-Host ">>> Unpacking the .NET $runtimeVersion runtime ($Platform)"
if ($runtimeExt -eq 'zip') {
    Expand-Archive -Path $runtimeArchive -DestinationPath $dotnetOut -Force
} else {
    & (Join-Path $env:SystemRoot 'System32\tar.exe') -xzf $runtimeArchive -C $dotnetOut
    if ($LASTEXITCODE -ne 0) { throw "Unpacking $runtimeName failed" }
}

# ---- 1c. account service ----
$authOut = Join-Path $Output 'auth'
if (Test-Path $authOut) { Remove-Item -Recurse -Force $authOut }
Write-Host ">>> Publishing the account service (FS13.Auth, $Platform)"
& $dotnet publish (Join-Path $RepoRoot 'tools\auth\FS13.Auth\FS13.Auth.csproj') -c Release -r $Platform --self-contained false `
    -o $authOut -nodeReuse:false /v:m | Out-Host
if ($LASTEXITCODE -ne 0) { throw "publishing FS13.Auth for $Platform failed (dotnet publish exit $LASTEXITCODE)" }

# ---- 2. compile the game ----
if ($NoCompile) {
    Write-Host '>>> -NoCompile: packaging aurorastation.json from the last compile'
} else {
    Write-Host '>>> Compiling the game for OpenDream'
    & (Join-Path $PSScriptRoot 'build-opendream.ps1') -CompileOnly
    if ($LASTEXITCODE -ne 0) { throw 'build-opendream.ps1 failed' }
}
if (-not (Test-Path (Join-Path $RepoRoot 'aurorastation.json'))) { throw 'aurorastation.json missing: compile first (scripts\opendream\build-opendream.bat)' }
$jsonBuilt = (Get-Item (Join-Path $RepoRoot 'aurorastation.json')).LastWriteTime.ToString('yyyy-MM-dd HH:mm')

# ---- 3. game tree ----
Write-Host '>>> Copying the game tree'
if (Test-Path $gameOut) { Remove-Item -Recurse -Force $gameOut }
New-Item -ItemType Directory -Force -Path $gameOut | Out-Null
# Development-only or BYOND-only material that the running server never reads.
# dist\ holds this package itself (copying it nests the copy inside itself); .dotnet\ is the SDK;
# data\ and tmp\ are this checkout's live data and caches (the server makes its own).
$excludeDirs = @('.git', '.github', '.vscode', '.dotnet', 'dist', 'data', 'tmp', 'bin', 'docker', 'docs', 'rust', 'engine', 'exports', 'node_modules', 'tools', 'SQL', 'backups', 'shards', 'tgui\node_modules', 'tgui\packages', 'tgui\docs')
$excludeFiles = @('*.dmb', '*.rsc', '*.dme', '*.pdb', '*.lk', '*.log', 'bapi.dll', 'tracy-disk.dll', 'libprof-disk.so', 'rust_g.dll', 'librust_g.so')
# The other platform's 64-bit rust_g stays behind.
$rustG = if ($Platform -eq 'win-x64') { 'rust_g64.dll' } else { 'librust_g64.so' }
$excludeFiles += if ($Platform -eq 'win-x64') { 'librust_g64.so' } else { 'rust_g64.dll' }
if (-not (Test-Path (Join-Path $RepoRoot $rustG))) {
    Write-Warning "$rustG is not in the repository: this package's server will run without rust_g (no database, no persistence)."
}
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
@"
@echo off
:: Frontier Station 13 on OpenDream -- start the server.
:: Players join with the SS14 launcher or FS13.Login using this machine's
:: address and port (default 1212); the launcher downloads the matching
:: client from this server.
::
:: AUTH_SERVER: the account service players sign in with.
::   own   (the default) the one in this package (start-auth.bat), at PUBLIC_URL in
::         game\config\authconfig.txt. While its UPSTREAM_SS14 is on it also lets in
::         Space Station 14 accounts.
::   empty Space Station 14's public auth server only.
::   an address, such as https://auth.example.org/, another account service.
set AUTH_SERVER=own
if /i not "%AUTH_SERVER%"=="own" goto :auth_chosen
set AUTH_SERVER=
for /f "tokens=2" %%a in ('findstr /r /c:"^ *PUBLIC_URL " "%~dp0game\config\authconfig.txt"') do set "AUTH_SERVER=%%a"
if "%AUTH_SERVER%"=="" echo WARNING: no PUBLIC_URL line in game\config\authconfig.txt -- Space Station 14 accounts only.
:auth_chosen
set AUTH_ARGS=
if not "%AUTH_SERVER%"=="" if not "%AUTH_SERVER:~-1%"=="/" set "AUTH_SERVER=%AUTH_SERVER%/"
if not "%AUTH_SERVER%"=="" set AUTH_ARGS=--cvar auth.server=%AUTH_SERVER%
if not "%AUTH_SERVER%"=="" echo Account service: %AUTH_SERVER%  (start-auth.bat must be running)
:: The Discord status bot (game\scripts\discord_status_bot.py) is started just before the
:: server and stopped when it exits; discord-bot.ps1 says why when it starts none.
set "DISCORD_BOT=%~dp0game\scripts\opendream\discord-bot.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%DISCORD_BOT%" -Action Start
set "DISCORD_BOT_STARTED=%ERRORLEVEL%"
:: build.fork_id names the client build this server belongs to; FS13.Login compares it
:: with the player's client\client-version.txt and updates the client when they differ.
:: The engine runs on the .NET runtime in dotnet\ beside this file.
cd /d "%~dp0engine\OpenDreamServer_$Platform"
"%~dp0dotnet\dotnet.exe" Robust.Server.dll --cvar opendream.json_path="%~dp0game\aurorastation.json" --cvar build.fork_id=fs13-$engineStamp %AUTH_ARGS% %*
set "SERVER_EXIT=%ERRORLEVEL%"
if "%DISCORD_BOT_STARTED%"=="0" powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%DISCORD_BOT%" -Action Stop
exit /b %SERVER_EXIT%
"@ | Set-Content -Path (Join-Path $Output 'start-server.bat') -Encoding ASCII

# start-server.sh's account service block: bash as written, no PowerShell expansion.
$authSh = @'
# AUTH_SERVER: the account service players sign in with.
#   own   (the default) the one in this package (start-auth.sh), at PUBLIC_URL in
#         game/config/authconfig.txt. While its UPSTREAM_SS14 is on it also lets in
#         Space Station 14 accounts.
#   empty Space Station 14's public auth server only (AUTH_SERVER= ./start-server.sh).
#   an address, such as https://auth.example.org/, another account service.
AUTH_SERVER="${AUTH_SERVER-own}"
if [ "$AUTH_SERVER" = "own" ]; then
    AUTH_SERVER="$(sed -n 's/^[[:space:]]*PUBLIC_URL[[:space:]][[:space:]]*\([^[:space:]]*\).*/\1/p' "$HERE/game/config/authconfig.txt" | tail -n 1)"
    [ -z "$AUTH_SERVER" ] && echo "WARNING: no PUBLIC_URL line in game/config/authconfig.txt -- Space Station 14 accounts only."
fi
AUTH_ARGS=()
if [ -n "$AUTH_SERVER" ]; then
    case "$AUTH_SERVER" in */) ;; *) AUTH_SERVER="$AUTH_SERVER/" ;; esac
    AUTH_ARGS=(--cvar "auth.server=$AUTH_SERVER")
    echo "Account service: $AUTH_SERVER  (start-auth.sh must be running)"
fi
'@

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
HERE="`$(cd "`$(dirname "`${BASH_SOURCE[0]}")" && pwd)"
$authSh
$discordBotSh
# build.fork_id names the client build this server belongs to; FS13.Login compares it
# with the player's client/client-version.txt and updates the client when they differ.
# The engine runs on the .NET runtime in dotnet/ beside this file.
chmod +x "`$HERE/dotnet/dotnet" 2>/dev/null
cd "`$HERE/engine/OpenDreamServer_$Platform"
"`$HERE/dotnet/dotnet" Robust.Server.dll --cvar opendream.json_path="`$HERE/game/aurorastation.json" --cvar build.fork_id=fs13-$engineStamp "`${AUTH_ARGS[@]}" "`$@"
"@ -replace "`r`n", "`n" | Set-Content -Path (Join-Path $Output 'start-server.sh') -Encoding ASCII -NoNewline

# The account service and its account tool, on the same runtime; settings and accounts live in game\.
@'
@echo off
:: Frontier Station 13 account service (FS13.Auth). Players sign in to it with FS13.Login,
:: and the game server checks their sign-in with it. Settings: game\config\authconfig.txt
:: (every line explained there). Accounts are kept in game\data\auth\ unless that file
:: says otherwise. Leave this window open; close it to stop the service.
cd /d "%~dp0game"
"%~dp0dotnet\dotnet.exe" "%~dp0auth\FS13.Auth.dll" serve --config "%~dp0game\config\authconfig.txt" %*
'@ | Set-Content -Path (Join-Path $Output 'start-auth.bat') -Encoding ASCII
@'
@echo off
:: Accounts of the account service (the service may be running):
::   auth-admin add <name> [--password <pw>] [--email <address>]   a password is made up if none is given
::   auth-admin passwd <name> [--password <pw>]
::   auth-admin lock <name>  /  auth-admin unlock <name>
::   auth-admin show <name>  /  auth-admin list
::   auth-admin import-players [--dry-run]   one account per ckey in the game database
::   auth-admin bans list  /  auth-admin bans unban <ban id, name or ip>
::   auth-admin bans add-ip <ip> --reason <text> [--minutes <n>]   the game's bans; with the ban file
::     (BAN_LEGACY_SYSTEM on) restart a running server after a change
cd /d "%~dp0game"
"%~dp0dotnet\dotnet.exe" "%~dp0auth\FS13.Auth.dll" %* --config "%~dp0game\config\authconfig.txt"
'@ | Set-Content -Path (Join-Path $Output 'auth-admin.bat') -Encoding ASCII
@'
#!/usr/bin/env bash
# Frontier Station 13 account service (FS13.Auth). Players sign in to it with FS13.Login,
# and the game server checks their sign-in with it. Settings: game/config/authconfig.txt
# (every line explained there). Accounts are kept in game/data/auth/ unless that file
# says otherwise. Stop it with Ctrl+C.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
chmod +x "$HERE/dotnet/dotnet" 2>/dev/null
cd "$HERE/game"
exec "$HERE/dotnet/dotnet" "$HERE/auth/FS13.Auth.dll" serve --config "$HERE/game/config/authconfig.txt" "$@"
'@ -replace "`r`n", "`n" | Set-Content -Path (Join-Path $Output 'start-auth.sh') -Encoding ASCII -NoNewline
@'
#!/usr/bin/env bash
# Accounts of the account service (the service may be running):
#   ./auth-admin.sh add <name> [--password <pw>] [--email <address>]   a password is made up if none is given
#   ./auth-admin.sh passwd <name> [--password <pw>]
#   ./auth-admin.sh lock <name>  /  ./auth-admin.sh unlock <name>
#   ./auth-admin.sh show <name>  /  ./auth-admin.sh list
#   ./auth-admin.sh import-players [--dry-run]   one account per ckey in the game database
#   ./auth-admin.sh bans list  /  ./auth-admin.sh bans unban <ban id, name or ip>
#   ./auth-admin.sh bans add-ip <ip> --reason <text> [--minutes <n>]   the game's bans; with the ban file
#     (BAN_LEGACY_SYSTEM on) restart a running server after a change
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
chmod +x "$HERE/dotnet/dotnet" 2>/dev/null
cd "$HERE/game"
exec "$HERE/dotnet/dotnet" "$HERE/auth/FS13.Auth.dll" "$@" --config "$HERE/game/config/authconfig.txt"
'@ -replace "`r`n", "`n" | Set-Content -Path (Join-Path $Output 'auth-admin.sh') -Encoding ASCII -NoNewline

$ext = if ($Platform -eq 'win-x64') { 'bat' } else { 'sh' }
$run = if ($Platform -eq 'win-x64') { '' } else { './' }
@"
Frontier Station 13 -- OpenDream server package ($Platform), built $(Get-Date -Format 'yyyy-MM-dd HH:mm')

Game compiled $jsonBuilt, engine fs13-$engineStamp, .NET $runtimeVersion.

WHAT THIS IS
  start-server.$ext                  starts the game server (players join on port 1212)
  start-auth.$ext                    starts the account service (port 5580)
  auth-admin.$ext                    adds, lists, locks accounts
  dotnet\                           the .NET runtime both run on (MIT): nothing to install
  auth\                             the account service, FS13.Auth (AGPL-3.0)
  engine\OpenDreamServer_$Platform\  the OpenDream engine server (MIT) with the matching client
                                    bundled as Content.Client.zip (hybrid ACZ)
  game\                             Frontier Station 13 (AGPL-3.0): compiled aurorastation.json
                                    and every resource the server loads at runtime

BEFORE FIRST START
  1. game\config\dbconfig.txt: point it at your MariaDB/MySQL (the FS13 database
     scripts in the repository set that up; this package ships the example file only).
  2. game\config\config.txt: review SERVERNAME, ports, SQL_ENABLED and, for a server
     that shares characters with others, CENTRAL_SQL_ENABLED / central_dbconfig.txt.
  3. game\config\authconfig.txt: PUBLIC_URL is the address players reach the account
     service at (http://<this machine's address>:5580/, or your https:// address).
     Accounts are kept in game\data\auth\accounts.db.
  4. Admins: ${run}auth-admin.$ext add <name> --password <password>, then the line
     <name> - Head Admin/Dev in game\config\admins.txt.
  5. Discord status bot (optional): copy game\config\example\discord_status_bot.json to
     game\config\discord_status_bot.json and put your bot's token in it. start-server
     then starts the bot just before the server and stops it when the server exits. It needs
     Python 3 with discord.py (pip install discord.py) and runs on this machine: OpenDream
     answers its status queries on 127.0.0.1 only. This package carries no bot token.

START
  Two windows, both left open: ${run}start-auth.$ext, then ${run}start-server.$ext.
  The server is ready at "Initializations complete". Open ports 1212 (UDP and TCP) and
  5580 (TCP) to this machine for players elsewhere.
  To use Space Station 14's accounts only, without start-auth, set AUTH_SERVER empty at
  the top of start-server.$ext.

WHAT PLAYERS NEED
  The player download from scripts\opendream\make-client-package in the repository
  (FS13.Login + the client: signs in to your account service and joins), or the Space
  Station 14 launcher (direct connect to this server's address and port; it fetches the
  client from the server itself). BYOND's Dream Seeker cannot connect to an OpenDream server.

LICENSES
  See game\THIRD_PARTY_LICENSES.md and game\LICENSE (AGPL-3.0). The engine is MIT;
  its own notices are inside engine\. The .NET runtime is MIT: dotnet\LICENSE.txt and
  dotnet\ThirdPartyNotices.txt.
"@ | Set-Content -Path (Join-Path $Output 'README.txt') -Encoding ASCII

Write-Host ''
Write-Host '===== EXPORT-OPENDREAM SUMMARY ====='
Write-Host "Package:   $Output"
Write-Host "Engine:    $serverDir"
Write-Host "Game:      $gameOut  (aurorastation.json + runtime resources, secrets replaced by examples)"
if ($Client) { Write-Host "Players:   $(Join-Path $Output "fs13-client-$ClientPlatform.zip")  (the player download)" }
Write-Host "Runtime:   $dotnetOut  (.NET $runtimeVersion, $Platform)"
Write-Host "Accounts:  $authOut  (start-auth.$ext, auth-admin.$ext)"
Write-Host "Compiled:  $jsonBuilt"
Write-Host "Start:     start-auth.$ext, then start-server.$ext"
Write-Host '===================================='
exit 0
