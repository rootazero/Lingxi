# Exercise Inno's real uninstall callback with a status-only retirement script.
param([string]$Iscc = "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe")
$ErrorActionPreference = 'Stop'
$id = 'test.tsf.' + [guid]::NewGuid().ToString('N')
$clsid = [guid]::NewGuid().ToString('B')
$profile = [guid]::NewGuid().ToString('B')
$dir = Join-Path ([IO.Path]::GetTempPath()) $id
$root = Join-Path $dir 'desktop'
$record = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\${id}_is1"
try {
    New-Item -ItemType Directory $dir | Out-Null
    "Fixture $dir $clsid $profile"
    $tsf = Get-Content "$PSScriptRoot\..\windows-tsf-installer.iss.inc" -Raw
    $tsf = $tsf.Replace('HKLM64','HKCU64').Replace('IsAdminInstallMode','True')
    Set-Content "$dir\payload" 'inert'
    @'
param($Operation,$InstallRoot,$AppId,$Clsid,$Profile,[switch]$Uninstall,[switch]$Unregistered)
if (!$Uninstall -or !$Unregistered -or $Operation -ne 'retire') { exit 99 }
exit [int](Get-Content (Join-Path $InstallRoot 'code'))
'@ | Set-Content "$dir\windows-tsf-retirement.ps1"
    @"
#define LingxiAppId "$id"
#define LingxiClsidId "$clsid"
#define LingxiProfileId "$profile"
#define LingxiAdminDirectory "desktop"
[Setup]
AppId=$id
AppName=$id
AppVersion=1
DefaultDirName=$root
UsePreviousAppDir=no
PrivilegesRequired=lowest
CloseApplications=no
OutputDir=.
OutputBaseFilename=fixture
[Files]
Source: "payload"; DestDir: "{app}"
Source: "windows-tsf-retirement.ps1"; DestDir: "{app}\tsf"
[Code]
$tsf
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep <> usUninstall then Exit;
  LingxiRemoveKeyboard();
  if LingxiUnregisteredCleanup then Log('cleanup allowed') else Log('cleanup skipped');
end;
"@ | Set-Content "$dir\fixture.iss" -Encoding UTF8
    & $Iscc /Q "$dir\fixture.iss"
    if ($LASTEXITCODE) { throw 'Fixture compilation failed' }
    $silent = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
    foreach ($code in 0,1,34) {
        $install = Start-Process "$dir\fixture.exe" -ArgumentList $silent -Wait -PassThru
        if ($install.ExitCode -or !(Test-Path "$root\payload") -or !(Test-Path $record)) { throw 'Fixture installation failed' }
        Set-Content "$root\code" $code
        $log = "$dir\$code.log"
        $uninstall = Start-Process "$root\unins000.exe" -ArgumentList "$silent /LOG=`"$log`"" -Wait -PassThru
        $text = Get-Content $log -Raw
        $payload = Test-Path "$root\payload"
        $installed = Test-Path $record
        "retirement=$code exit=$($uninstall.ExitCode) payload=$payload record=$installed"
        $text -split '\r?\n' | Where-Object { $_ -match 'cleanup|retained|21\b|exit code' }
        if ($code -eq 1) {
            if (!$uninstall.ExitCode -or !$payload -or !$installed -or $text -notmatch 'Uninstall was stopped') { throw 'Uninstall did not stop' }
            Remove-Item $record -Recurse -Force
        } elseif ($uninstall.ExitCode -or $payload -or $installed -or
            ($code -eq 0 -and $text -notmatch 'cleanup allowed') -or
            ($code -eq 34 -and $text -notmatch 'cleanup skipped')) { throw "Unexpected cleanup for $code" }
        "PASS Inno unregistered retirement status $code"
        Remove-Item $root -Recurse -Force
    }
} finally {
    if (Test-Path $record) { Remove-Item $record -Recurse -Force }
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    if ((Test-Path $record) -or (Test-Path $dir)) { throw 'Fixture cleanup failed' }
    'Fixture cleanup verified'
}
