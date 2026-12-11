@echo off
rem Roll back all changes made by Harden.cmd (uses the latest backup).
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\Restore-YandexBrowser.ps1" -PauseAtEnd %*
exit /b %errorlevel%
