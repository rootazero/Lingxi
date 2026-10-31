# Task 6: Native Apple Speech Provider

## Status

- `c6c8d58 feat(voice): add native Apple speech provider`: first implementation.
- `fix(voice): serialize native speech lifecycle`: fixes from the review round, recorded below.

Fake-driven tests are green. Real microphone recognition has not been tested (see Real-device gaps).

## Review fixes

1. **Start reservation.** `start` reserves the take and a start generation before its first await. Cancel or a newer `start` supersedes the in-flight start: the stale call throws `.cancelled`, and the native session it eventually returns gets `cancelAndFinishNow()` and never becomes active. Prepare has its own generation, so cancel still wins an in-flight prepare.
2. **Segment identity.** `SpeechTranscriber.Result.range` is normalized to `SpeechTimeRange` (Sendable, microseconds) and used as the segment identity. `SpeechTranscript` replaces overlapping finals and drops the volatile tail once a final covers or passes it. Text is ordered by audio time. Arrival sequence numbers are gone.
3. **Terminal delivery.** Events use `.bufferingNewest(64)`. A slow consumer can lose obsolete preview/stable events, but the single terminal `.final`/`.failed` is always the newest yield, so it is kept. If the consumer goes away (`onTermination(.cancelled)` or a `.terminated` yield), the native session and capture are released.
4. **Stop/cancel serialization.** Take phases are `running → stopping → finalizing`, with take and generation rechecked after every await. Stop is a no-op on a second call or after cancel. Cancel during the capture-stop await never finalizes. Cancel during the finalize await publishes no final. The native session has its own actor state machine (`created/running/finalizing/finished/cancelled`), so finalize runs at most once and never after cancel.
5. **Premature end/error.** If results end or fail before finalization, the provider publishes one `.failed` and cancels both the native session and capture/feed. Task 5 `backpressure(for: take)` is identity-checked and maps to `.backpressure`.
6. **No finalize hang.** `AnalyzerInputFeeder` is the only owner of the capture stream. It iterates with `for await` in its own isolation. `finish()` drains accepted audio but waits at most `drainGraceMilliseconds` (500 ms, injected `VoiceClock`) for a producer that never closes, then closes analyzer input. The earlier stored-iterator pump, which failed to compile under Swift 6 region isolation, is replaced.
7. **Exact format.** Every segment is compared on commonFormat, sample rate, channel count, and interleaving (`SpeechAudioFormat`). Mismatched segments are converted with `AudioFormatConverter`; anything still incompatible is rejected with `.incompatibleAudioFormat` → `.audio`.
8. **Concurrency safety.** The public `AudioCaptureAdapter` is removed. `AudioCapturing` is now `Sendable`; this is the only Task 5 change, a one-line protocol edit, and concrete `AudioCapture` was already `@unchecked Sendable` with internal locking. The native session is an actor, the backend and `AppleSpeechAssetInventory` are structs, `SpeechRecognitionResult` is plainly Sendable, and the unchecked buffer/iterator boxes are deleted.
9. **Ready-model precondition.** `start` throws `.modelUnavailable` before any native start unless `prepare` returned `.ready` for the canonical locale. Documented: cancel only stops prepare from publishing. A shared AssetInventory download that already began is system-owned and may still finish; it only installs the model.

## Real-machine finding (macOS 27.2)

A local probe found two behaviors the fakes could not show:

- `AnalyzerInput(buffer:)` traps with `Failed precondition: Audio sample data must be 16-bit signed integers` when given a Float32 buffer. Task 5 capture emits Float32 16 kHz mono, so the first implementation would have crashed on the first real buffer. The feeder now converts to the analyzer's Int16 format. A non-Int16 target is rejected explicitly (`isAnalyzerInputCompatible`), and the backend refuses to start with one.
- `bestAvailableAudioFormat(compatibleWith:)` returned `nil` for supported locales without an installed model (fr_FR, en_US), and `Int16, 16 kHz, 1 ch, interleaved` for zh_CN. A `nil` format now maps to `.unavailable` → `.modelUnavailable` instead of an audio error. `supportedLocale(equivalentTo:)` canonicalizes `fr-FR` to `fr_FR`.

## TDD record

- RED (first round): missing-type compile failure before any production types existed.
- RED (this round): the review listed nine defects, and the first build of the redesign failed on the stored-iterator pump (`cannot call mutating async function 'next()' on actor-isolated property 'iterator'`, then `sending 'iterator' risks causing data races`). The new lifecycle tests were written together with the redesign, not strictly before it. On first run they crashed with SIGTRAP in `testFinishDrainsAcceptedAudioFromClosedProducer`; the cause was the real Int16 precondition above, now fixed. `testNewStartSupersedesStaleStartAndCancelsItsSession` failed because of a test index error: fake sessions are recorded in completion order.
- GREEN: see Verification.

## Verification

The concurrent Task 4 work has an in-progress edit to `apple/macos/Package.swift` that removes the `LingxiVoiceHostTests` target. To avoid touching it, tests ran in a scratch package at `/tmp/lingxi-voice-pkg`. Its `Package.swift` copies the committed `LingxiVoiceHost` target settings (tools 6.4.0, macOS 26, Swift 6 mode) and symlinks the real `Sources/LingxiVoiceHost` and `Tests/LingxiVoiceHostTests` directories.

```text
swift test --filter 'AppleSpeechProviderTests|SpeechTranscriptTests|AnalyzerInputFeederTests|SpeechModelControllerTests'
Test run with 36 tests in 4 suites passed   (5 consecutive runs)

swift test   # whole LingxiVoiceHost suite, including AudioCaptureTests / BoundedAudioChannelTests / VoiceContractTests
Test run with 50 tests in 7 suites passed   (3 consecutive runs)
```

`git diff --check` passes. `swift-format` is not installed. Toolchain: Xcode 27.2 (27B52), macOS 27.2 SDK, Swift 6.4.2. Xcode 27.1 is not installed.

## Files

- `apple/macos/Sources/LingxiVoiceHost/AppleSpeechProvider.swift`: provider lifecycle and `SpeechTranscript`.
- `apple/macos/Sources/LingxiVoiceHost/SpeechRecognitionBackend.swift`: `SpeechTimeRange`, `SpeechAudioFormat`, `AnalyzerInputFeeder`, `ContinuousVoiceClock`, backend, native session actor.
- `apple/macos/Sources/LingxiVoiceHost/SpeechModelController.swift`: `AppleSpeechAssetInventory` is a struct.
- `apple/macos/Sources/LingxiVoiceHost/AudioCapture.swift`: `AudioCapturing: Sendable` only.
- `apple/macos/Tests/LingxiVoiceHostTests/AppleSpeechProviderTests.swift`, `SpeechTestSupport.swift` (new: `TestGate`, `ManualVoiceClock`, buffer helpers).

Not touched: `core/`, Cargo files, `Package.swift`, `RustVoiceBridgeFFI`/`CLingxiVoice` (concurrent Task 3/4).

## Real-device gaps (manual validation still required)

None of the following has been run: real microphone recognition, permission prompts, clean-machine model download through `AssetInventory`, native result timing and final emission, analyzer cancellation during live analysis, audio route changes, or arbitrary-locale recognition quality. The 500 ms drain grace and the bounded queue sizes (input 4, results 64, events 64) are untested design values that need checking against real capture cadence.
