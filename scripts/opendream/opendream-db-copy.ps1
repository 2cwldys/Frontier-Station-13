<#
.SYNOPSIS
    Makes (or refreshes) the copy of the live database that the OpenDream test server uses, so a test on
    OpenDream never writes to the live one.

.DESCRIPTION
    Copies the live database (config\dbconfig.txt, aurora_persist) into aurora_persist_od in the same MariaDB
    container: a consistent snapshot (one transaction), tables, routines, triggers and events, and gives the
    game's database user access to it. opendream-start-all starts the game server on this copy.
    The copy is replaced as a whole: what the OpenDream server saved there is gone afterwards. It refuses while
    an OpenDream game server of this folder is running. Passwords stay inside the container.

.PARAMETER Target
    The copy's name. Default aurora_persist_od.

.PARAMETER Yes
    Do not ask before replacing an existing copy.

.EXAMPLE
    .\opendream-db-copy.ps1
#>
param(
    [string]$Target = 'aurora_persist_od',
    [switch]$Yes
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'opendream-env.ps1')
$repo = $OpenDreamRepoRoot
$container = 'aurora-db'

$source = 'aurora_persist'
foreach ($line in Get-Content (Join-Path $repo 'config\dbconfig.txt') -ErrorAction SilentlyContinue) {
    if ($line -match '^\s*DATABASE\s+(\S+)') { $source = $Matches[1] }
}
if ($Target -notmatch '^[A-Za-z0-9_]+$' -or $Target -eq $source) {
    Write-Host "ERROR: the copy needs a plain name other than the live database's ($source)." -ForegroundColor Red
    exit 2
}

docker info 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host 'ERROR: Docker is not running. Start Docker Desktop, then run this again.' -ForegroundColor Red; exit 1 }
if ((Get-FS13Processes).Server.Count -gt 0) {
    Write-Host 'ERROR: an OpenDream game server of this folder is running; stop it first (opendream-stop-all).' -ForegroundColor Red
    exit 1
}

# SQL goes in on stdin and the password through MYSQL_PWD inside the container: Windows PowerShell mangles
# double quotes in arguments to native programs, so no argument here carries any.
function Invoke-ContainerSql([string]$Sql) {
    $Sql | docker exec -i $container sh -c 'export MYSQL_PWD=$MARIADB_ROOT_PASSWORD; mariadb -uroot -N' 2>&1 |
        Where-Object { $_ -notmatch 'Warning' }
}

$exists = Invoke-ContainerSql "SHOW DATABASES LIKE '$Target';"
if ($exists -and -not $Yes) {
    if ((Read-Host "Replace the copy $Target with a fresh copy of $source? Everything saved in the copy is lost. (y/N)") -notmatch '^[yY]') { exit 1 }
}

Write-Host ">>> Copying $source into $Target"
Invoke-ContainerSql ("DROP DATABASE IF EXISTS $Target; CREATE DATABASE $Target CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci; " +
    "GRANT ALL PRIVILEGES ON $Target.* TO 'aurora'@'%'; FLUSH PRIVILEGES;") | Out-Host
docker exec -e "FS13_SRC=$source" -e "FS13_DST=$Target" $container sh -c 'export MYSQL_PWD=$MARIADB_ROOT_PASSWORD; mariadb-dump -uroot --single-transaction --routines --triggers --events $FS13_SRC | mariadb -uroot $FS13_DST' 2>&1 |
    Where-Object { $_ -notmatch 'Warning' } | Out-Host
if ($LASTEXITCODE -ne 0) { Write-Host 'ERROR: the copy failed (see above).' -ForegroundColor Red; exit 1 }

$counts = Invoke-ContainerSql ("SELECT (SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$source'), " +
    "(SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$Target');")
Write-Host "Done: $Target is a copy of $source (tables in each: $(($counts | Out-String).Trim() -replace '\s+', ' / '))."
exit 0
