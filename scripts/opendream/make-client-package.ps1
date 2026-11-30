<#
.SYNOPSIS
    Builds the Frontier Station 13 player download into dist\ : the OpenDream
    game client, the FS13.Login sign-in tool and the settings players need.
    Players install nothing: the .NET runtime is inside the package.

.DESCRIPTION
    Output (dist\ is not tracked by git):

      dist\fs13-client-<platform>\            the player folder
          FS13.Login.exe                      players double-click this
          fs13-login.txt                      account server, game server, update address
          README.txt                          instructions for players
          client\                             the game client: engine, resources, browser
              client-version.txt              fs13-<engine commit>
      dist\fs13-client-<platform>.zip         GIVE THIS TO PLAYERS (the folder above, zipped)
      dist\fs13-client-update-<platform>.zip  client\ alone; host it at -ClientUrl and
                                              FS13.Login updates players by itself

    The game itself (icons, sounds, maps, interface) is not in the package: the
    server sends it to every client when it connects, so game updates need no
    new package. Rebuild the package when the engine fork changes (a new
    client-version) or when the addresses in fs13-login.txt change.

    Everything it needs comes from this repository (scripts\opendream\opendream-env.ps1):
    the pinned .NET SDK is used if installed, otherwise downloaded once into
    .dotnet\ (gitignored); the engine is the engine\ submodule, fetched with its
    own submodules on first use. The first run takes several minutes.

.PARAMETER Platform
    win-x64 (default) or linux-x64.

.PARAMETER GameServer
    host:port players connect to, written to fs13-login.txt. Without it
    players are asked once.

.PARAMETER AuthUrl
    The account service players sign in with. Default: PUBLIC_URL from
    config\authconfig.txt. Must be reachable by players (not 127.0.0.1).

.PARAMETER ClientUrl
    Where you will host the update zip. Without it FS13.Login never updates
    the client by itself; players download a new package instead.

.PARAMETER OutDir
    Default: dist\ in this repository.

.EXAMPLE
    .\make-client-package.ps1
    .\make-client-package.ps1 -GameServer play.example.org:1212 -AuthUrl https://auth.example.org/
