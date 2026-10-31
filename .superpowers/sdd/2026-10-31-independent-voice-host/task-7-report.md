# Task 7 — Independent Voice Host

## Status

Implemented and committed as `feat(voice): orchestrate isolated voice sessions`.

## RED

The first focused test run was intentionally executed before the orchestration implementation. `swift test --filter VoiceHostTests` failed because `VoiceHost` and its orchestration support were not present. During executor TDD, the initial structured task group also exposed a real timeout bug: an uncooperative refinement task prevented the timeout result from being delivered. The executor was changed to independent refinement and timeout tasks with a winner gate and request identity checks.

## GREEN

`VoiceHost` is the `@MainActor` session state machine and sole text publication point. It owns take and generation identity, permission/model/capture startup, bounded async speech event consumption, stop/finalization fallback, refinement routing, timer and provider effect execution, secure-input and target validation, cancellation, terminal cleanup, and exactly-once output acceptance.

The finalization fallback uses the latest full hypothesis only when it contains the committed prefix, then falls back to committed text. Empty final text produces no output. Refinement failures, unavailable models, and host timeouts publish the raw final once. Late events and provider results from cancelled or superseded takes are dropped.

`VoiceEffectExecutor` preserves request, take, and generation identity while executing every `VoiceFrame` effect. Voice clock wakeups replace older timers. Refinement and timeout tasks race independently so a provider that does not observe cancellation cannot block the timeout path.

`FoundationVoiceRefinementProvider` uses `FoundationModels` directly, checks model availability and locale support, keeps the original language, and maps unavailable, unsupported, empty, and other model failures to raw fallback. It has no cloud, audio, keyboard, or `AIProvider` dependency.

## Files

- `apple/macos/Sources/LingxiVoiceHost/VoiceHost.swift`
- `apple/macos/Sources/LingxiVoiceHost/VoiceSessionState.swift`
- `apple/macos/Sources/LingxiVoiceHost/VoiceEffectExecutor.swift`
- `apple/macos/Sources/LingxiVoiceHost/FoundationVoiceRefinementProvider.swift`
- `apple/macos/Tests/LingxiVoiceHostTests/VoiceHostTests.swift`
- `apple/macos/Tests/LingxiVoiceHostTests/VoiceEffectExecutorTests.swift`

Task 8 files and `Package.swift` were not modified.

## Tests

- `cd apple/macos && swift test --filter 'VoiceHostTests|VoiceEffectExecutorTests'` — 64 tests passed, including all existing voice host support suites.
- `cd apple/macos && swift test` — passed the package test suite, including Rust voice bridge tests, IMK voice adapter tests, and existing voice tests.
- `git diff --check` — passed.

The deterministic tests cover raw publication, automatic refinement, refinement failure and timeout fallback, finalizing timeout fallback from hypothesis and committed text, empty final suppression, cancellation and late callbacks, rapid restart isolation, timer replacement, provider identity/error mapping, timeout races, and cancelled requests.

## Risks and validation limits

This run validates only deterministic fakes and the existing package test environment. It does not claim validation with a real Foundation Models session, microphone, audio route, SpeechAnalyzer device, or production IMK target. The refinement timeout is host-injected and defaults to 750 ms, matching the existing local Track C timeout contract.
