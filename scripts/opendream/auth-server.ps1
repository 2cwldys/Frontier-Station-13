<#
.SYNOPSIS
    Starts the FS13 account service (tools\auth\FS13.Auth): the server side of
    Robust Toolbox's authentication, so an OpenDream server started with
    -AuthServer <this service's address> verifies players against YOUR accounts.

.DESCRIPTION
    Builds tools\auth\FS13.Auth and tools\auth\FS13.Login (the player login tool)
    the first time or with -Build, then runs the service on config\authconfig.txt
    (see config\example\authconfig.txt for every key). Stop it with Ctrl+C.

    dotnet is taken from $env:DOTNET_EXE, then $env:DOTNET_ROOT, then a sibling
    ..\dotnet\dotnet.exe, then PATH -- the same lookup as build-opendream.ps1.

.PARAMETER Build
    Rebuild both tools before starting.

.PARAMETER Config
    Another authconfig.txt. Default: config\authconfig.txt in this repo.

.PARAMETER NoRun
    Only build (used by export-opendream.ps1).

.EXAMPLE
    .\auth-server.ps1
    .\auth-server.ps1 -Build
#>
param(
    [switch]$Build,
    [string]$Config = '',
    [switch]$NoRun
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
$loginDll = Join-Path $RepoRoot 'tools\auth\bin\FS13.Login\FS13.Login.dll'
# Rebuild when the tools are missing or their sources are newer than the build (after a git pull).
$stale = -not (Test-Path $authDll) -or -not (Test-Path $loginDll)
if (-not $stale) {
    $builtAt = @((Get-Item $authDll).LastWriteTimeUtc, (Get-Item $loginDll).LastWriteTimeUtc) | Sort-Object | Select-Object -First 1
    $newest = Get-ChildItem (Join-Path $RepoRoot 'tools\auth') -Recurse -File -Include '*.cs', '*.csproj' |
        Where-Object { $_.FullName -notmatch '\\(bin|obj)\\' } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    $stale = $newest -and $newest.LastWriteTimeUtc -gt $builtAt
}
if ($Build -or $stale) {
    foreach ($project in @('tools\auth\FS13.Auth\FS13.Auth.csproj', 'tools\auth\FS13.Login\FS13.Login.csproj')) {
        Write-Host ">>> dotnet build $project (Release)"
        & $dotnet build (Join-Path $RepoRoot $project) -c Release -nodeReuse:false
        if ($LASTEXITCODE -ne 0) {
            Write-Host "ERROR: build failed: $project"
            exit 1
        }
    }
}
if ($NoRun) { exit 0 }

if (-not $Config) { $Config = Join-Path $RepoRoot 'config\authconfig.txt' }
if (-not (Test-Path $Config)) {
    Write-Host "ERROR: $Config not found. Copy config\example\authconfig.txt there and edit it."
    exit 2
}

Write-Host ">>> $dotnet $authDll serve --config $Config"
& $dotnet $authDll serve --config $Config
exit $LASTEXITCODE
