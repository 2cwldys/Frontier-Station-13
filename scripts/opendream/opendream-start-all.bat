@echo off
:: Starts the database, the account service and the game server with its Discord status bot, each
:: in its own window; waits until players can join. Wrapper for opendream-start-all.ps1 (-Minimized, -Port).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0opendream-start-all.ps1" %*
if errorlevel 1 pause
