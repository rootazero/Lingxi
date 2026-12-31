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
$lines[$setup] += "`r`nSetupMutex=Global\$appId.setup"
$stateScript = Join-Path $PSScriptRoot 'windows-install-state.ps1'
$upgradeScript = Join-Path $PSScriptRoot 'windows-upgrade-files.ps1'
$tsfPathsScript = Join-Path $PSScriptRoot 'windows-tsf-paths.ps1'
$manifestPath = Join-Path (Split-Path $path) 'lingxi-install-manifest.json'
$lines[$files] += "`r`nSource: `"$stateScript`"; DestName: `"lingxi-install-state.ps1`"; Flags: dontcopy noencryption"
$lines[$files] += "`r`nSource: `"$upgradeScript`"; DestName: `"lingxi-upgrade-files.ps1`"; Flags: dontcopy noencryption"
$lines[$files] += "`r`nSource: `"$tsfPathsScript`"; DestName: `"windows-tsf-paths.ps1`"; Flags: dontcopy noencryption"
$lines[$files] += "`r`nSource: `"$manifestPath`"; DestName: `"lingxi-install-manifest.json`"; Flags: dontcopy noencryption"
# NSH normally deletes its previous bundle tree. On upgrade, overwrite only packaged files.
$deleteBundle = [Array]::IndexOf($lines, 'Type: filesandordirs; Name: "{app}\nsh"')
if ($deleteBundle -ge 0) { $lines[$deleteBundle] += '; Check: LingxiFreshInstall' }
foreach ($icon in @($lines -match '^Name: "\{auto(?:programs|desktop)\}\\lingxi";')) {
    if (-not $TsfPayload) {
        $lines[[Array]::IndexOf($lines, $icon)] += '; Check: LingxiFreshInstall'
    } elseif ($icon.StartsWith('Name: "{autodesktop}')) {
        # Overwriting the old uninstall log must also carry a previously installed shortcut.
        $lines[[Array]::IndexOf($lines, $icon)] = $icon.Replace('; Tasks: desktopicon', '; Check: LingxiKeepDesktopShortcut')
    }
}
$launch = @($lines -match '^Filename: "\{app\}\\lingxi.exe"; .*postinstall')
if ($launch.Count -gt 1) { throw 'Unexpected application launch entries.' }
if ($launch.Count) { $lines[[Array]::IndexOf($lines, $launch[0])] += '; Check: LingxiMayLaunch' }

$desktopPayload = Join-Path (Split-Path $path) 'lingxi'
$manifest = @(Get-ChildItem -LiteralPath $desktopPayload -File -Recurse | ForEach-Object {
    $relative = $_.FullName.Substring($desktopPayload.Length + 1)
    if ($relative -ne 'lingxi.exe' -and $relative -notmatch '^nsh(?:\\[A-Za-z0-9_-]+)*\\[A-Za-z0-9_.-]+\.[A-Za-z0-9]+$') {
        throw "Unexpected app payload path: $relative"
    }
    [pscustomobject]@{ Path = $relative; Hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }
})
if ('lingxi.exe' -notin $manifest.Path) { throw 'Missing Lingxi desktop payload.' }
$name = 'lingxi'
if ($TsfPayload) {
    $payload = [IO.Path]::GetFullPath($TsfPayload)
    if ($payload -match '["{}\r\n]') { throw 'Unexpected TSF payload path.' }
    $lines[$code] += "`r`n" + [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'windows-tsf-installer.iss.inc'))
    $uninstallGuard = [Array]::IndexOf($lines, '  if CurUninstallStep <> usUninstall then')
    if ($uninstallGuard -le $code -or $lines[$uninstallGuard + 1] -cne '    Exit;') {
        throw 'Unexpected NSH Windows recipe: cannot safely integrate uninstall cleanup.'
    }
    # The installed retirement script keeps tsf nonempty until Inno removes its own files.
    $lines[$uninstallGuard] = "  if (CurUninstallStep = usPostUninstall) and LingxiUnregisteredCleanup then`r`n" +
        "    RemoveDir(ExpandConstant('{app}\tsf'));`r`n" + $lines[$uninstallGuard]
    $lines[$uninstallGuard + 1] += "`r`n  LingxiRemoveKeyboard();"
    # The previous log tracks the fixed-path TSF DLL. Carry forward the supported payload,
    # but let the retirement task own mapped DLLs rather than the inherited uninstall log.
    $lines[$setup] += "`r`nUninstallLogMode=overwrite"
    foreach ($file in 'lingxi_windows_tsf.dll', 'lingxi-tsf-register.exe', 'windows-tsf-account.ps1', 'windows-tsf-paths.ps1', 'windows-tsf-delete.ps1', 'windows-tsf-retirement.ps1') {
        $source = if ($file.EndsWith('.ps1')) { Join-Path $PSScriptRoot $file } else { Join-Path $payload $file }
        $manifest += [pscustomobject]@{ Path = "tsf\$file"; Hash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash }
        if ($file -eq 'lingxi_windows_tsf.dll') {
            $lines[$files] += "`r`nSource: `"$source`"; DestDir: `"{code:LingxiTsfDirectory}`"; Flags: uninsneveruninstall; Check: IsAdminInstallMode"
        } else {
            $lines[$files] += "`r`nSource: `"$source`"; DestDir: `"{app}\tsf`"; Flags: ignoreversion; Check: IsAdminInstallMode"
        }
        if ($file -in 'windows-tsf-delete.ps1', 'windows-tsf-retirement.ps1') {
            $lines[$files] += "`r`nSource: `"$source`"; DestName: `"$file`"; Flags: dontcopy noencryption"
        } elseif ($file -ne 'windows-tsf-paths.ps1') {
            $lines[$files] += "`r`nSource: `"$source`"; DestName: `"preflight-$file`"; Flags: dontcopy noencryption"
        }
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
    $lines = @('#define LingxiWithTsf') + $lines
}
$lines += [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'windows-upgrade.iss.inc'))
$lines = @(
    ('#define LingxiAppId "' + $appId + '"'),
    ('#define LingxiAdminDirectory "' + $name + '"'),
    '#define LingxiClsidId "{E5E8DD65-01DD-4282-8054-986A076CDDA8}"',
    '#define LingxiProfileId "{94168A91-3530-456B-B04C-5A3E0267AA8F}"'
) + $lines
[IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject $manifest -Depth 3), [Text.UTF8Encoding]::new($true))
[IO.File]::WriteAllLines($path, $lines, [Text.UTF8Encoding]::new($true))
