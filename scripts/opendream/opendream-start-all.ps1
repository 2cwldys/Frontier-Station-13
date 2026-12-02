<#
.SYNOPSIS
    Starts everything a Frontier Station 13 OpenDream server needs, in one go: the database, the
    account service, and the game server with its Discord status bot.

.DESCRIPTION
    1. Database (only with SQL_ENABLED in config\config.txt): scripts\db_start.ps1. Docker Desktop has to
       be running; this says so when it is not.
    2. Account service (auth-server.ps1) in a window of its own, then waits until it answers.
    3. Game server (run-opendream.ps1 -AuthServer own, which starts the Discord status bot) in a window
       of its own, then waits until the game reports persistence_ready: players can join from then on.
       The boot is heavy (10 to 20 minutes on every core it gets), so it runs on four cores and holds the
       heavy-job lock (opendream-env.ps1) until the server is up; another build on this PC waits for it.
    Anything already running is left as it is. Stop everything with opendream-stop-all.

.PARAMETER Minimized
    Open the two windows minimized.

.PARAMETER Port
    The game server's port (run-opendream.ps1 -Port). Default 1212.

.PARAMETER Database
    The database the game server loads and saves. Default aurora_persist_od: the copy of the live database
    that opendream-db-copy makes, so a test on OpenDream never writes to the live one. The BYOND server keeps
    config\dbconfig.txt's database either way.

.PARAMETER LiveDatabase
    Use the live database (config\dbconfig.txt) instead of the copy.

.PARAMETER DiscordBot
    Start the Discord status bot even on the database copy (on the live database it always starts).

.EXAMPLE
    .\opendream-start-all.ps1
#>
param(
    [switch]$Minimized,
    [int]$Port = 0,
    [string]$Database = 'aurora_persist_od',
    [switch]$LiveDatabase,
    [switch]$DiscordBot
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'opendream-env.ps1')
$repo = $OpenDreamRepoRoot
$windowStyle = if ($Minimized) { 'Minimized' } else { 'Normal' }

function Test-PortListening([int]$Number, [string]$Protocol = 'TCP') {
    $pattern = "^\s*$Protocol\s+\S+:$Number\s"
    return [bool](netstat -ano -p $Protocol | Select-String -Pattern $pattern)
}

# ---- 1. database ----
$sqlOn = $false
$configTxt = Join-Path $repo 'config\config.txt'
if (Test-Path $configTxt) {
    foreach ($line in Get-Content $configTxt) { if ($line -match '^\s*SQL_ENABLED\b') { $sqlOn = $true } }
}
if ($sqlOn) {
    Write-Host '>>> Database'
    docker info 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'ERROR: Docker is not running. Start Docker Desktop, wait until it says "Engine running", then run this again.' -ForegroundColor Red
        exit 1
    }
    & (Join-Path $repo 'scripts\db_start.ps1')
    if ($LASTEXITCODE -ne 0) { Write-Host 'ERROR: the database did not start (see above).' -ForegroundColor Red; exit 1 }
} else {
    Write-Host '>>> Database: SQL_ENABLED is off in config\config.txt, none needed'
}

# ---- 2. account service ----
$procs = Get-FS13Processes
if ($procs.Auth.Count -gt 0) {
    Write-Host ">>> Account service: already running (PID $($procs.Auth[0].ProcessId))"
} else {
    Write-Host '>>> Account service: starting in its own window'
    Start-Process powershell.exe -WindowStyle $windowStyle -WorkingDirectory $repo -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-Command',
        "`$Host.UI.RawUI.WindowTitle = 'FS13 account service'; & '$(Join-Path $PSScriptRoot 'auth-server.ps1')'") | Out-Null
}
$publicUrl = 'http://127.0.0.1:5580/'
$listenPort = 5580
foreach ($line in Get-Content (Join-Path $repo 'config\authconfig.txt')) {
    if ($line -match '^\s*PUBLIC_URL\s+(\S+)') { $publicUrl = $Matches[1] }
    if ($line -match '^\s*LISTEN\s+\S+:(\d+)') { $listenPort = [int]$Matches[1] }
}
$authUp = $false
for ($i = 0; $i -lt 60 -and -not $authUp; $i++) {
    try {
        $reply = Invoke-WebRequest -UseBasicParsing -TimeoutSec 3 "http://127.0.0.1:$listenPort/"
        $authUp = $reply.StatusCode -eq 200
    } catch { Start-Sleep -Seconds 3 }
}
if ($authUp) { Write-Host "    answering on port $listenPort; players use $publicUrl" }
else { Write-Host "WARNING: the account service is not answering on port $listenPort yet: check its window." -ForegroundColor Yellow }

