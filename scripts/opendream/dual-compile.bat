@echo off
:: Compile with BOTH BYOND's DreamMaker and OpenDream's DMCompiler -- the merge
:: gate for the opendream branch. Wrapper for dual-compile.ps1; arguments are
:: passed through (-SkipByond, -SkipOpenDream).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0dual-compile.ps1" %*
