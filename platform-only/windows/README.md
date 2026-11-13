# Windows NSH desktop

This is the production NSH desktop shell. It uses the shared Lingxi engine through `platform-only/windows`; it is not the earlier temporary spike and does not install a system-wide IME.

For the cross-platform boundary and target status, see [the platform architecture map](../../docs/architecture/platform-boundary.md), [the approved boundary design](../../docs/superpowers/specs/2026-11-13-nsh-cross-platform-ui-design.md), and [the validation report](../../docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md). Windows owns the native lifecycle, `%APPDATA%` configuration and learning paths, packaged resource resolution, and FFI host lifetime. The shared TSX workbench consumes the stable `DesktopHost` value contract. Linux and Android remain design-defined and environment-blocked; this package does not claim either target.

## Prerequisites

- Windows and PowerShell 5.1 or later.
- Rust and Cargo on `PATH`.
- NSH 0.5.0. Install with `irm https://nsh.dev/install.ps1 | iex`. The build script finds `nsh` on `PATH`, then falls back to `%LOCALAPPDATA%\nsh\bin\nsh.exe`.
- The official dictionaries at `core/data/out/base.lx` and `core/data/out/domain.lx`. Build them with the existing core workflow if they are absent. The Windows scripts only stage these files; they never generate or download another dictionary set.

## Reproducible validation and package

From the repository root, run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\nsh\desktop\scripts\build-windows.ps1
```

The script resolves the repository from its own location, so invoking it by absolute path works from any caller working directory. It fails on script errors and every nonzero external exit code, and runs these steps in order:

1. Stage the official dictionaries and their SHA256 manifest.
2. Run `cargo test --manifest-path platform-only/windows/Cargo.toml`.
3. Run `nsh check` from `nsh/desktop`.
4. Run `nsh test` from `nsh/desktop`.
5. Run `nsh package --target windows` from `nsh/desktop`.

It prints the resulting package directory and executable, and fails if `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe` is absent. Packaging also follows NSH's normal Windows output behavior; this script does not create or sign an installer.

## Development run

From the repository root:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\nsh\desktop\scripts\stage-resources.ps1
Set-Location nsh\desktop
nsh run
```

If `nsh` is not on `PATH`, use `& "$env:LOCALAPPDATA\nsh\bin\nsh.exe" run` instead. Development resolves the official core dictionaries directly; packaged executables resolve staged resources beside the exe under `nsh/assets/resources`, with `resources` as the secondary packaged layout.

## Isolated APPDATA testing

Use a disposable PowerShell window so the override cannot leak into later commands. From `nsh/desktop`:

```powershell
$env:APPDATA = Join-Path $env:TEMP 'lingxi-nsh-isolated-appdata'
New-Item -ItemType Directory -Path $env:APPDATA -Force | Out-Null
nsh run
```

To test the directory package instead, replace `nsh run` with:

```powershell
& .\.nsh\out\lingxi-desktop\lingxi-desktop.exe
```

The child app inherits the isolated `APPDATA`; close that PowerShell window to discard the override.

## Configuration

The user configuration is `%APPDATA%\Lingxi\config.json`; learning data is stored beside it in `%APPDATA%\Lingxi\learning`. Prefer the Preferences UI for edits. The on-disk JSON uses the following fields and defaults (all fuzzy flags default to `false`):

```json
{
  "version": 1,
  "inputScheme": "quanpin",
  "jianpinEnabled": true,
  "page_size": 8,
  "selection_threshold": 1,
  "learning_paused": false,
  "showPinyinInCandidates": false,
  "candidateOrientation": "horizontal",
  "candidateHorizontalWidth": 398,
  "fuzzy_z_zh": false,
  "fuzzy_c_ch": false,
  "fuzzy_s_sh": false,
  "fuzzy_n_l": false,
  "fuzzy_f_h": false,
  "fuzzy_r_l": false,
  "fuzzy_an_ang": false,
  "fuzzy_en_eng": false,
  "fuzzy_in_ing": false,
  "fuzzy_ian_iang": false,
  "fuzzy_uan_uang": false
}
```

A missing file uses defaults. Invalid JSON is reported in the UI rather than silently replaced. Page size is clamped to 5–8 and horizontal candidate width to 280–800 when loaded.

## Official resource staging

