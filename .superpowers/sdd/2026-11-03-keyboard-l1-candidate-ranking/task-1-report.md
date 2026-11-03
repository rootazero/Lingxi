# Task 1 Report: Add the internal evidence contract and comparator

## Status

Completed. Task 1 implementation is committed and isolated to the requested candidate evidence module and module registration.

## Commit

- `c644114b2ea4443f024101917d209b8557e84394` — `refactor(engine): add unified candidate evidence ranking`

## Implementation

- Added the private `candidates::evidence` module.
- Added `CandidateEvidence`, `CoverageEvidence`, `SourceEvidence`, `ScoreEvidence`, and `StableEvidence` with `pub(crate)` visibility.
- Added deterministic `compare_evidence` and `sort_and_dedupe` functions.
- Kept `Candidate` and its public/FFI-facing shapes unchanged.
- Separated coverage state from candidate kind so a full exact multi-word sentence retains `CandidateKind::Sentence` while still receiving full/exact coverage evidence.
- Normalized non-finite score inputs to `f32::NEG_INFINITY` and used `total_cmp` for score ordering.
- Added focused tests for full exact versus segmented candidates, full exact multi-word sentences, completion versus complete candidates, primary versus domain/secondary sources, non-finite scores, and deterministic duplicate selection.

## Tests and checks

- `cargo test -p engine evidence` — initially failed as expected before the evidence file existed with `error[E0583]: file not found for module evidence`; after implementation, passed: 6 tests passed, 0 failed.
- `cargo fmt --check` — passed after formatting.
- `git diff --check` — passed before commit.

## Files changed

- `core/crates/engine/src/candidates/mod.rs`
- `core/crates/engine/src/candidates/evidence.rs`

## Concerns

- The evidence contract is intentionally not wired into assembly or engine candidate production in this task; those integrations belong to later plan tasks. Therefore Rust reports dead-code warnings for the new private types and functions until the next integration task consumes them.
- The two pre-existing untracked design/plan files under `docs/superpowers/` were left untouched and were not included in the commit.

## Fix Round 1

- Finding: `ScoreEvidence::new` normalized values, but crate-visible fields could subsequently be changed to NaN or infinity before `score_cmp` compared them.
- Fix: `score_cmp` now applies `finite_or_floor` to `model`, `learner`, and `personal` at comparison time, preserving deterministic `f32::NEG_INFINITY` fallback regardless of later mutation.
- Regression: `mutated_non_finite_scores_use_a_deterministic_fallback` mutates all three fields after construction and verifies comparisons; it also checks each score dimension independently.
- Exact command: from `core`, `source /tmp/lingxi-cargo-guard.sh && cargo test -p engine evidence`
- Result: PASS; 7 tests passed, 0 failed, 244 filtered out. Cargo emitted existing dead-code warnings because the evidence API is not yet integrated; no test failures.
- Commit: `fix(engine): normalize score comparisons`
