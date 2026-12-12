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

function Enter-ChangeLock {
    $script:changeLock = [Threading.Mutex]::new($false, 'Global\YandexBrowserHardening-Change')
    try {
        if (-not $script:changeLock.WaitOne(0)) { throw 'Уже выполняется применение настроек, откат или самопроверка.' }
    } catch [Threading.AbandonedMutexException] {
        Write-Warn 'Предыдущий процесс завершился до конца операции. Проверьте последнюю резервную копию.'
    }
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
        if (tlen >= minLen && tlen <= maxLen)
        {
            string last = new string(token, 0, tlen);
            if (wanted.Contains(last)) found.Add(last);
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
    param($Spec, [string[]]$SearchDirs, [switch]$NoDownload, [switch]$SkipCache)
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
            try {
                $response = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
                $c = ConvertTo-X509 ($response.RawContentStream.ToArray())
                $got = Get-Sha256Hex $c.RawData
                if ($got -ne $want) {
                    Write-Warn "Отпечаток не совпал ($url): $(Format-Fingerprint $got). Файл отброшен."
                    continue
                }
                if ($SkipCache) { return $c }
                try {
                    if (-not (Test-Path -LiteralPath $Script:YBH.CertCache)) {
                        New-BackupDirectory $Script:YBH.DataRoot
                        New-BackupDirectory $Script:YBH.CertCache
                    }
                    Assert-BackupPathTrusted $Script:YBH.CertCache
                    $cachePath = Join-Path $Script:YBH.CertCache ([IO.Path]::GetFileName([string]$Spec.file))
                    $file = [IO.File]::Open($cachePath, 'CreateNew', 'Write', 'None')
                    try { $bytes = $c.RawData; $file.Write($bytes, 0, $bytes.Length) } finally { $file.Dispose() }
                } catch { Write-Note "Не удалось сохранить сертификат в кеш: $($_.Exception.Message)" }
                return $c
            } catch {
                Write-Note "Не удалось скачать $url — $($_.Exception.Message)"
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
    if ($Type -eq 'list' -and (Get-Item -LiteralPath $key).GetValueNames() -contains $Name) {
        Remove-ItemProperty -LiteralPath $key -Name $Name -ErrorAction Stop
    }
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
    if ($hasValue) { Remove-ItemProperty -LiteralPath $key -Name $Name -ErrorAction Stop }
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

# Сохраняем чужие списки УЦ, в том числе записи с неизвестной формой хранения.
function Test-KnownCaPolicy([string]$Name, $Specs) {
    $key = Get-Item -LiteralPath $Script:YBH.PolicyKey -ErrorAction SilentlyContinue
    if (-not $key) { return $true }
    $sub = Get-Item -LiteralPath (Join-Path $Script:YBH.PolicyKey $Name) -ErrorAction SilentlyContinue
    $scalar = $key.GetValueNames() -contains $Name
    if (-not $sub -and -not $scalar) { return $true }
    try {
        if ($Name -eq 'CADistrustedCertificates') {
            if (-not $sub -or $scalar -or $sub.SubKeyCount) { return $false }
            $certificates = foreach ($entry in $sub.GetValueNames()) {
                if ($entry -notmatch '^[1-9][0-9]*$' -or $sub.GetValueKind($entry) -ne 'String') { return $false }
                $sub.GetValue($entry)
            }
        } else {
            if ($sub -or $key.GetValueKind($Name) -ne 'String') { return $false }
            $raw = $key.GetValue($Name)
            if (-not $raw.TrimStart().StartsWith('[')) { return $false }
            $certificates = foreach ($anchor in (ConvertFrom-Json -InputObject $raw -ErrorAction Stop)) {
                if (-not $anchor.constraints.permitted_dns_names) { return $false }
                $anchor.certificate
            }
        }
        if (-not $certificates) { return $false }
        $known = @($Specs | ForEach-Object { $_.sha256 -replace ':', '' })
        foreach ($encoded in $certificates) {
            if ($known -notcontains (Get-Sha256Hex ([Convert]::FromBase64String($encoded)))) { return $false }
        }
        return $true
    } catch { return $false }
}

function Test-RegistryPolicy([string]$Name, [string]$Type, $Wanted) {
    $key = Get-Item -LiteralPath $Script:YBH.PolicyKey -ErrorAction SilentlyContinue
    if (-not $key) { return $false }
    $hasValue = $key.GetValueNames() -contains $Name
    $hasSub = $key.GetSubKeyNames() -contains $Name
    if ($Type -eq 'list') {
        if ($hasValue -or -not $hasSub) { return $false }
        $sub = Get-Item -LiteralPath (Join-Path $Script:YBH.PolicyKey $Name)
        if ($sub.ValueCount -ne @($Wanted).Count -or $sub.SubKeyCount) { return $false }
        for ($i = 0; $i -lt @($Wanted).Count; $i++) {
            $number = [string]($i + 1)
            if ($sub.GetValueNames() -notcontains $number -or $sub.GetValueKind($number) -ne 'String' -or $sub.GetValue($number) -cne @($Wanted)[$i]) { return $false }
        }
        return $true
    }
    $kind = if ($Type -eq 'dword') { 'DWord' } else { 'String' }
    if (-not $hasValue -or $hasSub -or $key.GetValueKind($Name) -ne $kind) { return $false }
    return $key.GetValue($Name) -ceq $Wanted
}

function Export-PolicyKey([string]$File) {
    if (-not (Test-Path -LiteralPath $Script:YBH.PolicyKey)) { return $false }
    & reg.exe export $Script:YBH.PolicyKeyReg $File /y | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "reg export завершился с кодом $LASTEXITCODE" }
    return $true
}

# reg export может перечислить те же ключи и значения в другом порядке.
# Многострочные значения сравниваем целиком, с учётом их раздела.
function Get-PolicyExportRecords([string]$File) {
    $records = [Collections.Generic.List[string]]::new()
    foreach ($section in [regex]::Split([IO.File]::ReadAllText($File), '(?m)(?=^\[)')) {
        $parts = [regex]::Split($section.TrimEnd([char]13,[char]10), '(?m)(?=^"|^@=)')
        $header = $parts[0].TrimEnd([char]13,[char]10)
        $records.Add($header)
        for ($i = 1; $i -lt $parts.Count; $i++) {
            $records.Add($header + [char]0 + $parts[$i].TrimEnd([char]13,[char]10))
        }
    }
    $records.Sort([StringComparer]::Ordinal)
    return [string]::Join([char]0, $records.ToArray())
}

function Protect-LegacyPolicyRollback([string]$Dir, [string]$NextBackup) {
    $saved = Join-Path $Dir ('before-full-restore-' + [guid]::NewGuid().ToString('N') + '.reg')
    $exists = Export-PolicyKey $saved
    if ($exists) { Write-Note "Текущие политики перед откатом 1.0.0 сохранены в $saved" }
    if (-not $NextBackup) { return }
    $state = Read-JsonFile (Join-Path $NextBackup 'state.json')
    if ($state.PolicyKeyExisted -and -not $state.PolicyHash) { return }
    if ($exists -eq $state.PolicyKeyExisted) {
        if (-not $exists) { return }
        $reference = Join-Path $NextBackup 'policies.reg'
        Assert-BackupPathTrusted $reference
        if ((Get-FileHash -LiteralPath $reference).Hash -ne $state.PolicyHash) { throw 'Изменена контрольная копия политик.' }
        if ([string]::Equals((Get-PolicyExportRecords $saved),(Get-PolicyExportRecords $reference),[StringComparison]::Ordinal)) { return }
    }
    throw 'Политики отличаются от снимка после применения версии 1.0.0. Перед заменой всего раздела проверьте различия. Подробности в Help.cmd, раздел «Откат».'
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
            $data = [string]$key.GetValue($p.Name, $null, 'DoNotExpandEnvironmentNames')
            if ($data -match '^\s*(?:"(?<exe>[^"]+)"|(?<exe>[^"]+?\.exe))(?=\s|$)' -and
                $Matches['exe'] -match ($Script:YBH.BrowserExeRegex + '$')) {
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
        $kind = 'browser'
        foreach ($a in $t.Actions) {
            $exe = [string]$a.Execute
            $arg = [string]$a.Arguments
            if ($exe -match '(?i)update|setup|install' -or $arg -match '(?i)update|setup|install') { $kind = 'update'; break }
            if ($exe.Trim('"') -notmatch ($Script:YBH.BrowserExeRegex + '$')) { $kind = 'other' }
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

function Get-HostsEncoding([string]$Path) {
    # Байты файла без BOM переносим 1:1. Все добавляемые строки состоят из ASCII.
    if ([IO.File]::Exists($Path)) {
        $bytes = [IO.File]::ReadAllBytes($Path)
        foreach ($enc in @([Text.Encoding]::UTF32, [Text.Encoding]::UTF8, [Text.Encoding]::Unicode, [Text.Encoding]::BigEndianUnicode)) {
            $bom = $enc.GetPreamble()
            if ($bytes.Length -ge $bom.Length -and [BitConverter]::ToString($bytes, 0, $bom.Length) -eq [BitConverter]::ToString($bom)) { return $enc }
        }
    }
    return [Text.Encoding]::GetEncoding(28591)
}

function Get-MarkerBlock([string]$Text) {
    $b = [regex]::Escape($Script:YBH.HostsMarkerBegin)
    $e = [regex]::Escape($Script:YBH.HostsMarkerEnd)
    $begins = [regex]::Matches($Text, "(?m)^[ \t]*$b[ \t]*\r?$")
    $ends = [regex]::Matches($Text, "(?m)^[ \t]*$e[ \t]*\r?$")
    if ($begins.Count -eq 0 -and $ends.Count -eq 0) { return '' }
    if ($begins.Count -ne 1 -or $ends.Count -ne 1 -or $begins[0].Index -ge $ends[0].Index) { throw 'Повреждены маркеры блока в hosts.' }
    return [regex]::Match($Text, "(?ms)^[ \t]*$b[ \t]*\r?\n.*?^[ \t]*$e[ \t]*(?:\r?\n|$)").Value
}

function Remove-MarkerBlock([string]$Text) {
    $block = Get-MarkerBlock $Text
    if ($block) { return $Text.Replace($block, '') }
    return $Text
}

function Restore-HostsBlock([string]$Backup) {
    $path = Get-HostsPath
    $before = ''
    if ([IO.File]::Exists($Backup)) { $before = [IO.File]::ReadAllText($Backup, (Get-HostsEncoding $Backup)) }
    $oldBlock = Get-MarkerBlock $before
    $current = ''
    if ([IO.File]::Exists($path)) { $current = [IO.File]::ReadAllText($path, (Get-HostsEncoding $path)) }
    $block = Get-MarkerBlock $current
    if ($block) { $next = $current.Replace($block, $oldBlock) }
    elseif ($oldBlock) { $next = $current.TrimEnd([char]13, [char]10) + [Environment]::NewLine + $oldBlock }
    else { $next = $current }
    if (-not $oldBlock -and $next -ceq ($before + [Environment]::NewLine)) { $next = $before }
    # Старые версии могли снять UTF-8 BOM. Возвращаем его, только когда
    # за пределами блока остались в точности исходные байты.
    if ([IO.File]::Exists($Backup) -and [IO.File]::Exists($path) -and
        (Get-HostsEncoding $Backup).CodePage -eq 65001 -and (Get-HostsEncoding $path).CodePage -eq 28591) {
        $encoding = [Text.Encoding]::GetEncoding(28591)
        $original = [IO.File]::ReadAllBytes($Backup)
        $payload = $encoding.GetString($original, 3, $original.Length - 3)
        if ([string]::Equals($next,$payload,[StringComparison]::Ordinal) -or
            (-not $oldBlock -and [string]::Equals($next,($payload + [Environment]::NewLine),[StringComparison]::Ordinal))) {
            Write-HostsFile -Bytes $original
            if ($block -or $oldBlock) { & ipconfig.exe /flushdns | Out-Null }
            return
        }
    }
    if ($next -cne $current) { Write-HostsFile $next; & ipconfig.exe /flushdns | Out-Null }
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

function Write-HostsFile([string]$Text, [byte[]]$Bytes) {
    $path = Get-HostsPath
    $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    $wasReadOnly = $false
    if ($item -and $item.IsReadOnly) { $item.IsReadOnly = $false; $wasReadOnly = $true }
    try {
        if ($PSBoundParameters.ContainsKey('Bytes')) { [IO.File]::WriteAllBytes($path, $Bytes) }
        else { [IO.File]::WriteAllText($path, $Text, (Get-HostsEncoding $path)) }
    } finally {
        if ($wasReadOnly) { (Get-Item -LiteralPath $path).IsReadOnly = $true }
    }
}

function Set-HostsBlock {
    param([string[]]$Domains, [switch]$DryRun)
    $path = Get-HostsPath
    $text = ''
    if (Test-Path -LiteralPath $path) { $text = [System.IO.File]::ReadAllText($path, (Get-HostsEncoding $path)) }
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

function Test-HostsBlockPresent {
    $path = Get-HostsPath
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    return ([System.IO.File]::ReadAllText($path).Contains($Script:YBH.HostsMarkerBegin))
}

# ---------------------------------------------------------------- состояние / бэкапы

function Assert-BackupPathTrusted([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    if ($full -notmatch '^[a-zA-Z]:\\') { throw "Требуется локальный путь: $Path" }
    $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
    $trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    while ($item) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Ссылка в пути резервной копии: $($item.FullName)" }
        $acl = Get-Acl -LiteralPath $item.FullName
        if ($trusted -notcontains $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) {
            throw "Владелец пути резервной копии не является системным администратором: $($item.FullName)"
        }
        # В ProgramData пользователи могут создавать свои папки. Удалять или
        # подменять уже созданные администратором файлы и каталоги они не должны.
        $rights = [Security.AccessControl.FileSystemRights]'Delete,DeleteSubdirectoriesAndFiles,ChangePermissions,TakeOwnership'
        if ($item -isnot [IO.DirectoryInfo]) { $rights = $rights -bor [Security.AccessControl.FileSystemRights]::Write }
        foreach ($ace in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            if ($ace.AccessControlType -eq 'Allow' -and -not ($ace.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and
                ($ace.FileSystemRights -band $rights) -and $trusted -notcontains $ace.IdentityReference.Value) {
                throw "Посторонняя учётная запись может изменить резервную копию: $($item.FullName)"
            }
        }
        if ($item -is [IO.DirectoryInfo]) { $item = $item.Parent } else { $item = $item.Directory }
    }
}

function New-BackupDirectory([string]$Path) {
    Assert-BackupPathTrusted (Split-Path -Parent $Path)
    if (-not [IO.Directory]::Exists($Path)) {
        $acl = New-Object Security.AccessControl.DirectorySecurity
        $acl.SetSecurityDescriptorSddlForm('O:BAG:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;GRGX;;;BU)')
        $dir = [IO.DirectoryInfo]::new($Path)
        if ($PSVersionTable.PSEdition -eq 'Core') { [IO.FileSystemAclExtensions]::Create($dir, $acl) }
        else { $dir.Create($acl) }
    }
    Assert-BackupPathTrusted $Path
}

function Save-State($State, [string]$Dir) {
    $json = $State | ConvertTo-Json -Depth 6
    $dest = Join-Path $Dir 'state.json'
    $temp = Join-Path $Dir ([guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temp, $json, [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($dest)) { [IO.File]::Replace($temp, $dest, [System.Management.Automation.Language.NullString]::Value) }
        else { [IO.File]::Move($temp, $dest) }
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function Restore-PolicySnapshot($State, [string]$Dir) {
    $key = $Script:YBH.PolicyKey
    $parent = Split-Path -Parent $key
    $stageName = 'YBH-restore-' + [guid]::NewGuid().ToString('N')
    $stage = Join-Path $parent $stageName
    $scoped = $null -ne $State.ExpectedPolicies
    $names = @()
    if ($scoped) {
        $names = @(@($State.ExpectedPolicies.name) + @($State.RemovedPolicies) | Select-Object -Unique)
        foreach ($n in $names) {
            if ($n -notmatch '^[a-zA-Z][a-zA-Z0-9]*$') { throw "Некорректное имя политики в копии: $n" }
        }
    }
    try {
        if ($State.PolicyKeyExisted) {
            $file = Join-Path $Dir 'policies.reg'
            Assert-BackupPathTrusted $file
            if ($State.PolicyHash -and (Get-FileHash -LiteralPath $file).Hash -ne $State.PolicyHash) { throw 'Не совпала контрольная сумма policies.reg.' }
            $lines = [IO.File]::ReadAllLines($file)
            $root = (Get-Item -LiteralPath $parent).Name + '\' + (Split-Path -Leaf $key)
            $stageReg = (Get-Item -LiteralPath $parent).Name + '\' + $stageName
            if ($lines.Count -lt 3 -or $lines[0] -ne 'Windows Registry Editor Version 5.00' -or $lines -notcontains "[$root]") {
                throw 'В policies.reg нет ожидаемого раздела политик.'
            }
            for ($i = 1; $i -lt $lines.Count; $i++) {
                $line = $lines[$i]
                if ($line.TrimStart().StartsWith('[')) {
                    if ($line -notmatch ('^\[' + [regex]::Escape($root) + '(\\[^\]]*)?\]$')) { throw 'Неожиданный раздел в policies.reg.' }
                    $lines[$i] = '[' + $stageReg + $Matches[1] + ']'
                }
            }
            # Импортируем в отдельный раздел до изменения действующих политик.
            $temp = Join-Path $Dir ($stageName + '.reg')
            $stream = [IO.File]::Open($temp, 'CreateNew', 'Write', 'Read')
            try {
                $writer = [IO.StreamWriter]::new($stream, [Text.Encoding]::Unicode)
                foreach ($line in $lines) { $writer.WriteLine($line) }
                $writer.Dispose()
                $stream.Dispose()
                $stream = [IO.File]::Open($temp, 'Open', 'Read', 'Read')
                & reg.exe import $temp | Out-Null
                if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $stage)) { throw 'Не удалось прочитать экспорт реестра.' }
            } finally { $stream.Dispose(); [IO.File]::Delete($temp) }
        }
        if ($scoped) {
            $original = Get-Item -LiteralPath $stage -ErrorAction SilentlyContinue
            foreach ($n in $names) {
                [void](Remove-PolicyEntry -Name $n)
                if (-not $original) { continue }
                if ($original.GetValueNames() -contains $n) {
                    if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key | Out-Null }
                    $data = $original.GetValue($n, $null, 'DoNotExpandEnvironmentNames')
                    New-ItemProperty -LiteralPath $key -Name $n -PropertyType $original.GetValueKind($n) -Value $data -Force | Out-Null
                }
                if ($original.GetSubKeyNames() -contains $n) {
                    if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key | Out-Null }
                    Copy-Item -LiteralPath (Join-Path $stage $n) -Destination (Join-Path $key $n) -Recurse -ErrorAction Stop
                }
            }
            $current = Get-Item -LiteralPath $key -ErrorAction SilentlyContinue
            if (-not $State.PolicyKeyExisted -and $current -and -not $current.SubKeyCount -and -not $current.ValueCount) {
                Remove-Item -LiteralPath $key
            }
        } else {
            # У v1.0.0 нет списка затронутых имён. Сохраняем текущую ветку до замены.
            $savedName = $stageName + '-previous'
            $saved = Join-Path $parent $savedName
            if (Test-Path -LiteralPath $key) { Rename-Item -LiteralPath $key -NewName $savedName -ErrorAction Stop }
            try {
                if ($State.PolicyKeyExisted) { Rename-Item -LiteralPath $stage -NewName (Split-Path -Leaf $key) -ErrorAction Stop }
            } catch {
                if (Test-Path -LiteralPath $saved) { Rename-Item -LiteralPath $saved -NewName (Split-Path -Leaf $key) }
                throw
            }
            if (Test-Path -LiteralPath $saved) { Remove-Item -LiteralPath $saved -Recurse -Force }
        }
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    }
}

function Get-HardeningDrift($State) {
    $messages = @()
    $mismatch = @()
    if ($State.Outcome -eq 'Restored') {
        return [pscustomobject]@{ Messages = @(); Mismatch = @(); Version = ''; Active = $false }
    }
    if ($State.Outcome -ne 'Applied' -or -not $State.ExpectedPolicies) {
        $messages += 'Нет завершённого снимка со значениями применённых политик. Проверьте Status.cmd и результат последнего применения Harden.cmd.'
    } else {
        foreach ($entry in $State.ExpectedPolicies) {
            if (-not (Test-RegistryPolicy $entry.name $entry.type $entry.value)) { $mismatch += $entry.name }
        }
        foreach ($name in $State.RemovedPolicies) {
            if ($null -ne (Get-PolicyEntry $name)) { $mismatch += $name }
        }
        if ($mismatch.Count) {
            $messages += "Изменились политики ($($mismatch.Count)): $($mismatch -join ', '). Для возврата настроек запустите Harden.cmd."
        }
    }
    $install = Get-YandexInstallations | Sort-Object Version -Descending | Select-Object -First 1
    $version = [string]$install.Version
    if ($State.Outcome -eq 'Applied' -and $version -and $version -ne $State.BrowserVersion) {
        $messages += "Версия браузера изменилась ($($State.BrowserVersion) → $version). Проверьте статус политик в browser://policy. Порядок проверки — в HELP.md (Help.cmd)."
        if ($State.CertMode -eq 'Constrained') { $messages += 'Повторите SelfTest.cmd для ограничений НУЦ.' }
    }
    return [pscustomobject]@{ Messages = $messages; Mismatch = $mismatch; Version = $version; Active = $true }
}

function Get-HardeningBackupDirs {
    if (-not (Test-Path -LiteralPath $Script:YBH.BackupRoot)) { return }
    Get-ChildItem -LiteralPath $Script:YBH.BackupRoot -Directory |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'state.json') } |
        Sort-Object -Property Name -Descending
}

function Get-LatestBackupDir([switch]$SkipRestored) {
    foreach ($d in Get-HardeningBackupDirs) {
        if ($SkipRestored -and (Read-JsonFile (Join-Path $d.FullName 'state.json')).Outcome -eq 'Restored') { continue }
        return $d.FullName
    }
    return $null
}
