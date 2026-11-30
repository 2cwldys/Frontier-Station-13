@echo off
:: Builds the player download into dist\ (see make-client-package.ps1 for everything it does).
:: Double-click it, or pass options, for example:
::   make-client-package -GameServer play.example.org:1212 -AuthUrl https://auth.example.org/
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0make-client-package.ps1" %*
echo.
pause
