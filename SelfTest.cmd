@echo off
rem Check that the Russian CA (NUC) domain restriction really works in your browser build.
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\Harden-YandexBrowser.ps1" -SelfTest -PauseAtEnd %*
endlocal