`nsh/desktop/scripts/stage-resources.ps1` copies only `core/data/out/base.lx` and `domain.lx` into `nsh/desktop/resources/dictionaries/` and writes `resources/manifest.json` with byte lengths and lowercase SHA256 hashes. `App.tsx` passes both `?url` imports to the native bootstrap so NSH retains them in `nsh/assets/resources/`; the build script fails if either packaged dictionary is absent. Generated dictionaries and the manifest are ignored and must not be committed. The build script reruns staging on every invocation; rerun the staging script alone whenever official core outputs change. See `nsh/desktop/resources/README.md` for the staging-only command.

## Last reported evidence

Current controller evidence:

- Rust tests: **1 + 9 + 15 + 7 passed** (library, config, host L1, resources); NSH tests: **52/52 passed**. `nsh check` passed.
- A real native Windows Workbench smoke test typed `nihao`, produced real candidates, paged with `=`/`-`, and committed `你好` with digit `1`.
- The production directory package and ZIP were built. The directory was copied to `C:\Temp\lingxi-independent`, launched from a neutral working directory with isolated `APPDATA`, and committed `你好` from the real 600,000-entry dictionary. Packaged base/domain SHA256 values matched `core/data/out`; no checkout fallback was needed.
- With packaged dictionaries removed, release displayed a missing-`base.lx` resource error instead of using development files. With malformed isolated `config.json`, release displayed the JSON error and left the file SHA256 unchanged.
- Windows UI Automation invoked the real Preferences controls (coordinate mouse injection was not reliable). The app saved `xiaohe`, page size 6, vertical candidates and pinyin assistance; after restart UI Automation read all four values back. Real `nihc` input showed decoded composition `nihao`; commit records preserve the raw `nihc` input semantics, while vertical candidates included `你好`.

### Settings parity verification (2026-11-14)

Task 4 verified the current Windows release package against the macOS settings parity contract. The native contract version is **2**. Preferences exposes the fixed categories, in order: `general`, `candidateWindow`, `chineseInput`, `fuzzy`, `dictionary`. The selection threshold is stored as `selection_threshold`, defaults to `1`, and accepts values `1` through `4`; the Preferences UI applied 1, 2, 3 and 4 in sequence, re-read 4 successfully, and loaded 4 after a same-`APPDATA` process restart. The complete command output, UI Automation trees and screenshots remain at `C:/Temp/lingxi-nsh-settings-parity-20261114/`.

The package was produced by `nsh/desktop/scripts/build-windows.ps1` and passed the canonical package checks. `cargo test --all-targets` from `platform-only/windows` passed 1 + 11 + 21 + 7 tests (plus the zero-test target); `nsh check` passed; `nsh test` passed **60/60**. The release direct-host example reported 201 samples: P50 **1.3822 ms**, P95 **2.0312 ms**, P99 **2.2070 ms**, max **2.3300 ms**, excluding NSH rendering. The packaged executable is 66,035,200 bytes, SHA-256 `524c9372948d559636ffca914f22403ca5581e51d46dcdc96a276cb7d345da2a`; the ZIP is 75,036,334 bytes, SHA-256 `74bae41ccfb7e2f2b4cf28fd1d6600de7b01d4bc9d133a50b1665c55c6723012`. Packaged `base.lx` and `domain.lx` match the official `core/data/out` files byte-for-byte: 53,270,120 / `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` and 38,329,568 / `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0`.

The real package was launched with `System.Diagnostics.ProcessStartInfo` and only the child `APPDATA` environment entry set to `C:\Temp\lingxi-nsh-settings-parity-20261114\appdata`. The package created the expected `Lingxi/config.json` and `Lingxi/learning` files there. Five category pages were opened in the package window and captured. A corrected per-monitor-V2 probe set the measuring thread to 192 DPI, restored the prior thread context in `finally`, and converted each requested logical size once: the 1000×800 case produced a 2000×1600 physical client and the 640×800 case produced a 1280×1600 physical client. Both were measured on the owned HWND with `GetClientRect`/`GetWindowRect`; no display resolution or global DPI setting changed. The 640 case switched to the compact top navigation and showed the candidate orientation controls and slider within the window. The old desktop-height blocker was a DPI-coordinate measurement error and is closed.

The corrected native captures cover all five categories at both widths. The package UI Automation tree exposes `设置导航布局：左侧栏` at 1000 logical pixels and `设置导航布局：顶部导航` at 640. The candidate-window capture shows horizontal and vertical orientation controls in the compact layout. The corrected long-path package uses `C:\Temp\lingxi-nsh-settings-parity-20261114\long-package\lingxi-installed-resources-with-a-deliberately-long-path-for-settings-parity-20261114`; at both sizes its dictionary page rendered the wrapped `\\?\...base.lx` path and reported 600,000 entries / 434,942 keys. The same package captured a real applied-but-unsaved error at both sizes after `config.json` was replaced by a directory: `已生效但未保存：configuration I/O failed: 拒绝访问。 (os error 5)`. Task 3's NSH coverage separately verifies multiline error rendering. Results are in `task4-native-long-corrected.json` and the four `corrected-longpath-*` screenshots; config and DPI context were restored in `finally`.

