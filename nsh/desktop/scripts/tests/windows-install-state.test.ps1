$ErrorActionPreference = 'Stop'
$state = Join-Path $PSScriptRoot '..\windows-install-state.ps1'
$powershell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
$appId = 'dev.nsh.lingxi.state-test.' + [guid]::NewGuid().ToString('N')
$root = Join-Path ([IO.Path]::GetTempPath()) $appId
$user = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', 'Registry64')
$key = "Software\Microsoft\Windows\CurrentVersion\Uninstall\${appId}_is1"
$clsid = [guid]::NewGuid().ToString('B')
$profile = [guid]::NewGuid().ToString('B')
function Test-State([int]$Expected, [string]$SelectedPath = $root, [string]$Scope = 'user') {
    & $powershell -NoProfile -File $state -Scope $Scope -InstallRoot $SelectedPath -AppId $appId -Clsid $clsid -Profile $profile
    if ($LASTEXITCODE -ne $Expected) { throw "Expected classification $Expected, got $LASTEXITCODE." }
}
try {
    Test-State 10
    New-Item -ItemType Directory -Path $root | Out-Null
    Set-Content -LiteralPath (Join-Path $root 'lingxi.exe') -Value 'fixture'
    Test-State 21
    foreach ($file in 'unins000.exe', 'unins000.dat') { Set-Content -LiteralPath (Join-Path $root $file) -Value 'fixture' }
    $record = $user.CreateSubKey($key)
    try {
        $record.SetValue('InstallLocation', "$root\")
        $record.SetValue('Inno Setup: App Path', $root)
        $record.SetValue('UninstallString', '"' + (Join-Path $root 'unins000.exe') + '"')
        Test-State 11
        Test-State 20 -Scope machine
        Test-State 21 -SelectedPath (Join-Path $root 'other')
        $nested = Join-Path $root 'unsafe'
        New-Item -ItemType Junction -Path $nested -Target $root | Out-Null
        try { Test-State 21 -SelectedPath $nested }
        finally { [IO.Directory]::Delete($nested) }
        $record.SetValue('UninstallString', '"' + (Join-Path $root 'unins000.exe') + '" /silent')
        Test-State 21
    } finally { $record.Dispose() }
} finally {
    $user.DeleteSubKeyTree($key, $false)
    $user.Dispose()
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse }
}
# A registered keyboard belongs to an all-users install, so this needs an elevated interactive session.
$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
if ($elevated -and [Diagnostics.Process]::GetCurrentProcess().SessionId -ne 0) {
    $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    $com = "Software\Classes\CLSID\$clsid"
    $tip = "Software\Microsoft\CTF\TIP\$clsid"
    try {
        New-Item -ItemType Directory -Path $root | Out-Null
        foreach ($file in 'lingxi.exe', 'unins000.exe', 'unins000.dat') { Set-Content -LiteralPath (Join-Path $root $file) -Value 'fixture' }
        $record = $machine.CreateSubKey($key)
        $record.SetValue('InstallLocation', "$root\")
        $record.SetValue('Inno Setup: App Path', $root)
        $record.SetValue('UninstallString', '"' + (Join-Path $root 'unins000.exe') + '"')
        $record.Dispose()
        Test-State 11 -Scope machine
        $machine.CreateSubKey($com).Dispose()
        Test-State 21 -Scope machine
        $machine.CreateSubKey($tip).Dispose()
        Test-State 22 -Scope machine
    } finally {
        foreach ($name in $key, $com, $tip) { $machine.DeleteSubKeyTree($name, $false) }
        $machine.Dispose()
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse }
    }
    Write-Output 'Installer classification passed: a Setup without the keyboard is told apart from unknown ownership.'
} else {
    Write-Warning 'Skipped the installed-keyboard case: it needs an elevated interactive session.'
}
Write-Output 'Installer classification passed: fresh, unknown contents, owned desktop, other scope, wrong path, reparse point, invalid uninstall command.'
# The last classification exits nonzero on purpose; do not let the caller read it as this suite's result.
exit 0
