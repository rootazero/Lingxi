Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$sourceRoot = Join-Path $repositoryRoot 'core\data\out'
$resourceRoot = Join-Path $repositoryRoot 'nsh\desktop\resources'
$dictionaryRoot = Join-Path $resourceRoot 'dictionaries'
$manifestPath = Join-Path $resourceRoot 'manifest.json'

New-Item -ItemType Directory -Path $dictionaryRoot -Force | Out-Null

$token = [Guid]::NewGuid().ToString('N')
$items = @(
    [ordered]@{ Name = 'base.lx'; Source = Join-Path $sourceRoot 'base.lx'; DestinationRoot = $dictionaryRoot; Manifest = $true },
    [ordered]@{ Name = 'domain.lx'; Source = Join-Path $sourceRoot 'domain.lx'; DestinationRoot = $dictionaryRoot; Manifest = $true },
    [ordered]@{ Name = 'english-words.tsv'; Source = Join-Path $sourceRoot 'english-words.tsv'; DestinationRoot = $dictionaryRoot; Manifest = $true },
    [ordered]@{ Name = 'emoji-annotations.tsv'; Source = Join-Path $sourceRoot 'emoji-annotations.tsv'; DestinationRoot = $dictionaryRoot; Manifest = $true },
    [ordered]@{ Name = 'NOTICE-english.txt'; Source = Join-Path $sourceRoot 'NOTICE-english.txt'; DestinationRoot = $resourceRoot; Manifest = $false },
    [ordered]@{ Name = 'NOTICE-emoji.txt'; Source = Join-Path $sourceRoot 'NOTICE-emoji.txt'; DestinationRoot = $resourceRoot; Manifest = $false }
)
$tempPaths = @()

function Move-TempToDestination {
    param(
        [Parameter(Mandatory = $true)][string]$TempPath,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    Move-Item -LiteralPath $TempPath -Destination $Destination -Force
}

try {
    $manifestFiles = @()
    foreach ($item in $items) {
        $source = $item.Source
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
            throw "Official dictionary is missing: $source"
        }
        $sourceLength = (Get-Item -LiteralPath $source).Length
        if ($sourceLength -eq 0) {
            throw "Official dictionary is empty: $source"
        }

        $tempPath = Join-Path $item.DestinationRoot ('.' + $item.Name + '.' + $token + '.tmp')
        $tempPaths += $tempPath
        Copy-Item -LiteralPath $source -Destination $tempPath
        $copiedLength = (Get-Item -LiteralPath $tempPath).Length
        if ($copiedLength -ne $sourceLength) {
            throw "Staged dictionary length differs from source: $($item.Name)"
        }
        $stream = [System.IO.File]::OpenRead($tempPath)
        $hasher = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hashBytes = $hasher.ComputeHash($stream)
        }
        finally {
            $stream.Dispose()
            $hasher.Dispose()
        }
        $sha256 = [System.BitConverter]::ToString($hashBytes).Replace('-', '').ToLowerInvariant()
        if ($item.Manifest) {
            $manifestFiles += [ordered]@{
                name = $item.Name
                byteLength = $copiedLength
                sha256 = $sha256
            }
        }
    }

    $manifest = [ordered]@{
        base = $manifestFiles[0]
        domain = $manifestFiles[1]
        english = $manifestFiles[2]
        emoji = $manifestFiles[3]
    }
    $manifestTemp = Join-Path $resourceRoot ('.manifest.json.' + $token + '.tmp')
    $tempPaths += $manifestTemp
    $json = ConvertTo-Json -InputObject $manifest -Depth 4
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($manifestTemp, $json + [Environment]::NewLine, $utf8NoBom)

    foreach ($item in $items) {
        $tempPath = Join-Path $item.DestinationRoot ('.' + $item.Name + '.' + $token + '.tmp')
        Move-TempToDestination -TempPath $tempPath -Destination (Join-Path $item.DestinationRoot $item.Name)
    }
    Move-TempToDestination -TempPath $manifestTemp -Destination $manifestPath

    foreach ($file in $manifestFiles) {
        Write-Output ("{0} {1} bytes {2}" -f $file.name, $file.byteLength, $file.sha256)
    }
}
finally {
    foreach ($tempPath in $tempPaths) {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force
        }
    }
}
