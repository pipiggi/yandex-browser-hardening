# Полный откат. Системная часть работает под UAC, личная — под исходной учётной записью.
[CmdletBinding()]
param([switch]$Unattended, [switch]$SystemOnly)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'YBH.Common.ps1')
. (Join-Path $PSScriptRoot 'YBH.Startup.ps1')
. (Join-Path $PSScriptRoot 'YBH.NewTab.ps1')

try {
    if ($SystemOnly) {
        if (-not (Test-IsAdmin)) { throw 'Для -SystemOnly запустите PowerShell с правами администратора.' }
        Enter-ChangeLock
        $ownsChangeLock = $true
        $nextBackup = $null
        foreach ($dir in Get-HardeningBackupDirs) {
            $path = Join-Path $dir.FullName 'state.json'
            Assert-BackupPathTrusted $path
            $state = Read-JsonFile $path
            if ($state.Outcome -ne 'Restored') {
                if ($state.ToolVersion -eq '1.0.0' -and $null -eq $state.ExpectedPolicies) {
                    Protect-LegacyPolicyRollback $dir.FullName $nextBackup
                }
                # В том же потоке именованный mutex допускает повторный вход.
                & (Join-Path $PSScriptRoot 'Restore-YandexBrowser.ps1') -BackupPath $dir.FullName -Unattended
                if ($LASTEXITCODE) { throw "Откат остановлен на снимке $($dir.Name). Повторите после устранения ошибки." }
            }
            $nextBackup = $dir.FullName
        }
        return
    }

    if (Test-IsAdmin) { throw 'Откройте RestoreAll.cmd обычным двойным щелчком из своей учётной записи Windows.' }
    $active = Get-LatestBackupDir -SkipRestored
    Write-Note 'Будут восстановлены все активные системные снимки и профили текущего пользователя со снимками. Монитор будет отключён.'
    if ($active) { Write-Note 'Для копии 1.0.0 откат восстанавливает весь раздел политик Яндекс Браузера.' }
    if (-not $Unattended -and -not (Read-YesNo 'Начать полный откат?' -Default $true)) { return }

    $root = Join-Path $env:LOCALAPPDATA 'Yandex\YandexBrowser\User Data'
    Restore-AllNewTabProfiles $root
    if ($active) {
        $argsForUac = @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $PSCommandPath),'-SystemOnly')
        if ($Unattended) { $argsForUac += '-Unattended' }
        $child = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argsForUac -Verb RunAs -Wait -PassThru
        if ($child.ExitCode) { throw 'Системный откат прерван. После устранения причины повторите RestoreAll.cmd.' }
    }
    # Обрабатываем также квитанции, оставшиеся после прерванного или повышенного запуска.
    foreach ($dir in Get-HardeningBackupDirs) {
        $state = Read-JsonFile (Join-Path $dir.FullName 'state.json')
        if ($state.Outcome -ne 'Restored') { throw 'Обнаружено новое применение. Повторите RestoreAll.cmd.' }
        if ($state.UserStartupTicket) {
            Update-UserStartupLinks ([guid]$state.UserStartupTicket) -Restore
            Update-StartupProfiles ([guid]$state.UserStartupTicket) -Restore
        }
    }
    & (Join-Path $PSScriptRoot 'Watch-YandexBrowser.ps1') -Mode Remove
    Write-Ok 'Полный откат завершён. Браузер можно открыть обычным ярлыком.'
} catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    if ($SystemOnly -and -not $Unattended) { [void](Read-Host 'Нажмите Enter, чтобы закрыть окно') }
    exit 1
} finally {
    if ($ownsChangeLock) { $script:changeLock.ReleaseMutex(); $script:changeLock.Dispose() }
}
