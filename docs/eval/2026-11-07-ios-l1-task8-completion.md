# iOS L1 Task 8 completion record

日期：2026-11-07。本文记录 Task 8 在当前分支上的逐阶段执行结果；不是自动化绿灯、原生对齐、设备、发布或合并批准。设计与行为以 [iOS spec](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md) 为唯一真相，执行计划见 [Task 8 completion plan](../superpowers/plans/2026-11-07-ios-l1-task8-completion.md)。

**初始状态：** 当前产品实现为 `1a40a840aca51b021a3988c49afa8f970d5d6e98`；其后为文档提交 `3e4e4760772df367d84e57af6a6e287a81cf74eb`、Task 8 计划 `26197673da0e724ff9ffd1cbb057c036a9701a8a`、初始记录 `4609a03cd93dca21152fcc5bb41c1a099c7e4d64`。三项 scoped residual correction 已有定向 RED→GREEN，但原 whole-branch/scoped review verdict 仍是 `Issues found / Needs fixes`，Task 8 尚未完成。

## 1. 固定源码身份

| 项目 | 值 |
|---|---|
| 工作树 / 分支 | `.claude/worktrees/ios-l1-keyboard` / `worktree-ios-l1-keyboard` |
| feature merge-base | `d8f8cc9870ec335ebfc6414b77fa2f4c50dafb33` |
| 当前 product source | `1a40a840aca51b021a3988c49afa8f970d5d6e98` |
| product tree | `22482146a11aeee223c16578bd0d68409d4e5621` |
| current docs HEAD | `4609a03cd93dca21152fcc5bb41c1a099c7e4d64` |
| current docs tree | `d95e62dfa5cfda38fdd1a445118ba6a57854e270` |
| tracked state | Task 1 初始核对 clean；Task 2 worker 完成后仍 clean |

## 2. Evidence tiers and claims boundary

- **Current-source local automation:** only results whose command, result bundle, coverage and source identity point to the current product source are current evidence.
- **Hostless/simulator:** proves selected Swift/Rust/FFI/layout behavior only; it does not prove installed keyboard, iOS 26, actual iPad runtime, native material/font parity, live VoiceOver, performance or memory.
- **Native reference:** iOS 27 baseline crops/measurements remain separate from production canvas captures; no hostless capture is a native parity waiver.
- **External/device:** requires an authorized signed/device/runtime environment and is not executed by a worker without that authorization.
- **Central verification:** `NOT_READY`, `UNMAPPED` and historical Cargo-guard uncertainty remain independent gates.

## 3. Stage results

| Stage | Status | Evidence / limitation |
|---|---|---|
| Task 1 — freeze baseline and ledger | PASS | Product/source identity, evidence tiers and clean-state rules recorded; final link/diff check remains part of this docs update. |
| Task 2 — current-source local automation | PASS (bounded) | Worker `a0ca6502d65671861`: guarded fmt/clippy/FFI, SwiftPM, Python tooling and simulator gate all exit 0; 507 Rust tests, 55 SwiftPM tests, 32 tooling tests, 25 declared simulator tests. Evidence is hostless/simulator only; 2 Rust performance/resource tests ignored. |
| Task 3 — boundary/warning/SourceKit disposition | PARTIAL / bounded | Static boundaries PASS; SourceKit diagnostics remain unresolved IDE/indexing state, not reproduced compiler failures. Full report: `.superpowers/sdd/2026-11-06-ios-l1-keyboard-implementation/task-8-task3-report.md`. |
| Task 4 — native parity | OPEN / CONDITIONAL | V1–V6 are binding; no visual waiver. |
| Task 5 — device/runtime matrix | BLOCKED / NOT RUN | Requires authorized iOS 26/device/installed-keyboard environment. |
| Task 6 — final adjudication | NOT READY | Cannot close until evidence rows are reconciled. |

## 4. Task 2 evidence and warnings

Worker report: `.superpowers/sdd/2026-11-06-ios-l1-keyboard-implementation/task-8-task2-report.md`.

