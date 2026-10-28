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
