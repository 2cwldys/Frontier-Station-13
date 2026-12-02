<#
.SYNOPSIS
    Starts the OpenDream server on this checkout's compiled game (aurorastation.json).

.DESCRIPTION
    Development launcher -- the OpenDream equivalent of starting DreamDaemon on
    aurorastation.dmb. Finds the engine binaries the same way build-opendream.ps1
    does ($env:OPENDREAM_BIN_DIR, engine\bin, a sibling checkout), then runs
    OpenDreamServer.dll from the engine directory (Robust mounts its own
    Resources/ relative to it) with opendream.json_path pointing at this repo's
    aurorastation.json. OpenDream then makes this repo root the working
    directory, so config\, data\, maps\ and rust_g64.dll resolve exactly as
    they do under BYOND.

    Compile first: scripts\opendream\build-opendream.ps1. Any extra arguments are passed
    straight to the server (e.g. --cvar net.port=1212).

    The Discord status bot is started just before the server and stopped when it exits
    (discord-bot.ps1), as the game itself does on BYOND.

.PARAMETER Port
    UDP/HTTP port the server listens on (Robust cvar net.port). Default: the
    engine's default (1212).

.PARAMETER AuthServer
    Address of the account service that verifies players (Robust cvar
    auth.server). "own" = our service's PUBLIC_URL from config\authconfig.txt
    (scripts\opendream\auth-server.ps1). Default: the engine's default, Space Station
    14's public auth server. With our service's UPSTREAM_SS14 on, "own" still
    lets SS14-launcher players in.

.PARAMETER NoLocalBypass
    Make connections from this machine go through the account check too
    (auth.allowlocal=false). Without it a local client joins as localhost@name
    without any account, which is handy for solo testing and useless for
    testing the account service.

.EXAMPLE
    .\run-opendream.ps1
    .\run-opendream.ps1 -Port 27016
    .\run-opendream.ps1 -AuthServer http://127.0.0.1:5580/ -NoLocalBypass
#>
# Only named parameters bind: anything else (--cvar name=value) goes to the server as it is.
[CmdletBinding(PositionalBinding = $false)]
param(
    [int]$Port = 0,
    [string]$AuthServer = '',
    [switch]$NoLocalBypass,
    [string]$Database = '',
    [switch]$DiscordBot,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ServerArgs
)

$ErrorActionPreference = 'Continue'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

# dotnet: the pinned SDK, installed or downloaded into .dotnet\ (scripts\opendream\opendream-env.ps1).
. (Join-Path $PSScriptRoot 'opendream-env.ps1')
function Find-Dotnet {
    try { return (Get-OpenDreamDotnet) } catch { Write-Host "ERROR: $($_.Exception.Message)"; return $null }
}

function Find-EngineBin {
    $dirs = @()
    if ($env:OPENDREAM_BIN_DIR) { $dirs += $env:OPENDREAM_BIN_DIR }
    $dirs += (Join-Path $RepoRoot 'engine\bin')
    $dirs += (Join-Path (Split-Path $RepoRoot -Parent) 'Frontier-Station-13-OpenDream\bin')
    $dirs += (Join-Path (Split-Path $RepoRoot -Parent) 'OpenDream\bin')
    foreach ($dir in $dirs) {
        if (Test-Path (Join-Path $dir 'Content.Server\OpenDreamServer.dll')) { return (Resolve-Path $dir).Path }
    }
    return $null
}

$dotnet = Find-Dotnet
if (-not $dotnet) {
    Write-Host 'ERROR: dotnet not found. Install the .NET SDK pinned in dependencies.sh (DOTNET_SDK_VERSION), or set DOTNET_ROOT / DOTNET_EXE.'
    exit 2
}
$engineBin = Find-EngineBin
if (-not $engineBin) {
    Write-Host 'ERROR: OpenDreamServer.dll not found. Build the engine first (scripts\opendream\build-opendream.ps1 -BuildEngine) or set OPENDREAM_BIN_DIR.'
    exit 2
}
$json = Join-Path $RepoRoot 'aurorastation.json'
if (-not (Test-Path $json)) {
    Write-Host 'ERROR: aurorastation.json not found. Compile first: scripts\opendream\build-opendream.ps1'
    exit 2
}

