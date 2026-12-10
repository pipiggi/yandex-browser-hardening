# YBH.Common.ps1 — общие функции yandex-browser-hardening.
# Подключается из Harden-YandexBrowser.ps1 и Restore-YandexBrowser.ps1 через dot-sourcing.
# Совместимо с Windows PowerShell 5.1 и PowerShell 7+.

Set-StrictMode -Off

$Script:YBH = @{
    PolicyKey        = 'HKLM:\SOFTWARE\Policies\YandexBrowser'
    PolicyKeyReg     = 'HKLM\SOFTWARE\Policies\YandexBrowser'
    DataRoot         = (Join-Path ([string]$env:ProgramData) 'YandexBrowserHardening')
    HostsMarkerBegin = '# >>> yandex-browser-hardening >>>'
    HostsMarkerEnd   = '# <<< yandex-browser-hardening <<<'
    MdmGuid          = 'FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF'
    MinCertPolicyVer = [version]'26.4.4'
}
$Script:YBH.BackupRoot = Join-Path $Script:YBH.DataRoot 'backups'
$Script:YBH.CertCache  = Join-Path $Script:YBH.DataRoot 'certs'

# ---------------------------------------------------------------- вывод

function Write-Step([string]$Text) { Write-Host ''; Write-Host "==> $Text" -ForegroundColor Cyan }
function Write-Ok([string]$Text)   { Write-Host "  [OK] $Text" -ForegroundColor Green }
function Write-Note([string]$Text) { Write-Host "  [i]  $Text" -ForegroundColor Gray }
function Write-Warn([string]$Text) { Write-Host "  [!]  $Text" -ForegroundColor Yellow }
function Write-Bad([string]$Text)  { Write-Host "  [X]  $Text" -ForegroundColor Red }

# ---------------------------------------------------------------- ввод

function Read-YesNo {
    param([string]$Question, [bool]$Default = $false, [switch]$Unattended)
    if ($Unattended) { return $Default }
    $hint = if ($Default) { '[Д/н]' } else { '[д/Н]' }
    while ($true) {
        $answer = Read-Host "$Question $hint"
        if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
        $a = $answer.Trim().ToLowerInvariant()
        if (@('y', 'yes', 'д', 'да') -contains $a) { return $true }
        if (@('n', 'no', 'н', 'нет') -contains $a) { return $false }
        Write-Host '  Ответьте Д (да) или Н (нет).'
    }
}

function Read-Choice {
    param([string]$Title, [string[]]$Options, [int]$Default = 1, [switch]$Unattended)
    if ($Unattended) { return $Default }
    Write-Host $Title
    for ($i = 0; $i -lt $Options.Count; $i++) {
        Write-Host ('  {0}) {1}' -f ($i + 1), $Options[$i])
    }
    while ($true) {
        $answer = Read-Host "Ваш выбор [Enter = $Default]"
        if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
        $n = 0
        if ([int]::TryParse($answer.Trim(), [ref]$n) -and $n -ge 1 -and $n -le $Options.Count) { return $n }
    }
}

# ---------------------------------------------------------------- окружение

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Read-JsonFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { throw "Не найден файл: $Path" }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    return ($raw | ConvertFrom-Json)
}

function Get-WindowsEditionInfo {
    $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $edition = ''
    $product = ''
    if ($cv) { $edition = [string]$cv.EditionID; $product = [string]$cv.ProductName }
    return [pscustomobject]@{
        EditionId   = $edition
        ProductName = $product
        IsHome      = ($edition -match '^Core')
    }
}

function Test-DomainJoined {
    try { return [bool](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).PartOfDomain } catch { return $false }
}

function Test-AzureAdJoined {
    try {
        $out = & dsregcmd.exe /status 2>$null
        return [bool]($out | Where-Object { $_ -match 'AzureAdJoined\s*:\s*YES' })
    } catch { return $false }
}