The real Workbench keyboard probe used native `SendKeys` with the package foreground and a target-owned HWND. Full pinyin `nihao` produced candidates and Enter committed. Xiaohe `nihc` showed decoded composition `nihao`, while the raw commit record accumulated `已提交：nihaonihc`; this records raw-input commit semantics and does not claim that Enter committed decoded `nihao`. A separate probe sent Down, Tab and Right before Space: `编码：nihao` remained present with no submitted text after each key, and Space then committed. Numeric `1`, orientation, and pause/resume were exercised. `task4-native-composition-navigation.json` contains the pre-Space sequence.

Native page-2 selection and candidate click-to-commit remain unverified. Real inputs including `n` and `ni` were tested; `ni` exposed eight page-1 candidates and no candidate buttons after `下一页`, including with page size 5. No synthetic candidate or fixture was added. The Preferences keyboard probe is a separate concrete gap: after UIA `SetFocus()`, physical TAB+SPACE and TAB+ENTER left General active (`candidatePage=false`, `chinesePage=false`) in `task4-native-preferences-keyboard.json`. The owned-window screenshots retain both results. No product edit was made.

This verification preserves the historical real-pixel P95 values `63.6063 / 33.0539 / 32.2648 ms` and `external_boundary_confirmed`; the ≤20 ms P95 gate remains unmet. Remaining native gates are page-2 absolute-index/candidate click evidence and Preferences keyboard category activation; the two-size long-path and real persistence-error evidence is complete. See the [2026-11-14 verification record](../../docs/superpowers/verification/2026-11-14-nsh-macos-settings-parity.md) for exact commands, paths, observations and residual gates.

### Performance (2026-11-13)

The foundation measurements below precede the final latency-plan validation recorded later in this section. Hardware reported by Windows: 13th Gen Intel Core i9-13900H, 20 GiB RAM, Windows 11 build 28000. Both foundation runs used the release build and 201 measured samples after 20 warmups.

| Measurement | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| Direct `WindowsHost::process_key` + owned snapshot | 1.4189 ms | 1.9224 ms | 2.1843 ms | 2.2880 ms |
| SendWait `n` → first candidate highlight changes a real screen pixel | 31.5297 ms | 33.9529 ms | 62.6547 ms | 63.2300 ms |

The native probe excludes NSH rendering; reproduce it with `cargo run --release --manifest-path platform-only/windows/Cargo.toml --example l1_perf`. The pixel probe uses 1×1 GDI polling, with UI Automation only outside the timed region, and includes OS key injection. Its stopwatch starts immediately before the synchronous `SendWait('n')` call, so the reported interval includes key injection through the first candidate pixel change. Run the packaged Workbench, then `powershell -NoProfile -ExecutionPolicy Bypass -File platform-only/windows/scripts/measure-ui-latency.ps1 -Samples 201`. Its P95 exceeds the 20 ms target, so first-visible performance **does not currently meet the target**. No average-only substitution or UIA-only proxy is used for this conclusion.

The latency investigation did not find an application-side computation bottleneck. During diagnosis, temporary opt-in app instrumentation (removed before delivery) recorded the key handler at 71–114 µs, the following small commits at 15–29 µs, candidate measurement/layout below 0.8 ms and the host/controller path below 3 ms. The same host boundary can be inspected with `nsh run --release --trace --target windows --verbose`; its trace reports key events and commit timings, but does not timestamp the final physical pixel. For this tested path, the real-pixel measurements fall into display-phase bands near 31–33 ms and 62–65 ms, consistent with a compositor/presentation boundary. The inspected repository exposes no frame scheduler, swap-chain, vsync, present, refresh-rate or compositor control for changing that boundary; the evidence does not prove a single framework or driver cause.

The probe is an indirect display observation: it samples one fixed 1×1 pixel inside the first candidate button and treats an RGB-distance change above 60 as the visibility event. It does not cover other keys, refresh rates, window positions, candidate layouts or rendering paths. The strongest application-level experiment—requesting one `requestAnimationFrame` after each key—made the result worse (P50 31.4792 ms, P95 62.2745 ms, P99 62.6965 ms, max 65.5953 ms), so it was removed. A minimal app change did not reach the 20 ms P95 target; meeting it would require changing or validating the NSH Windows present/frame-latency policy, outside this first-version shell scope.

