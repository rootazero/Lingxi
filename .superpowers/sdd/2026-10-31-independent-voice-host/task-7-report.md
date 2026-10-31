# Task 7 — Independent Voice Host

## Status

Implemented and committed in the original Task 7 commit, then hardened for review blockers. The review-fix commit is `b37118e fix(voice): preserve raw fallback and restart isolation`. The capture handoff follow-up is `fix(voice): coordinate capture handoff` and is committed after the validations below.

## RED

The original TDD run began with `VoiceHostTests` failing because the orchestration implementation was absent. Executor tests then exposed a timeout race: an uncooperative refinement task prevented the timeout result from being delivered. Independent refinement and timeout tasks fixed that behavior.

The review pass added regressions for raw fallback with refinement enabled, timer identity, provider-generation mismatch, lower-sorting hypotheses, finalizing/refinement/publishing cancellation, and backpressure cleanup.

## GREEN

`VoiceHost` is the `@MainActor` session state machine and sole text publication point. It owns take and generation identity, permission/model/capture startup, bounded speech-event consumption, stop/finalization fallback, refinement routing, timer and provider effect execution, secure-input and target validation, cancellation, terminal cleanup, and exactly-once output acceptance.

Raw fallback now bypasses refinement. Failure and timeout fallback stop active work promptly, cancel capture/provider activity, publish at most once, and preserve the intended completed or failed terminal state. Nonterminal final frames no longer publish directly; normal publication is driven by terminal bridge frames, with bridge errors handled as explicit fallback failures.

Restart invalidates the old take immediately. Cleanup for the old provider runs asynchronously and does not block creation or scheduling of the new take. Before any current take calls `capture.start(take:)`, it awaits the shared capture's idempotent `stop()` and rechecks take identity. This prevents a rapid restart from starting capture while the previous capture teardown is still in progress; a cancelled old run cannot pass the identity check and restart capture later.

The finalization fallback keeps the latest valid full hypothesis in arrival order when it contains the committed prefix, then falls back to committed text. It does not use lexicographic ordering. Empty final text produces no output.

`VoiceEffectExecutor` preserves the complete provider request identity, rejects provider requests and cancellations whose generation does not match the take, and checks request generation again before delivering a result. Wake timer generations are tracked independently from take generations because the Rust finalization timer generation is a separate identity; stale timer callbacks are suppressed by the active timer generation.

`FoundationVoiceRefinementProvider` uses `FoundationModels` directly, checks model availability and locale support, and keeps a language-neutral source-only prompt. It also applies conservative deterministic source-preservation checks: nonempty output, source-character overlap, compatible script buckets, and a bounded result length. Failing validation returns raw fallback. These checks reduce accidental translation or expansion but cannot prove semantic equivalence, so automatic refinement remains optional and raw fallback remains the safe behavior when validation fails.

## Files

- `apple/macos/Sources/LingxiVoiceHost/VoiceHost.swift`
- `apple/macos/Sources/LingxiVoiceHost/VoiceSessionState.swift`
- `apple/macos/Sources/LingxiVoiceHost/VoiceEffectExecutor.swift`
- `apple/macos/Sources/LingxiVoiceHost/FoundationVoiceRefinementProvider.swift`
- `apple/macos/Tests/LingxiVoiceHostTests/VoiceHostTests.swift`
- `apple/macos/Tests/LingxiVoiceHostTests/VoiceEffectExecutorTests.swift`

Task 8 files and `Package.swift` were not modified.

## Tests

- `cd apple/macos && swift test --filter 'VoiceHostTests|VoiceEffectExecutorTests'` — 71 tests passed in 9 suites.
- `cd apple/macos && swift test --filter '^LingxiVoiceHostTests\\.'` — 71 tests passed in 9 suites, covering the complete `LingxiVoiceHostTests` target.
- `git diff --check` — passed before the capture-handoff commit.

The deterministic tests cover raw publication, automatic refinement, refinement failure and timeout fallback, raw fallback while refinement is enabled, finalizing timeout fallback from hypothesis and committed text, empty final suppression, latest valid hypothesis arrival order, cancellation during finalizing/refinement/publishing, backpressure cleanup, rapid restart capture handoff with gated stop, timer replacement, provider identity and generation validation, timeout races, and cancelled requests.

## Risks and validation limits

This run validates deterministic fakes and the existing package test environment. It does not claim validation with a real Foundation Models session, microphone, audio route, SpeechAnalyzer device, or production IMK target. The source-preservation checks are conservative heuristics: they can reject a legitimate correction or accept a semantically wrong result that shares script and characters. They are a safety gate, not proof of language preservation. The refinement timeout is host-injected and defaults to 750 ms, matching the existing local Track C timeout contract.
