# Task 9 Report: Automated Verification And Acceptance Handoff

- Date: 2026-11-23
- Starting HEAD: `1f408e83`
- Initial verification HEAD: `5e84ec05`
- Windows test harness fix: `2e17c744`
- Mode: automated verification only; no IME installation, VoiceOver run, or subagents

## Verdict

**BLOCKED on manual acceptance, not Task-9 complete.** Rust workspace and focused macOS checks pass. After test-only repairs, all 231 macOS-applicable tests in the Windows manifest pass with test-profile optimization enabled. The default-profile full rerun has not finished, and real installed IME + VoiceOver + keyboard-only evidence was not collected.

## Commits Produced

- `5bfeda72 fix(core): satisfy strict clippy checks` — fixes only branch-introduced strict-clippy failures in the Shuangpin internal unit representation and latency probe.
- `5e84ec05 docs: record shuangpin correctness acceptance` — adds `docs/eval/2026-11-22-shuangpin-correctness-acceptance.md` with commands, actual results, scope, performance references, and the explicit manual BLOCKED section.
- `2e17c744 test(windows): gate platform-specific transport tests` — adjusts only test code to respect the existing native Windows transport boundary.

The performance document was not changed because the acceptance document already contains the final verification references and no new performance measurement was made.

## Step 1: Rust Commands

Executed from `/Volumes/TBU/Workspace/Lingxi-shuangpin-correctness` after `memory_pressure`:

```bash
memory_pressure
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
cargo test --manifest-path platform-only/windows/Cargo.toml
```

### Memory And Formatting

- `memory_pressure`: completed; system-wide memory free 51%.
- `cargo fmt --all --check`: PASS initially and again after the lint repair.

### Clippy: RED Then GREEN

The first exact clippy invocation failed on branch-introduced code:

1. `core/crates/pinyin/src/shuangpin/mod.rs:121` and `:125`: `clippy::expect_used` from converting the internal `consumed` value with `expect`.
2. `core/crates/ffi/examples/installed_dictionary_latency.rs`: `format_in_format_args`, `collapsible_if`, and two `unnecessary_map_or` findings.

Repair in `5bfeda72`:

- `ShuangpinUnit::{Pair,Invalid}.consumed` is now `u8`, matching `Edge::len` and making the invalid conversion unrepresentable instead of panicking.
- `core/crates/pinyin/src/scheme.rs` uses `usize::from(consumed)` for display traversal.
- Probe output and conditionals received semantics-preserving lint repairs.

The final exact clippy invocation passed: `Finished dev profile`, exit 0. Existing behavior tests and the latency protocol smoke passed after the repair; no new production behavior or dependency was introduced.

### Workspace Tests

`cargo test --workspace`: PASS.

- 174 `test result` lines, all `ok`.
- Aggregate: **2518 passed, 0 failed, 11 ignored, 0 filtered out**.
- Session log: `/tmp/task9-workspace-test.log`.

The 11 ignored tests are explicit existing opt-ins, not failures:

- Full release resources: `production_auxiliary_latency_percentiles`, `production_correct_input_and_edit_recall`, `production_sentence_first`, `productive_probes_enter_the_first_l1_page_and_commit_exactly`.
- Long/release timing: `navigation_perf`, `real_ffi_navigation_measurement`, `offline_local_validation_and_apply_distribution`, `formal_resource_engine_key_latency`.
- Explicit capacity/synthetic input: `dated_full_capacity_records_migration_and_warm_path_percentiles`, `full_capacity_churn_records_index_and_resident_high_water`, `parameter_matrix_pack_smoke`.

### Full Windows Command Before the Harness Fix

The exact command exited 101 before running the full suite:

```text
error[E0432]: unresolved import `lingxi_windows::transport`
   --> tests/host_ai.rs:330:25
330 |     use lingxi_windows::transport::{start_post, TransportError};
    |                         ^^^^^^^^^ could not find `transport` in `lingxi_windows`
note: found an item that was configured out
   --> src/lib.rs:18:9
17 | #[cfg(windows)]
18 | pub mod transport;
```

Evidence that this is pre-existing rather than branch-caused:

