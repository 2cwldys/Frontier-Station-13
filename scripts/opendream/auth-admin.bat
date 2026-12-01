@echo off
:: Manage FS13 accounts (add / passwd / lock / unlock / show / list) and the game's
:: bans (bans list / unban / add-ip). Wrapper for auth-admin.ps1 -- e.g.
:: auth-admin add ccw2007, auth-admin bans list
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0auth-admin.ps1" %*
