# Параметры экрана новой вкладки в файле Preferences пользователя.
$NewTabKeys = [ordered]@{
    Clock             = 'ya.ntp.clock.enabled'
    SearchBar         = 'ya.ntp.smartbox.enabled'
    Tiles             = 'ya.ntp.show_tablo'
    AliceTools        = 'ya.ntp.neurotools.enabled'
    PromptSuggestions = 'ya.ntp.prompt_suggests.enabled'
    BrowserHints      = 'ya.ntp.education.enabled'
    Feed              = 'ya.ntp.feed.enabled'
    AdBanner          = 'ya.ntp.ads_disabled'
    HomeWhenEmpty     = 'session.restore_to_homepage_if_empty'
    AskAliceButton    = 'neuro_question.enabled_by_user'
}
$NewTabStateFile = 'YBH-NewTab.v1.json'

function Get-NewTabProfiles([string]$Root) {
    if ([IO.Directory]::Exists($Root)) {
        Get-ChildItem -LiteralPath $Root -Directory | Where-Object {
            $_.Name -cmatch '^(Default|Profile [0-9]+)$' -and [IO.File]::Exists((Join-Path $_.FullName 'Preferences'))
        } | Sort-Object Name
    }
}

# JSON через стандартный .NET: имена с разным регистром и числа большой точности
# сохраняются и в Windows PowerShell 5.1. ConvertFrom-Json у него теряет такие данные.
function Read-NewTabDocument([string]$Path) {
    Add-Type -AssemblyName System.Runtime.Serialization
    $reader = [Runtime.Serialization.Json.JsonReaderWriterFactory]::CreateJsonReader(
        [IO.File]::ReadAllBytes($Path), [Xml.XmlDictionaryReaderQuotas]::Max)
    $doc = [Xml.XmlDocument]::new()
    $doc.PreserveWhitespace = $true
    try { $doc.Load($reader) } finally { $reader.Dispose() }
    if ($doc.DocumentElement.GetAttribute('type') -ne 'object') { throw "Ожидался JSON-объект в $Path" }
    return ,$doc
}

function Get-NewTabValues([xml]$Document, [string[]]$Keys = @($NewTabKeys.Keys)) {
    $values = [ordered]@{}
    foreach ($key in $Keys) {
        $path = 'root/' + $NewTabKeys[$key].Replace('.', '/')
        $node = $Document.SelectSingleNode($path)
        $value = $null
        if ($node) {
            if ($node.GetAttribute('type') -ne 'boolean') { throw "Изменился тип параметра $($NewTabKeys[$key])." }
            $value = [bool]::Parse($node.InnerText)
            if ($key -eq 'AdBanner') { $value = -not $value }
        }
        $values[$key] = $value
    }
    return $values
}

function Set-NewTabValue([xml]$Document, [string]$Key, $Value) {
    $parts = $NewTabKeys[$Key].Split('.')
    $parent = $Document.DocumentElement
    foreach ($part in $parts[0..($parts.Length - 2)]) {
        $child = $parent.SelectSingleNode($part)
        if (-not $child) {
            if ($null -eq $Value) { return }
            $child = $Document.CreateElement($part)
            $child.SetAttribute('type', 'object')
            [void]$parent.AppendChild($child)
        }
        if ($child.GetAttribute('type') -ne 'object') { throw "Неожиданный формат настроек $Key." }
        $parent = $child
    }
    $leaf = $parent.SelectSingleNode($parts[-1])
    if ($null -eq $Value) {
        if ($leaf) { [void]$parent.RemoveChild($leaf) }
        return
    }
    if (-not $leaf) {
        $leaf = $Document.CreateElement($parts[-1])
        [void]$parent.AppendChild($leaf)
    }
    if ($Key -eq 'AdBanner') { $Value = -not $Value }
    $leaf.SetAttribute('type', 'boolean')
    $leaf.InnerText = ([bool]$Value).ToString().ToLowerInvariant()
}

