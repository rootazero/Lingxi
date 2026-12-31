# Exercise the uninstall account gates with in-memory registry keys and a synthetic language list.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$tsf = Join-Path $root 'tsf'
$account = Join-Path $tsf 'windows-tsf-account.ps1'
$retire = Join-Path $tsf 'windows-tsf-retirement.ps1'
$paths = Join-Path $tsf 'windows-tsf-paths.ps1'
function Assert-Account($Operation, $Fault, $Expected) {
    $env:TEST_FAULT = $Fault
    if ($Operation -eq 'retire') {
        & $retire -Operation retire -Uninstall -AppId 'test.tsf' -InstallRoot $root -Clsid ([guid]::Empty) `
            -Profile ([guid]::Empty) -Dll (Join-Path $tsf 'lingxi_windows_tsf.dll')
    } else { & $account -Operation $Operation }
    if ($LASTEXITCODE -ne $Expected) { throw "$Operation ($Fault) returned $LASTEXITCODE, expected $Expected" }
}
try {
    $null = [IO.Directory]::CreateDirectory($tsf)
    Set-Content (Join-Path $tsf 'lingxi_windows_tsf.dll') 'fixture'
    (Get-Content (Join-Path $PSScriptRoot '..\windows-tsf-paths.ps1') -Raw).Replace(
        '[Security.Principal.WindowsIdentity]::GetCurrent().User.Value', "'S-1-5-21'") | Set-Content $paths
    @'
function Assert-LingxiNoReparse($Path) {
    if ($env:TEST_FAULT -eq 'reparse') { throw 'Unsafe reparse point' }
}
function Assert-LingxiMachinePath($Path) {
    if (-not $Path -or ($Path -like '*.dll' -and $env:TEST_FAULT -eq 'acl')) { throw 'Unsafe machine path' }
}
function New-TestRegistry {
    $registry = [pscustomobject]@{}
    $registry | Add-Member ScriptMethod Dispose {}
    $registry | Add-Member ScriptMethod OpenSubKey {
        param($Key)
        if ($Key -notlike '*\InprocServer32' -or $env:TEST_FAULT -eq 'missing-server') { return }
        $server = [pscustomobject]@{}
        $server | Add-Member ScriptMethod Dispose {}
        $server | Add-Member ScriptMethod GetValueKind {
            param($Name)
            if ($env:TEST_FAULT -eq "type-$Name") { return 'ExpandString' }
            'String'
        }
        $server | Add-Member ScriptMethod GetValue {
            param($Name)
            switch ($Name) {
                '' {
                    if ($env:TEST_FAULT -eq 'outside') { return (Join-Path $PSScriptRoot '..\lingxi_windows_tsf.dll') }
                    Join-Path $PSScriptRoot 'lingxi_windows_tsf.dll'
                }
                'LingxiOwnerSid' { if ($env:TEST_FAULT -eq 'owner') { return 'S-1-5-22' }; 'S-1-5-21' }
                'ThreadingModel' { if ($env:TEST_FAULT -eq 'thread') { return 'Both' }; 'Apartment' }
                default { throw 'Unknown registry value' }
            }
        }
        $server
    }
    $registry
}
'@ | Add-Content $paths
    $source = Get-Content (Join-Path $PSScriptRoot '..\windows-tsf-account.ps1') -Raw
    $source = $source.Replace('[Security.Principal.WindowsIdentity]::GetCurrent().User.Value', "'S-1-5-21'").Replace(
        "[Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine','Registry64')", '(New-TestRegistry)')
    $source.Replace("`$env:PSModulePath =", @'
function Get-ItemPropertyValue { 'S-1-5-21' }
function Get-WinUserLanguageList { [pscustomobject]@{ LanguageTag = 'en-US'; InputMethodTips = @('other') } }
function Get-WinDefaultInputMethodOverride { [pscustomobject]@{ InputMethodTip = 'other' } }
function Set-WinUserLanguageList { throw 'Unexpected language write' }
function Test-Path { $false }
function Remove-Item { throw 'Unexpected registry write' }
$env:PSModulePath =
'@) | Set-Content $account
    # Keep the retirement preflight only. Never copy maintenance files or schedule a task.
    $source = Get-Content (Join-Path $PSScriptRoot '..\windows-tsf-retirement.ps1') -Raw
    $source = $source.Substring(0, $source.IndexOf('            if (-not [IO.Directory]::Exists($store))'))
    $source.Replace(". (Join-Path `$PSScriptRoot 'windows-tsf-delete.ps1')", '').Replace(
        '[IO.Path]::GetFullPath($env:ProgramFiles)', '[IO.Path]::GetDirectoryName($InstallRoot)').Replace(
        "[Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine','Registry64')", '(New-TestRegistry)') + @'
            exit 0
        }
    } finally { $registry.Dispose() }
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
'@ | Set-Content $retire
    foreach ($operation in 'owns-registration','can-remove','remove','retire') {
        Assert-Account $operation '' 0
        "PASS $operation allows retry after profile removal"
        foreach ($fault in 'owner','outside','thread','type-','type-LingxiOwnerSid','type-ThreadingModel','acl','reparse','missing-server') {
            Assert-Account $operation $fault 1
        }
        "PASS $operation refuses untrusted server evidence"
    }
    . $paths
    $env:TEST_FAULT = ''
    $rejected = $false
    try { Get-LingxiTsfBinding (New-TestRegistry) $root ([guid]::Empty) ([guid]::Empty) }
    catch { $rejected = $_.Exception.Message -eq 'Incomplete Lingxi TSF registration.' }
    if (-not $rejected) { throw 'Upgrade accepted a missing profile' }
    'PASS upgrade still requires a complete binding'
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
