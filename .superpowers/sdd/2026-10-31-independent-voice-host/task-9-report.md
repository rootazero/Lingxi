# Task 9 — Stale publishing invalidation

This report records the incremental fix on top of `1e7dab952b49825cc3d6049952fce7cbae60bc23`.

## Fix

`VoiceHost` now explicitly invalidates active, refining, and publishing phases during cancellation/restart. The publishing task checks cancellation, exact take identity, session generation, and publishing phase after the injected output returns. A late result from an invalidated take is ignored; the host does not claim to undo an insertion that an output adapter may already have accepted before returning.

The existing direct host restart contract remains intact: restarting a `VoiceHost` cancels and replaces its active take. Production `VoicePipeline` still prevents repeated menu starts from restarting the active take.

## Regression test

Added `testRestartRejectsLatePublishingResultFromOldTake` in `VoiceHostTests`. It gates the old take’s output, waits until the output call has actually begun, starts a new take, releases the old output, and verifies that the old result cannot produce `.completed(text: "旧文本")` or replace the new current take.

## Validation

All commands ran from `apple/macos` after the fix:

- `VoiceHostTests`: 78 tests in 11 suites passed.
- `VoiceOverlayTests`: 4 tests in 1 suite passed.
- `VoiceSettingsStoreTests`: 2 tests in 1 suite passed.
- `VoiceHostWiringTests`: 4 tests in 1 suite passed.
- `LingxiVoiceIMKTests`: 15 tests in 2 suites passed.
- `git diff --check`: passed.

The full suite was not rerun for this incremental fix. No installation or user configuration changes were made.

## Commit

`fix(voice): invalidate stale publishing take`

The final commit SHA is reported with delivery.
