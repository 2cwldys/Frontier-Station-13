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

    Builds the tools first if they have never been built (auth-server.ps1 -NoRun).

.EXAMPLE
    .\auth-admin.ps1 add ccw2007
    .\auth-admin.ps1 list
#>
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('add', 'passwd', 'lock', 'unlock', 'show', 'list')]
    [string]$Command,
    [Parameter(Position = 1)]
    [string]$Username = '',
    [string]$Password = '',
    [string]$Email = '',
    [string]$Config = ''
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
$cliArgs += @('--config', $Config)

& $dotnet $authDll @cliArgs
exit $LASTEXITCODE
