@echo off
rem Show current hardening status (read-only, no admin rights needed).
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\Harden-YandexBrowser.ps1" -Status -PauseAtEnd %*
endlocal
