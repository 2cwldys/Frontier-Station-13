<#
.SYNOPSIS
    Builds the Frontier Station 13 player downloads into dist\ : the OpenDream
    game client, the FS13.Login sign-in tool and the settings players need, for
    Windows and Linux in one run. Players install nothing: the .NET runtime is
    inside every package.

.DESCRIPTION
    Output (dist\ is not tracked by git), for each platform:

      dist\fs13-client-<platform>\            the player folder
          FS13.Login.exe  (Windows)           players start this
          FS13.Login      (Linux)
          install-dependencies.sh (Linux)     installs the system libraries the client needs
          config.ini                          game server, account server, update address (Notepad)
          README.txt                          instructions for players
          client\                             the game client: engine, resources, browser
              client-version.txt              fs13-<engine commit>
              requirements.txt                what FS13.Login checks before starting it
      Windows:
      dist\fs13-client-win-x64.zip              GIVE THIS TO WINDOWS PLAYERS (the folder above)
      dist\fs13-client-update-win-x64.zip       client\ alone, for automatic updates (-ClientUrl)
      Linux (tar.gz keeps the programs' execute permission, which a zip made on Windows cannot):
      dist\fs13-client-linux-x64.tar.gz         GIVE THIS TO LINUX PLAYERS
      dist\fs13-client-update-linux-x64.tar.gz  client\ alone, for automatic updates

    Both packages hold the same client build, the same FS13.Login and the same
    settings; only the platform files differ. The game itself (icons, sounds,
    maps, interface) is not in any package: the server sends it to every client
    when it connects, so game updates need no new package. Rebuild the packages
    when the engine fork changes (a new client-version) or when the addresses in
    config.ini change.

    What the client needs from the system, and how it gets there:
      Windows  Microsoft's Visual C++ runtime, which the engine's native libraries
               (SDL3, OpenAL, FreeType, ...) are linked against. requirements.txt
               names the minimum version (from the libraries' toolset); FS13.Login
               checks it and offers to install it from Microsoft.
      Linux    the distribution's graphics, sound, font and browser libraries.
               install-dependencies.sh (scripts\opendream\install-client-dependencies.sh)
               installs them with apt, dnf, zypper or pacman; FS13.Login runs its
               check and offers to run it. The build warns when a Linux library the
               client needs is not in that script.

    Everything it needs comes from this repository (scripts\opendream\opendream-env.ps1):
    the pinned .NET SDK is used if installed, otherwise downloaded once into
    .dotnet\ (gitignored); the engine is the engine\ submodule, fetched with its
    own submodules on first use. The first run takes several minutes.

    macOS is not built: the engine has no macOS build of its embedded browser,
    which FS13's chat, status panel, tgui windows and character setup run in.

.PARAMETER Platform
    all (default: Windows and Linux), win-x64 or linux-x64.

.PARAMETER GameServer
    host:port players connect to, written to config.ini. Without it
    players are asked once.

.PARAMETER AuthUrl
    The account service players sign in with. Default: PUBLIC_URL from
    config\authconfig.txt. Must be reachable by players (not 127.0.0.1).

.PARAMETER ClientUrl
    Where you will host the update archives. Either the folder address, ending
    in / (each package then names its own file in it, e.g.
    https://github.com/you/repo/releases/latest/download/), or, when building
    one platform, the full address of that platform's update file. Without it
    FS13.Login never updates the client by itself; players download a new
    package instead.

.PARAMETER OutDir
    Default: dist\ in this repository.

.EXAMPLE
    .\make-client-package.ps1
    .\make-client-package.ps1 -GameServer play.example.org:1212 -AuthUrl https://auth.example.org/
    .\make-client-package.ps1 -Platform linux-x64
#>
param(
    [ValidateSet('all', 'win-x64', 'linux-x64')]
    [string]$Platform = 'all',
    [string]$GameServer = '',
    [string]$AuthUrl = '',
    [string]$ClientUrl = '',
    [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $OutDir) { $OutDir = Join-Path $RepoRoot 'dist' }

. (Join-Path $PSScriptRoot 'opendream-env.ps1')
# One heavy job at a time, four threads, idle priority (Invoke-HeavyJob, opendream-env.ps1).
$heavy = Invoke-HeavyJob $PSCommandPath $PSBoundParameters 'make-client-package'; if ($null -ne $heavy) { exit $heavy }

function Copy-Tree([string]$From, [string]$To) {
    & robocopy $From $To /E /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "copying $From failed (robocopy $LASTEXITCODE)" }
    $global:LASTEXITCODE = 0
}

function Read-CString([System.IO.BinaryReader]$Reader) {
    $text = New-Object System.Text.StringBuilder
    while (($c = $Reader.ReadByte()) -ne 0) { [void]$text.Append([char]$c) }
    return $text.ToString()
}

# ---- Windows binaries: linker version and imported DLLs (PE headers) ----
function Get-PeInfo([string]$Path) {
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $r = New-Object System.IO.BinaryReader($fs)
        if ($fs.Length -lt 64 -or $r.ReadUInt16() -ne 0x5A4D) { return $null }
        $fs.Position = 0x3C
        $pe = $r.ReadInt32()
        if ($pe -le 0 -or $pe + 24 -ge $fs.Length) { return $null }
        $fs.Position = $pe
        if ($r.ReadUInt32() -ne 0x4550) { return $null }
        $fs.Position = $pe + 6
        $sectionCount = $r.ReadUInt16()
        $fs.Position = $pe + 20
        $optionalSize = $r.ReadUInt16()
        $optional = $pe + 24
        $fs.Position = $optional
        $magic = $r.ReadUInt16()
        $linkerMajor = $r.ReadByte()
        $linkerMinor = $r.ReadByte()
        $directories = $optional + $(if ($magic -eq 0x20B) { 112 } else { 96 })
        $fs.Position = $directories + 8
        $importRva = $r.ReadUInt32()
        $fs.Position = $directories + 14 * 8
        $clrRva = $r.ReadUInt32()
        $info = @{ Linker = [version]"$linkerMajor.$linkerMinor"; Managed = ($clrRva -ne 0); Imports = @() }
        if ($info.Managed -or $importRva -eq 0) { return $info }

        $sections = @()
        for ($i = 0; $i -lt $sectionCount; $i++) {
            $fs.Position = $optional + $optionalSize + $i * 40 + 8
            $virtualSize = $r.ReadUInt32()
            $virtualAddress = $r.ReadUInt32()
            $rawSize = $r.ReadUInt32()
            $rawPointer = $r.ReadUInt32()
            $sections += , @($virtualAddress, [Math]::Max($virtualSize, $rawSize), $rawPointer)
        }
        $toOffset = {
            param($rva)
            foreach ($s in $sections) {
                if ($rva -ge $s[0] -and $rva -lt $s[0] + $s[1]) { return [long]($rva - $s[0] + $s[2]) }
            }
            return $null
        }
        $descriptor = & $toOffset $importRva
        while ($null -ne $descriptor) {
            $fs.Position = $descriptor + 12
            $nameRva = $r.ReadUInt32()
            if ($nameRva -eq 0) { break }
            $nameOffset = & $toOffset $nameRva
            if ($null -eq $nameOffset) { break }
            $fs.Position = $nameOffset
            $info.Imports += (Read-CString $r)
            $descriptor += 20
        }
        return $info
    }
    finally { $fs.Dispose() }
}

# ---- Linux binaries: the shared libraries an ELF file needs (DT_NEEDED) ----
function Test-Elf([string]$Path) {
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $head = New-Object byte[] 4
        $read = $fs.Read($head, 0, 4)
        return ($read -eq 4 -and $head[0] -eq 0x7F -and $head[1] -eq 0x45 -and $head[2] -eq 0x4C -and $head[3] -eq 0x46)
    }
    finally { $fs.Dispose() }
}

function Get-ElfNeeded([string]$Path) {
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $r = New-Object System.IO.BinaryReader($fs)
        $ident = $r.ReadBytes(16)
        if ($ident.Length -lt 16 -or $ident[0] -ne 0x7F -or $ident[4] -ne 2) { return @() }   # 64-bit ELF only
        $fs.Position = 0x28
        $sectionTable = $r.ReadInt64()
        $fs.Position = 0x3A
        $sectionSize = $r.ReadUInt16()
        $sectionCount = $r.ReadUInt16()
        $sections = @()
        for ($i = 0; $i -lt $sectionCount; $i++) {
            $fs.Position = $sectionTable + $i * $sectionSize + 4
            $type = $r.ReadUInt32()
            $fs.Position = $sectionTable + $i * $sectionSize + 24
            $offset = $r.ReadInt64()
            $size = $r.ReadInt64()
            $link = $r.ReadUInt32()
            $sections += , @($type, $offset, $size, $link)
        }
        $needed = @()
        foreach ($s in $sections) {
            if ($s[0] -ne 6) { continue }   # SHT_DYNAMIC
            $strings = $sections[$s[3]]
            for ($o = 0; $o -lt $s[2]; $o += 16) {
                $fs.Position = $s[1] + $o
                $tag = $r.ReadInt64()
                $value = $r.ReadInt64()
                if ($tag -eq 0) { break }
                if ($tag -eq 1) {   # DT_NEEDED
                    $fs.Position = $strings[1] + $value
                    $needed += (Read-CString $r)
                }
            }
        }
        return , $needed
    }
    finally { $fs.Dispose() }
}

