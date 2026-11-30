@echo off
:: Start the OpenDream server on this checkout's compiled game. Wrapper for
:: run-opendream.ps1 -- arguments pass through (-Port 27016, --cvar key=value).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0run-opendream.ps1" %*
