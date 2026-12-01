@echo off
:: Joins the OpenDream game server on this PC: FS13.Login asks for the account, then the game starts.
:: Wrapper for opendream-connect.ps1 (-Forget, -Ss14, -Register, -NoSignIn, -Username, -Server).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0opendream-connect.ps1" %*
if errorlevel 1 pause
