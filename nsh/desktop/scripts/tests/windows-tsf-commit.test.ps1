# Compile a current-user fixture. Only the profile/account helpers and machine preflight
# are substitutes. The setup callbacks, registry rollback and file transaction run for real.
param([string]$Iscc = "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe")
$ErrorActionPreference = 'Stop'
$id = 'test.tsf.' + [guid]::NewGuid().ToString('N')
$clsid = [guid]::NewGuid().ToString('B')
$profile = [guid]::NewGuid().ToString('B')
$dir = Join-Path ([IO.Path]::GetTempPath()) $id
$root = Join-Path $dir 'lingxi'
$record = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\${id}_is1"
$mock = "HKCU:\Software\$id"
$backup = "$root.lingxi-upgrade-recovery"
$failed = @()
function Clear-Fixture {
    foreach ($path in $record,$mock,$root,$backup) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
    }
}
try {
    New-Item -ItemType Directory $dir | Out-Null
    "Fixture $dir $clsid $profile"
    $tsf = Get-Content "$PSScriptRoot\..\windows-tsf-installer.iss.inc" -Raw
    $tsf = $tsf.Replace('HKLM64','HKCU64').Replace('Software\Classes\CLSID',"Software\$id\com").Replace('Software\Microsoft\CTF\TIP',"Software\$id\tip")
    $tsf = $tsf -replace '(?s)function LingxiAccount\(.*?(?=procedure LingxiRecordTsfGeneration)', @'
function LingxiAccount(Operation: String; OriginalUser: Boolean): Boolean;
begin
  Log('account ' + Operation);
  Result := True;
  if Operation = 'add' then Result := SaveStringToFile(ExpandConstant('{app}\account'), 'added', False);
  if Operation = 'remove' then Result := DeleteFile(ExpandConstant('{app}\account'));
end;
function LingxiProfiles(Args: String): Boolean;
begin
  Log('profiles ' + Args);
  if Args = 'remove' then
    Result := (ExpandConstant('{param:case}') <> 'blocked') and RegDeleteKeyIncludingSubkeys(HKCU64, LingxiTip)
  else Result := RegWriteStringValue(HKCU64, LingxiTip, 'profile', 'registered');
end;

'@
    $upgrade = Get-Content "$PSScriptRoot\..\windows-upgrade.iss.inc" -Raw
    $upgrade = $upgrade -replace '(?s)function PrepareToInstall\(.*?(?=procedure CurStepChanged)', @'
function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  LingxiUpgradeRoot := WizardDirValue;
  LingxiInstallMode := limUpgradeDesktop;
  if not LingxiGenerateTsfDestination() then RaiseException('generation');
  ExtractTemporaryFile('preflight-lingxi_windows_tsf.dll');
  ExtractTemporaryFile('lingxi-upgrade-files.ps1');
  ExtractTemporaryFile('lingxi-install-manifest.json');
  ExtractTemporaryFile('windows-tsf-paths.ps1');
  ExtractTemporaryFile('windows-tsf-delete.ps1');
  if LingxiRunUpgradePhase('begin') <> 0 then RaiseException('begin');
  LingxiUpgradeActive := True;
end;

'@
    $files = Get-Content "$PSScriptRoot\..\windows-upgrade-files.ps1" -Raw
    $files = $files.Replace("'LocalMachine'", "'CurrentUser'").Replace('$env:ProgramFiles', '(Split-Path $InstallRoot)')
    $files = $files.Replace('            commit {', @'
            commit {
                $case = Get-Content (Join-Path (Split-Path $InstallRoot) 'case')
                if ($case -eq 'read') { function Import-Clixml { throw 'injected journal read failure' } }
'@
    ).Replace('[IO.Directory]::Move($backup, $retired)', @'
                if ($case -in 'move','blocked') { throw 'injected move failure' }
                [IO.Directory]::Move($backup, $retired)
                if ($case -eq 'moved') { throw 'injected failure after move' }
'@
    )
    Set-Content "$dir\lingxi-upgrade-files.ps1" $files
    Copy-Item "$PSScriptRoot\..\windows-tsf-paths.ps1","$PSScriptRoot\..\windows-tsf-delete.ps1" $dir
    Set-Content "$dir\payload" 'new'
    $hash = (Get-FileHash "$dir\payload").Hash
    @(@{Path='lingxi.exe';Hash=$hash},@{Path='tsf\lingxi_windows_tsf.dll';Hash=$hash}) | ConvertTo-Json | Set-Content "$dir\lingxi-install-manifest.json"
    @"
#define LingxiWithTsf
#define LingxiAppId "$id"
#define LingxiClsidId "$clsid"
#define LingxiProfileId "$profile"
#define LingxiAdminDirectory "lingxi"
[Setup]
AppId=$id
AppName=$id
AppVersion=1
DefaultDirName=$root
UsePreviousAppDir=no
PrivilegesRequired=lowest
Uninstallable=no
CloseApplications=no
OutputDir=.
OutputBaseFilename=fixture
[Files]
Source: "payload"; DestName: "preflight-lingxi_windows_tsf.dll"; Flags: dontcopy
Source: "*.ps1"; Flags: dontcopy
Source: "lingxi-install-manifest.json"; Flags: dontcopy
Source: "payload"; DestDir: "{app}"; DestName: "lingxi.exe"; Flags: ignoreversion
Source: "payload"; DestDir: "{code:LingxiTsfDirectory}"; DestName: "lingxi_windows_tsf.dll"; Flags: uninsneveruninstall
[Code]
$($tsf.Replace('IsAdminInstallMode','True'))
$($upgrade.Replace('IsAdminInstallMode','True'))
"@ | Set-Content "$dir\fixture.iss" -Encoding UTF8
    & $Iscc /Q "$dir\fixture.iss"
    if ($LASTEXITCODE) { throw 'Fixture compilation failed' }
    foreach ($case in 'read','move','blocked','moved') {
        Clear-Fixture
        New-Item -ItemType Directory $root | Out-Null
        New-Item $record | Out-Null
        Set-ItemProperty $record InstallLocation $root
        Set-Content "$root\lingxi.exe" 'old'
        Set-Content "$dir\case" $case
        $log = "$dir\$case.log"
        $process = Start-Process "$dir\fixture.exe" -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CASE=$case /LOG=`"$log`"" -Wait -PassThru
        $text = Get-Content $log -Raw
        $com = Test-Path "$mock\com\$clsid"
        $tip = Test-Path "$mock\tip\$clsid"
        $account = Test-Path "$root\account"
        $dll = @(Get-ChildItem $root -Filter '*.dll' -Recurse).Count
        $recovery = Test-Path $backup
        $generation = (Get-Item $record).GetValue('LingxiTsfGeneration')
        $new = (Get-Content "$root\lingxi.exe") -eq 'new'
        "$case exit=$($process.ExitCode) com=$com tip=$tip account=$account dll=$dll new=$new recovery=$recovery generation=$generation"
        $text -split '\r?\n' | Where-Object { $_ -match 'upgrade phase|injected|account |profiles |previous DLL|committed|[Ee]xception' }
        try {
            if ($text -notmatch 'account add' -or $text -notmatch 'injected') { throw 'Failure injection not reached' }
            if (!$dll -and ($com -or $tip -or $account)) { throw 'Registration survived DLL removal' }
            if ($case -in 'move','blocked') {
                if (!$process.ExitCode -or $text -notmatch '(?s)account remove.*profiles remove') { throw 'Rollback missing or out of order' }
            } elseif ($process.ExitCode -or $text -match 'upgrade phase restore|account remove') { throw 'Committed install reported failure or rolled back' }
            if ($case -eq 'move') {
                if ($com -or $tip -or $account -or $dll -or $new -or $recovery -or $generation -or $text -notmatch 'upgrade phase restore: 0') { throw 'Incomplete restore' }
            } elseif (!$com -or !$tip -or !$dll -or !$new -or !$generation -or
                $account -ne ($case -ne 'blocked') -or $recovery -ne ($case -eq 'blocked') -or
                !(Test-Path "$root\tsf\versions\$generation\lingxi_windows_tsf.dll")) { throw 'New installation state inconsistent' }
            if ([regex]::Matches($text, 'Keeping previous DLL: no recorded generation').Count -ne 1) { throw 'Missing or repeated reason for retaining previous DLL' }
            "PASS desktop upgrade commit $case"
        } catch { "FAIL $case $_"; $failed += $case }
    }
    if ($failed.Count) { throw "Failed commit cases: $failed" }
} finally {
    Clear-Fixture
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    foreach ($path in $record,$mock,$dir) { if (Test-Path $path) { throw "Fixture left behind: $path" } }
    'Fixture cleanup verified'
}
