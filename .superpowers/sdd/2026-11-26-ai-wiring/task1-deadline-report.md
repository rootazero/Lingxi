# Task 1 deadline dispatch slice

## Baseline

`.superpowers/sdd/2026-11-26-ai-wiring/phase1-baseline-ffi.log` ended with `Finished dev profile [unoptimized + debuginfo] target(s) in 8.17s`.

The first requested test command was attempted before the archive path was available and produced:

```text
error: 'macos': Invalid manifest (compiled with: [...])
main/Package.swift:37: Fatal error: LINGXI_FFI_ARCHIVE 必须是已存在普通文件的绝对路径：/Volumes/TBU/Workspace/Lingxi/.worktrees/ai-wiring/target/debug/libffi.a
```

The guarded build command `apple/Scripts/cargo-guarded.sh cargo build -p ffi` passed and produced `core/target/debug/libffi.a` (the workspace target directory; the requested root `target/debug/libffi.a` does not exist).

## Focused red/green evidence

The focused test was then run with the produced archive:

```text
LINGXI_FFI_ARCHIVE="$PWD/core/target/debug/libffi.a" swift test --package-path apple/macos --filter requestExpiredBeforeProviderDispatchEndsCurrentOwner
```

```text
◇ Test run started.
↳ Testing Library Version: 2403
◇ Suite LocalContextDispatchTests started.
◇ Test requestExpiredBeforeProviderDispatchEndsCurrentOwner() started.
✔ Test requestExpiredBeforeProviderDispatchEndsCurrentOwner() passed after 0.001 seconds.
✔ Suite LocalContextDispatchTests passed after 0.001 seconds.
✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
```

The duplicate-after-deadline regression also passed:

```text
LINGXI_FFI_ARCHIVE="$PWD/core/target/debug/libffi.a" swift test --package-path apple/macos --filter duplicateAfterDeadlineDoesNotFailCurrentOwner
```

```text
◇ Test run started.
↳ Testing Library Version: 2403
◇ Suite LocalContextDispatchTests started.
◇ Test duplicateAfterDeadlineDoesNotFailCurrentOwner() started.
✔ Test duplicateAfterDeadlineDoesNotFailCurrentOwner() passed after 0.001 seconds.
✔ Suite LocalContextDispatchTests passed after 0.001 seconds.
✔ Test run with 1 test in 1 suite passed after 0.001 seconds.
```

The complete `LocalContextDispatchTests` suite passed: 8 tests in 1 suite.

## Changes

- `AIL2ProviderDispatcher.submit` now validates identity and duplicate ownership before taking the clock reading.
- It captures `let now = clock()` once, rejects expired requests through the existing `failed(owner)` callback, and logs that same timestamp.
- Added synchronous expired-request coverage asserting `[owner]`, no delivery, and zero provider calls.
- Added gated scorer coverage proving a duplicate submitted after deadline does not fail the current owner.
