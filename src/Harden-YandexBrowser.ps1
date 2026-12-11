<#
.SYNOPSIS
    Харденинг Яндекс Браузера для Windows: отключение телеметрии и сервисов Яндекса,
    приватные настройки Chromium, ограничение сертификатов НУЦ Минцифры по доменам.

.DESCRIPTION
    Пишет групповые политики в HKLM\SOFTWARE\Policies\YandexBrowser, убирает автозапуск
    браузера, блокирует домены телеметрии в hosts. Перед изменениями делает резервную
    копию в %ProgramData%\YandexBrowserHardening\backups — откат через Restore.cmd.

.PARAMETER CertMode
    Ask (спросить), Constrained, Builtin или Distrust. См. HELP.md.

.PARAMETER DryRun
    Показать, что будет сделано, ничего не меняя. Права администратора не нужны.

.PARAMETER Status
    Показать текущее состояние: какие политики стоят, режим сертификатов, hosts.

.PARAMETER SelfTest
    Проверить, что ограничение сертификатов НУЦ реально работает в вашей сборке браузера.

.PARAMETER Unattended
    Не задавать вопросов, брать значения из config\settings.json.

.PARAMETER Offline
    Не скачивать сертификаты, искать только в папке certs\ и в кеше.

.EXAMPLE
    .\Harden-YandexBrowser.ps1
.EXAMPLE
    .\Harden-YandexBrowser.ps1 -DryRun
.EXAMPLE
    .\Harden-YandexBrowser.ps1 -Unattended -CertMode Distrust
#>
[CmdletBinding()]
param(
    [ValidateSet('Ask', 'Constrained', 'Builtin', 'Distrust')]
    [string]$CertMode = 'Ask',
    [switch]$DryRun,
    [switch]$Status,
    [switch]$SelfTest,
    [switch]$Unattended,
    [switch]$Offline,
    [switch]$SkipHosts,
    [switch]$PauseAtEnd,
    [string]$ConfigDir,
    [guid]$StartupRequest = [guid]::Empty
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'YBH.Common.ps1')
. (Join-Path $PSScriptRoot 'YBH.Startup.ps1')

$RepoRoot = Split-Path -Parent $PSScriptRoot
if (-not $ConfigDir) { $ConfigDir = Join-Path $RepoRoot 'config' }
$ToolVersion = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'VERSION')).Trim()
if (@($DryRun, $Status, $SelfTest | Where-Object { $_ }).Count -gt 1 -or ($SelfTest -and $Unattended)) {
    throw 'Выберите один режим из -DryRun, -Status и -SelfTest. Для -SelfTest нужны ответы пользователя.'
}

function Exit-Script([int]$Code = 0) {
    if ($script:changeLock) { $script:changeLock.ReleaseMutex(); $script:changeLock.Dispose() }
    if ($PauseAtEnd -and -not $Unattended) { Write-Host ''; [void](Read-Host 'Нажмите Enter, чтобы закрыть окно') }
    exit $Code
}

# ---------------------------------------------------------------- права администратора

if (-not $DryRun -and -not $Status -and -not (Test-IsAdmin)) {
    Write-Host 'Нужны права администратора — перезапускаю с повышением прав...' -ForegroundColor Yellow
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath))
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Key -eq 'StartupRequest') { continue }
        if ($kv.Value -is [System.Management.Automation.SwitchParameter]) {
            if ($kv.Value.IsPresent) { $argList += "-$($kv.Key)" }
        } else {
            $argList += "-$($kv.Key)"
            $argList += ('"{0}"' -f $kv.Value)
        }
    }
    $ticket = [guid]::NewGuid()
    $argList += @('-StartupRequest', $ticket.ToString())
    try {
        $child = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argList -Verb RunAs -Wait -PassThru
    } catch {
        Write-Bad 'Не удалось получить права администратора. Запустите Harden.cmd правой кнопкой → «Запуск от имени администратора».'
        Exit-Script 1
    }
    if ($child.ExitCode -eq 10) {
        Update-UserStartupLinks $ticket
        Update-StartupProfiles $ticket $ConfigDir
        exit 0
    }
    exit $child.ExitCode
}

if (-not $DryRun -and -not $Status) { Enter-ChangeLock }

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

Write-Host ''
Write-Host "yandex-browser-hardening $ToolVersion" -ForegroundColor White
if ($DryRun) { Write-Host 'Режим DRY-RUN: ничего не меняется, только показывается план.' -ForegroundColor Magenta }

# ---------------------------------------------------------------- конфигурация

