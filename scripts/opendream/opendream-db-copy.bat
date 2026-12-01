@echo off
:: Makes or refreshes aurora_persist_od, the copy of the live database the OpenDream test server uses.
:: Wrapper for opendream-db-copy.ps1 (-Target name, -Yes).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0opendream-db-copy.ps1" %*
if errorlevel 1 pause
