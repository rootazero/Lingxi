
## Verification resumed after FFI rebuild

Memory pressure was clear (72% free). Rebuilt the worktree archive:

```text
cargo build --release -p ffi
```

Result: PASS; release `ffi` built in 12.17s, including the `statistics` crate.

The first focused Swift run then exposed and fixed owned UI-test issues: Swift 6 type-check complexity, missing `@MainActor` test isolation, and AppKit accessibility getter usage. A subsequent focused run exposed a real unavailable-state assertion gap; `StatisticsPageView` now explicitly renders `等级词表不可用` when CEFR data is unavailable.

GREEN focused result:

```text
cd apple/macos; swift test --filter StatisticsPageViewTests
```

Result: PASS — `StatisticsPageViewTests`: 2 tests, 0 failures. The package reported other test targets as selected with 0 tests, as expected for the filter.

Relevant navigation result:

```text
cd apple/macos; swift test --filter NavigationTests
```

Result: PASS — `NavigationTests.xctest`: 76 tests, 0 failures, including the 2 statistics page tests.

Build result:

```text
cd apple/macos; swift build
```

Result: PASS — build complete.

Final verification also ran `git diff --check`: PASS. The verification fix is limited to the owned statistics page and fixture test. Remaining concern: independent review is still required before Task 5B acceptance; unrelated pre-existing Swift actor warnings remain outside this scope.