#>
param(
    [ValidateSet('win-x64', 'linux-x64')]
    [string]$Platform = 'win-x64',
    [string]$GameServer = '',
    [string]$AuthUrl = '',
    [string]$ClientUrl = '',
    [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$Parent = Split-Path $RepoRoot -Parent
if (-not $OutDir) { $OutDir = Join-Path $RepoRoot 'dist' }

. (Join-Path $PSScriptRoot 'opendream-env.ps1')

function Copy-Tree([string]$From, [string]$To) {
    & robocopy $From $To /E /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "copying $From failed (robocopy $LASTEXITCODE)" }
    $global:LASTEXITCODE = 0
}

try {
    $dotnet = Get-OpenDreamDotnet
    $engineSrc = Get-OpenDreamEngineSource

    $engineSha = (& git -C $engineSrc rev-parse --short HEAD).Trim()
    $expected = ''
    $treeLine = & git -C $RepoRoot ls-tree HEAD engine 2>$null
    if ($treeLine -match '\s([0-9a-f]{40})\s') { $expected = $Matches[1].Substring(0, $engineSha.Length) }
    Write-Host ">>> .NET SDK:      $dotnet ($(& $dotnet --version))"
    Write-Host ">>> Engine source: $engineSrc (commit $engineSha)"
    if ($expected -and $expected -ne $engineSha) {
        Write-Host "WARNING: this game expects engine commit $expected, the engine source is at $engineSha." -ForegroundColor Yellow
        Write-Host "         Players with this client may not match your server. Check out $expected in $engineSrc." -ForegroundColor Yellow
    }

    $folderName = "fs13-client-$Platform"
    $pkg = Join-Path $OutDir $folderName
    $clientTree = Join-Path $pkg 'client'
    if (Test-Path $pkg) { Remove-Item -Recurse -Force $pkg }
    New-Item -ItemType Directory -Force -Path $clientTree | Out-Null

    # ---- 1. the game client: engine build with its own .NET runtime (FULL_RELEASE, like the engine's packages) ----
    Write-Host ">>> Building the game client ($Platform). The first run takes a few minutes."
    Push-Location $engineSrc
    try {
        & $dotnet publish OpenDreamClient/OpenDreamClient.csproj -c Release -r $Platform --self-contained true /p:FullRelease=True -o $clientTree -nodeReuse:false /v:m
        if ($LASTEXITCODE -ne 0) { throw "building the client failed (dotnet publish exit $LASTEXITCODE)" }
    }
    finally { Pop-Location }
    # Robust.Client.exe is the program players start. With the .NET runtime in the same folder, .NET's
    # launcher only treats it as an app when a deps file named after it sits beside it; without one it
    # reads the first argument as the app to run. The client project's deps file lists everything here.
    $clientDeps = Join-Path $clientTree 'Robust.Client.deps.json'
    if (-not (Test-Path $clientDeps)) { Copy-Item (Join-Path $clientTree 'OpenDreamClient.deps.json') $clientDeps }

    # A runtime-specific publish also leaves bin\Content.Client\<platform>\ behind; a client run from
    # the engine checkout would then find its assemblies twice and refuse to start.
    $leftover = Join-Path $engineSrc "bin\Content.Client\$Platform"
    if (Test-Path $leftover) { Remove-Item -Recurse -Force $leftover }

    # Resources\ = the engine's own resources plus OpenDream's, then FS13's branding on top.
    foreach ($resourceDir in @('RobustToolbox\Resources', 'Resources')) {
        Copy-Tree (Join-Path $engineSrc $resourceDir) (Join-Path $clientTree 'Resources')
    }
    New-Item -ItemType Directory -Force -Path (Join-Path $clientTree 'Resources\Assemblies') | Out-Null
    foreach ($assembly in @('OpenDreamClient', 'OpenDreamShared')) {
        foreach ($ext in @('dll', 'pdb')) {
            $src = Join-Path $clientTree "$assembly.$ext"
            if (Test-Path $src) { Copy-Item $src (Join-Path $clientTree "Resources\Assemblies\$assembly.$ext") -Force }
        }
    }
    $branding = Join-Path $RepoRoot 'tools\branding\generated'
    if (-not (Test-Path (Join-Path $branding 'manifest.yml'))) { throw "tools\branding\generated is missing; run: python tools\branding\make_icons.py" }
    Copy-Tree $branding (Join-Path $clientTree 'Resources')

    # The embedded browser (tgui windows, browse()) needs cef_resources beside the client; a
    # runtime-specific publish does not copy it. Take it from the engine's build output or the
    # NuGet package it came from.
    $cefCandidates = @((Join-Path $engineSrc "bin\Content.Client\runtimes\$Platform\native\cef_resources"))
    foreach ($cache in @($env:NUGET_PACKAGES, (Join-Path $HOME '.nuget\packages'))) {
        if ($cache -and (Test-Path $cache)) {
            $cefCandidates += Get-ChildItem -Path $cache -Directory -Filter 'robust.natives.cef*' -ErrorAction SilentlyContinue |
                ForEach-Object { Get-ChildItem -Path $_.FullName -Recurse -Directory -Filter 'cef_resources' -ErrorAction SilentlyContinue } |
                Where-Object { $_.FullName -like "*$Platform*" } | ForEach-Object { $_.FullName }
        }
    }
    $cefResources = $cefCandidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if (-not $cefResources) { throw "cef_resources for $Platform not found in the engine build or the NuGet cache" }
    Copy-Tree $cefResources (Join-Path $clientTree 'cef_resources')
    "fs13-$engineSha" | Set-Content -Path (Join-Path $clientTree 'client-version.txt') -Encoding ASCII

    # ---- 2. FS13.Login: one file, runtime included ----
    Write-Host '>>> Building FS13.Login'
    & $dotnet publish (Join-Path $RepoRoot 'tools\auth\FS13.Login\FS13.Login.csproj') -c Release -r $Platform --self-contained true `
        -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true `
        -o $pkg -nodeReuse:false /v:m
    if ($LASTEXITCODE -ne 0) { throw "building FS13.Login failed (dotnet publish exit $LASTEXITCODE)" }
    Get-ChildItem -Path $pkg -Filter '*.pdb' | Remove-Item -Force

    # ---- 3. settings and instructions ----
    if (-not $AuthUrl) {
        $authConfig = Join-Path $RepoRoot 'config\authconfig.txt'
        if (Test-Path $authConfig) {
            foreach ($line in Get-Content $authConfig) {
                if ($line -match '^\s*PUBLIC_URL\s+(\S+)') { $AuthUrl = $Matches[1] }
            }
        }
    }
    $localOnly = $AuthUrl -match '://(127\.0\.0\.1|localhost)[:/]'
    $settings = @('# FS13.Login reads these. Players can change them; command-line options win.')
    if ($AuthUrl)    { $settings += "AUTH $AuthUrl" }       else { $settings += '#AUTH https://auth.example.org/' }
    if ($GameServer) { $settings += "SERVER $GameServer" }  else { $settings += '#SERVER play.example.org:1212' }
    if ($ClientUrl)  { $settings += "CLIENT_URL $ClientUrl" } else { $settings += "#CLIENT_URL https://example.org/fs13-client-update-$Platform.zip" }
    $settings | Set-Content -Path (Join-Path $pkg 'fs13-login.txt') -Encoding ASCII

    $exeName = if ($Platform -eq 'win-x64') { 'FS13.Login.exe' } else { './FS13.Login' }
    @"
Frontier Station 13 -- player download ($Platform), built $(Get-Date -Format 'yyyy-MM-dd'), client build fs13-$engineSha

HOW TO PLAY
  1. Unzip this folder anywhere you like.
  2. Run $exeName. Nothing else needs installing.
     The first time it asks whether you have a Frontier Station 13 account, a
     Space Station 14 account, or want to create a Frontier Station 13 account,
     then your username and password. It remembers you for about a month.
  3. It starts the game and connects you to the server.

Your username is your in-game name. Keep your password to yourself: only the
account server sees it, never the game server.

UPDATES
  The game itself comes from the server every time you connect, so game updates
  need nothing from you. When the server moves to a newer client, FS13.Login
  downloads it by itself, if this package was set up with an update address.

Space Station 14 launcher users can also join without this download: add the
game server under Direct Connect.
"@ | Set-Content -Path (Join-Path $pkg 'README.txt') -Encoding ASCII
    if ($Platform -eq 'linux-x64') {
        Add-Content -Path (Join-Path $pkg 'README.txt') -Value "`r`nLinux: after unzipping, run  chmod +x FS13.Login client/Robust.Client client/Robust.Client.WebView" -Encoding ASCII
    }

    # ---- 4. the zips ----
    Write-Host '>>> Zipping'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = Join-Path $OutDir "$folderName.zip"
    $updateZip = Join-Path $OutDir "fs13-client-update-$Platform.zip"
    foreach ($file in @($zip, $updateZip)) { if (Test-Path $file) { Remove-Item $file -Force } }
    [System.IO.Compression.ZipFile]::CreateFromDirectory($pkg, $zip, [System.IO.Compression.CompressionLevel]::Optimal, $true)
    [System.IO.Compression.ZipFile]::CreateFromDirectory($clientTree, $updateZip, [System.IO.Compression.CompressionLevel]::Optimal, $false)

    $mb = { param($path) '{0:N0} MB' -f ((Get-Item $path).Length / 1MB) }
    Write-Host ''
    Write-Host '===== CLIENT PACKAGE ====='
    Write-Host "Give players:   $zip  ($(& $mb $zip))"
    Write-Host "Update file:    $updateZip  ($(& $mb $updateZip))"
    Write-Host "Unzipped copy:  $pkg"
    Write-Host "Client build:   fs13-$engineSha"
    Write-Host "Account server: $(if ($AuthUrl) { $AuthUrl } else { '(players type it in)' })"
    Write-Host "Game server:    $(if ($GameServer) { $GameServer } else { '(players type it in)' })"
    Write-Host "Auto-update:    $(if ($ClientUrl) { $ClientUrl } else { 'off (no -ClientUrl)' })"
    if ($localOnly) {
        Write-Host ''
        Write-Host "NOTE: the account server address is $AuthUrl, which only works on this PC." -ForegroundColor Yellow
        Write-Host '      For other players, rebuild with -AuthUrl set to its public HTTPS address.' -ForegroundColor Yellow
    }
    Write-Host '=========================='
    exit 0
}
catch {
    Write-Host ''
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
