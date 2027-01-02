param(
    [Parameter(Mandatory)][ValidateSet('Baseline','After','Test','Diagnose')][string]$Phase,
    [string]$DictionaryRoot,
    [ValidateSet('Full','Eight','Retry')][string]$Variant = 'Full'
)
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath("$PSScriptRoot\..\..\..\..")
$desktop = Join-Path $root 'nsh\desktop'
$development = Join-Path $root 'core\data\out'
if (!$DictionaryRoot) { $DictionaryRoot = $development }
$DictionaryRoot = [IO.Path]::GetFullPath($DictionaryRoot)
# Pin the two resources from the verified stable manifest for both measurements.
$hashes = [ordered]@{
    'base.lx' = '2d51d57ba6adc321a0d1dd1d989e9576d79740df2f298564182d2b8ed712b103'
    'domain.lx' = '1943355fc36172b24d3278264e46f800906b6a71db7a7f91897a1b56fce26161'
}
function Get-Sha256($path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($path)
    try { [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '') }
    finally { $stream.Dispose(); $sha.Dispose() }
}
function Confirm-Dictionaries($directory) {
    foreach ($name in $hashes.Keys) {
        $file = Join-Path $directory $name
        if (!(Test-Path $file -PathType Leaf) -or (Get-Sha256 $file) -ne $hashes[$name]) {
            Write-Output "Missing or invalid $name in $directory. Follow .github/workflows/app-build.yml: https://raw.githubusercontent.com/rootazero/Lingxi/dictionary-channel/channels/stable.json -> 2026.12.27.1 -> verify manifest_sha256, then resources[].sha256 for base.lx and domain.lx."
            exit 1
        }
    }
}
function Remove-Fixtures($logs) {
    $failures = @()
    foreach ($line in Get-Content $logs -Encoding UTF8 -ErrorAction SilentlyContinue) {
        if ($line -match 'DesktopFixture=(ai-component-\d+-\d+)\b') {
            $path = Join-Path "$desktop\.nsh\test-data" $Matches[1]
            try {
                if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
            } catch { $failures += $_ }
        }
    }
    if ($failures) { throw ($failures -join [Environment]::NewLine) }
}
function Invoke-Regression {
    $files = 'CandidateView.test.tsx','candidate/candidate-layout.test.ts','Preferences.test.tsx','NativeUi.test.tsx'
    $log = Join-Path $outputDir 'native.log'
    $process = Start-Process nsh.exe -ArgumentList (@('test','--offline') + $files) -WorkingDirectory $desktop -PassThru -Wait -NoNewWindow -RedirectStandardOutput $log -RedirectStandardError "$log.err"
    $lines = Get-Content $log,"$log.err" -Encoding UTF8
    $summary = $lines | Where-Object { $_ -match '\d+ tests: [1-9]\d* passed, 0 failed' }
    if ($process.ExitCode -ne 0 -or !$summary) { throw "Regression failed ($($process.ExitCode)), see $log and $log.err" }
    foreach ($file in $files) {
        if (!($lines -match ([regex]::Escape([IO.Path]::GetFileName($file)) + ' .+\(\d+.*s\)'))) { throw "No assertions recorded for $file" }
    }
    $summary
}
# The Win32 development host renders off screen. Timings include test-driver
# round trips to observable UI state, never physical display latency.
# Instrument private copies only. Keep the real host, five-row layout and driver sequence.
function Write-DiagnosticFixture($prefix) {
    function Replace-Once($text, $needle, $replacement) {
        if (!$text.Contains($needle) -or $text.IndexOf($needle) -ne $text.LastIndexOf($needle)) {
            throw "Diagnostic source changed: $needle"
        }
        $text.Replace($needle, $replacement)
    }
    $fixture = [IO.File]::ReadAllText("$desktop\AiWorkbench.fixture.tsx")
    $workbench = [IO.File]::ReadAllText("$desktop\Workbench.tsx")
    $view = [IO.File]::ReadAllText("$desktop\CandidateView.tsx")
    $fixture = Replace-Once $fixture './Workbench"' "./$prefix-Workbench`""
    $workbench = Replace-Once $workbench './CandidateView"' "./$prefix-CandidateView`""
    $workbench = Replace-Once $workbench 'function toggleGrid(open: boolean) {' @'
let traceStart = 0;
  function mark(stage: string, count = 0) {
    if (traceStart) console.log(`ParityExpand=${JSON.stringify({stage, count, ms: Date.now() - traceStart})}`);
  }
  function toggleGrid(open: boolean) {
    traceStart = open ? Date.now() : 0;
    mark("begin");
'@
    $workbench = Replace-Once $workbench 'const slice = current?.frame' 'mark("beforeLocal"); const slice = current?.frame'
    $workbench = Replace-Once $workbench 'const retained = lastLocal?' 'mark("afterLocal", slice?.candidates.length); const retained = lastLocal?'
    $workbench = Replace-Once $workbench '=> host.setAiFirstRow(generation, count)' '=> { mark("firstRow", count); host.setAiFirstRow(generation, count); }'
    $workbench = Replace-Once $workbench 'visibleIndices = indices;' 'visibleIndices = indices; mark("grid", indices.length);'
    if ($Variant -ne 'Retry') {
        $workbench = Replace-Once $workbench 'mark("grid", indices.length);' 'mark("grid", indices.length); traceStart = 0;'
    }
    $workbench = Replace-Once $workbench 'releaseNativeCapture(keepLocalExpansion);' 'mark("retryFailed"); releaseNativeCapture(keepLocalExpansion); mark("released"); traceStart = 0;'
    $focus = if ($Variant -eq 'Retry') { 'focusPreviewInput(); // diagnostic' } else { 'focusCompositionInput();' }
    $workbench = Replace-Once $workbench 'host.setCandidatesExpanded?.(frame.generation, open);' 'host.setCandidatesExpanded?.(frame.generation, open); mark("expanded");'
    $start = $workbench.IndexOf('function toggleGrid(')
    $end = $workbench.IndexOf('focusCompositionInput();', $start)
    if ($end -lt 0) { throw 'Missing expansion focus call' }
    $workbench = $workbench.Substring(0, $end) + 'mark("beforeFocus"); ' + $focus + "`n    mark(`"return`");" + $workbench.Substring($end + 'focusCompositionInput();'.Length)
    if ($Variant -eq 'Eight') {
        # nihao has five columns. Limit mounted cells without changing navigation or host calls.
        $view = Replace-Once $view 'of={displayedRows()}' 'of={expanded() ? displayedRows().slice(0, 2) : displayedRows()}'
        $view = Replace-Once $view 'of={row().cells}' 'of={expanded() ? row().cells.slice(0, rowIndex() === 0 ? 5 : 3) : row().cells}'
    }
    [IO.File]::WriteAllText("$desktop\$prefix.fixture.tsx", $fixture)
    [IO.File]::WriteAllText("$desktop\$prefix-Workbench.tsx", $workbench)
    [IO.File]::WriteAllText("$desktop\$prefix-CandidateView.tsx", $view)
}
function Measure-Preview {
    $probe = "DesktopParity-$([guid]::NewGuid()).test.tsx"
    $path = Join-Path $desktop $probe
    $log = Join-Path $outputDir 'preview.log'
    $source = @'
import { open, test } from "nsh/test";
test("desktop parity native preview", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  const first = "第 1 项 · 快捷键 1 · 你好";
  function secondCandidate() {
    const root = app.accessibility();
    const queue = root ? [root] : [];
    for (const node of queue) {
      if (node.label?.startsWith("第 2 项 · 快捷键 2 · ")) return node.label;
      queue.push(...node.children);
    }
    throw new Error("second candidate missing");
  }
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：中文输入", { timeout: 20000 });
    await app.keyboard.press("ctrl+shift+p");
    await app.waitFor("拼音输入框");
    for (let i = 0; i < 6; i++) {
      const mode = i === 0 ? "cold" : "warm";
      const record = (metric: string, start: number) => {
        const ms = Date.now() - start;
        console.log(`ParitySample=${JSON.stringify({mode, i, metric, ms, frame: app.layout(first)})}`);
      };
      await app.press("拼音输入框");
      for (const letter of "niha") await app.keyboard.press(letter);
      let start = Date.now();
      await app.keyboard.press("o");
      await app.waitFor(first);
      record("first", start);
      await app.waitFor("展开更多候选");
      start = Date.now();
      await app.press("展开更多候选");
      await app.waitFor("收起候选");
      record("expand", start);
      await app.press("拼音输入框");
      if (!app.accessibility(first)?.selected) throw new Error("first candidate not selected");
      const second = secondCandidate();
      start = Date.now();
      await app.keyboard.press("Tab");
      await app.waitUntil(() => app.accessibility(second)?.selected === true);
      record("move", start);
      await app.keyboard.press("Escape");
      await app.waitUntil(() => !app.shows(first));
    }
  } finally { app.dispose(); }
});
'@
    $samples = @()
    $mode = 'cold'
    try {
        if ($Phase -eq 'Diagnose') {
            $prefix = $probe.Replace('.test.tsx','')
            Write-DiagnosticFixture $prefix
            $source = $source.Replace('./AiWorkbench.fixture.tsx', "./$prefix.fixture.tsx")
            $source = $source.Replace('await app.press("展开更多候选");', 'await app.press("展开更多候选"); const pressMs = Date.now() - start;')
            $expected = if ($Variant -eq 'Eight') { 8 } else { 25 }
            $driver = @'
      const totalMs = Date.now() - start;
      record("expand", start);
      const root = app.accessibility();
      const nodes = root ? [root] : [];
      let mounted = 0;
      for (const node of nodes) {
        if (/^第 \d+ 项 · /.test(node.label ?? "")) mounted++;
        nodes.push(...node.children);
      }
      console.log("ParityDriver=" + JSON.stringify({i, pressMs, totalMs, mounted}));
      if (mounted !== EXPECTED) throw new Error("Unexpected expanded candidate count: " + mounted);
'@
            $source = $source.Replace('record("expand", start);', $driver.Replace('EXPECTED', [string]$expected))
        }
        [IO.File]::WriteAllText($path, $source)
        $process = Start-Process nsh.exe -WorkingDirectory $desktop -ArgumentList @('test','--offline','--target','windows','--headless','--fps','-v',$probe) -PassThru -Wait -NoNewWindow -RedirectStandardOutput $log -RedirectStandardError "$log.err"
        $lines = Get-Content $log,"$log.err" -Encoding UTF8
        foreach ($line in $lines) {
            if ($line -match 'ParitySample=(\{.*\})') {
                $sample = $Matches[1] | ConvertFrom-Json
                $samples += $sample
                if ($sample.mode -eq 'cold' -and $sample.metric -eq 'move') { $mode = 'warm' }
            } elseif ($line -match 'nsh::fps .* mem ([0-9.]+) MB') {
                $samples += [pscustomobject]@{ mode = $mode; metric = 'memory'; mb = [double]$Matches[1] }
            }
        }
        $actions = @($samples | Where-Object metric -ne 'memory')
        $complete = $process.ExitCode -eq 0 -and ($lines -match '1 test: 1 passed, 0 failed') -and $actions.Count -eq 18
        if ($Phase -eq 'Diagnose') {
            $complete = $complete -and @($lines -match 'ParityDriver=').Count -eq 6 -and @($lines -match 'ParityExpand=.*"stage":"afterLocal"').Count -eq 6
        }
        "Win32 offscreen, niha + o, expand, Tab. Driver round trips, not display latency. Exit=$($process.ExitCode) complete=$complete"
        'Cold = first composition in a fresh host. Warm = next five. Memory split at first move. Nearest-rank percentiles.'
        if (!$complete) { Write-Warning "Incomplete native preview. See $log.err" }
        $samples | ConvertTo-Json -Depth 4 | Set-Content "$outputDir\samples.json" -Encoding UTF8
        foreach ($mode in 'cold','warm') {
            foreach ($metric in 'first','expand','move','memory') {
                $unit = if ($metric -eq 'memory') { 'mb' } else { 'ms' }
                $values = @($samples | Where-Object { $_.mode -eq $mode -and $_.metric -eq $metric } | Select-Object -ExpandProperty $unit | Sort-Object)
                if (!$values.Count) { "$mode $metric n=0 missing; see preview.log.err"; continue }
                $percentiles = foreach ($p in 50,95,99) { "P$p=$($values[[math]::Ceiling($values.Count*$p/100)-1])" }
                "$mode $metric $unit n=$($values.Count) $percentiles max=$($values[-1])"
            }
        }
        foreach ($axis in 'x','y') {
            $positions = @($actions | Where-Object frame | ForEach-Object { $_.frame.$axis })
            if (!$positions.Count) { "Missing first-cell $axis"; continue }
            $bounds = $positions | Measure-Object -Minimum -Maximum
            "First-cell $axis n=$($positions.Count) range=$($bounds.Minimum)..$($bounds.Maximum) logical points"
        }
        if (!$complete) { throw "Preview incomplete. See $log.err" }
    } finally {
        try {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
            if ($Phase -eq 'Diagnose') { Get-ChildItem $desktop -Filter "$prefix*.tsx" | Remove-Item -Force }
        }
        finally { Remove-Fixtures @($log,"$log.err") }
    }
}
$temporaryRoot = (New-Item -ItemType Directory -Path "$root\.parity-$([guid]::NewGuid())").FullName
Write-Output "TemporaryRoot=$temporaryRoot"
$env:TEMP = $env:TMP = $temporaryRoot
$env:CARGO_TARGET_DIR = "$root\target"
$env:CARGO_BUILD_JOBS = '2'
$copied = @()
try {
    Confirm-Dictionaries $DictionaryRoot
    if ($Phase -eq 'Test') { return }
    # developmentDictionaryPaths always reads core/data/out. Never overwrite local resources.
    if (!(Test-Path $development)) { New-Item -ItemType Directory $development | Out-Null }
    foreach ($name in $hashes.Keys) {
        $target = Join-Path $development $name
        if (!(Test-Path $target)) {
            [IO.File]::Copy((Join-Path $DictionaryRoot $name), $target)
            $copied += $target
        }
    }
    Confirm-Dictionaries $development
    $outputDir = (New-Item -ItemType Directory -Path "$root\graphify-out\parity-$Phase-$(Get-Date -Format yyyyMMdd-HHmmss-fff)" -Force).FullName
    Write-Output "Evidence=$outputDir"
    $env:APPDATA = (New-Item -ItemType Directory "$temporaryRoot\appdata").FullName
    if ($Phase -ne 'Diagnose') { Invoke-Regression } else { "Diagnostic only: $Variant" }
    Measure-Preview | Tee-Object -FilePath "$outputDir\summary.txt"
} finally {
    $failures = @()
    try {
        if ($outputDir) { Remove-Fixtures @("$outputDir\native.log","$outputDir\native.log.err") }
    } catch { $failures += $_ }
    foreach ($path in $copied) {
        try { Remove-Item -LiteralPath $path -Force }
        catch { $failures += $_ }
    }
    try { Remove-Item -LiteralPath $temporaryRoot -Recurse -Force }
    catch { $failures += $_ }
    if ($failures) { throw ($failures -join [Environment]::NewLine) }
}
