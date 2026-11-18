# Task 7 Report: Apple Hosts and Simulator Provisioning

- Baseline: Task 6 accepted at `e943572811f8d90ebd8aedf14683f1fc96bf437f`.
- Commit: `66b91f8347c16469f636c3453dfc3ef43687cbbd` (`feat(apple): adopt versioned dictionary distribution`).
- Scope: iOS shared resource resolution and Rust bridge, iOS settings/callers, macOS host configuration and dictionary library selection, shared/macOS/iOS bridge tests, simulator dictionary provisioning.

## Implemented behavior

- Apple hosts resolve stable resource IDs from the installed distribution and pass the distribution root, selected imported records, all `.lx` extension paths, and explicit English/Emoji sidecar paths to the versioned FFI.
- Official, migrated legacy, and explicitly selected imported resources follow the approved precedence. Flat imported `.lx` compatibility remains available.
- Import-only creation passes the selected readable base payload as the legacy `config.dict_path`, as required because the FFI constructs the legacy host before adopting the distribution.
- Same-kind extensions are retained as a collection. Auxiliary and levels remain platform-owned with explicit paths. Host code does not infer auxiliary files beside the base or select only the first same-kind resource.
- Simulator provisioning writes the full release layout and receipts, then publishes `active.json` last.

## Verification

- iOS Swift tests: 297 passed.
- Native Rust FFI smoke tests: 13 passed.
- Shared tests: 43 passed.
- macOS host and test-target builds passed.
- Signed iOS simulator Release build, install, distribution provisioning, and app launch passed. Provisioned release `2026.11.17.1` activated with five payloads and verified receipts.
- Keyboard UI reload was not verified because an existing `KeyboardSpeechCoordinator` compile error blocks the simulator XCTest target.
- The macOS test runner remains blocked by existing FFI frame initializer errors, although host and test-target builds passed.

## Task 7 Review Fixes

- An unreadable official base or invalid official base receipt no longer masks a readable migrated or explicitly selected imported base. Import-only V1 inputs omit the rejected official manifest.
- iOS app and macOS host startup use the storage receipt backfill API with native format checks. Base is verified first; a failed optional extension is excluded without switching a verified official base to the legacy ABI. Only an absent receipt index permits the old explicit-path compatibility route.
- macOS flat base selection clears a stale registered selection. Unselected imports are not used as an implicit fallback. English refresh and Emoji Search resolve shared selected resource IDs, not manifest order.
- The explicit levels path reaches Rust statistics via an additive non-distribution setter. The versioned dictionary ABI, role IDs and layouts are unchanged.
- Identical simulator provisioning verifies the destination and performs no writes. Fresh provisioning publishes active state last; damaged active destinations are rejected rather than mutated.

## Review Fix Verification

- Shared Swift package: 45 tests passed, including readable fallback without a flat/bundled base, partial receipt verification, stale base rejection, backfill, and optional extension failure isolation.
- iOS Swift package: 297 tests passed. Native FFI smoke on macOS: 13 tests passed with the real Rust archive. The smoke installed an official release, started with one extension missing, then restored it and invoked `lx_host_reload_v1` on the same handle. It asserted `尊` and `赃` from separate extensions and selected `Hao` and `👌` sidecar candidates. A separate case asserted availability and exact CEFR totals for a renamed levels table without English.
- Rust: 11 versioned FFI, 18 layout, and 2 resource validation tests passed. The generated header diff only adds the statistics setter declaration.
- macOS: `BridgeTests` and `InputController` targets built. The directly invoked `BridgeTests.xctest` bundle passed 107 tests, including flat `HostConfig.dictPath`, cleared registered selection, and preferred English/Emoji Search resources placed second in the manifest. The package-wide runner still fails building unrelated `newFrameDecodeHeaderTests.swift` due to missing pinyin initializer arguments.
- Simulator provision unit test passed: interrupted fresh publication remains inactive, retry succeeds, and verified repeat makes no replacements and preserves all live receipt identities. Signed Release simulator build succeeded; installation and launch were verified on `43C8A42A-DDD3-43A0-8CB0-60128FF14800`, with two successive provisioning checks of `2026.11.17.1`.
- Keyboard UI reload was **not** exercised: the baseline XCTest target had a `KeyboardSpeechCoordinator` blocker, and the review-fix `build-for-testing` stops earlier in `LingxiKeyboardTests` dependency scanning (`Unable to resolve module dependency: 'LingxiIOSVoice'`). Native same-handle reload is separate evidence, not a UI test pass.

