param(
    [Parameter(Mandatory)][ValidateSet('Baseline','After','Test')][string]$Phase,
    [string]$DictionaryRoot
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
        try { Remove-Item -LiteralPath $path -Force }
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
    Invoke-Regression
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
