# NSH cross-platform UI validation report

Date: 2026-11-13
Status: `DONE_WITH_CONCERNS`
Validation source commit: `697d8d87effc8fa21fd588bb0dcd6b6ff13f74e3` (`refactor: isolate desktop native platform construction`)
Task 1 design commit: `ce1ce59b` (`docs: define cross-platform NSH UI boundaries`)
Baseline repository commit: `67c21579` (`chore(windows): ignore generated platform-only lockfile`)
Worktree: `D:/Workspace/Lingxi/.worktrees/cross-platform-ui`

## Scope and status

This report closes the documentation and release-gate work for Task 7. It records the Windows desktop contract and native evidence, points to the shared desktop architecture, and preserves the environment gates for the targets that could not be verified.

| Target | Status | Evidence boundary |
| --- | --- | --- |
| Windows desktop | Implemented and tested | Shared `nsh/desktop` TSX consumes the stable `DesktopHost` contract. Windows host/config/resource tests, NSH checks/tests, release packaging, real input, settings, resource failure, and native visual evidence are available. |
| Linux desktop | Design-defined; native implementation and acceptance blocked | The recorded machine has no Linux target, WSL distribution, Docker/Linux runner, or runnable Linux display backend. The Windows probe reported `error the Linux host exited with exit code: 1` and `nsh-linux-host runs on Linux`; this is a capability failure, not a Linux support result. |
| Android IME | Design-defined; native implementation and acceptance blocked | The recorded machine has no `ANDROID_HOME`/SDK, Java, Gradle, ADB, Android runtime, emulator, or device. `nsh run --target android nsh/desktop` reported `error Android SDK not found: install it and set ANDROID_HOME`. No unverifiable Android project was created. |

The approved design metadata now reads `状态：已批准（Task 1 决策提交 ce1ce59b）`. The design still defines Linux and Android boundaries without claiming their native implementation.

## Source and resource identity

The validation source was commit `697d8d87effc8fa21fd588bb0dcd6b6ff13f74e3`. The shared core dictionary inputs used by the Windows staging/build workflow were:

| Resource | Bytes | SHA-256 |
| --- | ---: | --- |
| `core/data/out/base.lx` | 53,270,120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| `core/data/out/domain.lx` | 38,329,568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |

The release output created by the build script was `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe`, 65,992,704 bytes, SHA-256 `b8a282519ddd8707c45eb4d7e10cd43c0d3305c2e60f96cbc91f0370a45019d8`. The generated ZIP was 75,018,417 bytes, SHA-256 `d31c88569861220bb6cc272bd0c7707e6d3aa58f2f2eaf3e38cc0c2746418b33`. The generated `.iss` description was 1,332 bytes, SHA-256 `2422e0b8b52e30f867de003b8fbcaa96f075f40b23dadabb07a82cfa275d6c93`.

Generated dictionaries, `manifest.json`, the `.nsh` output directory, the ZIP, the `.iss` file, and other package artifacts remain ignored and are not committed. During parent acceptance, the listed executable, ZIP, `.iss`, five screenshots, and `direct-render-report.json` were rechecked at their recorded paths; file sizes and SHA-256 values matched this report. The staged manifest was also checked against the recorded `base.lx` and `domain.lx` identities.

## Toolchain and machine

- Windows 11 build `28000`, 13th Gen Intel Core i9-13900H, 20 GiB RAM.
- NSH `0.5.0 (f4d68f7)`.
- Rust `1.99.1 (58cf8f9c3 2026-10-13)`.
- Cargo `1.99.1 (5f94df478 2026-08-27)`.
- Bun `1.4.4` (no root `package.json` exists, so the root `bun run check` check is not applicable).
- Windows PowerShell `5.1.28000.3365`.
- Windows release measurements used 20 warmups and 201 measured samples.

## Commands and results

The focused Windows checks were run from the worktree root:

```text
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe check nsh/desktop
PASS: checked lingxi-desktop; TypeScript and Rust native crate built.

C:/Users/zou/AppData/Local/nsh/bin/nsh.exe test nsh/desktop
PASS: 52 tests: 52 passed, 0 failed.

powershell.exe -NoProfile -ExecutionPolicy Bypass -File D:\Workspace\Lingxi\.worktrees\cross-platform-ui\nsh\desktop\scripts\build-windows.ps1
PASS: release runner built and Windows package output was produced.
```

`build-windows.ps1` stages the official dictionaries and manifest, runs `cargo test --manifest-path platform-only/windows/Cargo.toml`, runs `nsh check`, runs `nsh test`, and runs `nsh package --target windows`. The package output contains the release executable, ZIP, and `.iss` description listed above. The first attempted invocation from Bash passed a mangled relative path to PowerShell and failed before script execution; the absolute Windows path above is the successful invocation.