- `main...1f408e83` does not change `platform-only/windows/tests/host_ai.rs`, `platform-only/windows/src/lib.rs`, or dependency manifests.
- A detached temporary worktree at local `main` (`9b95bf37`) ran `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_ai --no-run` and produced the same `E0432` at the same location.
- Main reproduction log: `/tmp/task9-main-windows-host-ai.log`; branch full-command log: `/tmp/task9-windows-test.log`.
- The temporary main worktree was removed.

`2e17c744` gates only the real loopback transport test (`platform-only/windows/tests/host_ai.rs:327`) on Windows and moves its exclusive imports inside it. The other eight host AI integration tests still run on macOS.

Separately, `cargo test --manifest-path platform-only/windows/Cargo.toml --lib ai::tests::cloud_` on a detached `5e84ec05` worktree exited 101 with two failed assertions: `cloud_grant_admits_only_current_safe_origin_scope_and_nonzero_revision` expected a successful admission on macOS, and `cloud_validation_refuses_authority_and_header_injection` expected the non-Windows configuration validator to reject a backslash in the authority. The fix asserts `ProviderUnavailable` for the valid non-Windows request and asserts the exact consent/key failure reasons on both platforms. It gates only the backslash and percent-encoded authority cases on the Windows native parser; the other endpoint and header-injection cases still run on both platforms.

After fixing compilation, an optimized full rerun reached `host_output` and failed at `tests/host_output.rs:377` (`failed_l3_config_save_preserves_previous_runtime_gate`); the default-profile binary reproduced this in isolation (exit 101). Local transport is deliberately unavailable on non-Windows, so the test now expects admission success on Windows and `ProviderUnavailable` on macOS. On both platforms it still checks that a failed save leaves settings unchanged and preserves the same admission result; `AdmissionClosed` would fail the assertion. No production code changed.

The command also reports an existing unused `PrivacyFact` import warning. It is not the cause of the compile error.

### Focused Windows L1 Verification

Before the harness fix, the full manifest target did not compile on this macOS host, so the branch-relevant suite was also run directly:

```bash
cargo test --manifest-path platform-only/windows/Cargo.toml --test host_l1
```

Result: **PASS — 23 passed, 0 failed, 0 ignored, finished in 405.68 seconds**. This was allowed to run as CPU-bound dictionary work and was not misclassified as a hang. Log: `/tmp/task9-windows-host-l1-test.log`.

### Windows Manifest After the Harness Fix (macOS arm64)

- Default profile: `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_ai` passed 8 tests, 0 failed or ignored, in 0.02 s. The exact `host_output` regression test passed (1 passed, 0 failed or ignored, 30 filtered) in 9.27 s. Logs: `/tmp/task9-child-host-ai-after.log`, `/tmp/task9-child-host-output-after.log`.
- `CARGO_PROFILE_TEST_OPT_LEVEL=2 cargo test --manifest-path platform-only/windows/Cargo.toml`: exit 0; all 16 result lines `ok`, **231 passed, 0 failed, 0 ignored, 0 filtered**; 182.83 s summed across test targets. The optimization level sped up dictionary-heavy tests without filtering tests. Native Windows transport tests and `host_provider` are not exercised on macOS. Log: `/tmp/task9-child-windows-opt.log`.
- The unmodified default-profile full command is also running; no final result is claimed for that run. Log: `/tmp/task9-child-windows-default.log`; its `.exit` file records completion. Existing unused `PrivacyFact` and `Path` warnings were left unchanged.

## Step 2: macOS Commands

Executed from `/Volumes/TBU/Workspace/Lingxi-shuangpin-correctness/apple/macos`:

```bash
swift test --filter FrameGateTests
swift test --filter FFIBridgeTests
```

### FrameGateTests

PASS, exit 0.

- `FrameGateTests.xctest`: 6 tests, 0 failures.
- `BridgeTests.xctest` / `FrameGateTests`: 7 tests, 0 failures.
- Swift Testing run at the end of the same command: 3 tests in 2 suites, all passed.
- Log: `/tmp/task9-swift-framegate.log`.

### FFIBridgeTests

PASS, exit 0, with existing environment skips.

- XCTest: 43 tests, 0 failures, 8 skipped.
- Swift Testing run at the end of the same command: 1 test, passed.
- Skips: `CandidateSliceFFITests` 3, `L2PromotionFFITests` 3, `StatisticsFFITests` 2.
- All eight require `LINGXI_T7_DICT`; it was not set. These are recorded as skipped, not passed.
- Log: `/tmp/task9-swift-ffibridge.log`.

