# Task 4 report: isolated Swift voice FFI bridge

## Status

Implemented Task 4 in `/Volumes/TBU/Workspace/Lingxi/.worktrees/voice-native-host`.

## TDD evidence

### RED

The requested initial command from the repository root could not find a Swift package. The corrected command was:

```text
cd apple/macos && swift test --filter RustVoiceBridgeFFITests
```

Before the target sources were present, SwiftPM failed with:

```text
error: 'macos': Source files for target RustVoiceBridgeFFI should be located under 'Sources/RustVoiceBridgeFFI', or a custom sources path can be set with the 'path' property in Package.swift
```

A later full package test build was temporarily blocked by concurrent Task 6’s unrelated missing `AudioCaptureAdapter` test type. The Task 6 files were left untouched; the focused RustVoiceBridgeFFI product was built and run independently.

### GREEN

The focused command passed:

```text
cd apple/macos && swift test --filter RustVoiceBridgeFFITests
```

Result: **8 tests passed, 0 failed**.

The existing voice contract tests also passed:

```text
cd apple/macos && swift test --filter VoiceContractTests
```

Result: **4 tests passed, 0 failed**.

The Rust static library used by the real-symbol test was rebuilt without changing Rust sources:

```text
cd core && cargo build -p ffi --release
```

## Implementation

- Added an isolated `CLingxiVoice` C module exposing only `lingxi_voice_ffi.h`.
- Added `RustVoiceBridgeFFI` with `@MainActor public final class RustVoiceBridge: VoiceHostBridge`.
- Added strict bounded JSON wire encoding/decoding for every current `VoicePayload` and `VoiceEffect`, including canonical locales and version/flags/target checks.
- Mapped Swift UUID identities to stable nonzero numeric ABI IDs with collision probing for the current numeric Rust ABI.
- Implemented create/destroy/process/deliver lifecycle and structured remote-error projection.
- Copied borrowed response bytes inside the same C-call scope before any subsequent handle call; response envelope version, flags, null pointers, and response-size bounds are validated before decoding.
- Kept voice dependencies isolated from `HostSupport`, keyboard C/bridge targets, `RustHostBridge`, `RustHostBridgeFFI`, `AIHostBridge`, `InputController`, and `HostExecutionContext.shared`.
- Added fake-driven tests for payload/effect round trips, locale preservation, malformed response cleanup, borrowed-response copying, public process/deliver wire identity, and keyboard-queue independence.
- Added a real release-static-library symbol/link roundtrip test.

## Files

- `apple/macos/Package.swift`
- `apple/macos/Sources/CLingxiVoice/include/lingxi_voice_bridge.h`
- `apple/macos/Sources/CLingxiVoice/include/module.modulemap`
- `apple/macos/Sources/CLingxiVoice/lingxi_voice_bridge.c`
- `apple/macos/Sources/RustVoiceBridgeFFI/VoiceWireCodec.swift`
- `apple/macos/Sources/RustVoiceBridgeFFI/RustVoiceBridge.swift`
- `apple/macos/Tests/RustVoiceBridgeFFITests/VoiceWireCodecTests.swift`
- `apple/macos/Tests/RustVoiceBridgeFFITests/RustVoiceBridgeTests.swift`

## Verification

- `swift test --filter RustVoiceBridgeFFITests`: passed, 8 tests.
- `swift test --filter VoiceContractTests`: passed, 4 tests.
- `swift package dump-package`: confirmed `RustVoiceBridgeFFI` depends only on `LingxiVoiceHost` and `CLingxiVoice`, and its test target depends only on the voice bridge plus `LingxiVoiceHost`.
- `git diff --check`: passed.
- Forbidden dependency/import search: no matches in the new voice bridge, C module, or tests.

## Risks

- Superseded by the fix round below: the public lifecycle API is now complete and identity maps are bounded.
- The static library is an external build artifact; it is not committed.

## Commit

`1a7620a` — `feat(voice): add isolated Swift FFI bridge`

## Fix Round: Complete Bridge Lifecycle

Review blockers addressed:

- Public `VoiceInput(take:nowMilliseconds:payload:)` and `VoicePayload` cover all 12 Rust payloads; `VoiceHostBridge.process(_:)` takes `VoiceInput`. The legacy refine request maps through `process(_:nowMilliseconds:)`.
- `VoiceFrame` keeps status, state, terminal, preview, raw, final, final source, outcome, failure, provider error code, and every `wake_at`/`provider_request`/`cancel_request` effect. Provider effects carry a `VoiceProviderRequest` UUID identity.
- `VoiceProviderResult.status` covers `succeeded(text:)`, `failed(errorCode:)`, and `timedOut`; delivery encodes the matching Rust status.
- The codec is strict. Present optional fields must be `null` or well-typed. Unknown status, state, final source, outcome, or effect values are rejected, and so is a malformed summary. Numbers must be non-negative integers that fit in `UInt64`, so bools, fractions, negatives, overflow, and strings are rejected.
- Identity maps are bounded FIFO: sessions keep 4 entries (the active take plus tombstones) and requests keep 16. Only `.start` allocates a numeric session. An unknown non-start take throws `unknownSession`, and an unknown or mismatched delivery throws `unknownRequest`. Neither error calls Rust.

RED: `swift build --target LingxiVoiceHostTests` failed with `cannot find type 'VoicePayload' in scope` before implementation.

Verification:

- `swift test --skip-build --filter RustVoiceBridgeFFITests`: passed, 13 tests. This includes the strict malformed matrix and the full real refine flow against `core/target/release/libffi.a` (raw="raw text", final="refined text", final_source=refined).
- `swift test --skip-build --filter VoiceContractTests`: passed, 7 tests.
- `swift build` (whole package): passed.
- `git diff --check`: passed; the forbidden import search returned no matches.
- No changes were made to core, audio/provider files, or `Package.swift`.

Risk: `cancel_request` for an evicted request surfaces a fresh placeholder identity that the host cannot match. It is safe to ignore because that request can no longer be delivered.