## Follow-up on `3e38209a`

- Receipt index entries now decode independently. A malformed optional official extension receipt is retained on disk, omitted from the host projection, logged, and reported by backfill; a healthy base receipt still enables the versioned ABI. An existing empty or invalid index cannot enable the legacy path. A malformed base receipt fails closed, and stale base validation remains in place.
- Manifest defaults are resolved by stable ID before testing payload readability. Missing preferred English or Emoji Search files are unavailable rather than replaced by another official ID or a macOS bundle path. The bundle path remains available when there is no usable official release.
- New shared test `malformedOptionalReceiptDoesNotRejectVerifiedBase` removes only the optional receipt's `file_identity` and verifies base selection, extension and receipt exclusion, versioned eligibility, and a backfill diagnostic. New shared test `onlyAbsentReceiptIndexAllowsLegacyOfficialBase` distinguishes an absent index from malformed base, empty, and invalid indexes. Existing `partialReceiptsDoNotDisableBaseVerification` still covers stale base rejection.
- Extended macOS test `testDownloadedResourcesResolveWithoutBundleAndPreserveSelections` verifies the preferred English and Emoji Search IDs while both files exist, deletes those files, confirms the decoys remain readable, and asserts all three relevant path lookups return nil. Both platform regressions reproduced the reported failures before the fix.
- Rechecked: shared SwiftPM 47 passed; iOS SwiftPM 297 passed; native iOS bridge smoke on macOS 13 passed using the generated dictionary fixtures and Rust archive; macOS `BridgeTests.xctest` 107 passed; distribution checks 15 passed, 1 skipped (PowerShell unavailable); simulator provisioning unit test passed with `TMPDIR=/private/tmp` (the mock otherwise compares a symlinked temp root against a resolved path).
- Limits: macOS SwiftPM's package-wide test build still fails in unrelated `newFrameDecodeHeaderTests.swift` with missing `pinyin_choices_ptr`, `pinyin_choices_count`, and `pinyin_choices_stride` initializer arguments. No new simulator UI reload or device run was performed; the native smoke is not UI evidence.

## Remaining P2 Fixes on `bfd4e7e9`

- macOS carries bundled-English permission separately from ABI choice. An official selection with a missing English payload cannot use the bundled table on the legacy ABI; genuine legacy callers keep the historical fallback. `testLegacyABIHonorsBundledEnglishFallbackPermission` checks that `lexicographic` is available from a fixture bundle for legacy callers, but not on creation or reload with fallback denied. The downloaded-resource test ties that permission to the official selection with a disabled extension and a missing preferred English payload.
- Opening Emoji Search or Symbols now refreshes or clears the index on the same handle. `testEmojiPanelReopenClearsDeletedResourceOnSameHandle` opens and searches, deletes the preferred payload, and reopens through both lookup-failure and read-failure paths; the unique prior result is unavailable.
- Receipt repair uses the existing release, path, length, and file identity binding for previously verified files, and publishes the index only when a receipt is added. `unchangedReceiptBackfillDoesNotReadVerifiedBaseOrRewriteIndex` verifies an unchanged second attempt does not read the base or replace the index, and that restoring the optional payload allows recovery. Missing or invalid optional payloads remain eligible for repair.
- Simulator regression uses a resolved fixture root. The interrupted-publication and no-write repeat provisioning regression now passes with symlinked `TMPDIR=/tmp`, retaining the receipt/payload identity assertions.

Verification for this follow-up:

- `cd apple/shared && swift test`: 48 tests passed. `cd apple/ios && swift test`: 297 tests passed.
- `cd apple/macos && swift build --target InputController`: passed. `swift build --product FrameGateTests` and `swift build --product BridgeTests` passed; direct `xcrun xctest .build/debug/FrameGateTests.xctest` and `xcrun xctest .build/debug/BridgeTests.xctest` passed 100 and 107 tests, respectively.
- The package-wide macOS `swift test` runner remains blocked by the baseline `newFrameDecodeHeaderTests.swift:42` and `:160` errors for missing `pinyin_choices_ptr`, `pinyin_choices_count`, and `pinyin_choices_stride`.
- `TMPDIR=/tmp python3 -m unittest discover -s apple/ios/Scripts -p test_copy_simulator_dictionaries.py -v`: passed (1 test).
- `cd apple/ios && xcodebuild -scheme LingxiIOS -configuration Release -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/lingxi-task7-ios-derived build`: succeeded. Keyboard UI reload remains **unverified**; this build and the same-handle macOS bridge test are not UI reload evidence.

