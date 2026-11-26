# Task 1 — P1/P2 review follow-up

Scope: `refactor/ai-wiring` at `ae60fde8`. The dispatcher fix remains unchanged; only the coordinator timer visibility, regression tests, and this evidence report are part of this follow-up. The guarded archive build is recorded in [task1-deadline-report.md](task1-deadline-report.md).

## Regression coverage

- Stale A failure/result: A never reaches the bridge or publisher. Same-generation B delivers with its own matching request, owner, and projection stamps. The bridge receives only B once, and the publisher receives only B's `妳` once, even with duplicate B delivery.
- Deferred Local follow-up: the fixture emits a debounce wake effect (token `3`, absolute deadline `125`); `ManualTimers` fires it. The bridge records any use of token `3` and only returns the replacement for the exact identity, deadline, and token. Accepted empty A completion replays it once; the resulting B request has its own stamp and accepts a matching empty projection. Duplicate completion does not replay it again. `PredictionCoordinator.fire` is `private` again.
- Negative replay coverage arms the same replacement for provider refusal, host revocation, deadline equality through the real `AIL2ProviderDispatcher` submission gate, and a delivery rejection thrown by the configured bridge fixture. Each asserts no use of token `3`, no replacement dispatch, and no projection.
- Real controller/Rust bridge cloud expiry coverage checks the existing panel's L1 candidate list and order, no L2 supplements, no transport/fallback, and no text insertion.

## Deadline red → green

Temporarily replaced only `apple/macos/Sources/AIProvider/ProviderDispatcher.swift` with `git show b2986666:apple/macos/Sources/AIProvider/ProviderDispatcher.swift` and ran:

```sh
LINGXI_FFI_ARCHIVE="$PWD/core/target/debug/libffi.a" swift test --package-path apple/macos --filter 'LocalContextDispatchTests/requestExpiredBeforeProviderDispatchEndsCurrentOwner'
```

Red (exit 1, one test and one issue; local log `task1-review-deadline-red.log`):

```text
✘ Test requestExpiredBeforeProviderDispatchEndsCurrentOwner() recorded an issue at LocalContextDispatchTests.swift:119:9: Expectation failed: failures == [owner]
↳ failures == [owner] → false
↳   failures → []
```

Restored the dispatcher byte-for-byte from `ae60fde8`; `git diff --exit-code ae60fde8 -- apple/macos/Sources/AIProvider/ProviderDispatcher.swift` passed. Then ran:

```sh
LINGXI_FFI_ARCHIVE="$PWD/core/target/debug/libffi.a" swift test --package-path apple/macos --filter 'CloudCoordinatorTests|LocalContextDispatchTests|CloudL2IntegrationTests'
```

Green (local log `task1-review-green.log`): `CloudCoordinatorTests` 10 passed, `LocalContextDispatchTests` 8 passed (including the red test), and `CloudL2IntegrationTests` 18 passed (including L1 preservation at expiry). `git diff --check` passed.

## Limits

No Cargo invocation; the existing guarded FFI archive was reused. Timer/order regressions use a fixture; the L1 check uses the real Rust bridge with stubbed transport. No physical device, Accessibility, or release validation was performed. No main, remote, or later-task changes.
