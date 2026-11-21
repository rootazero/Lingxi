# Windows modes and platform keys verification — 2026-11-14

Status: **fix-round-4 Shift-prefix correction validated; current package URL/email punctuation matrix is 12/12 PASS; Milestone B remains incomplete at mandatory layout, physical keyboard F, accessibility, pixel, startup, and unresolved broader input gates**.

## Identity and reused validation

Worktree: `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity`. The package was built from source revision `b144a0227c3f5120a2e59a05ecabe3911bc72d04`; the docs fix head is `1e139d29c03625265731c9a85e80ae0ec7739072`.

EXE: 66,254,336 bytes, SHA-256 `969f94c5f1968c53e8688baf5a50e7614402aeb74609dc97155364c256074bbe`. UI bundle `nsh/bundle.nshc`: 35,073 bytes, SHA-256 `26b0d42f3bc1b94e240df4d8b9e1d6f83185d7209b5de76a69f007f38a4602bb`. ZIP: 76,490,696 bytes, SHA-256 `0e0a85034192cb84413b2c17eb0b660160757db86d9ff299dd1a97f87d65a0ff`; 11 non-directory payloads and 168,499,333 uncompressed bytes were hash checked. Identity: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-package-identity.json`; fix-round launch binding: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-binding-index.json`.

Because the package source did not change, canonical evidence is reused: Windows cargo all-targets 91 passed/0 failed, NSH check passed, NSH test 88/88 passed, release build/package exit 0. `l1_perf` had 201 release samples with P50/P95/P99/max `1.207300/1.358200/1.808400/1.882100 ms` for `WindowsHost::process_key` plus owned snapshot, excluding NSH rendering. Logs are in `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/`.

The actual UI entry is `nsh/desktop/App.tsx`; `nsh/desktop/Preferences.tsx` exposes all four settings: `inputModeSwitchKey`, `chinesePunctuationMode`, `englishPunctuationMode`, and `smartPunctuationEnabled`.

## Settings/configuration proof

Command: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-settings.ps1`; exit 0. Machine record: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-settings-pass3/settings.json`.

The helper used child-only `ProcessStartInfo.UseShellExecute=false`, fresh child APPDATA, owned HWND and 192-DPI context. It wrote config with `UTF8Encoding(false)`, asserted BOM-free bytes `7B-0D-0A`, parsed the JSON, and used actual clickable-point mouse events after foreground ownership checks. Four launches recorded UTC/PID/HWND binding; package EXE and UI bundle identity were included on every run.

Assertions passed for Control, Caps Lock, disabled, Chinese halfwidth, English fullwidth, and smart punctuation Off. Each assertion compared expected value to both visible UI state and disk state and checked sentinel `fix1-preserve-me`. Restart and explicit `重新读取配置` restored exact nondefaults: disabled, halfwidth, fullwidth, smart Off. A valid BOM-free JSON numeric `inputModeSwitchKey: 7` produced the production type error `配置加载失败：configuration JSON is invalid: invalid type: integer \`7\`, expected a string at line 3 column 28`, with no BOM/syntax line-1 error. Swapping `config.json` to a directory then applying Control produced runtime Control plus `已生效但未保存：configuration I/O failed: 拒绝访问。 (os error 5)`; restoring the file and reloading recovered Shift/fullwidth/halfwidth/smart On.

## Native release behavior

Command: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-semantic.ps1`; exit 0. Record: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-semantic/semantic.json`. Six asserted cases passed at PID 9384, HWND 8323404, client 2400×1600 at 192 DPI: isolated Shift mode flip and direct `abc`, shifted uppercase with Chinese remaining available, Control+A pass-through, Caps observation with restoration, Chinese `nihao`/raw Enter/comma, and Preferences capture/restore.

The reusable current-release controls record `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/native-controls/parent-final-l1-controls.json` passed 6/6 with 21 screenshots: full-pinyin raw Enter once, digit and Space once, page-two local digit, raw Xiaohe commit and digit once, orientation/show-Pinyin, and learning pause/resume. Its Xiaohe observation retained raw `nihc` submission while displaying decoded `你好`. All these events were synthetic OS injection through a verified owned HWND.