The wider macOS suite was not run: the branch does not change shared test fixtures, and neither focused suite exposed a coupling failure requiring escalation.

## Additional Probe Smoke After Lint Repair

Executed:

```bash
cargo build --release -p ffi --example installed_dictionary_latency
python3 core/crates/ffi/examples/installed_dictionary_latency_smoke.py \
  core/target/release/examples/installed_dictionary_latency \
  "$HOME/Library/Application Support/Lingxi/dict/base/official/2026.11.17.1/base.lx"
```

Results:

```text
PASS empty filter: nonzero exit, zero OP records, no DONE ok
PASS default matrix: 57 OP records with operation-specific metadata
PASS Xiaohe batch64: 3 query records, ns_per_call, query_batch=64
```

This validates protocol behavior only. It is not a new latency comparison or a substitute for performance acceptance.

## Performance Evidence Handoff

No seven-round performance run was repeated in Task 9.

- `docs/eval/2026-11-22-shuangpin-correctness-performance.md` preserves the original 19-operation gate: 18 PASS and the Xiaohe single-call query FAIL.
- `docs/eval/task8-analysis-output.txt` preserves that analysis output.
- `.superpowers/sdd/2026-11-22-shuangpin-correctness-spine/task-8-report.md` records the subsequent batch-64 Xiaohe experiment: Main P95 218 ns, Branch P95 225 ns, +3.211009%, below the unchanged 5% relative gate and 20 ms absolute gate.
- The batch-64 PASS applies only to Xiaohe `l1_first_page_query`; it neither deletes the earlier single-call FAIL nor reapproves the other 18 operations.
- Raw batch-64 evidence remains under `.gstack/baseline/batch64-*`.

Accordingly, this report does not claim a fresh all-operation performance PASS.

## Step 4: Scope Audit

Audited `main...HEAD` after the repair and acceptance commit:

```bash
git diff --name-status main...HEAD
git diff --name-only main...HEAD -- \
  ':(glob)**/Cargo.toml' ':(glob)**/Cargo.lock' \
  ':(glob)**/Package.swift' ':(glob)**/Package.resolved'
git diff -U0 main...HEAD -- . ':(exclude)docs/**' ':(exclude).superpowers/**'
```

Results:

- 22 changed files versus local `main`, including the new acceptance document.
- No dependency manifest or lockfile changes.
- No added code lines implementing `gb2017`, GB/T 34947, Custom, or mixed decoding.
- No new UI and no unrelated AI production change. The initial scope audit covered Shuangpin display/raw-key behavior in `apple/macos/Sources/InputController/InputController.swift`; subsequent macOS changes also cover candidate AX child retention, announcement requests, and deduplication in `apple/macos/Sources/CandidatePanelController/` without changing focus or panel presentation. The L2 change is test-only.
- `git diff --check main...HEAD` additionally reports an existing blank line at EOF in `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md:830`; Task 9 did not alter that design file. The acceptance document's own whitespace was corrected before commit.

**GB/T 34947-2017 remains separately BLOCKED** pending the authoritative complete mapping and independent tests. No mapping was guessed or silently added.

## Step 3: Initial Manual Accessibility Status (superseded by final evidence below)

This child task explicitly prohibited IME installation and VoiceOver work. No real installed worktree IME session, VoiceOver session, or physical/keyboard-only interaction was attempted. The exact missing evidence is a real macOS IME + VoiceOver session with observed announcements and keyboard focus behavior; automated controller/FFI tests cannot supply it.

Still required:

1. Install/run this worktree's IME and enable VoiceOver.
2. With Xiaohe, type `ni'hc`, observe `ni'hao`, navigate and select `你好` using only the keyboard.
3. Repeat and press Enter to commit raw `ni'hc`.
4. Exercise Escape followed by empty-composition apostrophe, plus QuanPin, period, and slash countercases.
5. Record actual VoiceOver announcements, focus behavior, duplicate announcements, and keyboard-only candidate selection.

Until those observations are attached, Task 9 remains incomplete and no manual accessibility pass is claimed. Later manual evidence should update `docs/eval/2026-11-22-shuangpin-correctness-acceptance.md`.

## Initial Risks / Parent Handoff (historical)

