<#
.SYNOPSIS
    Starts or stops the Discord status bot (scripts\discord_status_bot.py) beside an OpenDream server.

.DESCRIPTION
    On BYOND the game starts the bot itself once the world is ready and stops it when the server
    closes (persistence_discord_bot.dm, through scripts\discord_bot_start.bat and
    discord_bot_stop.bat). OpenDream has no shell(), so the script that starts the server does it
    instead: run-opendream.ps1, and start-server.bat in a package made by export-opendream.ps1, run
    -Action Start just before the server and -Action Stop once it has exited.

    Start runs the bot as the game does on BYOND -- pythonw, --managed, output appended to
    data\discord_status_bot.log -- with --engine opendream, so it asks this OpenDream server only.
    It starts nothing when:
      * config\discord_status_bot.json does not exist;
      * DISCORD_STATUS_BOT_AUTOSTART is not defined in code\_compile_options.dm;
      * pythonw.exe is not on PATH;
      * another copy of the bot runs on this machine: one started by hand, or one from another
        folder. Two bots on one token fight over the presence.
    A --managed bot of this folder that is still running (its server ended without stopping it,
    for example when the server's window was closed) is stopped first and replaced.

    Stop stops the --managed bots of this folder. A bot started by hand, or from another folder, is
    never stopped. Both actions remove PID and lock files in data\ that no longer name a running bot.

    Exit code: Start 0 when it launched the bot, 1 when it did not (the reason is printed); Stop 0.

.PARAMETER Action
    Start or Stop.

.EXAMPLE
    .\discord-bot.ps1 -Action Start
    .\discord-bot.ps1 -Action Stop
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Start', 'Stop')]
    [string]$Action
)

$ErrorActionPreference = 'Continue'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$botScript = Join-Path $RepoRoot 'scripts\discord_status_bot.py'
$botConfig = Join-Path $RepoRoot 'config\discord_status_bot.json'
$compileOptions = Join-Path $RepoRoot 'code\_compile_options.dm'
$dataDir = Join-Path $RepoRoot 'data'
$botLog = Join-Path $dataDir 'discord_status_bot.log'

function Get-StatusBot {
    # Every python.exe/pythonw.exe running discord_status_bot.py, a --once check aside: its PID, whether
    # it was started with --managed, and whether it runs this folder's copy of the script. A relative
    # script path cannot be placed in a folder, so it counts as another folder's.
    $processes = Get-CimInstance Win32_Process -Filter "Name = 'python.exe' OR Name = 'pythonw.exe'" -ErrorAction SilentlyContinue
    foreach ($process in $processes) {
        $line = [string]$process.CommandLine
        if ($line -notlike '*discord_status_bot.py*' -or $line -match '\s--once(\s|$)') { continue }
        $path = $null
        if ($line -match '"([^"]*discord_status_bot\.py)"' -or $line -match '(\S*discord_status_bot\.py)') {
            try {
                if ([System.IO.Path]::IsPathRooted($Matches[1])) { $path = [System.IO.Path]::GetFullPath($Matches[1]) }
            } catch { $path = $null }
        }
        [pscustomobject]@{
            Id      = [int]$process.ProcessId
            Managed = ($line -match '\s--managed(\s|$)')
            Here    = [bool]($path -and $path -ieq $botScript)
        }
    }
}

function Clear-StaleBotFile {
    # The bot removes its PID and lock files when it exits, but not when it is stopped by force
    # (Stop-Process here, taskkill /F in discord_bot_stop.bat). Each file stays only while it names a
    # bot that is still running.
    param([int[]]$RunningIds)
    foreach ($name in 'discord_status_bot.pid', 'discord_status_bot.lock') {
        $file = Join-Path $dataDir $name
        if (-not (Test-Path $file)) { continue }
        $filePid = 0
        [void][int]::TryParse(([string](Get-Content $file -TotalCount 1 -ErrorAction SilentlyContinue)).Trim(), [ref]$filePid)
        if ($RunningIds -notcontains $filePid) { Remove-Item $file -Force -ErrorAction SilentlyContinue }
    }
}

if ($Action -eq 'Start') {
    if (-not (Test-Path $botConfig)) {
        Write-Host 'Discord status bot: no config\discord_status_bot.json -- not starting.'
        exit 1
    }
    if ((Test-Path $compileOptions) -and -not (Select-String -Path $compileOptions -Pattern '^\s*#define\s+DISCORD_STATUS_BOT_AUTOSTART\b' -Quiet)) {
        Write-Host 'Discord status bot: DISCORD_STATUS_BOT_AUTOSTART is not defined in code\_compile_options.dm -- not starting.'
        exit 1
    }
    $pythonw = Get-Command pythonw.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $pythonw) {
        Write-Host 'Discord status bot: pythonw.exe is not on PATH (Python with discord.py is needed) -- not starting.'
        exit 1
    }
}

$bots = @(Get-StatusBot)
$mine = @($bots | Where-Object { $_.Here -and $_.Managed })
$others = @($bots | Where-Object { -not ($_.Here -and $_.Managed) })
foreach ($bot in $mine) {
    Stop-Process -Id $bot.Id -Force -ErrorAction SilentlyContinue
    if ($Action -eq 'Start') {
        Write-Host "Discord status bot: stopped PID $($bot.Id), left running by an earlier server in this folder."
    } else {
        Write-Host "Discord status bot: stopped PID $($bot.Id)."
    }
}
Clear-StaleBotFile -RunningIds @($others | ForEach-Object { $_.Id })

if ($Action -eq 'Stop') {
    if ($mine.Count -eq 0) { Write-Host 'Discord status bot: nothing to stop.' }
    exit 0
}

if ($others.Count -gt 0) {
    $ids = ($others | ForEach-Object { $_.Id }) -join ', '
    Write-Host "Discord status bot: another copy is running on this machine (PID $($ids), started by hand or from another folder) -- not starting a second one."
    exit 1
}

New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
# start /B returns at once and leaves the bot running with its output appended to the log, as
# scripts\discord_bot_start.bat launches it on BYOND. Start-Process gives that cmd a hidden console of
# its own, so the bot is tied neither to the server's window nor to a Ctrl+C pressed in it.
$arguments = "/c start `"`" /B `"$($pythonw.Path)`" `"$botScript`" --managed --engine opendream >> `"$botLog`" 2>&1"
Start-Process -FilePath $env:ComSpec -ArgumentList $arguments -WorkingDirectory $RepoRoot -WindowStyle Hidden
Write-Host 'Discord status bot: launch requested. Check data\discord_status_bot.log for whether it connected.'
exit 0