$settings = Read-JsonFile (Join-Path $ConfigDir 'settings.json')
$policyDoc = Read-JsonFile (Join-Path $ConfigDir 'policies.json')

$groupsOn = @{}
foreach ($p in $settings.PolicyGroups.PSObject.Properties) { $groupsOn[$p.Name] = [bool]$p.Value }

$plan = @($policyDoc.policies | Where-Object { $groupsOn[[string]$_.group] })
foreach ($policy in $plan | Where-Object { $_.group -eq 'start-page' }) {
    if ($policy.type -eq 'list') {
        $policy.value = @(foreach ($url in $policy.value) { if ($url -ceq '{BlankPageUrl}') { $BlankStartupUrl } else { $url } })
    } elseif ($policy.value -ceq '{BlankPageUrl}') { $policy.value = $BlankStartupUrl }
}
if ($groupsOn['google-search'] -and -not $SelfTest) {
    Write-Note 'Политики поиска Google предназначены для управляемой расширенной редакции. В обычной версии выберите Google на browser://settings/searchEngines. Подробнее в Help.cmd.'
}
$removeNames = @()
if ($groupsOn['yandex-id']) {
    # Яндекс: YandexDisableID уже включает SyncDisabled, вместе их ставить не нужно.
    $plan = @($plan | Where-Object { $_.group -ne 'sync-only' })
    $removeNames += 'SyncDisabled'
}

$certSpecs = @($settings.RussianCA.Certificates)
$certDirs = @((Join-Path $RepoRoot 'certs'), $Script:YBH.CertCache)

# ---------------------------------------------------------------- статус

function Show-Status {
    Write-Step 'Политики Яндекс Браузера'
    $ok = 0; $diff = 0; $missing = 0
    foreach ($p in $plan) {
        $cur = Get-PolicyEntry $p.name
        if ($null -eq $cur) { $missing++; Write-Note ('{0,-40} не задана' -f $p.name) }
        elseif (Test-RegistryPolicy $p.name $p.type $p.value) { $ok++ }
        else { $diff++; Write-Warn ('{0,-40} = {1} (ожидалось {2})' -f $p.name, (Format-PolicyValue $p.type $cur), $p.value) }
    }
    Write-Ok "Совпадает с конфигом: $ok, отличается: $diff, не задано: $missing"

    Write-Step 'Сертификаты НУЦ Минцифры'
    $constr = Get-PolicyEntry 'CACertificatesWithConstraints'
    $distr = Get-PolicyEntry 'CADistrustedCertificates'
    if ($constr -and $distr) {
        $m = [regex]::Match([string]$constr, '"permitted_dns_names":\[([^\]]*)\]')
        $zonesText = if ($m.Success) { $m.Groups[1].Value } else { '?' }
        Write-Note "В реестре заданы обе политики УЦ. Зоны: $zonesText. Применение проверьте в browser://policy и SelfTest.cmd."
    } elseif ($constr) {
        Write-Warn 'Заданы ограничения без списка недоверенных корней. Режим Constrained не подтверждён.'
    } elseif ($distr) {
        Write-Note "В реестре задан список недоверенных сертификатов — $(@($distr).Count)"
    } else {
        Write-Note 'Режим Builtin (как в Яндексе по умолчанию)'
    }
    foreach ($store in @('Cert:\LocalMachine\Root', 'Cert:\CurrentUser\Root')) {
        $found = @(Get-ChildItem -Path $store -ErrorAction SilentlyContinue | Where-Object { $_.Subject -like '*Russian Trusted*' })
        foreach ($c in $found) { Write-Warn "В системном хранилище $store есть «$($c.GetNameInfo('SimpleName', $false))» — ему доверяют все программы Windows без ограничений" }
    }

    Write-Step 'Прочее'
    if (Test-FakeMdmPresent) { Write-Note 'MDM-заглушка: установлена' } else { Write-Note 'MDM-заглушка: нет' }
    if (Test-HostsBlockPresent) { Write-Note 'Блок в hosts: есть' } else { Write-Note 'Блок в hosts: нет' }
    $run = @(Get-YandexRunEntries)
    Write-Note "Записей автозапуска браузера в реестре: $($run.Count)"
    foreach ($t in @(Get-YandexBrowserTasks)) { Write-Note ('Задача {0}{1}: {2}, тип {3}' -f $t.TaskPath, $t.TaskName, $t.State, $t.Kind) }
    $last = Get-LatestBackupDir -SkipRestored
    if ($last) {
        Write-Note "Последний бэкап: $last"
        $check = Get-HardeningDrift (Read-JsonFile (Join-Path $last 'state.json'))
        foreach ($message in $check.Messages) { Write-Warn $message }
    }
}