function Get-YandexInstallations {
    $roots = New-Object System.Collections.Generic.List[string]
    $bases = @()
    if (${env:ProgramFiles(x86)}) { $bases += ${env:ProgramFiles(x86)} }
    if ($env:ProgramFiles) { $bases += $env:ProgramFiles }
    foreach ($b in $bases) { $roots.Add((Join-Path $b 'Yandex\YandexBrowser\Application')) }

    if ($env:SystemDrive) {
        $usersDir = Join-Path $env:SystemDrive 'Users'
        if (Test-Path -LiteralPath $usersDir) {
            foreach ($u in @(Get-ChildItem -LiteralPath $usersDir -Directory -ErrorAction SilentlyContinue)) {
                $roots.Add((Join-Path $u.FullName 'AppData\Local\Yandex\YandexBrowser\Application'))
            }
        }
    }

    $result = @()
    foreach ($r in ($roots | Select-Object -Unique)) {
        $exe = Join-Path $r 'browser.exe'
        if (-not (Test-Path -LiteralPath $exe)) { continue }
        $version = $null
        $dll = $null
        $verDirs = @(Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^\d+(\.\d+){3}$' } |
            Sort-Object -Property @{ Expression = { [version]$_.Name } } -Descending)
        foreach ($d in $verDirs) {
            $candidate = Join-Path $d.FullName 'browser.dll'
            if (Test-Path -LiteralPath $candidate) { $version = [version]$d.Name; $dll = $candidate; break }
        }
        if (-not $version) {
            try { $version = [version](Get-Item -LiteralPath $exe).VersionInfo.ProductVersion } catch { $version = $null }
        }
        $result += [pscustomobject]@{ Root = $r; Exe = $exe; Version = $version; DllPath = $dll }
    }
    return $result
}

# Ищет имена политик в browser.dll. Имена политик Chromium лежат в бинарнике
# обычными ASCII-строками, поэтому так можно понять, знает ли сборка политику.
# Сканер на C#: один проход по файлу в 200-300 МБ занимает секунды.
# Возвращает HashSet найденных имён или $null, если проверить не удалось.
$Script:YBH.ScannerSource = @'
using System;
using System.Collections.Generic;
using System.IO;

public static class YbhBinaryScan
{
    public static string[] FindTokens(string path, string[] names)
    {
        HashSet<string> wanted = new HashSet<string>(names, StringComparer.Ordinal);
        HashSet<string> found = new HashSet<string>(StringComparer.Ordinal);
        int maxLen = 0, minLen = int.MaxValue;
        foreach (string n in names) { if (n.Length > maxLen) maxLen = n.Length; if (n.Length < minLen) minLen = n.Length; }
        char[] token = new char[maxLen];
        int tlen = 0;
        byte[] buf = new byte[1 << 20];
        using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16))
        {
            int read;
            while ((read = fs.Read(buf, 0, buf.Length)) > 0)
            {
                for (int i = 0; i < read; i++)
                {
                    byte b = buf[i];
                    bool word = (b >= 97 && b <= 122) || (b >= 65 && b <= 90) || (b >= 48 && b <= 57) || b == 95;
                    if (word)
                    {
                        if (tlen < maxLen) token[tlen] = (char)b;
                        tlen++;
                        continue;
                    }
                    if (tlen >= minLen && tlen <= maxLen)
                    {
                        string s = new string(token, 0, tlen);
                        if (wanted.Contains(s)) found.Add(s);
                    }
                    tlen = 0;
                }
                if (found.Count == wanted.Count) break;
            }
        }
        string[] result = new string[found.Count];
        found.CopyTo(result);
        return result;
    }
}
'@

function Find-NamesInBinary {
    param([string]$Path, [string[]]$Names)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
    if (-not ('YbhBinaryScan' -as [type])) {
        Add-Type -TypeDefinition $Script:YBH.ScannerSource -Language CSharp
    }
    $found = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($n in [YbhBinaryScan]::FindTokens($Path, [string[]]@($Names | Select-Object -Unique))) { [void]$found.Add($n) }
    return , $found
}

# ---------------------------------------------------------------- сертификаты

function Get-Sha256Hex([byte[]]$Bytes) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return (($sha.ComputeHash($Bytes) | ForEach-Object { $_.ToString('X2') }) -join '') } finally { $sha.Dispose() }
}

