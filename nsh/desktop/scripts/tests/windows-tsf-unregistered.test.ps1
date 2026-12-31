# Run the machine lifecycle against temporary files and a unique HKCU uninstall record.
$ErrorActionPreference = 'Stop'
$id = 'test.tsf.' + [guid]::NewGuid().ToString('N')
$clsid = [guid]::NewGuid().ToString('B')
$profile = [guid]::NewGuid().ToString('B')
$fixture = Join-Path ([IO.Path]::GetTempPath()) $id
$root = Join-Path $fixture 'lingxi'
$generation = [guid]::NewGuid().ToString('N')
$next = [guid]::NewGuid().ToString('N')
$dll = Join-Path $root "tsf\versions\$generation\lingxi_windows_tsf.dll"
$record = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\${id}_is1"
$com = "HKCU:\Software\Classes\CLSID\$clsid"
$tip = "HKCU:\Software\Microsoft\CTF\TIP\$clsid"
$manifest = Join-Path $fixture 'manifest.json'
$scheduled = Join-Path $fixture 'scheduled'
$programFiles = $env:ProgramFiles
$createdParents = @()
function Assert-State($Expected) {
    & "$fixture\windows-install-state.ps1" -Scope machine -WithTsf -InstallRoot $root -AppId $id -Clsid $clsid -Profile $profile
    if ($LASTEXITCODE -ne $Expected) { throw "Expected state $Expected, got $LASTEXITCODE" }
}
function Invoke-Upgrade($Phase) {
    & "$fixture\windows-upgrade-files.ps1" -Scope machine -WithTsf -InstallRoot $root -AppId $id -Clsid $clsid -Profile $profile `
        -Manifest $manifest -TsfGeneration $next -Operation $Phase
    if ($LASTEXITCODE) { throw "$Phase failed ($LASTEXITCODE)" }
}
function Invoke-Retirement($Expected) {
    & "$fixture\windows-tsf-retirement.ps1" -Operation retire -Uninstall -Unregistered -InstallRoot $root -AppId $id -Clsid $clsid -Profile $profile
    if ($LASTEXITCODE -ne $Expected) { throw "Expected retirement status $Expected, got $LASTEXITCODE" }
}
function Assert-Retained($Reason, $Expected = 34) {
    Invoke-Retirement $Expected
    if (!(Test-Path $dll) -or (Test-Path $scheduled)) { throw "Unsafe deletion or retirement for $Reason" }
    "PASS no unregistered cleanup for $Reason"
}
try {
    New-Item -ItemType Directory -Path (Split-Path $dll) -Force | Out-Null
    "Fixture $fixture $clsid $profile"
    $env:ProgramFiles = $fixture
    # The machine hive always has these parents. A user hive may not.
    foreach ($parent in (Split-Path $com), (Split-Path $tip)) {
        if (!(Test-Path $parent)) { New-Item $parent -Force | Out-Null; $createdParents += $parent }
    }
    foreach ($name in 'windows-install-state','windows-upgrade-files','windows-tsf-retirement','windows-tsf-paths','windows-tsf-delete') {
        $source = Get-Content "$PSScriptRoot\..\$name.ps1" -Raw
        $source = $source.Replace("'LocalMachine'", "'CurrentUser'")
        if ($name -eq 'windows-install-state') {
            $source = $source.Replace('Assert-InteractiveAccount $sid','').Replace('$user.OpenSubKey($uninstallKey)', '$null')
        }
        if ($name -eq 'windows-tsf-paths') {
            $source = $source.Replace('$key = $Registry.OpenSubKey($path)', @'
        if (Test-Path (Join-Path $PSScriptRoot 'unreadable')) { throw 'Injected registration read failure' }
        $key = if (Test-Path (Join-Path $PSScriptRoot 'unopened')) { $null } else { $Registry.OpenSubKey($path) }
'@
            )
            if (!$source.Contains("'unopened'")) { throw 'Cannot isolate registration reads' }
        }
        if ($name -eq 'windows-tsf-delete') {
            $source = $source.Replace('[LingxiRetiredFile]::Remove($Path)', @'
    if (Test-Path (Join-Path $PSScriptRoot 'fail-delete')) { throw 'Injected deletion failure' }
    [LingxiRetiredFile]::Remove($Path)
'@
            )
        }
        if ($name -eq 'windows-tsf-retirement') {
            # Stop at the existing delayed retirement boundary. Never create a system task.
            $source = $source.Replace('            if (-not [IO.Directory]::Exists($store)) {', @'
            if (Test-Path (Join-Path $PSScriptRoot 'fail-task')) { throw 'Injected scheduling failure' }
            Set-Content (Join-Path $PSScriptRoot 'scheduled') $Dll
            exit 0
            if (-not [IO.Directory]::Exists($store)) {
'@
            )
            if (!$source.Contains('Injected scheduling failure')) { throw 'Cannot isolate task scheduling' }
        }
        Set-Content "$fixture\$name.ps1" $source
    }
    @'
function Assert-LingxiMachinePath($Path) {
    Assert-LingxiNoReparse $Path
    if ((Test-Path (Join-Path $PSScriptRoot 'unsafe-root')) -and $Path -eq (Join-Path $PSScriptRoot 'lingxi')) { throw 'Unsafe root ACL' }
    if ((Test-Path (Join-Path $PSScriptRoot 'unsafe')) -and $Path -like '*.dll') { throw 'Unsafe fixture ACL' }
}
'@ | Add-Content "$fixture\windows-tsf-paths.ps1"
    foreach ($file in 'lingxi.exe','unins000.exe','unins000.dat') { Set-Content (Join-Path $root $file) 'fixture' }
    Set-Content $dll 'inert DLL fixture'
    New-Item $record | Out-Null
    Set-ItemProperty $record InstallLocation "$root\"
    Set-ItemProperty $record 'Inno Setup: App Path' $root
    Set-ItemProperty $record UninstallString ('"' + (Join-Path $root 'unins000.exe') + '"')
    $hash = (Get-FileHash "$root\lingxi.exe").Hash
    @(@{Path='lingxi.exe'; Hash=$hash}, @{Path='tsf\lingxi_windows_tsf.dll'; Hash=$hash}) | ConvertTo-Json | Set-Content $manifest
    Assert-State 11
    'PASS valid machine record without COM or TIP selects desktop upgrade with TSF payload'
    foreach ($previous in $null,$generation) {
        if ($previous) { Set-ItemProperty $record LingxiTsfGeneration $previous }
        Invoke-Upgrade begin
        Set-ItemProperty $record LingxiTsfGeneration $next
        Invoke-Upgrade restore
        if ((Get-Item $record).GetValue('LingxiTsfGeneration') -cne $previous) { throw 'Wrong restored generation' }
        "PASS upgrade rollback restores original generation [$previous]"
    }
    Invoke-Upgrade begin
    Set-ItemProperty $record LingxiTsfGeneration $next
    Invoke-Upgrade commit
    if (!(Test-Path $scheduled) -or (Get-Content $scheduled) -cne $dll) { throw 'Previous unregistered DLL not retired after commit' }
    Remove-Item $scheduled
    'PASS successful replacement retires only the previous recorded generation'
    Set-ItemProperty $record LingxiTsfGeneration $generation
    Invoke-Upgrade begin
    Set-ItemProperty $record LingxiTsfGeneration $next
    Set-Content "$fixture\unsafe" 'deny'
    Invoke-Upgrade commit
    Remove-Item "$fixture\unsafe"
    if (!(Test-Path $dll) -or (Test-Path $scheduled)) { throw 'Failed retirement changed previous generation' }
    'PASS previous DLL retirement failure preserves file and allows commit'
    Set-ItemProperty $record LingxiTsfGeneration $generation
    Invoke-Upgrade begin
    Set-ItemProperty $record LingxiTsfGeneration $next
    $journal = "$root.lingxi-upgrade-recovery\journal.xml"
    $saved = Import-Clixml $journal
    $saved.PreviousGeneration = [guid]::NewGuid().ToString('N')
    $unowned = Join-Path $root "tsf\versions\$($saved.PreviousGeneration)\lingxi_windows_tsf.dll"
    New-Item -ItemType Directory (Split-Path $unowned) | Out-Null
    Set-Content $unowned 'not owned'
    $saved | Export-Clixml $journal -Depth 6
    Invoke-Upgrade commit
    if ((Test-Path $scheduled) -or !(Test-Path $unowned)) { throw 'Uninstall record mismatch allowed retirement' }
    Remove-Item $unowned
    [IO.Directory]::Delete((Split-Path $unowned))
    'PASS inconsistent journal cannot authorize an unrelated DLL'
    Remove-ItemProperty $record LingxiTsfGeneration
    Set-Content "$fixture\unreadable" 'deny'
    Assert-Retained 'unreadable registration with no generation' 1
    Remove-Item "$fixture\unreadable"
    # OpenSubKey also returns null for read errors that it does not throw.
    Set-Content "$fixture\unopened" 'deny'
    Assert-Retained 'registration that cannot be opened with no generation' 1
    Remove-Item "$fixture\unopened"
    Assert-Retained 'missing generation'
    New-ItemProperty $record LingxiTsfGeneration -PropertyType DWord -Value 123 | Out-Null
    Assert-Retained 'wrong generation type'
    Remove-ItemProperty $record LingxiTsfGeneration
    Set-ItemProperty $record LingxiTsfGeneration ('A' + $generation.Substring(1))
    Assert-Retained 'invalid generation'
    Set-ItemProperty $record LingxiTsfGeneration $generation
    Set-ItemProperty $record InstallLocation $fixture
    Assert-Retained 'wrong installation root'
    Set-ItemProperty $record InstallLocation $root
    Set-ItemProperty $record UninstallString '"unins000.exe"'
    Assert-Retained 'wrong uninstaller'
    Set-ItemProperty $record UninstallString ('"' + (Join-Path $root 'unins000.exe') + '"')
    foreach ($key in $com,$tip) {
        New-Item $key -Force | Out-Null
        try { Assert-Retained "partial binding $key" 1 } finally { Remove-Item $key }
    }
    & "$fixture\windows-tsf-retirement.ps1" -Operation retire -Uninstall -Unregistered -InstallRoot $root -AppId $id -Clsid $clsid -Profile $profile -Dll $dll
    if ($LASTEXITCODE -ne 1 -or !(Test-Path $dll) -or (Test-Path $scheduled)) { throw 'Unexpected DLL argument accepted' }
    'PASS unregistered cleanup rejects explicit DLL argument'
    Set-Content "$fixture\unsafe-root" 'deny'
    Assert-Retained 'unsafe root ACL'
    Remove-Item "$fixture\unsafe-root"
    Set-Content "$fixture\unsafe" 'deny'
    Assert-Retained 'unsafe ACL'
    Remove-Item "$fixture\unsafe"
    $directory = Split-Path $dll
    Move-Item $directory "$fixture\other"
    New-Item -ItemType Junction -Path $directory -Target "$fixture\other" | Out-Null
    try { Assert-Retained 'junction' } finally { [IO.Directory]::Delete($directory); Move-Item "$fixture\other" $directory }
    Set-Content "$fixture\fail-delete" 'failure'
    Assert-Retained 'failed DLL deletion' 1
    Remove-Item "$fixture\fail-delete"
    $handle = [IO.File]::Open($dll,'Open','Read','Read')
    try {
        Set-Content "$fixture\fail-task" 'failure'
        Assert-Retained 'failed deferred retirement' 1
        Remove-Item "$fixture\fail-task"
        Invoke-Retirement 0
    } finally { $handle.Dispose() }
    if (!(Test-Path $dll) -or (Get-Content $scheduled) -cne $dll) { throw 'Locked DLL not deferred' }
    Remove-Item $scheduled
    'PASS locked DLL reaches delayed retirement'
    Set-Content "$directory\other" 'preserve'
    Invoke-Retirement 0
    if ((Test-Path $dll) -or !(Test-Path "$directory\other")) { throw 'Unexpected cleanup of nonempty directory' }
    'PASS unrelated content survives cleanup'
    Remove-Item "$directory\other"
    Set-Content $dll 'fixture'
    Set-Content "$root\tsf\windows-tsf-retirement.ps1" 'installed script fixture'
    Invoke-Retirement 0
    if ((Test-Path "$root\tsf\versions") -or !(Test-Path "$root\tsf\windows-tsf-retirement.ps1")) { throw 'Incorrect pre-uninstall directory cleanup' }
    # Simulate Inno removing its scripts, followed by usPostUninstall's non-recursive RemoveDir.
    Remove-Item "$root\tsf\windows-tsf-retirement.ps1"
    [IO.Directory]::Delete("$root\tsf")
    Remove-Item $record
    foreach ($file in 'lingxi.exe','unins000.exe','unins000.dat') { Remove-Item (Join-Path $root $file) }
    Assert-State 10
    'PASS unregistered uninstall leaves no version tree to block a fresh install'
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    Set-Content $dll 'legacy unowned fixture'
    Assert-Retained 'missing uninstall record'
    Assert-State 21
    'PASS orphan version tree still blocks a fresh install'
} finally {
    $env:ProgramFiles = $programFiles
    foreach ($item in $record,$com,$tip,$fixture) {
        if (Test-Path $item) { Remove-Item $item -Recurse -Force }
        if (Test-Path $item) { throw "Fixture left behind: $item" }
    }
    foreach ($parent in $createdParents) { if (!(Get-ChildItem $parent)) { Remove-Item $parent } }
    'Fixture cleanup verified'
}
