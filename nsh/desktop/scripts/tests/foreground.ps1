# Run in a disposable test copy in a fresh pwsh process. Dot-source for guard tests.
[CmdletBinding()]
param([string]$Root, [string]$RunId, [ValidateSet('Default','Headless','Foreground')][string]$Phase)
$ErrorActionPreference = 'Stop'

function Assert-RunPath($Directory, $Path) {
    $base = [IO.Path]::GetFullPath($Directory).TrimEnd('\','/')
    $file = [IO.Path]::GetFullPath($Path)
    if (!$file.StartsWith($base + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'outside run root'
    }
    while ($file -and $file -ne $base) {
        if ((Test-Path -LiteralPath $file) -and ((Get-Item -Force -LiteralPath $file).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'outside run root via link'
        }
        $file = [IO.Path]::GetDirectoryName($file)
    }
}

function Assert-RunRoot($Directory, $Id) {
    if ($Id -cnotmatch '^[a-f0-9]{12}$' -or !(Test-Path -LiteralPath $Directory -PathType Container) -or
        (Split-Path $Directory -Leaf) -cne "lx$Id" -or ((Get-Item $Directory).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'invalid marker root' }
    Assert-RunPath $Directory "$Directory/origin.txt"
    $marker = @(Get-Content -LiteralPath "$Directory/origin.txt")
    if ($marker.Count -ne 2 -or $marker[0] -cne $Id -or $marker[1] -cnotmatch '^[0-9a-f]{40}$') { throw 'wrong marker' }
}

function Assert-TestReport([string[]]$Lines, [int]$Code, [string[]]$Required, [switch]$RequireBridge) {
    if ($Code -ne 0) { throw "NSH exit $Code" }
    if ($Lines -match '(^\s*[○↓]|\b[1-9]\d* skipped\b|^\s*skipped\b)') { throw 'skipped test' }
    $summary = @($Lines -match '^✓ [1-9]\d* tests?: ')
    if ($summary.Count -ne 1 -or $summary[0] -notmatch '^✓ ([1-9]\d*) tests?: \1 passed, 0 failed(?: \(.*\))?$') { throw 'invalid summary' }
    $total = [int]$Matches[1]
    $passed = @($Lines -match '^✓ .+ › ')
    if ($passed.Count -ne $total) { throw 'wrong count' }
    if ($RequireBridge -and @($passed -match '^✓ src[\\/]lib\.rs › ').Count -lt 38) { throw 'missing Rust bridge tests' }
    foreach ($name in $Required) {
        if (@($passed -match ('^✓ (NativeUi|Foreground-[\da-f-]+)\.test\.tsx › ' + [regex]::Escape($name) + ' \(')).Count -ne 1) { throw "missing or repeated $name" }
    }
}

function Initialize-TestCopy($Directory, $Id) {
    Assert-RunRoot $Directory $Id
    if (!$IsWindows -or $PSVersionTable.PSVersion.Major -lt 7 -or $env:COMPUTERNAME -ne 'WINDOWS11-VIRT' -or
        (Get-CimInstance Win32_ComputerSystemProduct).UUID -ne '27D10963-0223-4429-9805-3E5A824193F8' -or
        !(Get-NetIPAddress -IPAddress 10.10.10.45 -AddressFamily IPv4)) { throw 'wrong test VM' }
    if ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'elevated' }
    $paths = @{
        TEMP='tmp'; TMP='tmp'; HOME='home'; USERPROFILE='home'; APPDATA='roam'; LOCALAPPDATA='local'
        NSH_HOME='tools\nsh'; CARGO_HOME='cargo'; CARGO_TARGET_DIR='build'; SCCACHE_DIR='local\sccache'
    }
    foreach ($key in $paths.Keys) {
        $path = Join-Path $Directory $paths[$key]
        Assert-RunPath $Directory $path
        [void][IO.Directory]::CreateDirectory($path)
        [Environment]::SetEnvironmentVariable($key, $path)
    }
    $env:PATH = "$env:NSH_HOME\bin;$env:PATH"
    $env:CARGO_NET_OFFLINE = 'true'
    $env:RUSTUP_AUTO_INSTALL = '0'
    $env:RUSTC_WRAPPER = $env:CARGO_BUILD_RUSTC_WRAPPER = ''
    $env:LINGXI_REQUIRE_REAL_RESOURCES = '1'
    $env:LINGXI_L1_BASE = "$Directory\core\data\out\base.lx"
    $env:LINGXI_L1_DOMAIN = "$Directory\core\data\out\domain.lx"
    $desktop = "$Directory\nsh\desktop"
    Assert-RunPath $Directory $desktop
    Set-Location -LiteralPath $desktop
    if (Get-ChildItem -File -Path '*Explorer*.tsx','Foreground-*.test.tsx') { throw 'unexpected acceptance copy' }
    foreach ($item in '.nsh','Keyboard.acceptance.tsx','NativeUi.test.tsx') { Assert-RunPath $Directory "$desktop\$item" }
    Assert-RunPath $Directory "$Directory\manifest.txt"
    $manifest = Get-Content -LiteralPath "$Directory\manifest.txt"
    foreach ($entry in $manifest) {
        if ($entry -cnotmatch '^([0-9a-fA-F]{64})  \./(.+)$') { throw 'malformed manifest' }
        $digest, $relative = $Matches[1], $Matches[2]
        $file = Join-Path $Directory $relative
        Assert-RunPath $Directory $file
        if ((Get-FileHash -LiteralPath $file).Hash -ne $digest) { throw "file mismatch $relative" }
    }
    Write-Host "Verified $($manifest.Count) files for $((Get-Content "$Directory\origin.txt")[1])"
    foreach ($resource in 'base.lx','domain.lx','aux-strokes.tsv','english-words.tsv','emoji-annotations.tsv') {
        $file = "$Directory\core\data\out\$resource"
        Assert-RunPath $Directory $file
        $hash = (Get-FileHash -LiteralPath $file).Hash
        if ($manifest -notcontains "$hash  ./core/data/out/$resource") { throw "resource mismatch $resource" }
        Write-Host "$hash $file"
    }
    $exe = "$env:NSH_HOME\bin\nsh.exe"
    Assert-RunPath $Directory $exe
    if ((Get-FileHash $exe).Hash -ne '168B7B7B90958E200042FCAA034DB5E4EC73E8E81057E4D2FA455E92068560C0' -or (& $exe --version) -notlike 'nsh 0.12.0 *') { throw 'wrong NSH' }
}

function Get-NativeCases {
    @(
    'native candidate supplement overflow keeps L1 accessible',
    'native Workbench preview selects a supplement without renumbering originals',
    'native preferences keeps ten pages and scheme choices usable at 820x600',
    'native preferences keeps ten pages and scheme choices usable at 780x540',
    'native preferences resolves only its isolated file without launching Explorer',
    'native preferences resolves its isolated directory without launching Explorer',
    'native input preview opens the v toolbar and reports a missing catalog',
    'controlled Workbench keyboard respects the L1 and supplement boundary',
    'native Workbench keyboard respects the L1 and supplement boundary',
    'native L1 history and Core statistics require an owned foreground target',
    'native candidate disclosure keeps original words reachable',
    'native preview keeps expanded L1 on capture retry and clears it on focus loss',
    'collapsed preview keeps the live page and commits the visible seventh word once'
    )
}
$keyboardCase = 'foreground Win32 capture reaches both supplements and returns to L1'

if ($MyInvocation.InvocationName -eq '.') { return }
if (!$Phase) { throw 'phase required' }
Initialize-TestCopy $Root $RunId
$required = @(Get-NativeCases)
$arguments = @('test','--offline')
$copy = $null
$log = "$Root\$Phase-$([guid]::NewGuid().ToString('N')).log"
Write-Host $log
try {
    if ($Phase -eq 'Headless') { $arguments += '--target','windows','--headless','NativeUi.test.tsx' }
    if ($Phase -eq 'Foreground') {
        . "$PSScriptRoot/foreground-input.ps1" -Root $Root -RunId $RunId
        Assert-InteractiveDesktop
        $copy = "Foreground-$([guid]::NewGuid()).test.tsx"
        Copy-Item -LiteralPath Keyboard.acceptance.tsx -Destination $copy
        $arguments += '--target','windows','--foreground','NativeUi.test.tsx',$copy
        $required += $keyboardCase
    }
    & "$env:NSH_HOME\bin\nsh.exe" @arguments *> $log
    $code = $LASTEXITCODE
    $code | Set-Content "$log.exit"
    Assert-TestReport (Get-Content $log) $code $required -RequireBridge:($Phase -eq 'Default')
    Get-Content $log -Tail 1
} finally {
    if ($copy -and (Test-Path -LiteralPath $copy)) { Remove-Item -LiteralPath $copy }
}
