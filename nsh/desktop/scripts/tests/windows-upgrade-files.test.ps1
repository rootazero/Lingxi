$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\windows-upgrade-files.ps1'
$hostExe = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
$id = 'dev.nsh.lingxi.upgrade-test.' + [guid]::NewGuid().ToString('N')
$fixture = Join-Path ([IO.Path]::GetTempPath()) $id
$root = Join-Path $fixture 'lingxi'
$backup = "$root.lingxi-upgrade-recovery"
$manifest = Join-Path $fixture 'manifest.json'
$uninstall = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\${id}_is1"
function Invoke-Phase([string]$Operation, [int]$Expected) {
    & $hostExe -NoProfile -File $script -Operation $Operation -Scope user -InstallRoot $root -AppId $id -Manifest $manifest
    if ($LASTEXITCODE -ne $Expected) { throw "$Operation`: expected $Expected, got $LASTEXITCODE" }
}
$started = @()
function Start-Fake([string]$Path, [string[]]$Arguments) {
    $process = Start-Process $Path -ArgumentList $Arguments -PassThru
    $script:started += $process
    $null = $process.Handle  # Keeps the exit state readable.
    if (-not $process.WaitForInputIdle(60000)) { throw 'The test app did not start.' }
    $process
}
try {
    New-Item -ItemType Directory -Path (Join-Path $root 'nsh') -Force | Out-Null
    Set-Content (Join-Path $fixture 'config.json') 'external sentinel'
    Set-Content (Join-Path $root 'untouched.txt') 'unknown content'
    foreach ($path in 'lingxi.exe','nsh\app.json','unins000.exe','unins000.dat') { Set-Content (Join-Path $root $path) 'old' }
    New-Item $uninstall | Out-Null
    Set-ItemProperty $uninstall 'DisplayVersion' 'old version'
    Set-ItemProperty $uninstall 'UninstallString' ('"' + (Join-Path $root 'unins000.exe') + '"')
    $new = Join-Path $fixture 'next'
    Set-Content $new 'new'
    $hash = (Get-FileHash $new).Hash
    @(@{ Path = 'lingxi.exe'; Hash = $hash }, @{ Path = 'nsh\app.json'; Hash = $hash }, @{ Path = 'nsh\new\bundle.nshc'; Hash = $hash }) | ConvertTo-Json | Set-Content $manifest
    $locked = [IO.File]::Open((Join-Path $root 'lingxi.exe'), 'Open', 'Read', 'Read')
    try { Invoke-Phase begin 30 }
    finally { $locked.Dispose() }
    if (Test-Path -LiteralPath $backup) { throw 'Occupied path committed a backup.' }

    # A running Lingxi whose window is hidden, as in 26.12.27 and 26.12.28, so its user cannot close it.
    $source = Join-Path $fixture 'fake.cs'
    Set-Content $source @'
using System; using System.IO; using System.Windows.Forms;
class Fake : Form {
    static string saved; static bool refuse;
    protected override void SetVisibleCore(bool value) { if (!IsHandleCreated) CreateHandle(); base.SetVisibleCore(false); }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x11) { m.Result = (IntPtr)(refuse ? 0 : 1); return; }
        if (m.Msg == 0x16) { if (m.WParam != IntPtr.Zero) { File.WriteAllText(saved, "saved"); Application.Exit(); } return; }
        base.WndProc(ref m);
    }
    static void Main(string[] args) { saved = args[0]; refuse = args.Length > 1; Application.Run(new Fake()); }
}
'@
    $fake = Join-Path $fixture 'fake.exe'
    & (Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe') /nologo /target:winexe "/out:$fake" $source
    if ($LASTEXITCODE -ne 0) { throw 'Could not build the test app.' }
    $elsewhere = Join-Path $fixture 'elsewhere\lingxi.exe'
    New-Item -ItemType Directory (Split-Path $elsewhere) | Out-Null
    Copy-Item $fake $elsewhere
    Copy-Item $fake (Join-Path $root 'lingxi.exe') -Force
    $saved = Join-Path $fixture 'saved.txt'
    $other = Start-Fake $elsewhere "`"$(Join-Path $fixture 'other.txt')`""
    $refusing = Start-Fake (Join-Path $root 'lingxi.exe') "`"$saved`"", 'refuse'
    Invoke-Phase begin 30
    if ($refusing.HasExited -or (Test-Path -LiteralPath $backup)) { throw 'An app that refuses to exit must be left alone.' }
    $refusing.Kill(); $refusing.WaitForExit()
    $running = Start-Fake (Join-Path $root 'lingxi.exe') "`"$saved`""
    Invoke-Phase begin 0
    if (-not $running.WaitForExit(5000) -or -not (Test-Path $saved)) { throw 'The running app was not asked to save and exit.' }
    if ($other.HasExited) { throw 'An app outside the installation was closed.' }
    Invoke-Phase restore 0
    Set-Content (Join-Path $root 'lingxi.exe') 'old'
    Invoke-Phase begin 0
    Invoke-Phase begin 31
    Copy-Item $new (Join-Path $root 'lingxi.exe') -Force
    Copy-Item $new (Join-Path $root 'unins000.dat') -Force
    New-Item -ItemType Directory -Path (Join-Path $root 'nsh\new') | Out-Null
    Copy-Item $new (Join-Path $root 'nsh\new\bundle.nshc')
    Set-ItemProperty $uninstall 'DisplayVersion' 'new version'
    Set-ItemProperty $uninstall 'Extra' 'new property'
    Invoke-Phase verify 32
    $locked = [IO.File]::Open((Join-Path $root 'unins000.dat'), 'Open', 'Read', 'Read')
    try { Invoke-Phase restore 32 }
    finally { $locked.Dispose() }
    if (-not (Test-Path -LiteralPath $backup)) { throw 'Failed restoration discarded the recovery copy.' }
    Invoke-Phase begin 31
    Invoke-Phase restore 0
    foreach ($path in 'lingxi.exe','nsh\app.json','unins000.exe','unins000.dat') {
        if ((Get-Content (Join-Path $root $path)) -cne 'old') { throw "$path was not restored." }
    }
    if (Test-Path (Join-Path $root 'nsh\new')) { throw 'New paths remain after restore.' }
    $record = Get-ItemProperty $uninstall
    if ($record.DisplayVersion -cne 'old version' -or $record.PSObject.Properties['Extra']) { throw 'Uninstall record not restored.' }
    if ((Get-Content (Join-Path $fixture 'config.json')) -cne 'external sentinel' -or
        (Get-Content (Join-Path $root 'untouched.txt')) -cne 'unknown content') { throw 'Unowned content changed.' }
    Invoke-Phase begin 0
    Copy-Item $new (Join-Path $root 'lingxi.exe') -Force
    Copy-Item $new (Join-Path $root 'nsh\app.json') -Force
    New-Item -ItemType Directory -Path (Join-Path $root 'nsh\new') | Out-Null
    Copy-Item $new (Join-Path $root 'nsh\new\bundle.nshc')
    Invoke-Phase verify 0
    Invoke-Phase commit 0
    if (Test-Path -LiteralPath $backup) { throw 'Commit left a recovery marker.' }
} finally {
    foreach ($process in $started) { if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() } }
    if (Test-Path $uninstall) { Remove-Item $uninstall }
    if (Test-Path $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
Write-Output 'Upgrade file transaction passed: occupied file, running app, interrupted marker, incomplete upgrade, retryable restore, verified commit.'
