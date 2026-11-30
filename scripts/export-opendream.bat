@echo off
:: Produce a self-contained OpenDream server package (engine + game + start
:: scripts + README, secrets replaced by examples). Wrapper for
:: export-opendream.ps1 -- arguments pass through (-Platform linux-x64,
:: -Output <folder>, -SkipEngine).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0export-opendream.ps1" %*
