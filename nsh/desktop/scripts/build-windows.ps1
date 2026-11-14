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

& $stageResourcesScript

Invoke-ExternalCommand -FilePath $cargoCommand.Source -WorkingDirectory $repositoryRoot -ArgumentList @(
    'test', '--manifest-path', 'platform-only/windows/Cargo.toml'
)
Invoke-ExternalCommand -FilePath $nshPath -WorkingDirectory $desktopRoot -ArgumentList @('check')
Invoke-ExternalCommand -FilePath $nshPath -WorkingDirectory $desktopRoot -ArgumentList @('test')
Invoke-ExternalCommand -FilePath $nshPath -WorkingDirectory $desktopRoot -ArgumentList @('package', '--target', 'windows')

$appManifest = Get-Content -LiteralPath (Join-Path $desktopRoot 'nsh.json') -Raw | ConvertFrom-Json
$packageName = $appManifest.name
$packageDirectory = Join-Path $desktopRoot ".nsh\out\$packageName"
$expectedExecutable = Join-Path $packageDirectory ($packageName + '.exe')
if (-not (Test-Path -LiteralPath $expectedExecutable -PathType Leaf)) {
    throw "Packaging completed but the expected executable is absent: $expectedExecutable"
}

$packagedDictionaryRoot = Join-Path $packageDirectory 'nsh\assets\resources\dictionaries'
foreach ($dictionary in @('base.lx', 'domain.lx', 'english-words.tsv', 'emoji-annotations.tsv')) {
    $packagedDictionary = Join-Path $packagedDictionaryRoot $dictionary
    if (-not (Test-Path -LiteralPath $packagedDictionary -PathType Leaf)) {
        throw "Packaging completed but the required dictionary is absent: $packagedDictionary"
    }
}

foreach ($notice in @('NOTICE-english.txt', 'NOTICE-emoji.txt')) {
    $packagedNotice = Join-Path $packageDirectory "nsh\assets\resources\$notice"
    if (-not (Test-Path -LiteralPath $packagedNotice -PathType Leaf)) {
        throw "Packaging completed but the supplemental resource notice is absent: $packagedNotice"
    }
}
$packagedManifest = Join-Path $packageDirectory 'nsh\assets\resources\manifest.json'
if (-not (Test-Path -LiteralPath $packagedManifest -PathType Leaf)) {
    throw "Packaging completed but the resource manifest is absent: $packagedManifest"
}

$packageExecutable = Get-Item -LiteralPath $expectedExecutable
Write-Output "Package path: $($packageExecutable.DirectoryName)"
Write-Output "Package executable: $($packageExecutable.FullName)"
Write-Output "Package dictionaries: $packagedDictionaryRoot"
