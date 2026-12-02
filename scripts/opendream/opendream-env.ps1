# Shared by the OpenDream scripts (dot-source it: . "$PSScriptRoot\opendream-env.ps1").
#
# Keeps the toolchain inside this repository, so the scripts work from a plain clone:
#   * the .NET SDK pinned in dependencies.sh (DOTNET_SDK_VERSION). An installed SDK of
#     that major version or newer is used when there is one; otherwise the pinned SDK is
#     downloaded once into .dotnet\ here (gitignored, about 300 MB, with the curl.exe
#     that ships with Windows 10 and 11).
#   * the engine is the engine\ submodule. If it or its own submodules (RobustToolbox)
#     are missing, they are fetched with git submodule update --init --recursive.
# OPENDREAM_ENGINE_DIR and DOTNET_EXE / DOTNET_ROOT override either.

$OpenDreamRepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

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
    $part = "$zip.part"
    $url = "https://builds.dotnet.microsoft.com/dotnet/Sdk/$Version/dotnet-sdk-$Version-win-x64.zip"
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    if (-not (Test-Path $zip)) {
        # Windows' own curl.exe, not whatever "curl" PATH finds first (Git ships a different one).
        $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
        if (-not (Test-Path $curl)) { $curl = 'curl.exe' }
        Write-Host ">>> No .NET $Version SDK found: downloading it into .dotnet\ (about 300 MB, only once)"
        & $curl -L --fail --retry 3 --progress-bar -C - -o $part $url
        if ($LASTEXITCODE -ne 0) { throw "Downloading the .NET SDK failed: $url (run again to resume)" }
        Move-Item $part $zip -Force
    }
    Write-Host '>>> Unpacking the .NET SDK'
    # Anything left from an earlier, interrupted unpack goes first; the archive itself stays.
    Get-ChildItem -Path $dest | Where-Object { $_.FullName -ne $zip -and $_.FullName -ne $part } | Remove-Item -Recurse -Force
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try {
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $dest)
    } catch {
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
        throw "Unpacking the .NET SDK failed ($($_.Exception.Message)); run again to download it anew."
    }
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
        Install-RepoDotnet $pinned | Out-Host
        if (-not (Test-DotnetSdk $local $major)) { throw "The .NET SDK in .dotnet\ does not work; delete that folder and run again." }
        $found = (Resolve-Path $local).Path
    }

    $dir = Split-Path $found -Parent
    $env:DOTNET_ROOT = $dir
    if (-not (($env:PATH -split ';') -contains $dir)) { $env:PATH = "$dir;$env:PATH" }
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $env:DOTNET_NOLOGO = '1'
    # Builds started by these scripts leave no MSBuild worker processes running afterwards.
    $env:MSBUILDDISABLENODEREUSE = '1'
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
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        # GitHub Desktop carries a git of its own, but only for itself: other programs need Git for Windows.
        throw ('git is needed (the engine submodule and its commit) and was not found. Install Git for Windows ' +
               'from https://git-scm.com/download/win, or run: winget install --id Git.Git -e. Then start this again.')
    }
    if (-not (& $complete $engine)) {
        Write-Host '>>> Fetching the engine: the engine\ submodule and its own submodules (the first time takes a few minutes)'
        # | Out-Host: git's progress belongs on the screen, not in this function's return value.
        & git -C $OpenDreamRepoRoot submodule update --init --recursive engine | Out-Host
        if ($LASTEXITCODE -ne 0) {
            throw ('git submodule update --init --recursive engine failed. If it says a commit is missing, ' +
                   'the engine fork branch this repository points at has not been published yet.')
        }
    }
    if (-not (& $complete $engine)) { throw 'engine\ is still incomplete after the submodule update.' }
    return (Resolve-Path $engine).Path
}

# ---- heavy jobs: one at a time, four threads, idle priority ----
# Engine builds, the game compile and packaging load every core, and a PC can shut down from heat
# when builds overlap. A script that builds calls Invoke-HeavyJob first:
#   * its process and every program it starts run at idle priority on four CPUs (one thread on
#     each of four cores; children inherit both from Windows);
#   * it takes the lock file HEAVY_JOB_LOCK (default D:\temp\HEAVY-JOB.lock when D:\temp exists),
#     shared with every other build on the machine, and waits while someone else holds it;
#   * it releases the lock when it ends, also on an error or Ctrl+C. Closing the window does not:
#     then delete the lock file by hand once nothing is building.
# A script started by another one under the lock runs under that lock (FS13_HEAVY_JOB is set).
function Get-HeavyJobLockPath {
    if ($env:HEAVY_JOB_LOCK) { return $env:HEAVY_JOB_LOCK }
    if (Test-Path 'D:\temp') { return 'D:\temp\HEAVY-JOB.lock' }
    return ''
}

function Set-HeavyJobLimits {
    $proc = [System.Diagnostics.Process]::GetCurrentProcess()
    try { $proc.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::Idle } catch { }
    # Logical CPUs 0, 2, 4, 6: one thread on each of four cores (SMT siblings are numbered in pairs).
    try {
        if ([Environment]::ProcessorCount -ge 8) { $proc.ProcessorAffinity = [IntPtr]0x55 }
        elseif ([Environment]::ProcessorCount -ge 4) { $proc.ProcessorAffinity = [IntPtr]0x0F }
    } catch { }
}

