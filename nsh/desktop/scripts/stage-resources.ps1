Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$resourceRoot = Join-Path $repositoryRoot 'nsh\desktop\resources'
$dictionaryRoot = Join-Path $resourceRoot 'dictionaries'
$legacyNames = @(
    'base.lx', 'domain.lx', 'seed.lx', 'lingxi_dictionary.lx',
    'english-words.tsv', 'emoji-annotations.tsv', 'emoji-search.tsv', 'levels-en.tsv',
    'aux-strokes.tsv', 'aux-strokes-metadata.json', 'aux-strokes-manifest.json',
    'wanxiang.tsv', 'wanxiang-metadata.json', 'moqi.tsv', 'moqi-metadata.json', 'table.tsv', 'dictionary-manifest.json', 'manifest.json',
    'NOTICE-base.txt', 'NOTICE-domain.txt', 'NOTICE-seed.txt', 'NOTICE-emoji.txt',
    'NOTICE-wanxiang.txt', 'NOTICE-moqi.txt',
    'NOTICE-levels-en.txt', 'NOTICE-auxiliary.txt', 'LICENSE-OFL-1.1.txt',
    'LICENSE-esdb.txt', 'LICENSE-cspell-software-terms.txt', 'LICENSE-typos.txt'
)
# These are former build outputs in the repository, never installed user resources.
foreach ($name in $legacyNames) {
    $path = Join-Path $dictionaryRoot $name
    if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force }
}
$manifest = Join-Path $resourceRoot 'manifest.json'
if (Test-Path -LiteralPath $manifest -PathType Leaf) { Remove-Item -LiteralPath $manifest -Force }
if (Test-Path -LiteralPath $resourceRoot) {
    $unexpected = @(Get-ChildItem -LiteralPath $resourceRoot -Recurse -File | Where-Object { $_.Extension -in @('.lx', '.tsv') })
    if ($unexpected.Count -gt 0) { throw "Bundled dictionaries are forbidden; use independent distribution: $($unexpected.FullName -join ', ')" }
}
Write-Output 'Dictionary bundling disabled; runtime installation uses the configuration directory dict folder.'
