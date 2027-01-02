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
Reject missingSupplement { Assert-TestReport $ok 0 @('sample','independent supplement 0') } 'missing'
Reject droppedBridge { Assert-TestReport $ok 0 @('sample') -RequireBridge } 'bridge'
Reject zeroCollected { Assert-TestReport @('✓ 0 tests: 0 passed, 0 failed') 0 @() } 'summary'
Reject skippedRequired { Assert-TestReport $ok 0 @('sample','missing') } 'missing'
Reject skipped { Assert-TestReport ($ok + '1 skipped') 0 @('sample') } 'skipped'
Reject nonzero { Assert-TestReport $ok 1 @('sample') } 'exit'
Reject partial { Assert-TestReport @($ok[0], '✓ 2 tests: 2 passed, 0 failed') 0 @() } 'count'

. "$PSScriptRoot/foreground-input.ps1"
$target = @{ Process=123; Created=456; Window=789; Session=2; Capture=4; Layout=0x08040804; Active=$true; Focus=$true; Safe=$true }
foreach ($case in @('wrongPid','reusedPid','wrongHwnd','inactiveSession','lostFocus','unknownInput','newCapture','changedLayout')) {
    $now = $target.Clone()
    $field = @{wrongPid='Process';reusedPid='Created';wrongHwnd='Window';inactiveSession='Active';lostFocus='Focus';unknownInput='Safe';newCapture='Capture';changedLayout='Layout'}[$case]
    $now[$field] = 0
    $driver = @{Target=$target;Stopped=$false;Sent=0}
    Reject $case { Invoke-CheckedKey $driver $now 'n' { $driver.Sent++; 2 } } 'target'
    if ($driver.Sent -ne 0 -or !$driver.Stopped) { throw $case }
}
$driver = @{Target=$target;Stopped=$false;Sent=0}
Reject partialSend { Invoke-CheckedKey $driver $target 'n' { $driver.Sent++; 1 } } 'partial'
Reject afterPartial { Invoke-CheckedKey $driver $target 'i' { $driver.Sent++; 2 } } 'stopped'
if ($driver.Sent -ne 1) { throw 'replayed' }
$driver = @{Target=$target;Stopped=$false;Sent=0}
Reject arbitrary { Invoke-CheckedKey $driver $target 'Enter' { $driver.Sent++; 2 } } 'unknown'
if ($driver.Sent) { throw 'unexpected input' }
foreach ($key in 'n','i','h','a','o','space','tab','left','right','lookup','1','2','9','0','v','repeat') {
    $driver = @{Target=$target;Stopped=$false}
    Invoke-CheckedKey $driver $target $key { param($events) [PreviewInput]::CheckBatch($events) }
}
if ([PreviewInput]::SampleLayout([IntPtr]::Zero)) { throw 'unknown layout accepted' }
if (![PreviewInput]::SampleLayout([PreviewInput]::GetKeyboardLayout(0))) { throw 'sample requires a compatible test layout' }
'PASS fixed layout and key mapping'
Reject mismatchedUp { [PreviewInput]::CheckBatch(@(78,-79)) } 'unreleased'
Reject strayUp { [PreviewInput]::CheckBatch(@(-78,-78)) } 'unreleased'
Invoke-CheckedKey $driver $target 'lookup' {
    param($events)
    if (($events -join ',') -ne '17,191,-191,-17') { throw 'wrong lookup sequence' }
    $events.Count
}
Invoke-CheckedKey $driver $target 'burst' {
    param($events)
    if (($events -join ',') -ne '78,-78,73,-73,72,-72,65,-65,79,-79') { throw 'wrong burst sequence' }
    [PreviewInput]::CheckBatch($events)
}
'PASS fixed key batches'
Assert-History @('你好') @('你好') 0
Reject emptyHistory { Assert-History @() @('你好') 0 } 'history'
Reject duplicateHistory { Assert-History @('你好','你好') @('你好') 0 } 'history'
Reject lostOnReopen { Assert-History @('你好') @() 0 } 'history'
Reject notCleared { Assert-History @('你好') @('你好') 1 } 'history'
