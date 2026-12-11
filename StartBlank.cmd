@echo off
setlocal
for %%P in ("%ProgramFiles%\Yandex\YandexBrowser\Application\browser.exe" "%ProgramFiles(x86)%\Yandex\YandexBrowser\Application\browser.exe" "%LOCALAPPDATA%\Yandex\YandexBrowser\Application\browser.exe") do (
    if exist "%%~P" (
        start "" "%%~P" --enable-features=TabloVisibleSetting,ShowNtpBannerSetting --new-window "%~dp0assets\blank.html"
        exit /b 0
    )
)
echo Yandex Browser was not found.
pause
exit /b 1
