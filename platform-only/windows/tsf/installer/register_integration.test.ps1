# Run elevated in 64-bit Windows PowerShell with MSVC installed. No COM server or account setup.
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Requires a 64-bit process.' }
$tip = [guid]::NewGuid().ToString('B').ToUpperInvariant()
$profile = [guid]::NewGuid().ToString('B').ToUpperInvariant()
$keys = "HKLM:\Software\Microsoft\CTF\TIP\$tip", "HKCU:\Software\Microsoft\CTF\TIP\$tip"
$profileKey = "$($keys[0])\LanguageProfile\0x00000804\$profile"
if ($keys | Where-Object { Test-Path -LiteralPath $_ }) { throw 'Test identifier already registered.' }

function Get-GuidInitializer([guid]$Id) {
    $hex = $Id.ToString('N')
    $tail = (0..7 | ForEach-Object { '0x' + $hex.Substring(16 + $_ * 2, 2) }) -join ','
    return "{0x$($hex.Substring(0,8)),0x$($hex.Substring(8,4)),0x$($hex.Substring(12,4)),{$tail}}"
}
function Assert-NoLanguageEntry {
    foreach ($language in Get-WinUserLanguageList) {
        if ($language.InputMethodTips -like "*$tip*") { throw 'Unexpected test keyboard in language list.' }
    }
}
function Invoke-Registration([string]$Action, [string]$Value, [string]$Expected = '') {
    $arguments = @($Action)
    if ($Value) { $arguments += $Value }
    $output = @(& $exe @arguments) -join "`n"
    if ($LASTEXITCODE -ne 0 -or $output -cne $Expected) {
        throw "$Action $Value exit=$LASTEXITCODE output=$output expected=$Expected"
    }
    "PASS $Action $Value output=$output"
}

$work = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$exe = Join-Path $work 'register.exe'
New-Item -ItemType Directory $work | Out-Null
Push-Location $work
try {
    "Temporary TIP=$tip profile=$profile"
    $source = Get-Content -LiteralPath "$PSScriptRoot\register.cpp" -Raw
    foreach ($name in 'tip','profile') {
        $pattern = "(?m)^constexpr (CLSID|GUID) $name = .+;"
        if ([regex]::Matches($source, $pattern).Count -ne 1) { throw "Cannot isolate $name" }
        $id = Get-Variable $name -ValueOnly
        $source = $source -creplace $pattern, ('constexpr $1 ' + $name + ' = ' + (Get-GuidInitializer $id) + ';')
    }
    Set-Content register.cpp $source -Encoding UTF8
    $vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    Set-Content build.cmd "@call `"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul`r`n@cl /nologo /std:c++17 /W4 /WX /utf-8 /EHsc /MT register.cpp ole32.lib uuid.lib" -Encoding ascii
    & cmd /c build.cmd
    if ($LASTEXITCODE) { throw "Build failed ($LASTEXITCODE)" }
    Assert-NoLanguageEntry
    Invoke-Registration snapshot '' 0
    Invoke-Registration install "$env:windir\notepad.exe"
    Invoke-Registration snapshot '' 7
    Invoke-Registration verify
    if (!(Test-Path -LiteralPath $profileKey)) { throw 'Profile missing after install.' }
    Assert-NoLanguageEntry
    # Simulate a legacy keyboard with only the keyboard category.
    Invoke-Registration restore 6
    Invoke-Registration snapshot '' 1
    Invoke-Registration sync 1 6
    Invoke-Registration snapshot '' 7
    Invoke-Registration verify
    Invoke-Registration restore 6
    Invoke-Registration snapshot '' 1
    if (!(Test-Path -LiteralPath $profileKey)) { throw 'Profile lost during restore.' }
    Invoke-Registration sync 1 6
    Invoke-Registration remove
    Invoke-Registration snapshot '' 0
    if (Test-Path -LiteralPath $profileKey) { throw 'Profile left after remove.' }
    Invoke-Registration remove
    Invoke-Registration snapshot '' 0
} finally {
    try {
        foreach ($key in $keys) {
            if (Test-Path -LiteralPath $key) { Remove-Item -LiteralPath $key -Force -Recurse }
        }
        if ($keys | Where-Object { Test-Path -LiteralPath $_ }) { throw 'Test registration cleanup failed.' }
        Assert-NoLanguageEntry
        'PASS temporary TIP keys absent and no user language entry'
    } finally {
        Pop-Location
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}