# ---- .tar.gz with Unix permissions (the Linux packages) ----
# ustar headers, with a PAX "path" record for names longer than 100 bytes or not plain ASCII.
# Programs (ELF files) and shell scripts get 0755, other files 0644, folders 0755.
$TarUtf8 = New-Object System.Text.UTF8Encoding($false)

function Get-TarNumber([long]$Value, [int]$Digits) {
    return [System.Text.Encoding]::ASCII.GetBytes(([Convert]::ToString($Value, 8)).PadLeft($Digits, '0') + [char]0)
}

function Set-TarField([byte[]]$Header, [int]$Offset, [byte[]]$Value, [int]$Max) {
    [Array]::Copy($Value, 0, $Header, $Offset, [Math]::Min($Value.Length, $Max))
}

function New-TarHeader([byte[]]$Name, [long]$Size, [int]$Mode, [char]$Type, [long]$MTime) {
    $h = New-Object byte[] 512
    Set-TarField $h 0 $Name 100
    Set-TarField $h 100 (Get-TarNumber $Mode 7) 8
    Set-TarField $h 108 (Get-TarNumber 0 7) 8
    Set-TarField $h 116 (Get-TarNumber 0 7) 8
    Set-TarField $h 124 (Get-TarNumber $Size 11) 12
    Set-TarField $h 136 (Get-TarNumber $MTime 11) 12
    $h[156] = [byte][char]$Type
    Set-TarField $h 257 ([System.Text.Encoding]::ASCII.GetBytes('ustar' + [char]0 + '00')) 8
    for ($i = 148; $i -lt 156; $i++) { $h[$i] = 32 }
    $sum = 0
    foreach ($b in $h) { $sum += $b }
    Set-TarField $h 148 ([System.Text.Encoding]::ASCII.GetBytes(([Convert]::ToString($sum, 8)).PadLeft(6, '0') + [char]0 + ' ')) 8
    return , $h
}

