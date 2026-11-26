# Run from an x64 Developer PowerShell. No registration, signing, or installation.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot 'l2-field-property.cpp'
$build = Join-Path ([IO.Path]::GetTempPath()) ('lingxi-tsf-property-' + [Guid]::NewGuid().ToString('N'))
$null = Get-Command cl.exe -ErrorAction Stop
$null = New-Item -ItemType Directory -Path $build
Push-Location $build
try {
    & cl.exe /std:c++17 /nologo /W4 /WX /EHsc /MT /DNOMINMAX $source /Fe:probe.exe /link ole32.lib oleaut32.lib uuid.lib user32.lib
    if ($LASTEXITCODE -ne 0) { throw "cl.exe exited $LASTEXITCODE" }
    & .\probe.exe
    if ($LASTEXITCODE -ne 0) { throw "TSF probe exited $LASTEXITCODE" }
} finally {
    Pop-Location
    Remove-Item -LiteralPath $build -Recurse -Force
}
