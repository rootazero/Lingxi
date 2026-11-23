param(
    [Parameter(Mandatory = $true)][string]$RecipePath,
    [string]$TsfPayload,
    [switch]$LocalDiagnostic
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$path = (Resolve-Path -LiteralPath $RecipePath).Path
$lines = [IO.File]::ReadAllLines($path)
$setup = [Array]::IndexOf($lines, '[Setup]')
$directory = [Array]::IndexOf($lines, 'DefaultDirName={autopf}\lingxi')
$privileges = [Array]::IndexOf($lines, 'PrivilegesRequired=lowest')
foreach ($key in @('DefaultDirName', 'PrivilegesRequired')) {
    if (@($lines -match "^$key=").Count -ne 1) {
        throw "Unexpected NSH Windows recipe: expected exactly one $key directive."
    }
}
if ($setup -lt 0 -or $directory -le $setup -or $privileges -le $setup -or
    @($lines -match '^(PrivilegesRequiredOverridesAllowed|UsePreviousPrivileges)=').Count -gt 0) {
    throw 'Unexpected NSH Windows recipe: review the install scope before shipping.'
}
$nextSection = $lines[($setup + 1)..([Math]::Max($directory, $privileges))] -match '^\['
if ($nextSection) { throw 'Unexpected NSH Windows recipe: scope directives must be in [Setup].' }

$files = [Array]::IndexOf($lines, '[Files]')
$code = [Array]::IndexOf($lines, '[Code]')
$close = [Array]::IndexOf($lines, 'CloseApplications=force')
$appIds = @($lines -match '^AppId=')
if ($files -le $setup -or $code -le $files -or $close -le $setup -or $appIds.Count -ne 1 -or
    $appIds[0] -notmatch '^AppId=([A-Za-z0-9_.-]+)$' -or
    @($lines -match '(PrepareToInstall|CurStepChanged|InitializeUninstall|DeinitializeSetup)\s*\(').Count) {
    throw 'Unexpected NSH Windows recipe: cannot safely integrate the Lingxi installer.'
}
$appId = if ($LocalDiagnostic -and $TsfPayload) { 'dev.nsh.lingxi.tsf-local-diagnostic' } else { $Matches[1] }
$lines[$privileges] = "PrivilegesRequired=admin`r`nPrivilegesRequiredOverridesAllowed=dialog`r`nUsePreviousPrivileges=no"
$lines[$close] = 'CloseApplications=no'
$stateScript = Join-Path $PSScriptRoot 'windows-install-state.ps1'
$lines[$files] += "`r`nSource: `"$stateScript`"; DestName: `"lingxi-install-state.ps1`"; Flags: dontcopy noencryption"
if ($TsfPayload) {
    $payload = [IO.Path]::GetFullPath($TsfPayload)
    if ($payload -match '["{}\r\n]') { throw 'Unexpected TSF payload path.' }
    $lines[$code] += "`r`n" + [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'windows-tsf-installer.iss.inc'))
    $uninstallGuard = [Array]::IndexOf($lines, '  if CurUninstallStep <> usUninstall then')
    if ($uninstallGuard -le $code -or $lines[$uninstallGuard + 1] -cne '    Exit;') {
        throw 'Unexpected NSH Windows recipe: cannot safely integrate uninstall cleanup.'
    }
    $lines[$uninstallGuard + 1] += "`r`n  LingxiRemoveKeyboard();"
    foreach ($file in 'lingxi_windows_tsf.dll', 'lingxi-tsf-register.exe', 'windows-tsf-account.ps1') {
        $source = if ($file -eq 'windows-tsf-account.ps1') { Join-Path $PSScriptRoot $file } else { Join-Path $payload $file }
        $lines[$files] += "`r`nSource: `"$source`"; DestDir: `"{app}\tsf`"; Flags: ignoreversion; Check: IsAdminInstallMode"
        $lines[$files] += "`r`nSource: `"$source`"; DestName: `"preflight-$file`"; Flags: dontcopy noencryption"
    }
    $name = if ($LocalDiagnostic) { 'Lingxi TSF Local Diagnostic' } else { 'lingxi' }
    if ($LocalDiagnostic) {
        # This separate scope cannot overwrite or uninstall the existing desktop package.
        $lines = @($lines | ForEach-Object {
            $_ -replace '^AppId=.*$', 'AppId=dev.nsh.lingxi.tsf-local-diagnostic' `
               -replace '^AppName=.*$', 'AppName=Lingxi TSF Local Diagnostic' `
               -replace '^DefaultDirName=.*$', 'DefaultDirName={autopf}\Lingxi TSF Local Diagnostic' `
               -replace '^DefaultGroupName=.*$', 'DefaultGroupName=Lingxi TSF Local Diagnostic' `
               -replace '^UninstallDisplayName=.*$', 'UninstallDisplayName=Lingxi TSF Local Diagnostic' `
               -replace '^(Name: "\{auto(?:programs|desktop)\}\\)lingxi(";)', '${1}Lingxi TSF Local Diagnostic$2' `
               -replace '(AppUserModelID: ")dev\.nsh\.lingxi\.desktop(")', '${1}dev.nsh.lingxi.tsf-local-diagnostic$2'
        })
    }
    $lines = @('#define LingxiWithTsf', ('#define LingxiAdminDirectory "' + $name + '"')) + $lines
}
$lines += [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'windows-upgrade.iss.inc'))
$lines = @(
    ('#define LingxiAppId "' + $appId + '"'),
    '#define LingxiClsidId "{E5E8DD65-01DD-4282-8054-986A076CDDA8}"',
    '#define LingxiProfileId "{94168A91-3530-456B-B04C-5A3E0267AA8F}"'
) + $lines
[IO.File]::WriteAllLines($path, $lines, [Text.UTF8Encoding]::new($true))