function Write-TarPadding($Stream, [long]$Size) {
    $pad = (512 - ($Size % 512)) % 512
    if ($pad -gt 0) { $Stream.Write((New-Object byte[] $pad), 0, $pad) }
}

function Write-TarEntry($Stream, [string]$Name, [long]$Size, [int]$Mode, [char]$Type, [long]$MTime) {
    $nameBytes = $TarUtf8.GetBytes($Name)
    if ($nameBytes.Length -gt 100 -or $Name -match '[^\x20-\x7E]') {
        $body = $TarUtf8.GetBytes(" path=$Name`n")
        $length = $body.Length + 1
        while ($length -ne ("$length".Length + $body.Length)) { $length = "$length".Length + $body.Length }
        $record = [byte[]]([System.Text.Encoding]::ASCII.GetBytes("$length") + $body)
        $paxName = [System.Text.Encoding]::ASCII.GetBytes('PaxHeader/' + ($Name -replace '[^\x20-\x7E]', '_'))
        $pax = New-TarHeader $paxName $record.Length 420 'x' $MTime
        $Stream.Write($pax, 0, 512)
        $Stream.Write($record, 0, $record.Length)
        Write-TarPadding $Stream $record.Length
        $nameBytes = [System.Text.Encoding]::ASCII.GetBytes(($Name -replace '[^\x20-\x7E]', '_'))
    }
    $header = New-TarHeader $nameBytes $Size $Mode $Type $MTime
    $Stream.Write($header, 0, 512)
}

