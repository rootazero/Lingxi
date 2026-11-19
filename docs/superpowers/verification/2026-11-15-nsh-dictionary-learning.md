# Windows NSH dictionary and learning verification

Date: 2026-11-15

Source under test: `6f9a2e79e8677849bf42e1ba4b20b239eb276b35`

Status: **INCOMPLETE**. The source and package checks passed, and the packaged GUI launched with isolated child-only `%APPDATA%`. Four dictionary UIA operations passed. Native Open/Save dialog discovery did not complete, and the required `l1_perf` command terminates with Windows `STATUS_STACK_OVERFLOW` before producing samples. The unproven gates remain open below.

## Scope and source changes

Task 5 used the existing Windows package and learning/dictionary implementation. The bounded source changes are:

- `platform-only/windows/src/desktop.rs`: development dictionary paths are normalized at the trusted producer boundary. This removes the known `../../core/data/out` `ParentDir` components before the paths enter the existing library import validation. The existing `dictionary_library.rs` rejection of arbitrary source traversal remains unchanged.
- `nsh/desktop/Workbench.tsx`: picker request tokens are invalidated before a base-dictionary or extension-context mutation and when Preferences closes. A delayed native result therefore cannot apply to a stale context.
- `nsh/desktop/Workbench.fixture.tsx` and `nsh/desktop/Workbench.test.tsx`: a narrow delayed-dialog fixture reproduces the stale-result race and verifies that the stale import is ignored.

Source commit: `6f9a2e79e8677849bf42e1ba4b20b239eb276b35` (`fix(windows): normalize development dictionary paths`). No core, FFI/public ABI, macOS, SDK, generated asset, or dependency change was made.

## TDD and canonical source validation

The producer test was intentionally run against the required Windows manifest. The RED command was:

```powershell
cargo test --manifest-path platform-only/windows/Cargo.toml --lib desktop::tests::development_dictionary_paths_return_normalized_trusted_paths -- --exact
```

It exited 101 at `platform-only/windows/src/desktop.rs:123` with `assertion failed: !base.components().any(|component| component == Component::ParentDir)`. After the producer-only normalization, the same command passed 1/1.

The picker regression failed before the lifecycle fix: the delayed fixture result visibly added `stale-import.lx` after the bundled-base selection changed context. After invalidation was added, the production Workbench suite passed 16 tests with 0 failures:

```powershell
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe test D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop/Workbench.test.tsx
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe check D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop
cargo test --manifest-path platform-only/windows/Cargo.toml --all-targets
```

