param(
    [Parameter(Mandatory)][ValidateSet('begin','verify','activate-tsf','commit','restore')][string]$Operation,
    [Parameter(Mandatory)][ValidateSet('machine','user')][string]$Scope,
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_.-]+$')][string]$AppId,
    [Parameter(Mandatory)][string]$Manifest,
    [string]$MachineDirectory = 'lingxi',
    [switch]$WithTsf,
    [switch]$ExistingTsf,
    [string]$TsfGeneration,
    [guid]$Clsid = 'E5E8DD65-01DD-4282-8054-986A076CDDA8',
    [guid]$Profile = '94168A91-3530-456B-B04C-5A3E0267AA8F'
)

$env:PSModulePath = [IO.Path]::Combine($PSHOME, 'Modules')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'windows-tsf-paths.ps1')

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

# Asks this installation's running app to save and exit, as Windows does when it ends a session. It also reaches an
# app without a visible window, which its user cannot close. One that stays keeps its file open, which stops the upgrade.
function Close-RunningApp {
    $app = Join-Path $root 'lingxi.exe'
    $running = @(Get-Process -Name lingxi -ErrorAction SilentlyContinue | Where-Object { $_.Path -ieq $app })
    if (-not $running.Count) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class LingxiRestartManager {
    [StructLayout(LayoutKind.Sequential)]
    struct UniqueProcess { public int Id; public System.Runtime.InteropServices.ComTypes.FILETIME Started; }
    [DllImport("rstrtmgr", CharSet=CharSet.Unicode, ExactSpelling=true)]
    static extern int RmStartSession(out uint session, uint flags, StringBuilder key);
    [DllImport("rstrtmgr", CharSet=CharSet.Unicode, ExactSpelling=true)]
    static extern int RmRegisterResources(uint session, uint files, string[] names, uint count, UniqueProcess[] processes,
        uint services, string[] serviceNames);
    [DllImport("rstrtmgr", ExactSpelling=true)]
    static extern int RmShutdown(uint session, uint flags, IntPtr progress);
    [DllImport("rstrtmgr", ExactSpelling=true)]
    static extern int RmEndSession(uint session);

    public static int Close(int id, long started) {
        uint session;
        int error = RmStartSession(out session, 0, new StringBuilder(33));
        if (error != 0) return error;
        try {
            var process = new UniqueProcess { Id = id };
            process.Started.dwLowDateTime = unchecked((int)started);
            process.Started.dwHighDateTime = (int)(started >> 32);
            error = RmRegisterResources(session, 0, null, 1, new[] { process }, 0, null);
            return error != 0 ? error : RmShutdown(session, 0, IntPtr.Zero);
        } finally { RmEndSession(session); }
    }
}
'@
    foreach ($process in $running) {
        $result = [LingxiRestartManager]::Close($process.Id, $process.StartTime.ToFileTimeUtc())
        $exited = $process.WaitForExit(5000)
        [Console]::Error.WriteLine("Asked the running Lingxi ($($process.Id)) to exit: result $result, exited $exited")
    }
}

function Save-InstalledPackage {
    if ($null -ne (Get-LocalAttributes $backup)) { return 31 }
    $values = @(Read-UninstallRecord)
    $binding = $null
    $previousGeneration = $null
    if ($newDll -and !$ExistingTsf) {
        if ('LingxiTsfGeneration' -in $values.Name) {
            try {
                Assert-LingxiUnregistered $registry $Clsid
                $previousGeneration = Get-LingxiUnregisteredGeneration $registry $root $AppId
            } catch { [Console]::Error.WriteLine("Keeping unverified previous DLL: $($_.Exception.Message)") }
        } else { [Console]::Error.WriteLine('Keeping previous DLL: no recorded generation.') }
    }
    if ($ExistingTsf) { $binding = Get-LingxiTsfBinding $registry $root $Clsid $Profile }
    if ($binding -and $binding.Owner -cne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) {
        throw 'The TSF binding belongs to a different account.'
    }
    if ($newDll -and $null -ne (Get-LocalAttributes ([IO.Path]::GetDirectoryName($newDll)))) {
        throw 'The new TSF generation already exists.'
    }
    Close-RunningApp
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
        Write-Journal ([pscustomobject]@{
            Files = $files; NewDirectories = @($newDirs | Sort-Object -Unique); Uninstall = $values
            PreviousGeneration = $previousGeneration
            Binding = $binding; NewDll = $newDll; Categories = @{ Stage = 'idle' }
        })
    } catch {
        Remove-Item -LiteralPath $backup -Recurse -Force
        throw
    }
    return 0
}

function Write-Journal($Saved) {
    $temporary = "$journal.$([guid]::NewGuid().ToString('N'))"
    try {
        $Saved | Export-Clixml -LiteralPath $temporary -Depth 6
        if ([IO.File]::Exists($journal)) { [IO.File]::Replace($temporary, $journal, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $journal) }
    } finally { [IO.File]::Delete($temporary) }
}