function Format-Fingerprint([string]$Hex) {
    $h = ($Hex -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
    return (($h -split '(..)' | Where-Object { $_ }) -join ':')
}

function ConvertTo-X509([byte[]]$Bytes) {
    $ascii = [System.Text.Encoding]::ASCII.GetString($Bytes)
    if ($ascii -match '-----BEGIN CERTIFICATE-----([A-Za-z0-9+/=\s]+?)-----END CERTIFICATE-----') {
        $Bytes = [Convert]::FromBase64String(($Matches[1] -replace '\s', ''))
    }
    return [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($Bytes)
}

# Достаёт сертификат НУЦ: сначала из локальных папок (certs\ репозитория и кеш
# в ProgramData), затем скачивает. Всегда сверяет SHA-256 отпечаток с конфигом,
# поэтому источник загрузки (даже http) не влияет на безопасность.
function Get-NucCertificate {
    param($Spec, [string[]]$SearchDirs, [switch]$NoDownload)
    $want = ($Spec.sha256 -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()

    foreach ($dir in $SearchDirs) {
        if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }
        $files = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue |
            Where-Object { @('.crt', '.cer', '.pem', '.der') -contains $_.Extension.ToLowerInvariant() })
        foreach ($f in $files) {
            try {
                $c = ConvertTo-X509 ([System.IO.File]::ReadAllBytes($f.FullName))
                if ((Get-Sha256Hex $c.RawData) -eq $want) { return $c }
            } catch { continue }
        }
    }
    if ($NoDownload) { return $null }

    $oldProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        foreach ($url in @($Spec.urls)) {
            if (-not $url) { continue }
            $tmp = [System.IO.Path]::GetTempFileName()
            try {
                Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30 -OutFile $tmp -ErrorAction Stop
                $c = ConvertTo-X509 ([System.IO.File]::ReadAllBytes($tmp))
                $got = Get-Sha256Hex $c.RawData
                if ($got -ne $want) {
                    Write-Warn "Отпечаток не совпал ($url): $(Format-Fingerprint $got). Файл отброшен."
                    continue
                }
                try {
                    if (-not (Test-Path -LiteralPath $Script:YBH.CertCache)) {
                        New-Item -ItemType Directory -Path $Script:YBH.CertCache -Force | Out-Null
                    }
                    [System.IO.File]::WriteAllBytes((Join-Path $Script:YBH.CertCache $Spec.file), $c.RawData)
                } catch { Write-Note "Не удалось сохранить сертификат в кеш: $($_.Exception.Message)" }
                return $c
            } catch {
                Write-Note "Не удалось скачать $url — $($_.Exception.Message)"
            } finally {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
        }
    } finally {
        $ProgressPreference = $oldProgress
    }
    return $null
}

function ConvertTo-JsonString([string]$Value) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($ch in $Value.ToCharArray()) {
        $code = [int]$ch
        if ($ch -eq [char]'"') { [void]$sb.Append('\"') }
        elseif ($ch -eq [char]'\') { [void]$sb.Append('\\') }
        elseif ($code -lt 32) { [void]$sb.Append(('\u{0:x4}' -f $code)) }
        else { [void]$sb.Append($ch) }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

# Приводит имена к виду, который понимает ограничение имён: нижний регистр,
# punycode для кириллицы (рф -> xn--p1ai), без ведущих "*." и ".".
function ConvertTo-DnsConstraintNames([string[]]$Names) {
    $idn = New-Object System.Globalization.IdnMapping
    $out = @()
    foreach ($n in $Names) {
        if ([string]::IsNullOrWhiteSpace($n)) { continue }
        $x = $n.Trim().ToLowerInvariant() -replace '^\*\.', '' -replace '^\.', ''
        if ($x -match '[^\x00-\x7F]') { $x = $idn.GetAscii($x) }
        if ($x -notmatch '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$') {
            throw "Некорректное имя для ограничения: '$n'"
        }
        if ($out -notcontains $x) { $out += $x }
    }
    return $out
}

# Значение политики CACertificatesWithConstraints (JSON-строка для реестра).
function New-ConstraintsPolicyJson {
    param(
        [System.Security.Cryptography.X509Certificates.X509Certificate2[]]$Certificates,
        [string[]]$DnsNames,
        [string[]]$Cidrs
    )
    $dns = (@($DnsNames | Where-Object { $_ }) | ForEach-Object { ConvertTo-JsonString $_ }) -join ','
    $cidr = (@($Cidrs | Where-Object { $_ }) | ForEach-Object { ConvertTo-JsonString $_ }) -join ','
    $items = @()
    foreach ($c in $Certificates) {
        $parts = @('"permitted_dns_names":[' + $dns + ']')
        if ($cidr) { $parts += '"permitted_cidrs":[' + $cidr + ']' }
        $items += '{"certificate":' + (ConvertTo-JsonString ([Convert]::ToBase64String($c.RawData))) +
                  ',"constraints":{' + ($parts -join ',') + '}}'
    }
    return '[' + ($items -join ',') + ']'
}

# ---------------------------------------------------------------- политики в реестре

function Format-PolicyValue([string]$Type, $Value) {
    switch ($Type) {
        'list' {
            $vals = @($Value)
            $short = $vals | ForEach-Object { $s = [string]$_; if ($s.Length -gt 40) { $s.Substring(0, 37) + '...' } else { $s } }
            return '[' + ($short -join ', ') + ']'
        }
        'json' {
            $s = [string]$Value
            if ($s.Length -gt 90) { return $s.Substring(0, 87) + '...' }
            return $s
        }
        default { return [string]$Value }
    }
}

function Set-PolicyEntry {
    param([string]$Name, [string]$Type, $Value, [switch]$DryRun)
    $key = $Script:YBH.PolicyKey
    if ($DryRun) { Write-Note "[dry-run] $Name = $(Format-PolicyValue $Type $Value)"; return }
    if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force | Out-Null }

    # Политику-список Chromium читает из подраздела, остальные — из значения.
    # Удаляем обе формы, чтобы не осталось конфликтующей записи.
    Remove-ItemProperty -LiteralPath $key -Name $Name -ErrorAction SilentlyContinue
    $sub = Join-Path $key $Name
    if (Test-Path -LiteralPath $sub) { Remove-Item -LiteralPath $sub -Recurse -Force }

    switch ($Type) {
        'dword' {
            New-ItemProperty -LiteralPath $key -Name $Name -PropertyType DWord -Value ([int]$Value) -Force | Out-Null
        }
        'string' {
            New-ItemProperty -LiteralPath $key -Name $Name -PropertyType String -Value ([string]$Value) -Force | Out-Null
        }
        'json' {
            New-ItemProperty -LiteralPath $key -Name $Name -PropertyType String -Value ([string]$Value) -Force | Out-Null
        }
        'list' {
            New-Item -Path $sub -Force | Out-Null
            $i = 1
            foreach ($v in @($Value)) {
                New-ItemProperty -LiteralPath $sub -Name ([string]$i) -PropertyType String -Value ([string]$v) -Force | Out-Null
                $i++
            }
        }
        default { throw "Неизвестный тип политики '$Type' у $Name" }
    }
}

function Remove-PolicyEntry {
    param([string]$Name, [switch]$DryRun)
    $key = $Script:YBH.PolicyKey
    $sub = Join-Path $key $Name
    $hasValue = $null -ne (Get-ItemProperty -LiteralPath $key -Name $Name -ErrorAction SilentlyContinue)
    $hasSub = Test-Path -LiteralPath $sub
    if (-not ($hasValue -or $hasSub)) { return $false }
    if ($DryRun) { Write-Note "[dry-run] удалить $Name"; return $true }
    if ($hasValue) { Remove-ItemProperty -LiteralPath $key -Name $Name -ErrorAction SilentlyContinue }
    if ($hasSub) { Remove-Item -LiteralPath $sub -Recurse -Force }
    return $true
}

function Get-PolicyEntry([string]$Name) {
    $key = $Script:YBH.PolicyKey
    $sub = Join-Path $key $Name
    if (Test-Path -LiteralPath $sub) {
        $p = Get-ItemProperty -LiteralPath $sub
        $vals = @($p.PSObject.Properties | Where-Object { $_.Name -match '^\d+$' } |
            Sort-Object -Property @{ Expression = { [int]$_.Name } } | ForEach-Object { [string]$_.Value })
        return , $vals
    }
    $item = Get-ItemProperty -LiteralPath $key -Name $Name -ErrorAction SilentlyContinue
    if ($item) { return $item.$Name }
    return $null
}

function Test-PolicyMatches([string]$Type, $Current, $Wanted) {
    if ($null -eq $Current) { return $false }
    switch ($Type) {
        'dword' { try { return ([int64]$Current -eq [int64]$Wanted) } catch { return $false } }
        'list'  { return ((@($Current) -join "`n") -eq (@($Wanted) -join "`n")) }
        default { return ([string]$Current -eq [string]$Wanted) }
    }
}

function Export-PolicyKey([string]$File) {
    if (-not (Test-Path -LiteralPath $Script:YBH.PolicyKey)) { return $false }
    & reg.exe export $Script:YBH.PolicyKeyReg $File /y | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "reg export завершился с кодом $LASTEXITCODE" }
    return $true
}

# ---------------------------------------------------------------- MDM-заглушка

function Get-FakeMdmPaths {
    $g = $Script:YBH.MdmGuid
    return @(
        "HKLM:\SOFTWARE\Microsoft\Enrollments\$g",
        "HKLM:\SOFTWARE\Microsoft\Provisioning\OMADM\Accounts\$g"
    )
}

function Test-FakeMdmPresent {
    $p = Get-FakeMdmPaths
    return (Test-Path -LiteralPath $p[0])
}

function Enable-FakeMdm {
    $p = Get-FakeMdmPaths
    New-Item -Path $p[0] -Force | Out-Null
    New-ItemProperty -LiteralPath $p[0] -Name 'EnrollmentState' -PropertyType DWord -Value 1 -Force | Out-Null
    New-ItemProperty -LiteralPath $p[0] -Name 'EnrollmentType' -PropertyType DWord -Value 0 -Force | Out-Null
    New-ItemProperty -LiteralPath $p[0] -Name 'IsFederated' -PropertyType DWord -Value 0 -Force | Out-Null
    New-Item -Path $p[1] -Force | Out-Null
    New-ItemProperty -LiteralPath $p[1] -Name 'Flags' -PropertyType DWord -Value 0x00d6fb7f -Force | Out-Null
    New-ItemProperty -LiteralPath $p[1] -Name 'AcctUId' -PropertyType String -Value ('0x' + ('0' * 72)) -Force | Out-Null
    New-ItemProperty -LiteralPath $p[1] -Name 'RoamingCount' -PropertyType DWord -Value 0 -Force | Out-Null
    New-ItemProperty -LiteralPath $p[1] -Name 'SslClientCertReference' -PropertyType String -Value ('MY;User;' + ('0' * 40)) -Force | Out-Null
    New-ItemProperty -LiteralPath $p[1] -Name 'ProtoVer' -PropertyType String -Value '1.2' -Force | Out-Null
}

function Disable-FakeMdm {
    foreach ($p in (Get-FakeMdmPaths)) {
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
    }
}

# ---------------------------------------------------------------- автозапуск

$Script:YBH.BrowserExeRegex = '(?i)\\Yandex\\YandexBrowser\\Application\\browser\.exe'

function Get-RunKeyPaths {
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    )
    foreach ($h in @(Get-ChildItem -LiteralPath 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue)) {
        if ($h.PSChildName -match '^S-1-5-21-[\d-]+$') {
            $paths += "Registry::HKEY_USERS\$($h.PSChildName)\Software\Microsoft\Windows\CurrentVersion\Run"
        }
    }
    return $paths
}

