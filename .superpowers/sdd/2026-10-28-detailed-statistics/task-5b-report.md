# Task 5B report — Complete AppKit statistics page

## Scope

Implemented the AppKit statistics page in the isolated UI worktree. `StatisticsPageView.render(snapshot:dataDirectory:footprint:)` consumes the typed `StatisticsSnapshot`; production code does not read TSV files or construct a statistics store. The page uses one vertical `NSScrollView`, semantic AppKit colors, `NSStackView` sections, and `NSGridView` tables.

## TDD evidence

RED command (from repository root):

```text
cd apple/macos; swift test --filter StatisticsPageViewTests
```

Result: failed before compiling the focused test because this worktree did not contain `core/target/release/libffi.a`:

```text
Build input file cannot be found: '/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats-ui/core/target/release/libffi.a'
```

A second run supplied the already-existing sibling release archive as a build input only:

```text
LINGXI_FFI_ARCHIVE=/Volumes/TBU/Workspace/Lingxi/core/target/release/libffi.a bash -lc 'cd apple/macos; swift test --filter StatisticsPageViewTests'
```

It reached linking and failed because the sibling archive predates the Task 4 statistics symbols (`_lx_host_record_english_exposure`, `_lx_host_record_text_commit`, `_lx_host_set_statistics_day`, `_lx_host_statistics`). Therefore no GREEN runtime count is claimed in this worktree. `swift build` reached `InputController` compilation and hit the same stale-archive linker failure.

## Fixture assertions

`StatisticsPageViewTests` is explicitly labeled as fixture-driven and uses synthetic values only. It asserts:

- Today, recent seven days, total rows; four usage columns; comma formatting.
- Book equivalent, first-recorded date, active days, local-only explanation.
- Five vocabulary totals and the familiar threshold of 3.
- All six CEFR levels, unavailable state, and missing-level behavior.
- Stable accessibility identifiers for the page, scroll view, usage, vocabulary, and CEFR tables.
- Narrow width construction and vertical scrollability.

## Self-review

- Placeholder `statisticsUnavailable` was removed from the statistics category identifiers.
- The old unimplemented-statistics copy was removed from the statistics refresh path.
- The About/license text includes concise CEFR-J/Octanove attribution and points to the bundled NOTICE.
- No Line A files, Rust files, resources, build scripts, or bundle files were edited.
- `git diff --check` passed.

## Remaining concerns

The focused test and final build require a release Rust archive rebuilt from the accepted Task 4/Line A sources. The current sibling archive lacks the four statistics ABI symbols, so GREEN test counts and full navigation/build verification remain blocked by the available build artifact rather than by a reported Swift compiler error.
