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

    Compile first: scripts\build-opendream.ps1. Any extra arguments are passed
    straight to the server (e.g. --cvar net.port=1212).

.PARAMETER Port
    UDP/HTTP port the server listens on (Robust cvar net.port). Default: the
    engine's default (1212).

.PARAMETER AuthServer
    Address of the account service that verifies players (Robust cvar
    auth.server). "own" = our service's PUBLIC_URL from config\authconfig.txt
    (scripts\auth-server.ps1). Default: the engine's default, Space Station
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
param(
    [int]$Port = 0,
    [string]$AuthServer = '',
    [switch]$NoLocalBypass,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ServerArgs
)

$ErrorActionPreference = 'Continue'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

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
    Write-Host 'ERROR: OpenDreamServer.dll not found. Build the engine first (scripts\build-opendream.ps1 -BuildEngine) or set OPENDREAM_BIN_DIR.'
    exit 2
}
$json = Join-Path $RepoRoot 'aurorastation.json'
if (-not (Test-Path $json)) {
    Write-Host 'ERROR: aurorastation.json not found. Compile first: scripts\build-opendream.ps1'
    exit 2
}

# Robust resolves its own Resources/ and bin/ relative to the working directory,
# which has to be the engine root (the parent of bin\).
$engineRoot = Split-Path $engineBin -Parent
$serverArgs = @((Join-Path $engineBin 'Content.Server\OpenDreamServer.dll'), '--cvar', "opendream.json_path=$json")
if ($Port -gt 0) { $serverArgs += @('--cvar', "net.port=$Port") }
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
    $serverArgs += @('--cvar', "auth.server=$AuthServer")
}
if ($NoLocalBypass) { $serverArgs += @('--cvar', 'auth.allowlocal=false') }
# Advertise which engine build this server belongs to (status endpoint, build.fork_id):
# FS13.Login compares it with the client folder it has and fetches a newer one.
$engineRoot = Split-Path $engineBin -Parent
$engineSha = (git -C $engineRoot rev-parse --short HEAD 2>$null)
if ($engineSha) { $serverArgs += @('--cvar', "build.fork_id=fs13-$engineSha") }
if ($ServerArgs) { $serverArgs += $ServerArgs }

Write-Host ">>> cd $engineRoot"
Write-Host ">>> $dotnet $($serverArgs -join ' ')"
Push-Location $engineRoot
try {
    & $dotnet @serverArgs
    exit $LASTEXITCODE
}
finally {
    Pop-Location
}
