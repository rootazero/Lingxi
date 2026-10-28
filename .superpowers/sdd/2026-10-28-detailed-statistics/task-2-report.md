# Task 2 report

## RED
- `cargo test -p statistics storage` initially failed because `StatisticsStore::open` was absent.
- After adding the required tests before production completion, the new compaction/retry behavior failed: compaction was absent and the initial failed-retry fixture hung because opening a directory as an append file blocks on this platform. The fixture was changed to an invalid nested path; the regression now completes and verifies pending state.

## GREEN
- `cargo test -p statistics`: 16 passed, 0 failed; doc-tests 0 passed.
- `cargo fmt --check`: passed.
- `git diff --check`: passed.

## Behavior tests
- `restart_and_fold`
- `exposure_deferred`
- `usage_compacts_above_threshold_to_one_row_per_day`
- `vocabulary_compacts_above_threshold_to_one_row_per_word`
- `interrupted_temp_does_not_replace_destination`
- `failed_append_keeps_all_pending_data_and_retry_has_no_duplicate`
- `levels_path_states_and_disabled_state`

## Implementation
Usage and vocabulary journals load malformed rows permissively, fold repeated usage days, and apply the last vocabulary snapshot. Persist appends dirty state, flushes, compacts over 2,000/4,000 lines into same-directory `.tmp` files and renames them, and clears dirty state only after successful writes. Disabled stores perform no persistence I/O. Levels are optional and malformed/missing files leave levels unavailable.

## Root cause of hang
The earlier failure test created `usage-v1.tsv` as a directory and then called `OpenOptions::append().open` on it. On this macOS filesystem that operation blocked instead of returning an error. The test now uses a missing nested path for deterministic immediate failure and restores the valid directory for retry.

## Remaining risks
Atomic rename behavior is exercised through destination preservation and same-directory temp naming, but crash injection around flush/rename is not available in this test environment. Journal compaction errors after an append are a narrow retry edge because pending usage is cleared after its own successful flush.
