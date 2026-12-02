<#
.SYNOPSIS
    Joins the OpenDream game server running on this PC (opendream-start-all): signs in through FS13.Login,
    which asks for the account, and starts the game client connected to the server.

.DESCRIPTION
    Uses this checkout's own builds: FS13.Login from tools\auth\bin\FS13.Login and the game client from
    engine\bin\Content.Client, so what is tested is what was just built. Before starting it says what is
    not ready: the game server not running or still booting, the account service not answering.
    The sign-in is FS13.Login's own: it offers a saved login (Enter keeps it, F forgets it) or asks which
    account to use and its name and password; ACCOUNTS in config.ini does not apply here.

    Debugging:
      -Ss14        sign in with a Space Station 14 account instead.
      -Forget      forget the saved login first (and sign it out), then ask.
      -Register    create a new FS13 account, then join with it.
      -NoSignIn    start the client without any sign-in. The server lets an unauthenticated client in
                   from this PC only, as localhost@<name>: another ckey, so no admin rights and no
                   characters of a real account. Tests the client and the server without the accounts.
      -Server      another host:port (default 127.0.0.1:1212).
      -Username    fill in the account name.

.EXAMPLE
    .\opendream-connect.ps1
    .\opendream-connect.ps1 -Forget
    .\opendream-connect.ps1 -NoSignIn -Username tester
#>
param(
    [string]$Username = '',
    [switch]$Ss14,
    [switch]$Forget,
    [switch]$Register,
    [switch]$NoSignIn,
    [string]$Server = ''
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'opendream-env.ps1')
$repo = $OpenDreamRepoRoot

$dotnet = $null
try { $dotnet = Get-OpenDreamDotnet } catch { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red; exit 2 }

# ---- what joins: the client and the sign-in tool of this checkout ----
$client = Join-Path $repo 'engine\bin\Content.Client\OpenDreamClient.dll'
if (-not (Test-Path $client)) {
    Write-Host "ERROR: no game client at $client." -ForegroundColor Red
    Write-Host '       opendream-start-all builds it when it starts the server; or run: scripts\opendream\build-opendream.bat -BuildEngine' -ForegroundColor Red
    exit 2
}
$login = Join-Path $repo 'tools\auth\bin\FS13.Login\FS13.Login.dll'
if (-not $NoSignIn -and -not (Test-Path $login)) {
    Write-Host '>>> Building FS13.Login (first use)'
    & (Join-Path $PSScriptRoot 'auth-server.ps1') -NoRun
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

# ---- is there something to join ----
if (-not $Server) {
    $Server = '127.0.0.1:1212'
    $status = Get-FS13ServerStatus
    if (-not $status) {
        Write-Host 'The game server on this PC is not answering: not started, or still loading the world.' -ForegroundColor Yellow
        Write-Host 'Start it with scripts\opendream\opendream-start-all.bat (it says when players can join).' -ForegroundColor Yellow
        if ((Read-Host 'Try to join anyway? (y/N)') -notmatch '^[yY]') { exit 1 }
    } elseif (-not $status.persistence_ready) {
        Write-Host 'The game server is still loading the persistent world: joining now can fail or show a half-built station.' -ForegroundColor Yellow
        if ((Read-Host 'Join anyway? (y/N)') -notmatch '^[yY]') { exit 1 }
    } else {
        $script:serverLine = "up, $($status.players) $(if ($status.players -eq 1) { 'player' } else { 'players' }) on"
    }
}

if ($NoSignIn) {
    if (-not $Username) { $Username = Read-Host 'Name to join as (you get localhost@<name>)' }
    if (-not $Username) { $Username = 'tester' }
    Write-Host ">>> Starting the client without a sign-in: $Server as localhost@$Username"
    foreach ($name in 'ROBUST_AUTH_TOKEN', 'ROBUST_AUTH_USERID', 'ROBUST_AUTH_SERVER', 'ROBUST_AUTH_PUBKEY') {
        Remove-Item "Env:$name" -ErrorAction SilentlyContinue
    }
    Push-Location (Split-Path (Split-Path (Split-Path $client -Parent) -Parent) -Parent)
    try { & $dotnet $client --launcher --connect-address $Server --ss14-address "ss14://$Server" --username $Username }
    finally { Pop-Location }
    exit $LASTEXITCODE
}

# ---- sign in and join ----
$auth = 'http://127.0.0.1:5580/'
foreach ($line in Get-Content (Join-Path $repo 'config\authconfig.txt') -ErrorAction SilentlyContinue) {
    if ($line -match '^\s*PUBLIC_URL\s+(\S+)') { $auth = $Matches[1] }
}
if (-not $Ss14) {
    try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 3 $auth | Out-Null }
    catch {
        Write-Host "The account service ($auth) is not answering: start it with opendream-start-all (or auth-server.bat)." -ForegroundColor Yellow
        if ((Read-Host 'Go on anyway? (y/N)') -notmatch '^[yY]') { exit 1 }
    }
}
$loginArgs = @($login, '--server', $Server, '--auth', $auth, '--client', $client, '--no-update')
if ($Username) { $loginArgs += @('--username', $Username) }
if ($Ss14)     { $loginArgs += '--ss14' }
if ($Forget)   { $loginArgs += '--forget' }
if ($Register) { $loginArgs += '--register' }
Write-Host ''
Write-Host "  Frontier Station 13 - joining $Server" -ForegroundColor Cyan
Write-Host '  ----------------------------------------------' -ForegroundColor DarkGray
if ($script:serverLine) { Write-Host "  Game server   $script:serverLine" }
Write-Host "  Accounts      $(if ($Ss14) { 'Space Station 14' } else { $auth })"
Write-Host ''
& $dotnet @loginArgs
exit $LASTEXITCODE
