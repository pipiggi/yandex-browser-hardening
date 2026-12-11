@echo off
rem Yandex Browser hardening - run this file (double-click).
rem Asks for administrator rights, then applies the hardening.
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\Harden-YandexBrowser.ps1" -PauseAtEnd %*
exit /b %errorlevel%