if ($Status) {
    Show-Status
    Exit-Script 0
}

# ---------------------------------------------------------------- самопроверка сертификатов

if ($SelfTest) {
    $orig = Get-PolicyEntry 'CACertificatesWithConstraints'
    if (-not $orig -and (Get-PolicyEntry 'CADistrustedCertificates') -and (Test-KnownCaPolicy 'CADistrustedCertificates' $certSpecs)) {
        Write-Note 'Проверьте, что обычный HTTPS-сайт открывается, затем откройте сайт, цепочку НУЦ которого вы проверили до применения режима.'
        Write-Note ([string]$settings.RussianCA.TestUrl)
        if (Read-YesNo -Question 'Обычный сайт открылся, а сайт НУЦ показал ошибку сертификата?' -Default $false) {
            Write-Ok 'Выбранная цепочка НУЦ отклонена.'; Exit-Script 0
        }
        Write-Bad 'Запрет доверия НУЦ не подтверждён этой проверкой.'; Exit-Script 2
    }
    if (-not $orig) {
        Write-Bad 'Режим Constrained не включён — проверять нечего. Сначала запустите Harden.cmd.'
        Exit-Script 1
    }
    if (-not (Test-KnownCaPolicy 'CACertificatesWithConstraints' $certSpecs) -or
        -not (Test-KnownCaPolicy 'CADistrustedCertificates' $certSpecs) -or
        -not (Get-PolicyEntry 'CADistrustedCertificates')) {
        throw 'Для самопроверки нужны обе политики с сертификатами НУЦ из конфигурации.'
    }
    $url = [string]$settings.RussianCA.TestUrl
    Write-Host ''
    Write-Host 'Самопроверка из двух шагов. Нужен сайт с сертификатом НУЦ Минцифры, по умолчанию' -ForegroundColor White
    Write-Host "  $url" -ForegroundColor White
    Write-Host 'Браузер открывайте сами, обычным способом (не от администратора).'
    Write-Host ''
    Write-Host 'Шаг 1. Полностью закройте Яндекс Браузер, откройте снова и зайдите на этот адрес.'
    Write-Host 'В сведениях о сертификате проверьте, что цепочка ведёт к Russian Trusted CA.'
    $step1 = Read-YesNo -Question 'Сайт открылся без ошибки и цепочка ведёт к НУЦ?' -Default $false
    if (-not $step1) { Write-Warn 'Проверка не состоялась. Проверьте цепочку и TestUrl.'; Exit-Script 3 }
    $anchors = ConvertFrom-Json -InputObject $orig
    foreach ($anchor in $anchors) { $anchor.constraints.permitted_dns_names = @('selftest.invalid') }
    $testJson = ConvertTo-Json -InputObject @($anchors) -Depth 6 -Compress
    $step2 = $false
    try {
        Write-Host ''
        Set-PolicyEntry -Name 'CACertificatesWithConstraints' -Type 'json' -Value $testJson
        Write-Host 'Шаг 2. Я временно сузил разрешённые зоны до несуществующей «selftest.invalid».'
        Write-Host 'Снова полностью закройте браузер, откройте и зайдите на тот же адрес.'
        $step2 = Read-YesNo -Question 'Теперь браузер показал ОШИБКУ сертификата?' -Default $false
    } finally {
        Set-PolicyEntry -Name 'CACertificatesWithConstraints' -Type 'json' -Value ([string]$orig)
        Write-Note 'Исходное значение политики восстановлено. Перезапустите браузер.'
    }
    Write-Host ''
    if ($step1 -and $step2) {
        Write-Ok 'Для выбранного сайта браузер принял исходную цепочку и отклонил её после сужения зон.'
        Exit-Script 0
    } elseif ($step1 -and -not $step2) {
        Write-Bad 'Ограничение не действует: браузер доверяет НУЦ каким-то другим путём.'
        Write-Note 'Проверьте цепочку в просмотрщике сертификатов, системные корни и состояние обеих политик в browser://policy.'
        Exit-Script 2
    } else {
        Write-Bad 'Сайт с сертификатом НУЦ не открывается даже в разрешённой зоне.'
        Write-Note 'Скорее всего, сборка не принимает промежуточный сертификат как якорь доверия. Запустите Harden.cmd и выберите Builtin или Distrust.'
        Exit-Script 3
    }
}

# ---------------------------------------------------------------- 1. окружение