# ---- 3. game server ----
$gamePort = if ($Port -gt 0) { $Port } else { 1212 }
$status = Get-FS13ServerStatus
$procs = Get-FS13Processes
if ($status -or $procs.Server.Count -gt 0) {
    Write-Host ">>> Game server: already running$(if ($status) { " ($($status.players) players)" })"
} else {
    $stamp = Enter-HeavyJobLock 'game server boot'
    try {
        # Four cores for the game server and everything it starts (they inherit it from this process).
        try { [System.Diagnostics.Process]::GetCurrentProcess().ProcessorAffinity = [IntPtr]$(if ([Environment]::ProcessorCount -ge 8) { 0x55 } else { 0x0F }) } catch { }
        # The server hands players the game client from engine\bin\Content.Client (hybrid ACZ), and fails
        # a joining player's connection when it is missing (a package build for another system empties it).
        $devClient = Join-Path $repo 'engine\bin\Content.Client\OpenDreamClient.dll'
        if (-not (Test-Path $devClient)) {
            Write-Host '>>> The game client in engine\bin\Content.Client is missing: building it (a minute or two)'
            $dotnet = Get-OpenDreamDotnet
            & $dotnet build (Join-Path $repo 'engine\OpenDreamClient\OpenDreamClient.csproj') -c Release -m:1 -nodeReuse:false -v:m | Out-Host
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path $devClient)) {
                Write-Host 'ERROR: building the game client failed (see above).' -ForegroundColor Red
                exit 1
            }
        }
        Write-Host '>>> Game server: starting in its own window (the Discord status bot starts with it)'
        $serverArgs = "-AuthServer own$(if ($Port -gt 0) { " -Port $Port" })$(if (-not $LiveDatabase -and $Database) { " -Database $Database" })$(if ($DiscordBot) { ' -DiscordBot' })"
        Write-Host "    Database: $(if (-not $LiveDatabase -and $Database) { "$Database (the copy; the live database is untouched)" } else { 'the live one, config\dbconfig.txt' })"
        $window = Start-Process powershell.exe -PassThru -WindowStyle $windowStyle -WorkingDirectory $repo -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command',
            "`$Host.UI.RawUI.WindowTitle = 'FS13 game server'; & '$(Join-Path $PSScriptRoot 'run-opendream.ps1')' $serverArgs; if (`$LASTEXITCODE) { Read-Host 'The game server stopped with an error (see above). Press Enter to close' }")
        Write-Host '    Waiting until players can join (10 to 20 minutes; the window shows the boot).'
        $started = Get-Date
        $ready = $false
        while (-not $window.HasExited -and ((Get-Date) - $started).TotalMinutes -lt 45) {
            Start-Sleep -Seconds 15
            $status = Get-FS13ServerStatus
            if ($status -and $status.persistence_ready) {
                # READY only once the server also answers the launcher's status request (opendream-connect asks
                # http://127.0.0.1:<port>/info); right after loading it can be too busy to. A long wait: giving up
                # mid-reply makes the server log a "connection was aborted" error for nothing.
                $gamePort = if ($Port) { $Port } else { 1212 }
                try {
                    Invoke-WebRequest -UseBasicParsing -TimeoutSec 60 "http://127.0.0.1:$gamePort/info" | Out-Null
                    $ready = $true; break
                } catch { }
            }
            $phase = if ($status -and $status.persistence_ready) { 'loaded, still busy (not answering the launcher yet)' } elseif ($status) { 'world loaded, persistence still loading' } else { 'starting' }
            Write-Host ("    {0:mm\:ss}  {1}" -f ((Get-Date) - $started), $phase)
        }
        if ($ready) {
            Write-Host ("READY after {0:mm\:ss}." -f ((Get-Date) - $started)) -ForegroundColor Green
            # The four-core limit is for the boot only: in play the server gets every core again.
            $allCores = [IntPtr][long]((1L -shl [Environment]::ProcessorCount) - 1)
            $running = Get-FS13Processes
            foreach ($process in @($running.Server) + @($running.Launcher)) {
                try { (Get-Process -Id $process.ProcessId).ProcessorAffinity = $allCores } catch { }
            }
            Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like 'python*' -and $_.CommandLine -like '*discord_status_bot.py*' } |
                ForEach-Object { try { (Get-Process -Id $_.ProcessId).ProcessorAffinity = $allCores } catch { } }
        } elseif ($window.HasExited) {
            Write-Host 'ERROR: the game server window closed during the boot; run run-opendream.bat on its own to see why.' -ForegroundColor Red
            exit 1
        } else {
            Write-Host 'WARNING: not ready after 45 minutes; the server window shows where it is.' -ForegroundColor Yellow
        }
    } finally {
        Exit-HeavyJobLock $stamp
    }
}

Write-Host ''
Write-Host '===== RUNNING ====='
Write-Host "Game server:      127.0.0.1:$gamePort on this PC; others use this PC's address, port $gamePort (UDP and TCP)"
Write-Host "Account service:  $publicUrl"
Write-Host 'Join:             FS13.Login (dist\fs13-client-win-x64), or the Space Station 14 launcher'
Write-Host 'Stop everything:  scripts\opendream\opendream-stop-all.bat'
Write-Host '==================='
exit 0
