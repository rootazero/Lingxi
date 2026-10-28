
## Independent review fixes and final GREEN verification

Applied all three review findings:

1. Updated `PreferencesSidebarTests` to require `StatisticsPage` and `StatisticsPage.usageTable`, and explicitly assert that `statisticsUnavailable` is absent.
2. Removed the superseded `statisticsDirectoryLabel`, `statisticsFootprintLabel`, and `statisticsAvailabilityLabel` declarations and all related styling/refresh references. The page now obtains directory and footprint values as local values when it is rendered.
3. Added `testFixtureStatisticsPageKeepsUsageWhenLevelsAreUnavailable`. It uses an available snapshot with `levelsAvailable == false`, verifies usage remains visible, verifies `等级词表不可用`, and rejects a fabricated zero-level row. Existing fully unavailable coverage remains.

Final GREEN verification:

```text
cd apple/macos; swift test --filter StatisticsPageViewTests
```

PASS — 3 tests, 0 failures.

```text
cd apple/macos; swift test
```

PASS — full package suite completed successfully with 0 failures. The package output reported every XCTest target as passed; the final targets included AIProviderTests 67, AIHostBridgeTests 128, and NavigationTests including the three statistics tests. Swift Testing suites also passed.

```text
cd apple/macos; swift build
```

PASS — build complete.

```text
git diff --check
```

PASS — no whitespace errors.

No Line A, Rust, resource, build, or bundle files were changed. Task 5B remains pending independent re-review and is not claimed accepted.
