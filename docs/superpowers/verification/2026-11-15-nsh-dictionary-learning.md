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
