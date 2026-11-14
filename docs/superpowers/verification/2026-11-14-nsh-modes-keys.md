# Windows modes and platform keys verification — 2026-11-14

Status: **bounded current-release evidence recorded; Milestone B remains blocked by the alternate-layout, physical keyboard F, and historical pixel gates**.

## Current release

Worktree: `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity`; HEAD `b144a0227c3f5120a2e59a05ecabe3911bc72d04`.

The current packaged executable is 66,254,336 bytes, SHA-256 `969f94c5f1968c53e8688baf5a50e7614402aeb74609dc97155364c256074bbe`. The packaged UI bundle `nsh/bundle.nshc` is 35,073 bytes, SHA-256 `26b0d42f3bc1b94e240df4d8b9e1d6f83185d7209b5de76a69f007f38a4602bb`. The package ZIP is 76,490,696 bytes, SHA-256 `0e0a85034192cb84413b2c17eb0b660160757db86d9ff299dd1a97f87d65a0ff`; its 11 non-directory payloads and 168,499,333 uncompressed bytes were hash-checked in `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/task4-package-identity.json`.

The current UI entry is `nsh/desktop/App.tsx`. `nsh/desktop/Preferences.tsx` exposes the ChineseInput controls for `inputModeSwitchKey`, `chinesePunctuationMode`, `englishPunctuationMode`, and `smartPunctuationEnabled`. This corrects an earlier partial report's false UI-absence statement.

The valid canonical release evidence is reused because source did not change: Windows cargo tests 91/91, NSH check passed, NSH tests 88/88, build/package exit 0. The release `l1_perf` run had 201 samples and measured P50 1.207300 ms, P95 1.358200 ms, P99 1.808400 ms, max 1.882100 ms for `WindowsHost::process_key` plus owned snapshot, excluding NSH rendering. Logs are under `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/`.

## Phase A evidence

The current release was launched with `ProcessStartInfo.UseShellExecute=false`, a fresh child-only `APPDATA`, the real owned HWND, and a per-thread 192-DPI context. UI Automation operated the actual Preferences controls; synthetic `SendKeys` and raw Win32 key events were used only after verifying the owned HWND was foreground.

Machine record: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/phase-a-rerun-2/phase-a.json`.

At 192 DPI, the owned HWND measured the required client rectangles:

| Logical target | Client rectangle | Outer rectangle |
| --- | --- | --- |
| 1000×800 | 2000×1600 | 2026×1671 |
| 640×800 | 1280×1600 | 1306×1671 |

The ChineseInput category found and operated all four mode choices—Shift, Control, Caps Lock, and disabled—both Chinese punctuation width choices, both English punctuation width choices, and the smart punctuation switch. The exact labels are preserved in the machine record. Applying the settings wrote the four camelCase disk keys and preserved a foreign `task4Sentinel`; restarting with the same isolated APPDATA reloaded the saved values.

A wrong-typed `inputModeSwitchKey` production config showed `configuration JSON is invalid`; replacing the isolated config with a directory and invoking `重新读取配置` showed `configuration I/O failed: 拒绝访问。 (os error 5)` without a crash.

The richer record is `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/phase-a-rich/phase-a-rich.json`. It records Chinese `nihao` plus fullwidth comma (`你好，`), a valid raw Shift tap to English with direct `abc`, direct `https://example.com`, `2026-11-14`, and quote text. ASCII `abc` entered before the mode flip remained an observable Chinese-mode encoding with candidates, so it is not misclassified as direct English output.

The reusable current-release controls record `native-controls/parent-final-l1-controls.json` passed 6/6: raw full-pinyin Enter, digit and Space selection exactly once, page-two local selection, raw Xiaohe Enter and digit selection, orientation/show-pinyin and return to L1, and pause/resume. The current modes record `native-modes/native-modes.json` passed 6/6 limited observable cases, including Shift, shifted uppercase, Control+A, Caps observation, punctuation, and Preferences capture/restore. These synthetic runs do not close the physical keyboard F gate.

## Phase B boundary

Read-only inventory found one active input language/HKL, zh-CN `0x8040804`. HKLM registration inspection found `00000409` → `KBDUS.DLL` and `00000407` → `KBDGR.DLL`.

The owned current-release thread probe recorded HWND `7799778`, process `2072`, thread `6636`, HKL `0x8040804` before and after. It used `GetWindowThreadProcessId`, `GetKeyboardLayout`, and read-only `ToUnicodeEx` calls with the registered HKLs; both unactivated HKLs returned no translated text. Evidence: `C:/Temp/lingxi-nsh-modes-keys-20261114/task4/phase-b-layout-2/phase-b-layout.json`.

No `LoadKeyboardLayout`, `ActivateKeyboardLayout`, activation flags, profile edits, HKCU/HKLM mutations, `WM_CHAR` injection, or global layout change was attempted. Supervisor direction is to hold all layout loading/activation pending official API verification. This is therefore **boundary evidence only**, not alternate-layout translation proof. Microsoft’s official documentation states that `LoadKeyboardLayoutW` loads an input locale for the entire system on Windows 8 and later, while `KLF_ACTIVATE` loads/activates it system-wide; `ActivateKeyboardLayout` operates on an already loaded HKL and does not provide a safe way to turn a merely registered HKL into a private app-thread layout here. References: [LoadKeyboardLayoutW](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-loadkeyboardlayoutw) and [ActivateKeyboardLayout](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-activatekeyboardlayout). The alternate-layout gate is **BLOCKED/INCOMPLETE**. Registration is evidence that US/German layouts are available in the registry, not that they are loaded or active; this verification makes no claim that the OS layout files are absent and no claim that Unicode `WM_CHAR` injection would represent OS layout translation.

## Deferred and blocked gates

- Physical keyboard F: open; all automated key events were synthetic OS injection.
- Alternate OS layout: blocked pending an approved safe app-thread activation seam.
- Renderer pixel target: historical P95 `63.6063 / 33.0539 / 32.2648 ms` remains above `≤20 ms`.
- macOS C–F: unavailable in this Windows-only verification.
- Startup I/O: unmeasured as carried forward.
- Full Preferences Tab/Space/Enter acceptance: remains final F work.

The detailed report is `.superpowers/sdd/2026-11-14-nsh-modes-keys/task-4-report.md`; the preserved partial report is not edited.