The preserved rich record is retained at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/phase-a-rich/phase-a-rich.json`. Its old direct-English PASS is reclassified as inconclusive because the observed state was Chinese encoding `abc` with candidates. The valid narrow observations are Chinese `nihao` plus fullwidth comma → `你好，`, synthetic Shift → English direct `abc`, and direct URL/date/quote strings in English. Errata: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-rich-errata.json`.

## Width, long-path, and error screenshots

Command: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-width.ps1`; exit 0. Record: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-width/task4-native-long-corrected.json`.

The same release payload was copied to a deliberate long path and launched with isolated APPDATA. At 192 DPI, the owned window produced actual PNGs at:

| Logical target | Physical client | Physical outer | Result |
| --- | --- | --- | --- |
| 1000×800 | 2000×1600 | 2026×1671 | dictionary and real save-error PNG |
| 640×800 | 1280×1600 | 1306×1671 | dictionary and real save-error PNG |

Screenshots are under `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix1-width/screenshots/`. Each dictionary capture displayed the long `base.lx` resource path and `词条：600000 · 键数：434942`; each error capture displayed `已生效但未保存：configuration I/O failed: 拒绝访问。 (os error 5)`. These are visual width/error/resource checks, not pixel-performance measurements.

## Alternate layout boundary

Read-only inventory found active zh-CN HKL `0x8040804`. Registry inspection found `00000409 → KBDUS.DLL` and `00000407 → KBDGR.DLL`; neither was loaded or active. The owned release probe recorded active HKL `0x8040804` before and after, and unactivated `ToUnicodeEx` returned zero/empty text. Evidence: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/phase-b-layout-2/phase-b-layout.json`.

No `LoadKeyboardLayout`, `ActivateKeyboardLayout`, activation flags, profile edit, HKCU/HKLM mutation, global layout change, code injection, SDK, or `WM_CHAR` injection was used. The alternate-layout gate is **BLOCKED/INCOMPLETE** under the approved safety boundary; registered HKLs do not prove active translation, and Unicode injection would not be claimed as OS layout translation. Official API references are retained in the detailed report.

## Open gates

- Physical keyboard F remains open; all automated key input was synthetic OS injection.
- Full Preferences Tab/Space/Enter accessibility acceptance remains open.
- Historical renderer pixel P95 remains `63.6063/33.0539/32.2648 ms` against `≤20 ms`.
- Startup I/O remains unmeasured.
- Mac C–F is unavailable in this Windows-only task and remains a future milestone gate.
- Full smart punctuation matrix, unknown/dead-key/IME pass-through, and additional modifier conflict cases remain bounded follow-up work and are not promoted to PASS.

## Fix-round-2 bounded evidence

Round 2 reused the unchanged package and canonical validation listed above. No product source, core, C ABI, SDK, generated source, dependency, resource, layout, or global keyboard setting changed. The current EXE/UI identity remained `969f94c5f1968c53e8688baf5a50e7614402aeb74609dc97155364c256074bbe` / `26b0d42f3bc1b94e240df4d8b9e1d6f83185d7209b5de76a69f007f38a4602bb`.

The I6 controls/width/error helper exited 0. Record: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix2-controls-width/controls-width.json`. It captured current production UIA rows, visible bounds and scroll positions for top and lower Preferences controls at logical 1000 and 640 widths, with six PNGs: `controls-1000-top.png`, `controls-1000-lower.png`, `controls-640-top.png`, `controls-640-lower.png`, `multiline-error-1000.png`, and `multiline-error-640.png`. Physical outer dimensions were 2026×1671 and 1306×1671 at 192 DPI. The multiline error used valid BOM-free JSON with a long invalid `selection_threshold` string and recorded the real production configuration error. This is bounded UI proof; it does not close Tab/Space/Enter accessibility.

