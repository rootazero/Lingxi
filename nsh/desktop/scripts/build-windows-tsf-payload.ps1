param(
    [Parameter(Mandatory = $true)][string]$OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$manifest = Join-Path $repositoryRoot 'platform-only\windows\tsf\Cargo.toml'
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path -LiteralPath $output) {
    throw "Choose a new TSF build directory; refusing to reuse: $output"
}
$compiler = Get-Command cl.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $compiler -or $env:VSCMD_ARG_TGT_ARCH -ne 'x64') {
    throw 'Run this script from an x64 Visual Studio Developer shell with the Windows SDK installed.'
}
$cargo = (Get-Command cargo -CommandType Application | Select-Object -First 1).Source
$null = New-Item -Path $output -ItemType Directory
$targetDirectory = Join-Path $output 'cargo-target'
$targetTriple = 'x86_64-pc-windows-msvc'
$payload = Join-Path $output 'payload'

# Cargo runs inside the repository so that rust-toolchain.toml selects the compiler.
Push-Location -LiteralPath $repositoryRoot
try {
    # A fresh Cargo target avoids taking a DLL from another checkout or from
    # a previous diagnostic build. Build without the local-diagnostic feature.
    & $cargo build --locked --release --manifest-path $manifest --target-dir $targetDirectory --target $targetTriple --lib
    if ($LASTEXITCODE -ne 0) { throw "TSF build failed with exit code $LASTEXITCODE." }
}
finally {
    Pop-Location
}

Push-Location -LiteralPath $output
try {
    $registrarSource = Join-Path (Split-Path $manifest) 'installer\register.cpp'
    & $compiler.Source /nologo /std:c++17 /W4 /WX /EHsc /MT $registrarSource /Fe:lingxi-tsf-register.exe ole32.lib uuid.lib
    if ($LASTEXITCODE -ne 0) { throw "TSF registrar build failed with exit code $LASTEXITCODE." }
}
finally {
    Pop-Location
}

$null = New-Item -Path $payload -ItemType Directory
$binaryPaths = @(
    (Join-Path $targetDirectory "$targetTriple\release\lingxi_windows_tsf.dll")
    (Join-Path $output 'lingxi-tsf-register.exe')
)
foreach ($source in $binaryPaths) {
    $name = [IO.Path]::GetFileName($source)
    $staged = Join-Path $payload $name
    Copy-Item -LiteralPath $source -Destination $staged
    $hash = (Get-FileHash -LiteralPath $staged -Algorithm SHA256).Hash
    if ($hash -ne (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash) {
        throw "Staged TSF artifact does not match the just-built file: $name"
    }
    Write-Output "Unsigned SHA-256 $hash  $name"
}
Write-Output "TSF payload: $payload"
