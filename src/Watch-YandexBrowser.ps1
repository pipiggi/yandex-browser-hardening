# Проверка от имени пользователя. Notify запускается задачей при входе и ежедневно.
[CmdletBinding()]
param([ValidateSet('Install', 'Remove', 'Notify', 'Check')][string]$Mode = 'Install')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'YBH.Common.ps1')

$userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$name = "YandexBrowserHardening-Check-$userSid"
$directory = Join-Path $env:LOCALAPPDATA 'YandexBrowserHardening\Watch'
$watchFile = Join-Path $directory 'Watch-YandexBrowser.ps1'
$lastNotice = Join-Path $directory 'notice.txt'

if ($Mode -in @('Install', 'Remove') -and (Test-IsAdmin)) { throw 'Запустите Watch.cmd от обычного пользователя, который работает с браузером.' }
if ($Mode -eq 'Remove') {
    $task = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
    if ($task) { Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false }
    foreach ($file in @($lastNotice, $watchFile, (Join-Path $directory 'YBH.Common.ps1'))) {
        if ([IO.File]::Exists($file)) { Remove-Item -LiteralPath $file }
    }
    Write-Ok 'Уведомления отключены.'
    return
}
$installing = $Mode -eq 'Install'
if ($installing) {
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    foreach ($file in @('Watch-YandexBrowser.ps1', 'YBH.Common.ps1')) {
        $source = Join-Path $PSScriptRoot $file
        $dest = Join-Path $directory $file
        if ($source -ne $dest) { Copy-Item -LiteralPath $source -Destination $dest -Force }
    }
    $engine = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $action = New-ScheduledTaskAction -Execute $engine -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Mode Notify' -f $watchFile)
    $atLogin = New-ScheduledTaskTrigger -AtLogOn -User $userSid
    $daily = New-ScheduledTaskTrigger -Daily -At '12:00'
    $principal = New-ScheduledTaskPrincipal -UserId $userSid -LogonType Interactive -RunLevel Limited
    $options = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $name -TaskPath '\' -Description 'Проверяет версию Яндекс Браузера и записанные политики.' -Principal $principal -Action $action -Trigger @($atLogin, $daily) -Settings $options -Force | Out-Null
    Write-Ok 'Уведомления включены при входе и ежедневно в 12:00. Отключение: Watch.cmd -Mode Remove.'
    $Mode = 'Check'
}

try {
    $backup = Get-LatestBackupDir -SkipRestored
    if (-not $backup) { Write-Note 'Нет активного снимка для сравнения.'; return }
    $state = Read-JsonFile (Join-Path $backup 'state.json')
    $result = Get-HardeningDrift $state
    $messages = @($result.Messages)
    if ($Mode -eq 'Check' -and -not $messages.Count) {
        if ($result.Active) { Write-Ok 'Значения реестра совпадают со снимком.' } else { Write-Note 'Харденинг откачен.' }
    }
} catch { $messages = @("Не удалось проверить снимок. Откройте Status.cmd. $($_.Exception.Message)") }
foreach ($message in $messages) { Write-Warn $message }
if ($Mode -ne 'Notify') { if ($messages.Count -and -not $installing) { exit 2 }; return }
if (-not $messages.Count) {
    if ([IO.File]::Exists($lastNotice)) { [IO.File]::Delete($lastNotice) }
    return
}
$text = $messages -join [Environment]::NewLine
$fingerprint = Get-Sha256Hex ([Text.Encoding]::UTF8.GetBytes($backup + $text))
if ([IO.File]::Exists($lastNotice) -and [IO.File]::ReadAllText($lastNotice) -eq $fingerprint) { return }
$dialog = New-Object -ComObject WScript.Shell
[void]$dialog.Popup($text, 0, 'Проверка настроек Яндекс Браузера', 48)
[IO.File]::WriteAllText($lastNotice, $fingerprint)