Results: NSH Workbench 16/16 passed; NSH check exited 0; Windows Cargo all-targets exited without a reported test failure. The official package command was also run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop/scripts/build-windows.ps1
```

It completed the Windows Cargo tests/doc-tests, NSH check/test and package steps and produced the package directory and ZIP recorded below. `git diff --check` passed; its only output was the existing LF-to-CRLF warning.

## Package identity

Machine-generated inventory: `C:/Temp/lingxi-nsh-dictionary-learning-20261115/task5-package-inventory.json`. It was generated before native launches and binds all native evidence to source `6f9a2e79e8677849bf42e1ba4b20b239eb276b35`.

Package directory: `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop/.nsh/out/lingxi-desktop/`

ZIP: `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop/.nsh/out/lingxi-desktop.zip`, 76,617,025 bytes, SHA-256 `ef6839f428bce66f0d1d734d16dbfd3635c0803502cdf1faaa6a8fb6d95c0d34`. The ZIP contains 16 entries, including 11 files.

| Packaged file | Bytes | SHA-256 |
|---|---:|---|
| `lingxi-desktop.exe` | 66,591,744 | `f4d78accc29f4528288b47ec6a89770791623cc75734f62b26a7c00fb35d9385` |
| `nsh/bundle.nshc` | 50,655 | `2150aa7bb0aca737886897105834a35241c1a268d3067d0be5495434c75e3761` |
| `nsh/assets/resources/dictionaries/base.lx` | 53,270,120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| `nsh/assets/resources/dictionaries/domain.lx` | 38,329,568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |
| `nsh/assets/resources/dictionaries/english-words.tsv` | 10,464,985 | `4b06de5e9cb9f4158e56703ec38eedb1a85f84f949af466be57c77cf6abc3540` |
| `nsh/assets/resources/dictionaries/emoji-annotations.tsv` | 133,838 | `5b8ff2f5431d5cce174680ff888b335eabf3e4be4309517ed3bc6ff9ad575845` |
| `nsh/assets/resources/manifest.json` | 899 | `d87077fc64117a11f305d7a76ca90ed8fc0b86c2ee658d280c0b633c60ec9588` |
| `nsh/assets/resources/NOTICE-emoji.txt` | 2,528 | `2fa5cb6fee1f5231138ac4eee2bb821d80466535ed0cff7732e86742a95d1a1f` |
| `nsh/assets/resources/NOTICE-english.txt` | 7,687 | `3106c22080b524bd4402074d41a96ad802f081bf7867228fa862537c21c6a447` |
| `nsh/app.json` | 73 | `7a5e2b74d44ad13698f3abfccce131ead9801f4479f57d348b1f11ed9fe670a1` |
| `nsh/capabilities.json` | 226 | `d91baf3bf4cf607e6c545ee28abdcaf4bb97b6d769d53d73c0fe01aa9bbaabee` |

The machine inventory contains the full SHA-256 for every file and every ZIP entry.

## Native packaged evidence

All launches used `System.Diagnostics.ProcessStartInfo`, `UseShellExecute = false`, and a child-only `%APPDATA%` under `C:/Temp/lingxi-nsh-dictionary-learning-20261115/`. No real user configuration was touched. No physical `SendKeys` or hardware keyboard input was used in this Task 5 evidence.

The launch smoke record is `C:/Temp/lingxi-nsh-dictionary-learning-20261115/native-launch-smoke.json`. The current package stayed alive after five seconds with PID 3180, owned HWND 9896640, title `lingxi-desktop`; no config or learning directory existed before close.

The UI Automation record is `C:/Temp/lingxi-nsh-dictionary-learning-20261115/native-ui-library.json`. It launched the same package at PID 4584/HWND 4391192 and read actual packaged metadata:

- bundled base: 600,000 entries, 434,942 keys, 53,270,120 bytes, SHA-256 `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef`, status available and active;
- bundled domain: 862,255 entries, 841,017 keys, 38,329,568 bytes, SHA-256 `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0`, status available and active.

These UIA cases passed against the packaged production window: opening Preferences, opening the dictionary category, selecting `bundled-base`, and toggling `bundled-domain`.

The script then invoked the production import and export controls. It could not identify an Open or Save top-level window and recorded these cases as FAIL, leaving the overall record `INCOMPLETE`. The reported top-level names included `lingxi-desktop`, `pi`, `此电脑 - 文件资源管理器`, `设置`, `*残余风险： - Notepad`, and `Program Manager`; the Notepad entry is unrelated pre-existing desktop state. Because the native dialog was not identified, no import, overwrite-confirmation, export, duplicate/reject, corrupt/oversized, or cancel result is claimed.

## Performance and remaining acceptance gates

The required command was run in release mode:

```powershell
cargo run --manifest-path platform-only/windows/Cargo.toml --release --example l1_perf
```

It failed before metrics with `STATUS_STACK_OVERFLOW` and `process didn't exit successfully ... (exit code: 0xc00000fd, STATUS_STACK_OVERFLOW)`. One `RUST_MIN_STACK=33554432` release rerun and one debug rerun reproduced the same stack overflow. Therefore this report makes no P50/P95/P99/max claim. The failure is retained as a blocker and no performance source expansion was attempted.

Still unproven for this milestone: full native dialog open/cancel/import/export/overwrite behavior; fixture import mutation and validation boundaries; actual learning-engine selection, nonzero statistics, clear/cancel/idle/paused/LoadBlocked/I/O-error/restart persistence; DPI-sized library/error captures; and `l1_perf` samples. Startup/import I/O was not measured. These are incomplete evidence gates rather than passes inferred from UI labels or fixtures.

## Changed files and review handoff

Source files in commit `6f9a2e79e8677849bf42e1ba4b20b239eb276b35`:

- `platform-only/windows/src/desktop.rs`
- `nsh/desktop/Workbench.tsx`
- `nsh/desktop/Workbench.fixture.tsx`
- `nsh/desktop/Workbench.test.tsx`

Task 5 documentation files are this verification record, the Windows README section, the detailed `.superpowers` report, and the managed agent output. The required documentation commit is `docs(windows): verify dictionary and learning management`.

## 2026-11-19 addendum: later evidence and exact-commit release tests