## Six P2 closures (review of `8720eec0`)

- macOS: official V1 reload applies both creation-only candidate preferences by replacing the native handle when either flag changes. An authoritative official selection never fills missing Emoji annotations from the app bundle or a previous explicit override. Missing official levels explicitly clear Rust's table even when selection uses the legacy ABI. Legacy callers still get bundled Emoji and sibling levels.
- iOS: candidate preference intent survives missing English/Emoji files at creation. Same-handle reload of a fresh configuration restores the sidecars and reapplies the selected auxiliary table, including custom tables. A missing or rejected auxiliary table clears the old table rather than retaining annotations from a previous release. Official levels do not infer a sibling table.
- Simulator: a healthy old-format active installation adopts a receipt index from verified destination payload identities, with no manifest, payload, or active-record replacement. Publication is atomic and does not overwrite a conflicting index.
- No C ABI, C layout, or generated-header change. The macOS `.lx` test fixture is synthetic, generated from the inputs in `apple/ios/Scripts/prepare-ios-ffi-tests.sh`.

Verification for these six closures:

- `cd apple/shared && swift test`: 48 passed. `cd apple/ios && swift test`: 297 passed.
- From `apple/ios`, `LINGXI_IOS_TEST_DICTIONARY="$PWD/.build/ffi-fixtures/sample.lx" swift test --scratch-path /tmp/lingxi-task7-final-native -Xswiftc -DLINGXI_IOS_NATIVE_FFI_TESTS -Xlinker "$PWD/../../core/target/release/libffi.a" --filter RustFFISmokeTests`: 13 passed. This exercised absent/restored English and Emoji, official vs legacy sibling levels, and auxiliary annotations across two releases, disappearance, and custom selection.
- From `apple/macos`, `swift build --target InputController` passed. `swift build --product FrameGateTests` and `xcrun xctest .build/debug/FrameGateTests.xctest`: 102 passed, including both directions of each official candidate toggle and recognizable legacy bundled/explicit Emoji fallback rejected on official creation and reload. `swift build --product BridgeTests` and `xcrun xctest .build/debug/BridgeTests.xctest`: 107 passed. The full package runner remains limited by the baseline frame-header test compile errors documented above.
- `TMPDIR=/tmp python3 -m unittest discover -s apple/ios/Scripts -p test_copy_simulator_dictionaries.py -v`: 2 passed, including old-format adoption without payload replacement and rejection of damaged payloads or conflicting receipts.
- From the workspace root, `cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi --output /tmp/t7-six-lingxi_track_a.h` and `cmp core/crates/ffi/include/lingxi_track_a.h /tmp/t7-six-lingxi_track_a.h`: passed; bytes identical.
- From `apple/ios`, `xcodebuild -scheme LingxiIOS -configuration Release -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/lingxi-task7-ios-derived build` succeeded. `codesign --verify --deep --strict`, install on `43C8A42A-DDD3-43A0-8CB0-60128FF14800`, two provisioning runs from `/Volumes/TBU/Workspace/Lingxi/.build/simulator-dictionaries`, and `xcrun simctl launch 43C8A42A-DDD3-43A0-8CB0-60128FF14800 com.lingxi.app` passed. Destination `active.json` and manifest agreed on `2026.11.17.1` (5 resources). Interactive keyboard reload remains unverified; same-handle iOS behavior was tested through native FFI, not the keyboard UI.

## Final review fixes on `1faaabfc`

- The iOS app's update coordinator and macOS `InputController.initialHostConfig` run native-validated legacy migration before host resolution. The existing atomic importer publishes the copies and receipts; originals are untouched. Per-source completion markers let failed sources retry without reapplying completed selections. Official > migrated > explicitly selected user base precedence is unchanged.
- Normal macOS flat imports validate and register copied files and persist explicit selections. Native catalog IDs do not depend on the flat filename. The macOS auxiliary receipt backfill now uses the same audited metadata and native parser checks as installation.
- Owner regressions remove the original base/domain files before resolving and creating a native host. The macOS tests also cover normal base/extension import from an empty catalog through V1 creation and rejection of an auxiliary file with a matching manifest hash and malformed records.

