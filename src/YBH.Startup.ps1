# Обычные ярлыки запуска. Ярлыки сайтов, веб-приложений и отдельных профилей имеют свои аргументы.
$BlankStartupFile = Join-Path $env:ProgramData 'YandexBrowserHardening\blank.html'
$BlankStartupUrl = [uri]::new($BlankStartupFile).AbsoluteUri
$BlankStartupArgs = '--enable-features=TabloVisibleSetting,ShowNtpBannerSetting --new-window ' + $BlankStartupUrl

function Get-StartupLinks([ValidateSet('Shared','User')]$Scope, [string]$Arguments) {
    $dirs = if ($Scope -eq 'Shared') {
        [Environment]::GetFolderPath('CommonDesktopDirectory')
        [Environment]::GetFolderPath('CommonPrograms')
    } else {
        [Environment]::GetFolderPath('DesktopDirectory')
        [Environment]::GetFolderPath('Programs')
        Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
    }
    $bases = @($env:ProgramFiles, ${env:ProgramFiles(x86)})
    if ($Scope -eq 'User') { $bases += $env:LOCALAPPDATA }
    $targets = @($bases | Where-Object { $_ } | ForEach-Object { Join-Path $_ 'Yandex\YandexBrowser\Application\browser.exe' })
    $shell = New-Object -ComObject WScript.Shell
    foreach ($dir in $dirs | Select-Object -Unique) {
        if (-not $dir -or -not [IO.Directory]::Exists($dir)) { continue }
        foreach ($file in Get-ChildItem -LiteralPath $dir -Filter '*.lnk' -File) {
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            try { $link = $shell.CreateShortcut($file.FullName) } catch { continue }
            if ($link.TargetPath -in $targets -and $link.Arguments -ceq $Arguments) {
                [pscustomobject]@{ Path=$file.FullName; Target=$link.TargetPath }
            }
        }
    }
}

