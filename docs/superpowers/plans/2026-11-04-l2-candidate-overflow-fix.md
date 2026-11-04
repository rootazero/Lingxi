# L2 Candidate Overflow Fix Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Prevent screen-width clipping of L2 supplement candidates while preserving L1 geometry and candidate identities.

**Architecture:** Restore width admission before appending L2 to the first row; overflow goes into the existing AI-only row below L1. Share a small value-only row-packing helper between AI-only rows and supplement-only layouts. A single item wider than the whole screen receives a bounded cell and uses the existing tail-ellipsis drawing path.

**Tech Stack:** Swift 6.4, AppKit, Swift Testing, existing SwiftPM package; no new dependencies.

**Spec:** `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md` §2.2, §8.2 and its 2026-10-20 append-only supplement clarification. Existing `ScreenConstraintPanelTests.testSupplementsMoveToDedicatedAIRowWhenScreenFull` establishes overflow-row behavior. This is a conformance fix, not a product-semantic change.

## PRD / Scope

- L2 text that fits on a screen by itself must not be cropped simply because L1 occupies its left side.
- L1 cells, order, numbered rows, hit identities and first-row count remain unchanged.
- Preserve L2 indices, text, provenance/type and highlights when candidates wrap.
- Keep the panel and chevron on-screen; never overlap the chevron with L2 content.
- Narrow screens can increase panel height. Do not restore the removed arbitrary L2 growth/slot-width caps.
- No provider, Rust, scheduling, endpoint or credential changes. No installed input-method replacement.

## Investigation / Evidence

- Baseline: 232 XCTest cases plus 3 Swift Testing cases in `PanelGeometryTests` pass.
- `appendingSupplementsToFirstRow` currently admits every ideal-width L2 item before `layout(for:)` clamps the result to screen width. Its remaining-items overflow branch cannot run for valid text because nothing checks available width.
- The earlier `8cd02b75` change removed available-width admission together with arbitrary growth caps. Restore only the actual screen constraint, not the old growth caps.
- Initial new integration tests fail on shortened/zero-width cells, chevron overlap and missing wrap. The original XCTest-only suite does not cover L1 narrower than the screen but L1+L2 wider than it.
- Public GitHub repository/code searches found no appropriately scoped reusable implementation. Apple documentation confirms `NSLineBreakMode.byTruncatingTail` supplies an ellipsis for text larger than its container; keep the existing drawing API. No package is needed for a bounded geometry loop.

## Architecture / System Design

- `CandidatePanelController.swift`: retain state ownership, first-row admission, panel sizing and existing selection/drawing paths.
- New `CandidateSupplementPacking.swift`: accepts measured immutable supplement cells and a row origin/right edge/spacing, returns new cells with wrapped frames. It performs no AppKit work, I/O, scheduling or candidate filtering.
- First-row content edge reserves both right inset and chevron width. Remaining items start below the existing panel, never shifting L1.
- Dedicated rows use screen width minus right inset, wrap intact candidates in order, and clamp only an individually over-wide candidate.
- `supplementOnlyLayout` uses the same packing helper; its height is the final cell bottom plus bottom inset.
- Final screen clamp remains a safety net, not normal L2 layout logic.

## Global Constraints

- AI work never enters the synchronous engine path; no changes to L1 engine or AI gates.
- `不得为了容纳 AI 补充候选导致候选框越出屏幕。`
- `maximumCandidatesPerRow` and existing number-label/selection contracts stay unchanged.
- Do not persist derived screen widths to user preferences.
- Code changes remain in the worktree; do not commit, merge or install without a user request.

## Review Focus

1. L1 below the screen limit, but L1+L2 above it: wrap, not final clipping.
2. AI-only row itself overflows: retain all candidates and grow height.
3. One candidate exceeds the entire screen: bound that cell, keep later items readable.
4. Vertical, expanded and zero-L1 layouts: same screen-safe packing without moving L1/footer.
5. Wide→narrow→wide updates: derive fresh geometry without stale clipping or preference writes.

## Tech Doc / Reproducible Commands

Reuse an existing build of the identical Rust revision via an explicit archive override, rather than rebuilding unrelated Rust code:

```sh
export LINGXI_FFI_ARCHIVE=/Volumes/TBU/Workspace/Lingxi/core/target/release/libffi.a
swift test --package-path apple/macos --filter L2SupplementOverflowTests
swift test --package-path apple/macos --filter PanelGeometryTests --enable-code-coverage
swift test --package-path apple/macos --enable-code-coverage
```

The archive path is an environment-specific build input, not a source-code setting. All commands run from this worktree. Existing unhandled-resource warnings are recorded separately from test failures.

### Task 1: Screen-safe supplement admission and row packing