function Assert-CategoryState($Categories) {
    if ($Categories -isnot [hashtable] -or $Categories.Stage -isnot [string] -or
        $Categories.Stage -cnotin 'idle','syncing','synced','restoring') { throw 'Unsafe TSF category state.' }
    if ($Categories.Stage -ceq 'idle') {
        if ($Categories.ContainsKey('Previous') -or $Categories.ContainsKey('Added')) { throw 'Unexpected idle category masks.' }
        return
    }
    if ($Categories.Previous -isnot [string] -or $Categories.Previous -cnotmatch '^[0-7]\z') { throw 'Invalid previous category mask.' }
    if ($Categories.Stage -ceq 'syncing') {
        if ($Categories.ContainsKey('Added')) { throw 'Unexpected additions during synchronization.' }
        return
    }
    if ($Categories.Added -isnot [string] -or $Categories.Added -cnotmatch '^[0-7]\z' -or
        [int]$Categories.Added -ne (7 -bxor [int]$Categories.Previous)) { throw 'Unexpected TSF category additions.' }
}

function Get-CategoryHelper {
    $relative = 'tsf\lingxi-tsf-register.exe'
    $helper = Join-Path $root $relative
    $entry = @($incoming | Where-Object Path -eq $relative)
    if ($entry.Count -ne 1 -or (Get-PayloadHash $helper) -cne $entry[0].Hash) { throw 'Invalid category helper.' }
    return $helper
}

function Invoke-CategoryHelper([string]$Action, [string]$Mask) {
    $helper = Get-CategoryHelper
    $arguments = @($Action)
    if ($Action -in 'sync','restore') {
        if ($Mask -cnotmatch '^[0-7]\z') { throw 'Invalid TSF category snapshot.' }
        $arguments += $Mask
    }
    $output = & $helper @arguments
    if ($Action -eq 'sync' -and $LASTEXITCODE -ne 0 -and $output -is [string] -and $output -cin 'clean','blocked') {
        [Console]::Error.WriteLine("TSF category sync failed ($LASTEXITCODE, $output).")
        return $output
    }
    if ($LASTEXITCODE -ne 0) { throw "TSF category $Action failed ($LASTEXITCODE)." }
    if ($Action -in 'snapshot','sync') {
        if ($output -isnot [string] -or $output -cnotmatch '^[0-7]\z') { throw 'Missing TSF category snapshot.' }
        return $output
    }
}

