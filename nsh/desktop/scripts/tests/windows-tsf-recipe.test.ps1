$ErrorActionPreference = 'Stop'
$dir = Join-Path ([IO.Path]::GetTempPath()) ('lingxi-recipe-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $dir | Out-Null
try {
    $payload = New-Item -ItemType Directory -Path (Join-Path $dir 'lingxi')
    Set-Content (Join-Path $payload.FullName 'lingxi.exe') 'fixture'
    $tsf = New-Item -ItemType Directory -Path (Join-Path $dir 'tsf')
    foreach ($name in 'lingxi_windows_tsf.dll', 'lingxi-tsf-register.exe') {
        Set-Content (Join-Path $tsf.FullName $name) 'fixture'
    }
    $recipe = Join-Path $dir 'lingxi.iss'
    [IO.File]::WriteAllLines($recipe, @('[Setup]', 'AppId=dev.nsh.lingxi.desktop', 'DefaultDirName={autopf}\lingxi', 'PrivilegesRequired=lowest', 'CloseApplications=force', '[Files]', 'Source: "lingxi\*"; DestDir: "{app}"', '[Code]', 'procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);', 'begin', '  if CurUninstallStep <> usUninstall then', '    Exit;', 'end;'))
    $script = Join-Path $PSScriptRoot '..\configure-windows-installer.ps1'
    & $script -RecipePath $recipe -TsfPayload (Join-Path $dir 'tsf')
    $output = Get-Content -LiteralPath $recipe -Raw
    $desktop = Join-Path $dir 'desktop.iss'
    [IO.File]::WriteAllLines($desktop, @('[Setup]', 'AppId=dev.nsh.lingxi.desktop', 'DefaultDirName={autopf}\lingxi', 'PrivilegesRequired=lowest', 'CloseApplications=force', '[Files]', '[Code]'))
    & $script -RecipePath $desktop
    foreach ($text in $output, (Get-Content -LiteralPath $desktop -Raw)) {
        if ([regex]::Matches($text, 'function PrepareToInstall\(').Count -ne 1 -or $text -notmatch 'LingxiClassifyInstall' -or $text -notmatch 'DestName: "lingxi-install-state.ps1"; Flags: dontcopy noencryption') {
            throw 'Both scopes require the same install ownership preflight.'
        }
        if ($text -notmatch '(?s)22: begin.*?does not include the Lingxi system keyboard') {
            throw 'Setup must say when it lacks the keyboard that is already installed.'
        }
    }
    if ($output -notmatch '(?s)function PrepareToInstall\(.*?LingxiPrepareTsf\(.*?procedure CurStepChanged') {
        throw 'TSF payload trust must be checked before installation writes application files.'
    }
    foreach ($name in 'lingxi_windows_tsf.dll', 'lingxi-tsf-register.exe') {
        if (!$output.Contains('DestName: "preflight-' + $name + '"; Flags: dontcopy noencryption')) {
            throw "Missing temporary-only trust check input: $name"
        }
    }
    $dllSources = @($output -split '\r?\n' | Where-Object { $_ -match '^Source: .*\\lingxi_windows_tsf\.dll"; DestDir:' })
    if ($dllSources.Count -ne 1 -or $dllSources[0] -notmatch 'DestDir: "\{code:LingxiTsfDirectory\}"; Flags: uninsneveruninstall') {
        throw 'The mapped DLL must never be overwritten or deleted by the Inno file table.'
    }
    if ($output -notmatch '(?s)function InitializeUninstall\(\).*?LingxiLockMaintenance\(\).*?DirExists\(Recovery\).*?RegKeyExists\(HKLM64, LingxiClsid\)') {
        throw 'TSF uninstall must refuse a pending recovery under the maintenance lock.'
    }
    if ($output -notmatch '(?s)RegWriteStringValue\(HKLM64, LingxiUninstallKey, ''LingxiTsfGeneration''.*?RegQueryStringValue\(HKLM64, LingxiUninstallKey, ''LingxiTsfGeneration''.*?Stored <> LingxiTsfGeneration' -or
        $output -notmatch '(?s)procedure CurStepChanged.*?ssPostInstall.*?LingxiRecordTsfGeneration\(\);.*?activate-tsf.*?else LingxiInstallTsf\(\)' -or
        $output -notmatch '(?s)procedure LingxiRemoveKeyboard.*?not RegKeyExists\(HKLM64, LingxiClsid\).*?not RegKeyExists\(HKLM64, LingxiTip\).*?-Unregistered' -or
        $output -notmatch '(?s)usPostUninstall.*?LingxiUnregisteredCleanup.*?RemoveDir\(ExpandConstant\(''\{app\}\\tsf''\)\).*?if CurUninstallStep <> usUninstall' -or
        $output -notmatch 'HRESULT 0x%.8x') { throw 'Missing TSF generation, cleanup or registration diagnostics.' }
    'PASS installer records and reads generation before registration and dispatches unregistered cleanup'
    foreach ($expected in @('Check: IsAdminInstallMode', 'lingxi-tsf-register.exe', 'InitializeUninstall', 'ExecAsOriginalUser', 'CloseApplications=no', '  LingxiRemoveKeyboard();')) {
        if (!$output.Contains($expected)) { throw "Missing TSF installer guard: $expected" }
    }
} finally { Remove-Item -LiteralPath $dir -Recurse -Force }