### Verification

- `cd apple/shared && swift test`: 48 passed. `cd apple/ios && swift test`: 297 passed.
- From `apple/ios`, `LINGXI_IOS_TEST_DICTIONARY="$PWD/.build/ffi-fixtures/sample.lx" swift test --scratch-path /tmp/lingxi-task7-final-native -Xswiftc -DLINGXI_IOS_NATIVE_FFI_TESTS -Xlinker "$PWD/../../core/target/release/libffi.a" --filter RustFFISmokeTests`: 13 passed on macOS with the native Rust archive.
- From `apple/macos`, `swift build --target InputController` and `swift build --product` for `FrameGateTests`, `BridgeTests`, and `HostSupportTests` succeeded. `xcrun xctest .build/debug/FrameGateTests.xctest`: 105 passed. `xcrun xctest .build/debug/BridgeTests.xctest`: 107 passed. `xcrun xctest -XCTest HostSupportTests.DictionaryLibraryTests .build/debug/HostSupportTests.xctest`: 3 passed. The unfiltered `xcrun xctest .build/debug/HostSupportTests.xctest` had 12 assertions fail in the unrelated `LingxiConfigurationTests.testAllEightInputSchemesRoundTripAndPreserveOtherSettings`; package-wide `swift test` still cannot compile `Tests/FFIBridgeTests/newFrameDecodeHeaderTests.swift:42` and `:160` (missing `pinyin_choices_ptr`, `pinyin_choices_count`, `pinyin_choices_stride`).
- `TMPDIR=/tmp python3 -m unittest discover -s apple/ios/Scripts -p test_copy_simulator_dictionaries.py -v`: 2 passed. From `apple/ios`, `xcodebuild -scheme LingxiIOS -configuration Release -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/lingxi-task7-ios-derived build` succeeded. `codesign --verify --deep --strict`, `xcrun simctl install`, `python3 Scripts/copy-simulator-dictionaries.py --destination 43C8A42A-DDD3-43A0-8CB0-60128FF14800 --source /Volumes/TBU/Workspace/Lingxi/.build/simulator-dictionaries`, and `xcrun simctl launch 43C8A42A-DDD3-43A0-8CB0-60128FF14800 com.lingxi.app` passed. App Group `active.json` and its manifest agreed on `2026.11.17.1` with 5 resources.
- From `apple/ios`, `xcodebuild -scheme LingxiIOS -configuration Release ENABLE_TESTABILITY=YES -sdk iphonesimulator -destination 'platform=iOS Simulator,id=43C8A42A-DDD3-43A0-8CB0-60128FF14800' -derivedDataPath /tmp/lingxi-task7-ios-derived -only-testing:LingxiIOSAppTests/SettingsTests/dictionaryUpdateOwnerMigratesLegacyBundle test` was blocked by the existing `KeyboardSpeechCoordinator` missing-type build error. The new iOS owner XCTest, interactive keyboard reload, and physical devices were not verified. Simulator provisioning and native smoke do not constitute UI evidence.

## Five review fixes on `faef794b`

- Bind imported bases to their registered receipt path, byte length, and file identity before ranking. The native iOS regression leaves a readable but stale migrated base beside the selected user base, removes the original flat fallback, and confirms Rust opens the selected user path via V1. No keyboard-path payload hashing was added.
- Treat optional import and selection metadata independently. The shared regression corrupts each file separately and also substitutes a directory for each file; the verified official base and official extension remain available through V1.
- At macOS startup, register both the flat and bundled legacy domains, but retain the historical bundled-first enablement and disabled preference. The native regression uses distinct valid files and verifies enabled and disabled startup before and after removing both original domains and the old base.
- Backfill copied macOS library files in place, remap old filename selection to registered IDs, and mark the backfill complete after persisting the remap. The startup regression checks the old copy-only marker, stable file identity, selected base and enabled extension in V1, and idempotence. A separate regression verifies that rejected files and their filename selections remain on the legacy path.
- Check selected official sidecar receipt bindings before exposing English, Emoji, Emoji Search, levels, auxiliary tables, or their macOS auxiliary descriptors. Same-byte replacements are omitted with receipts and still supported without a receipt index.

