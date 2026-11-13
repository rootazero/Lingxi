# Windows NSH macOS settings parity verification

Date: 2026-11-14
Worktree: `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity`
Verification commit under test: `09eedef7d2aa6996425a7078ef8e312da52d71f6` (`fix(nsh): adapt preferences category layout`)

This record covers Task 4 package, regression and evidence work. It records source and headless results separately from real package interaction. It does not claim installer, second-user, macOS, Linux or Android acceptance.

## Package and source identity

The release package was built with the repository script:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File nsh/desktop/scripts/build-windows.ps1
```

The command exited 0. Its retained output is `C:/Temp/lingxi-nsh-settings-parity-20261114/task4-build-windows.log` outside the repository. The build ended with the release runner and 60 NSH tests passing.

The official dictionary inputs and packaged identities are:

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `core/data/out/base.lx` | 53,270,120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| `core/data/out/domain.lx` | 38,329,568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |
| `nsh/desktop/.nsh/out/lingxi-desktop/nsh/assets/resources/dictionaries/base.lx` | 53,270,120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| `nsh/desktop/.nsh/out/lingxi-desktop/nsh/assets/resources/dictionaries/domain.lx` | 38,329,568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |
| `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe` | 66,035,200 | `524c9372948d559636ffca914f22403ca5581e51d46dcdc96a276cb7d345da2a` |
| `nsh/desktop/.nsh/out/lingxi-desktop.zip` | 75,036,334 | `74bae41ccfb7e2f2b4cf28fd1d6600de7b01d4bc9d133a50b1665c55c6723012` |

The machine-readable hash and size records are `C:/Temp/lingxi-nsh-settings-parity-20261114/task4-package-hashes-sha256.txt` and `task4-package-sizes.txt`. No package binary or generated dictionary is part of this Git change.

## Commands and results

The canonical Rust command was run after changing directory to `platform-only/windows`:

```powershell
cd platform-only/windows
cargo test --all-targets
```

Exit code: 0. The retained log is `C:/Temp/lingxi-nsh-settings-parity-20261114/task4-cargo-test-all-targets-canonical.log`. It reports 1 passed, 11 passed, 21 passed, 7 passed and 0 tests in the example target; no failures. The 21-test host suite completed in 88.43 seconds and emitted the normal over-60-second progress warnings before completing green.

The required NSH commands were run from the worktree root with the installed executable and absolute desktop path:

```powershell
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe check D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe test D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop
```

Both exited 0. `check` reported `checked lingxi-desktop (362ms)` and a successful Rust crate build. `test` reported `60 tests: 60 passed, 0 failed (50.1s)`. Logs are `task4-nsh-check.log` and `task4-nsh-test.log` under the evidence root.

The first root-level `cargo test --all-targets` attempt is retained as a baseline only in `task4-cargo-test-all-targets.log`. It exited 101 at the existing `core/tools/lx-build/src/commands/pack/retained_vocab.rs:137-138` `windows_by_handle` unstable-feature error. It was superseded by the canonical package-directory rerun above and is not counted as the result for this task.

The direct host performance example was run from `platform-only/windows`:

```powershell
cd platform-only/windows
cargo run --release --example l1_perf
```

Exit code: 0. The JSON result is retained in `task4-l1-perf-canonical.log`:

```json
{"mode":"release","samples":201,"scope":"WindowsHost::process_key plus owned snapshot; excludes NSH rendering","p50_ms":1.382200,"p95_ms":2.031200,"p99_ms":2.207000,"max_ms":2.330000}
```

A wrong-directory attempt is retained in `task4-l1-perf.log` and is not used as evidence; it exited 101 because the example is defined by the Windows package.

## Real package and isolation

The executable tested was the release package at:

`D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe`

Every native launch used `System.Diagnostics.ProcessStartInfo` with `UseShellExecute = false` and only the child process environment entry `EnvironmentVariables["APPDATA"] = C:\Temp\lingxi-nsh-settings-parity-20261114\appdata`. No global or user environment variable was changed, and no real-user configuration was read or written. The same isolated path was reused for reload and restart. The package created `appdata/Lingxi/config.json` and `appdata/Lingxi/learning/*`.

The initial workbench launch is recorded in `native-launch-01.json` with the owned HWND `0x340512`, executable path, isolated APPDATA, DPI 192 / 200%, window rectangle and UI Automation names. Its owned-window screenshot is `screenshots/01-workbench-1000x800.png`. The visible package UI included `灵犀 Windows L1 工作台`, `设置`, the input control, status fields and `quanpin · 600000 词条`.

The first Preferences probe used bare category names and correctly discovered that the production UIA names are prefixed `设置分类：`; its screenshots are retained as exploratory output only. The canonical pass is `native-preferences-pass2.json` and the following five owned-window screenshots:

- `screenshots/native-general-initial.png`
- `screenshots/native-candidate.png`
- `screenshots/native-chinese.png`
- `screenshots/native-fuzzy.png`
- `screenshots/native-dictionary.png`

UI Automation found all five category buttons in the fixed order and invoked each exact category. Each page exposed only its active page controls in the package tree. The captured controls include candidate direction and width, pinyin visibility, eleven fuzzy toggles, learning pause, dictionary information, and the general page's page-size and selection-threshold controls.

## Settings behavior

The package exposed contract version **2**. The disk field is `selection_threshold`; the isolated final config contains `"selection_threshold": 4` after the probe, with the other settings retained. The threshold interaction sequence was:

1. Open Preferences and the general category.
2. Invoke the native UIA buttons for threshold values 1, 2, 3 and 4 in order.
3. Observe the displayed text after each invocation: `主动选词调频次数：1 次`, then 2, then 3, then 4.
4. Invoke `重新读取配置`; the displayed value remained 4.
5. Return to the workbench, close the process, relaunch the same package with the same child-only APPDATA, reopen Preferences, and observe 4 again.

The exact before/after values and restart observation are in `native-preferences-pass2.json` (the `set-threshold`, `reload` and `restartThreshold` records). The package's `config.json` is the ConfigStore output, not a hand-written success fixture.

The invalid-config probe backed up the valid isolated file, wrote a typed-invalid `selection_threshold` only inside the evidence APPDATA, launched the package, captured the UI, and restored the valid file in a `finally` block. `native-invalid-config.json` records the visible error:

`配置加载失败：configuration JSON is invalid: invalid type: string "invalid", expected u32 at line 1 column 74 · 配置加载失败：configuration JSON is invalid: invalid type: string "invalid", expected u32 at line 1 column 74`

The package also exposed `词库信息不可用`; `screenshots/native-invalid-config.png` records the resulting real window. Task 3's NSH tests remain the evidence for multiline error rendering and unknown-field retention; this native probe verifies the release package's actual typed-invalid error path.

## Window, DPI and keyboard evidence

The earlier `native-window-dimensions.ps1` measurement was invalid: it called DPI-unaware `GetSystemMetrics` (1512×949 at system DPI 96) and then divided coordinates again. The supplied correction probe proved that a thread-scoped `SetThreadDpiAwarenessContext(-4)` reports 3024×1898 at 192 DPI and restores the prior context. No display setting changed.

The corrected probe used the package-owned HWND, `GetWindowRect`, `GetClientRect`, `GetDpiForWindow` and `SetWindowPos` inside the per-monitor-V2 thread context. It converted requested logical sizes once at 192 DPI and compensated the window borders. The 1000×800 request produced a 2000×1600 physical client and the 640×800 request produced a 1280×1600 physical client; both measured client sizes matched the request exactly. The outer rectangles were 2026×1671 and 1306×1671 physical pixels respectively. The complete corrected measurements are in `task4-native-corrected.json`, with five category captures at each width in `screenshots/corrected-1000-*.png` and `screenshots/corrected-640-*.png`. The 640 capture switched to `设置导航布局：顶部导航`; the 1000 capture used `设置导航布局：左侧栏`. The candidate-window compact capture shows both orientation controls and the slider within the owned window. The old desktop-height blocker is closed as a measurement error.

A corrected long-path package probe copied the exact release directory to `C:\Temp\lingxi-nsh-settings-parity-20261114\long-package\lingxi-installed-resources-with-a-deliberately-long-path-for-settings-parity-20261114` and launched it with a separate child-only APPDATA. At both logical 1000×800 and 640×800 sizes, the owned-window dictionary page rendered the wrapped `\\?\...base.lx` path and reported 600,000 entries / 434,942 keys. The same two-size probe replaced `Lingxi/config.json` with a directory, clicked a threshold control, and captured the real `已生效但未保存：configuration I/O failed: 拒绝访问。 (os error 5)` warning. `task4-native-long-corrected.json` and `screenshots/corrected-longpath-{1000,640}-{dictionary,real-error}.png` retain the measurements and screenshots; config and thread DPI context were restored in `finally`.

The native keyboard probe sent physical WinForms `SendKeys` events to the owned window. Full pinyin `nihao` produced candidates and Enter committed. Xiaohe `nihc` showed decoded composition `nihao`, while the raw commit record accumulated `已提交：nihaonihc`; this is raw-input commit semantics, not a claim that Enter committed decoded `nihao`. A separate pre-commit probe sent Down, Tab and Right before Space: each snapshot still exposed `编码：nihao` with no submitted text, and Space then committed; `task4-native-composition-navigation.json` and its owned-window screenshots retain this sequence. Numeric `1`, orientation and pause/resume were also exercised.

The package did not provide an honest native page-2 candidate case. Inputs including `n`, `ni` and several other real pinyin strings were probed; `ni` exposed exactly eight page-1 candidates, while invoking `下一页` exposed no candidate buttons. With page size 5 the same package behavior remained. Therefore native absolute-index page-2 selection and candidate click-to-commit remain unverified; no synthetic candidate or fixture was introduced. The probe is `task4-page-probe.json`.

The Preferences keyboard probe used UIA only to open Settings and General, then physical TAB+SPACE and TAB+ENTER after UIA `SetFocus()`. Both actions left the General page unchanged (`candidatePage=false`, `chinesePage=false`) in `task4-native-preferences-keyboard.json`; the two owned-window screenshots retain the result. This is a reproducible native activation gap beyond the earlier root `FocusedElement` observation. No product edit was made.

The applied-but-unsaved path was exercised in the same isolated APPDATA by the corrected two-size probe above; it proves runtime application and persistence failure are reported separately. The valid config was restored in `finally`.

## Historical performance boundary

The historical real-pixel presentation results remain unchanged: P95 **63.6063 / 33.0539 / 32.2648 ms** across the three accepted rounds, with `external_boundary_confirmed`. The ≤20 ms P95 target remains unmet. The current direct-host 2.0312 ms P95 excludes NSH rendering and screen presentation and cannot substitute for the historical pixel result. No new pixel rounds were run because no regression suspicion required them.

## Gate status and known limits

Satisfied by this Task 4 evidence:

- release package built by the existing script with exit 0;
- official `base.lx` and `domain.lx` source/package byte and SHA identity;
- canonical Windows Rust tests, NSH check and 60 NSH tests;
- direct-host P50/P95/P99/max result with explicit scope;
- child-only APPDATA isolation and actual ConfigStore files;
- package Preferences category order and five-page native captures at corrected 1000×800 and 640×800 logical client sizes;
- threshold 1–4 apply, reload and same-isolated-path restart persistence;
- full-pinyin and Xiaohe composition/commit with raw-input semantics, numeric selection, orientation and pause/resume;
- corrected two-size long dictionary path rendering and real applied-but-unsaved persistence errors with valid config restoration;
- package typed-invalid configuration error and Task 3 multiline error coverage.

Known limits retained for review:

- the historical ≤20 ms real-pixel P95 target remains unmet (`63.6063 / 33.0539 / 32.2648 ms`), with `external_boundary_confirmed`;
- native absolute-index page-2 selection and candidate click-to-commit remain unverified because the exact package exposed no page-2 candidate buttons for the tested real inputs;
- native Preferences TAB+SPACE and TAB+ENTER category activation remains unresolved: the reproducible probe left General active after both actions;
- the custom provider reports the root for `FocusedElement`, so a native focus-ring/selected-pixel accessibility assertion is not available.

This record covers the Task 4 package and settings-parity evidence only. It does not claim installer/signing, separate-user installation, second-display, macOS, Linux or Android acceptance; those are outside this follow-up's mandatory gates. Overall branch status remains **in progress** pending the parent review and commit.
## Evidence index

All generated native scripts, logs, JSON and screenshots are outside Git at:

`C:/Temp/lingxi-nsh-settings-parity-20261114/`

Relevant files include `task4-build-windows.log`, `task4-cargo-test-all-targets-canonical.log`, `task4-nsh-check.log`, `task4-nsh-test.log`, `task4-l1-perf-canonical.log`, `task4-package-hashes-sha256.txt`, `task4-package-sizes.txt`, `native-launch-01.json`, `native-preferences-pass2.json`, `native-invalid-config.json`, `task4-dpi-coordinate-probe.json`, `task4-native-corrected.json`, `task4-native-keyboard.json`, `task4-page-probe.json`, `task4-native-composition-navigation.json`, `task4-native-preferences-keyboard.json`, `task4-native-long-corrected.json`, and the corrected category/keyboard/error screenshots.
