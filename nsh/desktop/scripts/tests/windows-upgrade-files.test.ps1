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
    if (Test-Path $uninstall) { Remove-Item $uninstall }
    if (Test-Path $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
Write-Output 'Upgrade file transaction passed: occupied file, interrupted marker, incomplete upgrade, retryable restore, verified commit.'