# Runs the calling script again under the lock and returns its exit code; $null when the caller is
# already under the lock and should just go on. Use at the top of a script, after param():
#   $heavy = Invoke-HeavyJob $PSCommandPath $PSBoundParameters 'what it does'; if ($null -ne $heavy) { exit $heavy }
# Takes the heavy-job lock, waiting while another job holds it, and returns the stamp written into it
# ('' when there is no lock file on this machine). Release it with Exit-HeavyJobLock.
function Enter-HeavyJobLock([string]$What) {
    $lock = Get-HeavyJobLockPath
    if (-not $lock) { return '' }
    $stamp = "fs13 $What $(Get-Date -Format s) pid $PID"
    $lastHolder = $null
    while ($true) {
        try {
            $stream = [System.IO.File]::Open($lock, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            $bytes = [System.Text.Encoding]::ASCII.GetBytes($stamp)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Close()
            return $stamp
        } catch [System.IO.IOException] {
            $holder = (Get-Content $lock -Raw -ErrorAction SilentlyContinue)
            if ($holder -ne $lastHolder) {
                Write-Host "Waiting: another heavy job is running ($lock says: $holder). Checking every 30 seconds; nothing heavy starts until it is done."
                $lastHolder = $holder
            }
            Start-Sleep -Seconds 30
        }
    }
}

# Releases the lock taken by Enter-HeavyJobLock, only while it still holds that stamp.
function Exit-HeavyJobLock([string]$Stamp) {
    $lock = Get-HeavyJobLockPath
    if ($lock -and $Stamp -and (Get-Content $lock -Raw -ErrorAction SilentlyContinue) -eq $Stamp) {
        Remove-Item $lock -Force -ErrorAction SilentlyContinue
    }
}

# Runs the calling script again under the lock and returns its exit code; $null when the caller is
# already under the lock and should just go on. Use at the top of a script, after param():
#   $heavy = Invoke-HeavyJob $PSCommandPath $PSBoundParameters 'what it does'; if ($null -ne $heavy) { exit $heavy }
function Invoke-HeavyJob([string]$Script, $Parameters, [string]$What) {
    Set-HeavyJobLimits
    if ($env:FS13_HEAVY_JOB) { return $null }
    $stamp = Enter-HeavyJobLock $What
    $env:FS13_HEAVY_JOB = if ($stamp) { $stamp } else { 'no-lock' }
    $global:LASTEXITCODE = 0
    try {
        & $Script @Parameters | Out-Host
        return $LASTEXITCODE
    } catch {
        # An error that ends the script under the lock must not come back as "go on": the caller would then run
        # its whole body a second time, outside the lock.
        Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
        return 1
    } finally {
        Remove-Item Env:FS13_HEAVY_JOB -ErrorAction SilentlyContinue
        Exit-HeavyJobLock $stamp
    }
}

# ---- talking to a running game server ----
# One BYOND-style topic query to the game server's topic port (OpenDream: opendream.topic_port, 25567 by
# default, answered on 127.0.0.1 only), the same packet the Discord status bot sends. Returns the parsed
# JSON reply, or $null when nothing answers.
function Invoke-FS13Topic([string]$Query, [int]$Port = 25567, [int]$TimeoutMs = 5000) {
    $payload = [System.Text.Encoding]::UTF8.GetBytes("?$Query")
    $length = $payload.Length + 6
    $packet = [byte[]](@(0x00, 0x83, [byte](($length -shr 8) -band 0xFF), [byte]($length -band 0xFF), 0, 0, 0, 0, 0) + $payload + @(0))
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $connect = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $connect.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $null }
        $client.EndConnect($connect)
        $stream = $client.GetStream()
        $stream.ReadTimeout = $TimeoutMs
        $stream.Write($packet, 0, $packet.Length)
        $header = New-Object byte[] 5
        $read = 0
        while ($read -lt 5) { $n = $stream.Read($header, $read, 5 - $read); if ($n -le 0) { return $null }; $read += $n }
        if ($header[0] -ne 0x00 -or $header[1] -ne 0x83 -or $header[4] -ne 0x06) { return $null }
        $bodyLength = ([int]$header[2] -shl 8) + [int]$header[3] - 1
        $body = New-Object byte[] ([Math]::Max(0, $bodyLength))
        $read = 0
        while ($read -lt $bodyLength) { $n = $stream.Read($body, $read, $bodyLength - $read); if ($n -le 0) { break }; $read += $n }
        $text = [System.Text.Encoding]::UTF8.GetString($body, 0, $read).TrimEnd([char]0)
        try { return ($text | ConvertFrom-Json) } catch { return $null }
    } catch {
        return $null
    } finally {
        $client.Close()
    }
}

# get_serverstatus's data (players, persistence_ready, saving, saved_ago, ...), or $null when the game
# server does not answer.
function Get-FS13ServerStatus([int]$Port = 25567) {
    $reply = Invoke-FS13Topic '{"query":"get_serverstatus"}' $Port
    if ($reply -and $reply.data) { return $reply.data }
    return $null
}

# The programs of this checkout that are running: the game server (OpenDreamServer.dll), the window
# running run-opendream.ps1, and the account service (FS13.Auth.dll serve). Matched by command line,
# so a server of another folder is never touched.
function Get-FS13Processes {
    $root = $OpenDreamRepoRoot
    $all = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine })
    [pscustomobject]@{
        Server   = @($all | Where-Object { $_.CommandLine -like '*OpenDreamServer.dll*' -and $_.CommandLine -like "*$root*" })
        Launcher = @($all | Where-Object { $_.CommandLine -like '*run-opendream.ps1*' -and $_.CommandLine -like "*$root*" })
        Auth     = @($all | Where-Object { $_.CommandLine -like '*FS13.Auth.dll*serve*' -and $_.CommandLine -like "*$root*" })
    }
}
