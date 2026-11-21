[CmdletBinding()]
param(
    [switch]$Offline,
    [string]$PythonPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$corpusRoot = Join-Path $repositoryRoot 'core\tools\corpus'
$rawRoot = Join-Path $repositoryRoot 'core\data\raw'
$outRoot = Join-Path $repositoryRoot 'core\data\out'
$sourcesPath = Join-Path $corpusRoot 'sources.toml'
$evidenceRoot = if ([string]::IsNullOrWhiteSpace($env:LX_TASK1_EVIDENCE_ROOT)) {
    'C:\Temp\lingxi-nsh-english-emoji-20261114'
} else {
    [System.IO.Path]::GetFullPath($env:LX_TASK1_EVIDENCE_ROOT)
}

New-Item -ItemType Directory -Path $evidenceRoot -Force | Out-Null
$stagedRawRoot = Join-Path $evidenceRoot ('verified-raw-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stagedRawRoot | Out-Null

function Invoke-Checked {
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

function Assert-PinnedSource {
    param(
        [Parameter(Mandatory = $true)][string]$Needle,
        [Parameter(Mandatory = $true)][string]$Label
    )

    $sourceText = Get-Content -LiteralPath $sourcesPath -Raw
    if ($sourceText.IndexOf($Needle, [System.StringComparison]::Ordinal) -lt 0) {
        throw "Pinned source definition for $Label is not the expected repository definition."
    }
}

function Assert-FileHash {
    param([string]$Path, [string]$ExpectedSha256, [string]$Label)

    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
    if ($actual -ne $ExpectedSha256) {
        throw "$Label SHA256 mismatch: expected $ExpectedSha256, got $actual"
    }
    $length = (Get-Item -LiteralPath $Path).Length
    Write-Output "$Label SHA256 $actual ($length bytes)"
}

function Copy-PinnedGitBlob {
    param(
        [string]$Source,
        [string]$Revision,
        [string]$Path,
        [string]$ExpectedSha256,
        [string]$Label
    )

    $gitDir = Join-Path $rawRoot "$Source\.git"
    if (-not (Test-Path -LiteralPath $gitDir -PathType Container)) {
        throw "$Label pinned Git cache is unavailable at '$gitDir'. Supply a local repository with the objects for $Revision."
    }
    $destination = Join-Path $stagedRawRoot "$Source\$Path"
    New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = (Get-Command -Name 'git' -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $start.WorkingDirectory = Split-Path -Parent $gitDir
    $start.Arguments = "--no-replace-objects --no-lazy-fetch --git-dir=.git cat-file blob ${Revision}:$Path"
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::Start($start)
    try {
        $stderr = $process.StandardError.ReadToEndAsync()
        # Stream raw bytes directly: PowerShell 5.1 redirection is text-based.
        $file = [System.IO.File]::Open($destination, [System.IO.FileMode]::CreateNew)
        try { $process.StandardOutput.BaseStream.CopyTo($file) }
        finally { $file.Dispose() }
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) {
            throw "$Label pinned Git blob ${Revision}:$Path unavailable in '$gitDir': $($stderr.GetAwaiter().GetResult().Trim())"
        }
    }
    finally {
        $process.Dispose()
    }
    Assert-FileHash -Path $destination -ExpectedSha256 $ExpectedSha256 -Label "$Label ${Revision}:$Path"
}

function Copy-PinnedFile {
    param([string]$Url, [string]$Path, [string]$ExpectedSha256, [string]$Label)

    $cache = Join-Path $rawRoot $Path
    $destination = Join-Path $stagedRawRoot $Path
    New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
    if (Test-Path -LiteralPath $cache -PathType Leaf) {
        [System.IO.File]::Copy($cache, $destination)
    } elseif ($Offline) {
        throw "$Label verified input is unavailable in offline mode at '$cache'."
    } else {
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $destination
    }
    Assert-FileHash -Path $destination -ExpectedSha256 $ExpectedSha256 -Label $Label
}

$esdbRevision = '1e5b7d3a72f47a71da5d28686c1dd4b397178485'
$typosRevision = 'b41eb62e9a8096c9ba6636e2365d3f56018a203c'
Assert-PinnedSource -Needle "revision = `"$esdbRevision`"" -Label 'ESDB'
Assert-PinnedSource -Needle "revision = `"$typosRevision`"" -Label 'typos'
Assert-PinnedSource -Needle '65f28f9681c3ad24947357769e7f593aea3bec12' -Label 'CSpell'

Copy-PinnedGitBlob -Source 'esdb' -Revision $esdbRevision -Path 'data/scowl-pre.txt' `
    -ExpectedSha256 'a5fe3f11682a6ab9d31f2ea2a185833b1a01be7af83409c671bd0756a870f6c7' -Label 'ESDB'
$typosFiles = [ordered]@{
    'words.csv' = '9f527a304e4ea717a4dc1b6fc5f3a4d50b8c872f17792097e28422bb595226db'
    'english.csv' = 'eab3104d73a2bfd289e2e9c207e42edb4931aa8e5b0083341ef95198298ac334'
    'allowed.csv' = '7e840247d3bf54e763a3ed77087aed8821ca6ad468ca59addc7d670da508e9f0'
}
foreach ($name in $typosFiles.Keys) {
    Copy-PinnedGitBlob -Source 'typos' -Revision $typosRevision -Path "crates/typos-dict/assets/$name" `
        -ExpectedSha256 $typosFiles[$name] -Label 'typos'
}

$cspellBase = 'https://raw.githubusercontent.com/streetsidesoftware/cspell-dicts/65f28f9681c3ad24947357769e7f593aea3bec12/dictionaries/software-terms/dict'
$cspellFiles = [ordered]@{
    'softwareTerms.txt' = 'b616ed2bc243ec526737c34478e1ccd6552527707398343ba40dd00ca81f5ffd'
    'software-tools.txt' = '7bde41e829aae803bc0ae3e9d51fd232e080c04837043f127e47b33594f82029'
    'networkingTerms.txt' = 'ee74deb04d179b2baa79b0de7c39c1971cf80fde6551ab3c11151820b95cc6a1'
    'webServices.txt' = 'c8662aad00c2ed7bd5d4af79ef78cb29f2d9ed7ea506c7f682f61a939cf5dc89'
    'computing-acronyms.txt' = '3654d7893d7803ec3682c9ffa19a0bff092e4cb6d4caef7d41804c37e3baf18a'
}
foreach ($name in $cspellFiles.Keys) {
    Copy-PinnedFile -Url "$cspellBase/$name" -Path "cspell-software-terms\$name" `
        -ExpectedSha256 $cspellFiles[$name] -Label "CSpell $name"
}

$unicodeFiles = [ordered]@{
    'cldr-zh.xml' = @('https://raw.githubusercontent.com/unicode-org/cldr/release-47/common/annotations/zh.xml', '06b289e1b563199df2e2c51ab93ca8a3780a57a7ee82f4600828936c8323af0d')
    'cldr-en.xml' = @('https://raw.githubusercontent.com/unicode-org/cldr/release-47/common/annotations/en.xml', 'b33e2e88ed2fb8c438c1efa9747b9d845e8d7d74ef0c32342a805c0f46fdd7ec')
    'emoji-test.txt' = @('https://www.unicode.org/Public/emoji/15.1/emoji-test.txt', 'd876ee249aa28eaa76cfa6dfaa702847a8d13b062aa488d465d0395ee8137ed9')
}
foreach ($name in $unicodeFiles.Keys) {
    Copy-PinnedFile -Url $unicodeFiles[$name][0] -Path "unicode\$name" `
        -ExpectedSha256 $unicodeFiles[$name][1] -Label "Unicode $name"
}

if ($Offline -or $PythonPath) {
    if (-not $PythonPath) { $PythonPath = Join-Path $corpusRoot '.venv\Scripts\python.exe' }
    if (-not (Test-Path -LiteralPath $PythonPath -PathType Leaf)) {
        throw "Existing corpus Python executable not found at '$PythonPath'. Supply it via -PythonPath."
    }
    $corpusExecutable = (Resolve-Path -LiteralPath $PythonPath).ProviderPath
    $pythonArguments = @('-B', '-m', 'corpus.cli')
} else {
    $uv = Get-Command -Name 'uv' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $uv) {
        throw 'uv was not found on PATH; the existing corpus CLI is required.'
    }
    $corpusExecutable = $uv.Source
    $pythonArguments = @('run', '--directory', $corpusRoot, 'python', '-B', '-m', 'corpus.cli')
}
New-Item -ItemType Directory -Path $outRoot -Force | Out-Null
Write-Output "Verified corpus input stage: $stagedRawRoot"
Invoke-Checked -FilePath $corpusExecutable -WorkingDirectory $corpusRoot -ArgumentList ($pythonArguments + @(
    'lexicon', 'english', '--raw', $stagedRawRoot, '--out', (Join-Path $outRoot 'english-words.tsv'),
    '--typos-out', (Join-Path $outRoot 'english-typos.tsv'), '--report', (Join-Path $evidenceRoot 'english-report.md'), '--format', 'v2'
))
Invoke-Checked -FilePath $corpusExecutable -WorkingDirectory $corpusRoot -ArgumentList ($pythonArguments + @(
    'lexicon', 'emoji', '--raw', $stagedRawRoot, '--overrides', (Join-Path $repositoryRoot 'core\assets\emoji\emoji-overrides.tsv'),
    '--search-aliases', (Join-Path $repositoryRoot 'core\assets\emoji\search-aliases.tsv'), '--symbols', (Join-Path $repositoryRoot 'core\assets\emoji\symbols.tsv'),
    '--out', (Join-Path $outRoot 'emoji-annotations.tsv'), '--search-out', (Join-Path $outRoot 'emoji-search.tsv'),
    '--notice', (Join-Path $outRoot 'NOTICE-emoji.txt')
))

$englishNotice = @(
    'Lingxi English resource',
    '',
    'Generated by the existing corpus lexicon english CLI in v2 format.',
    'Sources: ESDB 1e5b7d3a72f47a71da5d28686c1dd4b397178485 (MIT), CSpell software terms 65f28f9681c3ad24947357769e7f593aea3bec12 (MIT), typos b41eb62e9a8096c9ba6636e2365d3f56018a203c (MIT).',
    'Retain the complete source license texts below with the packaged resource.',
    '',
    '==== esdb LICENSE ====',
    [regex]::Replace((Get-Content -LiteralPath (Join-Path $repositoryRoot 'core\assets\licenses\esdb\LICENSE') -Raw).TrimEnd(), '[ \t]+(?=\r?\n|$)', ''),
    '',
    '==== cspell-software-terms LICENSE ====',
    [regex]::Replace((Get-Content -LiteralPath (Join-Path $repositoryRoot 'core\assets\licenses\cspell-software-terms\LICENSE') -Raw).TrimEnd(), '[ \t]+(?=\r?\n|$)', ''),
    '',
    '==== typos LICENSE ====',
    [regex]::Replace((Get-Content -LiteralPath (Join-Path $repositoryRoot 'core\assets\licenses\typos\LICENSE') -Raw).TrimEnd(), '[ \t]+(?=\r?\n|$)', '')
) -join [Environment]::NewLine
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $outRoot 'NOTICE-english.txt'), $englishNotice + [Environment]::NewLine, $utf8NoBom)

