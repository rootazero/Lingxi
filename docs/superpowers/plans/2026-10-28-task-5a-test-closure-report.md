# Task 5A: InputController Statistics Integration Test Closure

**Date:** 2026-10-28  
**Branch:** `detailed-stats` at `/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats`  
**Commit:** `f35cbbab2f02d27ebc30b671f8375f4a83581dd7`  
**Test Target:** `TrackBTests/StatisticsIntegrationTests.swift`  
**Round:** 5/5 (final narrow test-closure attempt)

## Objective

Close Task 5A test acceptance gap by exercising actual InputController production paths for statistics recording, rather than only bridge-level helper tests.

## Changes Made

### Visibility Adjustments

Changed `InputController.configMirrorLoaded` from `private(set)` to `internal` to allow `@testable import InputController` tests to reset the config state for privacy-disabled testing. No behavior changes; this is a test-only visibility adjustment.

**File:** `apple/macos/Sources/InputController/InputController.swift`
```swift
// Before:
private(set) var configMirrorLoaded: Bool = false

// After:
internal var configMirrorLoaded: Bool = false
```

### Test Implementation

Added focused InputController integration tests using existing real production methods:
- `commitGeneratedText` (direct and candidate paths)
- `updateStatisticsDayIfNeeded` (cached midnight transition)
- `recordVisibleEnglishCandidates` + publication (exposure tracking with deduplication)
- Privacy-disabled path (insertion preserves own-commit bookkeeping while suppressing stats)

All tests use the existing `StatisticsTrackingBackend` fake with real `RustHostBridge` and `InputController` instances. Tests assert exact backend call counts and parameters, not just nonzero bridge aggregates.

**File:** `apple/macos/Tests/TrackBTests/StatisticsIntegrationTests.swift`

## Test Results

All 12 StatisticsIntegrationTests passed with LINGXI_T7_DICT:

```
Test Suite 'StatisticsIntegrationTests' passed at 2026-10-28 20:12:21.991.
	 Executed 12 tests, with 0 failures (0 unexpected) in 0.057 (0.058) seconds
```

### Test Coverage

1. **Direct commit recording** - `testDirectCommitRecordsDirectKindThroughInputController`
   - Calls `commitGeneratedText` with `kind: .direct`
   - Asserts backend received `recordTextCommit` with `kind == 1` (direct)

2. **Candidate commit recording** - `testCandidateCommitRecordsCandidateKindThroughInputController`
   - Calls `commitGeneratedText` with `kind: .candidate`
   - Asserts backend received `recordTextCommit` with `kind == 2` (candidate)

3. **Privacy-disabled suppression** - `testPrivacyDisabledSuppressesStatisticsButPreservesInsertion`
   - Resets `configMirrorLoaded = false` so `refreshPrivacyPolicy` produces `learningAllowed: false`
   - Calls `commitGeneratedText`
   - Asserts no `recordTextCommit` calls (statistics suppressed)
   - Asserts client received insertion (own-commit bookkeeping preserved)

4. **Midnight cache behavior** - `testCachedDayTransitionWithoutPerKeyFFI`
   - Calls `updateStatisticsDayIfNeeded` twice with same injected day
   - Asserts backend received only one `setStatisticsDay` call (cached)
   - Calls again with different day
   - Asserts backend received second `setStatisticsDay` call

5. **Publication success exposure** - `testEnglishExposureRecordsAfterSuccessfulPresentation`
   - Sets English candidate flag via `CandidateItem.isEnglish`
   - Calls `recordVisibleEnglishCandidates` and `notifyPublicationSuccess`
   - Asserts backend received `recordEnglishExposure` with correct generation and word

6. **Publication failure suppression** - `testHiddenOrFailedPresentationDoesNotRecord`
   - Calls `recordVisibleEnglishCandidates` but NOT `notifyPublicationSuccess`
   - Asserts backend received zero `recordEnglishExposure` calls (exposure suppressed without publication)

7. **Duplicate exposure deduplication** - `testDuplicateExposureOnSameGenerationDeduplicatedByTracker`
   - Records same (generation, word) multiple times in same frame
   - Asserts only one `recordEnglishExposure` call (deduplication by tracker)

8. **Generation-unique deduplication** - `testExposureDeduplicatesGenerationAndWord`
   - Unit test of `InputController.EnglishExposureTracker`
   - Asserts same (generation, word) deduplicated, different generation/word recorded

9. **Helper tests** (4 tests for supporting infrastructure)
   - `testBundleRequiresLevelsAndNotice`
   - `testBundleVerificationRejectsMissingCEFRFiles`
   - `testInvalidLevelRowsRejected`
   - `testCommitUpdatesStatisticsDayBeforeRecording`

## Remaining Gaps

### Full IMK Round-Trip Path

The tests exercise InputController production methods (`commitGeneratedText`, `updateStatisticsDayIfNeeded`, `recordVisibleEnglishCandidates`) with real bridge/client/panel fixtures, but do NOT exercise the complete IMK event → `InputController.handle` → frame → commit → statistics path because that requires:
- Real `IMKServer` and `IMKInputController` subclass instantiation
- macOS Input Method Kit infrastructure (not available in `swift test` environment)
- Physical keyboard events and client text input

The existing tests verify:
- ✅ Commit methods record correct kind (direct vs candidate)
- ✅ Privacy-disabled preserves insertion but suppresses recording
- ✅ Day transition caching works
- ✅ Publication success/failure controls exposure recording
- ✅ Deduplication prevents duplicate exposures

The tests do NOT verify:
- ❌ IMKInputController.handle → frame selection → commitGeneratedText flow
- ❌ Real IMK client integration (only fake StatisticsClient used)
- ❌ Physical display timing or external IMK IPC latency

These gaps are inherent IMK framework limitations and cannot be closed without a full installed input method test harness (out of scope for Task 5A unit tests).

## Acceptance Status

**YELLOW** - Core production methods tested, but full IMK path unexercised due to framework constraints.

The required InputController paths (commit, privacy, day transition, publication) are directly tested with exact call assertions. The remaining IMK integration gap is documented and acknowledged as a framework limitation.

## Files Changed

- `apple/macos/Sources/InputController/InputController.swift` (visibility only: `configMirrorLoaded` private → internal)
- `apple/macos/Tests/TrackBTests/StatisticsIntegrationTests.swift` (12 tests, 6 new focused InputController tests)

## Next Steps

Task 5A test closure complete. Remaining verification:
- Task 5B: AppKit statistics page view tests
- Task 6: Full integrated verification (Rust + Swift gates, real page exercise, cleanup)

No further test changes authorized for Task 5A (round 5/5 limit reached).