function Get-YandexRunEntries {
    $skip = @('PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider')
    $result = @()
    foreach ($path in (Get-RunKeyPaths)) {
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $key = Get-Item -LiteralPath $path
        $props = (Get-ItemProperty -LiteralPath $path).PSObject.Properties | Where-Object { $skip -notcontains $_.Name }
        foreach ($p in $props) {
            $data = [string]$p.Value
            if ($data -match $Script:YBH.BrowserExeRegex) {
                $result += [pscustomobject]@{
                    Path = $path
                    Name = $p.Name
                    Data = $data
                    Kind = [string]$key.GetValueKind($p.Name)
                }
            }
        }
    }
    return $result
}

function Get-YandexBrowserTasks {
    $result = @()
    $tasks = @()
    try { $tasks = @(Get-ScheduledTask -ErrorAction Stop) } catch { return $result }
    foreach ($t in $tasks) {
        # У COM-действий нет свойства Execute — для них [string]$null даёт пустую строку.
        $acts = @($t.Actions | Where-Object { [string]$_.Execute -match '(?i)yandex' })
        if ($acts.Count -eq 0) { continue }
        $kind = 'other'
        foreach ($a in $acts) {
            $exe = [string]$a.Execute
            $arg = [string]$a.Arguments
            if ($exe -match '(?i)update|setup|install' -or $arg -match '(?i)update|setup|install') { $kind = 'update'; break }
            if ($exe -match '(?i)\\browser\.exe"?$') { $kind = 'browser' }
        }
        $result += [pscustomobject]@{
            TaskPath = $t.TaskPath
            TaskName = $t.TaskName
            State    = [string]$t.State
            Execute  = (($acts | ForEach-Object { ([string]$_.Execute + ' ' + [string]$_.Arguments).Trim() }) -join '; ')
            Kind     = $kind
        }
    }
    return $result
}