function Save-NewTabFile([string]$Path, [byte[]]$Bytes) {
    $temp = Join-Path ([IO.Path]::GetDirectoryName($Path)) ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllBytes($temp, $Bytes)
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function ConvertTo-NewTabBytes([xml]$Document) {
    $stream = [IO.MemoryStream]::new()
    try {
        $writer = [Runtime.Serialization.Json.JsonReaderWriterFactory]::CreateJsonWriter($stream, [Text.Encoding]::UTF8)
        try { $Document.WriteTo($writer); $writer.Flush() } finally { $writer.Dispose() }
        return ,$stream.ToArray()
    } finally { $stream.Dispose() }
}

function Read-NewTabOptions($Options, [switch]$AllowMissingValue, [int]$Version = 3, [switch]$Config) {
    $values = [ordered]@{}
    foreach ($key in $NewTabKeys.Keys) {
        $prop = $Options.PSObject.Properties[$key]
        if ($key -in @('HomeWhenEmpty','AskAliceButton') -and -not $prop) {
            if (($key -eq 'HomeWhenEmpty' -and $Version -lt 2) -or ($key -eq 'AskAliceButton' -and $Version -lt 3)) { continue }
            if ($Config) { $values[$key] = $false; continue }
        }
        if (-not $prop -or ($prop.Value -isnot [bool] -and -not ($AllowMissingValue -and $null -eq $prop.Value))) {
            throw "Проверьте параметр $key в конфигурации или снимке."
        }
        $values[$key] = $prop.Value
    }
    return $values
}

function Read-NewTabState([string]$Path) {
    $state = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    if ($state.Version -notin @(1,2,3)) { throw 'Неизвестный формат снимка новой вкладки.' }
    return @{
        Original = Read-NewTabOptions $state.Original -AllowMissingValue -Version $state.Version
        Expected = Read-NewTabOptions $state.Expected -Version $state.Version
    }
}

function Get-NewTabDrift([string]$Root) {
    foreach ($profile in Get-NewTabProfiles $Root) {
        $snapshot = Join-Path $profile.FullName $NewTabStateFile
        if (-not [IO.File]::Exists($snapshot)) { continue }
        try {
            $state = Read-NewTabState $snapshot
            $doc = Read-NewTabDocument (Join-Path $profile.FullName 'Preferences')
            $values = Get-NewTabValues $doc
            $changed = @($state.Expected.Keys | Where-Object { $null -eq $values[$_] -or $values[$_] -ne $state.Expected[$_] })
            if ($changed.Count) { "Новая вкладка ($($profile.Name)). Изменились $($changed -join ', '). Откройте NewTab.cmd, если нужно вернуть выбранный вид." }
        } catch { "Не удалось проверить настройки новой вкладки ($($profile.Name)). $($_.Exception.Message)" }
    }
    try {
        $status = Get-SharedBannerStatus $Root
        if ($status -and $status.Drift) { 'Сброшена общая настройка рекламного баннера. Проверьте NewTab.cmd -Mode Status.' }
    } catch { "Не удалось проверить общую настройку баннера. $($_.Exception.Message)" }
}

function Read-SharedBannerState([string]$Path) {
    $state = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    if ($state.Version -ne 1 -or -not $state.PSObject.Properties['Original'] -or
        ($null -ne $state.Original -and $state.Original -isnot [bool]) -or -not @($state.Profiles).Count) {
        throw 'Повреждён снимок настройки баннера.'
    }
    foreach ($entry in $state.Profiles) {
        if ($entry.Name -cnotmatch '^(Default|Profile [0-9]+)$' -or $entry.Show -isnot [bool]) { throw 'Некорректная запись профиля в снимке баннера.' }
    }
    return $state
}

function Get-SharedBannerStatus([string]$Root) {
    $snapshot = Join-Path $Root 'YBH-Banner.v1.json'
    if (-not [IO.File]::Exists($snapshot)) { return }
    $state = Read-SharedBannerState $snapshot
    $expected = @($state.Profiles)[-1].Show
    $actual = (Get-NewTabValues (Read-NewTabDocument (Join-Path $Root 'Local State')) @('AdBanner')).AdBanner
    [pscustomobject]@{Show=$actual; Expected=$expected; Drift=(-not [object]::Equals($actual,$expected))}
}

function Restore-AllNewTabProfiles([string]$Root) {
    $engine = (Get-Process -Id $PID).Path
    foreach ($profile in Get-NewTabProfiles $Root) {
        if (-not [IO.File]::Exists((Join-Path $profile.FullName $NewTabStateFile))) { continue }
        & $engine -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Set-YandexNewTab.ps1') -Mode Restore -UserDataDir $Root -Profile $profile.Name
        if ($LASTEXITCODE) { throw "Не удалось восстановить профиль $($profile.Name)." }
    }
    # Удалённый в браузере профиль может по-прежнему владеть общим переключателем.
    $banner = Join-Path $Root 'YBH-Banner.v1.json'
    if ([IO.File]::Exists($banner)) {
        $guard = [IO.File]::Open((Join-Path $Root 'lockfile'), 'OpenOrCreate','ReadWrite','None')
        try {
            if ([IO.File]::Exists($banner)) {
                foreach ($entry in (Read-SharedBannerState $banner).Profiles) {
                    Set-SharedBanner $Root $entry.Name $false -Restore
                }
            }
        } finally { $guard.Dispose() }
    }
}

# Вызывается под общей блокировкой User Data. Последний применивший профиль
# выбирает значение. При его откате возвращается выбор предыдущего профиля.
function Set-SharedBanner([string]$Root, [string]$ProfileName, [bool]$Show, [switch]$Restore) {
    $snapshot = Join-Path $Root 'YBH-Banner.v1.json'
    $state = if ([IO.File]::Exists($snapshot)) { Read-SharedBannerState $snapshot }
    if ($Restore -and (-not $state -or $ProfileName -notin @($state.Profiles.Name))) { return }
    $path = Join-Path $Root 'Local State'
    $doc = Read-NewTabDocument $path
    $current = (Get-NewTabValues $doc @('AdBanner')).AdBanner
    $original = if ($state) { $state.Original } else { $current }
    $entries = @($state.Profiles | Where-Object { $_ -and $_.Name -ne $ProfileName })
    if (-not $Restore) { $entries += [pscustomobject]@{Name=$ProfileName; Show=$Show} }
    $target = if ($entries.Count) { $entries[-1].Show } else { $original }
    $json = [ordered]@{Version=1; Original=$original; Profiles=$entries} | ConvertTo-Json -Depth 4
    if (-not $Restore) { Save-NewTabFile $snapshot ([Text.Encoding]::UTF8.GetBytes($json)) }
    if (-not [object]::Equals($target,$current)) {
        Set-NewTabValue $doc AdBanner $target
        Save-NewTabFile $path (ConvertTo-NewTabBytes $doc)
    }
    if ($Restore) {
        if ($entries.Count) { Save-NewTabFile $snapshot ([Text.Encoding]::UTF8.GetBytes($json)) }
        else { [IO.File]::Delete($snapshot) }
    }
}
