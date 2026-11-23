param(
    [Parameter(Mandatory)][ValidateSet('verify-payload','remember','check','add','can-remove','remove','owns-registration')][string]$Operation
)
$env:PSModulePath = [IO.Path]::Combine($PSHOME, 'Modules')
$ErrorActionPreference = 'Stop'
$id = '0804:{E5E8DD65-01DD-4282-8054-986A076CDDA8}{94168A91-3530-456B-B04C-5A3E0267AA8F}'
$cache = 'HKCU:\Software\Microsoft\CTF\TIP\{E5E8DD65-01DD-4282-8054-986A076CDDA8}'
function Snapshot($list) {
    ConvertTo-Json -InputObject @($list | ForEach-Object { @{ Language = $_.LanguageTag; Tips = @($_.InputMethodTips) } }) -Depth 4 -Compress
}
try {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $com = 'HKLM:\SOFTWARE\Classes\CLSID\{E5E8DD65-01DD-4282-8054-986A076CDDA8}\InprocServer32'
    if ($Operation -in 'verify-payload','remember') {
        # Setup uses Windows PowerShell even when launched from PowerShell 7.
        Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security\Microsoft.PowerShell.Security.psd1')
        $prefix = if ($Operation -eq 'verify-payload') { 'preflight-' } else { '' }
        $dllPath = if ($Operation -eq 'remember') { Get-ItemPropertyValue -LiteralPath $com -Name '(default)' } else {
            Join-Path $PSScriptRoot 'preflight-lingxi_windows_tsf.dll'
        }
        $dll = Get-AuthenticodeSignature -LiteralPath $dllPath
        $helper = Get-AuthenticodeSignature -LiteralPath (Join-Path $PSScriptRoot "${prefix}lingxi-tsf-register.exe")
        if ($dll.Status -ne 'Valid' -or $helper.Status -ne 'Valid' -or $dll.SignerCertificate.Thumbprint -ne $helper.SignerCertificate.Thumbprint) {
            throw 'The Lingxi DLL and registration helper must have valid signatures from the same signer.'
        }
        if ($Operation -eq 'verify-payload') { exit 0 }
        $explorer = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$session")
        $owners = @($explorer | ForEach-Object {
            $owner = Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid
            if ($owner.ReturnValue -ne 0) { throw 'Interactive account could not be verified.' }
            $owner.Sid
        } | Select-Object -Unique)
        if ($session -eq 0 -or $owners.Count -ne 1 -or $owners[0] -cne $sid) { throw 'This build does not support alternate administrator credentials.' }
        New-ItemProperty -LiteralPath $com -Name LingxiOwnerSid -Value $sid -ErrorAction Stop | Out-Null
        exit 0
    }
    if ((Get-ItemPropertyValue -LiteralPath $com -Name LingxiOwnerSid) -cne $sid) { throw 'Only the interactive account that installed Lingxi can change its keyboard entry.' }
    if ($Operation -eq 'owns-registration') {
        . (Join-Path $PSScriptRoot 'windows-tsf-paths.ps1')
        Assert-LingxiMachinePath $PSCommandPath
        $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine','Registry64')
        try {
            $binding = Get-LingxiTsfBinding $machine ([IO.Path]::GetDirectoryName($PSScriptRoot)) `
                '{E5E8DD65-01DD-4282-8054-986A076CDDA8}' '{94168A91-3530-456B-B04C-5A3E0267AA8F}'
            Assert-LingxiMachinePath $binding.Dll
            Assert-LingxiMachinePath $binding.Icon
            if ($binding.Owner -cne $sid) { throw 'The registered keyboard has a different owner.' }
        } finally { $machine.Dispose() }
        exit 0
    }
    $list = Get-WinUserLanguageList
    $target = @($list | Where-Object LanguageTag -eq 'zh-Hans-CN')
    if ($Operation -in 'check','add' -and ($target.Count -ne 1 -or $target[0].InputMethodTips.Count -eq 0 -or $target[0].InputMethodTips.Contains($id))) {
        throw 'Install requires an existing Simplified Chinese language entry and another keyboard, with no prior Lingxi entry.'
    }
    if ($Operation -eq 'check') { exit 0 }
    if ($Operation -in 'remove','can-remove' -and $target.Count -eq 1 -and $target[0].InputMethodTips.Contains($id) -and $target[0].InputMethodTips.Count -eq 1) {
        throw 'Cannot remove Lingxi as the only keyboard for Simplified Chinese.'
    }
    $initial = Get-WinUserLanguageList
    $default = [string](Get-WinDefaultInputMethodOverride | Select-Object -ExpandProperty InputMethodTip)
    if ($Operation -in 'remove','can-remove' -and $default -eq $id) { throw 'Switch the default keyboard away from Lingxi before removing it.' }
    if ($Operation -eq 'can-remove') { exit 0 }
    $changed = $false
    try {
        if ($Operation -eq 'add') { $target[0].InputMethodTips.Add($id); $changed = $true }
        elseif ($target.Count -eq 1) { $changed = $target[0].InputMethodTips.Remove($id) }
        if ($changed) { Set-WinUserLanguageList $list -Force -WarningAction SilentlyContinue }
        if ((Snapshot (Get-WinUserLanguageList)) -cne (Snapshot $list) -or [string](Get-WinDefaultInputMethodOverride | Select-Object -ExpandProperty InputMethodTip) -cne $default) {
            throw 'Windows did not preserve the expected keyboard list and default.'
        }
        if ($Operation -eq 'remove' -and (Test-Path -LiteralPath $cache)) { Remove-Item -LiteralPath $cache -Recurse -Force }
    } catch {
        if ($changed) { Set-WinUserLanguageList $initial -Force -WarningAction SilentlyContinue }
        throw
    }
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