Three additional 201-sample real-pixel rounds after reverting the experiment recorded:

| Round | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| 1 | 31.2743 ms | 32.9789 ms | 33.4815 ms | 62.6758 ms |
| 2 | 62.6383 ms | 63.8397 ms | 64.4964 ms | 64.9310 ms |
| 3 | 62.5670 ms | 63.9205 ms | 64.5311 ms | 67.7557 ms |

The two stable bands show that the result is sensitive to the starting display phase; the end-to-end target remains unmet in every round. These measurements preserve the required 201 samples and real 1×1 GDI pixel definition.

#### Final latency-plan validation (2026-11-13)

Task 2 measured the direct release host path at P50 **1.3645 ms**, P95 **1.6172 ms**, P99 **1.8975 ms**, max **2.1076 ms**. Its timer includes key cloning and `WindowsHost::process_key` through the owned snapshot return; it excludes OS injection, NSH rendering and screen presentation. Its real-screen P95 values were **32.6871 / 64.0412 / 63.9454 ms**, consistent with Task 1's **32.9620 / 63.6233 / 63.3944 ms**. Together with the temporary instrumentation ranges above, this leaves repository-owned work far below the observed display gap. Task 3 was skipped: no optimization or timing change was justified.

The final code state is unchanged from `514f7cc85dd13c141838f66e42c58e55300b3d2a`. Three new, sequential release measurements used the same Task 1 packaged Workbench and verified dictionary identities, the unchanged script, 20 warmups per invocation, 201 samples per run, and the same fixed 1×1 GDI pixel at `(452,729)`. The stopwatch remained immediately before synchronous `SendWait('n')`, including OS injection:

| Final run | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| 1 | 31.7492 ms | 62.5448 ms | 63.3902 ms | 63.9386 ms |
| 2 | 31.3095 ms | 32.9194 ms | 33.8282 ms | 63.4746 ms |
| 3 | 32.5040 ms | 63.5118 ms | 64.1316 ms | 64.9841 ms |

