# Task 5A: InputController Statistics Integration Test Closure

**Date:** 2026-10-28
**Branch:** `detailed-stats` at `/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats`
**Test-closure commit:** `f35cbbab2f02d27ebc30b671f8375f4a83581dd7`
**Test target:** `TrackBTests/StatisticsIntegrationTests.swift`
**Review round:** 5/5, followed by documentation and assertion corrections

## Objective

Exercise the real InputController statistics seams rather than only bridge-level helpers, and record the remaining integration limits accurately.

## Changes

The test harness uses a real `RustHostBridge` with a tracking `HostBackend`, an `InputController`, and fake IMK client/panel fixtures. The tests call the internal production methods directly:

- `commitGeneratedText` for direct and candidate commit kinds.
- `updateStatisticsDayIfNeeded` for cached day transitions.
- `recordVisibleEnglishCandidates` for English exposure and generation deduplication.
- The privacy-disabled commit path, with insertion and statistics calls tracked separately.

`StatisticsCommitKind`, the statistics helpers, and the small amount of state needed by the harness are internal for `@testable` access. This changes visibility only; it does not add a production statistics path.

The tracking backend now records attempted commit calls before applying its own `learningEnabled` filter. The privacy test therefore proves that InputController did not attempt the recording call, rather than merely proving that the backend discarded it.

## Test result

The controller-focused command was run with the real dictionary fixture:

```sh
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/apple/macos
LINGXI_T7_DICT=/Volumes/TBU/Workspace/Lingxi/core/data/out/seed.lx \
  swift test --filter TrackBTests.StatisticsIntegrationTests
```

Result: **12 tests, 0 failures**. The final assertion correction keeps the same test count.

## What the tests establish

1. **Direct commit recording:** the production default is used and the backend receives kind `1` (`.direct`).
2. **Candidate commit seam:** an explicit `.candidate` call forwards kind `0`; this is a helper-seam test, not a candidate-selection call-site test.
3. **Privacy gate:** with learning disabled, insertion still occurs and the controller makes no attempted `recordTextCommit` call.
4. **Date cache:** repeated same-day calls do not repeat the FFI date update; crossing midnight updates it once.
5. **Exposure helper:** an English candidate passed to `recordVisibleEnglishCandidates` is forwarded with its frame generation and word.
6. **Exposure deduplication:** repeated `(generation, word)` pairs are suppressed; a new generation permits a new record.
7. **Tracker behavior:** `StatisticsExposureTracker.recordPresented` rejects a failed presentation and deduplicates a successful one.
8. **Bundle helpers:** CEFR resource presence, attribution, and TSV shape are checked.

## Deliberate coverage limits

The tests do **not** call `panel.show`, `displayCandidates`, `applyNavigation`, `runNavigation`, or `rebindV2PanelFrame`. There is no `notifyPublicationSuccess` method in the implementation. Consequently, the tests must not be described as proving successful/failed panel publication or navigation-triggered exposure; those production call sites were checked by code review, while the helper and tracker behavior is tested here.

The candidate test also does not call `selectEnglishCandidate`; it verifies the typed commit seam and its `0`/`1` mapping only. The direct test verifies the default argument used by direct call sites.

A complete physical IMK round trip (`IMKInputController.handle` → frame selection → commit → panel display) is not exercised by `swift test`. It requires an installed Input Method Kit harness, a real IMK client, and physical display/event infrastructure. This is a residual integration limitation, not a claim that those paths are covered by these unit tests.

## Acceptance status

**Production review:** the final independent review found the prior production findings addressed, including the single-context date cache, direct bookkeeping, Candidate=0/Direct=1 mapping, and publication-gated call sites.

**Test evidence:** the production helper seams and exact controller privacy assertion pass. Full IMK and actual panel-publication coverage remain explicitly open residuals; this report is **YELLOW** for end-to-end coverage, not a claim of full IMK verification.

The release shell gate still has the pre-existing dual-wrap/guard fixture limitation (15 tests, 8 failures, 1 error in the earlier run); it is not reported as a green release gate.

## Final verification

After the documentation/assertion corrections, rerun the focused test command above and `git diff --check`. Task 6 must perform the integrated Rust/Swift verification and record any remaining environment-limited gates separately.
