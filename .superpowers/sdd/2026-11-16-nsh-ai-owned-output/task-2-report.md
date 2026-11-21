# D2 transport fix report

## Scope

This fix is limited to `platform-only/windows/src/transport.rs`, based on `c74f9c40ff657f3d4b25cf1d03042703ef182815` and its parent `3ae687bd44ba4845c5b7aa37c256c27c2b5a893`. No Core, C ABI, macOS, NSH, provider, UI, credential, dependency, or global changes were made.

## Findings fixed

1. The WinHTTP context value is now an opaque, monotonically allocated `usize` token. `CallbackRegistry::admit` holds the registry lock while finding the token, locks the entry state, rejects retired entries, increments the admitted callback count, and only then clones/exposes the `Arc<CallbackContext>`. Retirement also holds the registry lock and marks the entry retired, preventing new admissions. Registry locks are released before any callback work or WinHTTP API call. Tokens are never reused; checked allocation fails closed at exhaustion. The owner removes the entry only after `HANDLE_CLOSING` and zero admitted callback frames. Late callbacks return before dereferencing the opaque value.
2. `WinHttpSetStatusCallback` is checked for the documented `WINHTTP_INVALID_STATUS_CALLBACK` sentinel (`usize::MAX` in the Windows binding). Setup unregisters the token, drops the context, closes request/parent handles, and returns `TransportError::Setup` before `WinHttpSendRequest`.
3. `read_capacity` is published with release ordering before `WinHttpReadData`. The callback loads it with acquire ordering, rejects null or oversized `READ_COMPLETE` metadata before constructing a slice or copying, and keeps the read buffer alive until the admitted callback frame releases it.

The callback remains notification-only: it copies bounded completion data and posts owner events. The owner remains the only caller of send, receive, read, and close APIs; no application mutex is held over a WinHTTP call.

## Tests

Focused command:

```text
cd platform-only/windows && cargo test --lib transport::tests -- --nocapture
```

Result: exit 0; 13 passed, 0 failed, 0 ignored. This includes loopback POST/redirect/body/header/cancellation cases and deterministic production registry/state-machine tests for admission versus retirement, late and duplicate terminal callbacks, token exhaustion, callback registration cleanup, null/oversized read metadata, nested frames, and read-buffer lifetime.

Formatting and diff checks:

```text
rustfmt --edition 2021 platform-only/windows/src/transport.rs
rustfmt --edition 2021 --check platform-only/windows/src/transport.rs
 git diff --check
```

All passed with exit 0. The leading space before `git diff --check` is the exact shell command recorded in the terminal; it ran successfully.

The first canonical all-target attempt was interrupted/unverifiable: `/tmp/lingxi-task2-all-targets.log` ended during `host_library` after earlier groups passed and had no terminal footer or exit code. It is not reported as a suite pass.

The one authorized fresh final run used a distinct log `/tmp/lingxi-task2-all-targets-final.log`:

```text
cd platform-only/windows
cargo test --all-targets > /tmp/lingxi-task2-all-targets-final.log 2>&1
rc=$?
tail -n 40 /tmp/lingxi-task2-all-targets-final.log
printf 'EXIT_CODE=%s\\n' "$rc"
exit "$rc"
```

Result: exit code 0. The terminal footer reported these groups, all passed: 19, 15, 20, 25, 21, 12, 11, 20, 9, 17, and 0 tests; 0 failed throughout. Group durations were 4.63s, 0.13s, 26.30s, 249.88s, 275.58s, 228.25s, 93.10s, 203.09s, 60.88s, 0.17s, and 0.00s.

## Diff and lifetime limitations

The production diff is 505 insertions and 122 deletions in `platform-only/windows/src/transport.rs`; `git diff --check` passed. The unrelated untracked `.audit/` directory was preserved and not staged. Native WinHTTP scheduling outside the exercised owner/registry state machine remains a platform limitation; the deterministic tests establish the production admission and reclamation rules but do not claim to enumerate every kernel schedule. Fresh independent review is still required before acceptance.

## Commit

The source fix is commit `37574d4f6ec2fcf2f0e178614e10b75e3ad5541f` (`fix(windows): harden async transport callback lifetime`). Coordinator verified this SHA after the implementer committed.

## Independent acceptance and evidence limits

Fresh review `task-2-fix-review-output.md` accepted all three findings with notes. Deterministic tests exercise the production registry, owner, callback and API-frame paths. They do not force every native WinHTTP scheduling order or prove real cloud/model behavior. The canonical final suite passed 169 tests across 11 groups with terminal exit 0. Coordinator preserved its actual log, terminal excerpt and source/log hashes in `C:/Temp/lingxi-nsh-ai-20261116/transport-fix/`. This acceptance covers the bounded local transport unit only; AI config gates, actual L2/L3 integration, cloud TLS/auth, UI, speech and final keyboard acceptance remain later work.
