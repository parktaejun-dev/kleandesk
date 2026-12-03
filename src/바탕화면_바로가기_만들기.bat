@echo off
setlocal
set "PSX=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%PSX%" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%~dp0FileCleaner.ps1" -CreateShortcut
exit /b 0
