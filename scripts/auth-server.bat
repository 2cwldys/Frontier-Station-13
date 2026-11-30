@echo off
:: Start the FS13 account service (tools\auth\FS13.Auth). Wrapper for
:: auth-server.ps1 -- arguments pass through (-Build, -Config <file>).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0auth-server.ps1" %*
