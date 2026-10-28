# Task 5A implementation report

## Scope

Line A only: InputController statistics wiring, CEFR resources, and macOS bundle gates. The merged UI page is owned and reviewed separately as Task 5B.

## Implementation commits

- `817fea2`: real statistics events and CEFR resource wiring.
- `eb85731`: close event and bundle gate findings.
- `ba7e8e0`: finish direct-commit, date, navigation, and fixture correctness.
- `ac0f8c6`: keep statistics-day cache on the IMK/MainActor path.
- `59420c842de264e986f901c0fe8a25e017919017`: bridge-level production-seam tests.
- `f35cbbab2f02d27ebc30b671f8375f4a83581dd7`: InputController-focused integration tests.

The final review corrections update the tests and acceptance reports without changing the production statistics behavior.

## Verification

The required focused command was run from `apple/macos` with `LINGXI_T7_DICT=/Volumes/TBU/Workspace/Lingxi/core/data/out/seed.lx`:

```sh
swift test --filter TrackBTests.StatisticsIntegrationTests
```

Result: **12 tests, 0 failures**. The tests use a real `RustHostBridge` and tracking fake backend with InputController and fake client/panel fixtures.

The shell syntax checks and CEFR resource checks passed. The resource contains 8,845 A1–C2 entries and its NOTICE records CEFR-J Wordlist 1.5 and Octanove C1/C2 1.0 attribution and licensing. Bundle verification retains seed resources, English-word hashing, CEFR files, and attribution checks.

The release shell gate retains the pre-existing dual-wrap/guard fixture limitation (15 tests, 8 failures, 1 error in the earlier run); it is not claimed green.

## Covered seams

- Direct generated text uses the production default and records kind `1` (Direct).
- The candidate commit seam records kind `0` (Candidate).
- Privacy-disabled insertion remains intact and the controller makes no attempted statistics commit call.
- Same-day date updates are cached; midnight causes one new update.
- English exposure helper calls forward generation and word, with bounded generation/word deduplication.
- `StatisticsExposureTracker` rejects failed presentations and deduplicates successful tracker calls.
- CEFR resource and bundle validation reject missing or malformed data.

## Explicit residuals

The exposure tests call `recordVisibleEnglishCandidates` and the tracker directly. They do not call `panel.show`, `displayCandidates`, `applyNavigation`, `runNavigation`, or `rebindV2PanelFrame`, and there is no `notifyPublicationSuccess` method. Actual panel-publication and navigation-triggered exposure are therefore code-reviewed but not covered by these unit tests.

The candidate test calls the typed commit helper with `.candidate`; it does not exercise `selectEnglishCandidate` itself. The full physical IMK event → frame → commit → display path is also not exercised by `swift test` and remains an environment-limited integration residual.

These limits are documented rather than represented as publication or full-IMK coverage. The final independent review found the production statistics fixes correct; final integrated verification belongs to Task 6.