### Verification

- `cd apple/shared && swift test`: 50 passed. `cd apple/ios && swift test`: 297 passed.
- From `apple/ios`, `LINGXI_IOS_TEST_DICTIONARY="$PWD/.build/ffi-fixtures/sample.lx" swift test --scratch-path /tmp/lingxi-task7-final-native -Xswiftc -DLINGXI_IOS_NATIVE_FFI_TESTS -Xlinker "$PWD/../../core/target/release/libffi.a" --filter RustFFISmokeTests`: 13 passed on macOS using the existing native archive.
- From `apple/macos`, `swift build --target InputController` and `swift build --product` for `FrameGateTests`, `BridgeTests`, and `HostSupportTests` passed. `xcrun xctest .build/debug/FrameGateTests.xctest`: 106 XCTest cases and 3 Swift Testing cases passed. `xcrun xctest .build/debug/BridgeTests.xctest`: 108 passed. `xcrun xctest -XCTest HostSupportTests.DictionaryLibraryTests .build/debug/HostSupportTests.xctest`: 3 passed. Full macOS and unfiltered HostSupport suites were not rerun; their baseline failures are recorded above.
- `TMPDIR=/tmp python3 -m unittest discover -s apple/ios/Scripts -p test_copy_simulator_dictionaries.py -v`: 2 passed. From `apple/ios`, `xcodebuild -scheme LingxiIOS -configuration Release -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/lingxi-task7-ios-derived build` succeeded. `codesign --verify --deep --strict` and `xcrun simctl install` passed for the Release app on `43C8A42A-DDD3-43A0-8CB0-60128FF14800`. Provisioning via `python3 apple/ios/Scripts/copy-simulator-dictionaries.py --destination 43C8A42A-DDD3-43A0-8CB0-60128FF14800 --source /Volumes/TBU/Workspace/Lingxi/.build/simulator-dictionaries` passed, followed by `xcrun simctl launch 43C8A42A-DDD3-43A0-8CB0-60128FF14800 com.lingxi.app`. App Group `active.json` and its manifest agreed on `2026.11.17.1` with 5 resources.
- Interactive keyboard reload and physical devices were not verified. The iOS owner XCTest blocked in the prior round was not rerun. The ABI and Swift/Rust layouts are unchanged.

## Two review fixes on `052ba3ee`

- Shared host selection now collapses identical enabled optional records before marshaling. An ambiguous ID is omitted, logged, and exposed via `conflictingImportIDs`. The macOS library honors those IDs so legacy path reconciliation does not reintroduce an ambiguous registration or drop a healthy official host out of V1. The native macOS owner regression covers identical records and conflicting provenance in both orders, checks diagnostics and a base candidate, and verifies that startup leaves `imports.json` untouched.
- The iOS bridge and its linked macOS source marshal a base as Base (0), a migrated historical extension as Domain (1), and a user extension as User (2). Official extensions still use manifest roles and are decoded as Domain by Rust. Both Swift test targets check raw kinds; the native iOS smoke verifies distinct candidates from the Domain and User fixtures. Neither Rust's malformed-caller rejection nor any C ABI layout changed.

### Verification

- Shared `swift test`: 50 passed. iOS `swift test`: 297 passed; native `RustFFISmokeTests` using the fixture/archive command above: 14 passed.
- macOS `InputController` built. Direct runs passed: `FrameGateTests` (107 XCTest and 3 Swift Testing), `BridgeTests` (108), and `HostSupportTests.DictionaryLibraryTests` (3). The package-wide macOS baseline compile failures documented above were not rerun.
- Guarded Rust `cargo test -p ffi --test versioned --test layout`: 11 + 18 passed. Regenerated `lingxi_track_a.h` matched byte-for-byte. `git diff --check` passed, and the pre-existing Task 6 report and core FFI hunks retained their baseline checksum.
- The iOS Release simulator build succeeded using the `xcodebuild` command above. No simulator keyboard interaction or physical device verification was performed in this round.

## macOS native filename fix on `a3dbff49`

