# Shared by setup, rollback and retirement. These paths are product-owned candidates,
# not deletion authority; callers must also prove the registration or retirement record.
function Test-LingxiTsfPath([string]$Root, [string]$Path) {
    if (-not $Path) { return $false }
    $legacy = Join-Path $Root 'tsf\lingxi_windows_tsf.dll'
    if ($Path -ieq $legacy) { return $true }
    $prefix = (Join-Path $Root 'tsf\versions') + '\'
    if (-not $Path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    return $Path.Substring($prefix.Length) -cmatch '^[0-9a-f]{32}\\lingxi_windows_tsf\.dll\z'
}

function Assert-LingxiNoReparse([string]$Path) {
    while ($Path) {
        try { $attributes = [IO.File]::GetAttributes($Path) }
        catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { $attributes = 0 }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unsafe reparse point: $Path" }
        $Path = [IO.Path]::GetDirectoryName($Path)
    }
}

function Assert-LingxiMachinePath([string]$Path) {
    Assert-LingxiNoReparse $Path
    $programFiles = [IO.Path]::GetFullPath($env:ProgramFiles).TrimEnd('\')
    $trusted = @('S-1-5-32-544','S-1-5-18','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    if ($Path -ine $programFiles -and -not $Path.StartsWith("$programFiles\", [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Machine TSF files must be under Program Files.'
    }
    while ($true) {
        if ([IO.File]::Exists($Path) -or [IO.Directory]::Exists($Path)) {
            $acl = Get-Acl -LiteralPath $Path
            if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted) { throw "Untrusted owner: $Path" }
            foreach ($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
                if ($rule.AccessControlType -ne 'Allow' -or $rule.PropagationFlags -band 'InheritOnly') { continue }
                # Write payload/attributes, delete, change permissions/ownership, or GENERIC_WRITE/ALL.
                if (($rule.FileSystemRights -band 0x500D0156) -and $rule.IdentityReference.Value -notin $trusted) {
                    throw "Non-administrator write access: $Path"
                }
            }
        }
        if ($Path -ieq $programFiles) { break }
        $Path = [IO.Path]::GetDirectoryName($Path)
    }
}

function Get-LingxiTsfBinding($Registry, [string]$Root, [guid]$Clsid, [guid]$Profile, [switch]$ForRemoval) {
    $serverKey = 'Software\Classes\CLSID\' + $Clsid.ToString('B') + '\InprocServer32'
    $profileKey = 'Software\Microsoft\CTF\TIP\' + $Clsid.ToString('B') + '\LanguageProfile\0x00000804\' + $Profile.ToString('B')
    $server = $Registry.OpenSubKey($serverKey)
    $entry = $Registry.OpenSubKey($profileKey)
    try {
        if (-not $server -or (-not $entry -and -not $ForRemoval)) { throw 'Incomplete Lingxi TSF registration.' }
        if ($server.GetValueKind('') -ne 'String' -or $server.GetValueKind('LingxiOwnerSid') -ne 'String' -or
            $server.GetValueKind('ThreadingModel') -ne 'String') { throw 'Unexpected Lingxi TSF server value type.' }
        $dll = $server.GetValue('', $null, 'DoNotExpandEnvironmentNames')
        $owner = $server.GetValue('LingxiOwnerSid')
        if ($server.GetValue('ThreadingModel') -ine 'Apartment' -or $owner -notmatch '^S-1-[0-9-]+$' -or
            -not (Test-LingxiTsfPath $Root $dll)) { throw 'Unexpected Lingxi TSF binding.' }
        Assert-LingxiNoReparse $dll
        if (-not [IO.File]::Exists($dll)) { throw 'The registered DLL is missing.' }
        $icon = $null
        if ($entry) {
            $icon = $entry.GetValue('IconFile', $null, 'DoNotExpandEnvironmentNames')
            if ($entry.GetValueKind('IconFile') -ne 'String' -or
                ($icon -ine $dll -and $icon -ine (Join-Path $Root 'lingxi.exe'))) { throw 'Unexpected Lingxi TSF icon.' }
            Assert-LingxiNoReparse $icon
        }
        if ($ForRemoval) {
            if ($owner -cne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) { throw 'The registered keyboard has a different owner.' }
            Assert-LingxiMachinePath $dll
            if ($entry) { Assert-LingxiMachinePath $icon }
        }
        [pscustomobject]@{ Dll = $dll; Icon = $icon; Owner = $owner; ServerKey = $serverKey; ProfileKey = $profileKey }
    } finally {
        if ($entry) { $entry.Dispose() }
        if ($server) { $server.Dispose() }
    }
}

function Update-LingxiTsfPointers($Registry, [string]$Root, [string]$NewDll, $Prior, [switch]$Restore) {
    if (-not $Prior) { throw 'The transaction has no existing TSF binding.' }
    $icon = Join-Path $Root 'lingxi.exe'
    if (-not (Test-LingxiTsfPath $Root $NewDll) -or $NewDll -ieq $Prior.Dll -or
        -not (Test-LingxiTsfPath $Root $Prior.Dll) -or
        ($prior.Icon -ine $prior.Dll -and $prior.Icon -ine $icon)) { throw 'Unexpected binding journal.' }
    Assert-LingxiNoReparse $newDll
    if (-not $Restore -and -not [IO.File]::Exists($newDll)) { throw 'The new TSF DLL is missing.' }
    $server = $registry.OpenSubKey($prior.ServerKey, $true)
    $entry = $registry.OpenSubKey($prior.ProfileKey, $true)
    try {
        if (-not ($server -and $entry) -or $server.GetValue('LingxiOwnerSid') -cne $prior.Owner -or
            $server.GetValue('ThreadingModel') -ine 'Apartment') { throw 'The TSF registration changed during setup.' }
        if ($server.GetValueKind('') -ne 'String' -or $entry.GetValueKind('IconFile') -ne 'String') {
            throw 'The TSF binding type changed during setup.'
        }
        $dllNow = $server.GetValue('', $null, 'DoNotExpandEnvironmentNames')
        $iconNow = $entry.GetValue('IconFile', $null, 'DoNotExpandEnvironmentNames')
        if ($Restore) {
            if ($dllNow -notin $prior.Dll, $newDll -or $iconNow -notin $prior.Icon, $icon) {
                throw 'The TSF binding changed outside setup; leaving both DLLs intact.'
            }
            Assert-LingxiNoReparse $prior.Dll
            if (-not [IO.File]::Exists($prior.Dll)) { throw 'The previous TSF DLL is missing.' }
            if ($dllNow -ine $prior.Dll) { $server.SetValue('', $prior.Dll, 'String') }
            if ($iconNow -ine $prior.Icon) { $entry.SetValue('IconFile', $prior.Icon, 'String') }
            $expectedDll = $prior.Dll
            $expectedIcon = $prior.Icon
        } else {
            if ($dllNow -ine $prior.Dll -or $iconNow -ine $prior.Icon) { throw 'The TSF binding changed during setup.' }
            if ($iconNow -ine $icon) { $entry.SetValue('IconFile', $icon, 'String') }
            $server.SetValue('', $newDll, 'String')
            $expectedDll = $newDll
            $expectedIcon = $icon
        }
        if ($server.GetValue('') -ine $expectedDll -or $entry.GetValue('IconFile') -ine $expectedIcon) {
            throw 'TSF pointer readback failed.'
        }
    } finally {
        if ($entry) { $entry.Dispose() }
        if ($server) { $server.Dispose() }
    }
}

function Assert-LingxiUnregistered($Registry, [guid]$Clsid) {
    $id = $Clsid.ToString('B')
    # OpenSubKey also returns null for some read errors, so prove absence by listing the parent key.
    foreach ($path in 'Software\Classes\CLSID', 'Software\Microsoft\CTF\TIP') {
        $key = $Registry.OpenSubKey($path)
        if (!$key) { throw "Cannot read TSF registrations: $path" }
        try { if ($id -in $key.GetSubKeyNames()) { throw 'Unexpected TSF registration.' } }
        finally { $key.Dispose() }
    }
}

# With no binding, only the machine uninstall record can identify the installed generation.
function Get-LingxiUnregisteredGeneration($Registry, [string]$Root, [string]$AppId) {
    $record = $Registry.OpenSubKey("Software\Microsoft\Windows\CurrentVersion\Uninstall\${AppId}_is1")
    if (!$record) { throw 'Missing machine uninstall record.' }
    try {
        $names = $record.GetValueNames()
        foreach ($name in 'InstallLocation','Inno Setup: App Path','UninstallString','LingxiTsfGeneration') {
            if ($name -notin $names) { throw "Missing uninstall record value: $name" }
            if ($record.GetValueKind($name) -ne 'String') { throw "Unexpected uninstall record type: $name" }
        }
        if ($record.GetValue('InstallLocation').TrimEnd('\') -ine $Root -or
            $record.GetValue('Inno Setup: App Path').TrimEnd('\') -ine $Root -or
            $record.GetValue('UninstallString') -notmatch '^"([^"\r\n]+)"\z') { throw 'Invalid machine uninstall record.' }
        $exe = $Matches[1]
        if ([IO.Path]::GetDirectoryName($exe) -ine $Root -or [IO.Path]::GetFileName($exe) -notmatch '^unins[0-9]+\.exe\z') {
            throw 'Unexpected machine uninstaller.'
        }
        foreach ($file in $exe, [IO.Path]::ChangeExtension($exe, '.dat')) {
            Assert-LingxiMachinePath $file
            if (![IO.File]::Exists($file) -or !(Get-Item -LiteralPath $file).Length) { throw 'Missing machine uninstaller.' }
        }
        $generation = $record.GetValue('LingxiTsfGeneration')
        if ($generation -cnotmatch '^[0-9a-f]{32}\z') { throw 'Invalid recorded TSF generation.' }
        Assert-LingxiMachinePath (Join-Path $Root "tsf\versions\$generation\lingxi_windows_tsf.dll")
        $generation
    } finally { $record.Dispose() }
}