The preceding sections describe the original attempt. Its failed dialog discovery and `STATUS_STACK_OVERFLOW` remain historical results. The following later evidence is scoped to the source and artifact named in each row; none of it relabels the original package. Receipt paths below are under `C:/Temp/lingxi-nsh-dictionary-learning-20261115/` unless stated otherwise.

| Gate | Evidence and scope |
| --- | --- |
| Native library, learning and captures | The continuation package at `b4f47c4dc2314cf22853a411e24a61291b87d53a` produced a formal ZIP (SHA-256 `ad6d965c2cd5a857f03fa5703b7a57b69a2883cddb95257207025b0c1a6abcc0`; `current-fixed-package-inventory-20261116.json`). Packaged native records demonstrate Open/Save cancel, import without activation, duplicates and corrupt/oversized rejection, base selection and extension enablement, byte-identical base export and the two overwrite outcomes. The four imported/test inputs were unchanged. `current-native-acceptance-20261116fixed.json` includes failed automation cases; use `current-native-final-20261116fixedoverwrite.json` for overwrite and `current-native-maintenance-20261116fixedmaintenance.json` for confirmed statistics clear and pause/restart. The `...fixedpendingretry3.json`, `...fixederrors.json`, and `...fixedioretry3.json` records demonstrate combined pending catalog/source/threshold adoption at idle after one injected selection, LoadBlocked, and a real clear I/O failure with data retained. `current-fixed-native-analysis-final-20261116.json` records 19 owned-HWND captures at DPI 192, physical 2000x1600 or 1280x1600 (logical 1000x800 or 640x800). This was UIA and owned-window automation, not physical typing or a complete visual/error matrix. |
| Formal ZIP and nonempty expressions | The independent Task 5 expression/package review accepted bounded evidence on `99a919ff7b2337ea43acf6ef0f3fec4ac7653c19`. The official build exited 0; the recorded Windows build checks passed 145 tests, canonical NSH check exited 0, and NSH tests passed 110. See `expression-package-20261116/current-release-build-result.json` and `current-package-identity.json` in the same directory. At review time all 11 payloads and matching ZIP entries were verified, including the EXE, UI bundle, formal dictionaries, notices and manifest. ZIP: 76,617,150 bytes, SHA-256 `10834c906414a9bab026871fad72f2f9cf844b6eafa13fea88b8e44c0a70cee8`; EXE SHA-256 `782e7d7b9c1012133e673be6287fb8d60b5cc8a40d7cb22fab378bd53a2eb5e2`. A real direct-ABI probe created and persisted a selected kind-6 expression; the packaged UI then proved cancel, statistics clear while preserving its body, personal-expression deletion and restart, and unrelated nonzero count/n-gram/config retention. `native-evidence-provenance.json` links the probe and launch records to the historical package. This does not prove automatic receipt generation by the Workbench. The shared `.nsh/out` files no longer match these historical hashes and are not evidence for this gate. |
| Host performance | At `99a919ff7b2337ea43acf6ef0f3fec4ac7653c19`, the heap-backed hash buffer correction resolved the earlier stack failure. `residual-20261116/l1-perf-green.log` records release `l1_perf` (20 warmups, 201 samples): P50 1.206700 ms, P95 1.734900 ms, P99 1.959200 ms, max 2.213100 ms. This measures `WindowsHost::process_key` plus owned snapshot only, excluding NSH rendering. Startup/import I/O was not measured. |
| Release resources | The historical all-targets release run exited 101 at the debug-fallback assertion. Test-only `9e4030d0bf6f3745c065ae53ee41f900556541b2` preserved strict production release admission and adjusted the test to assert profile-specific behavior. Focused debug and release each passed 17/17, independently reviewed; raw logs are `C:/Temp/lingxi-nsh-resource-profile-20261118/final-debug.log` and `final-release.log`. |
| Exact committed release all-targets | At `4afa220dbcfccc6ab08d20112fef5b388659673c`, `cargo test --release --all-targets --offline --target-dir D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/core/target` exited 0: **261 passed, 0 failed, 1 ignored** (installed Chinese desktop SAPI/synthesis tokens required; not exercised). This was run from the fresh Git archive's `task-7-follow-up-20261119/source/platform-only/windows` with isolated child data/temp, a package-local untracked generated lockfile, four hash-verified official assets and a shared build-output directory. This was not a repository-root `--manifest-path` run against the live implementation worktree, an NSH check/test run, or a package build. The first archive attempt exited 101 (203 passed, 1 failed, 1 ignored) because the official `emoji-annotations.tsv` was missing for the real emoji test; adding just that verified asset was the only correction. Both results and full logs are kept separately in `task-7-follow-up-20261119/`, including `release-result.json` and `corrected-release-result.json`. |