- The macOS-applicable Windows manifest suite passes in full with test optimization enabled; the default-profile full run has not finished. Native Windows transport remains unverified on this macOS host.
- Eight FFI environment skips remain skipped pending `LINGXI_T7_DICT`.
- Performance evidence is historical and operation-scoped as described above; no new full performance approval was produced.
- Real installed IME and VoiceOver behavior is unverified and is the explicit Task 9 blocker.
- Independent code review is still a parent-workflow responsibility; this child task did not spawn reviewers or claim ship approval.

## VoiceOver blocker, round 2 — announcement request

Baseline `7561d5b73e96a25e2e7cfef327ca869825e58a88` already retains candidate AX children. The controller reported that an external AX client could read candidate labels and selected states, but VoiceOver still focused on the text area and did not read the highlighted candidate.

`CandidatePanelController` now posts `.announcementRequested` at high priority on the visible candidate window, after layout and initial `orderFrontRegardless()`. The text is the highlighted retained AX element's current accessibility label. The announcement path prefers an active English lead or supplement over the baseline L1 selection and excludes non-candidate controls. It deduplicates by AX element identity (weak reference) and label, and resets on hide, new composition, or loss of an eligible candidate. An unchanged read-only refresh also preserves the element identity. Production posts only while VoiceOver is enabled; an internal per-controller test override records requests from the offscreen fixture. The change adds no focus, key/main-window, or visual UI behavior.

Validation from `/Volumes/TBU/Workspace/Lingxi-shuangpin-correctness` (`memory_pressure -Q` reported 55–58% system-wide memory free before the behavioral runs):

| Stage | Command | Result |
| --- | --- | --- |
| RED, test before seam | `swift test --package-path apple/macos --filter CollapsedPanelVisualTests.testVisibleHighlightedCandidateAnnouncesItsAccessibilityLabelOnce` | Exit 1: `value of type 'CandidatePanelController' has no member 'postCandidateAnnouncement'`. |
| RED, seam only | `swift test --package-path apple/macos --filter CollapsedPanelVisualTests.testVisibleHighlightedCandidateAnnouncesItsAccessibilityLabelOnce` | Exit 1: 1 test, 5 assertion failures; the recorder received `[]`, including on initial display and highlight change. |
| RED, legacy refresh regression | `swift test --package-path apple/macos --filter CollapsedPanelVisualTests.testVisibleHighlightedCandidateAnnouncesItsAccessibilityLabelOnce` | Exit 1: 1 test, 1 failure; identical read-only `update(frame:)` recreated the element and added a duplicate `2 原创`. |
| GREEN | `swift test --package-path apple/macos --filter CollapsedPanelVisualTests.testVisibleHighlightedCandidateAnnouncesItsAccessibilityLabelOnce` | Exit 0: 1 test, 0 failures; the recorder observed the expected labels after the window became visible, nothing on identical refresh or hide, and a fresh request on re-show. |
| Regression | `swift test --package-path apple/macos --filter PanelGeometryTests` | Exit 0: 235 tests, 1 skipped (`LINGXI_UI_RENDER_SPEC` unset), 0 failures. |
| Regression | `swift test --package-path apple/macos --filter TrackBTests.InputControllerV2UITests` | Exit 0: 24 tests, 0 failures. |
| Whitespace | `git diff --check` | Exit 0. No project SwiftFormat configuration or installed `swiftformat` found. |

**Real VoiceOver acceptance remains open.** The recorder verifies controller requests, not OS delivery or speech. Reinstall the worktree IME and confirm VoiceOver speaks the initial and changed candidate exactly once, stays on the client text area, and remains silent on an unchanged refresh or hide. Record those results and keyboard-only selection in the acceptance evidence.

## VoiceOver blocker, round 3 — announcement source

The installed round-2 build still did not speak the highlighted candidate, although the selected candidate was readable via AX. OS-delivery hypothesis: VoiceOver may handle `.announcementRequested` from the retained selected candidate AX element even though it did not speak requests from the nonactivating `NSPanel`. In `CandidatePanelController.announceHighlightedCandidate()`, only the production notification source changes from `panel` to `element`. Announcement text, priority, deduplication, focus behavior, and the test seam are unchanged; no layout or focus notifications were added.

| Command | Result |
| --- | --- |
| `swift test --package-path apple/macos --filter CollapsedPanelVisualTests.testVisibleHighlightedCandidateAnnouncesItsAccessibilityLabelOnce` | 1 test passed; the existing `1 原创` and `2 原创` request assertions are unchanged. |
| `swift test --package-path apple/macos --filter PanelGeometryTests` | 235 tests, 1 skipped (`LINGXI_UI_RENDER_SPEC` unset), 0 failures. |