# With SQL_ENABLED on, this server loads and saves the database named in config\dbconfig.txt. Run against
# the database a live server uses, two servers would load and save the same world over each other.
$sqlOn = $false
$configTxt = Join-Path $RepoRoot 'config\config.txt'
if (Test-Path $configTxt) {
    foreach ($line in Get-Content $configTxt) { if ($line -match '^\s*SQL_ENABLED\b') { $sqlOn = $true } }
}
if ($sqlOn) {
    $db = @{ ADDRESS = '?'; PORT = '?'; DATABASE = '?' }
    $dbConfig = Join-Path $RepoRoot 'config\dbconfig.txt'
    if (Test-Path $dbConfig) {
        foreach ($line in Get-Content $dbConfig) { if ($line -match '^\s*(ADDRESS|PORT|DATABASE)\s+(\S+)') { $db[$Matches[1]] = $Matches[2] } }
    }
    Write-Host ''
    if ($Database) {
        # The game reads FS13_DB_DATABASE on OpenDream only (GetDBConfig in dbcore.dm): a copy of the database.
        $env:FS13_DB_DATABASE = $Database
        $db.DATABASE = "$Database (instead of $($db.DATABASE))"
    }
    Write-Host "WARNING: this server will load and save the database $($db.DATABASE) on $($db.ADDRESS):$($db.PORT) (config\dbconfig.txt)." -ForegroundColor Yellow
    Write-Host '         If a live BYOND server uses that database, press Ctrl+C now: two servers would overwrite each other.' -ForegroundColor Yellow
    Write-Host '         For a test, comment out SQL_ENABLED in config\config.txt or point config\dbconfig.txt at a test schema.' -ForegroundColor Yellow
    Write-Host '         Starting in 10 seconds...' -ForegroundColor Yellow
    Start-Sleep -Seconds 10
}

# Robust resolves its own Resources/ and bin/ relative to the working directory,
# which has to be the engine root (the parent of bin\).
$engineRoot = Split-Path $engineBin -Parent
# PowerShell names are case-insensitive: this list must not be called $ServerArgs, the parameter
# holding the extra arguments, or appending those would append the list to itself.
$dotnetArgs = @((Join-Path $engineBin 'Content.Server\OpenDreamServer.dll'), '--cvar', "opendream.json_path=$json")
if ($Port -gt 0) { $dotnetArgs += @('--cvar', "net.port=$Port") }
if ($AuthServer -eq 'own') {
    # Our account service: its PUBLIC_URL from config\authconfig.txt.
    $AuthServer = ''
    foreach ($line in Get-Content (Join-Path $RepoRoot 'config\authconfig.txt')) {
        if ($line -match '^\s*PUBLIC_URL\s+(\S+)') { $AuthServer = $Matches[1] }
    }
    if (-not $AuthServer) {
        Write-Host 'ERROR: -AuthServer own needs a PUBLIC_URL line in config\authconfig.txt'
        exit 2
    }
}
if ($AuthServer) {
    if (-not $AuthServer.EndsWith('/')) { $AuthServer += '/' }
    $dotnetArgs += @('--cvar', "auth.server=$AuthServer")
}
if ($NoLocalBypass) { $dotnetArgs += @('--cvar', 'auth.allowlocal=false') }
# Advertise which engine build this server belongs to (status endpoint, build.fork_id):
# FS13.Login compares it with the client folder it has and fetches a newer one.
$engineRoot = Split-Path $engineBin -Parent
$engineSha = (git -C $engineRoot rev-parse --short HEAD 2>$null)
if ($engineSha) { $dotnetArgs += @('--cvar', "build.fork_id=fs13-$engineSha") }
if ($ServerArgs) { $dotnetArgs += $ServerArgs }

# The game cannot start programs on OpenDream, so the Discord status bot is started here and
# stopped when the server exits; discord-bot.ps1 says why when it starts none.
$botScript = Join-Path $PSScriptRoot 'discord-bot.ps1'
$discordBotStarted = $false
if ($Database -and -not $DiscordBot) {
    # A test server on a database copy must not report itself through the live server's Discord bot.
    Write-Host "Discord status bot: not started -- this server runs on a database copy ($Database). Add -DiscordBot to start it anyway."
} else {
    & $botScript -Action Start
    $discordBotStarted = ($LASTEXITCODE -eq 0)
}

Write-Host ">>> cd $engineRoot"
Write-Host ">>> $dotnet $($dotnetArgs -join ' ')"
Push-Location $engineRoot
try {
    & $dotnet @dotnetArgs
    exit $LASTEXITCODE
}
finally {
    Pop-Location
    if ($discordBotStarted) { & $botScript -Action Stop }
}