The full Windows Rust evidence recorded by Task 2 is 32 passed tests: 1 library, 9 config, 15 host L1, and 7 resource tests. The Task 2 report also records rustfmt and `git diff --check` passing, and a source review showing unchanged public TypeScript exports, key mapping, C ABI, and host forwarding semantics.

The root-level `bun run check` was not run because the repository has no root `package.json`; there is no root Bun package to check. No Linux or Android package check was run because those packages and their native environments are not present.

## Windows latency evidence

The foundation measurements below precede the final latency-plan validation recorded later in this section. They retain the approved real-screen definition and are separate from the direct host timing:

| Measurement | P50 | P95 | P99 | Max | Gate |
| --- | ---: | ---: | ---: | ---: | --- |
| Direct `WindowsHost::process_key` + owned snapshot | 1.4189 ms | 1.9224 ms | 2.1843 ms | 2.2880 ms | Local host timing only |
| SendWait `n` to first candidate highlight changing a real screen pixel | 31.5297 ms | 33.9529 ms | 62.6547 ms | 63.2300 ms | P95 target 20 ms: **not met** |

The real-screen probe uses 1x1 GDI polling, 201 samples after 20 warmups, and starts its stopwatch immediately before the synchronous `SendWait('n')` call, so the measured interval includes OS key injection through the first candidate pixel change. It samples one fixed pixel inside the first candidate button and treats an RGB-distance change above 60 as visibility. This indirect display measurement does not claim coverage of other refresh rates, window positions, candidate layouts, or rendering paths.

Three additional 201-sample rounds after reverting the requestAnimationFrame experiment were:

| Round | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| 1 | 31.2743 ms | 32.9789 ms | 33.4815 ms | 62.6758 ms |
| 2 | 62.6383 ms | 63.8397 ms | 64.4964 ms | 64.9310 ms |
| 3 | 62.5670 ms | 63.9205 ms | 64.5311 ms | 67.7557 ms |

The display-phase result remains above the P95 target in every round. The stronger application-level `requestAnimationFrame` experiment made the result worse (`P50 31.4792 ms`, `P95 62.2745 ms`, `P99 62.6965 ms`, max `65.5953 ms`) and was removed. The Windows README retains the reproduction command:

```powershell
cargo run --release --manifest-path platform-only/windows/Cargo.toml --example l1_perf
powershell -NoProfile -ExecutionPolicy Bypass -File platform-only/windows/scripts/measure-ui-latency.ps1 -Samples 201
```

### Final first-candidate latency-plan validation

Date: 2026-11-13. This follow-up validates unchanged application code at `514f7cc85dd13c141838f66e42c58e55300b3d2a` on `nsh-latency`; the earlier foundation source/package identities above remain historical evidence. The final package is the unchanged Task 1 release executable, and its packaged dictionaries match the Task 1 metadata and official core inputs:

| Final input | Bytes | SHA-256 |
| --- | ---: | --- |
| `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe` | 66,013,696 | `6cc9cf6365a45c7d92251192f14248771258c3d4e9233a239a858b06ab1ee828` |
| Packaged `base.lx` | 53,270,120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| Packaged `domain.lx` | 38,329,568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |

Task 2's direct release host measurement was P50 **1.3645 ms**, P95 **1.6172 ms**, P99 **1.8975 ms**, max **2.1076 ms** (20 warmups, 201 samples). The timed region includes cloning the input key and `WindowsHost::process_key` through owned snapshot return, excluding OS injection, NSH rendering and screen presentation. The previously recorded temporary instrumentation found the host/controller path below 3 ms and candidate measurement/layout below 0.8 ms. Task 2's real-screen P95 values were **32.6871 / 64.0412 / 63.9454 ms**, reproducing Task 1's **32.9620 / 63.6233 / 63.3944 ms**. The direct-host P95 is 4.95% of Task 2's lower pixel P95; these distinct measurements locate repository-owned computation far below the display gap, without measuring the exact time of an NSH present.

The inspected input/controller path synchronously returns and applies the snapshot before updating the Workbench signals. Initial `n` input has no commit and therefore does not schedule commit persistence. Candidate layout is a bounded computed calculation. The inspected repository exposes no frame scheduler, swap-chain, vsync, present, refresh-rate or compositor control. The roughly 31–33 ms and 62–65 ms pixel bands on the reported 32 Hz Remote Display Adapter are consistent with an external compositor/presentation boundary. They do not isolate a particular runtime or driver cause. Task 3 was explicitly skipped; no speculative application optimization was introduced.