- Guarded Rust commands passed one at a time with `/tmp/lingxi-cargo.lock` then `/tmp/lingxi-cargo-build.lock`, exclusive `fcntl.flock`, offline mode and the repository 4 GiB memory admission. No memory quantity is claimed because the wrapper does not emit it.
- `cargo fmt --all --check`, `cargo clippy --all-targets --all-features --offline --locked -D warnings`, and `cargo test -p ffi --offline --locked` exited 0. FFI result: 507 passed, 0 failed, 2 ignored (`formal_resource_engine_key_latency`, `real_ffi_navigation_measurement`).
- `swift test --package-path apple/ios --enable-code-coverage` exited 0 with 55 passed; Python tooling exited 0 with 32 passed; `run-ios-gates.sh --simulator` exited 0.
- Simulator result: 25 declared tests passed, 0 failed/skipped, 52 parameterized cases; iPhone 18 Pro, iOS 27.2 build `24B8117`, arm64. `xccov` overall is 3,804/7,116 executable lines (53.45699831365935%); this is not a whole-product 80% proof.
- Raw simulator log retains App Intents metadata messages, `CanvasFlowFixture.swift:83:18` iOS 26 `init(frame:)` deprecation, and UAFAssetProvider/UAFAssetManager `SUCoreError Code=8113` entitlement messages. Structured `runtimeWarnings: []` does not erase those raw-log warnings.
- The worker’s first fmt capture marker failed and the exact command was rerun successfully; both facts remain recorded rather than hidden.

## 5. Task 3 boundary and diagnostic disposition

Worker report: `.superpowers/sdd/2026-11-06-ios-l1-keyboard-implementation/task-8-task3-report.md`.

- iOS/Rust platform boundary: PASS; no AppKit/IMK/Carbon in iOS targets and no Apple/UIKit imports in audited Rust FFI/engine sources.
- Proxy ownership: PASS; product `UITextDocumentProxy` writes remain inside `@MainActor KeyboardSession`; test-only proxy hosts are fixtures.
- Canonical ABI: PASS; the iOS header is a forwarding wrapper to `core/crates/ffi/include/lingxi_track_a.h`; no duplicate Swift declarations.
- Current iOS L1 constructs no network/cloud provider, speech, clipboard-content, Keychain or Security API path. Reserved `cloudApiKey` configuration is schema-only and not consumed by L1.
- Foundation-only `AsciiStructureContext.swift` reuse is intentional and does not enter `LingxiIOSShared` SwiftPM.
- `No such module 'LingxiIOSLayout'` and `Extra argument 'wideDiagnostic' in call` remain unresolved SourceKit/module-indexing diagnostics; current selected Xcode evidence passes and neither was reproduced as a compiler failure. No IDE root-cause fix is claimed.
- AppIntents, deprecated test fixture API and UAF/SUCoreError 8113 warnings are retained; no entitlement/policy workaround was made.

## 6. Current blockers retained

- Strict native V1–V6 remains OPEN: system icon/material/font/legend placement, prediction/toolbar and equivalent composition order, and bottom-surface differences are not all proven equal.
- iOS 26 runtime, installed keyboard, actual iPad runtime, Full Access/App Group transitions, live VoiceOver/Dynamic Type/Globe, hardware performance percentiles, extension memory/jetsam/recovery, runtime network interception and production dictionary quality remain NOT RUN.
- SourceKit `No such module 'LingxiIOSLayout'` and `Extra argument 'wideDiagnostic' in call` remain an IDE diagnostic disposition item; the prior selected Xcode build passed, but the IDE root cause was not diagnosed.
- Central `/verify` remains `NOT_READY/UNMAPPED`; historical Task 6 Cargo guard compliance remains `UNVERIFIED`.

## 7. Completion checklist

- [x] Task 1 exact product/docs Git identity and initial clean state recorded.
- [x] Task 2 worker final Git identity was clean; all evidence paths are current-source or explicitly labeled.
- [x] Task 3 static boundary/warning/SourceKit disposition recorded; IDE root cause remains unresolved.
- [ ] Task 4 native parity closed or explicitly adjudicated with current evidence.
- [ ] Task 5 device/runtime matrix completed or separately recorded as blocked/not run.
- [ ] Local links resolve and `git diff --check` passes after this update.
- [ ] No generated binaries, credentials, screenshots with private host content or build outputs are tracked.
