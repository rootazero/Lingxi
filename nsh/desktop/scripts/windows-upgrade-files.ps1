param(
    [Parameter(Mandatory)][ValidateSet('begin','verify','commit','restore')][string]$Operation,
    [Parameter(Mandatory)][ValidateSet('machine','user')][string]$Scope,
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_.-]+$')][string]$AppId,
    [Parameter(Mandatory)][string]$Manifest,
    [string]$MachineDirectory = 'lingxi',
    [switch]$WithTsf
)

$env:PSModulePath = [IO.Path]::Combine($PSHOME, 'Modules')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Get-LocalAttributes([string]$Path) {
    try { $attributes = [IO.File]::GetAttributes($Path) }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { return $null }
    if ($attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unsafe reparse point: $Path" }
    $attributes
}

function Assert-LocalPath([string]$Path) {
    while ($Path) {
        $null = Get-LocalAttributes $Path
        $Path = [IO.Path]::GetDirectoryName($Path)
    }
}

function Get-PayloadHash([string]$Path) {
    Assert-LocalPath $Path
    $stream = [IO.File]::OpenRead($Path)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '') }
        finally { $sha.Dispose() }
    } finally { $stream.Dispose() }
}

function Read-UninstallRecord {
    $key = $registry.OpenSubKey($uninstallKey)
    if (-not $key) { throw 'The uninstall record is missing.' }
    try {
        if ($key.SubKeyCount -ne 0) { throw 'Unexpected uninstall subkeys.' }
        foreach ($name in $key.GetValueNames()) {
            [pscustomobject]@{
                Name = $name
                Kind = $key.GetValueKind($name).ToString()
                Value = $key.GetValue($name, $null, 'DoNotExpandEnvironmentNames')
            }
        }
    } finally { $key.Dispose() }
}

function Restore-UninstallRecord($Values) {
    $key = $registry.CreateSubKey($uninstallKey)
    try {
        if ($key.SubKeyCount -ne 0) { throw 'Unexpected uninstall subkeys during restore.' }
        foreach ($entry in $Values) { $key.SetValue($entry.Name, $entry.Value, $entry.Kind) }
        foreach ($name in $key.GetValueNames()) {
            if ($name -notin $Values.Name) { $key.DeleteValue($name) }
        }
    } finally { $key.Dispose() }
    $actual = @(Read-UninstallRecord | Sort-Object Name)
    if ((ConvertTo-Json -InputObject $actual -Depth 5 -Compress) -cne
        (ConvertTo-Json -InputObject @($Values | Sort-Object Name) -Depth 5 -Compress)) {
        throw 'The restored uninstall record differs from the original.'
    }
}

function Get-UninstallerPaths {
    if (-not [IO.Directory]::Exists($root)) { return }
    foreach ($file in [IO.Directory]::EnumerateFileSystemEntries($root, 'unins*')) {
        $name = [IO.Path]::GetFileName($file)
        if ($name -match '^unins[0-9]+\.(exe|dat|msg)$') { $name }
    }
}

function Verify-InstalledPayload {
    foreach ($entry in $incoming) {
        if ((Get-PayloadHash (Join-Path $root $entry.Path)) -cne $entry.Hash) {
            throw "Incomplete upgrade: $($entry.Path)"
        }
    }
}

function Save-InstalledPackage {
    if ($null -ne (Get-LocalAttributes $backup)) { return 31 }
    $values = @(Read-UninstallRecord)
    $priorFiles = @('lingxi.exe', 'nsh\app.json', 'nsh\bundle.nshc', 'nsh\capabilities.json') + @(Get-UninstallerPaths)
    if ($Scope -eq 'machine' -and $WithTsf) { $priorFiles += $tsfFiles }
    $files = @()
    $newDirs = @()
    foreach ($relative in @($priorFiles + $incoming.Path | Sort-Object -Unique)) {
        $source = Join-Path $root $relative
        Assert-LocalPath $source
        $attributes = Get-LocalAttributes $source
        if ($null -eq $attributes) {
            $directory = [IO.Path]::GetDirectoryName($source)
            while (-not [IO.Directory]::Exists($directory)) {
                if ($directory -eq $root) { throw 'The installation directory disappeared.' }
                $newDirs += $directory.Substring($root.Length + 1)
                $directory = [IO.Path]::GetDirectoryName($directory)
            }
            $files += [pscustomobject]@{ Path = $relative; Hash = $null }
            continue
        }
        if ($attributes -band [IO.FileAttributes]::Directory) { throw "File destination is a directory: $source" }
        try {
            # Windows also denies a write-open for a mapped executable image.
            [IO.File]::Open($source, 'Open', 'ReadWrite', 'None').Dispose()
        } catch [IO.IOException] {
            $failure = $_.Exception.GetBaseException()
            if (($failure.HResult -band 0xffff) -notin 32, 33, 1224) { throw }
            [Console]::Error.WriteLine($failure.Message)
            return 30
        }
        $files += [pscustomobject]@{ Path = $relative; Hash = (Get-PayloadHash $source) }
    }

    # New-Item without -Force is exclusive. A leftover directory always blocks.
    New-Item -ItemType Directory -Path $backup | Out-Null
    try {
        foreach ($file in $files | Where-Object Hash) {
            $destination = Join-Path (Join-Path $backup 'files') $file.Path
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            [IO.File]::Copy((Join-Path $root $file.Path), $destination)
            if ((Get-PayloadHash $destination) -cne $file.Hash) { throw "File changed during backup: $($file.Path)" }
        }
        [pscustomobject]@{ Files = $files; NewDirectories = @($newDirs | Sort-Object -Unique); Uninstall = $values } |
            Export-Clixml -LiteralPath $journal -Depth 6
    } catch {
        Remove-Item -LiteralPath $backup -Recurse -Force
        throw
    }
    return 0
}