Three final measurements ran sequentially against the same verified package/window/display after the final code state. Each unchanged probe invocation performed 20 warmups and 201 samples, observed the fixed 1×1 GDI pixel `(452,729)`, used UI Automation outside the timed region, and started the stopwatch immediately before synchronous `SendWait('n')`, including OS injection through the first RGB-distance change above 60:

| Final run | P50 | P95 | P99 | Max |
| --- | ---: | ---: | ---: | ---: |
| 1 | 31.7492 ms | 62.5448 ms | 63.3902 ms | 63.9386 ms |
| 2 | 31.3095 ms | 32.9194 ms | 33.8282 ms | 63.4746 ms |
| 3 | 32.5040 ms | 63.5118 ms | 64.1316 ms | 64.9841 ms |

**Gate decision: boundary isolated; the ≤20 ms P95 target is unmet in all three final runs.** No new optimization or behavioral change was retained. Further progress requires an independently measured NSH frame/present boundary or a supported runtime control. This evidence covers this package, machine, display and input path only; it does not establish broader Windows performance support.

Machine-readable results, identity checks and check logs remain outside Git at `C:/Temp/lingxi-nsh-latency-20261113-task4/` (`run-1.json`, `run-2.json`, `run-3.json`, `initial-identity.json`, `final-identity.json`). Each run used:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File D:/Workspace/Lingxi/.worktrees/nsh-latency/platform-only/windows/scripts/measure-ui-latency.ps1 -Samples 201 -Output C:/Temp/lingxi-nsh-latency-20261113-task4/run-1.json
```

The second and third invocations changed only the output filename to `run-2.json` and `run-3.json`. Required checks were run with these exact commands:

```powershell
cd platform-only/windows
cargo test --all-targets
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe check D:/Workspace/Lingxi/nsh/desktop
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe test D:/Workspace/Lingxi/nsh/desktop
```

All passed: 1 library + 9 config + 15 host L1 + 7 resource tests and the example target (0 tests); NSH checked TypeScript/built the Rust crate and passed 52/52 tests. The Rust command ran in the implementation worktree's package directory. The mandated absolute NSH commands target the primary checkout, which is clean at the same application base; no alternate path is substituted for those checks. This follow-up changes only the Windows README and this report. Public contracts, timing scripts and application source remain unchanged; no generated artifact is included. The release and cross-platform gates below remain in force.

## Presentation-boundary investigation (2026-11-13, `nsh-presentation`)

This section closes Task 4 of the [presentation-boundary plan](../plans/2026-11-13-nsh-windows-presentation-boundary.md) using accepted Tasks 1–3. It is a separate investigation from the foundation and final latency-plan validation above; their source/package identities and timing rows remain historical. Outcome: **boundary characterized**, `DONE_WITH_CONCERNS`. No source experiment was justified or run, and the ≤20 ms P95 gate remains unmet.

### Frozen package and environment

Task 1 built the release package at initial HEAD `ce31d124f30f35bd722316a4c02c5fb8d0944f96` in `D:/Workspace/Lingxi/.worktrees/nsh-presentation`. Existing official main-checkout dictionaries were staged into the worktree's ignored inputs before the unchanged build script ran. No source, package or measurement-script change followed measurement; Task 3 made no experiment or rebuild.

| Investigation input | Bytes | SHA-256 |
| --- | ---: | --- |
| `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe` | 66,030,592 | `5640a93f7c04dc611d37a924600539c0cb3dc10c77f547fbe34a3b1d3eb46b23` |
| Packaged `base.lx` | 53,270,120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| Packaged `domain.lx` | 38,329,568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |

Environment recorded by Task 1:

- Windows 11 Professional `10.0.28000`, build `28000`, 64-bit; QEMU `Standard PC (Q35 + ICH9, 2009)`, 21,452,304,384 bytes RAM.
- PowerShell `5.1.28000.3365`; Cargo `1.99.1 (5f94df478 2026-08-27)`; Rust `1.99.1 (58cf8f9c3 2026-10-13)`.
- Session `RDP-Tcp#0`, client `MacBook-Pro-M3`; RDP connection inferred from the session name and Remote Display Adapter.
- Active Microsoft Remote Display Adapter, driver `10.0.28000.3365`; 3024×1898, 32 Hz, 200% scaling / window DPI 192.

