#Requires -Version 7
# Scoped to a disposable, manifest-checked copy. Run serially after the unmodified suites.
param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$RunId,
    [Parameter(Mandatory)][ValidateSet('Background','Independent','Simulator','Verified')][string]$Mode)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/foreground.ps1" -Root $Root -RunId $RunId
Initialize-TestCopy $Root $RunId
. "$PSScriptRoot/foreground-input.ps1" -Root $Root -RunId $RunId
if ($Mode -ne 'Background') { Assert-InteractiveDesktop }
$desktop = "$Root\nsh\desktop"
$original = @{}
$manifest = Get-Content "$Root\manifest.txt"
function Instrument($relative, $anchor, $replacement, $count = 1) {
    $file = Join-Path $Root $relative
    Assert-RunPath $Root $file
    if (!$original.ContainsKey($file)) {
        if ($manifest -notcontains "$((Get-FileHash $file).Hash)  ./$relative") { throw "modified $relative" }
        $original[$file] = [IO.File]::ReadAllBytes($file)
    }
    $source = [IO.File]::ReadAllText($file)
    if ([regex]::Matches($source,[regex]::Escape($anchor)).Count -ne $count) { throw "stale probe $anchor" }
    [IO.File]::WriteAllText($file, $source.Replace($anchor,$replacement))
}
$token = [guid]::NewGuid().ToString('N')
$test = "Foreground-$token.test.tsx"
$log = "$Root\$Mode-$token.log"
$env:LX_PREVIEW_ROOT = $Root
$env:LX_PREVIEW_RUN = $RunId
$env:LX_PREVIEW_PWSH = (Get-Process -Id $PID).Path
$driverPath = Join-Path $PSScriptRoot 'foreground-input.ps1'
Assert-RunPath $Root $driverPath
$env:LX_PREVIEW_DRIVER = $driverPath
$env:LX_PREVIEW_TOKEN = $token
$env:LX_PREVIEW_TRACE = "$Root\$Mode-$token.trace"
$data = "$desktop\.nsh\test-data\preview-$token"
Assert-RunPath $Root $data
if (Test-Path $data) { throw 'duplicate history root' }
$window = 'nsh/desktop/src/window_input.rs'
$bridge = 'nsh/desktop/src/lib.rs'
$ui = 'nsh/desktop/Workbench.tsx'
$fixture = 'nsh/desktop/AiWorkbench.fixture.tsx'
$hostSource = 'platform-only/windows/src/host.rs'
$probe = "$desktop\src\foreground_probe.rs"
$driverModule = "$desktop\ForegroundDriver.ts"
if ((Test-Path $probe) -or (Test-Path $driverModule)) { throw 'unexpected probe' }
try {
    Copy-Item -LiteralPath "$PSScriptRoot/foreground-probe.rs.in" -Destination $probe
    Instrument $bridge 'mod window_input;' 'mod window_input; mod foreground_probe;'
    Instrument $bridge 'impl Native {' @'
impl Native {
    /// Only in the test copy. The probe never supplies capture proof.
    pub fn foreground_probe(action: String) -> String { foreground_probe::step(action) }
'@
    Instrument $window 'struct InboxState {' 'struct InboxState { probe_session: u64,'
    Instrument $window 'let inbox = Arc::new(Inbox::with_active(session_active.get()));' @'
        let inbox = Arc::new(Inbox::with_active(session_active.get()));
        inbox.lock().probe_session = session;
'@
    Instrument $window 'pub(super) fn verified_capture(event:' @'
    pub(super) fn probe_hwnd() -> Option<(usize,u64)> {
        let (hwnd, weak) = PROVEN_CAPTURE.lock().ok()?.clone()?;
        let inbox = weak.upgrade()?;
        let session = inbox.lock().probe_session;
        if !verified_capture(None) || session == 0 { return None; }
        let current = PROVEN_CAPTURE.lock().ok()?;
        let (target, active) = current.as_ref()?;
        (*target == hwnd && active.ptr_eq(&weak)).then_some((hwnd,session))
    }
    pub(super) fn verified_capture(event:
'@
    Instrument $window 'pub(crate) fn verified_workbench_target(' @'
pub(crate) fn probe_hwnd() -> Option<(usize,u64)> { native::probe_hwnd() }
pub(crate) fn verified_workbench_target(
'@
    Instrument $window 'inbox.message(message, key.0, bits.0, modifiers())' @'
                    if (0x100..=0x109).contains(&message) {
                        let tag = unsafe { windows::Win32::UI::WindowsAndMessaging::GetMessageExtraInfo() }.0;
                        crate::foreground_probe::note(&format!("subclass {message:x} tag={tag} vk={} count={}", key.0, bits.0 & 0xffff));
                    }
                    inbox.message(message, key.0, bits.0, modifiers())
'@
    Instrument $window 'state.queue.extend(events);' @'
            for e in &events { crate::foreground_probe::note(&format!("in {} {} repeat={} capture={}", e.phase, e.logical_key, e.repeat, state.probe_session)); }
            state.queue.extend(events);
'@
    Instrument $window 'while let Some(event) = inbox.next().await {' @'
            while let Some(event) = inbox.next().await {
                crate::foreground_probe::note(&format!("out {} {} capture={session}", event.phase, event.logical_key));
'@
    Instrument $window 'state.focused = focused;' 'if !focused { crate::foreground_probe::blur(); } state.focused = focused;'
    Instrument $window '{ native::verified_capture(event) }' @'
    {
        let valid = native::verified_capture(event);
        if let Some(event) = event { crate::foreground_probe::note(&format!("verified {} {valid}",event.phase)); }
        valid
    }
'@
    Instrument $hostSource '#![forbid(unsafe_code)]' @'
#![forbid(unsafe_code)]
pub static PREVIEW_RECEIPTS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
'@
    Instrument $hostSource 'statistics_generation = Some(frame.generation);' @'
                        if trusted { PREVIEW_RECEIPTS.fetch_add(1, std::sync::atomic::Ordering::SeqCst); }
                        statistics_generation = Some(frame.generation);
'@
    Instrument $bridge 'self.host.process_verified_workbench_input(input).into()' @'
                let frame: DesktopSnapshotObject = self.host.process_verified_workbench_input(input).into();
                foreground_probe::note(&format!("host generation={} raw={} index={} first={} commit={} receipts={}",
                    frame.generation, frame.raw_input, frame.highlight, frame.candidates.first().map_or("-", |c| c.text.as_str()),
                    frame.commit, lingxi_windows::host::PREVIEW_RECEIPTS.load(std::sync::atomic::Ordering::SeqCst)));
                frame
'@
    Instrument $ui 'import { computed, cleanup,' @'
import { foregroundProbe } from "lingxi-desktop/native";
import { host as previewControl } from "nsh";
import { computed, cleanup,
'@
    Instrument $ui 'const Capture = props.capture ?? OwnedWindowInput;' @'
  const Capture = props.capture ?? OwnedWindowInput;
  const answer = signal("");
  const lastEvent = signal("");
  previewControl.on<{id: number; op: string}>("preview", ({id, op}) => {
    answer.set("probe/" + id + "/" + encodeURIComponent(foregroundProbe(op)));
  });
'@
    foreach ($title in '<WindowTitle title="灵犀偏好设置" showMenu />','<WindowTitle title="灵犀输入预览" />') {
        Instrument $ui $title ($title + '<Text style={{position:"absolute",fontSize:1}}>{answer()}</Text><Text style={{position:"absolute",fontSize:1}}>{lastEvent()}</Text>')
    }
    Instrument $ui 'captureKeys={[voiceShortcut()]} onKeyDown={pressVoiceKey} onKeyUp={releaseVoiceKey}
            onFocusIn={enterVoiceTarget} onFocusOut={leaveVoiceTarget}' @'
captureKeys={[voiceShortcut()]} onKeyDown={pressVoiceKey} onKeyUp={releaseVoiceKey}
            onFocusIn={() => { enterVoiceTarget(); foregroundProbe("focus"); }}
            onFocusOut={() => { foregroundProbe("blur"); leaveVoiceTarget(); }}
'@
    Instrument $ui 'handleInput(input.input);' @'
                handleInput(input.input);
                const event = `ui ${input.input.phase} session=${input.session} generation=${snapshot().generation} index=${snapshot().highlight} selected=${highlightedAi()?.token ?? "-"} commit=${committedText()}`;
                const serial = foregroundProbe(event);
                if (input.input.phase === "key_up") lastEvent.set("release/" + serial + "/" + (input.input.logicalKey === "ControlLeft" ? "ControlLeft" : "done"));
'@
    Instrument $fixture 'const directory = ' ('const directory = host.params.previewRun === "{0}" ? paths.appPath + "/.nsh/test-data/preview-{0}" : ' -f $token)
    $fake = 'nsh/desktop/Workbench.fixture.tsx'
    Instrument $fake 'import { cleanup, host,' @'
import { foregroundProbe } from "lingxi-desktop/native";
import { cleanup, host,
'@
    Instrument $fake 'function commitFrame(text: string): DesktopSnapshot {' @'
function commitFrame(text: string): DesktopSnapshot {
  foregroundProbe(`ui fixture_commit ${text} generation=${frame.generation}`);
'@
    Instrument $fake 'return commitFrame(word.text);' @'
    foregroundProbe(`ui publication ${token} generation=${generation}`);
    return commitFrame(word.text);
'@
    Instrument $fake 'promotedSelections.update(count => count + 1);' @'
    foregroundProbe(`ui primary ${token} generation=${generation}`);
    promotedSelections.update(count => count + 1);
'@
    $source = [IO.File]::ReadAllText("$PSScriptRoot/foreground-driver.ts.in").Replace('__RUN__',$token).Replace('__MODE__',$Mode)
    [IO.File]::WriteAllText($driverModule, $source)
    $cases = @($test)
    $flag = if ($Mode -eq 'Background') { '--headless' } else { '--foreground' }
    $full = $Mode -in 'Simulator','Verified'
    if ($full) {
        # Same test bodies, expectations, timers and file selection as Foreground.
        Copy-Item -LiteralPath Keyboard.acceptance.tsx -Destination $test
        $cases = @('NativeUi.test.tsx',$test)
        foreach ($name in 'NativeUi.test.tsx','WorkbenchKeyboard.fixture.ts') {
            $path = "nsh/desktop/$name"
            $native = $name -eq 'NativeUi.test.tsx'
            $import = 'import { control, previewKey, releasePreview } from "./ForegroundDriver";'
            $anchor = if ($native) { 'import { expect, open, test }' } else { 'import { expect, open }' }
            Instrument $path $anchor ($import + [Environment]::NewLine + $anchor)
            Instrument $path 'app.keyboard.press(' ('previewKey(app, ' + $native.ToString().ToLowerInvariant() + ', ') $(if ($native) {16} else {3})
            # An explicit refocus starts a new driver, even if the HWND is unchanged.
            Instrument $path 'await app.press("拼音输入框");' 'await releasePreview(app); await app.press("拼音输入框");' $(if ($native) {5} else {2})
            Instrument $path 'app.dispose();' 'try { await releasePreview(app); } finally { app.dispose(); }' $(if ($native) {10} else {1})
            if ($native) {
                Instrument $path 'await app.press("设置");' 'await releasePreview(app); await app.press("设置");' 3
                Instrument $path 'app.press("fixture-control-slash")' 'control(app, "fixture-control-slash")'
            } else {
                Instrument $path 'app.press(actions[key])' 'control(app, actions[key])'
            }
        }
    } else {
        Copy-Item -LiteralPath "$PSScriptRoot/foreground-cases.tsx.in" -Destination $test
    }
    Write-Host $log
    & "$env:NSH_HOME\bin\nsh.exe" test --offline --target windows $flag @cases *> $log
    $code = $LASTEXITCODE
    $code | Set-Content "$log.exit"
    $required = @("$Mode preview input and history","$Mode reopen and clear isolated history")
    if ($Mode -eq 'Independent') {
        $required += 'independent rapid nihao','independent toolbar focus change and repeated input','independent marked item 1','independent marked item 2'
        $required += '9','0','space','click' | ForEach-Object { "independent supplement $_" }
    }
    if ($full) { $required = @(Get-NativeCases) + $keyboardCase }
    Assert-TestReport (Get-Content $log) $code $required
    if ($Mode -eq 'Independent') {
        $reads = foreach ($stage in 'first','reopened') {
            $record = Get-Content -LiteralPath "$Root\$token-$stage.jsonl"
            if (@($record).Count -ne 1) { throw 'invalid record count' }
            ($record | ConvertFrom-Json).text
        }
        Assert-History @($reads[0]) @($reads[1]) ([int](Test-Path "$data\workbench-history-v1.jsonl"))
    }
    Get-Content $log -Tail 1
} finally {
    foreach ($file in $original.Keys) { [IO.File]::WriteAllBytes($file, $original[$file]) }
    foreach ($file in $probe,$driverModule,"$desktop\$test") { if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file } }
}
