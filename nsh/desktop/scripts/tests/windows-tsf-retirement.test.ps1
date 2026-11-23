$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\windows-tsf-delete.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('lingxi-retirement-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($root) | Out-Null
try {
    $path = Join-Path $root 'retired.dll'
    Copy-Item -LiteralPath "$env:windir\System32\version.dll" -Destination $path
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class LingxiTestMap {
    [DllImport("kernel32", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern IntPtr LoadLibraryW(string name);
    [DllImport("kernel32", SetLastError=true)]
    public static extern bool FreeLibrary(IntPtr image);
}
'@
    $image = [LingxiTestMap]::LoadLibraryW($path)
    if ($image -eq [IntPtr]::Zero) { throw 'Could not map the disposable DLL.' }
    try {
        if ((Remove-LingxiReleasedDll $path) -or -not [IO.File]::Exists($path)) { throw 'Mapped DLL was deleted.' }
    } finally { if (-not [LingxiTestMap]::FreeLibrary($image)) { throw 'Could not release fixture DLL.' } }
    if (-not (Remove-LingxiReleasedDll $path) -or [IO.File]::Exists($path)) { throw 'Released DLL remained.' }
} finally { [IO.Directory]::Delete($root, $true) }
Write-Output 'Native mapped DLL retained; handle-based deletion succeeded after release.'
