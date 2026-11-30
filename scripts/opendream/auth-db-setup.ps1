<#
.SYNOPSIS
    One-time setup of a MariaDB store for the FS13 account service inside the
    game's own Docker database container (aurora-db).

.DESCRIPTION
    Optional. The account service runs on SQLite out of the box, and "STORE
    mariadb" with no DB_* lines puts its two tables straight into the game's
    own database (config\dbconfig.txt), which needs no setup at all. Run this
    only if you want the accounts in a schema of their own: it creates that
    schema and a user with rights on it only, through the container's root
    login taken from docker-compose.yml, and prints the DB_* lines to add to
    authconfig.txt. It never touches the game's own schema.

.PARAMETER Database
    Schema name. Default fs13_auth.

.PARAMETER User
    MariaDB login for the service. Default fs13_auth.

.PARAMETER Password
    Its password. Default: generated and printed.

.PARAMETER Container
    Docker container name. Default aurora-db (docker-compose.yml).

.EXAMPLE
    .\auth-db-setup.ps1
#>
param(
    [string]$Database = 'fs13_auth',
    [string]$User = 'fs13_auth',
    [string]$Password = '',
    [string]$Container = 'aurora-db'
)

$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

foreach ($name in @($Database, $User)) {
    if ($name -notmatch '^[A-Za-z0-9_]+$') { throw "Names may only contain letters, digits and underscores: $name" }
}
if (-not $Password) {
    $alphabet = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'.ToCharArray()
    $Password = -join (1..24 | ForEach-Object { $alphabet[(Get-Random -Maximum $alphabet.Length)] })
}
if ($Password -match "['\\]") { throw 'The password may not contain quotes or backslashes.' }

# Root password and published port, from the same files docker compose reads.
$rootPassword = 'aurora_root'
$compose = Get-Content (Join-Path $RepoRoot 'docker-compose.yml')
$inDb = $false
foreach ($line in $compose) {
    if ($line -match '^\s*container_name:\s*(\S+)') { $inDb = ($Matches[1] -eq $Container) }
    if ($inDb -and $line -match '^\s*MARIADB_ROOT_PASSWORD:\s*(\S+)') { $rootPassword = $Matches[1] }
}
$dbPort = '3306'
$envPath = Join-Path $RepoRoot '.env'
if (Test-Path $envPath) {
    foreach ($line in Get-Content $envPath) {
        if ($line -match '^\s*DB_PORT\s*=\s*(\S+)') { $dbPort = $Matches[1] }
    }
}

$sql = @(
    "CREATE DATABASE IF NOT EXISTS ``$Database`` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;",
    "CREATE USER IF NOT EXISTS '$User'@'%' IDENTIFIED BY '$Password';",
    "ALTER USER '$User'@'%' IDENTIFIED BY '$Password';",
    "GRANT ALL PRIVILEGES ON ``$Database``.* TO '$User'@'%';",
    "FLUSH PRIVILEGES;"
) -join ' '

Write-Host ">>> creating schema $Database and user $User in container $Container"
$sql | docker exec -i $Container mariadb -uroot "-p$rootPassword"
if ($LASTEXITCODE -ne 0) { throw "mariadb in container $Container failed ($LASTEXITCODE). Is the database running (scripts\db_start.ps1)?" }

# The credentials go into a dbconfig.txt-style file that .gitignore keeps out of git,
# never into config\authconfig.txt (which is tracked).
$credentials = Join-Path $RepoRoot 'config\auth_dbconfig.txt'
@(
    '# FS13 account service: its own MariaDB schema (written by scripts\opendream\auth-db-setup.ps1). Not tracked by git.',
    'ADDRESS 127.0.0.1',
    "PORT $dbPort",
    "DATABASE $Database",
    "LOGIN $User",
    "PASSWORD $Password"
) | Set-Content -Path $credentials -Encoding ASCII

Write-Host ''
Write-Host "Done. Credentials written to $credentials (gitignored)."
Write-Host 'Put these two lines in config\authconfig.txt (replacing the STORE sqlite line) and restart auth-server.ps1:'
Write-Host ''
Write-Host 'STORE mariadb'
Write-Host 'DB_CONFIG config/auth_dbconfig.txt'
Write-Host ''
Write-Host 'The service creates its tables on first start. Accounts already in the SQLite store are not moved.'