- New library imports use `<import-id>.lx` for the payload and store the original filename separately for display. Unsafe flat files from older libraries register an ASCII hard link in the same flat directory; their source filenames and paths are retained. Safe historical filenames still register in place.
- Previously registered unsafe paths are repaired even when the old registration marker already exists. The alias receives a receipt for its actual path after the old SHA-256, size, and file identity match; IDs and selection stay unchanged. Occupied alias names get deterministic numeric suffixes. Legacy source files remain available and are not listed a second time.
- Real macOS V1 tests cover Unicode, spaces, and an over-128-byte basename for both new base and extension imports. They also cover historical filename selections and preexisting registered IDs, alias collision handling, receipt identity, and repeat startup. Each configuration produces the base candidate `好` and the independent extension candidate `郝`.

### Verification

- Shared `swift test`: 50 passed. iOS `swift test`: 297 passed. iOS native `RustFFISmokeTests` with the retained fixture and native archive: 14 passed.
- macOS built `FrameGateTests`, `BridgeTests`, and `HostSupportTests`. Direct test runs passed: `FrameGateTests` 109 XCTest and 3 Swift Testing cases, `BridgeTests` 108 cases, and `HostSupportTests.DictionaryLibraryTests` 3 cases.
- `git diff --check` passed. Regenerating `lingxi_track_a.h` and comparing bytes passed. No official resources, Rust implementation, or ABI layouts changed. The protected unstaged core FFI diff retained its baseline SHA-256. Full macOS package tests, interactive keyboard reload, and physical devices were not exercised in this fix.

## macOS Preferences and export fixes on `c2af767a`

- The Preferences base popup creates one AppKit item per dictionary ID, adds numeric labels only to duplicate display titles, and restores the active item by its represented ID. Source names and IDs are unchanged. The regression imports two same-named bases from separate folders and verifies both can be chosen, persisted, and restored independently.
- Extension export uses the recorded source basename and its original extension, falling back to the payload basename for items without source metadata. Collisions are numbered without removing existing files. The round-trip regression exports two same-named extensions twice, checks that the original exports were not altered, reimports both, and verifies the two independent candidates in a V1 native host.
- Focused macOS product builds and direct XCTest runs passed: `FrameGateTests` (111 XCTest and 3 Swift Testing cases), `BridgeTests` (108), and `HostSupportTests.DictionaryLibraryTests` (3). Shared `swift test` (50) and guarded Rust FFI versioned/layout tests (11 and 18) passed. The full macOS package suite, interactive input-method reload, and physical devices were not exercised in this fix.

## Maximum-length extension export on `48f2e4f0`

- The first export still uses the original filename. On collision, the exporter reserves room for the numeric suffix and the original extension, then trims only the stem at character boundaries to keep the filename within 255 bytes, including in the macOS filesystem representation. Existing files are not overwritten.
- The regression reproduces the old filename-too-long error with a 252-byte ASCII stem plus `.LX`. It now verifies that the original 255-byte name and payload are unchanged and that the second export has the expected bounded name and readable payload. Additional cases cover multibyte stems and macOS decomposition of composed characters.
- Built `FrameGateTests` and `HostSupportTests` on macOS. Direct `FrameGateTests.xctest` passed 112 XCTest and 3 Swift Testing cases, including both export tests; direct `HostSupportTests.xctest` filtered to `DictionaryLibraryTests` passed all 3 cases. The package-wide macOS suite and device tests were not rerun.

## Retry incomplete macOS legacy imports on `0d6088dd`

- The library saves successful registrations and selection remaps, but writes the global completion marker only when no eligible import is pending. Registration errors and unmatched receipts remain retryable; they do not clear the existing filename selection or delete its payload. The receipt check and stored source path let the next startup reuse completed registrations without duplicating them, and only remaining filename selections are remapped.
- The two-startup native regression reproduced the premature marker and missing base registration before the fix. It now verifies that an injected base read error leaves the filename-selected payload readable on the legacy path, while a successful extension registration is retained. The next startup registers the base under a stable ID, enables V1 and returns a native candidate, without duplicating or re-enabling the completed extension after the user disables it.
- Focused macOS builds and direct suites passed: `FrameGateTests` (113 XCTest and 3 Swift Testing cases), `BridgeTests` (108), and `HostSupportTests.DictionaryLibraryTests` (3). Shared `swift test` passed 50; guarded Rust FFI `layout` and `versioned` passed 18 and 11. The full macOS package suite and simulator/device validation were not rerun for this fix.
- Eligible files with persistent errors may be retried on each startup; the existing validator does not distinguish permanent errors from transient ones. Existing completion markers are still honored.