**Files:**
- Create: `apple/macos/Sources/CandidatePanelController/CandidateSupplementPacking.swift`
- Modify: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift` (`supplementOnlyLayout`, `appendingSupplementsToFirstRow`, `appendingSupplementRow` and directly related comments)
- Create: `apple/macos/Tests/PanelGeometryTests/L2SupplementOverflowTests.swift`
- Create: `apple/macos/Tests/PanelGeometryTests/CandidateSupplementPackingTests.swift`

**Interfaces:**
- Consumes: `CandidateSupplementCell`, measured `frame.width`, `screenWidthLimit`, `enforceScreenWidthLimit`, existing number-column and drawing metrics.
- Produces: `CandidateSupplementPacking.pack(_ cells: [CandidateSupplementCell], origin: CGPoint, rightEdge: CGFloat?, spacing: CGSize) -> [CandidateSupplementCell]`; only geometry changes.

- [x] Step 1: Verify the unmodified `PanelGeometryTests` baseline (235 cases).
- [x] Step 2: Add integration reproductions and observe genuine failures before changing production code. One initial test compilation issue (`hit` is an `Int`, not a cell) was corrected before the RED run.
- [x] Step 3: Correct the vertical test fixture to use three L1 candidates, so numbering assertions do not exceed the existing ten-slot contract. Add pure packing tests with literal expected frames for exact fit, wrap, individually over-wide candidates, unbounded layout, empty input, and preserved type/index.
- [x] Step 4: Implement the small packing helper. Before admitting an intact first-row L2 cell, check `x + width <= screenWidthLimit - insets.right - controlWidth`; otherwise break into the existing remaining-items branch. In dedicated/zero-L1 layouts, pack measured cells before deriving width/height from their actual right/bottom extents.
- [x] Step 5: Run the reproductions and full panel suite; check L1 cells and footer remain identical, L2 cells fit full text when individually screen-sized, chevron does not overlap, and cell centers hit original indices.
- [x] Step 6: Run the entire macOS Swift test suite with coverage; report failures/skips by name. Obtain an independent review and address confirmed issues. Record measured new-helper coverage, not an unsupported project-wide coverage claim.
- [x] Step 7: Report changes, verification and limitations. No commit/merge/install is part of this task.

## Verification Record — 2026-11-04

- RED: original layout produced 16 issues in the initial six regression test functions (including the parameterized horizontal/vertical cases): clipped widths, off-panel/zero-width cells, chevron overlap and missing wraps.
- GREEN: `PanelGeometryTests` passed 232 XCTest cases plus 18 Swift Testing functions (including 15 newly added functions). The unrelated opt-in pixel render harness is not enabled.
- Full macOS package: `swift test --package-path apple/macos --enable-code-coverage` exited 0, with 1,507 XCTest cases and 415 Swift Testing functions passed, 0 failures, 29 XCTest skips. This is not a claim that every optional test executed. The source tree contains opt-in live-cloud/model/voice, screenshot/performance and optional dictionary-fixture gates; these gates were not bypassed. `LINGXI_LIVE_CLOUD_CONFIG` and `LINGXI_UI_RENDER_SPEC` were explicitly removed from the test subprocess environment.
- Reused the existing Rust release archive via `LINGXI_FFI_ARCHIVE`; no Rust source/build changes. Tests compiled the worktree's modified Swift code.
- Integration preflight subsequently established that the native worktree started at `db88d77c`, five commits behind local `main` (`103469fb`), rather than at the local main tip. Candidate-panel source/tests are identical between those bases. The above test counts describe that worktree; the fix commit must be rebased onto local main and main revalidated before deployment.
- Coverage was exported with `xcrun llvm-cov export` using the `PanelGeometryTests.xctest` executable and merged `default.profdata`. The SwiftPM default `LingxiHost.json` represented another test executable, so it was not used to claim candidate-panel coverage.
  - `CandidateSupplementPacking.swift`: 100% lines, functions and regions.
  - `CandidatePanelController.swift`: 92.38% lines, 86.41% functions, 84.43% regions in the panel-test executable's report.
- Independent read-only review: no Critical/Important/Minor correctness findings. One optional test-strengthening recommendation is deferred below.
- `git diff --check` passed. Existing unhandled-resource warnings remain; a temporary in-source graphify directory was removed after investigation so it does not add a new package resource.
- No installed input method was replaced, no cloud acceptance run was opted into, and no real focused-client/mixed-DPI multi-monitor manual run was performed. No performance percentile compliance is claimed.

### Rulings and deferred recommendation

- Execute one localized task natively with one final independent reviewer; there is no per-step independent reviewer. Cost if wrong: feedback arrives at final review rather than at each step.
- Use three L1 items in the vertical numbering fixture instead of nine: the second L2 label would otherwise exceed the existing ten-slot contract. Cost if wrong: no new test of unnumbered vertical overflow, which this fix does not change.
- Reuse the existing Rust archive as a read-only prerequisite. Cost if stale: unrelated FFI integration tests could be misleading; no Rust change is being certified by this task.
- Keep lead-English post-layout translation and insufficient total screen height outside this conformance fix. Both remain pre-existing limitations, not resolved by horizontal L2 packing; cost: those configurations still require separate investigation/design.
- Deferred non-blocking review recommendation: exercise a selection-stamped, highlighted wrapped supplement through numeric-slot submission during a screen-width round trip. Existing geometry tests verify indices/labels/hit testing and the unchanged selection path has separate tests; this task does not add a wrapped-submission-specific acceptance test.

## Known Separate Design Smells / Limits

- `CandidatePanelController.swift` exceeds 2,000 lines; this fix extracts only new packing logic instead of bundling a controller rewrite.
- Lead-English insertion runs after base L1/L2 layout and has separate width handling; do not silently redesign English-leading placement here.
- Physically insufficient screen height for a very large L1+AI panel remains the existing placement limitation; no scroll container is introduced.
- Tests validate real AppKit geometry/hit testing, but do not claim reproduction in the user's actual focused application or live cloud responses.