**Todo #25 / milestone C is complete after the fresh Task 5 and whole-C reviews.** Both returned specification/quality PASS; see `.superpowers/sdd/2026-11-15-nsh-dictionary-learning/task-5-review.md` and `final-review.md`. The separate limitations below remain open and are not C blockers. The formal ZIP is not an installer: Inno Setup 6 was unavailable; a generated `.iss` is not an installer test. No formal ZIP, canonical NSH check/test or native package rerun is claimed for `4afa220d`. The historical package proofs do not establish all native multiline-error, reorder and save-error variants at every size, current NSH pixel/input latency, startup/import I/O, or final physical-keyboard acceptance (still last). The release host tests provide separate evidence for stable extension ordering, save/config failures, and raw Enter/double-pinyin/mode output boundaries; they are not native UI acceptance. No existing mandatory gate is waived.

## 2026-11-19 final current-package reconciliation

Current product source is `a14c36600f322da0188b7967979c25a432b25525`. It differs from the reviewed parent `1f981ea4adf0f3755bbfbf3332466a7e2372829b` only at `platform-only/windows/src/dictionary_library.rs:888`, where `copy_bounded` allocates its 1 MiB copy buffer with `vec![0u8; 1024 * 1024]` instead of a stack array. A direct Release default-main-thread import reproduced `0xc00000fd` before this fix and passed afterward with a byte-identical private dictionary. No packaged NSH crash was observed. Task 12 and this bounded fix have a separate independent PASS in `.superpowers/sdd/2026-11-15-nsh-dictionary-learning/task-12-review.md`.

The committed-source export passed Release all-targets **261/0/1**, explicit NSH check and **124/124** tests. Independent Task 5 review verified 137 byte-identical tracked files and 3,005 CRLF-only transformations, with no other differences; “raw source” is not used as a byte-identity claim. Release `l1_perf` (20 warmups, 201 samples) reports P50/P95/P99/max **1.301500 / 1.472600 / 1.836300 / 2.176800 ms**, excluding NSH rendering. The unchanged official build script then built that committed-source export on D: with six hash-verified official fixtures. Its retained first attempt exited 101 because the TLS fixture could not find OpenSSL; the second child-only PATH run exited 0 and packaged successfully. It produced a ZIP, not an installer.

Current package identity is `D:/Temp/lingxi-nsh-dictionary-learning-20261119/task25-current-source/fixed-a14c3660/package/package-identity.json`. ZIP: **77,152,259 bytes**, SHA-256 `9547ca7b0fdc22076d7e07cc030e59a5b3e6f89bdb8d39855a8bfe835337147c`; EXE: **67,869,184 bytes**, SHA-256 `0cfc8e596ca5ef2d4823b0f427bb05c976a491666739cc0310025f8a6a9fd125`; UI bundle: **52,038 bytes**, SHA-256 `b5dc5dce0df3f8396c72efe2492584a3752c7be4eeaa013b71c67c74677a8acb`. All **11/11** package files match their `lingxi-desktop/` ZIP entries by bytes and SHA-256.

The current package passed a bounded **5/5** native smoke: owned launch, production library page, real official-domain import through an owned native Open dialog, no autoactivation with a byte-identical private copy, and owned 192-DPI 2000x1600/1280x1600 client captures; it closed normally with exit 0. Records and screenshots are under `.../fixed-a14c3660/native/`. The first harness-only path-variable failure is retained. The capture runner was not PMv2; the application window was PMv2 and its actual client rectangles/DPI were recorded.

Complete parent-pinned behavior evidence remains distinct: config 14/14, library persistence/retry/DPI 9/9, dialog/order/export 8/8, genuine expression maintenance 5/5 and combined pending catalog/source/threshold with one-shot commit. The exact one-line delta and fixed current package/smoke connect that evidence without relabeling the old ZIP. Detailed mapping is in `.superpowers/sdd/2026-11-15-nsh-dictionary-learning/task-5-current-evidence.md` and `task-5-report.md`.

The fixed screenshots still show `owned_window_preview_title_count_0`; native capture/#19 and physical keyboard F remain open. No new pixel timing or startup/import-I/O metric is claimed. This reconciliation does not close other Windows milestones or waive their reviews.
