param(
    [Parameter(Mandatory)][ValidateSet('machine','user')][string]$Scope,
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][string]$AppId,
    [Parameter(Mandatory)][guid]$Clsid,
    [Parameter(Mandatory)][guid]$Profile,
    [switch]$WithTsf
)

$env:PSModulePath = [IO.Path]::Combine($PSHOME, 'Modules')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'windows-tsf-paths.ps1')

function Get-NormalPath([string]$Path) {
    # Do not resolve a relative path or device/UNC path against Setup's working directory.
    if ($Path -notmatch '^[A-Za-z]:\\' -or $Path.Substring(2).Contains(':')) { throw 'Expected an absolute local path.' }
    $full = [IO.Path]::GetFullPath($Path)
    if ($full -eq [IO.Path]::GetPathRoot($full)) { throw 'A volume root is not an installation directory.' }
    $full.TrimEnd('\')
}

function Assert-NoReparsePoint([string]$Path) {
    while ($Path) {
        try { $attributes = [IO.File]::GetAttributes($Path) }
        catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { $attributes = 0 }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unsafe reparse point: $Path" }
        $Path = [IO.Path]::GetDirectoryName($Path)
    }
}

function Assert-InteractiveAccount([string]$Sid) {
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    if ($session -eq 0) { throw 'Missing interactive install session.' }
    $owners = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$session" | ForEach-Object {
        $owner = Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid
        if ($owner.ReturnValue -ne 0) { throw 'Interactive account could not be verified.' }
        $owner.Sid
    } | Select-Object -Unique)
    if ($owners.Count -ne 1 -or $owners[0] -cne $Sid) {
        throw 'This build does not support alternate administrator credentials.'
    }
}

function Get-LingxiInstallMode {
    $root = Get-NormalPath $InstallRoot
    Assert-NoReparsePoint $root
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ($Scope -eq 'machine') {
        Assert-InteractiveAccount $sid
        if ($WithTsf) { Assert-LingxiMachinePath (Join-Path $root 'tsf\versions') }
    }
    $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine','Registry64')
    $user = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser','Registry64')
    $uninstallKey = "Software\Microsoft\Windows\CurrentVersion\Uninstall\${AppId}_is1"
    $machineInstall = $machine.OpenSubKey($uninstallKey)
    $userInstall = $user.OpenSubKey($uninstallKey)
    $guid = $Clsid.ToString('B').ToUpperInvariant()
    $com = $machine.OpenSubKey("Software\Classes\CLSID\$guid")
    $tip = $machine.OpenSubKey("Software\Microsoft\CTF\TIP\$guid")
    try {
        if (($Scope -eq 'machine' -and $userInstall) -or ($Scope -eq 'user' -and $machineInstall)) { return 20 }
        $record = if ($Scope -eq 'machine') { $machineInstall } else { $userInstall }
        if ($Scope -eq 'user' -and ($com -or $tip)) { return 21 }
        if (-not $record) {
            if ($com -or $tip -or [IO.File]::Exists($root)) { return 21 }
            if ([IO.Directory]::Exists($root) -and (Get-ChildItem -Force -LiteralPath $root | Select-Object -First 1)) { return 21 }
            return 10
        }
        if ((Get-NormalPath $record.GetValue('InstallLocation')) -ine $root -or
            (Get-NormalPath $record.GetValue('Inno Setup: App Path')) -ine $root -or
            $record.GetValue('UninstallString') -notmatch '^"([^"\r\n]+)"$') { return 21 }
        $uninstaller = Get-NormalPath $Matches[1]
        if ([IO.Path]::GetDirectoryName($uninstaller) -ine $root -or [IO.Path]::GetFileName($uninstaller) -notmatch '^unins[0-9]+\.exe$') { return 21 }
        foreach ($file in (Join-Path $root 'lingxi.exe'), $uninstaller, [IO.Path]::ChangeExtension($uninstaller, '.dat')) {
            Assert-NoReparsePoint $file
            if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or (Get-Item -LiteralPath $file).Length -eq 0) { return 21 }
        }
        if (-not ($com -or $tip)) { return 11 }
        if (-not ($com -and $tip)) { return 21 }
        # Upgrading only the desktop app would leave the registered keyboard behind on the old version.
        if (-not $WithTsf) { return 22 }
        $binding = Get-LingxiTsfBinding $machine $root $Clsid $Profile
        if ($binding.Owner -cne $sid) { return 21 }
        Assert-LingxiMachinePath $binding.Dll
        Assert-LingxiMachinePath $binding.Icon
        foreach ($file in $binding.Dll, (Join-Path $root 'tsf\lingxi-tsf-register.exe'), (Join-Path $root 'tsf\windows-tsf-account.ps1')) {
            Assert-NoReparsePoint $file
            if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or (Get-Item -LiteralPath $file).Length -eq 0) { return 21 }
        }
        return 12
    } finally {
        foreach ($key in @($machineInstall, $userInstall, $com, $tip, $machine, $user)) {
            if ($null -ne $key) { $key.Dispose() }
        }
    }
}

try { exit (Get-LingxiInstallMode) }
catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 21
}
