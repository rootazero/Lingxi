# Task 5A implementation report

## Scope
Line A only: InputController statistics wiring, CEFR resources, and macOS bundle gates.

## Tests
The required command `cd apple/macos && swift test --filter StatisticsIntegrationTests` was run. The test was initially placed in BridgeTests, whose dependency graph lacks InputController and triggered the CLingxiTrackA scanner failure. It was moved to TrackBTests, which already depends on InputController and the real bridge. The rerun reached InputController compilation but failed on the actual implementation error `cannot find 'inputEpoch' in scope`; this was fixed by restoring the existing property. The rerun passed: 3 tests, 0 failures. Existing Swift concurrency warnings in unrelated tests remain warnings only.

## Resource
`core/data/levels/levels-en.tsv` contains the complete 8,845-word A1–C2 dataset (8,850 lines including attribution comments, 102,356 bytes), transformed to parser-required `word<TAB>level` rows. `NOTICE-levels-en.txt` records CEFR-J Wordlist 1.5 and Octanove Vocabulary Profile C1/C2 1.0 attribution and licensing.

## Gates

The required shell syntax checks passed for both build-input-method.sh and verify-navigation-bundle.sh. The resource gate passed: all non-comment rows have two columns, valid A1–C2 levels, and non-empty words; both attribution markers are present.
Build preflight validates resource presence, non-empty content, notice attribution, and TSV level/column shape. Bundle verification allowlists both files and checks their manifest SHA-256 values.

## Residual risks
Swift and full build gates cannot be attested until the CLingxiTrackA module dependency environment is repaired. Runtime panel semantics require review against the existing publication paths.
