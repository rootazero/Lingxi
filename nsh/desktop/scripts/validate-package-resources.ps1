param([Parameter(Mandatory = $true)][string]$PackageDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$resources = Join-Path $PackageDirectory 'nsh\assets\resources'
if (Test-Path -LiteralPath $resources) {
    $forbidden = @(Get-ChildItem -LiteralPath $resources -Recurse -File | Where-Object {
        $_.Extension -in @('.lx', '.tsv') -or $_.Name -in @(
            'manifest.json', 'dictionary-manifest.json', 'aux-strokes-manifest.json', 'aux-strokes-metadata.json',
            'wanxiang-metadata.json', 'moqi-metadata.json', 'NOTICE-wanxiang.txt', 'NOTICE-moqi.txt', 'NOTICE-auxiliary.txt'
        )
    })
    if ($forbidden.Count -gt 0) {
        throw "Bundled dictionary resources are forbidden: $($forbidden.FullName -join ', ')"
    }
}
Write-Output 'Package contains no bundled dictionary resources.'