$resourceChecks = @(
    [ordered]@{ Name = 'english-words.tsv'; Header = '# lingxi-english-resource-v2'; MaxBytes = 16 * 1024 * 1024 },
    [ordered]@{ Name = 'emoji-annotations.tsv'; Header = '# lingxi-emoji-resource-v1'; MaxBytes = 8 * 1024 * 1024 }
)
foreach ($check in $resourceChecks) {
    $path = Join-Path $outRoot $check.Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Generated resource is missing: $path" }
    $bytes = [System.IO.File]::ReadAllBytes($path)
    if ($bytes.Length -eq 0 -or $bytes.Length -gt $check.MaxBytes) { throw "Generated resource size is invalid: $path ($($bytes.Length) bytes)" }
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    if (-not $text.StartsWith($check.Header, [System.StringComparison]::Ordinal)) { throw "Generated resource header is invalid: $path" }
    $count = @($text.Split("`n") | Where-Object { $_ -and -not $_.StartsWith('#') }).Count
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
    Write-Output "$($check.Name): $count entries, $($bytes.Length) bytes, SHA256 $hash"
}
foreach ($name in @('NOTICE-english.txt', 'NOTICE-emoji.txt')) {
    $path = Join-Path $outRoot $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Generated notice is missing: $path" }
    $noticeHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
    Write-Output "${name}: $path ($noticeHash)"
}
