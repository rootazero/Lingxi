$ErrorActionPreference = 'Stop'
$entry = Join-Path $PSScriptRoot 'desktop-parity.ps1'
$root = [IO.Path]::GetFullPath("$PSScriptRoot\..\..\..\..")
$temporaryRoot = Join-Path $root ('.parity-test-' + [guid]::NewGuid())
$oldTemp, $oldTmp = $env:TEMP, $env:TMP
function Assert-True($condition, $message) { if (!$condition) { throw $message } }
$locators = @('FEATURE_LOCATOR.md','docs/reference/FEATURE_LOCATOR.md')
function LocatorTargetsExist {
    $missingPaths = @(foreach ($relative in $locators) {
        $file = Join-Path $root $relative
        foreach ($link in [regex]::Matches([IO.File]::ReadAllText($file), '\]\(([^)#]+)(?:#[^)]*)?\)')) {
            $path = $link.Groups[1].Value
            if ($path -match '^[a-z]+:') { continue }
            if (!(Test-Path -LiteralPath (Join-Path (Split-Path $file) $path))) { "$relative -> $path" }
        }
    })
    Assert-True ($missingPaths.Count -eq 0) "LocatorTargetsExist: $missingPaths"
    'PASS LocatorTargetsExist'
}
function PanelSettingsHaveSingleOwner {
    foreach ($relative in ($locators + 'docs/reference/desktop-preferences.md')) {
        $section = ''
        $keys = @()
        foreach ($line in [IO.File]::ReadAllLines((Join-Path $root $relative))) {
            if ($line -match '^## ') { $section = $line }
            if ($line -match '本地候选数|AI 补充候选数|page_size|l2_replacement_slots') {
                Assert-True ($section -match '^## (?:2 )?候选窗口$') "PanelSettingsHaveSingleOwner: $relative $section"
                $keys += [regex]::Matches($line, 'page_size|l2_replacement_slots') | ForEach-Object { $_.Value }
            }
        }
        Assert-True (($keys | Sort-Object) -join ',' -eq 'l2_replacement_slots,page_size') "PanelSettingsHaveSingleOwner: $relative $keys"
    }
    'PASS PanelSettingsHaveSingleOwner'
}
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
function LockedCleanup {
    # Exercise the real finally block in a private tree with two empty resources.
    $sandbox = Join-Path $temporaryRoot 'locked'
    $scripts = New-Item -ItemType Directory -Path "$sandbox\nsh\desktop\scripts\tests" -Force
    $copy = Join-Path $scripts.FullName 'desktop-parity.ps1'
    $emptyHash = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
    (Get-Content $entry -Raw -Encoding UTF8) -replace '[a-f0-9]{64}', $emptyHash | Set-Content $copy -Encoding UTF8
    foreach ($name in 'base.lx','domain.lx') { [IO.File]::WriteAllBytes("$sandbox\$name", @()) }
    $state = @{}
    function Start-Process {
        $state.temp = $env:TEMP
        $state.fixtures = "$desktop\.nsh\test-data"
        foreach ($id in 'ai-component-1-1','ai-component-1-2') {
            New-Item -ItemType Directory -Path "$($state.fixtures)\$id" -Force | Out-Null
            Add-Content "$outputDir\native.log" "DesktopFixture=$id"
        }
        $state.fixture = [IO.File]::Create("$($state.fixtures)\ai-component-1-1\busy")
        $state.dictionary = [IO.File]::Open("$development\base.lx", 'Open', 'Read', 'None')
        throw 'Stop after obtaining exclusive handles'
    }
    $saved = $env:TEMP, $env:TMP, $env:APPDATA, $env:CARGO_TARGET_DIR, $env:CARGO_BUILD_JOBS
    try {
        try { & $copy -Phase Baseline -DictionaryRoot $sandbox | Out-Null } catch { $failure = $_ }
        Assert-True ($state.fixture -and $state.dictionary -and $failure) 'LockedCleanup: expected deletion failure'
        Assert-True ("$failure" -match 'busy' -and "$failure" -match 'base\.lx') 'LockedCleanup: both deletion errors must be reported'
        Assert-True (!(Test-Path $state.temp)) 'LockedCleanup: temporary root survived'
        Assert-True (!(Test-Path "$sandbox\core\data\out\domain.lx")) 'LockedCleanup: unlocked dictionary survived'
        Assert-True (!(Test-Path "$($state.fixtures)\ai-component-1-2")) 'LockedCleanup: unlocked fixture survived'
        'PASS LockedCleanup'
    } finally {
        if ($state.fixture) { $state.fixture.Dispose() }
        if ($state.dictionary) { $state.dictionary.Dispose() }
        $env:TEMP, $env:TMP, $env:APPDATA, $env:CARGO_TARGET_DIR, $env:CARGO_BUILD_JOBS = $saved
    }
}
function ExpansionDiagnostics {
    # Fail the driver after copying. Even failed diagnostics must leave the actual fixture untouched.
    $sandbox = Join-Path $temporaryRoot 'diagnose'
    $scripts = New-Item -ItemType Directory -Path "$sandbox\nsh\desktop\scripts\tests" -Force
    $copy = Join-Path $scripts.FullName 'desktop-parity.ps1'
    $emptyHash = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
    (Get-Content $entry -Raw -Encoding UTF8) -replace '[a-f0-9]{64}', $emptyHash | Set-Content $copy -Encoding UTF8
    foreach ($name in 'base.lx','domain.lx') { [IO.File]::WriteAllBytes("$sandbox\$name", @()) }
    $files = 'AiWorkbench.fixture.tsx','Workbench.tsx','CandidateView.tsx'
    foreach ($name in $files) { Copy-Item "$root\nsh\desktop\$name" "$sandbox\nsh\desktop" }
    function Start-Process {
        $sources = (Get-ChildItem $desktop -Filter 'DesktopParity-*.tsx' | Get-Content -Raw -Encoding UTF8) -join ' '
        Assert-True ($sources.Contains('ParityExpand=') -and $sources.Contains('pressMs')) 'missing stage markers'
        $expected = if ($Variant -eq 'Eight') { 8 } else { 25 }
        Assert-True ($sources.Contains("mounted !== $expected")) 'missing accessible cell count'
        Assert-True ($sources.Contains('app.accessibility(second)?.selected === true') -and $sources.Contains('!app.shows(first)')) 'missing navigation or dismissal assertion'
        Assert-True ($sources.Contains('row().cells.slice(') -eq ($Variant -eq 'Eight')) 'incorrect cell limit'
        Assert-True ($sources.Contains('focusCompositionInput(); // diagnostic') -eq ($Variant -eq 'NoRetry')) 'incorrect capture control'
        throw 'diagnostic driver stopped'
    }
    $saved = $env:TEMP, $env:TMP, $env:APPDATA, $env:CARGO_TARGET_DIR, $env:CARGO_BUILD_JOBS
    try {
        foreach ($variant in 'Full','Eight','NoRetry') {
            $failure = $null
            try { & $copy -Phase Diagnose -Variant $variant -DictionaryRoot $sandbox | Out-Null } catch { $failure = $_ }
            Assert-True ("$failure" -eq 'diagnostic driver stopped') "ExpansionDiagnostics: $variant $failure"
            Assert-True (!(Get-ChildItem "$sandbox\nsh\desktop\DesktopParity-*")) 'diagnostic source survived'
        }
        foreach ($name in $files) {
            Assert-True ([IO.File]::ReadAllText("$sandbox\nsh\desktop\$name") -ceq [IO.File]::ReadAllText("$root\nsh\desktop\$name")) "changed $name"
        }
        'PASS ExpansionDiagnostics'
    } finally { $env:TEMP, $env:TMP, $env:APPDATA, $env:CARGO_TARGET_DIR, $env:CARGO_BUILD_JOBS = $saved }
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
    LocatorTargetsExist
    PanelSettingsHaveSingleOwner
    MissingDictionary
    CleanupOnFailure
    LockedCleanup
    StableCases
    ExpansionDiagnostics
} finally {
    $env:TEMP, $env:TMP = $oldTemp, $oldTmp
    Remove-Item $temporaryRoot -Recurse -Force
}
