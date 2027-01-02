# Run with pwsh -NoProfile -File foreground.tests.ps1. Never sends input.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/foreground.ps1"
function Reject($case, [scriptblock]$operation, $reason) {
    try { & $operation } catch {
        if ($_.Exception.Message -notlike "*$reason*") { throw }
        "PASS $case"
        return
    }
    throw "$case unexpectedly succeeded"
}
$tempRoot = Join-Path $env:TEMP ('lx' + [guid]::NewGuid().ToString('N').Substring(0,12))
$run = (Split-Path $tempRoot -Leaf).Substring(2)
$null = New-Item -ItemType Directory $tempRoot
try {
    @('another-run',('a' * 40)) | Set-Content "$tempRoot/origin.txt"
    Reject wrongMarker { Assert-RunRoot $tempRoot $run } 'marker'
    @($run,('a' * 40)) | Set-Content "$tempRoot/origin.txt"
    Assert-RunRoot $tempRoot $run
    Reject outsideRoot { Assert-RunPath $tempRoot "$tempRoot/../lx-other" } 'outside'
    Reject prefixSibling { Assert-RunPath $tempRoot "$tempRoot-backup" } 'outside'
} finally { Remove-Item -LiteralPath $tempRoot -Recurse }
$ok = @('✓ NativeUi.test.tsx › sample (1ms)', '✓ 1 test: 1 passed, 0 failed (1ms)')
Assert-TestReport $ok 0 @('sample')
Reject zeroCollected { Assert-TestReport @('✓ 0 tests: 0 passed, 0 failed') 0 @() } 'summary'
Reject skippedRequired { Assert-TestReport $ok 0 @('sample','missing') } 'missing'
Reject skipped { Assert-TestReport ($ok + '1 skipped') 0 @('sample') } 'skipped'
Reject nonzero { Assert-TestReport $ok 1 @('sample') } 'exit'
Reject partial { Assert-TestReport @($ok[0], '✓ 2 tests: 2 passed, 0 failed') 0 @() } 'count'
