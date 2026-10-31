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

- The current public Swift Task 1 contract is refinement-oriented, so `RustVoiceBridge.process` maps it to the ABI’s `refine` payload. Future public voice lifecycle APIs can call the internal complete payload codec directly.
- The numeric UUID mapping is stable for a bridge lifetime and collision-safe, but the current C ABI cannot carry the UUID string directly.
- The static library is an external build artifact; it is not committed.

## Commit

`17919d1` — `feat(voice): add isolated Swift FFI bridge`
