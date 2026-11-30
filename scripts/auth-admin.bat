@echo off
:: Manage FS13 accounts: add / passwd / lock / unlock / show / list. Wrapper for
:: auth-admin.ps1 -- e.g. auth-admin add ccw2007
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0auth-admin.ps1" %*
