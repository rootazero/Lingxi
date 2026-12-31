# Run the real upgrade phases against a synthetic journal and an isolated category helper.
$ErrorActionPreference = 'Stop'
$fixture = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$root = Join-Path $fixture 'lingxi'
$backup = "$root.lingxi-upgrade-recovery"
$script = Join-Path $fixture 'windows-upgrade-files.ps1'
$generation = [guid]::NewGuid().ToString('N')
$dll = Join-Path $root "tsf\versions\$generation\lingxi_windows_tsf.dll"
$manifest = Join-Path $fixture 'manifest.json'
$state = Join-Path $fixture 'categories'
function Invoke-Phase($Phase, $Expected = 0) {
    & "$PSHOME\powershell.exe" -NoProfile -File $script -Operation $Phase -Scope machine -InstallRoot $root `
        -AppId 'test.tsf' -Manifest $manifest -WithTsf -ExistingTsf -TsfGeneration $generation
    if ($LASTEXITCODE -ne $Expected) { throw "$Phase returned $LASTEXITCODE, expected $Expected" }
}
function Assert-Categories($Expected) {
    if ((Get-Content $state) -ne "$Expected") { throw "Expected category mask $Expected, got $(Get-Content $state)" }
}
$journal = Join-Path $backup 'journal.xml'
$pointers = Join-Path $fixture 'pointers'
$payload = Join-Path $root 'new-file'
function Assert-Blocked($Phase, $Mask, $ExpectedEntries = 1) {
    $before = (Get-FileHash $journal).Hash
    $writes = (Get-FileHash $pointers).Hash
    Invoke-Phase $Phase 32
    if ((Get-FileHash $pointers).Hash -ne $writes) { throw 'Pointers were updated' }
    if ((Get-Content $payload) -ne 'new') { throw 'Payload was restored' }
    if ((Get-FileHash $journal).Hash -ne $before -or @(Get-ChildItem $backup -Force).Count -ne $ExpectedEntries) { throw 'Recovery directory changed' }
    Assert-Categories $Mask
}
function New-Journal($Mask, $Fault = '') {
    $env:TEST_FAULT = $Fault
    Set-Content $state $Mask -Encoding Ascii
    Set-Content $pointers 'initial'
    Set-Content $payload 'new'
    New-Item -ItemType Directory $backup | Out-Null
    [pscustomobject]@{ Categories = @{ Stage = 'idle' }; NewDll = $dll; Binding = @{ Dll = 'previous' }; Uninstall = @(); Files = @(@{ Path = 'new-file'; Hash = $null }); NewDirectories = @() } |
        Export-Clixml -LiteralPath $journal -Depth 6
}
try {
    New-Item -ItemType Directory (Split-Path $dll) -Force | Out-Null
    $source = Get-Content (Join-Path $PSScriptRoot '..\windows-upgrade-files.ps1') -Raw
    # Avoid both the real Program Files directory and any registry writes.
    $source = $source.Replace('[IO.File]::Replace($temporary, $journal, [NullString]::Value)', @'
if ($env:TEST_FAULT -eq 'idle-write' -and $Saved.Categories.Stage -eq 'idle') { throw 'idle-write' }
[IO.File]::Replace($temporary, $journal, [NullString]::Value)
'@
    )
    $source.Replace('Restore-UninstallRecord $saved.Uninstall', 'if ($env:TEST_FAULT -eq "files") { throw "files" }').Replace(
        '$registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, ''Registry64'')',
        '$registry = New-Object IO.MemoryStream') | Set-Content $script
    @'
$env:ProgramFiles = $PSScriptRoot
$env:TEST_MASK = Join-Path $PSScriptRoot 'categories'
function Update-LingxiTsfPointers {
    param($Registry, $Root, $NewDll, $Prior, [switch]$Restore)
    Add-Content (Join-Path $PSScriptRoot 'pointers') $Restore.IsPresent
    if (-not $Restore -and $env:TEST_FAULT -eq 'pointer') { throw 'pointer' }
}
function Get-LingxiTsfBinding { @{ Dll = $newDll; Icon = Join-Path $root 'lingxi.exe' } }
'@ | Set-Content (Join-Path $fixture 'windows-tsf-paths.ps1')
    'exit 0' | Set-Content (Join-Path $fixture 'windows-tsf-retirement.ps1')
    Add-Type -OutputType ConsoleApplication -OutputAssembly (Join-Path $root 'tsf\lingxi-tsf-register.exe') -TypeDefinition @'
using System; using System.IO;
class TestCategories {
    static int Main(string[] args) {
        string path = Environment.GetEnvironmentVariable("TEST_MASK");
        int mask = int.Parse(File.ReadAllText(path));
        string fault = Environment.GetEnvironmentVariable("TEST_FAULT");
        switch (args[0]) {
            case "snapshot":
                Console.WriteLine(mask);
                if (fault == "race") File.WriteAllText(path, (mask | 2).ToString());
                return 0;
            case "sync":
                if (int.Parse(args[1]) != mask || fault == "before") { Console.WriteLine("clean"); return 2; }
                if (fault == "interrupted") return 9;
                int added = 7 & ~mask;
                File.WriteAllText(path, (mask | added).ToString());
                if (fault == "crash") return 9;
                if (fault == "rollback") { Console.WriteLine("blocked"); return 2; }
                Console.WriteLine(added);
                return 0;
            case "verify": return mask == 7 && fault != "verify" ? 0 : 3;
            case "restore":
                int removing = int.Parse(args[1]);
                File.WriteAllText(path, (mask & ~removing).ToString());
                return fault == "restore-read" || (int.Parse(File.ReadAllText(path)) & removing) != 0 ? 3 : 0;
            case "external-add": File.WriteAllText(path, (mask | int.Parse(args[1])).ToString()); return 0;
            default: return 4;
        }
    }
}
'@
    Set-Content (Join-Path $root 'lingxi.exe') 'desktop'
    Set-Content $dll 'tsf'
    @('lingxi.exe','tsf\lingxi-tsf-register.exe','tsf\lingxi_windows_tsf.dll') | ForEach-Object {
        $path = if ($_ -like '*.dll') { $dll } else { Join-Path $root $_ }
        @{ Path = $_; Hash = (Get-FileHash $path).Hash }
    } | ConvertTo-Json | Set-Content $manifest
    # Fail before activation, while the new helper is absent or only partly copied.
    $relative = 'tsf\lingxi-tsf-register.exe'
    $helper = Join-Path $root $relative
    $incoming = Join-Path $fixture 'incoming.exe'
    Move-Item $helper $incoming
    New-Journal 1
    $saved = Import-Clixml $journal
    $saved.Files += @{ Path = $relative; Hash = $null }
    $saved | Export-Clixml $journal -Depth 6
    Invoke-Phase restore
    Assert-Categories 1
    if ((Test-Path $helper) -or (Test-Path $payload) -or (Test-Path $backup) -or
        (Get-Content $pointers -Last 1) -ne 'True') { throw 'Incomplete recovery without a helper' }
    'PASS idle recovery needs no helper when neither version has been copied'

    foreach ($corrupt in @($false, $true)) {
        New-Journal 1
        $copy = Join-Path $backup "files\$relative"
        New-Item -ItemType Directory (Split-Path $copy) -Force | Out-Null
        Set-Content $copy 'previous helper'
        $hash = (Get-FileHash $copy).Hash
        $saved = Import-Clixml $journal
        $saved.Files += @{ Path = $relative; Hash = $hash }
        $saved | Export-Clixml $journal -Depth 6
        Set-Content $helper 'partial'
        if ($corrupt) {
            Set-Content $copy 'corrupt'
            Assert-Blocked restore 1 -ExpectedEntries 2
            if ((Get-Content $helper) -ne 'partial' -or (Get-Content $copy) -ne 'corrupt') { throw 'Helper files changed' }
            Remove-Item $backup -Recurse -Force
            'PASS damaged recovery copy blocks restore before pointer changes'
        } else {
            Invoke-Phase restore
            Assert-Categories 1
            if ((Get-FileHash $helper).Hash -ne $hash -or (Test-Path $payload) -or (Test-Path $backup) -or
                (Get-Content $pointers -Last 1) -ne 'True') { throw 'Incomplete recovery of previous helper' }
            'PASS idle recovery replaces a partial helper with the previous helper'
        }
    }
    Move-Item $incoming $helper -Force

    New-Journal 1 race
    Invoke-Phase activate-tsf 32
    Invoke-Phase restore
    Assert-Categories 3
    'PASS snapshot race preserves foreign category'
    New-Journal 1 before
    Invoke-Phase activate-tsf 32
    if ((Import-Clixml $journal).Categories.Stage -ne 'idle') { throw 'Unwritten sync not reset' }
    Invoke-Phase restore
    Assert-Categories 1
    'PASS failure before writes'
    New-Journal 1
    Invoke-Phase activate-tsf
    Assert-Categories 7
    Invoke-Phase commit
    'PASS keyboard-only upgrade'
    New-Journal 7
    Invoke-Phase activate-tsf
    Invoke-Phase commit
    Assert-Categories 7
    'PASS repeated upgrade'
    New-Journal 3 verify
    Invoke-Phase activate-tsf
    Assert-Categories 7
    Invoke-Phase commit 32
    Invoke-Phase restore
    Assert-Categories 3
    'PASS failed readback restores only additions'
    New-Journal 1 pointer
    Invoke-Phase activate-tsf 32
    Assert-Categories 7
    if ((Import-Clixml $journal).Categories.Added -ne '6') { throw 'Wrong added mask' }
    $env:TEST_FAULT = 'files'
    Invoke-Phase restore 32
    Assert-Categories 1
    $env:TEST_MASK = $state
    & (Join-Path $root 'tsf\lingxi-tsf-register.exe') external-add 4
    $env:TEST_FAULT = ''
    Invoke-Phase restore
    Assert-Categories 5
    'PASS pointer failure and repeated restore preserve later additions'
    New-Journal 1 interrupted
    Invoke-Phase activate-tsf 32
    Invoke-Phase restore
    Assert-Categories 1
    'PASS interrupted sync with unchanged mask'
    foreach ($fault in 'crash','rollback') {
        New-Journal 1 $fault
        Invoke-Phase activate-tsf 32
        Invoke-Phase restore 32
        if (-not (Test-Path $journal)) { throw 'Recovery journal lost' }
        Assert-Categories 7
        Remove-Item $backup -Recurse -Force
        "PASS $fault blocks recovery"
    }
    New-Journal 1
    Invoke-Phase activate-tsf
    $saved = Import-Clixml $journal
    $saved.Categories.Added = '7'
    $saved | Export-Clixml $journal
    Invoke-Phase restore 32
    Assert-Categories 7
    if (-not (Test-Path $journal)) { throw 'Invalid ownership must block recovery' }
    Remove-Item $backup -Recurse -Force
    'PASS conflicting additions block recovery'
    foreach ($fault in 'restore-read','idle-write','idle-write-retry') {
        New-Journal 1
        Invoke-Phase activate-tsf
        $env:TEST_FAULT = if ($fault -eq 'idle-write-retry') { 'idle-write' } else { $fault }
        Invoke-Phase restore 32
        Assert-Categories 1
        $env:TEST_FAULT = ''
        if ($fault -eq 'idle-write-retry') {
            Invoke-Phase restore
            Assert-Categories 1
            if ((Test-Path $payload) -or (Test-Path $backup)) { throw 'File recovery incomplete' }
        } else {
            & (Join-Path $root 'tsf\lingxi-tsf-register.exe') external-add 4
            Assert-Blocked restore 5
            if ((Import-Clixml $journal).Categories.Stage -ne 'restoring') { throw 'Lost restore state' }
            Remove-Item $backup -Recurse -Force
        }
        "PASS $fault retry checks ownership before recovery"
    }
    New-Journal 1
    $saved = Import-Clixml $journal
    $saved.PSObject.Properties.Remove('Categories')
    $saved | Export-Clixml $journal
    Assert-Blocked restore 1
    Remove-Item $backup -Recurse -Force
    'PASS incomplete journal blocks recovery'
    foreach ($invalid in @(
        @{ Stage = 'idle'; Added = '6' },
        @{ Stage = 'idle'; Previous = $null },
        @{ Stage = 'syncing'; Previous = '7'; Added = '0' },
        @{ Stage = 'syncing'; Previous = '1' },
        @{ Stage = 'synced'; Previous = '1' },
        @{ Stage = 'restoring'; Previous = '1'; Added = '4' },
        @{ Stage = 'blocked' },
        @{ Stage = 'unknown' }
    )) {
        New-Journal 7
        $saved = Import-Clixml $journal
        $saved.Categories = $invalid
        $saved | Export-Clixml $journal -Depth 6
        Assert-Blocked restore 7
        Remove-Item $backup -Recurse -Force
        "PASS unsafe $($invalid.Stage) recovery preserves pointers, payload and journal"
    }
    New-Journal 1
    $saved = Import-Clixml $journal
    $saved.Categories.Added = '6'
    $saved | Export-Clixml $journal -Depth 6
    Assert-Blocked activate-tsf 1
    Remove-Item $backup -Recurse -Force
    'PASS activation rejects conflicting idle state'
    New-Journal 1
    Invoke-Phase activate-tsf
    $saved = Import-Clixml $journal
    $saved.Categories.Added = '7'
    $saved | Export-Clixml $journal -Depth 6
    Assert-Blocked commit 7
    Remove-Item $backup -Recurse -Force
    'PASS commit rejects conflicting synced state'
    New-Journal 1
    Invoke-Phase activate-tsf
    $entries = Get-Content $manifest -Raw | ConvertFrom-Json
    ($entries | Where-Object Path -eq 'tsf\lingxi-tsf-register.exe').Hash = '0' * 64
    $entries | ConvertTo-Json | Set-Content $manifest
    Assert-Blocked restore 7
    'PASS invalid helper blocks recovery before pointer or journal changes'
} finally { Remove-Item -LiteralPath $fixture -Recurse -Force }
