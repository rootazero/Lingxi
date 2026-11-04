# L2 Window Caret Placement Fix Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep the actual candidate window and chevron on screen when L2 widens a panel anchored to a zero-width caret.

**Architecture:** Reuse existing CandidateGeometry.placement and existing L2 packing unchanged. A positive-height, zero-width caret remains a valid anchor instead of being rejected by CGRect.isEmpty. Preserve the zero-height sentinel used by offscreen tests. This is a conformance fix, not new product behavior.

**Tech Stack:** Swift, AppKit, Swift Testing, existing SwiftPM package. No dependency or Rust changes.

**Spec:** `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md` §2.2 and §8.2.

## Global Constraints

- 补充槽位应计入候选框宽度计算，并受屏幕边界限制。
- 不得为了容纳 AI 补充候选导致候选框越出屏幕。
- L1 order, candidate identity, numbering, provider/scheduler/privacy behavior remain unchanged.
- No commit, merge, installation or input-method restart without a user request.

## PRD / Scope and Trade-off

A panel may fit before asynchronous L2 delivery but extend past the screen afterwards. Accept line-shaped caret rectangles when positioning it. Do not shorten candidates to compensate for a skipped positioning step. This localized fix does not consolidate all caret validation across the host and does not address the separately known lead-English post-layout translation limitation.

## Investigation

- Existing packing regression suites pass at local main `1981cb39`.
- Initial screenshots show complete content; user supplied replacement screenshots and clarified missing seventh AI item for 回旋镖 and missing chevron for 船到桥头自然直. 天苍苍野茫茫 works.
- New real-NSPanel reproduction: a prior 1-point-wide anchor followed by a zero-width, 20-point-high caret leaves the panel at its old horizontal origin after L2 delivery. Screen maxX is 1512; widened window maxX is 1550; chevron maxX is 1549.919. Three geometry assertions fail before production edits.
- The root cause of that reproduction is `refresh(panel:cursorRect:targetScreen:)` rejecting the caret through `!cursorRect.isEmpty`. CGRect.isEmpty treats a line caret as empty, while CandidateGeometry.placement can position it normally.
- This establishes a concrete matching failure mode, not proof of the user's actual client caret values.
- Public GitHub repository/code searches found no relevant reusable positioning implementation; reuse this project's existing geometry function. No new API or package is needed.

## Review Focus

1. Zero-width positive-height caret after a prior valid anchor: real window must move left after L2 grows.
2. Ordinary positive-width caret: same screen containment and full L2 text behavior.
3. Missing/zero-height anchor: preserve existing offscreen/sentinel behavior.
4. Missing seventh AI candidate: test a two-supplement projection and both full text rectangles against actual screen bounds.
5. Fractional layout widths versus AppKit rounded frames: check containment with subpixel tolerance, not exact frame-size equality.

### Task 1: Treat a line caret as a valid positioning anchor