Write-Step 'Проверяю систему'
$installs = @(Get-YandexInstallations)
$primary = $null
if ($installs.Count -eq 0) {
    Write-Warn 'Яндекс Браузер не найден. Политики всё равно будут записаны и применятся после установки.'
} else {
    $primary = $installs | Sort-Object -Property Version -Descending | Select-Object -First 1
    foreach ($i in $installs) { Write-Ok "Найден: $($i.Root) (версия $($i.Version))" }
}
$edition = Get-WindowsEditionInfo
$managed = (Test-DomainJoined) -or (Test-AzureAdJoined)
Write-Note "Windows: $($edition.ProductName) [$($edition.EditionId)]; домен/Entra ID: $(if ($managed) { 'да' } else { 'нет' })"

$running = @(Get-Process -Name 'browser' -ErrorAction SilentlyContinue | Where-Object { $_.Path -match $Script:YBH.BrowserExeRegex })
if ($running.Count -gt 0) { Write-Note 'Браузер сейчас запущен — после работы скрипта его нужно перезапустить.' }

# ---------------------------------------------------------------- 2. поддержка политик

$supported = $null
if ($primary -and $primary.DllPath) {
    Write-Step 'Проверяю, какие политики знает установленная сборка'
    $names = @($plan | ForEach-Object { [string]$_.name }) + @('CADistrustedCertificates', 'CACertificatesWithConstraints', 'BlockThirdPartyCookies')
    $names = @($names | Select-Object -Unique)
    try {
        $supported = Find-NamesInBinary -Path $primary.DllPath -Names $names
    } catch {
        Write-Warn "Проверка не удалась: $($_.Exception.Message)"
        $supported = $null
    }
    if ($null -ne $supported -and -not $supported.Contains('BlockThirdPartyCookies')) {
        Write-Warn 'Не нашёл в browser.dll даже базовых политик — проверка неубедительна, поддержку определить не удалось.'
        $supported = $null
    }
    if ($supported) {
        $unknown = @($plan | Where-Object { -not $supported.Contains([string]$_.name) } | ForEach-Object { $_.name })
        Write-Ok "Политик из плана в сборке найдено: $($plan.Count - $unknown.Count) из $($plan.Count)"
        if ($unknown.Count -gt 0) {
            Write-Note ('Не найдены (будут записаны, но браузер их, вероятно, проигнорирует): ' + ($unknown -join ', '))
        }
    }
}

# ---------------------------------------------------------------- 3. сертификаты НУЦ

Write-Step 'Сертификаты НУЦ Минцифры'
$permitted = @()
try {
    $permitted = @(ConvertTo-DnsConstraintNames (@($settings.RussianCA.PermittedDnsNames) + @($settings.RussianCA.ExtraDnsNames)))
} catch {
    Write-Bad $_.Exception.Message
    Exit-Script 1
}

$explicitCertMode = $CertMode -ne 'Ask'
$modeMap = @('Constrained', 'Builtin', 'Distrust')
if ($CertMode -eq 'Ask') {
    $def = [array]::IndexOf($modeMap, [string]$settings.RussianCA.DefaultMode) + 1
    if ($def -lt 1) { throw 'Неизвестный RussianCA.DefaultMode в настройках.' }
    $zones = ($permitted | ForEach-Object { '.' + $_ }) -join ' '
    $options = @(
        "Ограничить: доверять сертификатам НУЦ только для $zones (экспериментально, нужна самопроверка)",
        'Оставить как в Яндексе: доверие НУЦ без ограничения по доменам, с проверкой Certificate Transparency',
        'Запретить через список недоверенных корней (проверьте результат в SelfTest.cmd)'
    )
    $CertMode = $modeMap[(Read-Choice -Title 'Как поступить с сертификатами НУЦ Минцифры?' -Options $options -Default $def -Unattended:$Unattended) - 1]
}

function Resolve-Fallback([string]$Reason) {
    if ($explicitCertMode) { throw $Reason }
    Write-Warn $Reason
    $fb = [string]$settings.RussianCA.FallbackMode
    if ($fb -eq 'Abort') { throw 'Ограничение НУЦ не подготовлено. Выберите другой режим явно.' }
    if ($fb -notin @('Builtin', 'Distrust')) { throw 'Некорректное значение RussianCA.FallbackMode.' }
    if (-not $Unattended) {
        $useDistrust = Read-YesNo -Question 'Вместо ограничения запретить сертификаты НУЦ полностью? (нет = оставить как в Яндексе)' -Default ($fb -eq 'Distrust')
        if ($useDistrust) { $fb = 'Distrust' } else { $fb = 'Builtin' }
    }
    return $fb
}