The I3 release helper used raw `keybd_event` synthetic input, owned foreground HWND, child-only `UseShellExecute=false`, isolated APPDATA, current package/source/UI bindings, and exact case assertions. Record: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix2-platform-keys/platform-keys.json`; exit 2 because two assertions remain concrete failures. Shift symbol/fullwidth without mode flip, repeated Shift suppression/fresh flip, disabled switch, Xiaohe `nihc` raw exact-once, Preferences two cycles/no stale input, and orderly owned-window close passed. Configured Control-alone remained Chinese after raw left-Control down/up (`disk inputModeSwitchKey=control`, encoding `abc`, no submitted `abc`); configured CapsLock similarly remained Chinese after raw CapsLock (`disk inputModeSwitchKey=capsLock`, encoding `a`, no submitted `A`). The pure host regression `caps_lock_switch_and_repeated_shift_keep_modifier_semantics` passed 1/1, so the release discrepancy remains localized to native/bridge event transport or live runtime/session state rather than promoted to an environment excuse. Investigation record: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix2-platform-keys/platform-keys-investigation.json`. Source inspection confirms `platform-only/windows/src/host.rs:236-255`, `platform-only/windows/src/host.rs:298-306`, and `platform-only/windows/src/host.rs:733-752` handle and map these modifiers; no source patch was authorized.

The I4 data-driven punctuation helper was executed against the current package with fresh isolated APPDATA and restart-per-config. Record: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix2-punctuation-matrix/punctuation-matrix.json`; exit 2 with 2/9 narrow direct English punctuation assertions passing and 7/9 Chinese cases failing to observe the expected production token. The matrix records expected and actual UIA names for Chinese comma/period/question/exclamation, decimal, URL/email/date/path, quote/reset, English half/fullwidth modes, and smart punctuation variants. The observed Chinese first divergence was after `nihao` input, before punctuation: the release UI remained at `编码：—` and submitted only punctuation, so the matrix is retained as FAIL/incomplete rather than converted into a blanket PASS. The existing narrow `phase-a-rich` Chinese punctuation observation remains preserved separately. Synthetic `SendKeys`/`keybd_event` and PowerShell console encoding are harness constraints recorded in the JSON; no physical keyboard or OS layout translation is claimed.

The fixed platform-key helper uses a streaming .NET SHA-256 file hash and asserts the 64-character digest; the prior whole-EXE `Get-Content -Encoding Byte` hex conversion is not used or rerun. Full round-2 evidence and residual gates are in `.superpowers/sdd/2026-11-14-nsh-modes-keys/task-4-report.md` and the authoritative agent output.

## Fix-round-3 bounded I3/I4 evidence

Round 3 ran from docs base `1e139d29c03625265731c9a85e80ae0ec7739072` against the unchanged package from source `b144a0227c3f5120a2e59a05ecabe3911bc72d04`. The authoritative output is `.superpowers/sdd/2026-11-14-nsh-modes-keys/task-4-agent-output.60df7d7e.cde729d6.ab7eb340.7fedc08e.md`.

The corrected I3 record `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix3-platform-keys/platform-keys.json` exited 2 with 6/8 cases passing. It uses actual Workbench `中文`/`英文` mode buttons, asserts live mode text before each case, invokes `点击此处输入`, and uses raw synthetic keybd_event. Shift symbol/repeat, disabled switch, Xiaohe raw `nihc`, Preferences cycles, and orderly close pass. Control-alone now reaches English, while raw Ctrl+A still leaves Chinese `编码：a` with no submitted output; Caps-selected still leaves live mode Chinese before and after despite disk `capsLock`. These remain FAIL with no source patch.

A rebuilt external production-component fixture at `C:/Temp/lingxi-nsh-modes-keys-20261114/task3-fix2-production-fixture/` passed `nsh check .`, `nsh build .`, and foreground `nsh run .`; records are `C:/Temp/lingxi-nsh-modes-keys-20261114/task3-fix3-real-renderer.jsonl` and `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task3-fix3-summary.txt`. It confirms owned renderer and existing normalized Caps/ctrl/alt payload facts. The intended added Control+A marker was absent despite rebuild, so the configured host-policy trace did not complete and is retained as a concrete fixture limitation.

The corrected I4 helper `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix3-punctuation-matrix/punctuation-matrix.json` exited 1 at the required single ordinary-`n` setup after explicit Chinese mode and input-button Invoke. The UI reported Chinese fullwidth mode but `编码：—` and `已提交：—`; equivalent nine-case repetition was stopped. The helper asserts committed-output labels rather than all UIA names and uses the corrected paired-quote/reset design, but no matrix case is promoted after setup divergence. The prior round-2 record remains preserved.

Round-3 canonical commands were not rerun because source/package remained unchanged. Alternate layout, physical F, accessibility, historical pixel, startup I/O, unknown/dead/IME, and full punctuation remain open.

## Round-2 residual gates

- Control-alone and CapsLock release behavior require the authorized native-to-bridge-to-host event trace and first-drop diagnosis before any production change.
- The full punctuation matrix remains incomplete because the current helper did not establish the required Chinese input observations.
- Alternate layout, physical keyboard F, full accessibility navigation, historical pixel P95, and startup I/O remain open as stated above.

### Fix-round-4 recovery and current f9 runtime evidence (2026-11-15)

The current packaged Windows release is bound to source revision `f9c3a874fe15bfdea42c28cab5b4c63d25adb92d`. Its package identity is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-final-release/package-identity.json`: EXE 66,255,872 bytes / SHA-256 `068265bd9e647864b876da75e01d2410f5eff02587b6f4d24cb0b006cbd44f33`; UI bundle 35,073 bytes / `26b0d42f3bc1b94e240df4d8b9e1d6f83185d7209b5de76a69f007f38a4602bb`; ZIP 76,491,659 bytes / `d8ad78ab40f09fb1dd07b4bc9bcd260d47ef92a3a283596af887abb50ab11bc8`; manifest 899 bytes / `d87077fc64117a11f305d7a76ca90ed8fc0b86c2ee658d280c0b633c60ec9588`. Packaged resource hashes match the manifest.

