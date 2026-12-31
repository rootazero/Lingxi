param([string]$SignedTsfPayload)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$desktopRoot = Join-Path $repositoryRoot 'nsh\desktop'
$stageResourcesScript = Join-Path $desktopRoot 'scripts\stage-resources.ps1'

function Invoke-ExternalCommand {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$ArgumentList,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory
    )

    Push-Location -LiteralPath $WorkingDirectory
    try {
        & $FilePath @ArgumentList
        if ($LASTEXITCODE -ne 0) {
            throw "$FilePath $($ArgumentList -join ' ') failed with exit code $LASTEXITCODE."
        }
    }
    finally {
        Pop-Location
    }
}

$dictionaryChannelUrl = $env:LINGXI_DICTIONARY_CHANNEL_URL
$dictionaryChannel = $null
if ([string]::IsNullOrWhiteSpace($dictionaryChannelUrl) -or
    -not [Uri]::TryCreate($dictionaryChannelUrl, [UriKind]::Absolute, [ref]$dictionaryChannel) -or
    $dictionaryChannel.Scheme -ne 'https') {
    throw 'Set LINGXI_DICTIONARY_CHANNEL_URL to the published HTTPS dictionary channel before packaging.'
}
$noKeyboard = 'This installer is built without the Lingxi system keyboard and cannot upgrade an installation that has it. ' +
    'Pass -SignedTsfPayload to include the keyboard.'
if (-not $SignedTsfPayload) { Write-Warning $noKeyboard }
if (-not (Get-Command -Name 'openssl' -CommandType Application -ErrorAction SilentlyContinue)) {
    throw 'openssl was not found on PATH. Add OpenSSL to PATH for the Windows TLS regression test.'
}

$cargoCommand = Get-Command -Name 'cargo' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $cargoCommand) {
    throw 'cargo was not found on PATH. Install Rust and Cargo before building.'
}

$nshCommand = Get-Command -Name 'nsh' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$nshPath = $null
if ($null -ne $nshCommand) {
    $nshPath = $nshCommand.Source
}
if ($null -eq $nshPath) {
    if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        throw 'nsh was not found on PATH and LOCALAPPDATA is not set, so the standard nsh location cannot be used.'
    }
    $nshPath = Join-Path $env:LOCALAPPDATA 'nsh\bin\nsh.exe'
}
if (-not (Test-Path -LiteralPath $nshPath -PathType Leaf)) {
    throw "nsh was not found on PATH or at the standard install location: $nshPath"
}
$innoCommand = Get-Command -Name 'ISCC.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $innoCommand) {
    throw 'ISCC.exe was not found on PATH. Add the Inno Setup 6 compiler to PATH before building the Windows installer.'
}

$payload = $null
if ($SignedTsfPayload) {
    $payload = (Resolve-Path -LiteralPath $SignedTsfPayload).Path
    $signer = $null
    foreach ($name in 'lingxi_windows_tsf.dll', 'lingxi-tsf-register.exe') {
        $signature = Get-AuthenticodeSignature -LiteralPath (Join-Path $payload $name)
        if ($signature.Status -ne 'Valid' -or ($signer -and $signer -ne $signature.SignerCertificate.Thumbprint)) {
            throw "Invalid or inconsistent TSF signature: $name"
        }
        $signer = $signature.SignerCertificate.Thumbprint
    }
}

& $stageResourcesScript

# The host regressions load full dictionaries; the debug profile makes these tests several times slower.
Invoke-ExternalCommand -FilePath $cargoCommand.Source -WorkingDirectory $repositoryRoot -ArgumentList @(
    'test', '--release', '--manifest-path', 'platform-only/windows/Cargo.toml'
)
Invoke-ExternalCommand -FilePath $nshPath -WorkingDirectory $desktopRoot -ArgumentList @('check')
Invoke-ExternalCommand -FilePath $nshPath -WorkingDirectory $desktopRoot -ArgumentList @('test')
$appManifest = Get-Content -LiteralPath (Join-Path $desktopRoot 'nsh.json') -Raw | ConvertFrom-Json
$packageName = $appManifest.name
$outputDirectory = Join-Path $desktopRoot '.nsh\out'
$packageDirectory = Join-Path $outputDirectory $packageName
$installerPath = Join-Path $outputDirectory "$packageName-setup.exe"
Invoke-ExternalCommand -FilePath $nshPath -WorkingDirectory $desktopRoot -ArgumentList @('package', '--target', 'windows')

# NSH compiles its fixed per-user installer; do not leave it as the Lingxi deliverable.
if (Test-Path -LiteralPath $installerPath -PathType Leaf) { Remove-Item -LiteralPath $installerPath }
$recipe = Join-Path $outputDirectory "$packageName.iss"
$expectedExecutable = Join-Path $packageDirectory ($packageName + '.exe')
if (-not (Test-Path -LiteralPath $expectedExecutable -PathType Leaf)) {
    throw "Packaging completed but the expected executable is absent: $expectedExecutable"
}

& (Join-Path $desktopRoot 'scripts\validate-package-resources.ps1') -PackageDirectory $packageDirectory

& (Join-Path $desktopRoot 'scripts\configure-windows-installer.ps1') -RecipePath $recipe -TsfPayload $payload
Invoke-ExternalCommand -FilePath $innoCommand.Source -WorkingDirectory $outputDirectory -ArgumentList @('/Q', "/O$outputDirectory", $recipe)
$installer = Get-Item -LiteralPath $installerPath -ErrorAction SilentlyContinue
if ($null -eq $installer -or $installer.PSIsContainer -or $installer.Length -eq 0) {
    throw "Inno Setup did not produce a fresh Windows installer: $installerPath"
}

$packageExecutable = Get-Item -LiteralPath $expectedExecutable
Write-Output "Package path: $($packageExecutable.DirectoryName)"
Write-Output "Package executable: $($packageExecutable.FullName)"
Write-Output "Windows installer: $installerPath"
Write-Output 'Package dictionaries: independently installed beside config.json'
if ($payload) { Write-Output "System keyboard: included, signed by $signer" } else { Write-Warning $noKeyboard }
