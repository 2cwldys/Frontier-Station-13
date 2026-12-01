@echo off
:: Stops the game server right after a save (and its Discord status bot), the account service and the
:: database. Wrapper for opendream-stop-all.ps1 (-Now, -KeepDatabase).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0opendream-stop-all.ps1" %*
if errorlevel 1 pause