# ---------------------------------------------------------------- hosts

function Get-HostsPath { return (Join-Path ([string]$env:SystemRoot) 'System32\drivers\etc\hosts') }

function Get-AnsiEncoding {
    try {
        return [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage)
    } catch {
        return (New-Object System.Text.UTF8Encoding($false))
    }
}

function Remove-MarkerBlock([string]$Text) {
    $b = [regex]::Escape($Script:YBH.HostsMarkerBegin)
    $e = [regex]::Escape($Script:YBH.HostsMarkerEnd)
    return [regex]::Replace($Text, "(?ms)^[ \t]*$b.*?$e[^\r\n]*(\r?\n)?", '')
}

function Read-DomainList([string]$Path) {
    $out = @()
    foreach ($line in [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)) {
        $l = ($line -replace '#.*$', '').Trim().ToLowerInvariant()
        if (-not $l) { continue }
        if ($l -notmatch '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$') {
            Write-Warn "Пропускаю некорректный домен в ${Path}: $l"
            continue
        }
        if ($out -notcontains $l) { $out += $l }
    }
    return $out
}

function Write-HostsFile([string]$Text) {
    $path = Get-HostsPath
    $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    $wasReadOnly = $false
    if ($item -and $item.IsReadOnly) { $item.IsReadOnly = $false; $wasReadOnly = $true }
    try {
        [System.IO.File]::WriteAllText($path, $Text, (Get-AnsiEncoding))
    } finally {
        if ($wasReadOnly) { (Get-Item -LiteralPath $path).IsReadOnly = $true }
    }
}

