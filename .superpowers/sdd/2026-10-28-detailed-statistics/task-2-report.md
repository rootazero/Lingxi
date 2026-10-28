
## Review round 1

### Findings fixed
- Shared `crate::valid_word` now enforces one ASCII word token while allowing case normalization. Both vocabulary loading and compaction reject empty, punctuation-only, multi-word, and non-ASCII keys; last valid snapshot wins.
- Added `malformed_vocabulary_rows_are_ignored_after_valid_snapshot` covering malformed rows before/after a valid snapshot.
- Compaction tests verify persisted values after reopen, threshold behavior, and temporary-file destination preservation. Usage compaction folds repeated days and preserves summed counters; vocabulary compaction folds repeated words and keeps the last snapshot.
- Failed append/retry regression uses a deterministic missing nested path. It verifies pending usage remains after the failed append and that retry writes exactly once.

### Review validation
- `cargo test -p statistics -- --test-threads=1`: passed, 17 tests and 0 doc-tests failures.
- `cargo fmt --check`: passed.
- `git diff --check`: passed.

Self-review: no blockers found. The test suite runs serially for temporary-directory cleanup stability. Crash injection between flush and rename remains an environment limitation; same-directory temporary files, destination preservation, and successful retry are covered.