## iOS legacy validation and selection fixes on `e6f41d11`

- The standalone legacy validator now passes `LX_MAX_CANDIDATES_LIMIT`, matching the engine while retaining `lx_host_create`, no learning store, and the existing format and entry-count checks. The direct native smoke rejected `sample.lx` on the old configuration and now accepts `sample.lx`, `zun.lx`, and `zang.lx` with 54, 1, and 1 entries respectively.
- The iOS app owner enables only the migrated extension whose receipt SHA-256 matches the source it just imported. Earlier selections, base precedence, and the old fallback are unchanged. The hosted regression migrates a keyboard domain, disables it, and migrates a distinct app domain on the next startup. A separate macOS-native probe compiling the actual iOS coordinator reproduced two records/two enabled before the fix and verified two records/one enabled (only the second domain) after it.
- iOS SwiftPM: 297 passed. Shared SwiftPM: 50 passed. Native iOS `RustFFISmokeTests` using the fixture/archive command above: 15 passed. Guarded Rust FFI `layout` and `versioned`: 18 and 11 passed; regenerated `lingxi_track_a.h` matched the checked-in header.
- The Release simulator build succeeded. The hosted simulator XCTest was blocked by the existing `KeyboardSpeechCoordinator` missing-type errors in `LingxiKeyboardViewController.swift`. The native probe is not simulator UI or physical device evidence.

## Preserve selection for duplicate iOS migration sources (review of `6ca2be68`)

- The iOS coordinator defaults a verified migrated domain to enabled only when its stable ID was not registered before that import. A verified duplicate completes its own source marker without rewriting selection. Receipt, importer API, and ABI semantics are unchanged.
- The owner regression covers identical and distinct second-bundle payloads for both legacy base filenames. A macOS-native probe compiling the production iOS coordinator reproduced one domain record and one enabled ID for the duplicate before the fix. After the fix it verified one domain record and zero enabled IDs for the duplicate, and two records with only the new ID enabled for the distinct source. Both second sources published their completion marker.
- iOS SwiftPM: 297 passed. Shared SwiftPM: 50 passed. Native iOS `RustFFISmokeTests`: 15 passed. Guarded Rust FFI `layout` and `versioned`: 18 and 11 passed. The Release simulator build passed.
- The hosted simulator owner test remains blocked by the existing `KeyboardSpeechCoordinator` missing-type errors in `LingxiKeyboardViewController.swift:35` and `:218`. Interactive keyboard reload and physical devices were not exercised.

## Recover interrupted iOS legacy domain enablement (review of `8f85742f`)

- The iOS owner records source- and digest-bound pending intent before publishing a new migrated domain registration. A verified duplicate does not create intent or alter selection. A retry verifies the current source's registration and enables only its pending ID, then publishes the completion marker. The existing atomic selection write also records that the default was applied, so retrying a failed marker write cannot undo a subsequent opt-out. Existing selection files remain readable.
- The hosted owner regression covers identical, distinct, and failed-selection cases for both historical base names. It makes `selection.json` immutable for one launch, confirms registration without selection or completion, restores write access, then verifies only the new ID is enabled and the marker exists. A macOS-native probe compiling the production coordinator reproduced two records, zero enabled IDs, and premature completion at `8f85742f`; all six cases passed with the fix. A shared test verifies selection replacement preserves an opt-out across completion retry.
- iOS SwiftPM: 297 passed. Shared SwiftPM: 51 passed. Native iOS `RustFFISmokeTests`: 15 passed. Guarded Rust FFI `layout` and `versioned`: 18 and 11 passed. The Release simulator build passed. Hosted simulator XCTest remains blocked by the existing missing `KeyboardSpeechCoordinator` in `LingxiKeyboardViewController.swift:35` and `:218`; the native probe is not simulator UI or physical-device evidence.
- Pre-existing registrations with no pending intent are still treated as duplicates: an interrupted migration from before this fix cannot be distinguished from a deliberately disabled duplicate.

## Protected and deferred work

- Task 8 was not started.
- Pre-existing unstaged formatting hunks in `core/crates/ffi/src/host.rs` and `core/crates/ffi/src/lib.rs` remain untouched.
- Untracked approved plan/spec remain untouched.