if ($CertMode -ne 'Builtin') {
    if ($primary -and $primary.Version -and $primary.Version -lt $Script:YBH.MinCertPolicyVer) {
        if ($explicitCertMode -or $settings.RussianCA.FallbackMode -eq 'Abort') { throw "Для режима $CertMode требуется версия $($Script:YBH.MinCertPolicyVer) или новее." }
        Write-Warn "Политики сертификатов работают с версии $($Script:YBH.MinCertPolicyVer), у вас $($primary.Version). Обновите браузер и запустите скрипт снова."
        $CertMode = 'Builtin'
    } elseif ($supported -and -not $supported.Contains('CADistrustedCertificates')) {
        if ($explicitCertMode -or $settings.RussianCA.FallbackMode -eq 'Abort') { throw 'Сборка не поддерживает CADistrustedCertificates.' }
        Write-Warn 'Сборка не знает политику CADistrustedCertificates — встроенное доверие НУЦ не отключить.'
        $CertMode = 'Builtin'
    }
}
if ($CertMode -eq 'Constrained' -and $permitted.Count -eq 0) { throw 'Для Constrained нужна хотя бы одна разрешённая зона.' }
if ($CertMode -eq 'Constrained' -and (-not $supported -or -not $supported.Contains('CACertificatesWithConstraints'))) {
    $CertMode = Resolve-Fallback 'Не удалось подтвердить наличие в сборке политики CACertificatesWithConstraints — ограничить НУЦ по доменам не получится.'
}

$rootCert = $null
$subCerts = @()
if ($CertMode -ne 'Builtin') {
    foreach ($spec in $certSpecs) {
        if ($CertMode -eq 'Distrust' -and $spec.role -ne 'root') { continue }
        $c = Get-NucCertificate -Spec $spec -SearchDirs $certDirs -NoDownload:$Offline -SkipCache:$DryRun
        if (-not $c) { Write-Warn "Не удалось получить «$($spec.name)» с совпадающим отпечатком"; continue }
        $until = $c.NotAfter.ToString('dd.MM.yyyy')
        if ($spec.role -eq 'root') {
            $rootCert = $c
            Write-Ok "$($spec.name): отпечаток совпал, действует до $until"
        } elseif ($c.NotAfter -lt (Get-Date)) {
            Write-Note "$($spec.name): срок действия истёк $until — пропускаю"
        } else {
            $subCerts += $c
            Write-Ok "$($spec.name): отпечаток совпал, действует до $until"
        }
    }
    if (-not $rootCert) {
        if ($explicitCertMode -or $CertMode -eq 'Distrust' -or $settings.RussianCA.FallbackMode -eq 'Abort') { throw 'Не удалось получить корневой сертификат НУЦ с заданным отпечатком.' }
        Write-Bad 'Нет корневого сертификата — без него встроенное доверие не отключить. Оставляю режим Builtin.'
        $CertMode = 'Builtin'
    } elseif ($CertMode -eq 'Constrained' -and $subCerts.Count -eq 0) {
        $CertMode = Resolve-Fallback 'Не удалось получить ни одного выпускающего сертификата (Sub CA). Положите их в папку certs\ — см. certs\README.md.'
    }
}

$certPolicies = @()
switch ($CertMode) {
    'Constrained' {
        $cidrs = @()
        if ($settings.RussianCA.BlockIpAddresses) { $cidrs = @('192.0.2.1/32', '2001:db8::1/128') }
        $certPolicies += [pscustomobject]@{ name = 'CADistrustedCertificates'; type = 'list'; value = @([Convert]::ToBase64String($rootCert.RawData)) }
        $certPolicies += [pscustomobject]@{ name = 'CACertificatesWithConstraints'; type = 'json'; value = (New-ConstraintsPolicyJson -Certificates $subCerts -DnsNames $permitted -Cidrs $cidrs) }
        Write-Ok ("Режим: Constrained. Зоны: " + (($permitted | ForEach-Object { '.' + $_ }) -join ' '))
    }
    'Distrust' {
        $certPolicies += [pscustomobject]@{ name = 'CADistrustedCertificates'; type = 'list'; value = @([Convert]::ToBase64String($rootCert.RawData)) }
        $removeNames += 'CACertificatesWithConstraints'
        Write-Ok 'Режим: Distrust. Корень НУЦ добавляется в список недоверенных. Эффект проверьте через SelfTest.cmd.'
    }
    default {
        $removeNames += @('CADistrustedCertificates', 'CACertificatesWithConstraints')
        Write-Ok 'Режим: Builtin. Доверие НУЦ остаётся таким, как его сделал Яндекс.'
    }
}