function Restore-InstalledPackage {
    Assert-LocalPath $journal
    $saved = Import-Clixml -LiteralPath $journal
    foreach ($file in $saved.Files | Where-Object Hash) {
        if ((Get-PayloadHash (Join-Path (Join-Path $backup 'files') $file.Path)) -cne $file.Hash) {
            throw "Recovery copy failed verification: $($file.Path)"
        }
    }
    foreach ($file in $saved.Files) {
        $target = Join-Path $root $file.Path
        Assert-LocalPath $target
        if ($file.Hash) {
            if ([IO.File]::Exists($target) -and (Get-PayloadHash $target) -ceq $file.Hash) { continue }
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            $staged = "$target.lingxi-restore-$([Guid]::NewGuid().ToString('N'))"
            try {
                [IO.File]::Copy((Join-Path (Join-Path $backup 'files') $file.Path), $staged)
                if ([IO.File]::Exists($target)) { [IO.File]::Replace($staged, $target, [NullString]::Value) }
                else { [IO.File]::Move($staged, $target) }
            } finally { [IO.File]::Delete($staged) }
            if ((Get-PayloadHash $target) -cne $file.Hash) { throw "Could not restore $target" }
        } else { [IO.File]::Delete($target) }
    }
    foreach ($relative in @(Get-UninstallerPaths)) {
        if ($relative -notin $saved.Files.Path) {
            $file = Join-Path $root $relative
            Assert-LocalPath $file
            [IO.File]::Delete($file)
        }
    }
    foreach ($relative in $saved.NewDirectories | Sort-Object Length -Descending) {
        $directory = Join-Path $root $relative
        Assert-LocalPath $directory
        if ([IO.Directory]::Exists($directory)) { [IO.Directory]::Delete($directory) }
    }
    Restore-UninstallRecord $saved.Uninstall
    Remove-Item -LiteralPath $backup -Recurse -Force
}

try {
    if ($InstallRoot -notmatch '^[A-Za-z]:\\' -or $InstallRoot.Substring(2).Contains(':')) { throw 'Expected a local install path.' }
    $root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    if ($root.Length -le 2) { throw 'A volume root is not an install directory.' }
    if ($Scope -eq 'machine') {
        if ($MachineDirectory -notin 'lingxi', 'Lingxi TSF Local Diagnostic') { throw 'Unknown machine package.' }
        if ($root -ine (Join-Path $env:ProgramFiles $MachineDirectory)) { throw 'Machine upgrades require the default Program Files path.' }
    }
    Assert-LocalPath $root
    $backup = "$root.lingxi-upgrade-recovery"
    Assert-LocalPath $backup
    $journal = Join-Path $backup 'journal.xml'
    $tsfFiles = @('tsf\lingxi_windows_tsf.dll', 'tsf\lingxi-tsf-register.exe', 'tsf\windows-tsf-account.ps1')
    $incoming = @((Get-Content -LiteralPath $Manifest -Raw | ConvertFrom-Json) | Where-Object {
        $Scope -eq 'machine' -or $_.Path -notin $tsfFiles
    })
    if (-not $incoming.Count -or 'lingxi.exe' -notin $incoming.Path) { throw 'Missing package manifest.' }
    foreach ($entry in $incoming) {
        if (($entry.Path -ne 'lingxi.exe' -and $entry.Path -notin $tsfFiles -and
            $entry.Path -notmatch '^nsh(?:\\[A-Za-z0-9_-]+)*\\[A-Za-z0-9_.-]+\.[A-Za-z0-9]+$') -or
            $entry.Hash -cnotmatch '^[0-9A-F]{64}$' -or $entry.Path -match '(?i)(?:^|\\)(config\.json|dict|learning)(?:\\|$)') {
            throw "Invalid package manifest path or hash: $($entry.Path)"
        }
    }
    $hive = if ($Scope -eq 'machine') { 'LocalMachine' } else { 'CurrentUser' }
    $registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, 'Registry64')
    $uninstallKey = "Software\Microsoft\Windows\CurrentVersion\Uninstall\${AppId}_is1"
    try {
        switch ($Operation) {
            begin { exit (Save-InstalledPackage) }
            verify { Verify-InstalledPayload }
            commit {
                if (-not [IO.File]::Exists($journal)) { throw 'Missing recovery marker.' }
                $retired = "$backup.committed-$([Guid]::NewGuid().ToString('N'))"
                [IO.Directory]::Move($backup, $retired)
                try { Remove-Item -LiteralPath $retired -Recurse -Force }
                catch { [Console]::Error.WriteLine("Upgrade committed, but its retired backup could not be removed: $retired") }
            }
            restore { Restore-InstalledPackage }
        }
    } finally { $registry.Dispose() }
    exit 0
} catch {
    [Console]::Error.WriteLine("$($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))")
    exit 32
}
