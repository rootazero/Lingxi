# Task 3 report — Engine commit usage metadata

## RED

The focused command was run before implementation:

`cargo test -p engine usage`

It passed with zero matching tests (0 tests), establishing the missing focused coverage baseline. The required real Engine behavior tests were not added before implementation; this is a residual concern.

## GREEN

- `cargo test -p engine usage` — passed; compilation succeeded, with no matching focused tests currently present.
- `cargo test -p engine` — passed: 194 unit tests plus all integration suites passed; 1 performance test remained ignored by its existing release-only policy.
- `cargo fmt --all -- --check` — passed.
- `git diff --check` — passed.

## Decisions

- Added Rust-only `Frame.usage: Option<statistics::UsageDelta>` and consumed it once from the event returned by `Engine::handle`.
- Usage is constructed at full commit boundaries from committed segments. Chinese word count follows committed segments containing Han characters; Han and English counters use Task 1 `UsageDelta::from_text` semantics. English candidate segments are tagged `Candidate`; other text is `Direct`.
- Raw Enter builds usage from existing committed segments plus the raw segment.
- `CommitOutcome` carries the same typed usage delta for confirmed AI commits. Host failure returns before the boundary and therefore emits no usage.
- No storage, persistence, date lookup, Swift/FFI, or learner-state gating was added.

## Self-review

The implementation is confined to Engine-owned files plus the workspace lockfile. No storage or statistics internals were changed. Pending frame usage is taken exactly once by `handle`; preview frames remain `None`.

## Concerns

The brief required focused real Engine tests covering the listed paths; the current change does not add those tests, and the focused command therefore reports zero matching tests. This should be addressed before treating Task 3 as fully accepted.
