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

The measurements retain the approved real-screen definition and are separate from the direct host timing:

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
