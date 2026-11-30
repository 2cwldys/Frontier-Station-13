@echo off
:: Build the game for OpenDream (engine lookup, tgui bundles, DMCompiler) and
:: print a structured summary. Never touches the BYOND build. Wrapper for
:: build-opendream.ps1 -- all arguments are passed through (-BuildEngine,
:: -CompileOnly, -Tgui, -Suppress, -WarningLines 40). No pause at the end so
:: it can be run non-interactively from other scripts.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0build-opendream.ps1" %*