| Display environment | Resolution | Refresh | Scaling | Connection | Status |
| --- | --- | ---: | --- | --- | --- |
| Microsoft Remote Display Adapter | 3024×1898 | 32 Hz | 200% / 192 DPI | RDP | Three valid sequential runs |
| Second display environment | unavailable | unavailable | unavailable | unavailable | `comparison_unavailable`: Intel(R) Iris(R) Xe Graphics was present without current resolution or refresh rate; no second environment was available without installing tools or changing the app |

### Frozen timing contract and rows

The unchanged `platform-only/windows/scripts/measure-ui-latency.ps1` measured the release package with 20 warmups and 201 samples per invocation. All three valid sequential runs observed the same fixed 1×1 GDI pixel `(158,435)`, selected inside the first candidate button. The stopwatch starts immediately before synchronous `SendWait('n')`; timing includes OS injection through the first RGB-distance change above 60. UI Automation locates the candidate outside the timed region. No run was excluded, no probe validity failure occurred, and no app restart was required.

| Investigation run | Samples | Pixel | P50 | P95 | P99 | Max | Validity |
| --- | ---: | --- | ---: | ---: | ---: | ---: | --- |
| 1 | 201 | `(158,435)` | 61.8171 ms | 63.6063 ms | 64.3555 ms | 68.8274 ms | valid |
| 2 | 201 | `(158,435)` | 31.3750 ms | 33.0539 ms | 33.4259 ms | 64.8238 ms | valid |
| 3 | 201 | `(158,435)` | 31.2967 ms | 32.2648 ms | 33.0015 ms | 62.6000 ms | valid |

The carried-forward direct release-host row is historical evidence from the earlier latency validation:

| Historical measurement | P50 | P95 | P99 | Max | Scope |
| --- | ---: | ---: | ---: | ---: | --- |
| Cloned input through `WindowsHost::process_key` and owned snapshot return | 1.3645 ms | 1.6172 ms | 1.8975 ms | 2.1076 ms | Host only; excludes OS injection, NSH rendering and screen presentation |

That direct-host row used 20 warmups and 201 samples, but was not rerun against this investigation's frozen executable. Its P95 is 2.54% / 4.89% / 5.01% of the respective pixel P95 rows, below the prior 10% attribution threshold; these are host-only, cross-package comparisons. The earlier host/controller <3 ms and candidate measurement/layout <0.8 ms observations are also historical and cross-package. They corroborate the gap beyond measured repository stages, but do not establish a same-package end-to-end decomposition. None of these host/app timings measures the first visible pixel. The GDI observation is indirect and covers this package, input, display and window position only.

### Supported boundary and explicit stop

Accepted Task 2 outcome: `external_boundary_confirmed`. The input path synchronously processes `n`, copies the FFI frame into an owned snapshot, applies the controller snapshot and updates Workbench signals; candidate text measurement and bounded layout follow. Initial `n` has no commit, so it does not schedule commit persistence; settings reads occur at startup or explicit Preferences operations.

The resolved `nsh-core` 0.5.0 `Core::commit()` returns `Option<MountBatch>` for the platform caller. Its batch contains ordered mount items to apply within a UI frame. This identifies the engine-to-runtime/platform handoff, without exposing a presentation-timing control to the application. No application-accessible supported frame scheduler, invalidation/refresh request, swap-chain, vsync, explicit present, refresh-rate or compositor control was identified in the inspected application, host and resolved engine contract. The inspection does not establish absence of internal runtime/platform scheduling or presentation mechanisms.

The remaining timing is beyond the measured app/host stages for this tested package/input/display. Pixel bands alone and the historical timing comparisons do not identify a particular runtime, driver, OS or compositor cause. Task 3 explicitly stopped without source or test changes, a speculative experiment, a rebuild or new timing rounds.

**Gate decision: boundary characterized; all three ≤20 ms P95 rows remain unmet (63.6063 / 33.0539 / 32.2648 ms).** A second display comparison is unavailable. Further optimization requires independently measured presentation evidence or an identified supported application-accessible control. This conclusion does not establish broader Windows performance support.

### Task 4 checks and evidence scope

On 2026-11-13, from the investigation worktree, the required commands were run exactly as follows:

```text
# Worktree package directory
cd platform-only/windows && cargo test --all-targets

# Worktree root; mandated absolute NSH targets
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe check D:/Workspace/Lingxi/nsh/desktop
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe test D:/Workspace/Lingxi/nsh/desktop
```

| Check | Exit | Result |
| --- | ---: | --- |
| Worktree Windows `cargo test --all-targets` | 0 | 32 passed: 1 library, 9 config, 15 host L1, 7 resources; example target passed with 0 tests |
| Absolute NSH `check` | 0 | Checked `lingxi-desktop` and built its Rust crate |
| Absolute NSH `test` | 0 | 52 tests: 52 passed, 0 failed |

