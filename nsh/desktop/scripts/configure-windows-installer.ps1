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

$lines[$privileges] = "PrivilegesRequired=admin`r`nPrivilegesRequiredOverridesAllowed=dialog`r`nUsePreviousPrivileges=no"
if ($TsfPayload) {
    $payload = [IO.Path]::GetFullPath($TsfPayload)
    if ($payload -match '["{}\r\n]') { throw 'Unexpected TSF payload path.' }
    $files = [Array]::IndexOf($lines, '[Files]')
    $code = [Array]::IndexOf($lines, '[Code]')
    $close = [Array]::IndexOf($lines, 'CloseApplications=force')
    if ($files -le $setup -or $code -le $files -or $close -le $setup -or @($lines -match '(PrepareToInstall|CurStepChanged|InitializeUninstall)\s*\(').Count) {
        throw 'Unexpected NSH Windows recipe: cannot safely add the TSF lifecycle.'
    }
    $lines[$close] = 'CloseApplications=no'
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
    $lines = @('#define LingxiAdminDirectory "' + $name + '"') + $lines
}
[IO.File]::WriteAllLines($path, $lines, [Text.UTF8Encoding]::new($true))
