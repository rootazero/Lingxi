# Windows modes and platform keys verification — 2026-11-14

Status: **fix-round-1 bounded evidence recorded; Milestone B remains incomplete at mandatory layout, physical keyboard F, accessibility, pixel, and startup gates**.

## Identity and reused validation

Worktree: `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity`. The package was built from source revision `b144a0227c3f5120a2e59a05ecabe3911bc72d04`; the docs fix head is `198d3cbb96e6d09f1d069699f971957fd04e7e71`.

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

Detailed report: `.superpowers/sdd/2026-11-14-nsh-modes-keys/task-4-report.md`. The immutable partial report remains preserved.
