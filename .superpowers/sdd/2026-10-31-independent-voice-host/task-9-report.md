# Task 9 — Production voice host wiring fix

This report supersedes the wiring portion of the previous Task 9 delivery in commit `f753f7b2deb83c805bbcf921bf057500175e7faf`.

## Review blockers fixed

- Added an explicit `VoiceTakeLifecycle` contract. `VoiceHost` admits each take through `IMKVoiceEnvironment` before capture/provider startup and discards it on cancellation, so final insertion has a live environment admission.
- The production composition now creates one `AudioCapture` and passes that same instance to both `VoiceHost` and `AppleSpeechProvider`, allowing stop/finalization to drain the accepted audio stream.
- The overlay is a nonactivating floating panel, uses `orderFront`, and cancels the take when closed. It no longer steals the editor target while recording.
- Voice settings are reachable from the input menu. The settings view starts with candidate locales and refreshes each option from `SpeechModelController` status, distinguishing installed, downloadable, and unavailable models. The selected settings remain independent JSON state.
- Overlay state resets at the beginning of each new take. Final text is authoritative over preview text; failure raw text is displayed and preserved.
- Repeated `VoicePipeline.start()` calls while a take is active only show the existing panel. Direct `VoiceHost.start()` retains its existing restart contract and still cancels/replaces an active host take.
- Permission recovery selects Speech Recognition settings when speech permission is denied or restricted, and Microphone settings otherwise.

## Regression tests

Added or expanded production behavior coverage for:

- take admission and discard on host lifecycle;
- shared capture stop/drain behavior through the existing provider capture tests;
- idempotent active voice start at the pipeline/menu boundary;
- nonactivating panel behavior;
- authoritative final/failure rendering;
- per-take display reset.

## Focused validation

All commands ran from `apple/macos` after the fixes:

- `VoiceOverlayTests`: 4 tests in 1 suite passed.
- `VoiceSettingsStoreTests`: 2 tests in 1 suite passed.
- `VoiceHostWiringTests`: 4 tests in 1 suite passed.
- `LingxiVoiceIMKTests`: 15 tests in 2 suites passed.
- `VoiceHostTests`: 77 tests in 11 suites passed. This target includes the host, provider, capture, settings, overlay, and effect-executor coverage; the rapid restart regressions also passed.

The earlier pre-fix full-suite result was `149 tests in 18 suites passed after 0.287 seconds`. The full suite was not rerun after this focused fix; that earlier count is not used as post-fix evidence.

`git diff --check` is required before the final commit. No installation or user configuration changes were made.

## Commit

`fix(voice): complete production host wiring`

The final commit SHA is reported with delivery.

## Remaining risks

- The native speech and microphone permissions, model downloads, and live IMK target were not exercised against an installed application.
- `Locale.canonicalIdentifier(from:)` remains the compiling canonicalization API on this SDK and emits a deprecation warning.
- Existing Swift region-isolation warnings remain in unrelated code and at the existing IMK activation adapter boundary.
