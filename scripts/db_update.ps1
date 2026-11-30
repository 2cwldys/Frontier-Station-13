<#
.SYNOPSIS
    Apply any missing database schema changes by re-running all migration files.
    Already-applied migrations are skipped silently (--force flag).
    Safe to run at any time -- will only create what is missing.

.PARAMETER Database
    Schema to migrate inside the aurora-db container. Default aurora_persist
    (the live server). A second server on the same machine -- e.g. the
    OpenDream one during the engine transition -- gets its own schema here
    (say aurora_persist_od) and points its config\dbconfig.txt at it, so the
    two never write the same local tables.

.PARAMETER Create
    Create the schema first if it does not exist (CREATE DATABASE IF NOT EXISTS).

.EXAMPLE
    .\db_update.ps1
    .\db_update.ps1 -Database aurora_persist_od -Create
#>
param(
    [string]$Database = "aurora_persist",
    [switch]$Create
)

if ($Database -notmatch '^[A-Za-z0-9_]+$') {
    Write-Host "Database must be letters, digits or underscores only -- got '$Database'." -ForegroundColor Yellow
    exit 1
}

$Root    = Split-Path $PSScriptRoot -Parent
$sqlDir  = Join-Path $Root "SQL\migrate-2023"

if ($Create) {
    Write-Host "Ensuring schema '$Database' exists ..." -ForegroundColor Cyan
    "CREATE DATABASE IF NOT EXISTS ``$Database`` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;" | docker exec -i aurora-db mariadb -u aurora -paurora 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Could not create '$Database' -- is the aurora-db container running, and does the aurora user have CREATE rights?" -ForegroundColor Red
        exit 1
    }
}

Write-Host "Scanning migrations in $sqlDir ..." -ForegroundColor Cyan

$files = Get-ChildItem -Path $sqlDir -Filter "V*.sql" | Sort-Object Name

if ($files.Count -eq 0) {
    Write-Host "No migration files found." -ForegroundColor Yellow
    exit 0
}

$applied  = 0
$skipped  = 0
$failed   = 0

foreach ($file in $files) {
    Write-Host "  $($file.Name) ... " -NoNewline
    $content = Get-Content $file.FullName -Raw
    $result  = $content | docker exec -i aurora-db mariadb -u aurora -paurora --force $Database 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host "OK" -ForegroundColor Green
        $applied++
    } else {
        # --force means non-fatal errors still exit 0 from mariadb; anything
        # non-zero here is a connection failure or similar hard error.
        Write-Host "FAILED" -ForegroundColor Red
        Write-Host "    $result" -ForegroundColor DarkRed
        $failed++
    }
}

Write-Host ""
Write-Host "Done. $applied file(s) processed, $failed hard error(s)." -ForegroundColor Cyan
if ($failed -gt 0) {
    Write-Host "Check that the aurora-db container is running." -ForegroundColor Yellow
}
