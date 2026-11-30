# Shared by the OpenDream scripts (dot-source it: . "$PSScriptRoot\opendream-env.ps1").
#
# Keeps the toolchain inside this repository, so the scripts work from a plain clone:
#   * the .NET SDK pinned in dependencies.sh (DOTNET_SDK_VERSION). An installed SDK of
#     that major version or newer is used when there is one; otherwise the pinned SDK is
#     downloaded once into .dotnet\ here (gitignored, about 300 MB; curl.exe and tar.exe
#     ship with Windows 10 and 11).
#   * the engine is the engine\ submodule. If it or its own submodules (RobustToolbox)
#     are missing, they are fetched with git submodule update --init --recursive.
# OPENDREAM_ENGINE_DIR and DOTNET_EXE / DOTNET_ROOT override either.

$OpenDreamRepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

function Get-PinnedDotnetVersion {
    foreach ($line in Get-Content (Join-Path $OpenDreamRepoRoot 'dependencies.sh')) {
        if ($line -match '^export DOTNET_SDK_VERSION=(\S+)') { return $Matches[1] }
    }
    return '10.0.404'
}

function Test-DotnetSdk([string]$Exe, [int]$Major) {
    if (-not $Exe -or -not (Test-Path $Exe)) { return $false }
    try {
        foreach ($sdk in (& $Exe --list-sdks 2>$null)) {
            if ($sdk -match '^(\d+)\.' -and [int]$Matches[1] -ge $Major) { return $true }
        }
    } catch { }
    return $false
}

function Install-RepoDotnet([string]$Version) {
    $dest = Join-Path $OpenDreamRepoRoot '.dotnet'
    $zip = Join-Path $dest "dotnet-sdk-$Version.zip"
    $url = "https://builds.dotnet.microsoft.com/dotnet/Sdk/$Version/dotnet-sdk-$Version-win-x64.zip"
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    Write-Host ">>> No .NET $Version SDK found: downloading it into .dotnet\ (about 300 MB, only once)"
    & curl.exe -L --fail --retry 3 -C - -o $zip $url
    if ($LASTEXITCODE -ne 0) { throw "Downloading the .NET SDK failed: $url" }
    Write-Host '>>> Unpacking the .NET SDK'
    & tar.exe -xf $zip -C $dest
    if ($LASTEXITCODE -ne 0) { throw "Unpacking $zip failed" }
    Remove-Item $zip -Force
}

# The dotnet.exe to use; also makes every process the scripts start (MSBuild and friends) use it.
function Get-OpenDreamDotnet {
    $pinned = Get-PinnedDotnetVersion
    $major = [int]($pinned.Split('.')[0])
    $local = Join-Path $OpenDreamRepoRoot '.dotnet\dotnet.exe'
    $candidates = @()
    if ($env:DOTNET_EXE) { $candidates += $env:DOTNET_EXE }
    $candidates += $local
    if ($env:DOTNET_ROOT) { $candidates += (Join-Path $env:DOTNET_ROOT 'dotnet.exe') }
    $onPath = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($onPath) { $candidates += $onPath.Source }
    $candidates += (Join-Path (Split-Path $OpenDreamRepoRoot -Parent) 'dotnet\dotnet.exe')

    $found = $null
    foreach ($candidate in $candidates) {
        if (Test-DotnetSdk $candidate $major) { $found = (Resolve-Path $candidate).Path; break }
    }
    if (-not $found) {
        Install-RepoDotnet $pinned
        if (-not (Test-DotnetSdk $local $major)) { throw "The .NET SDK in .dotnet\ does not work; delete that folder and run again." }
        $found = (Resolve-Path $local).Path
    }

    $dir = Split-Path $found -Parent
    $env:DOTNET_ROOT = $dir
    if (-not (($env:PATH -split ';') -contains $dir)) { $env:PATH = "$dir;$env:PATH" }
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $env:DOTNET_NOLOGO = '1'
    return $found
}

# The engine source: the engine\ submodule, complete with RobustToolbox.
function Get-OpenDreamEngineSource {
    $complete = {
        param($dir)
        (Test-Path (Join-Path $dir 'OpenDreamClient\OpenDreamClient.csproj')) -and
        (Test-Path (Join-Path $dir 'RobustToolbox\Robust.Client\Robust.Client.csproj'))
    }
    if ($env:OPENDREAM_ENGINE_DIR) {
        if (-not (& $complete $env:OPENDREAM_ENGINE_DIR)) { throw "OPENDREAM_ENGINE_DIR ($env:OPENDREAM_ENGINE_DIR) is not a complete OpenDream checkout." }
        return (Resolve-Path $env:OPENDREAM_ENGINE_DIR).Path
    }
    $engine = Join-Path $OpenDreamRepoRoot 'engine'
    if (-not (& $complete $engine)) {
        Write-Host '>>> Fetching the engine: the engine\ submodule and its own submodules (the first time takes a few minutes)'
        & git -C $OpenDreamRepoRoot submodule update --init --recursive engine
        if ($LASTEXITCODE -ne 0) {
            throw ('git submodule update --init --recursive engine failed. If it says a commit is missing, ' +
                   'the engine fork branch this repository points at has not been published yet.')
        }
    }
    if (-not (& $complete $engine)) { throw 'engine\ is still incomplete after the submodule update.' }
    return (Resolve-Path $engine).Path
}