function Write-TarGz([string]$SourceDir, [string]$Destination, [string]$TopFolder) {
    $root = (Resolve-Path $SourceDir).Path.TrimEnd('\')
    $out = [System.IO.File]::Create($Destination)
    $gz = New-Object System.IO.Compression.GZipStream($out, [System.IO.Compression.CompressionLevel]::Optimal)
    try {
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if ($TopFolder) { Write-TarEntry $gz "$TopFolder/" 0 493 '5' $now }
        foreach ($item in (Get-ChildItem -LiteralPath $root -Recurse -Force | Sort-Object FullName)) {
            $relative = $item.FullName.Substring($root.Length + 1).Replace('\', '/')
            if ($TopFolder) { $relative = "$TopFolder/$relative" }
            $mtime = ([DateTimeOffset]$item.LastWriteTimeUtc).ToUnixTimeSeconds()
            if ($item.PSIsContainer) {
                Write-TarEntry $gz "$relative/" 0 493 '5' $mtime
                continue
            }
            $mode = 420                                                                      # 0644
            if ($item.Extension -eq '.sh' -or (Test-Elf $item.FullName)) { $mode = 493 }     # 0755
            Write-TarEntry $gz $relative $item.Length $mode '0' $mtime
            $in = [System.IO.File]::OpenRead($item.FullName)
            try { $in.CopyTo($gz) } finally { $in.Dispose() }
            Write-TarPadding $gz $item.Length
        }
        $gz.Write((New-Object byte[] 1024), 0, 1024)   # end of archive
    }
    finally {
        $gz.Dispose()
        $out.Dispose()
    }
}

# The archives a run replaces must not be open elsewhere (7-Zip, an upload): checked before anything is built.
function Assert-ArchivesWritable([string[]]$Platforms) {
    foreach ($p in $Platforms) {
        foreach ($name in @("fs13-client-$p.zip", "fs13-client-$p.tar.gz", "fs13-client-update-$p.zip", "fs13-client-update-$p.tar.gz")) {
            $path = Join-Path $OutDir $name
            if (-not (Test-Path $path)) { continue }
            try { [System.IO.File]::Open($path, 'Open', 'ReadWrite', 'None').Close() }
            catch { throw "$path is open in another program (7-Zip, an upload, ...). Close it and run this again." }
        }
    }
}

# ---- one platform ----
function New-ClientPackage([string]$Platform, [string]$EngineSrc, [string]$EngineSha) {
    $forWindows = $Platform -eq 'win-x64'
    $folderName = "fs13-client-$Platform"
    $pkg = Join-Path $OutDir $folderName
    $clientTree = Join-Path $pkg 'client'
    if (Test-Path $pkg) { Remove-Item -Recurse -Force $pkg }
    New-Item -ItemType Directory -Force -Path $clientTree | Out-Null

    # ---- 1. the game client: engine build with its own .NET runtime (FULL_RELEASE, like the engine's packages) ----
    Write-Host ">>> [$Platform] Building the game client. The first run takes a few minutes."
    # TargetOS picks the engine's platform code at compile time (path separators, windowing, natives).
    # Left out, the engine assumes the system it is built on, and a Linux client built on Windows
    # looks for Resources\EngineFonts\... with backslashes. The engine's own packaging sets it too.
    $targetOs = if ($forWindows) { 'Windows' } else { 'Linux' }
    Push-Location $EngineSrc
    try {
        & $dotnet publish OpenDreamClient/OpenDreamClient.csproj -c Release -r $Platform --self-contained true /p:FullRelease=True /p:TargetOS=$targetOs -o $clientTree -nodeReuse:false /v:m | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "building the $Platform client failed (dotnet publish exit $LASTEXITCODE)" }
    }
    finally { Pop-Location }
    # Robust.Client is the program FS13.Login starts. With the .NET runtime in the same folder, .NET's
    # launcher only treats it as an app when a deps file named after it sits beside it; without one it
    # reads the first argument as the app to run. The client project's deps file lists everything here.
    $clientDeps = Join-Path $clientTree 'Robust.Client.deps.json'
    if (-not (Test-Path $clientDeps)) { Copy-Item (Join-Path $clientTree 'OpenDreamClient.deps.json') $clientDeps }

    # A runtime-specific publish also leaves bin\Content.Client\<platform>\ behind; a client run from
    # the engine checkout would then find its assemblies twice and refuse to start.
    $leftover = Join-Path $EngineSrc "bin\Content.Client\$Platform"
    if (Test-Path $leftover) { Remove-Item -Recurse -Force $leftover }

    # Resources\ = the engine's own resources plus OpenDream's, then FS13's branding on top.
    foreach ($resourceDir in @('RobustToolbox\Resources', 'Resources')) {
        Copy-Tree (Join-Path $EngineSrc $resourceDir) (Join-Path $clientTree 'Resources')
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
    $cefCandidates = @((Join-Path $EngineSrc "bin\Content.Client\runtimes\$Platform\native\cef_resources"))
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
    "fs13-$EngineSha" | Set-Content -Path (Join-Path $clientTree 'client-version.txt') -Encoding ASCII

    # ---- 2. what the client needs from the system ----
    $requirements = @('# What FS13.Login checks before it starts the client (written by make-client-package).')
    if ($forWindows) {
        # The newest Visual C++ toolset among the native libraries that link against its runtime: the
        # redistributable must be at least that version.
        $vcMinimum = $null
        foreach ($dll in Get-ChildItem -Path $clientTree -Filter '*.dll') {
            $info = Get-PeInfo $dll.FullName
            if ($null -eq $info -or $info.Managed) { continue }
            if (@($info.Imports | Where-Object { $_ -match '^(vcruntime140(_1)?|msvcp140(_\d+)?)\.dll$' }).Count -eq 0) { continue }
            if ($null -eq $vcMinimum -or $info.Linker -gt $vcMinimum) { $vcMinimum = $info.Linker }
        }
        if ($vcMinimum) {
            $requirements += "VCRUNTIME $vcMinimum"
            Write-Host ">>> [$Platform] Needs the Visual C++ runtime $vcMinimum or newer (FS13.Login checks it)"
        }
    }
    else {
        # Every library a Linux binary here needs must come with the package, with the base system, or
        # from install-dependencies.sh.
        $installer = Join-Path $PSScriptRoot 'install-client-dependencies.sh'
        $listed = Get-Content -Raw $installer
        $carried = @{}
        Get-ChildItem -Path $clientTree -Recurse -File | ForEach-Object { $carried[$_.Name] = $true }
        $baseSystem = '^(ld-linux-x86-64\.so\.2|libc\.so\.6|libm\.so\.6|libdl\.so\.2|libpthread\.so\.0|librt\.so\.1|libgcc_s\.so\.1|libstdc\+\+\.so\.6|libutil\.so\.1|libresolv\.so\.2|liblttng-ust\.so\.\d+)$'
        $missing = @{}
        foreach ($file in Get-ChildItem -Path $clientTree -Recurse -File) {
            if (-not (Test-Elf $file.FullName)) { continue }
            foreach ($lib in (Get-ElfNeeded $file.FullName)) {
                if ($carried[$lib] -or $lib -match $baseSystem -or $listed.Contains("$lib|")) { continue }
                $missing[$lib] = $file.Name
            }
        }
        foreach ($lib in $missing.Keys | Sort-Object) {
            Write-Host "WARNING: $lib (needed by $($missing[$lib])) is not in scripts\opendream\install-client-dependencies.sh; add it there." -ForegroundColor Yellow
        }
        Copy-Item $installer (Join-Path $pkg 'install-dependencies.sh')
    }
    $requirements | Set-Content -Path (Join-Path $clientTree 'requirements.txt') -Encoding ASCII

    # ---- 3. FS13.Login: one file, runtime included ----
    Write-Host ">>> [$Platform] Building FS13.Login"
    & $dotnet publish (Join-Path $RepoRoot 'tools\auth\FS13.Login\FS13.Login.csproj') -c Release -r $Platform --self-contained true `
        -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true `
        -o $pkg -nodeReuse:false /v:m | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "building FS13.Login for $Platform failed (dotnet publish exit $LASTEXITCODE)" }
    Get-ChildItem -Path $pkg -Filter '*.pdb' | Remove-Item -Force

    # ---- 4. settings and instructions ----
    $updateName = if ($forWindows) { "fs13-client-update-$Platform.zip" } else { "fs13-client-update-$Platform.tar.gz" }
    $packageName = if ($forWindows) { "$folderName.zip" } else { "$folderName.tar.gz" }
    $updateUrl = ''
    if ($ClientUrl) { $updateUrl = if ($clientUrlIsFolder) { "$ClientUrl$updateName" } else { $ClientUrl } }
    $settings = @(
        '; FS13.Login settings. Edit with Notepad and save; FS13.Login reads them at every start.',
        '; A line starting with ; is switched off. Command-line options (--server, --auth) win over these.',
        '',
        '; The game server to join, address:port. OpenDream servers use port 1212.',
        '; Switched off, FS13.Login asks for it.',
        $(if ($GameServer) { "SERVER = $GameServer" } else { ';SERVER = play.example.org:1212' }),
        '',
        '; The accounts the sign-in menu offers, in this order: fs13 and ss14. The first is choice 1 and what',
        '; Enter picks; leave one out to offer only the other. This only orders the menu: who keeps a name both',
        '; systems have is the server''s NAME_CLASH setting.',
        'ACCOUNTS = fs13, ss14',
        '',
        '; Frontier Station 13 accounts: the server owner''s account service.',
        $(if ($AuthUrl) { "AUTH = $AuthUrl" } else { ';AUTH = https://auth.example.org/' }),
        '',
        '; Space Station 14 accounts: Space Station 14''s account service.',
        'SS14_AUTH = https://auth.spacestation14.com/',
        '',
        '; Where FS13.Login downloads a new client when the server moves to one. Switched off: no automatic updates.',
        $(if ($updateUrl) { "CLIENT_URL = $updateUrl" } else { ";CLIENT_URL = https://example.org/$updateName" }),
        '',
        '; Keep the sign-in on this computer: yes (the default) or no. With no, nothing is saved and every',
        '; start asks for the password (for a shared computer). With yes, FS13.Login still shows the saved',
        '; login at every start: Enter keeps it, F forgets it.',
        ';REMEMBER = no',
        '',
        '; Another game client to start instead of client\Robust.Client (developers only).',
        ';CLIENT = C:\path\to\Robust.Client.exe'
    )
    $settings | Set-Content -Path (Join-Path $pkg 'config.ini') -Encoding ASCII

    if ($forWindows) {
        $howTo = @"
HOW TO PLAY
  1. Unzip this folder anywhere you like.
  2. Run FS13.Login.exe. Nothing else needs installing. If Windows lacks
     Microsoft's Visual C++ runtime, FS13.Login offers to install it from
     Microsoft first.
     The first time it asks whether you have a Frontier Station 13 account, a
     Space Station 14 account, or want to create a Frontier Station 13 account,
     then your username and password.
  3. It starts the game and connects you to the server.
"@
        $forget = 'FS13.Login.exe --forget'
    }
    else {
        $howTo = @"
HOW TO PLAY
  1. Unpack it anywhere:  tar xzf $packageName
  2. In a terminal:       cd $folderName
                          ./FS13.Login
     The first time it checks the system libraries the game needs and offers to
     install any that are missing (./install-dependencies.sh, which asks for your
     password through sudo). Then it asks whether you have a Frontier Station 13
     account, a Space Station 14 account, or want to create a Frontier Station 13
     account, then your username and password.
  3. It starts the game and connects you to the server. Keep the terminal open
     while you play: closing it closes the game.
"@
        $forget = './FS13.Login --forget'
    }
    @"
Frontier Station 13 -- player download ($Platform), built $(Get-Date -Format 'yyyy-MM-dd'), client build fs13-$EngineSha

$howTo
SIGNING IN
  FS13.Login keeps you signed in on this computer (never your password) and
  renews the sign-in by itself each time you play, so it only asks again after
  a few weeks away. To sign out: $forget

SETTINGS
  config.ini beside FS13.Login holds the game server and account server
  addresses. Open it with Notepad (or any text editor) to change them.

Your username is your in-game name. Keep your password to yourself: only the
account server sees it, never the game server.

UPDATES
  The game itself comes from the server every time you connect, so game updates
  need nothing from you. When the server moves to a newer client, FS13.Login
  downloads it by itself, if this package was set up with an update address.

Space Station 14 launcher users can also join without this download: add the
game server under Direct Connect.
"@ | Set-Content -Path (Join-Path $pkg 'README.txt') -Encoding ASCII

    # ---- 5. the archives ----
    Write-Host ">>> [$Platform] Packing"
    $archive = Join-Path $OutDir $packageName
    $update = Join-Path $OutDir $updateName
    foreach ($ext in @('zip', 'tar.gz')) {
        foreach ($stale in @((Join-Path $OutDir "$folderName.$ext"), (Join-Path $OutDir "fs13-client-update-$Platform.$ext"))) {
            if (Test-Path $stale) { Remove-Item $stale -Force }
        }
    }
    if ($forWindows) {
        [System.IO.Compression.ZipFile]::CreateFromDirectory($pkg, $archive, [System.IO.Compression.CompressionLevel]::Optimal, $true)
        [System.IO.Compression.ZipFile]::CreateFromDirectory($clientTree, $update, [System.IO.Compression.CompressionLevel]::Optimal, $false)
    }
    else {
        Write-TarGz $pkg $archive $folderName
        Write-TarGz $clientTree $update ''
    }
    return [pscustomobject]@{ Platform = $Platform; Archive = $archive; Update = $update; Folder = $pkg; UpdateUrl = $updateUrl }
}

try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $platforms = if ($Platform -eq 'all') { @('win-x64', 'linux-x64') } else { @($Platform) }
    $clientUrlIsFolder = $ClientUrl -and -not ($ClientUrl -match '\.(zip|tar\.gz)$')
    if ($ClientUrl -and -not $clientUrlIsFolder -and $platforms.Count -gt 1) {
        throw '-ClientUrl names one file, but more than one platform is being built: give the folder address (ending in /), or build one platform with -Platform.'
    }
    if ($clientUrlIsFolder -and -not $ClientUrl.EndsWith('/')) { $ClientUrl += '/' }

    $dotnet = Get-OpenDreamDotnet
    $engineSrc = Get-OpenDreamEngineSource
    $engineSha = (& git -C $engineSrc rev-parse --short HEAD).Trim()
    $expected = ''
    $treeLine = & git -C $RepoRoot ls-tree HEAD engine 2>$null
    if ($treeLine -match '\s([0-9a-f]{40})\s') { $expected = $Matches[1].Substring(0, $engineSha.Length) }
    Write-Host ">>> .NET SDK:      $dotnet ($(& $dotnet --version))"
    Write-Host ">>> Engine source: $engineSrc (commit $engineSha)"
    Write-Host ">>> Platforms:     $($platforms -join ', ')"
    if ($expected -and $expected -ne $engineSha) {
        Write-Host "WARNING: this game expects engine commit $expected, the engine source is at $engineSha." -ForegroundColor Yellow
        Write-Host "         Players with this client may not match your server. Check out $expected in $engineSrc." -ForegroundColor Yellow
    }

    if (-not $AuthUrl) {
        $authConfig = Join-Path $RepoRoot 'config\authconfig.txt'
        if (Test-Path $authConfig) {
            foreach ($line in Get-Content $authConfig) {
                if ($line -match '^\s*PUBLIC_URL\s+(\S+)') { $AuthUrl = $Matches[1] }
            }
        }
    }
    $localOnly = $AuthUrl -match '://(127\.0\.0\.1|localhost)[:/]'
    $serverLocal = $GameServer -match '^(127\.0\.0\.1|localhost)(:|$)'

    Assert-ArchivesWritable $platforms
    $built = @()
    try {
        foreach ($p in $platforms) { $built += New-ClientPackage $p $engineSrc $engineSha }
    }
    finally {
        # The package builds share the engine's own client build folder (bin\Content.Client), and a build
        # for another system or runtime leaves it emptied or built for that system. A server started from
        # this engine sends that folder's client code to every player who connects and stops without it,
        # so it is built again here, for this machine, exactly as build-opendream leaves it.
        if (Test-Path (Join-Path $engineSrc 'bin\Content.Server\OpenDreamServer.dll')) {
            Write-Host ">>> Rebuilding the engine's own client build (bin\Content.Client), which the server needs"
            Push-Location $engineSrc
            try { & $dotnet build OpenDreamClient/OpenDreamClient.csproj -c Release -nodeReuse:false /v:q | Out-Host }
            finally { Pop-Location }
            if ($LASTEXITCODE -ne 0) {
                Write-Host "WARNING: rebuilding bin\Content.Client failed; run in $engineSrc : dotnet build OpenDreamClient/OpenDreamClient.csproj -c Release" -ForegroundColor Yellow
            }
        }
    }

    $mb = { param($path) '{0:N0} MB' -f ((Get-Item $path).Length / 1MB) }
    Write-Host ''
    Write-Host '===== CLIENT PACKAGES ====='
    foreach ($b in $built) {
        Write-Host "[$($b.Platform)]"
        Write-Host "  Give players:   $($b.Archive)  ($(& $mb $b.Archive))"
        Write-Host "  Update file:    $($b.Update)  ($(& $mb $b.Update))"
        Write-Host "  Unpacked copy:  $($b.Folder)"
        Write-Host "  Auto-update:    $(if ($b.UpdateUrl) { $b.UpdateUrl } else { 'off (no -ClientUrl)' })"
    }
    Write-Host "Client build:     fs13-$engineSha"
    Write-Host "Account server:   $(if ($AuthUrl) { $AuthUrl } else { '(players type it in)' })"
    Write-Host "Game server:      $(if ($GameServer) { $GameServer } else { '(players type it in)' })"
    if (-not $GameServer) {
        Write-Host ''
        Write-Host 'NOTE: no game server given (-GameServer): players are asked for it, or set SERVER in config.ini.' -ForegroundColor Yellow
    }
    elseif ($serverLocal) {
        Write-Host ''
        Write-Host "NOTE: the game server address is $GameServer, which only works on this PC." -ForegroundColor Yellow
        Write-Host '      For other players, rebuild with -GameServer <your public address>:1212.' -ForegroundColor Yellow
    }
    if ($localOnly) {
        Write-Host ''
        Write-Host "NOTE: the account server address is $AuthUrl, which only works on this PC." -ForegroundColor Yellow
        Write-Host '      For other players, rebuild with -AuthUrl set to its public HTTPS address.' -ForegroundColor Yellow
    }
    Write-Host '==========================='
    exit 0
}
catch {
    Write-Host ''
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