**Files:**
- Modify: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift` (`refresh` positioning guard only).
- Modify: `apple/macos/Tests/PanelGeometryTests/L2SupplementOverflowTests.swift` (actual window-placement tests).

**Interfaces:**
- Consumes: `refresh(panel: NSPanel, cursorRect: NSRect?, targetScreen: NSScreen?)`, existing `CandidateGeometry.placement` and `setL2Supplements`.
- Produces: unchanged interfaces; valid zero-width carets now use existing placement on initial presentation and L2 refresh.

- [x] Add real-window regression and observe the three offscreen-window/chevron failures before production changes.
- [x] Parameterize caret widths 0 and 1 and one/two supplements; assert actual window and each full-width supplement/chevron remain within the target screen.
- [x] Change only the positioning anchor guard from area-based emptiness to positive caret height. Do not alter L2 packing or text measurement.
- [x] Run focused regression and entire PanelGeometryTests suite with coverage.
- [x] Run full macOS package tests, report every failure/skip and no claim of optional live acceptance.
- [x] Obtain independent review, run diff checks, record limitations and verification below. Do not commit or install.

## Reproducible Commands

Use existing unchanged Rust archive as a read-only link input:

```sh
LINGXI_FFI_ARCHIVE=/Volumes/TBU/Workspace/Lingxi/core/target/release/libffi.a swift test --package-path apple/macos --filter PanelGeometryTests.L2SupplementOverflowTests
LINGXI_FFI_ARCHIVE=/Volumes/TBU/Workspace/Lingxi/core/target/release/libffi.a swift test --package-path apple/macos --enable-code-coverage
```

## Verification Record

- Focused RED: zero-width caret permits a window maxX of 1550 on a screen ending at 1512, and fails both window and chevron containment assertions. Expanded two-supplement fixture additionally fails full-candidate containment.
- Focused GREEN: `caretRepositionsTheWindowAfterL2Growth` passes all four combinations of caret width (0/1) and supplement count (1/2) after the positioning guard change.
- Full macOS package: `swift test --package-path apple/macos --enable-code-coverage` exited 0. XCTest: 1,536 executed, 29 skipped, 0 failures (1,507 passed). Swift Testing: 416 functions passed across all executables, 0 failures. No build warnings were emitted in that run.
- Explicit candidate-panel run with coverage: 233 XCTest cases (1 skipped, 0 failures) plus 19 Swift Testing functions passed. The new function contains four parameter cases.
- `llvm-cov export` using the PanelGeometryTests executable: CandidatePanelController.swift line coverage 92.39%, function coverage 86.41%, region coverage 84.43%. This is not a project-wide coverage claim.
- `git diff --check` passed. Fresh independent review found no Critical or Important findings. Its stale-verification-document note was already addressed while the reviewer was running; the final ledger contains completed runs and counts, not an in-progress claim. No further production change was requested.
- Optional live-cloud and pixel-render environment opt-ins were removed from test subprocesses. No performance percentile or live-client acceptance claim.

### Skipped XCTest cases (29, existing gates unchanged)

- ContinuationQualityTests: `testNativeFoundationModelsQualityRequiresExplicitAuthorization`.
- GeneralExpressionL1ControlTests: `testConfiguredOrdinaryL1Controls`.
- GeneralExpressionQualityTests: `testConfiguredDevelopmentDecoderDiagnostics`, `testConfiguredProviderQuality`, `testFrozenFixtureDictionariesAndSelectedPrefixes`, `testFrozenReplay`, `testReplayClearsQueuedSyntheticHistoryBeforeEachCase`, `testReportedExamples`, `testReportedExamplesWithRealResources`.
- LiveCloudCandidateTests: `testLiveCloudCallbackPublishesVisibleSelectableCandidate`.
- MixedInputUILatencyTests: `testProductionInputToPanelLatency`.
- NativeQualityMeasurementTests: `testAuthorizedPhase`.
- PanelRenderHarnessTests: `testRenderCollapsedAndExpandedPanels`.
- BundleCompatibilityTests: `testRealRustArchiveContainsNavigationSymbolsWhenPresent` (checks the absent worktree-local archive, despite the explicit external linker override).
- NavigationPerformanceTests: `testSyntheticLayoutMeasurement`.
- PersonalExpressionPerformanceTests: `testFivePersonalExpressionScenarios`.
- SwiftFFINavigationPerformanceTests: `testRealFFINavigationMeasurement`.
- VoiceLiveTests: `testInstalledChineseModelTransport`, `testInstalledEnglishModelTransport`, `testInstalledFrenchModelTransport`.
- CandidateSliceFFITests: `testOwnedSliceSurvivesSubsequentCalls`, `testRealBackendDisplayPinyinAndL2SelectionStaleSemantics`, `testRealBackendSetSchemeAndSetJianpinReturnOwnedFrames`.
- HostDomainFFITests: `testRealDomainDictionaryContributesCandidates`.
- L2PromotionFFITests: `testCanAcceptInputKeyIsStaticCallAndFailsClosedAfterDestroy`, `testNoCalibrationReadinessIsNotApplicableAndApplyIsRejected`, `testStaleGenerationIsRejected`.
- StatisticsFFITests: `testCompleteSnapshotConversion`, `testSetLearningEnabledInvokesCABIAndStopsStatistics`.

## Execution Ledger / Rulings

- Base: local main `1981cb39`; native worktree initially started at an older remote commit and was fast-forwarded to local main before edits.
- Pre-flight: one task, no shared interfaces.
- Ruling: execute this one conformance task inline with a final fresh reviewer, rather than per-step agents. Cost if wrong: independent feedback arrives at the final review.
- Ruling: reuse the existing main Rust release archive as a read-only link input. No Rust code is changed or certified; archive staleness can affect unrelated FFI integration checks.
- Ruling: do not fix the independently identified lead-English post-layout translation issue here. The normal Chinese path clears lead English, so it is not established as the cause of this report. Cost: that separate input configuration retains a known limitation.
- Scope-lock acquisition was blocked by the worktree sandbox; no owner token or lock was acquired. Edits are limited to the candidate controller, its test file, and this plan.
- No installed input method, focused document or configuration was modified. The regression briefly displays a nonactivating native test panel to verify actual screen/window containment.