The current package punctuation matrix at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-final-release-punctuation-n/punctuation-matrix.json` has 12 cases: 10 PASS and 2 FAIL. The retained failures are `cn-url` (`https://a.com` expected; `已提交：https://啊.|已提交：https://啊.com` observed) and `cn-email` (`x@y.com` expected; `已提交：x@月.|已提交：x@月.com` observed). The matrix uses Chinese halfwidth punctuation, smart punctuation enabled, child-only APPDATA, owned HWND/UIA, and synthetic input. Historical records remain unchanged.

The first round4 source-only fixture trace at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-production-host-trace-round4/trace.jsonl` is preserved at 39 lines/7,483 bytes. Its run stalled at the CapsLock harness stage after recording `initial_caps=false` and `decoded_text:N`, `caps=true`; the fixture required exact lowercase `n` to advance and never reached URL/email. It is not acceptance evidence.

A separate source-only fixture at `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-production-host-trace-round4-url-email/` drove only URL scenario 9 and email scenario 10, with unique id `dev.lingxi.task4.fix4.production.host.trace.round4.url-email`. The actual Windows run used process-local `CARGO_TARGET_DIR`, connected and disconnected cleanly, and produced `trace.jsonl` with 216 lines/49,540 bytes. It recorded actual `NshWindow` ownership, foreground/focus/observer installation, `initial_caps=false`, production component availability, and effective `mode_before=Chinese`, `punctuation_before=halfwidth`, `smart_punctuation_enabled=true` for both scenarios. The component and shared conversion records carry `a`/`x` unchanged, while DesktopHost first-drop records at trace lines 88–90 and 142–144 show empty `before_raw`, `after_raw="a"`/`"x"`, eight candidates, and no commit. Prefixes reach `https:` and `/` and email `x@`; later periods commit `啊.` and `月.`. The actual window destroys with `destroyed=true`, `is_window=false`, and no lingering owned process.

This is a concrete current production runtime RED that rules out the earlier smart-off fixture mismatch and distinguishes the real component/shared/host boundary from the direct host predicate tests. It does not yet identify whether structured state is lost in event ordering, shared-to-host session state, or another lifecycle detail. No production patch was made.

The existing package build record remains authoritative: `build-windows.exit` is 0, Windows groups 3 + 15 + 22 + 21 + 20 + 17 passed (98 total), and the NSH suite passed 88/88. Existing host release performance remains 201 samples, P50/P95/P99/max `1.207300/1.358200/1.808400/1.882100 ms`, excluding NSH rendering. The real-screen ≤20 ms gate, physical F, alternate layout, startup I/O, full Preferences keyboard accessibility, unknown/dead/IME, and full punctuation gates remain open. Milestone B is incomplete.

---

### Fix-round-4 source correction and current package validation (2026-11-15)

The f9 package and pre-fix URL/email runtime RED above remain preserved historical records. The parent-approved Shift-prefix scope localized the first drop to `platform-only/windows/src/host.rs:325-342`: after `self.process_event(HostEvent::Enter)`, the temporary Shift raw-commit path checked only `engineError` and omitted `PunctuationState::did_commit`, unlike the successful punctuation Enter/Space path. This supersedes the earlier unobserved lifecycle/context hypothesis.

The source-only fixture `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-production-host-trace-round4-shift-prefix/` exercised actual ShiftLeft down → shifted `:`/`@` text → ShiftLeft up for URL/email in Chinese halfwidth and fullwidth modes with smart punctuation enabled. Its authoritative pre-fix trace has 430 lines/102,018 bytes, no FocusLost, four host initializations, and aggregates `https://啊.com`, `https://啊.com`, `x＠月。com`, and `x＠月。com`; duplicate consume was empty. The first thread-local aggregate trace/log remain preserved separately.

