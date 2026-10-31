# Task 8: pluggable IMK environment/output adapters

## RED

- Added the `LingxiVoiceIMK` test target and first secure-input behavior test before adding its source target.
- `swift test --filter LingxiVoiceIMKTests/IMKVoiceEnvironmentTests/testSecureInputRejectsStart` failed as expected because `Sources/LingxiVoiceIMK` did not yet exist.
- The first package test attempt also exposed the existing worktree’s missing `core/target/release/libffi.a`; the unchanged Rust source was built with `cargo build --release -p ffi` to provide the existing Swift test harness artifact.

## GREEN

- Implemented permission query/request delegation, not-determined permission requests, denied/restricted rejection, authorized-take revocation, secure-input rejection and mid-take cancellation.
- Bound each take to its start target and target revision. A target transition invalidates the take permanently, including A→B→A before the next validation.
- Implemented a thin `IMKTextInput` wrapper that performs one `insertText` call with no readback claim.
- `IMKVoiceTextOutput` maps environment/client failures, treats the Void IMK call as `.accepted`, and refuses a second attempt for the same take.
- Added a real `NSObject, IMKTextInput` test double covering `IMKTextInputVoiceClient`, the convenience initializer, and the exact unknown `replacementRange` passed to IMK.
- The adapter surface exposes only permission, target, secure-input, and insertion ports; it has no keyboard commit, candidate, learning, L1, L3, or keyboard AI path.

## Review hardening

- `cancelTake` now ignores late cancellation for an inactive take, so cancelling A after B starts cannot invalidate B.
- `IMKVoiceTargetSource.targetRevision` is required with no default implementation. Every conforming production or test source must provide a monotonic focus revision, which protects A→B→A identity reuse.

## Files

- `apple/macos/Package.swift`
- `apple/macos/Sources/LingxiVoiceIMK/IMKVoiceEnvironment.swift`
- `apple/macos/Sources/LingxiVoiceIMK/IMKVoiceTextOutput.swift`
- `apple/macos/Tests/LingxiVoiceIMKTests/IMKVoiceEnvironmentTests.swift`
- `apple/macos/Tests/LingxiVoiceIMKTests/IMKVoiceTextOutputTests.swift`

## Tests

- `cd apple/macos && swift test --filter 'LingxiVoiceIMKTests|VoiceContractTests'`
  - 15 IMK adapter tests passed.
  - 7 `VoiceContractTests` passed.
- `cd apple/macos && swift build --target LingxiVoiceIMK` passed during focused iteration.
- `git diff --check` passed.

## Commit

- `fix(voice): harden IMK take identity`
- `feat(voice): add pluggable IMK output adapter`

## Risks

- The adapter deliberately injects permission and target sources so tests remain deterministic. The application composition root must provide the real macOS permission source and a target source whose `targetRevision` advances whenever focus changes.
- IMK `insertText` remains an accepted/unknown-visibility operation because the platform API returns Void; the adapter performs no readback and no retry.