The NSH commands intentionally target the primary checkout `D:/Workspace/Lingxi/nsh/desktop`, as required by the plan; they are not a worktree-targeted check or a new validation of the frozen release executable. No alternate relative path was substituted. Tests were not added or updated because this task changes documentation only.

Task 1 machine-readable evidence remains outside Git at `C:/Temp/lingxi-nsh-presentation-boundary-20261113/`: `identity-after.json`, `environment.json`, `run-1.json`, `run-2.json`, `run-3.json`, and `verification-final.json`. The probe emits aggregate percentile rows, not raw per-sample arrays. Accepted Tasks 1–3 and the Task 4 report are ignored under `.superpowers/sdd/2026-11-13-nsh-windows-presentation-boundary/`; Task 4 retains the unchanged measurement evidence and adds no external artifact. This follow-up edits only `platform-only/windows/README.md` and this verification report. It preserves historical validation sections, public contracts and the timing definition; no source, script, generated or packaged file is included. Fresh task and whole-branch independent review remain acceptance steps for the supervising session; this section claims documentation self-review only.

## Windows native behavior and visual artifacts

The retained native QA directory is `C:\Temp\lingxi-native-qa-20261113`:

- `light-horizontal-280.png` — SHA-256 `2ff55b09da3d1fb6785863a4d292e6d7a95b882085928d029df613356f36ec01`.
- `light-vertical-800.png` — SHA-256 `104e7a73cb3e14f4a0b0b6339bd8dff417914786a880fd1251c581a853330ead`.
- `light-vertical-800-resize-700x500.png` — SHA-256 `c752c163141968cd27cee9c0072d852779da80520d03bad3fc7aee341b57ea4c`.
- `dark-vertical-800.png` — SHA-256 `928ea7cc18a2738a86f7ec09be4811e3dc27b43c55b5baecd0c762a2c0154682`.
- `light-vertical-800-after-restart.png` — SHA-256 `104e7a73cb3e14f4a0b0b6339bd8dff417914786a880fd1251c581a853330ead`.
- `direct-render-report.json` — SHA-256 `d506189000428c0c59403aa7082b9efbac796e569cde91384008061c79b9fb22`.

The report records passing checks for horizontal candidates at width 280, vertical candidates at width 800, resize to 700x500, dark rendering, restart persistence, and candidate rendering after restart. The current settings scroll surface did not expose UI Automation `ScrollPattern`; these screenshots use isolated config states and do not claim a new direct Preferences slider/orientation click-path result. Earlier evidence did exercise the Preferences controls and read back saved values after restart.

A real native Workbench smoke test typed `nihao`, produced candidates, paged with `=`/`-`, and committed `你好` with digit `1`. Packaged-resource failure displayed a missing `base.lx` error rather than using checkout files. Malformed isolated `config.json` displayed a JSON error and left the file SHA-256 unchanged.

## Release and review gates

- Installer creation, installation under a separate Windows user, and signing are incomplete. Inno Setup is not installed; the generated `.iss` is a description, not an installer.
- Linux native implementation and acceptance remain blocked by the missing Linux runner/display backend. Required future evidence is a runnable Linux host, resource/config tests, real window input/settings/resize, screenshots, and independent Linux P50/P95/P99 measurements.
- Android native implementation and acceptance remain blocked by missing Android SDK/NDK/JDK/Gradle and emulator/device access. Required future evidence is a reproducible toolchain, JVM/instrumented/native lifecycle tests, real `InputConnection` composition/commit behavior, screenshots, and separate emulator/device P50/P95/P99 measurements.
- An independent gstack/design-builder review is unverified. This task performs a documentation self-review only and makes no independent-review claim.
- No platform leakage, FFI semantic change, unsafe config fallback, stale candidate commit, generated client edit, dictionary commit, or packaged artifact commit was found in the Task 2 implementation or this documentation scope.

## Changed files

- `README.md`
- `platform-only/windows/README.md`
- `docs/architecture/platform-boundary.md`
- `docs/superpowers/specs/2026-11-13-nsh-cross-platform-ui-design.md` (stale approval metadata corrected)
- `docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md`

Tests added or updated: none; this task changes documentation only.

## Final verification requirements

Before integration, run:

```powershell
git status --short --branch
git log --oneline --decorate -12
git diff --check
git diff --cached --exit-code
```

Expected final state is a clean worktree with only the intended conventional documentation commit(s), no staged files, and no push. Generated resources, package artifacts, screenshots, and reports retained in ignored/external paths must remain outside the commit.