**At the end of round 3, real VoiceOver delivery was still unverified.** The test seam bypasses the production post and cannot verify OS delivery. The later installed-IME observations are in `docs/eval/2026-11-22-shuangpin-correctness-acceptance.md` §9.

## Independent review fix, round 1 — vertical duplicate announcements

Starting HEAD: `f055a47de7c351ff44db8400e4a57786a8e9cb2a`. In `apple/macos/Sources/InputController/InputController.swift:4056–4061`, vertical layout publishes the same frame first without a selection snapshot to determine visible indices, then publishes it with the snapshot to bind selection. Binding the snapshot replaces the AX child without changing the highlighted label. Identity-plus-label deduplication requested the same announcement twice.

`CandidatePanelController.announceHighlightedCandidate()` now compares the last announced label, including its numeric prefix, rather than child identity. Hide, new-composition, and ineligible-candidate resets remain in place. The selected AX element is still the notification source; immutable selection payloads, focus, panel presentation, and visual UI are unchanged.

| Stage | Command (from repository root) | Result |
| --- | --- | --- |
| RED | `swift test --package-path apple/macos --filter CollapsedPanelVisualTests.testVerticalSelectionSnapshotBindingDoesNotRepeatCandidateAnnouncement` | Exit 1: 1 test, 1 failure. First show requested `2 原创`; binding the snapshot produced `["2 原创", "2 原创"]` instead of `["2 原创"]`. Log: `/tmp/task9-review-round1-red.log`. |
| GREEN | `swift test --package-path apple/macos --filter CollapsedPanelVisualTests.testVerticalSelectionSnapshotBindingDoesNotRepeatCandidateAnnouncement` | Exit 0: 1 test, 0 failures; both publications together requested exactly one `2 原创`. Log: `/tmp/task9-review-round1-green.log`. |
| Regression | `swift test --package-path apple/macos --filter PanelGeometryTests` | Exit 0: 236 tests, 1 skipped (`LINGXI_UI_RENDER_SPEC` unset), 0 failures. Includes initial, changed-highlight, identical-refresh, hide/re-show, and immutable AX payload coverage. Log: `/tmp/task9-review-round1-panel.log`. |
| Regression | `swift test --package-path apple/macos --filter TrackBTests.InputControllerV2UITests` | Exit 0: 24 tests, 0 failures. Log: `/tmp/task9-review-round1-trackb.log`. |
| Whitespace | `git diff --check` | Exit 0. |

No installed IME or live VoiceOver session was run during that regression-test round. The later installed evidence is recorded below.

## Final Task 9 acceptance evidence (2026-11-23)

- `91e0ffdc15c7978855b7591b11ec0cd2afc52828` deduplicates the vertical two-step announcement requests by numbered candidate label: RED `["2 原创", "2 原创"]` → GREEN `["2 原创"]`. `PanelGeometryTests`: 236 tests, 1 skipped, 0 failures; `TrackBTests.InputControllerV2UITests`: 24 passed. This measures requests, not spoken output.
- In live horizontal TextEdit with VoiceOver, Right showed `2 你号`, Left showed `1 你好`, and Space committed `你好` without moving input focus. Initial-presentation speech was not captured; vertical highlight speech was not reliably captured; audible deduplication was not verified.
- In the latest installed worktree IME, with vertical orientation enabled temporarily, `ni'hc` displayed `ni'hao` with vertical candidates; Escape followed by `ni'hc` restarted composition; an apostrophe in empty composition inserted existing smart punctuation `‘`. `ni.x` and `ni/x` stayed mixed ASCII with no Chinese candidates, as did raw `ni'hc` in temporary QuanPin. A separate Enter trial committed exactly `ni'hc`. The screenshot filenames and completed input matrix are in `docs/eval/2026-11-22-shuangpin-correctness-acceptance.md` §§8–9.
- Restored `inputScheme=xiaohe`, deleted the temporary orientation key (default horizontal), turned VoiceOver off, and left only the original system IME. The default Windows manifest profile passed 231/231 on macOS; physical Windows remains unverified and GB/T 34947-2017 remains blocked on an authoritative complete mapping.
