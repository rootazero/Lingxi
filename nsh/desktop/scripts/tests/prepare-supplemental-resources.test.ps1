param(
    [Parameter(Mandatory = $true)][string]$EvidenceRoot,
    [Parameter(Mandatory = $true)][string]$PythonPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$prepare = Join-Path $PSScriptRoot '..\prepare-supplemental-resources.ps1'
# Never run an older script that might acquire sources or provision Python.
$parameters = (Get-Command -Name $prepare).Parameters
if (-not $parameters.ContainsKey('Offline') -or -not $parameters.ContainsKey('PythonPath')) {
    throw 'Resource preparation must expose -Offline and -PythonPath for a side-effect-bounded probe.'
}
$PythonPath = (Resolve-Path -LiteralPath $PythonPath).ProviderPath
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$probe = Join-Path $EvidenceRoot ('provenance-' + [Guid]::NewGuid().ToString('N'))
$copy = Join-Path $probe 'repository'
$probeRaw = Join-Path $copy 'core\data\raw'
$probeOut = Join-Path $copy 'core\data\out'
$probePrepare = Join-Path $copy 'nsh\desktop\scripts\prepare-supplemental-resources.ps1'
$previousEvidence = $env:LX_TASK1_EVIDENCE_ROOT
$esdbFile = 'esdb\data\scowl-pre.txt'
$typosFiles = @('words.csv', 'english.csv', 'allowed.csv') | ForEach-Object { "typos\crates\typos-dict\assets\$_" }
$gitFiles = @($esdbFile) + $typosFiles

function Copy-ProbeFile([string]$RelativePath) {
    $destination = Join-Path $copy $RelativePath
    New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $root $RelativePath) -Destination $destination -Recurse -Force
}

function Assert-PrepareFails([string]$ExpectedMessage) {
    try {
        & $probePrepare -Offline -PythonPath $PythonPath
    }
    catch {
        if ($_.Exception.Message -notlike "*$ExpectedMessage*") { throw }
        if (@(Get-ChildItem -LiteralPath $probeOut -File -ErrorAction SilentlyContinue).Count -ne 0) {
            throw 'Failed provenance check wrote generated output.'
        }
        Write-Output "Rejected: $($_.Exception.Message)"
        return
    }
    throw "Expected preparation failure: $ExpectedMessage"
}

try {
    $env:LX_TASK1_EVIDENCE_ROOT = Join-Path $probe 'evidence'
    Copy-ProbeFile 'nsh\desktop\scripts\prepare-supplemental-resources.ps1'
    Copy-ProbeFile 'core\tools\corpus\sources.toml'
    foreach ($relative in @('core\tools\corpus\corpus', 'core\assets\emoji', 'core\assets\licenses', 'core\data\raw\cspell-software-terms', 'core\data\raw\unicode')) {
        Copy-ProbeFile $relative
    }
    foreach ($file in $gitFiles) { Copy-ProbeFile "core\data\raw\$file" }
    Assert-PrepareFails 'ESDB pinned Git cache is unavailable'

    foreach ($source in @('esdb', 'typos')) {
        Copy-ProbeFile "core\data\raw\$source\.git"
        # The pinned objects must still work when HEAD does not resolve at all.
        [IO.File]::WriteAllText((Join-Path $probeRaw "$source\.git\HEAD"), "ref: refs/heads/provenance-test-unborn`n")
    }
    $cspell = Join-Path $probeRaw 'cspell-software-terms'
    $pinnedText = Join-Path $cspell 'softwareTerms.txt'
    $originalText = [IO.File]::ReadAllBytes($pinnedText)
    [IO.File]::WriteAllText($pinnedText, "unverifiedcontent`n")
    Assert-PrepareFails 'CSpell softwareTerms.txt SHA256 mismatch'
    [IO.File]::WriteAllBytes($pinnedText, $originalText)

    $canary = 'quxyzcanaryword'
    $extraText = Join-Path $cspell 'unexpected.txt'
    [IO.File]::WriteAllText($extraText, "$canary`n")
    $untrustedPaths = @($extraText, (Join-Path $probeRaw 'esdb\.git\HEAD'), (Join-Path $probeRaw 'typos\.git\HEAD'))
    foreach ($file in $gitFiles) {
        $workingFile = Join-Path $probeRaw $file
        [IO.File]::WriteAllText($workingFile, "$canary`r`n")
        $untrustedPaths += $workingFile
    }
    $rawBefore = Get-FileHash -LiteralPath $untrustedPaths -Algorithm SHA256
    & $probePrepare -Offline -PythonPath $PythonPath
    $rawAfter = Get-FileHash -LiteralPath $untrustedPaths -Algorithm SHA256
    if (Compare-Object $rawBefore $rawAfter -Property Path, Hash) { throw 'Preparation modified a raw input.' }
    $englishOut = Join-Path $probeOut 'english-words.tsv'
    if (Select-String -LiteralPath $englishOut -SimpleMatch $canary -Quiet) { throw 'Unpinned text reached generated English.' }
    $stages = @(Get-ChildItem -LiteralPath $env:LX_TASK1_EVIDENCE_ROOT -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'unicode') })
    if ($stages.Count -ne 1) { throw 'Expected one complete input stage.' }
    $cspellFiles = @('computing-acronyms.txt', 'networkingTerms.txt', 'software-tools.txt', 'softwareTerms.txt', 'webServices.txt')
    $stagedText = @(Get-ChildItem -LiteralPath (Join-Path $stages[0].FullName 'cspell-software-terms') -File)
    if (Compare-Object $cspellFiles $stagedText.Name) { throw 'The corpus input stage did not contain exactly the five pinned CSpell files.' }
    Write-Output "Passed: 4 modified Git inputs and 2 unborn HEADs ignored; 1 extra CSpell text file ignored; 5 pinned CSpell files staged; raw files unchanged. Evidence: $probe"
}
finally {
    $env:LX_TASK1_EVIDENCE_ROOT = $previousEvidence
}
