$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\windows-tsf-paths.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('lingxi-pointers-' + [guid]::NewGuid().ToString('N'))
$generation = [guid]::NewGuid().ToString('N')
$old = Join-Path $root 'tsf\lingxi_windows_tsf.dll'
$new = Join-Path $root "tsf\versions\$generation\lingxi_windows_tsf.dll"
$icon = Join-Path $root 'lingxi.exe'
$clsid = [guid]::NewGuid()
$profile = [guid]::NewGuid()
$base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser','Registry64')
$skey = 'Software\Classes\CLSID\' + $clsid.ToString('B')
$pkey = 'Software\Microsoft\CTF\TIP\' + $clsid.ToString('B')
$decoder = "$pkey\LanguageProfile\0x00000804\$($profile.ToString('B'))"
try {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($new))
    foreach ($file in $old,$new,$icon) { [IO.File]::WriteAllText($file,'fixture') }
    $server = $base.CreateSubKey("$skey\InprocServer32")
    $profileEntry = $base.CreateSubKey($decoder)
    try {
        $server.SetValue('', $old, 'String')
        $server.SetValue('ThreadingModel','Apartment')
        $server.SetValue('LingxiOwnerSid','S-1-5-21-123')
        $profileEntry.SetValue('IconFile', $old)
        $prior = Get-LingxiTsfBinding $base $root $clsid $profile
        $mapping = [IO.File]::Open($old, 'Open', 'Read', 'Read')
        try {
            $profileEntry.SetValue('IconFile', $icon)
            Update-LingxiTsfPointers $base $root $new $prior -Restore
            if ($profileEntry.GetValue('IconFile') -cne $old -or $server.GetValue('') -cne $old) { throw 'Failed to recover from interruption after first pointer.' }
            Update-LingxiTsfPointers $base $root $new $prior
            $newBinding = Get-LingxiTsfBinding $base $root $clsid $profile
            if ($newBinding.Dll -cne $new -or $newBinding.Icon -cne $icon) { throw 'New path or stable icon not published.' }
            Update-LingxiTsfPointers $base $root $new $prior -Restore
            if ($profileEntry.GetValue('IconFile') -cne $old -or $server.GetValue('') -cne $old) { throw 'Failed to restore both pointers.' }
            $server.SetValue('', 'C:\unknown.dll')
            $rejected = $false
            try { Update-LingxiTsfPointers $base $root $new $prior -Restore } catch { $rejected = $true }
            if (-not $rejected -or $server.GetValue('') -cne 'C:\unknown.dll') { throw 'Unknown pointer was overwritten.' }
        } finally { $mapping.Dispose() }
        foreach ($bad in ($new -replace $generation,'not-a-generation'), "$root\tsf\..\tsf\lingxi_windows_tsf.dll", "$new`:stream") {
            if (Test-LingxiTsfPath $root $bad) { throw "Unexpected candidate path: $bad" }
        }
    } finally { $profileEntry.Dispose(); $server.Dispose() }
} finally {
    $base.DeleteSubKeyTree($skey,$false)
    $base.DeleteSubKeyTree($pkey,$false)
    $base.Dispose()
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root,$true) }
}
Write-Output 'TSF binding verification, switch with held old DLL, both rollback points, and ownership tests passed.'
