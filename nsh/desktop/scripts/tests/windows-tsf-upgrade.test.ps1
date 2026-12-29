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
function New-Journal {
    New-Item -ItemType Directory $backup | Out-Null
    [pscustomobject]@{ NewDll = $dll; Binding = @{ Dll = 'previous' }; Uninstall = @(); Files = @(); NewDirectories = @() } |
        Export-Clixml -LiteralPath (Join-Path $backup 'journal.xml')
}
try {
    New-Item -ItemType Directory (Split-Path $dll) -Force | Out-Null
    $source = Get-Content (Join-Path $PSScriptRoot '..\windows-upgrade-files.ps1') -Raw
    # Avoid both the real Program Files directory and any registry writes.
    $source.Replace('Restore-UninstallRecord $saved.Uninstall', '$null = $saved.Uninstall').Replace(
        '$registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, ''Registry64'')',
        '$registry = New-Object IO.MemoryStream') | Set-Content $script
    @'
$env:ProgramFiles = $PSScriptRoot
$env:TEST_MASK = Join-Path $PSScriptRoot 'categories'
function Update-LingxiTsfPointers { }
function Get-LingxiTsfBinding { @{ Dll = $newDll; Icon = Join-Path $root 'lingxi.exe' } }
'@ | Set-Content (Join-Path $fixture 'windows-tsf-paths.ps1')
    'exit 0' | Set-Content (Join-Path $fixture 'windows-tsf-retirement.ps1')
    Add-Type -OutputType ConsoleApplication -OutputAssembly (Join-Path $root 'tsf\lingxi-tsf-register.exe') -TypeDefinition @'
using System; using System.IO;
class TestCategories {
    static int Main(string[] args) {
        string path = Environment.GetEnvironmentVariable("TEST_MASK");
        string mask = File.ReadAllText(path).Trim();
        switch (args[0]) {
            case "snapshot": Console.WriteLine(mask); return 0;
            case "sync": if (args[1] != mask) return 2; File.WriteAllText(path, "7"); return 0;
            case "verify": return mask == "7" ? 0 : 3;
            case "restore": File.WriteAllText(path, args[1]); return 0;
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
    Set-Content $state '1' -Encoding Ascii
    New-Journal
    Invoke-Phase activate-tsf
    Assert-Categories 7
    Invoke-Phase commit
    'PASS keyboard-only upgrade'
    New-Journal
    Invoke-Phase activate-tsf
    Invoke-Phase commit
    Assert-Categories 7
    'PASS repeated upgrade'
    Set-Content $state '3' -Encoding Ascii
    New-Journal
    Invoke-Phase activate-tsf
    Assert-Categories 7
    Set-Content $state '3' -Encoding Ascii
    Invoke-Phase commit 32
    Set-Content $state '7' -Encoding Ascii
    Invoke-Phase restore
    Assert-Categories 3
    'PASS failed readback restores only additions'
} finally { Remove-Item -LiteralPath $fixture -Recurse -Force }
