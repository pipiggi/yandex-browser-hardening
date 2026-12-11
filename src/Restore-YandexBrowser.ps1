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
    [switch]$PauseAtEnd,
    [switch]$ReportUserStartup
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'YBH.Common.ps1')
. (Join-Path $PSScriptRoot 'YBH.Startup.ps1')

function Exit-Script([int]$Code = 0) {
    if ($script:changeLock) { $script:changeLock.ReleaseMutex(); $script:changeLock.Dispose() }
    if ($PauseAtEnd -and -not $Unattended) { Write-Host ''; [void](Read-Host 'Нажмите Enter, чтобы закрыть окно') }
    exit $Code
}

if (-not (Test-IsAdmin)) {
    Write-Host 'Нужны права администратора — перезапускаю с повышением прав...' -ForegroundColor Yellow
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath))
    if ($PauseAtEnd) { $argList += '-PauseAtEnd' }
    if (-not $BackupPath) { $BackupPath = Get-LatestBackupDir -SkipRestored }
    if ($BackupPath) { $argList += @('-BackupPath', ('"{0}"' -f $BackupPath)) }
    if ($BackupPath) { $argList += '-ReportUserStartup' }
    if ($Unattended) { $argList += '-Unattended' }
    try {
        $child = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argList -Verb RunAs -Wait -PassThru
    } catch {
        Write-Bad 'Не удалось получить права администратора.'
        Exit-Script 1
    }
    if ($child.ExitCode -eq 10) {
        $snapshot = Read-JsonFile (Join-Path $BackupPath 'state.json')
        Update-UserStartupLinks ([guid]$snapshot.UserStartupTicket) -Restore
        Update-StartupProfiles ([guid]$snapshot.UserStartupTicket) -Restore
        exit 0
    }
    exit $child.ExitCode
}

Enter-ChangeLock
if (-not $BackupPath) { $BackupPath = Get-LatestBackupDir -SkipRestored }
if (-not $BackupPath -or -not (Test-Path -LiteralPath (Join-Path $BackupPath 'state.json'))) {
    Write-Bad 'Резервная копия не найдена. Укажите папку: Restore-YandexBrowser.ps1 -BackupPath <путь>'
    Exit-Script 1
}

$statePath = Join-Path $BackupPath 'state.json'
Assert-BackupPathTrusted $statePath
$state = Read-JsonFile $statePath
if ($state.Tool -ne 'yandex-browser-hardening' -or $state.Computer -ne $env:COMPUTERNAME -or $state.PolicyKeyExisted -isnot [bool]) {
    throw 'Неверный формат резервной копии или копия создана на другом компьютере.'
}
if ($state.Outcome -eq 'Restored') {
    Write-Note 'Эта копия уже восстановлена.'
    if ($ReportUserStartup -and $state.UserStartupTicket) { Exit-Script 10 }
    Exit-Script 0
}
Write-Host ''
Write-Host "Откат из $BackupPath (создан $($state.Created), режим сертификатов $($state.CertMode))" -ForegroundColor White
if (-not $Unattended) {
    if (-not (Read-YesNo -Question 'Откатить изменения?' -Default $true)) { Write-Note 'Отменено.'; Exit-Script 0 }
}

$errors = 0
if (@($state.BlankStartupLinks | Where-Object { $_ }).Count) {
    try { Restore-StartupLinks $state.BlankStartupLinks Shared $BackupPath } catch { $errors++; Write-Bad $_.Exception.Message }
}

Write-Step 'Политики браузера'
try {
    Restore-PolicySnapshot $state $BackupPath
    Write-Ok 'Политики восстановлены'
} catch { Write-Bad $_.Exception.Message; Exit-Script 1 }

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

if ($state.HostsModified) {
    Write-Step 'Файл hosts'
    try {
        $before = Join-Path $BackupPath 'hosts.bak'
        if (Test-Path -LiteralPath $before) { Assert-BackupPathTrusted $before }
        Restore-HostsBlock $before
        Write-Ok 'Восстановлен блок hosts из снимка'
    } catch { $errors++; Write-Bad "Не удалось изменить hosts: $($_.Exception.Message)" }
}

if (-not $errors) {
    if ($state.BlankPageCreated -and [IO.File]::Exists($BlankStartupFile)) {
        Assert-BackupPathTrusted $BlankStartupFile
        if ((Get-FileHash -LiteralPath $BlankStartupFile).Hash -eq $state.BlankPageHash) {
            [IO.File]::Delete($BlankStartupFile)
        } else { Write-Note 'Изменённый после применения файл blank.html сохранён.' }
    }
    $state | Add-Member -NotePropertyName Outcome -NotePropertyValue 'Restored' -Force
    Save-State $state $BackupPath
}
Write-Step 'Готово'
if ($errors -gt 0) { Write-Warn "Ошибок: $errors" } else { Write-Ok 'Изменения откачены. Перезапустите Яндекс Браузер.' }
if (-not $errors -and $ReportUserStartup -and $state.UserStartupTicket) { Exit-Script 10 }
Exit-Script ([int]($errors -gt 0))
