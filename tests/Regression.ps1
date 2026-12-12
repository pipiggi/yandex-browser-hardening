# Изолированные проверки для Windows PowerShell 5.1 и PowerShell 7.
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'src\YBH.Common.ps1')
function Assert($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
$id = [guid]::NewGuid().ToString('N')
$fixture = Join-Path ([IO.Path]::GetTempPath()) "ybh-test-$id"
$regRoot = "HKCU:\Software\YBH-Test-$id"
$Script:YBH.PolicyKey = Join-Path $regRoot 'Policies'
$Script:YBH.PolicyKeyReg = "HKCU\Software\YBH-Test-$id\Policies"
New-Item -ItemType Directory -Path $fixture | Out-Null
New-Item -Path $regRoot | Out-Null
try {
    $settings = Read-JsonFile (Join-Path $repo 'config/settings.json')
    $certs = @(foreach ($spec in $settings.RussianCA.Certificates) {
        $cert = Get-NucCertificate $spec @((Join-Path $repo 'certs')) -NoDownload
        Assert ($null -ne $cert) "Missing pinned certificate $($spec.name)"
        $cert
    })
    $constraint = New-ConstraintsPolicyJson @($certs[1], $certs[2]) @(ConvertTo-DnsConstraintNames @('ru','рф','su')) @('192.0.2.1/32')
    $items = ConvertFrom-Json -InputObject $constraint
    Assert ($items.Count -eq 2 -and $items[0].constraints.permitted_dns_names -contains 'xn--p1ai') 'Invalid constraints'
    $root64 = [Convert]::ToBase64String($certs[0].RawData)
    Set-PolicyEntry CADistrustedCertificates list @($root64)
    Assert (Test-KnownCaPolicy CADistrustedCertificates $settings.RussianCA.Certificates) 'Known CA list rejected'
    Set-PolicyEntry CADistrustedCertificates list @('foreign')
    Assert (-not (Test-KnownCaPolicy CADistrustedCertificates $settings.RussianCA.Certificates)) 'Foreign CA list accepted'
    [void](Remove-PolicyEntry CADistrustedCertificates)

    Set-PolicyEntry Existing list @('original')
    $file = Join-Path $fixture 'policies.reg'
    Assert (Export-PolicyKey $file) 'Export failed'
    $before = [pscustomobject]@{PolicyKeyExisted=$true; PolicyHash=(Get-FileHash $file).Hash; ExpectedPolicies=@(
        [pscustomobject]@{name='Existing';type='list';value=@('modified','extra')},
        [pscustomobject]@{name='Added';type='dword';value=1}); RemovedPolicies=@(); Outcome='Applied'; BrowserVersion='1.0'}
    Set-PolicyEntry Existing list @('modified','extra')
    Set-PolicyEntry Added dword 1
    Set-PolicyEntry Unrelated string 'keep'
    function Get-YandexInstallations { [pscustomobject]@{Version=[version]'1.1'} }
    $check = Get-HardeningDrift $before
    Assert ($check.Mismatch.Count -eq 0 -and $check.Messages.Count -eq 1) 'Version change confused with policy drift'
    Set-PolicyEntry Added string '1'
    Assert ((Get-HardeningDrift $before).Mismatch -contains 'Added') 'Wrong registry type accepted'
    # Только эта синтетическая копия находится в пользовательской папке Temp.
    function Assert-BackupPathTrusted([string]$Path) { Assert ($Path -eq $file) 'Unexpected backup path' }
    Move-Item -LiteralPath $file -Destination ($file + '.hold')
    $failed = $false
    try { Restore-PolicySnapshot $before $fixture } catch { $failed = $true }
    Assert ($failed -and (Get-PolicyEntry Added) -eq '1') 'Missing backup changed registry'
    Move-Item -LiteralPath ($file + '.hold') -Destination $file
    Restore-PolicySnapshot $before $fixture
    Assert (Test-RegistryPolicy Existing list @('original')) 'Previous list was not restored'
    Assert ($null -eq (Get-PolicyEntry Added) -and (Get-PolicyEntry Unrelated) -eq 'keep') 'Scoped rollback failed'
    $legacy = [pscustomobject]@{PolicyKeyExisted=$true}
    Restore-PolicySnapshot $legacy $fixture
    Assert ((Test-RegistryPolicy Existing list @('original')) -and $null -eq (Get-PolicyEntry Unrelated)) 'Legacy rollback failed'
    Save-State $before $fixture
    $before.Outcome = 'Restored'
    Save-State $before $fixture
    Assert ((Read-JsonFile (Join-Path $fixture 'state.json')).Outcome -eq 'Restored') 'State update failed'
    $legacyDir = [IO.Directory]::CreateDirectory((Join-Path $fixture 'legacy')).FullName
    Protect-LegacyPolicyRollback $legacyDir $fixture
    Set-PolicyEntry Later string 'keep'
    $refused = $false
    try { Protect-LegacyPolicyRollback $legacyDir $fixture } catch { $refused = $true }
    Assert ($refused -and (Get-PolicyEntry Later) -ceq 'keep') 'Full legacy rollback missed registry drift'

    function Get-HostsPath { Join-Path $fixture 'hosts' }
    function ipconfig.exe { }
    $hostsFile = Get-HostsPath
    $hostsBackup = Join-Path $fixture 'hosts.bak'
    $encoding = [Text.UTF8Encoding]::new($true)
    [IO.File]::WriteAllText($hostsFile, '# кириллица', $encoding)
    Copy-Item $hostsFile $hostsBackup
    Set-HostsBlock @('first.example')
    Restore-HostsBlock $hostsBackup
    Assert ((Get-FileHash $hostsFile).Hash -eq (Get-FileHash $hostsBackup).Hash) 'Hosts bytes changed'
    [IO.File]::WriteAllText($hostsFile, '# кириллица', [Text.UTF8Encoding]::new($false))
    Set-HostsBlock @('legacy.example')
    Restore-HostsBlock $hostsBackup
    Assert ((Get-FileHash $hostsFile).Hash -eq (Get-FileHash $hostsBackup).Hash) 'Legacy UTF-8 BOM was lost'
    Set-HostsBlock @('first.example')
    Copy-Item $hostsFile $hostsBackup -Force
    Set-HostsBlock @('second.example')
    [IO.File]::AppendAllText($hostsFile, '# user edit', $encoding)
    Restore-HostsBlock $hostsBackup
    $restored = [IO.File]::ReadAllText($hostsFile)
    Assert ($restored.Contains('first.example') -and -not $restored.Contains('second.example') -and $restored.Contains('# user edit')) 'Repeated hosts rollback failed'
    . (Join-Path $repo 'src/YBH.NewTab.ps1')
    $data = Join-Path $fixture 'User Data'
    $profile = [IO.Directory]::CreateDirectory((Join-Path $data 'Default')).FullName
    $prefsPath = Join-Path $profile 'Preferences'
    $localState = Join-Path $data 'Local State'
    [IO.File]::WriteAllText($localState,'{"ya":{"ntp":{"ads_disabled":false}},"other":17}')
    $snapshot = Join-Path $profile $NewTabStateFile
    $initial = '{"ya":{"ntp":{"ads_disabled":false,"clock":{"enabled":true}}},"other":{"Key":"A","key":"B","id":9876543210987654321,"sp":"  ","empty":[]}}'
    [IO.File]::WriteAllText($prefsPath, $initial)
    $engine = (Get-Process -Id $PID).Path
    function Invoke-NewTabCase([string]$Mode, [int]$Code = 0, [string[]]$Extra = @()) {
        # Windows PowerShell превращает stderr дочернего процесса в NativeCommandError.
        # Ожидаемые отказы проверяются по коду выхода.
        $ErrorActionPreference = 'Continue'
        $out = & $engine -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'src/Set-YandexNewTab.ps1') -Mode $Mode -UserDataDir $data @Extra 2>&1
        Assert ($LASTEXITCODE -eq $Code) "NewTab $Mode (expected exit $Code, got ${LASTEXITCODE}): $out"
    }
    $lock = [IO.File]::Open((Join-Path $data 'lockfile'), 'OpenOrCreate','ReadWrite','None')
    try { Invoke-NewTabCase Clean 1 } finally { $lock.Dispose() }
    Assert (([IO.File]::ReadAllText($prefsPath) -ceq $initial) -and -not [IO.File]::Exists($snapshot)) 'Busy profile modified'
    Invoke-NewTabCase Clean
    $values = Get-NewTabValues (Read-NewTabDocument $prefsPath)
    Assert (@($values.Values | Where-Object { $_ -isnot [bool] -or $_ }).Count -eq 0) 'Clean left an element on'
    Assert (([IO.File]::ReadAllText($prefsPath)).Contains('"neuro_question":{"enabled_by_user":false}')) 'Ask Alice button was not switched off'
    Assert (([IO.File]::ReadAllText($localState)).Contains('"ads_disabled":true')) 'Shared banner was not switched off'
    Set-SharedBanner $data 'Profile 1' $true
    Assert ((Get-SharedBannerStatus $data).Show) 'Second profile could not enable shared banner'
    Set-SharedBanner $data 'Profile 1' $false -Restore
    Assert ((Get-SharedBannerStatus $data).Show -eq $false) 'Previous profile banner selection lost'
    [IO.File]::WriteAllText($localState,'{"ya":{"ntp":{"ads_disabled":false}},"other":17}')
    Invoke-NewTabCase Status 2
    Assert (@(Get-NewTabDrift $data).Count -eq 1) 'Shared banner drift missed'
    $hash = (Get-FileHash $prefsPath).Hash
    Invoke-NewTabCase Clean
    Assert ($hash -eq (Get-FileHash $prefsPath).Hash) 'Repeated apply changed preferences'
    Invoke-NewTabCase Search
    $raw = [IO.File]::ReadAllText($prefsPath)
    Assert ($raw.Contains('"restore_to_homepage_if_empty":false')) 'Home page on empty session was not turned off'
    Assert ($raw.Contains('"ads_disabled":true') -and $raw.Contains('"smartbox":{"enabled":true}')) 'Search or ad inversion failed'
    Assert ($raw.Contains('"Key":"A","key":"B","id":9876543210987654321,"sp":"  ","empty":[]')) 'Unrelated JSON changed'
    [IO.File]::WriteAllText($prefsPath,$raw.Replace('"ads_disabled":true','"ads_disabled":false').Replace('"empty":[]','"empty":["later"]'))
    Assert (@(Get-NewTabDrift $data).Count -eq 1) 'New tab drift was missed'
    Invoke-NewTabCase Status 2
    $custom = Join-Path $fixture 'custom.json'
    $options = Get-Content -Raw -Encoding UTF8 (Join-Path $repo 'config/new-tab.json') | ConvertFrom-Json
    $options.Tiles = $true
    $options.SearchBar = $true
    $options | ConvertTo-Json | Set-Content -Encoding UTF8 $custom
    Invoke-NewTabCase Custom 0 @('-ConfigFile',$custom)
    $values = Get-NewTabValues (Read-NewTabDocument $prefsPath)
    Assert ($values.Tiles -and $values.SearchBar -and -not $values.AdBanner) 'Custom ignored selection'
    $options.Tiles = 'false'
    $options | ConvertTo-Json | Set-Content -Encoding UTF8 $custom
    Invoke-NewTabCase Custom 1 @('-ConfigFile',$custom)
    Assert (@(Get-NewTabDrift $data).Count -eq 0) 'Invalid config changed state'
    Invoke-NewTabCase Restore
    $values = Get-NewTabValues (Read-NewTabDocument $prefsPath)
    Assert ($null -eq $values.AskAliceButton -and ([IO.File]::ReadAllText($localState)).Contains('"ads_disabled":false') -and ([IO.File]::ReadAllText($localState)).Contains('"other":17') -and -not (Test-Path (Join-Path $data 'YBH-Banner.v1.json'))) 'Shared banner or Alice rollback failed'
    Assert ($values.Clock -and $values.AdBanner -and $null -eq $values.Tiles -and -not [IO.File]::Exists($snapshot)) 'Scoped new tab restore failed'
    Assert (([IO.File]::ReadAllText($prefsPath)).Contains('"empty":["later"]')) 'Restore lost subsequent edit'
    # 1.3.0 never owned the startup checkbox. Capture its current value only on upgrade.
    Invoke-NewTabCase Clean
    $old = [IO.File]::ReadAllText($snapshot) | ConvertFrom-Json
    $old.Version = 1
    $old.Original.PSObject.Properties.Remove('HomeWhenEmpty')
    $old.Expected.PSObject.Properties.Remove('HomeWhenEmpty')
    $old.Original.PSObject.Properties.Remove('AskAliceButton')
    $old.Expected.PSObject.Properties.Remove('AskAliceButton')
    [IO.File]::WriteAllText($snapshot,($old | ConvertTo-Json -Depth 4))
    [IO.File]::WriteAllText($prefsPath,([IO.File]::ReadAllText($prefsPath)).Replace('"restore_to_homepage_if_empty":false','"restore_to_homepage_if_empty":true'))
    Invoke-NewTabCase Status
    Invoke-NewTabCase Clean
    Invoke-NewTabCase Restore
    Assert ((Get-NewTabValues (Read-NewTabDocument $prefsPath)).HomeWhenEmpty -eq $true) 'Upgrade lost original checkbox'

    Invoke-NewTabCase Clean
    $second = [IO.Directory]::CreateDirectory((Join-Path $data 'Profile 1')).FullName
    [IO.File]::WriteAllText((Join-Path $second 'Preferences'),$initial)
    Invoke-NewTabCase Search 0 @('-Profile','Profile 1')
    Set-SharedBanner $data 'Profile 2' $true
    Restore-AllNewTabProfiles $data
    Restore-AllNewTabProfiles $data
    Assert (-not (Test-Path $snapshot) -and -not (Test-Path (Join-Path $second $NewTabStateFile)) -and -not (Test-Path (Join-Path $data 'YBH-Banner.v1.json'))) 'Incomplete full profile rollback'
    Assert ((Get-NewTabValues (Read-NewTabDocument $localState) @('AdBanner')).AdBanner -and (Get-NewTabValues (Read-NewTabDocument (Join-Path $second 'Preferences'))).Clock) 'Original profile or shared banner state lost'

    . (Join-Path $repo 'src/YBH.Startup.ps1')
    $shell = New-Object -ComObject WScript.Shell
    $entry = [pscustomobject]@{Path=(Join-Path $fixture 'Example.lnk'); Target=$engine}
    $lnk = $shell.CreateShortcut($entry.Path)
    $lnk.TargetPath = $engine
    $lnk.Description = 'retain'
    $lnk.Save()
    Set-StartupLinkArguments $entry '' $BlankStartupArgs $fixture
    $updated = $shell.CreateShortcut($entry.Path)
    Assert ($updated.Arguments -ceq ('--enable-features=TabloVisibleSetting,ShowNtpBannerSetting --new-window ' + [uri]::new($BlankStartupFile).AbsoluteUri) -and $updated.Description -ceq 'retain') 'Shortcut apply failed'
    Set-StartupLinkArguments $entry $BlankStartupArgs '' $fixture
    Assert ($shell.CreateShortcut($entry.Path).Arguments -ceq '') 'Shortcut restore failed'
    Write-Host 'PASS: certificates, registry, update alerts, rollback, hosts, profiles and startup shortcuts.'
} finally {
    if ($regRoot -eq "HKCU:\Software\YBH-Test-$id") { Remove-Item -LiteralPath $regRoot -Recurse -Force }
    $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
    if ((Split-Path -Parent ([IO.Path]::GetFullPath($fixture))) -eq $parent -and (Split-Path -Leaf $fixture) -eq "ybh-test-$id") {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
