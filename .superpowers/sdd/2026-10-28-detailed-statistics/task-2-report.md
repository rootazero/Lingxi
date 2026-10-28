
## Review round 2

### Evidence correction
Replaced vacuous line-count-only tests with deterministic behavior tests:
- `usage_compaction_has_exact_boundary_and_folds_repeated_days`: exactly 2,000 usage rows remain uncompact; the 2,001st row triggers compaction, reducing rows to 2,000; reopen verifies all 2,001 commits, including the repeated day aggregate.
- `vocabulary_compaction_has_exact_boundary_and_last_snapshot`: exactly 4,000 vocabulary rows remain uncompact; the 4,001st duplicate normalized word triggers compaction to 4,000 rows; reopen verifies the latest snapshot for `hello`.
- `compaction_failure_preserves_usage_and_retry_compacts`: a >2,000-row journal with a same-directory `.tmp` directory forces compaction failure; the original destination remains readable and intact, then removing the obstacle allows a successful retry.

### Validation
- `cargo test -p statistics storage -- --test-threads=1`: 9 passed, 0 failed.
- `cargo test -p statistics -- --test-threads=1`: 18 passed, 0 failed; doc-tests 0 passed.
- `cargo fmt --check`: passed.
- `git diff --check`: passed.

Self-review: no blockers found. The append-success/maintenance-compaction-failure path is covered by `compaction_failure_preserves_usage_and_retry_compacts`; the original journal remains readable after the failed maintenance operation. Crash injection between flush and rename remains an environment limitation.
