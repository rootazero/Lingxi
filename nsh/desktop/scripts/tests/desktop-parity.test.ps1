$ErrorActionPreference = 'Stop'
$entry = Join-Path $PSScriptRoot 'desktop-parity.ps1'
$root = [IO.Path]::GetFullPath("$PSScriptRoot\..\..\..\..")
$temporaryRoot = Join-Path $root ('.parity-test-' + [guid]::NewGuid())
$oldTemp, $oldTmp = $env:TEMP, $env:TMP
function Assert-True($condition, $message) { if (!$condition) { throw $message } }
function MissingDictionary {
    Assert-True (Test-Path $entry) 'MissingDictionary: desktop-parity.ps1 entry missing'
    $output = & powershell.exe -NoProfile -File $entry -Phase Test -DictionaryRoot "$temporaryRoot\missing" 2>&1
    $exitCode = $LASTEXITCODE
    Assert-True ($exitCode -ne 0 -and "$output" -match 'base.lx.*stable.json') 'MissingDictionary: expected preparation instructions'
    'PASS MissingDictionary'
}
function CleanupOnFailure {
    Set-Content "$temporaryRoot\base.lx" 'corrupt'
    $output = & powershell.exe -NoProfile -File $entry -Phase Test -DictionaryRoot $temporaryRoot 2>&1
    $exitCode = $LASTEXITCODE
    $created = @($output | Where-Object { $_ -like 'TemporaryRoot=*' })
    Assert-True ($exitCode -ne 0 -and $created.Count -eq 1 -and "$output" -match 'invalid base.lx') 'CleanupOnFailure: failure after setup required'
    $temporaryRoot = $created[0].Substring('TemporaryRoot='.Length)
    Assert-True (!(Test-Path $temporaryRoot)) 'CleanupOnFailure: temporary directory survived'
    'PASS CleanupOnFailure'
}
function StableCases {
    $cases = Get-Content "$PSScriptRoot\candidate-parity.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    $six = $cases | Where-Object id -eq width398Six
    $eight = $cases | Where-Object id -eq eightPlusTwo
    Assert-True ($six.expected.columns -eq 6) 'width398Six'
    Assert-True (($eight.expected.numbers.collapsed[-2,-1] -join ',') -eq '9,0') 'eightPlusTwo collapsed'
    Assert-True (($eight.expected.numbers.expanded -join ',') -eq '1,2,3,4,5,6,7,8') 'eightPlusTwo expanded'
    foreach ($size in 5..8) { foreach ($slots in 1..2) { foreach ($count in 0..2) {
        Assert-True (@($cases | Where-Object { $_.pageSize -eq $size -and $_.slots -eq $slots -and $_.ai.Count -eq $count }).Count -gt 0) "Missing $size/$slots/$count"
    } } }
    foreach ($width in 280,398,520,640,800) { Assert-True ($width -in $cases.width) "Missing width $width" }
    Assert-True (($cases.id | Sort-Object -Unique).Count -eq $cases.Count) 'Duplicate case id'
    foreach ($case in $cases) {
        $used = $columns = 0
        foreach ($item in $case.local) {
            $used += $item.width
            if ($columns -eq $case.pageSize -or ($columns -and $used -gt [math]::Min($case.width,$case.workWidth))) { break }
            $columns++
        }
        Assert-True ($columns -eq $case.expected.columns -and $case.expected.rows.Count -le 5) $case.id
    }
    'PASS StableCases'
}
try {
    $env:TEMP = $env:TMP = (New-Item -ItemType Directory -Path $temporaryRoot).FullName
    MissingDictionary
    CleanupOnFailure
    StableCases
} finally {
    $env:TEMP, $env:TMP = $oldTemp, $oldTmp
    Remove-Item $temporaryRoot -Recurse -Force
}
