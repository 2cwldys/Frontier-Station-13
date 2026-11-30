@echo off
:: One-time MariaDB store for the FS13 account service inside the game's own
:: Docker database. Wrapper for auth-db-setup.ps1 -- arguments pass through.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0auth-db-setup.ps1" %*
