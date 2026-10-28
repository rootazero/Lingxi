# Task 3 report — focused Engine usage tests

## RED / GREEN

Added five focused real Engine tests in `core/crates/engine/src/engine.rs`; all test names contain `usage`:

- `usage_ai_host_failure_is_none_and_success_is_exactly_one`
- `usage_empty_and_preview_frames_are_none`
- `usage_selected_chinese_counts_segments_not_han_runs`
- `usage_english_candidate_is_candidate_and_raw_enter_is_direct`
- `usage_partial_selection_has_no_delta_and_no_duplicate_full_commit`

Meaningful RED was captured with the new assertions before final correction: `cargo test -p engine usage` ran 4 tests, with failures in `usage_selected_chinese_counts_segments_not_han_runs` (observed Han count 4 vs an initially incorrect fixture expectation of 5) and `usage_partial_selection_has_no_delta_and_no_duplicate_full_commit` (the initial candidate index selected a full commit). These were test fixture/assertion corrections; no production defect was exposed.

Final focused command:

`cargo test -p engine usage`

Result: **5 passed, 0 failed** in the Engine unit target; all other test targets ran 0 filtered tests.

## Full validation

- `cargo test -p engine` — **199 passed, 0 failed**, with 1 existing release-only performance test ignored.
- `cargo fmt --all` followed by `cargo fmt --all -- --check` — passed.
- `git diff --check` — passed.

## Coverage decisions

The tests use existing `Engine`, `sample_dictionary`, `engine_with_base`, `EnglishIndex`, candidate selection, Raw Enter, preview, and `confirm_commit` entry points. They verify Chinese segment counting versus Han runs, English Candidate and Raw Direct kinds, multi-segment Chinese commits, empty/preview `None`, partial selection `None`, host-failed AI confirmation without usage, successful AI exactly one commit delta, and no duplicate candidate/Raw usage. No synthetic Frame construction or production change was needed after the tests were added.

## Self-review / concerns

Only `core/crates/engine/src/engine.rs` changed in this follow-up. Statistics internals/storage, FFI, Swift, and unrelated task files were untouched. The report is stored at the required ignored SDD path and will be force-staged explicitly. Residual risk: the focused tests are unit-module tests rather than a separate integration target because they reuse private Engine fixture helpers and candidate resolution; they still exercise real public Engine behavior except for selecting the candidate index through the returned public Frame.

## Review fix round 1

Added the subsequent-event assertion to `usage_ai_host_failure_is_none_and_success_is_exactly_one`; successful AI usage is carried by `CommitOutcome` and the next `Engine::handle` frame has `usage == None`. The production finalization path now calls `finish_commit_gated` for confirmed AI commits so it preserves learning/state cleanup without populating `pending_usage`.

Correction frames now consume `pending_usage` in `select_correction`. Direct L2 candidate selection now constructs the usage delta at its full commit boundary and consumes it on the returned commit frame. These changes prevent delayed usage on unrelated events and keep each commit's metadata on the same event.

Round 1 focused validation: `cargo test -p engine usage` — 5 passed, 0 failed. Full Engine validation: `cargo test -p engine` — 199 passed, 0 failed, 1 existing release-only performance test ignored. `cargo fmt --all -- --check` and `git diff --check` passed.

Review limitation: correction and direct L2 same-event paths are fixed at their narrow Engine finalization boundaries; existing public integration fixtures already exercise those paths, while this round's focused assertions directly cover AI subsequent-event leakage and the common candidate/Raw paths.

## Review fix round 1 completion

Added explicit usage assertions for all previously missing paths:

- `usage_select_correction_is_same_event_and_no_leak`: correction selection returns usage on its commit Frame and the next event has none.
- `usage_select_l2_candidate_is_same_event_and_no_leak`: direct L2 selection returns usage on its commit Frame and the next event has none.
- `usage_mixed_sources_preserve_english_kinds_at_commit_boundary`: real `usage_delta` boundary test verifies Chinese, English Candidate, and Raw Direct classification in one mixed segment set. Public composition cannot create a mixed Chinese/English committed segment list in one candidate, so this uses the narrowest production helper boundary.

Focused command: `cargo test -p engine usage` — **8 usage tests passed** (6 unit tests, 1 correction integration test, 1 L2 integration test). Full command: `cargo test -p engine` — **200 unit tests, 10 correction tests, 3 staging tests, 3 display tests, 1 property test, 25 golden tests, 14 keyboard tests, 2 L1 tests, 23 L2 tests, 1 lattice test, 24 learning tests, 7 mixed-input tests, 3 navigation tests, 8 scorer tests, 9 shuangpin tests passed; 1 existing release-only navigation test ignored**. `cargo fmt --all -- --check` and `git diff --check` passed.