foreach ($caName in @('CADistrustedCertificates', 'CACertificatesWithConstraints')) {
    if (Test-KnownCaPolicy $caName $certSpecs) { continue }
    if ($CertMode -ne 'Builtin') { throw "В $caName есть сторонние или неизвестные записи. Изменения не применены." }
    $removeNames = @($removeNames | Where-Object { $_ -ne $caName })
    Write-Warn "Существующая политика $caName содержит сторонние записи и будет сохранена целиком."
}

foreach ($store in @('Cert:\LocalMachine\Root', 'Cert:\CurrentUser\Root')) {
    $found = @(Get-ChildItem -Path $store -ErrorAction SilentlyContinue | Where-Object { $_.Subject -like '*Russian Trusted*' })
    if ($found.Count -gt 0) {
        Write-Warn "Сертификат Минцифры установлен в системное хранилище $store. Проверьте цепочку доверия в браузере. Этому сертификату также могут доверять другие программы Windows. См. HELP.md, раздел «Системное хранилище»."
    }
}

# ---------------------------------------------------------------- 4. политики «только для домена»

# Для политик поиска требуется также расширенная редакция. Подсказка для обычной версии дана выше.
$domainOnly = @($plan | Where-Object { $_.domainOnly -and $_.group -ne 'google-search' })
$createMdm = $false
$mdmNeededButMissing = $false
if ($domainOnly.Count -gt 0 -and -not $managed) {
    Write-Step 'Политики, которые Windows-версия браузера применяет только в домене'
    foreach ($p in $domainOnly) { Write-Note "$($p.name) — $($p.desc)" }
    if (Test-FakeMdmPresent) {
        Write-Ok 'MDM-заглушка уже установлена — эти политики должны примениться.'
    } elseif ($edition.IsHome) {
        Write-Warn 'Windows Home не поддерживает MDM, обойти ограничение нельзя. Эти пункты нужно выключить вручную в настройках браузера (подсказка будет в конце).'
        $mdmNeededButMissing = $true
    } else {
        Write-Host ''
        Write-Host '  Можно поставить «MDM-заглушку»: два ключа реестра, после которых Windows и браузер' -ForegroundColor White
        Write-Host '  считают компьютер управляемым. Побочный эффект: в Параметрах Windows появится надпись' -ForegroundColor White
        Write-Host '  «Некоторыми параметрами управляет ваша организация», а у Защитника Windows может' -ForegroundColor White
        Write-Host '  отображаться «Защита от подделки управляется администратором». Откат — Restore.cmd.' -ForegroundColor White
        $pref = [string]$settings.FakeMdm
        if ($pref -eq 'Yes') { $createMdm = $true }
        elseif ($pref -eq 'No') { $createMdm = $false }
        else { $createMdm = Read-YesNo -Question '  Установить MDM-заглушку?' -Default $false -Unattended:$Unattended }
        if (-not $createMdm) { $mdmNeededButMissing = $true }
    }
}

# ---------------------------------------------------------------- 5. план

Write-Step 'План'
$startupLinks = @()
if ($groupsOn['start-page']) {
    $startupLinks = @(Get-StartupLinks Shared '')
    Write-Note "Пустая страница при запуске. Общих ярлыков для изменения: $($startupLinks.Count)."
}
$byGroup = $plan | Group-Object -Property group
foreach ($g in $byGroup) { Write-Note ('Группа {0,-18} политик: {1}' -f $g.Name, $g.Count) }
Write-Note "Политики сертификатов: $(@($certPolicies).Count)"
$doHosts = [bool]$settings.Hosts.Enabled -and -not $SkipHosts
$hostsDomains = @()
if ($doHosts) {
    $hostsDomains = @(Read-DomainList (Join-Path $ConfigDir ([string]$settings.Hosts.File)))
    Write-Note "Блокировка в hosts: доменов $($hostsDomains.Count)"
}
$runEntries = @()
if ($settings.Autorun.RemoveRunEntries) { $runEntries = @(Get-YandexRunEntries) }
$tasksAll = @(Get-YandexBrowserTasks)
$tasksToDisable = @()
if ($settings.Autorun.DisableBrowserTasks) { $tasksToDisable = @($tasksAll | Where-Object { $_.Kind -eq 'browser' -and $_.State -ne 'Disabled' }) }
Write-Note "Автозапуск: записей в Run — $($runEntries.Count), задач планировщика к отключению — $($tasksToDisable.Count)"
foreach ($t in @($tasksAll | Where-Object { $_.Kind -eq 'update' })) {
    Write-Note "Задачу обновления «$($t.TaskName)» не трогаю: обновления браузера закрывают уязвимости."
}

