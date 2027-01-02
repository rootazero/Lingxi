# Run from x64 Developer PowerShell. Only a cfg(test) executable loads the host.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot/../../../../..").Path
$build = Join-Path $root ('target/tsf-candidate-' + [Guid]::NewGuid().ToString('N'))
$before = @{}
foreach ($key in 'TEMP','TMP','CARGO_TARGET_DIR','LINGXI_TEST_CANDIDATE_HOST') {
    $before[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
}
$null = New-Item -ItemType Directory -Path $build
Push-Location $build
try {
    $env:TEMP = $env:TMP = $build
    $env:CARGO_TARGET_DIR = Join-Path $root 'target'
    $env:LINGXI_TEST_CANDIDATE_HOST = Join-Path $build 'host.dll'
    & cl.exe /std:c++17 /nologo /W4 /WX /EHsc /MT /LD /DNOMINMAX "$PSScriptRoot/l2-candidate-host.cpp" /Fe:host.dll /link user32.lib
    if ($LASTEXITCODE -ne 0) { throw "cl.exe exited $LASTEXITCODE" }
    foreach ($test in 'authorized_commit_once','idle_revocation_retires_visible_supplements','changed_first_row_before_dispatch_never_sends','unknown_field_never_sends','revoked_publication_cannot_commit','supplement_keyboard_commit_once','late_reply_after_timeout_focus_loss_or_revocation_is_discarded') {
        $output = & cargo test --manifest-path "$PSScriptRoot/../../Cargo.toml" --lib "runtime::tests::$test" -- --exact --nocapture 2>&1
        $code = $LASTEXITCODE
        $output | Write-Output
        if ($code -or !($output -match 'test result: ok. 1 passed; 0 failed') -or !($output -match 'native host verified')) {throw "TSF host failed $test ($code)"}
    }
} finally {
    Pop-Location
    foreach ($key in $before.Keys) { [Environment]::SetEnvironmentVariable($key, $before[$key], 'Process') }
    Remove-Item -LiteralPath $build -Recurse -Force
}