function Set-HostsBlock {
    param([string[]]$Domains, [switch]$DryRun)
    $path = Get-HostsPath
    $text = ''
    if (Test-Path -LiteralPath $path) { $text = [System.IO.File]::ReadAllText($path, (Get-AnsiEncoding)) }
    $text = Remove-MarkerBlock $text
    if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $text += "`r`n" }
    $lines = @($Script:YBH.HostsMarkerBegin, '# Added by yandex-browser-hardening. Removed by Restore.cmd.')
    foreach ($d in $Domains) { $lines += "0.0.0.0 $d"; $lines += ":: $d" }
    $lines += $Script:YBH.HostsMarkerEnd
    $text += ($lines -join "`r`n") + "`r`n"
    if ($DryRun) { Write-Note "[dry-run] в hosts будет добавлено доменов: $($Domains.Count)"; return }
    Write-HostsFile $text
    & ipconfig.exe /flushdns | Out-Null
}

function Remove-HostsBlock {
    $path = Get-HostsPath
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    $text = [System.IO.File]::ReadAllText($path, (Get-AnsiEncoding))
    $new = Remove-MarkerBlock $text
    if ($new -eq $text) { return $false }
    Write-HostsFile $new
    & ipconfig.exe /flushdns | Out-Null
    return $true
}

function Test-HostsBlockPresent {
    $path = Get-HostsPath
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    return ([System.IO.File]::ReadAllText($path).Contains($Script:YBH.HostsMarkerBegin))
}

# ---------------------------------------------------------------- состояние / бэкапы

function Save-State($State, [string]$Dir) {
    $json = $State | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText((Join-Path $Dir 'state.json'), $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-LatestBackupDir {
    if (-not (Test-Path -LiteralPath $Script:YBH.BackupRoot)) { return $null }
    $d = Get-ChildItem -LiteralPath $Script:YBH.BackupRoot -Directory |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'state.json') } |
        Sort-Object -Property Name -Descending | Select-Object -First 1
    if ($d) { return $d.FullName }
    return $null
}
