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

function Get-NewTabValues([xml]$Document) {
    $values = [ordered]@{}
    foreach ($key in $NewTabKeys.Keys) {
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

function Read-NewTabOptions($Options, [switch]$AllowMissingValue) {
    $values = [ordered]@{}
    foreach ($key in $NewTabKeys.Keys) {
        $prop = $Options.PSObject.Properties[$key]
        if (-not $prop -or ($prop.Value -isnot [bool] -and -not ($AllowMissingValue -and $null -eq $prop.Value))) {
            throw "Проверьте параметр $key в конфигурации или снимке."
        }
        $values[$key] = $prop.Value
    }
    return $values
}

function Read-NewTabState([string]$Path) {
    $state = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    if ($state.Version -ne 1) { throw 'Неизвестный формат снимка новой вкладки.' }
    return @{
        Original = Read-NewTabOptions $state.Original -AllowMissingValue
        Expected = Read-NewTabOptions $state.Expected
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
            $changed = @($NewTabKeys.Keys | Where-Object { $null -eq $values[$_] -or $values[$_] -ne $state.Expected[$_] })
            if ($changed.Count) { "Новая вкладка ($($profile.Name)). Изменились $($changed -join ', '). Откройте NewTab.cmd, если нужно вернуть выбранный вид." }
        } catch { "Не удалось проверить настройки новой вкладки ($($profile.Name)). $($_.Exception.Message)" }
    }
}
