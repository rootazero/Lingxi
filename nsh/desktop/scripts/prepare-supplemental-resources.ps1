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

New-Item -ItemType Directory -Path $rawRoot -Force | Out-Null
New-Item -ItemType Directory -Path $outRoot -Force | Out-Null
New-Item -ItemType Directory -Path $evidenceRoot -Force | Out-Null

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

function Ensure-GitSource {
    param(
        [Parameter(Mandatory = $true)][string]$Directory,
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$Revision,
        [Parameter(Mandatory = $true)][string]$Label
    )

    try {
        if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
            Invoke-Checked -FilePath 'git' -WorkingDirectory $rawRoot -ArgumentList @(
                'clone', '--filter=blob:none', '--no-checkout', $Url, $Directory
            )
        }
        $actual = (& git -C $Directory rev-parse HEAD).Trim()
        if ($actual -ne $Revision) {
            Invoke-Checked -FilePath 'git' -WorkingDirectory $Directory -ArgumentList @(
                'fetch', '--depth=1', 'origin', $Revision
            )
        }
        Invoke-Checked -FilePath 'git' -WorkingDirectory $Directory -ArgumentList @(
            'checkout', '--detach', $Revision
        )
        $actual = (& git -C $Directory rev-parse HEAD).Trim()
        if ($actual -ne $Revision) {
            throw "$Label revision mismatch: expected $Revision, got $actual"
        }
        Write-Output "$Label revision $actual ($Url)"
    }
    catch {
        # GitHub's archive endpoint carries the same immutable commit when git's
        # Schannel transport is unavailable. The extracted tree is still used by
        # the existing generator only after the pinned archive is downloaded.
        $archive = Join-Path $rawRoot ("$Label-$Revision.zip")
        $archiveUrl = $Url.Replace('.git', "/archive/$Revision.zip")
        Invoke-WebRequest -UseBasicParsing -Uri $archiveUrl -OutFile $archive
        $extractRoot = Join-Path $rawRoot ("$Label-archive-$Revision")
        if (Test-Path -LiteralPath $extractRoot) { Remove-Item -LiteralPath $extractRoot -Recurse -Force }
        Expand-Archive -LiteralPath $archive -DestinationPath $extractRoot -Force
        $tree = Get-ChildItem -LiteralPath $extractRoot -Directory | Select-Object -First 1
        if ($null -eq $tree) { throw "$Label archive did not contain a source tree" }
        if (Test-Path -LiteralPath $Directory) { Remove-Item -LiteralPath $Directory -Recurse -Force }
        Move-Item -LiteralPath $tree.FullName -Destination $Directory
        Remove-Item -LiteralPath $archive -Force
        Write-Output "$Label source acquired from immutable archive $archiveUrl"
    }
}

function Download-HashedFile {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$ExpectedSha256,
        [Parameter(Mandatory = $true)][string]$Label
    )

    $parent = Split-Path -Parent $Destination
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
    if (-not (Test-Path -LiteralPath $Destination -PathType Leaf)) {
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Destination
    }
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $Destination).Hash.ToLowerInvariant()
    if ($actual -ne $ExpectedSha256.ToLowerInvariant()) {
        throw "$Label SHA256 mismatch: expected $ExpectedSha256, got $actual"
    }
    Write-Output "$Label SHA256 $actual ($Url)"
}

Assert-PinnedSource -Needle 'revision = "1e5b7d3a72f47a71da5d28686c1dd4b397178485"' -Label 'ESDB'
Assert-PinnedSource -Needle 'revision = "b41eb62e9a8096c9ba6636e2365d3f56018a203c"' -Label 'typos'
Assert-PinnedSource -Needle '65f28f9681c3ad24947357769e7f593aea3bec12' -Label 'CSpell'

Ensure-GitSource `
    -Directory (Join-Path $rawRoot 'esdb') `
    -Url 'https://github.com/en-wl/wordlist.git' `
    -Revision '1e5b7d3a72f47a71da5d28686c1dd4b397178485' `
    -Label 'ESDB'
Ensure-GitSource `
    -Directory (Join-Path $rawRoot 'typos') `
    -Url 'https://github.com/crate-ci/typos.git' `
    -Revision 'b41eb62e9a8096c9ba6636e2365d3f56018a203c' `
    -Label 'typos'

$cspellBase = 'https://raw.githubusercontent.com/streetsidesoftware/cspell-dicts/65f28f9681c3ad24947357769e7f593aea3bec12/dictionaries/software-terms/dict'
$cspellFiles = [ordered]@{
    'softwareTerms.txt' = 'b616ed2bc243ec526737c34478e1ccd6552527707398343ba40dd00ca81f5ffd'
    'software-tools.txt' = '7bde41e829aae803bc0ae3e9d51fd232e080c04837043f127e47b33594f82029'
    'networkingTerms.txt' = 'ee74deb04d179b2baa79b0de7c39c1971cf80fde6551ab3c11151820b95cc6a1'
    'webServices.txt' = 'c8662aad00c2ed7bd5d4af79ef78cb29f2d9ed7ea506c7f682f61a939cf5dc89'
    'computing-acronyms.txt' = '3654d7893d7803ec3682c9ffa19a0bff092e4cb6d4caef7d41804c37e3baf18a'
}
foreach ($name in $cspellFiles.Keys) {
    Download-HashedFile `
        -Url "$cspellBase/$name" `
        -Destination (Join-Path $rawRoot "cspell-software-terms\$name") `
        -ExpectedSha256 $cspellFiles[$name] `
        -Label "CSpell $name"
}

$unicodeFiles = [ordered]@{
    'cldr-zh.xml' = @('https://raw.githubusercontent.com/unicode-org/cldr/release-47/common/annotations/zh.xml', '06b289e1b563199df2e2c51ab93ca8a3780a57a7ee82f4600828936c8323af0d')
    'cldr-en.xml' = @('https://raw.githubusercontent.com/unicode-org/cldr/release-47/common/annotations/en.xml', 'b33e2e88ed2fb8c438c1efa9747b9d845e8d7d74ef0c32342a805c0f46fdd7ec')
    'emoji-test.txt' = @('https://www.unicode.org/Public/emoji/15.1/emoji-test.txt', 'd876ee249aa28eaa76cfa6dfaa702847a8d13b062aa488d465d0395ee8137ed9')
}
foreach ($name in $unicodeFiles.Keys) {
    Download-HashedFile `
        -Url $unicodeFiles[$name][0] `
        -Destination (Join-Path $rawRoot "unicode\$name") `
        -ExpectedSha256 $unicodeFiles[$name][1] `
        -Label "Unicode $name"
}

$uv = Get-Command -Name 'uv' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $uv) {
    throw 'uv was not found on PATH; the existing corpus CLI is required.'
}
$pythonArguments = @('run', '--directory', $corpusRoot, 'python', '-m', 'corpus.cli')
Invoke-Checked -FilePath $uv.Source -WorkingDirectory $repositoryRoot -ArgumentList ($pythonArguments + @(
    'lexicon', 'english', '--raw', (Join-Path $rawRoot '.'), '--out', (Join-Path $outRoot 'english-words.tsv'),
    '--typos-out', (Join-Path $outRoot 'english-typos.tsv'), '--report', (Join-Path $evidenceRoot 'english-report.md'), '--format', 'v2'
))
Invoke-Checked -FilePath $uv.Source -WorkingDirectory $repositoryRoot -ArgumentList ($pythonArguments + @(
    'lexicon', 'emoji', '--raw', (Join-Path $rawRoot '.'), '--overrides', (Join-Path $repositoryRoot 'core\assets\emoji\emoji-overrides.tsv'),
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
