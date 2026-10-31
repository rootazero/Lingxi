# Task 6: Native Apple Speech Provider

## Status

Implemented the native Apple Speech provider with fake-driven tests. The implementation commit is:

`feat(voice): add native Apple speech provider`

## TDD

### RED

Before production types existed, the focused command failed as expected with missing-type errors for `AppleSpeechProvider`, `SpeechAssetInventory`, `SpeechRecognitionBackend`, `SpeechRecognitionSession`, and `SpeechRecognitionResult`.

### GREEN

The focused fake-provider suite passes:

```text
cd apple/macos && swift test --filter 'AppleSpeechProviderTests|SpeechModelControllerTests'

Test run with 11 tests in 2 suites passed after 0.055 seconds.
```

Coverage includes:

- unsupported locale requiring explicit selection;
- canonical `fr-FR` locale propagation;
- offline model status and AssetInventory-only download;
- preview/stable aggregation across multiple segment-level final results;
- silent input producing an empty take-level final;
- stop finalization and tail-result draining;
- cancellation winning an in-flight model preparation;
- cancellation stopping capture and ignoring late recognition results;
- Task 5 terminal backpressure becoming `.failed(take, .backpressure)`;
- bounded analyzer input, recognition result, and per-take event streams.

`git diff --cached --check` also passes. `swift-format` was unavailable in the environment.

## Files

- `apple/macos/Sources/LingxiVoiceHost/AppleSpeechProvider.swift`
  - Per-take `AsyncStream<SpeechEvent>` lifecycle.
  - Locale/model preparation and cancellation generation checks.
  - Segment aggregation with preview/stable events.
  - Take-level final only after analyzer finalization and result draining.
  - Capture cancellation and identity-checked terminal backpressure mapping.
  - Late results are ignored after cancellation.
- `apple/macos/Sources/LingxiVoiceHost/SpeechModelController.swift`
  - Locale canonicalization through `SpeechTranscriber.supportedLocale(equivalentTo:)`.
  - Offline `AssetInventory` status and installation requests.
  - No locale-specific hardcoded fallback.
- `apple/macos/Sources/LingxiVoiceHost/SpeechRecognitionBackend.swift`
  - Native `SpeechAnalyzer` and progressive `SpeechTranscriber` integration.
  - Audio format compatibility selection.
  - Bounded analyzer input and result streams.
  - `finalizeAndFinishThroughEndOfInput()` and `cancelAndFinishNow()` handling.
- `apple/macos/Tests/LingxiVoiceHostTests/AppleSpeechProviderTests.swift`
- `apple/macos/Tests/LingxiVoiceHostTests/SpeechModelControllerTests.swift`

Task 3 changes under `core/` were left unstaged and untouched. `Package.swift`, Cargo files, and `AudioCapture.swift` were not changed.

## Real Speech / Permission Gaps

No real microphone, SpeechAnalyzer recognition, permission prompt, or AssetInventory download was executed in this environment. The available local toolchain is Xcode 27.2, Build 27B52, using the macOS 27.2 SDK; Xcode 27.1 was not installed. A real-device/manual pass remains necessary for microphone permission handling, model installation on a clean machine, actual audio format negotiation, recognition output, route changes, and cancellation during native analyzer work.
