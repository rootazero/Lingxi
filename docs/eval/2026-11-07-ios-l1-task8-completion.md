# iOS L1 Task 8 completion record

日期：2026-11-07。本文记录 Task 8 在当前分支上的逐阶段执行结果；不是自动化绿灯、原生对齐、设备、发布或合并批准。设计与行为以 [iOS spec](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md) 为唯一真相，执行计划见 [Task 8 completion plan](../superpowers/plans/2026-11-07-ios-l1-task8-completion.md)。

**初始状态：** Task 2/3 的产品证据基线为 `1a40a840aca51b021a3988c49afa8f970d5d6e98`；Task 4 在其后新增了有原生证据支持的紧凑 iPad 副标修复，当前产品 HEAD 为 `aa26cf5d82704b17de6514eac68546721663bc7e`。其间包含文档提交 `3e4e4760772df367d84e57af6a6e287a81cf74eb`、Task 8 计划 `26197673da0e724ff9ffd1cbb057c036a9701a8a`、初始记录 `4609a03cd93dca21152fcc5bb41c1a099c7e4d64` 和 Task 2/3 证据记录。Task 4 scoped review 已 `PASS / APPROVED`；本次补充完成了 iOS 26.5 模拟器的有限运行时验收，但物理设备、已安装键盘和完整原生视觉验收仍未完成。

## 1. 固定源码身份

| 项目 | 值 |
|---|---|
| 工作树 / 分支 | `.claude/worktrees/ios-l1-keyboard` / `worktree-ios-l1-keyboard` |
| feature merge-base | `d8f8cc9870ec335ebfc6414b77fa2f4c50dafb33` |
| current product source | `aa26cf5d82704b17de6514eac68546721663bc7e` |
| current product tree | `164b576ba63392f524354735bcdc80706ea5e99f` |
| Task 2/3 evidence source | `1a40a840aca51b021a3988c49afa8f970d5d6e98` / `22482146a11aeee223c16578bd0d68409d4e5621` |
| last product HEAD | `aa26cf5d82704b17de6514eac68546721663bc7e` |
| last product tree | `164b576ba63392f524354735bcdc80706ea5e99f` |
| tracked state | Task 4 worker and scoped reviewer both ended clean; this record is the next docs-only update |

## 2. Evidence tiers and claims boundary

- **Current-source local automation:** only results whose command, result bundle, coverage and source identity point to the current product source are current evidence.
- **Hostless/simulator:** proves selected Swift/Rust/FFI/layout behavior and, for the new Task 5 evidence, bounded iOS 26.5 simulator execution; it does not prove an installed keyboard, physical-device behavior, Full Access transitions, native material/font parity, live VoiceOver, performance or extension memory.
- **Native reference:** iOS 27 baseline crops/measurements remain separate from production canvas captures; no hostless or simulator capture is a native parity waiver.
- **External/device:** physical-device and installed-keyboard claims require an authorized signed/device/runtime environment; the iOS 26.5 simulator pass is recorded separately and does not substitute for them.
- **Central verification:** `NOT_READY`, `UNMAPPED` and historical Cargo-guard uncertainty remain independent gates.

## 3. Stage results

