<#
.SYNOPSIS
    Manages accounts of the FS13 account service (tools\auth\FS13.Auth).

.DESCRIPTION
    Runs the service's command-line side against config\authconfig.txt (the
    same store the running service uses; no restart needed):

      auth-admin.ps1 add <username> [-Password <pw>] [-Email <address>]
          creates an account; prints a generated password if none is given.
          With REGISTRATION closed this is the only way accounts appear --
          use it to hand your BYOND players their keys as usernames.
      auth-admin.ps1 passwd <username> [-Password <pw>]
          replaces the password and drops every login token.
      auth-admin.ps1 lock <username> / unlock <username>
          a locked account cannot sign in or join; its tokens are dropped.
      auth-admin.ps1 show <username>
      auth-admin.ps1 list
      auth-admin.ps1 backup [file]
          every account, sign-in and name claim into one file, the same for
          the SQLite and the MariaDB store (default
          backups\accounts_<time>.json, which git ignores). scripts\db_backup
          runs this with every database backup.
      auth-admin.ps1 restore <file> -Yes
          puts a backup file back, replacing what is in the store; the store
          as it was is saved to backups first. Without -Yes it only says what
          the file holds.
      auth-admin.ps1 import-players [-DryRun]
      auth-admin.ps1 bans list
      auth-admin.ps1 bans unban <ban id | name | ip> [-Reason <text>]
      auth-admin.ps1 bans add-ip <ip> -Reason <text> [-Minutes <n>]
          the game's bans, with or without the server running: in the store
          BAN_LEGACY_SYSTEM in config\config.txt picks (on: the OpenDream ban
          file data\banlist_opendream.sav -- restart a running server after a
          change; off: ss13_ban in the game database, at once). -File or
          -Database picks one regardless. No -Minutes: permanent.
          one account per ckey in the game's ss13_player table (read from the
          database in config\dbconfig.txt); the generated passwords go to
          data\auth\import-players-<time>.txt, never to the screen or git.

    Builds the tools first if they have never been built (auth-server.ps1 -NoRun).

.EXAMPLE
    .\auth-admin.ps1 add ccw2007
    .\auth-admin.ps1 list
#>
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('add', 'passwd', 'lock', 'unlock', 'show', 'list', 'import-players', 'bans', 'backup', 'restore')]
    [string]$Command,
    [Parameter(Position = 1)]
    [string]$Username = '',
    [Parameter(Position = 2)]
    [string]$Target = '',
    [string]$Reason = '',
    [int]$Minutes = 0,
    [switch]$File,
    [switch]$Database,
    [string]$Password = '',
    [string]$Email = '',
    [string]$Config = '',
    [switch]$DryRun,
    [switch]$Yes
)

$ErrorActionPreference = 'Continue'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

# dotnet: the pinned SDK, installed or downloaded into .dotnet\ (scripts\opendream\opendream-env.ps1).
. (Join-Path $PSScriptRoot 'opendream-env.ps1')
function Find-Dotnet {
    try { return (Get-OpenDreamDotnet) } catch { Write-Host "ERROR: $($_.Exception.Message)"; return $null }
}

$dotnet = Find-Dotnet
if (-not $dotnet) {
    Write-Host 'ERROR: dotnet not found. Install the .NET SDK pinned in dependencies.sh (DOTNET_SDK_VERSION), or set DOTNET_ROOT / DOTNET_EXE.'
    exit 2
}

$authDll = Join-Path $RepoRoot 'tools\auth\bin\FS13.Auth\FS13.Auth.dll'
if (-not (Test-Path $authDll)) {
    & (Join-Path $PSScriptRoot 'auth-server.ps1') -NoRun
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
if (-not $Config) { $Config = Join-Path $RepoRoot 'config\authconfig.txt' }

$cliArgs = @($Command)
if ($Username) { $cliArgs += $Username }
if ($Password) { $cliArgs += @('--password', $Password) }
if ($Email)    { $cliArgs += @('--email', $Email) }
if ($DryRun)   { $cliArgs += '--dry-run' }
if ($Yes)      { $cliArgs += '--yes' }
if ($Target)   { $cliArgs += $Target }
if ($Reason)   { $cliArgs += @('--reason', $Reason) }
if ($Minutes)  { $cliArgs += @('--minutes', "$Minutes") }
if ($File)     { $cliArgs += '--file' }
if ($Database) { $cliArgs += '--database' }
$cliArgs += @('--config', $Config)

& $dotnet $authDll @cliArgs
exit $LASTEXITCODE
