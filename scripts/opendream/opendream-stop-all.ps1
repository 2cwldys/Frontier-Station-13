<#
.SYNOPSIS
    Stops what opendream-start-all started: the game server (and its Discord status bot), the account
    service and the database, without losing the world.

.DESCRIPTION
    The game saves the world every 30 minutes (SSpersistence). Stopping the server process does not
    save: on OpenDream only a reboot or shutdown from inside the game runs that save. So the game server
    is stopped right after a save:
      * a save in progress is waited for;
      * a save finished in the last 2 minutes: it stops at once;
      * otherwise it waits for the next save (at most 30 minutes, it says how long), so stop after an
        admin's "Force Persistence Save" in game to stop at once; -Now stops without waiting, losing
        what changed since the last save.
    The server window gets Ctrl+C, as if pressed there, so run-opendream also stops the Discord status
    bot. Then the account service gets Ctrl+C, then the database container stops (-KeepDatabase keeps
    it; it is kept anyway while a BYOND server, DreamDaemon, is running, which may be using it).
    Only the programs of this folder are touched.

.PARAMETER Now
    Stop the game server without waiting for a save.

.PARAMETER KeepDatabase
    Leave the database running.

.EXAMPLE
    .\opendream-stop-all.ps1
    .\opendream-stop-all.ps1 -Now -KeepDatabase
#>
param(
    [switch]$Now,
    [switch]$KeepDatabase
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'opendream-env.ps1')
$repo = $OpenDreamRepoRoot
$ctrlC = Join-Path $PSScriptRoot 'send-ctrl-c.ps1'

# Ctrl+C to the console of $TargetPid, then waits up to $Seconds for every process in $WaitFor to end.
function Stop-ByCtrlC([int]$TargetPid, [int[]]$WaitFor, [int]$Seconds = 60) {
    $p = Start-Process powershell.exe -PassThru -Wait -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$ctrlC`"", '-TargetPid', $TargetPid)
    if ($p.ExitCode -ne 0) { return $false }
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        if (-not ($WaitFor | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })) { return $true }
        Start-Sleep -Seconds 1
    }
    return $false
}

# ---- 1. game server ----
$procs = Get-FS13Processes
if ($procs.Server.Count -eq 0) {
    Write-Host '>>> Game server: not running'
} else {
    $serverPid = [int]$procs.Server[0].ProcessId
    $status = Get-FS13ServerStatus
    if (-not $status) {
        Write-Host '>>> Game server: running but not answering (still booting?); nothing to save yet'
    } elseif ($Now) {
        $ago = [int]$status.saved_ago
        Write-Host ">>> Game server: -Now, stopping without a save$(if ($ago -ge 0) { " (last save $([math]::Round($ago / 60)) minutes ago)" })" -ForegroundColor Yellow
    } else {
        Write-Host '>>> Game server: stopping right after a save'
        $started = Get-Date
        while ($true) {
            $status = Get-FS13ServerStatus
            if (-not $status) { Write-Host '    the server stopped answering'; break }
            $ago = [int]$status.saved_ago
            if (-not $status.saving -and $ago -ge 0 -and $ago -le 120) {
                Write-Host "    saved $ago seconds ago: stopping"
                break
            }
            $why = if ($status.saving) { 'a save is running' } elseif ($ago -lt 0) { 'no save yet this round' } else { "last save $([math]::Round($ago / 60)) minutes ago; the next comes within $([math]::Max(0, 30 - [math]::Round($ago / 60))) minutes" }
            Write-Host ("    {0:mm\:ss}  waiting: {1}. An admin's Force Persistence Save in game ends the wait; Ctrl+C here cancels." -f ((Get-Date) - $started), $why)
            Start-Sleep -Seconds 15
        }
    }
    Write-Host '    sending Ctrl+C to the game server window'
    $waitFor = @($serverPid) + @($procs.Launcher | ForEach-Object { [int]$_.ProcessId })
    if (-not (Stop-ByCtrlC $serverPid $waitFor 90)) {
        Write-Host '    it did not stop within 90 seconds: ending it' -ForegroundColor Yellow
        Stop-Process -Id $serverPid -Force -ErrorAction SilentlyContinue
    }
    Write-Host '    game server stopped'
}
# The bot normally goes with the server window; this catches one left behind.
& (Join-Path $PSScriptRoot 'discord-bot.ps1') -Action Stop

# ---- 2. account service ----
$procs = Get-FS13Processes
if ($procs.Auth.Count -eq 0) {
    Write-Host '>>> Account service: not running'
} else {
    $authPid = [int]$procs.Auth[0].ProcessId
    Write-Host '>>> Account service: stopping'
    if (-not (Stop-ByCtrlC $authPid @($authPid) 20)) {
        Stop-Process -Id $authPid -Force -ErrorAction SilentlyContinue
    }
    Write-Host '    account service stopped'
}

# ---- 3. database ----
if ($KeepDatabase) {
    Write-Host '>>> Database: kept running (-KeepDatabase)'
} elseif (Get-Process -Name dreamdaemon -ErrorAction SilentlyContinue) {
    Write-Host '>>> Database: kept running, a BYOND server (DreamDaemon) is running and may use it'
} else {
    docker info 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host '>>> Database: Docker is not running, nothing to stop'
    } else {
        Write-Host '>>> Database: stopping'
        & (Join-Path $repo 'scripts\db_stop.ps1')
    }
}
Write-Host 'Everything is stopped.'
exit 0