function Set-StartupLinkArguments($Entry, [string]$From, [string]$To, [string]$StagingDir) {
    # Редактируем копию. Replace меняет только сам ярлык и сохраняет ACL файла назначения.
    $temp = Join-Path $StagingDir (([guid]::NewGuid().ToString('N')) + '.lnk')
    try {
        [IO.File]::Copy($Entry.Path, $temp)
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortcut($temp)
        if ($link.TargetPath -ne $Entry.Target -or $link.Arguments -cne $From) { throw "Ярлык уже изменился: $($Entry.Path)" }
        $link.Arguments = $To
        $link.Save()
        $check = $shell.CreateShortcut($temp)
        if ($check.TargetPath -ne $Entry.Target -or $check.Arguments -cne $To) { throw "Не удалось записать ярлык $($Entry.Path)" }
        [IO.File]::Replace($temp, $Entry.Path, [NullString]::Value)
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function Restore-StartupLinks($Saved, [string]$Scope, [string]$StagingDir) {
    foreach ($current in Get-StartupLinks $Scope $BlankStartupArgs) {
        if (@($Saved | Where-Object { $_.Path -eq $current.Path -and $_.Target -eq $current.Target }).Count) {
            Set-StartupLinkArguments $current $BlankStartupArgs '' $StagingDir
        }
    }
}

function Update-UserStartupLinks([guid]$Ticket, [switch]$Restore) {
    $dir = Join-Path $env:LOCALAPPDATA 'YandexBrowserHardening\Startup'
    $snapshot = Join-Path $dir ("shortcuts-{0}.json" -f $Ticket)
    if ($Restore -and -not [IO.File]::Exists($snapshot)) { return }
    [void][IO.Directory]::CreateDirectory($dir)
    $guard = [IO.File]::Open((Join-Path $dir 'lock'), 'OpenOrCreate','ReadWrite','None')
    try {
        $saved = @()
        if ([IO.File]::Exists($snapshot)) { $saved = @(([IO.File]::ReadAllText($snapshot) | ConvertFrom-Json).Links) }
        if ($Restore) {
            Restore-StartupLinks $saved User $dir
            [IO.File]::Delete($snapshot)
            return
        }
        $links = @(Get-StartupLinks User '')
        if (-not $links.Count) { return }
        $all = @($saved) + @($links | Where-Object { $_.Path -notin @($saved.Path) })
        $json = @{Links=$all} | ConvertTo-Json -Depth 4
        $temp = Join-Path $dir ([IO.Path]::GetRandomFileName())
        try {
            [IO.File]::WriteAllText($temp, $json)
            if ([IO.File]::Exists($snapshot)) { [IO.File]::Replace($temp,$snapshot,[NullString]::Value) }
            else { [IO.File]::Move($temp,$snapshot) }
        } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
        foreach ($link in $links) { Set-StartupLinkArguments $link '' $BlankStartupArgs $dir }
        Write-Host "Настроены личные ярлыки браузера: $($links.Count)."
    } finally { $guard.Dispose() }
}

# Выполняется от обычного пользователя после UAC. Существующие снимки NewTab
# сохраняют выбранный владельцем набор. Restore откатывает новые профили этого применения.
function Update-StartupProfiles([guid]$Ticket, [string]$ConfigDir, [switch]$Restore) {
    . (Join-Path $PSScriptRoot 'YBH.NewTab.ps1')
    $root = Join-Path $env:LOCALAPPDATA 'Yandex\YandexBrowser\User Data'
    $dir = Join-Path $env:LOCALAPPDATA 'YandexBrowserHardening\Startup'
    $record = Join-Path $dir ("profiles-{0}.json" -f $Ticket)
    if ($Restore -and -not [IO.File]::Exists($record)) { return }
    $profiles = @(Get-NewTabProfiles $root)
    if (-not $profiles.Count) { return }
    $names = @()
    if ([IO.File]::Exists($record)) { $names = @(([IO.File]::ReadAllText($record) | ConvertFrom-Json).Names) }
    $engine = (Get-Process -Id $PID).Path
    $scriptFile = Join-Path $PSScriptRoot 'Set-YandexNewTab.ps1'
    [void][IO.Directory]::CreateDirectory($dir)
    $config = Join-Path $PSScriptRoot '..\config\new-tab.json'
    if ($ConfigDir -and [IO.File]::Exists((Join-Path $ConfigDir 'new-tab.json'))) { $config = Join-Path $ConfigDir 'new-tab.json' }
    foreach ($profileDir in $profiles) {
        $name = $profileDir.Name
        $snapshot = Join-Path $profileDir.FullName $NewTabStateFile
        if ($Restore) {
            if ($name -notin $names -or -not [IO.File]::Exists($snapshot)) { continue }
            & $engine -NoProfile -ExecutionPolicy Bypass -File $scriptFile -Mode Restore -Profile $name
        } else {
            $configPath = $config
            $temp = $null
            try {
                if ([IO.File]::Exists($snapshot)) {
                    $existing = Read-NewTabState $snapshot
                    $temp = Join-Path $dir ([IO.Path]::GetRandomFileName())
                    [IO.File]::WriteAllText($temp,($existing.Expected | ConvertTo-Json))
                    $configPath = $temp
                } elseif ($name -notin $names) {
                    $names += $name
                    Save-NewTabFile $record ([Text.Encoding]::UTF8.GetBytes((@{Names=$names} | ConvertTo-Json)))
                }
                & $engine -NoProfile -ExecutionPolicy Bypass -File $scriptFile -Mode Custom -Profile $name -ConfigFile $configPath
            } finally { if ($temp -and [IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
        }
        if ($LASTEXITCODE) { throw "Не удалось изменить профиль $name. Закройте браузер и повторите команду. Подробности в Help.cmd." }
    }
    if ($Restore) { [IO.File]::Delete($record) }
}
