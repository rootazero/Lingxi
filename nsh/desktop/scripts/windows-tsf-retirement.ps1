param(
    [Parameter(Mandatory)][ValidateSet('clean','retire')][string]$Operation,
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9_.-]{1,48}\z')][string]$AppId,
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][guid]$Clsid,
    [Parameter(Mandatory)][guid]$Profile,
    [string]$Dll,
    [switch]$Uninstall,
    [switch]$Unregistered
)

$ErrorActionPreference = 'Stop'
$env:PSModulePath = [IO.Path]::Combine($PSHOME, 'Modules')
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'windows-tsf-paths.ps1')
. (Join-Path $PSScriptRoot 'windows-tsf-delete.ps1')

function Get-MachineBinding {
    $server = $registry.OpenSubKey('Software\Classes\CLSID\' + $Clsid.ToString('B'))
    $entry = $registry.OpenSubKey('Software\Microsoft\CTF\TIP\' + $Clsid.ToString('B'))
    try {
        if (-not $server -and -not $entry) {
            $record = $registry.OpenSubKey("Software\Microsoft\Windows\CurrentVersion\Uninstall\${AppId}_is1")
            if ($record) { $record.Dispose(); throw 'TSF registration disappeared while Lingxi is still installed.' }
            return
        }
        Get-LingxiTsfBinding $registry $root $Clsid $Profile
    } finally {
        if ($server) { $server.Dispose() }
        if ($entry) { $entry.Dispose() }
    }
}

function Get-CleanupTask {
    $tasks = @(Get-ScheduledTask -TaskPath '\' | Where-Object TaskName -eq $taskName)
    if (-not $tasks.Count) { return }
    $task = $tasks[0]
    if (@($task.Actions).Count -ne 1 -or $task.Actions[0].Execute -ine $powershell -or
        $task.Actions[0].Arguments -cne $arguments -or $task.Principal.UserId -notin 'SYSTEM','NT AUTHORITY\SYSTEM','S-1-5-18') {
        throw 'A different scheduled task occupies the Lingxi cleanup identity.'
    }
    $task
}

try {
    $root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    $programFiles = [IO.Path]::GetFullPath($env:ProgramFiles).TrimEnd('\')
    if ($root -ine $InstallRoot -or $root.Contains('"')) { throw 'Invalid machine installation root.' }
    if ($Unregistered -and ($Operation -ne 'retire' -or !$Uninstall -or $Dll)) {
        throw 'Expected unregistered uninstall without a DLL argument.'
    }
    $store = Join-Path $programFiles "$AppId.tsf-maintenance"
    $taskName = "Lingxi TSF cleanup ($AppId)"
    $script = Join-Path $store 'windows-tsf-retirement.ps1'
    $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '-NoLogo -NoProfile -NonInteractive -File "{0}" -Operation clean -AppId {1} -InstallRoot "{2}" -Clsid {3} -Profile {4}' -f `
        $script,$AppId,$root,$Clsid.ToString('B'),$Profile.ToString('B')
    $registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine','Registry64')
    $mutex = $null
    $locked = $false
    try {
        if ($Unregistered) { Assert-LingxiUnregistered $registry $Clsid }
        try {
            if ([IO.Path]::GetDirectoryName($root) -ine $programFiles) { throw 'Unexpected machine installation root.' }
            if ($AppId -eq 'dev.nsh.lingxi.desktop' -and $root -ine (Join-Path $programFiles 'lingxi')) { throw 'Unexpected Lingxi installation root.' }
            Assert-LingxiMachinePath $root
            Assert-LingxiMachinePath $store
            if ($Unregistered) { $generation = Get-LingxiUnregisteredGeneration $registry $root $AppId }
        } catch {
            if (!$Unregistered) { throw }
            [Console]::Error.WriteLine("Keeping unverified DLL: $($_.Exception.Message) Reinstall may return 21.")
            exit 34
        }
        if ($Operation -eq 'retire') {
            # Setup/uninstall already holds the lifecycle lock when recording a retirement.
            if ($Unregistered) {
                $Dll = Join-Path $root "tsf\versions\$generation\lingxi_windows_tsf.dll"
                if (Remove-LingxiReleasedDll $Dll) {
                    foreach ($directory in (Split-Path $Dll), (Join-Path $root 'tsf\versions'), (Join-Path $root 'tsf')) {
                        Assert-LingxiMachinePath $directory
                        if ([IO.Directory]::Exists($directory) -and
                            -not [IO.Directory]::EnumerateFileSystemEntries($directory).GetEnumerator().MoveNext()) {
                            [IO.Directory]::Delete($directory)
                        }
                    }
                    exit 0
                }
                # A mapped image needs the same deferred retirement as a registered DLL.
            }
            if (-not (Test-LingxiTsfPath $root $Dll)) { throw 'Invalid retirement path.' }
            if ($Uninstall -and !$Unregistered) {
                $binding = Get-LingxiTsfBinding $registry $root $Clsid $Profile -ForRemoval
                if ($binding.Dll -ine $Dll) { throw 'The registered DLL changed during uninstall.' }
            }
            Assert-LingxiMachinePath $Dll
            if (-not [IO.File]::Exists($Dll)) { exit 0 }
            if (-not [IO.Directory]::Exists($store)) {
                $null = New-Item -ItemType Directory -Path $store
                # Force a stable privileged owner even on accounts with a different owner default.
                $acl = Get-Acl -LiteralPath $store
                $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
                Set-Acl -LiteralPath $store -AclObject $acl
            }
            Assert-LingxiMachinePath $store
            $task = Get-CleanupTask
            foreach ($name in 'windows-tsf-paths.ps1','windows-tsf-delete.ps1','windows-tsf-retirement.ps1') {
                $destination = Join-Path $store $name
                Assert-LingxiMachinePath $destination
                [IO.File]::Copy((Join-Path $PSScriptRoot $name), $destination, $true)
                $acl = Get-Acl -LiteralPath $destination
                $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
                Set-Acl -LiteralPath $destination -AclObject $acl
                Assert-LingxiMachinePath $destination
            }
            $marker = Join-Path $store ($([guid]::NewGuid().ToString('N')) + '.retired')
            [IO.File]::WriteAllText($marker, $Dll)
            $acl = Get-Acl -LiteralPath $marker
            $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
            Set-Acl -LiteralPath $marker -AclObject $acl
            Assert-LingxiMachinePath $marker
            if (-not $task) {
                $action = New-ScheduledTaskAction -Execute $powershell -Argument $arguments -WorkingDirectory ([Environment]::SystemDirectory)
                $triggers = (New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn)
                $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
                $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
                $null = Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $triggers -Principal $principal -Settings $settings
                if (-not (Get-CleanupTask)) { throw 'Lingxi cleanup task registration could not be verified.' }
            }
            exit 0
        }
        if ($PSCommandPath -ine $script) { throw 'Cleanup must run from the registered maintenance directory.' }
        $mutex = [Threading.Mutex]::new($false,"Global\$AppId.tsf-maintenance")
        try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (-not $locked) { exit 0 }
        Assert-LingxiNoReparse "$root.lingxi-upgrade-recovery"
        if (Test-Path -LiteralPath "$root.lingxi-upgrade-recovery") { exit 0 }
        $binding = Get-MachineBinding
        foreach ($record in Get-ChildItem -LiteralPath $store -File -Filter '*.retired') {
            if ($record.Name -cnotmatch '^[0-9a-f]{32}\.retired\z') { continue }
            Assert-LingxiMachinePath $record.FullName
            $target = [IO.File]::ReadAllText($record.FullName)
            if (-not (Test-LingxiTsfPath $root $target) -or ($binding -and ($target -ieq $binding.Dll -or $target -ieq $binding.Icon))) { continue }
            Assert-LingxiMachinePath $target
            if (-not (Remove-LingxiReleasedDll $target)) { continue }
            [IO.File]::Delete($record.FullName)
            $directory = [IO.Path]::GetDirectoryName($target)
            if ($directory -ine (Join-Path $root 'tsf') -and [IO.Directory]::Exists($directory) -and
                -not [IO.Directory]::EnumerateFileSystemEntries($directory).GetEnumerator().MoveNext()) { [IO.Directory]::Delete($directory) }
        }
        if (-not @(Get-ChildItem -LiteralPath $store -File -Filter '*.retired').Count) {
            if (-not $binding) {
                foreach ($directory in (Join-Path $root 'tsf\versions'), (Join-Path $root 'tsf'), $root) {
                    Assert-LingxiMachinePath $directory
                    if ([IO.Directory]::Exists($directory) -and
                        -not [IO.Directory]::EnumerateFileSystemEntries($directory).GetEnumerator().MoveNext()) { [IO.Directory]::Delete($directory) }
                }
            }
            if (Get-CleanupTask) { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false }
            foreach ($name in 'windows-tsf-paths.ps1','windows-tsf-delete.ps1','windows-tsf-retirement.ps1') {
                $path = Join-Path $store $name
                Assert-LingxiMachinePath $path
                [IO.File]::Delete($path)
            }
            if (-not [IO.Directory]::EnumerateFileSystemEntries($store).GetEnumerator().MoveNext()) { [IO.Directory]::Delete($store) }
        }
    } finally {
        $registry.Dispose()
        if ($locked) { $mutex.ReleaseMutex() }
        if ($mutex) { $mutex.Dispose() }
    }
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
