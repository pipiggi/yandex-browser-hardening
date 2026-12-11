# Настройка новой вкладки для текущего пользователя Windows.
[CmdletBinding()]
param(
    [ValidateSet('Menu','Clean','Search','Custom','Status','Restore')][string]$Mode = 'Menu',
    [ValidatePattern('^(Default|Profile [0-9]+)$')][string]$Profile,
    [string]$UserDataDir = (Join-Path $env:LOCALAPPDATA 'Yandex\YandexBrowser\User Data'),
    [string]$ConfigFile
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'YBH.NewTab.ps1')
if (-not $ConfigFile) { $ConfigFile = Join-Path $PSScriptRoot '..\config\new-tab.json' }

try {
    $profiles = @(Get-NewTabProfiles $UserDataDir)
    if (-not $profiles.Count) { throw 'Профилей не найдено. Сначала запустите Яндекс Браузер хотя бы один раз.' }
    if (-not $Profile) {
        if ($profiles.Count -eq 1) { $Profile = $profiles[0].Name }
        elseif ($Mode -eq 'Menu') {
            for ($i = 0; $i -lt $profiles.Count; $i++) { Write-Host "$($i+1). $($profiles[$i].Name)" }
            $choice = Read-Host 'Номер профиля (папку своего профиля можно посмотреть в browser://version)'
            if ($choice -notmatch '^[1-9][0-9]*$' -or [int]$choice -gt $profiles.Count) { throw 'Некорректный номер профиля.' }
            $Profile = $profiles[[int]$choice-1].Name
        } else { throw "Укажите -Profile. Доступны $($profiles.Name -join ', ')." }
    }
    $selected = $profiles | Where-Object Name -eq $Profile
    if (-not $selected) { throw "Профиль $Profile не найден." }
    $prefs = Join-Path $selected.FullName 'Preferences'
    $snapshot = Join-Path $selected.FullName $NewTabStateFile
    if ($Mode -eq 'Menu') {
        Write-Host "Новая вкладка Яндекс Браузера · $Profile"
        Write-Host '1. Очистить вкладку (поиск через адресную строку)'
        Write-Host '2. Оставить поисковую строку на вкладке'
        Write-Host '3. Выбрать, какие элементы показывать'
        Write-Host '4. Посмотреть текущие значения'
        Write-Host '5. Восстановить значения до первого применения'
        Write-Host '0. Выйти'
        $choice = Read-Host 'Выберите действие'
        if ($choice -eq '0') { return }
        $modes = @{'1'='Clean';'2'='Search';'3'='Custom';'4'='Status';'5'='Restore'}
        if (-not $modes.ContainsKey($choice)) { throw 'Некорректный номер действия.' }
        $Mode = $modes[$choice]
        if ($Mode -eq 'Custom') {
            $custom = Read-NewTabOptions ([IO.File]::ReadAllText($ConfigFile) | ConvertFrom-Json) -Config
            $saved = Get-NewTabValues (Read-NewTabDocument $prefs)
            $keys = @($NewTabKeys.Keys)
            $titles = @('Часы и дата','Поисковая строка','Табло с плитками','Инструменты Алисы',
                'Подсказки запросов','Подсказки браузера','Лента','Рекламный баннер','Открывать главную при запуске без вкладок',
                'Кнопка «Спросить Алису AI» справа от адресной строки на сайтах')
            foreach ($key in $keys) { if ($null -ne $saved[$key]) { $custom[$key] = $saved[$key] } }
            do {
                Write-Host 'Что показывать после применения'
                for ($i = 0; $i -lt $keys.Count; $i++) {
                    $mark = if ($custom[$keys[$i]]) { '[x]' } else { '[ ]' }
                    Write-Host "$($i+1). $mark $($titles[$i])"
                }
                $choice = Read-Host 'Номер переключает элемент, Enter применяет набор, 0 отменяет'
                if ($choice -eq '0') { return }
                if ($choice -match '^[1-9][0-9]?$' -and [int]$choice -le $keys.Count) {
                    $key = $keys[[int]$choice - 1]
                    $custom[$key] = -not $custom[$key]
                }
            } while ($choice -ne '')
        }
    }
    if ($Mode -eq 'Status') {
        $values = Get-NewTabValues (Read-NewTabDocument $prefs)
        $state = if ([IO.File]::Exists($snapshot)) { Read-NewTabState $snapshot }
        Write-Host "Профиль $Profile. Параметры в файле Preferences"
        foreach ($key in $values.Keys) {
            $display = if ($null -eq $values[$key]) { 'по умолчанию' } else { $values[$key] }
            $expected = if ($state -and $state.Expected.Contains($key)) { " (ожидалось $($state.Expected[$key]))" }
            Write-Host "$key = $display$expected"
        }
        $banner = Get-SharedBannerStatus $UserDataDir
        if ($banner) { Write-Host "Общий рекламный баннер (Local State) = $($banner.Show) (ожидалось $($banner.Expected))" }
        if ($banner.Drift -or ($state -and @($state.Expected.Keys | Where-Object { $null -eq $values[$_] -or $values[$_] -ne $state.Expected[$_] }).Count)) { exit 2 }
        return
    }
    # Windows-версия браузера удерживает этот файл до закрытия всех фоновых процессов.
    # Эксклюзивное открытие также сериализует два одновременно запущенных NewTab.cmd.
    $lockPath = Join-Path $UserDataDir 'lockfile'
    try { $guard = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [IO.IOException] { throw 'Папка профилей занята. Завершите Яндекс Браузер через Меню → Выйти, включая фоновые процессы, и повторите команду.' }
    try {
        $state = if ([IO.File]::Exists($snapshot)) { Read-NewTabState $snapshot }
        if ($Mode -eq 'Restore' -and -not $state) { Write-Host "Для профиля $Profile нет сохранённых изменений."; return }
        $doc = Read-NewTabDocument $prefs
        $before = Get-NewTabValues $doc
        if ($Mode -eq 'Restore') { $target = $state.Original }
        elseif ($Mode -eq 'Custom' -and $custom) { $target = $custom }
        elseif ($Mode -eq 'Custom') { $target = Read-NewTabOptions ([IO.File]::ReadAllText($ConfigFile) | ConvertFrom-Json) -Config }
        else {
            $target = [ordered]@{}
            foreach ($key in $NewTabKeys.Keys) { $target[$key] = ($Mode -eq 'Search' -and $key -eq 'SearchBar') }
        }
        $changed = @($target.Keys | Where-Object { -not [object]::Equals($before[$_], $target[$_]) })
        foreach ($key in $changed) { Set-NewTabValue $doc $key $target[$key] }
        if ($changed.Count) { $updatedBytes = ConvertTo-NewTabBytes $doc }
        if ($Mode -ne 'Restore') {
            $original = if ($state) { $state.Original } else { $before }
            foreach ($key in $target.Keys) { if (-not $original.Contains($key)) { $original[$key] = $before[$key] } }
            $json = [ordered]@{Version=3; Original=$original; Expected=$target} | ConvertTo-Json -Depth 4
            Save-NewTabFile $snapshot ([Text.Encoding]::UTF8.GetBytes($json))
        }
        if ($changed.Count) { Save-NewTabFile $prefs $updatedBytes }
        Set-SharedBanner $UserDataDir $Profile ([bool]$target.AdBanner) -Restore:($Mode -eq 'Restore')
        if ($Mode -eq 'Restore') { [IO.File]::Delete($snapshot) }
        Write-Host "Готово. Профиль $Profile, режим $Mode. Изменено параметров: $($changed.Count)."
    } finally { $guard.Dispose() }
} catch { Write-Error -ErrorRecord $_ -ErrorAction Continue; exit 1 }