| Stage | Status | Evidence / limitation |
|---|---|---|
| Task 1 — freeze baseline and ledger | PASS | Product/source identity, evidence tiers and clean-state rules recorded; final link/diff check remains part of this docs update. |
| Task 2 — current-source local automation | PASS (bounded) | Worker `a0ca6502d65671861`: guarded fmt/clippy/FFI, SwiftPM, Python tooling and simulator gate all exit 0; 507 Rust tests, 55 SwiftPM tests, 32 tooling tests, 25 declared simulator tests. Evidence is hostless/simulator only; 2 Rust performance/resource tests ignored. |
| Task 3 — boundary/warning/SourceKit disposition | PARTIAL / bounded | Static boundaries PASS; SourceKit diagnostics remain unresolved IDE/indexing state, not reproduced compiler failures. Full report: `.superpowers/sdd/2026-11-06-ios-l1-keyboard-implementation/task-8-task3-report.md`. |
| Task 4 — native parity | PASS / APPROVED for scoped change; V1–V6 still open overall | Compact iPad secondary legends corrected for 756pt/834pt with native evidence; scoped review `PASS / APPROVED`. V1/V2/V3/V5 and the non-legend portions of V4 remain open; V6 is a recorded scope difference, not a blanket waiver. |
| Task 5 — device/runtime matrix | PASS (bounded iOS 26.5 simulator) / physical-device gates OPEN | iPhone 17 Pro, iPad Pro 11-inch and iPad mini on `com.apple.CoreSimulator.SimRuntime.iOS-26-5` passed the selected archive-free Xcode suite and bundle/source audits. No physical device, installed keyboard or permission transition was available. |
| Task 6 — final adjudication | NOT READY (final current record) | Local gates, bounded iOS 26.5 simulator evidence and the compact-legend correction are recorded; binding native visual, physical-device, installed-keyboard and central gates remain unresolved. |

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

## 6. Task 4 native parity disposition

Worker report: `.superpowers/sdd/2026-11-06-ios-l1-keyboard-implementation/task-8-task4-report.md`.

Scoped reviewer report: `.superpowers/sdd/2026-11-06-ios-l1-keyboard-implementation/task-8-task4-review.md`.

- Task 4 Spec Compliance: **PASS for the scoped compact-legend change**.
- Task 4 quality: **APPROVED for the scoped compact-legend change**.
- Native 756pt and 834pt crops support the compact mapping; the change is decoration-only at `KeyboardGeometry.swift:213-233`, with existing action semantics, shared visual/hit/accessibility geometry and keyboard height unchanged.
- Focused GREEN: `swift test --package-path apple/ios --filter compactIPadSecondaryLegends` passed 1 test; `swift test --package-path apple/ios --filter KeyboardLayoutTests` passed 10 tests with no failures/skips. The reviewer also verified `git diff --check`.
- V1 remains OPEN for Search/Return icon/color parity; V2 OPEN for native system icons; V3 OPEN for fill/radius/material; V4 is PARTIAL (compact legends fixed, exact font/color/material and primary baseline open); V5 OPEN for prediction/toolbar/composition order; V6 is `RECORDED_SCOPE_DIFFERENCE_NOT_BLANKET_WAIVER`.
- The reviewer’s requested alternate report path did not exist; this is a report-path gap, not a product finding. The controller’s worker/reviewer reports are stored under the implementation SDD directory shown above.

## 7. Task 5 device/runtime gate

Worker report: `.superpowers/sdd/2026-11-06-ios-l1-keyboard-implementation/task-8-task5-report.md`.

- iOS 26.5 runtime `com.apple.CoreSimulator.SimRuntime.iOS-26-5` build `23F77` was available and used. The iPhone 17 Pro (`1458CE26-FE8D-4CC1-AA3A-E49A722EAF1F`), iPad Pro 11-inch (M5) (`1109CD8F-2004-4BE8-82F7-F33B4E67CAF0`) and iPad mini (A17 Pro) (`C2B6BAB2-F8B5-4556-B0DE-62F63F49E222`) archive-free Xcode runs all exited 0.
- Each result bundle reported 25 declarations passed, 0 failed, 0 skipped, 0 expected failures, 32 argument nodes and structured `runtimeWarnings: 0`. Per destination: BuildConfigurationTests 9, KeyboardFlowIntegrationTests 10, KeyboardVisualEvidenceTests 1 and FFI tests 5.
- Built unsigned simulator app resource/embedding/metadata/imported-symbol/dictionary audits and source declaration/dependency audits passed for all three destinations. Selected coverage was 3,804/7,116 (53.45699831365935%) for iPhone and 3,878/7,116 (54.49690837549185%) for each iPad; this is not whole-product 80% coverage.
- Raw logs retain six App Intents metadata warnings and `CanvasFlowFixture.swift:83:18` iOS 26 `init(frame:)` deprecation. No UAF/SUCore occurrence appeared in these three runs. The initial wrong iOS 27 UDID boot failure remains preserved in `apple/ios/.build/task5-ios26/iphone-boot.log` and is not treated as a product failure.
- This is a bounded simulator result, not physical-device or installed-keyboard acceptance. No connected physical Apple device was present. The following remain unclaimed: installed keyboard typing E2E, Full Access/App Group transitions, Spotlight/secure-field behavior, actual signed device behavior, live VoiceOver/Dynamic Type/Globe, hardware P50/P95/P99 latency, extension `phys_footprint`, jetsam/recovery, runtime network interception, signing/provisioning and native visual parity. A separate simulator app install/launch and keyboard-settings transition were not exercised.