if ($DryRun) {
    Write-Step 'Значения политик'
    foreach ($p in $plan) { Set-PolicyEntry -Name $p.name -Type $p.type -Value $p.value -DryRun }
    foreach ($p in $certPolicies) { Set-PolicyEntry -Name $p.name -Type $p.type -Value $p.value -DryRun }
    foreach ($n in $removeNames) { [void](Remove-PolicyEntry -Name $n -DryRun) }
    if ($createMdm) { Write-Note '[dry-run] будет установлена MDM-заглушка' }
    foreach ($r in $runEntries) { Write-Note "[dry-run] удалить автозапуск $($r.Name) из $($r.Path)" }
    foreach ($t in $tasksToDisable) { Write-Note "[dry-run] отключить задачу $($t.TaskPath)$($t.TaskName)" }
    if ($doHosts) { Set-HostsBlock -Domains $hostsDomains -DryRun }
    Write-Host ''
    Write-Ok 'DRY-RUN завершён, ничего не изменено.'
    Exit-Script 0
}

if (-not $Unattended) {
    Write-Host ''
    if (-not (Read-YesNo -Question 'Применить изменения?' -Default $true)) {
        Write-Note 'Отменено, ничего не изменено.'
        Exit-Script 0
    }
}

# ---------------------------------------------------------------- 6. бэкап

Write-Step 'Резервная копия'
$backupDir = Join-Path $Script:YBH.BackupRoot ((Get-Date -Format 'yyyyMMdd-HHmmss-fffffff') + '-' + [guid]::NewGuid().ToString('N'))
foreach ($dir in @($Script:YBH.DataRoot, $Script:YBH.BackupRoot, $backupDir)) { New-BackupDirectory $dir }
try { Start-Transcript -Path (Join-Path $backupDir 'harden.log') | Out-Null } catch { }

$state = [ordered]@{
    Tool              = 'yandex-browser-hardening'
    ToolVersion       = $ToolVersion
    Created           = (Get-Date).ToString('s')
    Computer          = $env:COMPUTERNAME
    CertMode          = $CertMode
    Outcome           = 'Applying'
    BrowserVersion    = [string]$primary.Version
    ExpectedPolicies  = @(($plan + $certPolicies) | Select-Object name, type, value)
    RemovedPolicies   = @($removeNames)
    PolicyKeyExisted  = $false
    BlankStartupLinks = $startupLinks
    UserStartupTicket = $(if ($groupsOn['start-page'] -and $StartupRequest -ne [guid]::Empty) { $StartupRequest.ToString() })
    FakeMdmCreated    = $false
    HostsModified     = $false
    RunEntriesRemoved = @()
    TasksDisabled     = @()
}
$state.PolicyKeyExisted = Export-PolicyKey (Join-Path $backupDir 'policies.reg')
if ($groupsOn['start-page']) {
    $blankSource = Join-Path $RepoRoot 'assets\blank.html'
    $state.BlankPageHash = (Get-FileHash -LiteralPath $blankSource).Hash
    $state.BlankPageCreated = -not [IO.File]::Exists($BlankStartupFile)
    if (-not $state.BlankPageCreated) {
        Assert-BackupPathTrusted $BlankStartupFile
        if ((Get-FileHash -LiteralPath $BlankStartupFile).Hash -ne $state.BlankPageHash) {
            throw "Файл $BlankStartupFile уже существует и отличается от пустой страницы проекта."
        }
    }
}
if ($state.PolicyKeyExisted) { $state.PolicyHash = (Get-FileHash -LiteralPath (Join-Path $backupDir 'policies.reg')).Hash }
$hostsPath = Get-HostsPath
if (Test-Path -LiteralPath $hostsPath) { Copy-Item -LiteralPath $hostsPath -Destination (Join-Path $backupDir 'hosts.bak') -Force }
Save-State $state $backupDir
Write-Ok "Сохранено в $backupDir"

$errors = 0
if ($state.BlankPageCreated) { [IO.File]::Copy($blankSource, $BlankStartupFile) }
foreach ($link in $startupLinks) {
    try { Set-StartupLinkArguments $link '' $BlankStartupArgs $backupDir } catch { $errors++; Write-Bad $_.Exception.Message }
}

# ---------------------------------------------------------------- 7. политики