Commit `5f1073147357de6a9d429fce88f9cda889324e8e` adds exactly `self.punctuation.did_commit(&committed.commit);` at host.rs line 336 and a focused regression at `platform-only/windows/tests/host_input.rs:526`. The regression uses per-message snapshots and consume-once checks and passes URL/email in both Chinese punctuation widths. The focused host_input suite passed **23/23**; targeted rustfmt and `git diff --check` passed. The repository-wide Cargo format check still reports only pre-existing `platform-only/windows/src/input.rs` formatting; input.rs was unchanged.

The corrected canonical build log is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-current-build-5f107314-process-target.log`; it used process-local `CARGO_TARGET_DIR=C:\Temp\lingxi-nsh-english-emoji-20261114\proof\target` and exited 0. Windows groups passed **3 + 15 + 23 + 21 + 20 + 17 = 99**, NSH passed **88/88**, and package/resource validation completed. The first shell-misquoted build log is retained as a non-authoritative duplicate; no third build was run.

Current package identity is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-current-package-identity-5f107314.json`: EXE 66,255,872 bytes / `bf9007d006ea376b827cc79f1a0830ad73ac4feccb327c554a459029e13b2271`; UI bundle 35,073 bytes / `26b0d42f3bc1b94e240df4d8b9e1d6f83185d7209b5de76a69f007f38a4602bb`; ZIP 76,491,642 bytes / `6d089a7661546e0ea52688383f1404a6ad1573bb5154a990ef755f910ad5466f`; manifest 899 bytes / `d87077fc64117a11f305d7a76ca90ed8fc0b86c2ee658d280c0b633c60ec9588`. All 11 ZIP payloads and all four manifest resources match their expected hashes. The current package is bound to source `5f1073147357de6a9d429fce88f9cda889324e8e`.

The fresh current-package owned-window/UIA matrix is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-current-release-punctuation-o/punctuation-matrix.json`. It uses child-only APPDATA and synthetic SendKeys/keybd_event input, records `capsInitial=false` and `capsRestored=true`, and passes **12/12**. `cn-url` commits `https://a.com`; `cn-email` commits `x@y.com`; both match on the two observed reads.

Current-source release host timing is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-fix4-current-host-perf-5f107314.log`: 201 samples, `WindowsHost::process_key` plus owned snapshot excluding NSH rendering, P50/P95/P99/max **1.206500/1.319600/1.883300/2.030600 ms**. This does not close the historical real-screen ≤20 ms P95 gate, whose preserved values remain **63.6063 / 33.0539 / 32.2648 ms**.

Physical keyboard F, alternate layout, full Preferences keyboard accessibility, startup I/O, unknown/dead/IME, broader modifier/punctuation coverage, installer/signing, and non-Windows targets remain open. Milestone B remains incomplete.
