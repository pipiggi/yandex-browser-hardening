<#
.SYNOPSIS
    Откат изменений yandex-browser-hardening из резервной копии.

.PARAMETER BackupPath
    Папка бэкапа. По умолчанию — самая свежая в %ProgramData%\YandexBrowserHardening\backups.

.PARAMETER Unattended
    Не задавать вопросов.
#>
[CmdletBinding()]
param(
    [string]$BackupPath,
    [switch]$Unattended,
    [switch]$PauseAtEnd
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'YBH.Common.ps1')

function Exit-Script([int]$Code = 0) {
    if ($PauseAtEnd) { Write-Host ''; [void](Read-Host 'Нажмите Enter, чтобы закрыть окно') }
    exit $Code
}

if (-not (Test-IsAdmin)) {
    Write-Host 'Нужны права администратора — перезапускаю с повышением прав...' -ForegroundColor Yellow
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath), '-PauseAtEnd')
    if ($BackupPath) { $argList += @('-BackupPath', ('"{0}"' -f $BackupPath)) }
    if ($Unattended) { $argList += '-Unattended' }
    try {
        Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argList -Verb RunAs | Out-Null
    } catch {
        Write-Bad 'Не удалось получить права администратора.'
        Exit-Script 1
    }
    exit 0
}

if (-not $BackupPath) { $BackupPath = Get-LatestBackupDir }
if (-not $BackupPath -or -not (Test-Path -LiteralPath (Join-Path $BackupPath 'state.json'))) {
    Write-Bad 'Резервная копия не найдена. Укажите папку: Restore-YandexBrowser.ps1 -BackupPath <путь>'
    Exit-Script 1
}

$state = Read-JsonFile (Join-Path $BackupPath 'state.json')
Write-Host ''
Write-Host "Откат из $BackupPath (создан $($state.Created), режим сертификатов $($state.CertMode))" -ForegroundColor White
if (-not $Unattended) {
    if (-not (Read-YesNo -Question 'Откатить изменения?' -Default $true)) { Write-Note 'Отменено.'; Exit-Script 0 }
}

$errors = 0

Write-Step 'Политики браузера'
try {
    if (Test-Path -LiteralPath $Script:YBH.PolicyKey) { Remove-Item -LiteralPath $Script:YBH.PolicyKey -Recurse -Force }
    $reg = Join-Path $BackupPath 'policies.reg'
    if ($state.PolicyKeyExisted -and (Test-Path -LiteralPath $reg)) {
        & reg.exe import $reg 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "reg import завершился с кодом $LASTEXITCODE" }
        Write-Ok 'Восстановлены политики, которые были до харденинга'
    } else {
        Write-Ok 'Политики удалены (до харденинга их не было)'
    }
} catch { $errors++; Write-Bad $_.Exception.Message }

if ($state.FakeMdmCreated) {
    Write-Step 'MDM-заглушка'
    try { Disable-FakeMdm; Write-Ok 'Удалена' } catch { $errors++; Write-Bad $_.Exception.Message }
}

$runEntries = @($state.RunEntriesRemoved | Where-Object { $_ })
$tasks = @($state.TasksDisabled | Where-Object { $_ })
if ($runEntries.Count -gt 0 -or $tasks.Count -gt 0) {
    Write-Step 'Автозапуск браузера'
    foreach ($r in $runEntries) {
        try {
            if (-not (Test-Path -LiteralPath $r.Path)) { New-Item -Path $r.Path -Force | Out-Null }
            $kind = if ($r.Kind -eq 'ExpandString') { 'ExpandString' } else { 'String' }
            New-ItemProperty -LiteralPath $r.Path -Name $r.Name -PropertyType $kind -Value $r.Data -Force | Out-Null
            Write-Ok "Восстановлена запись $($r.Name)"
        } catch { $errors++; Write-Bad "$($r.Name): $($_.Exception.Message)" }
    }
    foreach ($t in $tasks) {
        try {
            Enable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction Stop | Out-Null
            Write-Ok "Включена задача $($t.TaskName)"
        } catch { $errors++; Write-Bad "$($t.TaskName): $($_.Exception.Message)" }
    }
}

if ($state.HostsModified -or (Test-HostsBlockPresent)) {
    Write-Step 'Файл hosts'
    try {
        if (Remove-HostsBlock) { Write-Ok 'Блок yandex-browser-hardening удалён' } else { Write-Note 'Блока уже нет' }
    } catch { $errors++; Write-Bad "Не удалось изменить hosts: $($_.Exception.Message)" }
}

Write-Step 'Готово'
if ($errors -gt 0) { Write-Warn "Ошибок: $errors" } else { Write-Ok 'Изменения откачены. Перезапустите Яндекс Браузер.' }
Exit-Script ([int]($errors -gt 0))