Write-Step 'Записываю политики'
$written = 0
foreach ($p in $plan) {
    try {
        Set-PolicyEntry -Name $p.name -Type $p.type -Value $p.value
        $written++
    } catch {
        $errors++
        Write-Bad "$($p.name): $($_.Exception.Message)"
    }
}
try {
    foreach ($p in $certPolicies) {
        Set-PolicyEntry -Name $p.name -Type $p.type -Value $p.value
        if (-not (Test-RegistryPolicy $p.name $p.type $p.value)) { throw "Не удалось проверить запись $($p.name)." }
        $written++
    }
} catch {
    $errors++
    Write-Bad "Ошибка политик сертификатов: $($_.Exception.Message)"
}
foreach ($n in $removeNames) {
    try { if (Remove-PolicyEntry -Name $n) { Write-Note "Удалена политика $n" } } catch { $errors++; Write-Bad "$n`: $($_.Exception.Message)" }
}
Write-Ok "Записано политик: $written"

# ---------------------------------------------------------------- 8. MDM-заглушка

if ($createMdm) {
    Write-Step 'MDM-заглушка'
    try {
        Enable-FakeMdm
        $state.FakeMdmCreated = $true
        Save-State $state $backupDir
        Write-Ok 'Установлена'
        $mdmNeededButMissing = $false
    } catch { $errors++; Write-Bad $_.Exception.Message }
}

# ---------------------------------------------------------------- 9. автозапуск

if ($runEntries.Count -gt 0 -or $tasksToDisable.Count -gt 0) {
    Write-Step 'Автозапуск браузера'
    foreach ($r in $runEntries) {
        try {
            $state.RunEntriesRemoved += $r
            Save-State $state $backupDir
            Remove-ItemProperty -LiteralPath $r.Path -Name $r.Name -ErrorAction Stop
            Write-Ok "Удалена запись $($r.Name)"
        } catch { $errors++; Write-Bad "$($r.Name): $($_.Exception.Message)" }
    }
    foreach ($t in $tasksToDisable) {
        try {
            $state.TasksDisabled += [pscustomobject]@{ TaskPath = $t.TaskPath; TaskName = $t.TaskName }
            Save-State $state $backupDir
            Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction Stop | Out-Null
            Write-Ok "Отключена задача $($t.TaskName)"
        } catch { $errors++; Write-Bad "$($t.TaskName): $($_.Exception.Message)" }
    }
    Save-State $state $backupDir
}

# ---------------------------------------------------------------- 10. hosts

if ($doHosts -and $hostsDomains.Count -gt 0) {
    Write-Step 'Файл hosts'
    try {
        $state.HostsModified = $true
        Save-State $state $backupDir
        Set-HostsBlock -Domains $hostsDomains
        Write-Ok "Заблокировано доменов: $($hostsDomains.Count)"
    } catch {
        $errors++
        Write-Bad "Не удалось изменить hosts: $($_.Exception.Message). Антивирус может защищать этот файл."
    }
}

$state.Outcome = if ($errors) { 'Partial' } else { 'Applied' }
Save-State $state $backupDir

# ---------------------------------------------------------------- 11. итог

Write-Step 'Готово'
if ($errors -gt 0) { Write-Warn "Ошибок: $errors — подробности выше и в $backupDir\harden.log" } else { Write-Ok 'Без ошибок' }

if ($mdmNeededButMissing) {
    Write-Host ''
    Write-Host '  Для этих политик проверьте browser://policy. При игнорировании используйте настройки браузера:' -ForegroundColor Yellow
    foreach ($p in $domainOnly) {
        if ($p.uiHint) { Write-Host "   • $($p.uiHint)" -ForegroundColor Yellow }
    }
}

Write-Host ''
Write-Host '  Дальше:' -ForegroundColor White
Write-Host '   1. Полностью закройте Яндекс Браузер (и значок в трее) и откройте снова.'
Write-Host '   2. Откройте browser://policy — там должны быть политики со статусом «OK».'
if ($CertMode -ne 'Builtin') {
    Write-Host '   3. Запустите SelfTest.cmd и проверьте выбранный режим НУЦ на реальном сайте.'
}
Write-Host '   Watch.cmd включает уведомления о смене версии браузера и расхождениях политик.'
Write-Host "   Откат всех изменений: Restore.cmd (бэкап: $backupDir)"

try { Stop-Transcript | Out-Null } catch { }
if (-not $errors -and $state.UserStartupTicket) { Exit-Script 10 }
Exit-Script ([int]($errors -gt 0))