The **≤20 ms P95 gate remains unmet in all three final runs**. The outcome is an isolated compositor/presentation boundary for this measured path, with no repository frame/present control available. Changing that boundary requires independently measured runtime evidence or a supported control surface; these results do not establish broader Windows performance support. Machine-readable runs and package/resource identity checks are retained outside Git at `C:/Temp/lingxi-nsh-latency-20261113-task4/`; the [validation report](../../docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md#final-first-candidate-latency-plan-validation) records the identities and exact package-check commands. Final checks passed: `cargo test --all-targets` (32 tests plus the example target), `nsh check`, and `nsh test` (52/52). No source optimization was retained.

### Presentation-boundary investigation (2026-11-13, `nsh-presentation`)

This follow-up records the accepted Tasks 1–3 of the [presentation-boundary plan](../../docs/superpowers/plans/2026-11-13-nsh-windows-presentation-boundary.md). The earlier foundation and latency-plan sections remain historical evidence with their own package identities and timing rows. This investigation built its release package from `ce31d124f30f35bd722316a4c02c5fb8d0944f96`; the executable at `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe` is 66,030,592 bytes, SHA-256 `5640a93f7c04dc611d37a924600539c0cb3dc10c77f547fbe34a3b1d3eb46b23`. Packaged `base.lx` is 53,270,120 bytes, SHA-256 `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef`; packaged `domain.lx` is 38,329,568 bytes, SHA-256 `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0`.

The measured environment was Windows 11 Professional `10.0.28000`, build 28000, QEMU Standard PC (Q35 + ICH9, 2009), 21,452,304,384 bytes RAM. The active Microsoft Remote Display Adapter used driver `10.0.28000.3365`, resolution 3024×1898, 32 Hz and 200% scaling / 192 DPI in session `RDP-Tcp#0`, client `MacBook-Pro-M3`. Intel Iris Xe was present without a current resolution or refresh rate; a second display environment was `comparison_unavailable`. The [scoped verification section](../../docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md#presentation-boundary-investigation-2026-11-13-nsh-presentation) records the complete toolchain and display matrix.

All three sequential valid runs used the unchanged release-package probe, 20 warmups, 201 samples, and the same 1×1 GDI pixel `(158,435)`. The stopwatch started immediately before synchronous `SendWait('n')`, including OS injection through the first RGB-distance change above 60; UI Automation located the candidate outside the timed region. No row was excluded or app restart required.

| Investigation run | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| 1 | 61.8171 ms | 63.6063 ms | 64.3555 ms | 68.8274 ms |
| 2 | 31.3750 ms | 33.0539 ms | 33.4259 ms | 64.8238 ms |
| 3 | 31.2967 ms | 32.2648 ms | 33.0015 ms | 62.6000 ms |

The prior direct-host baseline was P50 1.3645 ms, P95 1.6172 ms, P99 1.8975 ms, max 2.1076 ms. It measures cloned input through `WindowsHost::process_key` and owned snapshot return, excluding OS injection, NSH rendering and screen presentation. It is historical and cross-package relative to this investigation's frozen executable. The earlier host/controller <3 ms and candidate measurement/layout <0.8 ms observations share that caveat; they do not provide a same-package end-to-end decomposition or first-pixel timing.

Task 2 concluded `external_boundary_confirmed`: the resolved `nsh-core` `Core::commit()` returns a platform-facing `MountBatch`. No application-accessible supported frame scheduler, invalidation/refresh, swap-chain, vsync, present, refresh-rate or compositor control was identified in the inspected application/host boundary. This does not establish absence of internal runtime/platform mechanisms. The remaining gap is beyond the measured app/host stages for the tested package, input and display; the evidence does not identify a particular runtime, driver, OS or compositor cause. Task 3 explicitly stopped without a source experiment, rebuild or new timing rounds.

**The ≤20 ms P95 gate remains unmet in all three investigation runs.** The investigation closes as boundary characterized, with a second display comparison unavailable and no supported application control to exercise. Evidence remains outside Git at `C:/Temp/lingxi-nsh-presentation-boundary-20261113/`. Task 4 checks passed with exit 0: package-directory `cargo test --all-targets` (32 tests plus the zero-test example target), and the mandated absolute NSH `check` and `test` commands targeting `D:/Workspace/Lingxi/nsh/desktop` (52/52 tests). The verification section records those exact commands and their checkout scope. This follow-up changes documentation only.

### Native visual QA (2026-11-13)

The packaged release executable was exercised in a real Windows window with UI Automation used to focus the input control and real screen captures taken from the desktop. The isolated test states all rendered successfully:

| State | Result |
| --- | --- |
| Light theme, horizontal candidates, width 280 | Pass; candidates remained on one row |
| Light theme, vertical candidates, width 800 | Pass; candidates rendered as a vertical list |
| Light theme, vertical width 800 after resize to 700×500 | Pass; window resized and content remained visible |
| Dark theme, vertical width 800 | Pass; dark background and semantic text/selection colors rendered |
| Restart with vertical width 800 persisted in isolated `APPDATA` | Pass; the packaged app loaded the saved state and rendered it |

Screenshots and the machine-readable result are retained outside the repository at `C:\Temp\lingxi-native-qa-20261113\`: `light-horizontal-280.png`, `light-vertical-800.png`, `light-vertical-800-resize-700x500.png`, `dark-vertical-800.png`, `light-vertical-800-after-restart.png`, and `direct-render-report.json`. The earlier native UI Automation run also invoked the Preferences controls and read saved settings back after restart, as recorded in the foundation evidence above. In the current run, the NSH settings scroll surface did not expose `ScrollPattern`, so the current screenshots use isolated config states; this run does not claim a new direct Preferences slider/orientation click-path result.

### Acceptance still to perform

- [x] Narrow/wide candidate widths, light/dark switching and resize in the real native visual runtime; screenshots and report retained outside the repository.
- [ ] Installer creation/signing and installation under a separate Windows user account. Inno Setup is not installed; NSH emitted an `.iss` file but no installer.

## Release limitations and cross-platform gates

The final real-screen first-candidate P95 values remain above the 20 ms target: **62.5448 / 32.9194 / 63.5118 ms**. The direct host path is within its separate local budget, but it does not replace the real-screen measurement. Installer creation, installation under a separate Windows user, and code signing remain unverified; NSH produced an `.iss` description, not a signed installer. An independent gstack/design-builder review is also unverified, so this evidence does not claim that review.

Linux native implementation and display/input acceptance are blocked by the lack of a runnable Linux environment and display backend. Android IME implementation and acceptance are blocked by the lack of Android SDK/NDK/JDK/Gradle and emulator/device access. These gates must be satisfied before either target is described as implemented or supported.


No TSF or other system-wide IME integration, AI features, Linux fcitx5, Android, installer signing, or independent design-builder review is included in this foundation.
