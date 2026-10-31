# Task 9 — Independent macOS voice workflow

## RED

Added public behavior tests before implementation:

- `VoiceOverlayTests`: preview-only listening state, failure metadata, raw-text preservation, and recoverable system-settings action.
- `VoiceSettingsStoreTests`: canonical locale/refinement-only persistence and installed versus downloadable language status.
- `VoiceHostWiringTests`: keyboard-mode-independent voice menu and deactivation cancellation without an `InputController` dependency.

The initial focused run failed as expected because `VoiceOverlayController` did not exist.

## GREEN

Implemented an independent app-level `VoicePipeline` that composes `VoiceHost`, `RustVoiceBridge`, `AudioCapture`, `AppleSpeechProvider`, `IMKVoiceEnvironment`, `IMKVoiceTextOutput`, optional Foundation Models refinement, and the voice overlay. `InputController` only adapts the active IMK client and forwards voice menu/lifecycle actions; the voice path does not call L1 composition, candidates, learning, or the keyboard execution queue.

The overlay exposes start, stop, cancel, preview, final/refinement status, failure metadata, and a system-settings recovery action. Preview text remains separate from final insertion, and failure keeps the last raw text. Voice settings use an independent JSON file containing only `selectedLocaleIdentifier` and `refinementEnabled`. App resign-active and input-controller deactivation cancel active voice work. The bundle now declares microphone and speech-recognition usage descriptions.

## Files

Added:

- `apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift`
- `apple/macos/Sources/LingxiVoiceHost/VoiceSettingsStore.swift`
- `apple/macos/Sources/LingxiVoiceHost/VoiceSettingsView.swift`
- `apple/macos/Sources/InputController/VoicePipeline.swift`
- `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayTests.swift`
- `apple/macos/Tests/LingxiVoiceHostTests/VoiceSettingsStoreTests.swift`
- `apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift`

Modified:

- `apple/macos/Package.swift`
- `apple/macos/Sources/InputController/InputController.swift`
- `apple/macos/Sources/InputMethodServer/InputMethodServer.swift`
- `apple/macos/Sources/MacInputMethodApp/MacInputMethodApp.swift`
- `apple/macos/Sources/MacInputMethodApp/Info.plist`

## Verification

Focused tests, run from `apple/macos`:

- `VoiceOverlayTests`: 2 tests in 1 suite passed.
- `VoiceSettingsStoreTests`: 2 tests in 1 suite passed.
- `VoiceHostWiringTests`: 2 tests in 1 suite passed.

The recorded serial full-suite run completed successfully:

`Test run with 149 tests in 18 suites passed after 0.287 seconds`

The initial unconstrained full-suite invocation was terminated with exit 137 before producing test output; the serial-worker run is the authoritative result above.

`git diff --check` passed. No installation was performed and no user configuration was changed.

## Commit

Message: `feat(voice): connect independent macOS voice workflow`

The final commit hash is reported with the delivery because the report is included in that commit.

## Risks

- The production voice pipeline depends on macOS Speech, microphone permission, IMK target availability, and the native Rust voice bridge at runtime; unavailable permissions/models/targets remain recoverable through existing `VoiceHost` failure states.
- `Locale.canonicalIdentifier(from:)` remains the available compiling canonicalization API on this SDK and emits a deprecation warning.
- The live application was not installed or manually exercised against a real microphone/session in accordance with the task constraint.