function Restore-InstalledPackage {
    Assert-LocalPath $journal
    $saved = Import-Clixml -LiteralPath $journal
    foreach ($file in $saved.Files | Where-Object Hash) {
        if ((Get-PayloadHash (Join-Path (Join-Path $backup 'files') $file.Path)) -cne $file.Hash) {
            throw "Recovery copy failed verification: $($file.Path)"
        }
    }
    if ($ExistingTsf) {
        if ($saved.NewDll -ine $newDll) { throw 'The TSF generation does not match the recovery journal.' }
        $categories = $saved.Categories
        Assert-CategoryState $categories
        if ($categories.Stage -ceq 'syncing' -and (Invoke-CategoryHelper snapshot) -cne $categories.Previous) {
            throw 'Unknown TSF category ownership after interrupted synchronization.'
        }
        if ($categories.Stage -ceq 'restoring' -and ([int](Invoke-CategoryHelper snapshot) -band [int]$categories.Added)) {
            throw 'Unknown TSF category ownership after interrupted restoration.'
        }
        # Check before changing pointers and verify again immediately before execution.
        if ($categories.Stage -ceq 'synced') { $null = Get-CategoryHelper }
        Update-LingxiTsfPointers $registry $root $newDll $saved.Binding -Restore
        if ($categories.Stage -ceq 'synced') {
            $categories.Stage = 'restoring'
            Write-Journal $saved
            Invoke-CategoryHelper restore $categories.Added
        }
        if ($categories.Stage -cne 'idle') {
            $saved.Categories = @{ Stage = 'idle' }
            Write-Journal $saved
        }
    }
    $stagedDllMapped = $false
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
        } elseif ($newDll -and $target -ieq $newDll -and [IO.File]::Exists($target)) {
            . (Join-Path $PSScriptRoot 'windows-tsf-delete.ps1')
            $stagedDllMapped = -not (Remove-LingxiReleasedDll $target)
        } elseif ([IO.File]::Exists($target)) { [IO.File]::Delete($target) }  # Its folder may not exist yet.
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
        if ($stagedDllMapped -and $newDll.StartsWith($directory + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ([IO.Directory]::Exists($directory)) { [IO.Directory]::Delete($directory) }
    }
    Restore-UninstallRecord $saved.Uninstall
    if ($stagedDllMapped) { throw 'The staged DLL is still mapped; keeping recovery materials.' }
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
    $dllEntry = 'tsf\lingxi_windows_tsf.dll'
    $tsfFiles = @($dllEntry, 'tsf\lingxi-tsf-register.exe', 'tsf\windows-tsf-account.ps1',
        'tsf\windows-tsf-paths.ps1', 'tsf\windows-tsf-delete.ps1', 'tsf\windows-tsf-retirement.ps1')
    $newDll = $null
    if ($WithTsf -and $Scope -eq 'machine') {
        if ($TsfGeneration -cnotmatch '^[0-9a-f]{32}\z') { throw 'Missing or invalid TSF generation.' }
        $newRelative = "tsf\versions\$TsfGeneration\lingxi_windows_tsf.dll"
        $newDll = Join-Path $root $newRelative
        Assert-LocalPath $newDll
    }
    if ($ExistingTsf -and -not $newDll) { throw 'Missing versioned TSF destination.' }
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
    if ($newDll) {
        $entry = @($incoming | Where-Object Path -eq $dllEntry)
        if ($entry.Count -ne 1) { throw 'Missing TSF DLL in the manifest.' }
        $entry[0].Path = $newRelative
        $tsfFiles = @($tsfFiles | Where-Object { $_ -ne $dllEntry })
    }
    $hive = if ($Scope -eq 'machine') { 'LocalMachine' } else { 'CurrentUser' }
    $registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, 'Registry64')
    $uninstallKey = "Software\Microsoft\Windows\CurrentVersion\Uninstall\${AppId}_is1"
    try {
        switch ($Operation) {
            begin { exit (Save-InstalledPackage) }
            verify { Verify-InstalledPayload }
            'activate-tsf' {
                Assert-LocalPath $journal
                Verify-InstalledPayload
                $saved = Import-Clixml -LiteralPath $journal
                if ($saved.NewDll -ine $newDll) { throw 'The TSF generation does not match the recovery journal.' }
                if (-not $ExistingTsf) { throw 'Expected an existing TSF installation.' }
                Assert-CategoryState $saved.Categories
                if ($saved.Categories.Stage -cne 'idle') { throw 'TSF activation already attempted.' }
                $previous = Invoke-CategoryHelper snapshot
                $saved.Categories = @{ Stage = 'syncing'; Previous = $previous }
                Write-Journal $saved
                $added = Invoke-CategoryHelper sync $previous
                if ($added -cin 'clean','blocked') {
                    $saved.Categories = if ($added -ceq 'clean') { @{ Stage = 'idle' } } else { @{ Stage = 'blocked' } }
                    Write-Journal $saved
                    throw "TSF category synchronization failed ($added)."
                }
                $saved.Categories = @{ Stage = 'synced'; Previous = $previous; Added = $added }
                Assert-CategoryState $saved.Categories
                Write-Journal $saved
                Update-LingxiTsfPointers $registry $root $newDll $saved.Binding
            }
            commit {
                if (-not [IO.File]::Exists($journal)) { throw 'Missing recovery marker.' }
                $previous = $null
                if ($ExistingTsf) {
                    $saved = Import-Clixml -LiteralPath $journal
                    Assert-CategoryState $saved.Categories
                    if ($saved.Categories.Stage -cne 'synced') { throw 'TSF categories were not synchronized.' }
                    $binding = Get-LingxiTsfBinding $registry $root $Clsid $Profile
                    if ($binding.Dll -ine $newDll -or $binding.Icon -ine (Join-Path $root 'lingxi.exe')) { throw 'The published TSF binding changed before commit.' }
                    Invoke-CategoryHelper verify
                    $previous = $saved.Binding.Dll
                } elseif ($newDll) {
                    try {
                        $saved = Import-Clixml -LiteralPath $journal
                        $recorded = @($saved.Uninstall | Where-Object Name -eq 'LingxiTsfGeneration')
                        $old = $saved.PreviousGeneration
                        if ($old -is [string] -and $old -cmatch '^[0-9a-f]{32}\z' -and $old -cne $TsfGeneration -and
                            $recorded.Count -eq 1 -and $recorded[0].Kind -ceq 'String' -and $recorded[0].Value -ceq $old) {
                            $previous = Join-Path $root "tsf\versions\$old\lingxi_windows_tsf.dll"
                        } elseif ($old) { [Console]::Error.WriteLine('Keeping previous DLL: inconsistent uninstall record.') }
                    } catch {
                        [Console]::Error.WriteLine("Keeping previous DLL: $($_.Exception.Message)")
                    }
                }
                $retired = "$backup.committed-$([Guid]::NewGuid().ToString('N'))"
                [IO.Directory]::Move($backup, $retired)
                $cleanupFailed = $false
                if ($previous) {
                    try {
                        & (Join-Path $PSScriptRoot 'windows-tsf-retirement.ps1') -Operation retire -AppId $AppId `
                            -InstallRoot $root -Clsid $Clsid -Profile $Profile -Dll $previous
                        if ($LASTEXITCODE -ne 0) { throw "Retirement failed ($LASTEXITCODE)." }
                    } catch {
                        [Console]::Error.WriteLine("The previous DLL was retained: $previous. $($_.Exception.Message)")
                        $cleanupFailed = $ExistingTsf
                    }
                }
                try { Remove-Item -LiteralPath $retired -Recurse -Force }
                catch { [Console]::Error.WriteLine("Upgrade committed, but its retired backup could not be removed: $retired") }
                if ($cleanupFailed) { exit 33 }
            }
            restore { Restore-InstalledPackage }
        }
    } finally { $registry.Dispose() }
    exit 0
} catch {
    [Console]::Error.WriteLine("$($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))")
    exit 32
}