## 8. Current blockers retained

- Strict native V1–V6 remains OPEN: system icon/material/font/legend placement, prediction/toolbar and equivalent composition order, and bottom-surface differences are not all proven equal.
- Installed keyboard, physical device, Full Access/App Group transitions, live VoiceOver/Dynamic Type/Globe, hardware performance percentiles, extension memory/jetsam/recovery, runtime network interception and production dictionary quality remain NOT RUN.
- SourceKit `No such module 'LingxiIOSLayout'` and `Extra argument 'wideDiagnostic' in call` remain an IDE diagnostic disposition item; the selected Xcode runs pass, but the IDE root cause was not diagnosed.
- Central `/verify` remains `NOT_READY/UNMAPPED`; historical Task 6 Cargo guard compliance remains `UNVERIFIED`.

## 9. Task 6 final adjudication

**Local source correctness:** bounded PASS. Rust fmt/clippy/FFI, SwiftPM, tooling, iOS 27 selected simulator, iOS 26.5 iPhone/iPad simulator runs and static boundary audit passed within their stated scopes. The compact iPad secondary-legend product change is independently reviewed `Spec Compliance: PASS` and `quality: APPROVED`.

**Native visual readiness:** NOT READY. V1, V2, V3 and V5 remain OPEN; V4 is only partially corrected; V6 is a recorded project scope difference and not a blanket waiver. The iOS 26.5 simulator run does not prove native material/font/icon/pixel parity.

**Runtime/device readiness:** NOT READY / PARTIAL. The selected iOS 26.5 simulator and bundle audits passed, but no physical device or installed keyboard extension acceptance was run; Full Access/App Group, live accessibility/Globe, physical performance, extension memory and recovery remain open.

**Central/repository readiness:** NOT READY. Central `/verify` remains `NOT_READY/UNMAPPED`; historical Task 6 Cargo guard compliance remains `UNVERIFIED`. No push, merge, deployment, signing or release approval is implied.

**Whole-branch status:** NOT READY. This record does not convert prior `Issues found / Needs fixes` whole-branch review history into approval, and it does not claim a whole-product coverage threshold or release readiness.

## 10. Completion checklist

- [x] Task 1 exact product/docs Git identity and initial clean state recorded.
- [x] Task 2 worker final Git identity was clean; all evidence paths are current-source or explicitly labeled.
- [x] Task 3 static boundary/warning/SourceKit disposition recorded; IDE root cause remains unresolved.
- [x] Task 4 scoped compact-legend correction reviewed and explicitly adjudicated; remaining V1–V6 gaps stay OPEN.
- [x] Task 5 bounded iOS 26.5 simulator matrix and its physical-device/installed-keyboard limits recorded; no physical-device or permission action was attempted.
- [ ] Local links resolve and `git diff --check` passes after this update.
- [ ] No generated binaries, credentials, screenshots with private host content or build outputs are tracked.
