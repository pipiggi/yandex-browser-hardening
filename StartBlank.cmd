@echo off
setlocal
for %%P in ("%ProgramFiles%\Yandex\YandexBrowser\Application\browser.exe" "%ProgramFiles(x86)%\Yandex\YandexBrowser\Application\browser.exe" "%LOCALAPPDATA%\Yandex\YandexBrowser\Application\browser.exe") do (
    if exist "%%~P" (
        start "" "%%~P" --new-window about:blank
        exit /b 0
    )
)
echo Yandex Browser was not found.
pause
exit /b 1
