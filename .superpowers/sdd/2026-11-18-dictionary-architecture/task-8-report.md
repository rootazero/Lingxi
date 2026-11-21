# Task 8: Final verification and SDD closeout

- Actual base: `7e3bcfe64ee58f50b1ad9a6fc1dcf72569254539`.
- Tasks 1–7: accepted history through `dbd85a12a6a7e8073c50feface5d7093fa35f7f5`. See [Task 7 evidence](task-7-report.md). The final commit appends the approved plan/spec and this report without rewriting that history.
- Task 8 changed only rustfmt-required formatting of Task 6's added FFI lines. No single-domain wiring was confirmed dead: `Base::open_with_domain`, iOS legacy explicit paths, macOS `HostConfig.defaultDomain`, and existing C entry points still serve compatibility callers or pre-migration fallback. Levels and auxiliary tables remain platform-owned.

## Checks

| Check | Outcome |
| --- | --- |
| `cd core && make check-policy` | Exit 0: `check-policy: OK (10 checks, 5 dictionaries + 2 assets)` |
| `cd core && make check-nesting` | Initially exit 2: four missing `.lx` files and missing `data/generated/vocab-base.tsv`. Empty comparisons gave `category 独有词: 0`. Guarded rerun using symlinks to existing assets from the main worktree (read only): exit 0, zero misses for all four subset checks and 15,894 category-only words. Generated comparison lists stayed here; no corpus was rebuilt. |
| `cd core/tools/corpus && uv run pytest -q` | Exit 0; 136 passed |
| `python3 -m unittest distribution.test_release distribution.test_packaging` | Exit 0; 15 passed, 1 skipped (PowerShell unavailable) |
| Guarded `cargo test -j 2 -p dict -p engine -p ffi` | Exit 0; 1,247 passed, 8 ignored. Reran after formatting. |
| Guarded `cargo test -j 2 --workspace` | Exit 101: `core/crates/cli/src/commands/bench_learning.rs:250`: `error[E0004]: non-exhaustive patterns: &&InputScheme::NineKey not covered`. Both the match and the variant pre-exist at the base. |
| Guarded `cargo test -j 2 --workspace --exclude cli` | Exit 0; 2,383 passed, 11 ignored. Reran after formatting. |
| Guarded `cargo fmt --all --check` | Initially exit 1 on Task 6 import/export formatting and a blank line. Exit 0 in the working tree after formatting; the three unrelated baseline formatting hunks remain unstaged. |
| Guarded `cargo clippy -j 2 --workspace --all-targets --all-features -- -D warnings` | Exit 101 on the baseline CLI error. With `--exclude cli`: exit 101 at unchanged `core/crates/ffi/tests/host.rs:1444` (`clippy::single_element_loop`). Guarded `cargo clippy -j 2 --workspace --exclude cli --lib --all-features -- -D warnings`: exit 0. |
| Guarded CLI query smoke | `query hcde --scheme xiaohe --dict assets/sample/sample.tsv` and `query nihao --dict data/out/base.lx` both hit the same baseline CLI compile error. Guarded `cargo run -j 2 --release -q -p dict --example dump_words -- data/out/domain.lx` and the four nesting asset reads passed. |
| `swift test --jobs 2` in `apple/ios` and `apple/shared` | Exit 0; 297 and 51 passed respectively |
| Native iOS `RustFFISmokeTests` on macOS | 15 passed, including same-handle reload with multiple extensions and selected sidecar transitions. Used the generated fixture and `libffi.a` per Task 7's report. Guarded release archive build also passed. |
| `TMPDIR=/tmp python3 -m unittest discover -s apple/ios/Scripts -p test_copy_simulator_dictionaries.py -v` | Exit 0; 2 passed |
| iOS simulator Release `xcodebuild -jobs 2 -scheme LingxiIOS -configuration Release -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/lingxi-task7-ios-derived build` | `BUILD SUCCEEDED`; strict deep codesign verification, install, two provisioning runs, and app launch passed on `43C8A42A-DDD3-43A0-8CB0-60128FF14800`. App Group `dict/active.json` and `dict/releases/2026.11.17.1/manifest.json` agreed on release `2026.11.17.1`, with five resources. |
| iOS hosted XCTest `LingxiIOSAppTests/SettingsTests/dictionaryUpdateOwnerMigratesLegacyBundle` | `TEST FAILED` during dependency scanning: `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift:5:8`: `Unable to resolve module dependency: 'LingxiIOSVoice'` in `LingxiKeyboardTests`, previously observed in Task 7. |
| macOS `swift build --jobs 2 --target InputController`; `swift build --jobs 2 --product` for `FrameGateTests`, `BridgeTests`, `HostSupportTests` | All passed. Direct `xcrun xctest`: `FrameGateTests` 113 XCTest + 3 Swift Testing passed; `BridgeTests` 108 passed; `HostSupportTests.DictionaryLibraryTests` 3 passed. |
| macOS `swift test --jobs 2` | Baseline build failure: `apple/macos/Tests/FFIBridgeTests/newFrameDecodeHeaderTests.swift:42` and `:160`, missing `pinyin_choices_ptr`, `pinyin_choices_count`, and `pinyin_choices_stride` initializer arguments. |

No memory guard refusals. Interactive keyboard reload and physical devices were not tested; simulator app launch and native same-handle reload are separate evidence. No performance percentiles were measured.

## Audit and remaining local changes

- Reviewed the aggregate diff against the actual base, including release schema, local selection, both ABI paths, and the generated header. Release schema remains v1 and existing selection files decode. Track A declarations are additive (V1 types, create/reload, explicit statistics levels setter), with unchanged legacy layouts. File-based legacy creation and V1 distribution return the active base file in `dict_path`; old flat-catalog reload keeps its existing root-path contract. Guarded cbindgen output was byte-identical to the checked-in header and Clang accepted it in C mode with warnings as errors.
- `category.lx` is registered with `delivery = "artifact"`, has no release/runtime mapping, and was read only for nesting evidence. No corpus or dictionary output is staged.
- `git diff --check` passed for the aggregate, staged, and unstaged diffs. No conflict markers or real credentials matched; the two credential-pattern hits were literal `dummy-not-secret` test fixtures.
- The three protected local hunks in `core/crates/ffi/src/host.rs` and `core/crates/ffi/src/lib.rs` match `task-6-protected-ffi.patch` exactly after stripping Git blob IDs and hunk offsets, which changed as accepted commits moved the surrounding code. They remain unstaged. The pre-existing edit to `task-6-report.md` is untouched and unstaged. Approved plan/spec were included unchanged. Ignored SDD artifacts and verification/build outputs were excluded.

## Final review fix round after `18a9f19f`

- Rollback verifies and receipt-binds the previous release before saving `active.json`. A two-pre-upgrade-release test backfills the current release, rejects rollback on failed validation without changing the active base, then rolls back and resolves the previous base through the versioned path.
- Install and activation each run whole-release native validation once. The HTTP installation test counts both checkpoints.
- Native V1 preserves original resource IDs in receipt matching, selection and provenance; already valid flat lexicon IDs stay unchanged. Other valid release IDs are encoded in a separate internal namespace. The V1 test uses `Base` and `base` together and checks that the healthy extension still contributes candidates when `Missing` is skipped.
- Skipped extensions retain ID and reason in Swift resource logs or the native FFI diagnostic stream. The guarded FFI run emitted `Skipping dictionary extension Missing: invalid lexicon snapshot: receipt mismatch for \`Missing\`: missing receipt`.
- Local import records persist supplied license and attribution, preserve them when rebinding, and decode older records as `unknown`. The frozen V1 input does not carry legal declarations; its native import projection reports `unknown` rather than treating validation as a license.
- Retrying an interrupted legacy registration verifies and registers the existing target without leaving a second payload in staging. The regression exercises successful retry after the first attempt placed the target but failed registration.

| Gate | This round |
| --- | --- |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p dict -p engine -p ffi` | Exit 0; 1,248 passed, 8 ignored |
| Guarded `cargo fmt --all --check` and `cargo clippy -j 2 -p dict -p engine -p ffi --lib -- -D warnings` | Exit 0 in the working tree, including the protected local formatting |
| `swift test --jobs 2` in `apple/shared` and `apple/ios` | Exit 0; shared 54 (35 dictionary distribution/storage), iOS 297 |
| `swift build --jobs 2 --target InputController` in `apple/macos` | Exit 0 |
| `python3 -m unittest distribution.test_release distribution.test_packaging` | Exit 0; 15 passed, 1 skipped (PowerShell unavailable) |
| `TMPDIR=/tmp python3 -m unittest discover -s apple/ios/Scripts -p test_copy_simulator_dictionaries.py` | Exit 0; 2 passed |

Full Rust workspace test/CLI and all-target Clippy, hosted iOS XCTest, and full macOS `swift test` were not rerun; the previous blockers above remain open. Interactive keyboard reload, physical devices, and performance percentiles remain unverified. No final whole-branch review was run.

Compared the before/after `18a9f19f` snapshots for `core/crates/ffi/src/host.rs` and `core/crates/ffi/src/lib.rs` against the saved protected patch (blob `287620166ce572054d4a4e86dcca6b5517b66303`). The Task 6 cleanup in that commit is disjoint from the three saved hunks, so no corrective inverse was needed. The saved patch applies in reverse in the working tree and forward against the index; the normalized unstaged FFI diff exactly matches it.

## Final-review fix loop after the preceding round

- Swift receipt publication now carries forward and verifies the pre-receipt active release before adding candidate or rollback receipts. Candidate activation failure after receipt publication leaves the prior active release and base usable; the regression covers a failed active-state write and does not backfill receipts first.
- Official V1 snapshot validation accepts publisher-valid license metadata longer than the flat manifest limit while `LexiconManifest::validate()` remains strict for flat/user inputs. The original license is retained in the official manifest and `OfficialProvenance`; the 257-byte regression passes.
- Invalid external release IDs are mapped to bounded parser-valid generated IDs in a reserved namespace, skipping literal IDs and prior generated IDs. Original IDs remain in provenance. The regression covers `Base`, `base`, and literal `release-0`, checks parseability and the 64-byte bound, and confirms provenance identity.
- Explicit engine extension open failures now return diagnostics containing extension identity and the underlying cause while healthy base/extensions remain loaded. Existing reload APIs delegate to the diagnostics path and preserve the existing stderr diagnostic behavior.

| Gate | This fix loop |
| --- | --- |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p dict --test distribution_catalog` | Exit 0; 16 passed |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p engine --test catalog_adoption` | Exit 0; 11 passed |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p dict -p engine -p ffi` | Exit 0; 1,248 passed, 8 ignored |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo fmt --all --check` | Exit 0 |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo clippy -j 2 -p dict -p engine -p ffi --lib -- -D warnings` | Exit 0 |
| `cd apple/shared && swift test --jobs 2 --filter DictionaryServiceTests` | Exit 0; 8 passed |
| `cd apple/shared && swift test --jobs 2` | Exit 0; 54 tests passed across 5 suites |
| `git diff --check` | Exit 0 |

The full workspace CLI compile failure, all-target workspace Clippy baseline failure, hosted iOS XCTest dependency failure, and full macOS Swift baseline failure documented above were not changed or rerun in this fix loop. Interactive keyboard reload, physical devices, and performance percentiles remain unverified. No push, reset, stash, or protected-file staging was performed.

## Review of `faf7296e`: five fixes and interrupted-write evidence

1. Finalization uses the same per-resource binding as backfill for the current release. It retains verified receipt objects, checks their file identities, and calls the platform native parser for missing receipts. A missing extension file, malformed receipt, or native validation rejection logs `official-domain` and the cause without blocking the healthy target. The regression checks all three cases, including retention of an unknown field in the base receipt and non-replacement of the malformed extension receipt. The target still requires whole-release validation.
2. Official lexicons use a strict internal flat manifest with an explicit payload path. The original ID, filename, release/version, revisions, URL, license text and license dependencies remain available in official provenance. Ordinary bundled and user flat manifests retain the same limits. The publisher's `distribution.release.validate_manifest` accepted the full synthetic-v1 fixture with a 143-byte filename, 1,044-byte HTTPS URL, 270-byte multiline license containing DEL, and 81-byte version. The Rust fixture-derived test opens a real LX and compares the original values; a flat bundled entry with a 257-byte license still fails.
3. Alias allocation reserves selected imported IDs and official literals, including an official ID equal to an imported ID. Mixed official/import snapshots preserve distinct, parseable IDs and original provenance.
4. A post-snapshot engine-open failure reports `Broken: failed to open extension payload: file too small: 3 bytes`, not a generated alias. The healthy base and domain still load.
5. Resource IDs must match the publisher's `[A-Za-z0-9][A-Za-z0-9._-]*` before alias allocation. Invalid raw IDs (including `bad/id`) are rejected.

`zeroReceiptCandidateAndRollbackSurviveStateWriteFailures` starts each failure path with zero receipts and makes only `active.json` immutable. Candidate finalization and actual service rollback both publish six target receipts before their state writes fail; the old base still resolves through the versioned ABI. Rollback succeeds after removing immutability. Validators are injected spies in the service regressions; both app builds below compile the production native validators.

| Gate (all exit 0) | Result |
| --- | --- |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p dict --test distribution_catalog` | 18 passed |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p engine --test catalog_adoption` | 12 passed |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p dict -p engine -p ffi` | 1,254 passed, 0 failed, 8 ignored |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo fmt --all --check` and guarded `cargo clippy -j 2 -p dict -p engine -p ffi --lib -- -D warnings` | Both passed |
| `cd apple/shared && swift test --jobs 2 --filter DictionaryServiceTests` and full `swift test --jobs 2` | 9 focused; 55 total |
| `cd apple/ios && swift test --jobs 2` | 297 passed |
| `cd apple/macos && swift build --jobs 2 --target InputController` | Build passed with existing concurrency warnings |
| `cd apple/ios && xcodebuild -jobs 2 -scheme LingxiIOS -configuration Release -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/lingxi-task7-ios-derived build` | `BUILD SUCCEEDED` |
| `git diff --check`; protected patch `git apply --reverse --check` (worktree), `git apply --cached --check` (index), normalized diff comparison | All passed; saved patch blob `287620166ce572054d4a4e86dcca6b5517b66303`. Task 6 report remains unstaged (worktree blob `b828dc9e5d0d3708e925527877dede90031171d0`). |

Confirmed scope limitation: the publisher accepts any safe filename, but the existing Rust and Swift hosts require `.lx` for official base and extension payloads. Publishing a non-`.lx` base prevents official base adoption; a non-`.lx` extension is omitted. This round did not change payload recognition. The previously documented full-workspace Rust CLI/Clippy, hosted iOS XCTest, and full macOS Swift blockers were not rerun; no device, interactive keyboard, or performance claim is made. No push, reset, or stash.

## Review of `df21b260`: published lexicons with non-`.lx` names

The prior filename limitation is fixed without changing the publisher or schema. Swift projects official lexicons by validated manifest kind and receipt (or the existing pre-receipt path). The Rust adapter still checks confinement, receipt identity, length and native LX parsing. The engine opens official snapshot entries as LX regardless of basename; imports and sidecars keep their previous rules. The legacy path-only base loader recognizes an LX header under a `.tsv` name and still parses actual TSV text.

The publisher built and verified `base.bin` and `extension.bin` containing the checked-in `candidate-reload.lx` bytes. Swift selected both before and after receipt issuance; after the extension was overwritten, it retained the verified base and omitted the extension. Swift tests use a validator callback comparing the fixture bytes, not a linked FFI validator. Native tests build real LX containers, reject malformed bytes even with matching receipt metadata, and retain a healthy base and domain with an original-ID diagnostic when a second domain is damaged after snapshot creation.

| Gate (all exit 0) | Result |
| --- | --- |
| `python3 -m unittest distribution.test_release distribution.test_packaging` | 17 run: 16 passed, 1 PowerShell test skipped |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p dict --test distribution_catalog -p engine --test catalog_adoption` | 19 adapter and 12 engine adoption tests passed |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p dict -p engine -p ffi` | 1,255 passed, 0 failed, 8 ignored |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo fmt --all --check` and guarded `cargo clippy -j 2 -p dict -p engine -p ffi --lib -- -D warnings` | Both passed |
| `cd apple/shared && swift test --jobs 2` | 56 passed (10 + 37 + 9) |
| `cd apple/ios && swift test --jobs 2 --filter DownloadedDictionaryTests` | 5 passed |
| `git diff --check`; saved FFI patch reverse worktree / forward index checks and normalized comparison | Passed; FFI patch blob `287620166ce572054d4a4e86dcca6b5517b66303` and unstaged Task 6 report blob `b828dc9e5d0d3708e925527877dede90031171d0` unchanged |

No full-workspace, device, hosted XCTest, interactive keyboard, or performance rerun in this fix. No protected files staged; no push, reset, or stash.

## Review of `b8695878`: official resources before receipts

Both Apple host bridges now use the Rust LX parser on the selected official base and on each selected official extension before invoking the explicit-path ABI. The macOS path-only configuration retains the manifest resource IDs, including when the library selection cannot use V1. A rejected base prevents creation; a rejected optional extension logs its ID and parser status and does not remove other extensions. Legacy path callers without official metadata still use the original TSV/LX dispatch. No receipt is written by host creation.

The new linked iOS regression failed on the previous code with dictionary-stage status 8. With the fix, an LX named `base.tsv` opens with 54 entries and the host returns `赃` from the healthy sibling after the other extension is corrupted. The log names `official-domain` and status 1. After replacing only the base with plain TSV, official creation fails, but the same bytes at the same path open as one entry through the legacy entrypoint. A separate linked macOS regression exercises `HostConfig.installedBundle` and `RustFFIBackend` directly.

| Gate | Result |
| --- | --- |
| In `core`: `../apple/Scripts/cargo-guarded.sh cargo build --release -j 2 -p ffi` | Passed; current native archive used in linked tests |
| In `core`: `../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p dict --test distribution_catalog -p engine --test catalog_adoption -p ffi --test versioned` | 19 + 12 + 12 passed |
| In `apple/ios`: `LINGXI_IOS_TEST_DICTIONARY="$PWD/.build/ffi-fixtures/sample.lx" swift test --jobs 2 --scratch-path /tmp/lingxi-task7-final-native -Xswiftc -DLINGXI_IOS_NATIVE_FFI_TESTS -Xlinker "$PWD/../../core/target/release/libffi.a" --filter RustFFISmokeTests` | 16 passed |
| In `apple/ios`: `swift test --jobs 2 --filter DownloadedDictionaryTests` | 5 passed, no native archive needed |
| In `apple/macos`: `swift build --jobs 2 --product <suite>` then `xcrun xctest .build/debug/<suite>.xctest` | `FrameGateTests`: 114 XCTest + 3 Swift Testing; `BridgeTests`: 108 XCTest; all passed |

`swift test --jobs 2 --filter 'UtilitiesBridgeTests|DownloadedDictionaryTests'` in `apple/macos` still hits the unrelated baseline `newFrameDecodeHeaderTests.swift:42` and `:160` missing `pinyin_choices_*` arguments; the directly built test products above ran instead. The pre-receipt fallback validates then reopens explicit paths: as before, it assumes release files are not concurrently replaced during host creation. No device or performance run. The protected FFI diff and Task 6 report matched their pre-work hashes and remained unstaged. No push, reset, or stash.

## Review of `7ea1b79e`: replacement, base LM validation, optional imports

Finalization preserves any usable outgoing receipts without requiring an already-damaged outgoing resource to validate. The target must still pass hash, native validation and receipt binding. Deleting only the active base no longer blocks replacement or rollback. The pre-existing interrupted `active.json` write tests still resolve the healthy outgoing base.

Both Apple installation validators require a nonempty LX dictionary, and additionally open a base with their existing standalone native host. Extensions do not consume the base LM. `distribution/fixtures/validation/mismatched-lm.lx` is the synthetic `apple/macos/Tests/Fixtures/candidate-reload.lx` with only the BOFF byte length at offset 192 changed from 220 to 224: the last four zero padding bytes become an extra empty successor row. Rust confirms 54 dictionary entries vs 55 LM words. Both Apple validators accept it as an extension and reject it as a base. The iOS installation test confirms that rejection leaves the previous release active and writes no candidate receipts.

V1 create and reload both log the rejected import ID `broken`, retain the selected base and return the healthy imported sibling's candidate. Only the live snapshot omits the bad payload; there is no selection-store write. Unknown and duplicate selection IDs and a corrupt selected base still fail both operations; failed reload preserves the old frame, candidates and source path. No change to the C ABI, legacy dispatch, or release schema.

| Gate | Result |
| --- | --- |
| In `core`, via `../apple/Scripts/cargo-guarded.sh`: `cargo test -j 2 -p ffi --test versioned --test resource_validation -p dict --test distribution_catalog -p engine --test catalog_adoption` | 13 V1 FFI, 3 resource validation, 19 adapter, 12 engine adoption passed |
| Guarded `cargo test -j 2 -p dict -p engine -p ffi` | 1,257 passed, 0 failed, 8 ignored |
| Guarded `cargo fmt --all --check`, `cargo clippy -j 2 -p dict -p engine -p ffi --lib -- -D warnings`, and `cargo build --release -j 2 -p ffi` | All passed |
| `apple/shared`: `swift test --jobs 2` | 57 passed (10 + 38 + 9), including both recovery directions and interrupted writes |
| `apple/ios`: linked `RustFFISmokeTests` command in the preceding section, using the rebuilt archive | 17 passed |
| `apple/macos`: `swift build --jobs 2 --product FrameGateTests` then `xcrun xctest .build/debug/FrameGateTests.xctest` | 115 XCTest + 3 Swift Testing passed |

No device, performance, full workspace, or full macOS package run. The extra native base open happens during validation, not on keystrokes; its installation-time cost has not been measured. Protected unstaged files were left outside the commit. No push, reset, or stash.

## Final review follow-up: recoverable active manifest and legacy import roles

Update-service initialization and checks now decode and validate the active-state ID without opening the active release manifest. Finalization still requires valid active-state decoding and fully validates the target release, while treating an unavailable outgoing manifest as best-effort receipt preservation; existing outgoing receipts remain indexed. Regressions start a fresh service after deleting the outgoing manifest and verify replacement and rollback, plus ensure malformed active state cannot finalize or initialize the service.

The iOS and macOS legacy import paths honor the declared kind: extensions use native dictionary-only parsing, while bases retain embedded-LM validation. The 54-entry / 55-word mismatched-LM fixture is accepted as an extension through the direct validator and iOS migration path, but rejected as a base.

| Gate | Result |
| --- | --- |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo fmt --all --check` | Passed |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p ffi --test resource_validation` | 3 passed |
| `cd core && ../apple/Scripts/cargo-guarded.sh cargo build --release -j 2 -p ffi` | Passed; refreshed native archive and generated API header |
| `cd apple/shared && swift test --jobs 2` | 59 passed (10 + 40 + 9); includes replacement, rollback, malformed-state protections |
| Linked iOS `RustFFISmokeTests` with `LINGXI_IOS_NATIVE_FFI_TESTS` and rebuilt archive | 17 passed; includes extension migration with the mismatched-LM fixture and base rejection |
| `cd apple/macos && swift build --jobs 2 --product FrameGateTests`, then `xcrun xctest .build/out/Products/Debug/FrameGateTests.xctest` | 116 XCTest + 3 Swift Testing passed; includes direct mismatched-LM role validation |

No device or full package run. Protected Task 6 files remain unstaged; no push, reset, or stash.

## Review of `c12bb413`: invalid rollback targets and missing current manifests

Rollback validates the persisted target manifest against the service's supported capabilities before native validation, receipt publication, or changing `active.json`. A catalog check now loads and validates the installed manifest before marking an identical offered release current. An unreadable manifest reports a failure with rollback or replacement guidance; a different offered release and a healthy rollback target remain usable without the outgoing manifest.

| Gate | Result |
| --- | --- |
| New service regressions against `c12bb413` | Both failed as expected: rollback accepted empty resources and unsupported capabilities and changed `active.json`; the same-ID check reported current with a missing manifest. |
| `swift test --package-path apple/shared --jobs 2 --filter DictionaryServiceTests` | 14 passed. Rejected rollbacks skipped native validators and left `active.json` and `receipts.json` byte-for-byte unchanged. Missing-manifest replacement and healthy rollback still passed. |
| `swift test --package-path apple/shared --jobs 2` | All 61 passed (10 + 42 + 9). |

This round did not rerun app or device tests. The protected unstaged diff (both FFI files and the Task 6 report) retained SHA-256 `ef1963406a45d10463c9a30bbd4b6311ce55bcc2465b889727726bab09649480`. No push, reset, or stash.

### Final review of `570e3f37`: offline loading, receipt renewal and manifest size

- Cold keyboard startup checks the active manifest's supported capabilities before exposing official paths, with or without a receipt index. The native host receives the exact bytes that were checked. Rejection leaves the installation and pointer in place for recovery; imported and legacy lookup retain their existing precedence.
- Keyboard reads still check receipt identity without hashing or writing. A foreground backfill now recognizes stale identity, checks the original manifest binding and current SHA-256, invokes platform validation, rechecks identity, and atomically publishes the renewed receipt. A changed base or hash-matching base with an invalid embedded LM cannot obtain a new receipt. A bad optional extension is still isolated. Unchanged entries do not need revalidation.
- The publisher, HTTP client, direct installer and installed-manifest reader use the native **distribution release** limit (262,144 serialized bytes, inclusive). The flat lexicon contract remains unchanged. A linked host opens an exactly-at-limit manifest; one extra byte prevents activation without changing `active.json`.

| Gate | Result |
| --- | --- |
| `swift test --package-path apple/shared --jobs 2` | 63 passed (10 + 44 + 9), including the oversized HTTP manifest, direct preparation and existing rollback regressions. |
| Linked iOS `RustFFISmokeTests`, same archive/fixture command as above | 20 passed, including both cold-start ABI paths, the inclusive size boundary, and positive/negative foreground receipt renewal. |
| macOS `swift build --jobs 2 --product FrameGateTests` and direct `xcrun xctest .build/out/Products/Debug/FrameGateTests.xctest` | 116 XCTest + 3 Swift Testing passed. |
| `python3 -m unittest discover -s distribution -p 'test*.py'` | 18 passed, 1 skipped (PowerShell unavailable); oversize build did not publish, promotion accepted exactly the limit and rejected one byte more. |
| In `core`: `../apple/Scripts/cargo-guarded.sh cargo test -j 2 -p dict --test distribution_catalog -p ffi --test versioned` | 19 adapter + 13 versioned FFI passed. No Rust or ABI changes. |

No device/UI test this round. Keyboard checks continue to rely on the existing length/mtime identity contract, not on a fresh digest. The protected FFI diff and Task 6 report remained unstaged and matched their original combined SHA-256 recorded above. No reset, stash or push.

### Final whole-branch findings at `e5157cb9`

- Same-release repair: when the channel still offers the active release but the host projection cannot find its base, the service downloads that exact signed/hashed manifest's resources, verifies and native-preflights the staged base, then links it into the missing installed path. It leaves `active.json` and release identity untouched. Receipt publication failure removes the newly linked file and leaves the old index/pointer intact; the staged download remains available for retry. A subsequent unchanged-channel check reports current once repaired.
- Native lexicon budget: publisher and Swift release validation reject more than 256 official base/extension lexicons. Selection writes, release preflight and activation include selected imported extensions. Boundary coverage accepts 256; rejects 257; and checks 255 official plus one import succeeds while 256 plus one import fails if selection changes after preflight.
- Timestamp isolation: file identity conversion uses exact signed-to-unsigned conversion and returns a validation error for negative timestamps. Linked native iOS startup skips that invalid optional extension and still opens the healthy base.

| Gate | Result |
| --- | --- |
| `swift test --package-path apple/shared --jobs 2` | 65 passed (10 + 46 + 9), including same-release repair with receipt-failure retry and selection/publication boundaries. |
| `python3 -m unittest discover -s distribution -p 'test*.py'` | 19 passed, 1 skipped; publisher accepts 256 and rejects 257 lexicons. |
| Linked iOS `RustFFISmokeTests` with `LINGXI_IOS_NATIVE_FFI_TESTS` | 21 passed; includes negative optional-extension mtime isolation. |
| macOS `swift build --jobs 2 --product FrameGateTests` and `xcrun xctest .build/out/Products/Debug/FrameGateTests.xctest` | 116 XCTest + 3 Swift Testing passed. |

No device/UI testing. FFI and ABI files remain protected and unchanged; Task 6 report remains protected and unchanged. No reset, stash or push.

### Final whole-branch review blockers fixed at `1c9ca774`

The foreground same-release check now opts into manifest byte-length/SHA verification for the active official base only when deciding whether a cached `304` needs repair. The default `hostResources()` path remains lightweight, so keyboard startup does not hash the base. A receipt-less truncated base therefore remains visible to the host projection but is detected by the foreground updater and repaired through the cached `304` path.

Official base, extension, and sidecar payload selection now applies `dictionaryRelativePath(root:file:)` before returning any URL. Symlinked release directories that resolve outside the dictionary root are rejected for the base, while an escaping optional extension is skipped without dropping a healthy base.

| Guarded gate | Result |
| --- | --- |
| `swift test --package-path apple/shared --jobs 2 --filter 'DictionaryServiceTests|DictionaryTests'` | 47 tests passed, including receipt-less truncated-base cached-304 repair and official base/extension symlink escape coverage. |
| `git diff --check` | Passed. |

Residual limits: no device/UI testing, physical-device validation, or crash-interruption test was added in this scoped fix. The protected unstaged FFI and Task 6 changes remain outside the commit; no reset, stash, or push was performed.


### Same-release base repair follow-up to `cc8af6f6`

The HTTP service regression reproduced the reviewer's `Dictionary resource mismatch: base.lx` after truncating the installed base to three bytes. Preparation now uses the verified download for a missing or invalid active base, retains the verified installed paths for the other resources, and preflights that combination before offering activation and again before publication.

Activation copies the staged base to a sibling of the destination and publishes it by atomic rename; it does not require hard links. If a damaged file exists, a backup remains available until receipt publication succeeds. Publication failure restores the damaged bytes (or removes the new base if previously absent), without consuming staging or updating `active.json`.

| Guarded gate | Result |
| --- | --- |
| Shared Swift package, `sameReleaseBaseRepair` | Red on the truncated case before the fix; green on both cases after. A valid but immutable receipt index forces the actual atomic write to fail; the missing-file case retains its malformed-index check. Retrying without another download restores the original base bytes and host projection, preserves byte-identical `active.json`, and the next check reports current. |
| `swift test --package-path apple/shared --jobs 2` | 65 passed (10 + 46 + 9). |
| Linked iOS `RustFFISmokeTests`, using the archive/fixture command above | 21 passed. |
| macOS `FrameGateTests` product build and direct `xcrun xctest` | 116 XCTest + 3 Swift Testing passed. |

All four gates used `apple/Scripts/cargo-guarded.sh`. Abrupt process termination between payload and receipt publication and physical-device behavior were not tested. The protected unstaged FFI and Task 6 diff retained SHA-256 `ef1963406a45d10463c9a30bbd4b6311ce55bcc2465b889727726bab09649480`. No reset, stash or push.

### Review 77e079de-7776-49b4-85d7-20ce36f3475b against `cd2cc85d`

`boundOfficialResources` now applies `dictionaryRelativePath` to each candidate before choosing the indexed or receipt-less path. The macOS snapshot regression independently substitutes a symlink for the installed table's parent and the metadata descriptor's parent. Both assertions failed before the fix. Afterward, each snapshot omits the affected download and retains the healthy imported table; the official base remains available. Restoring the directory makes the download visible again.

The cached HTTP 304 regression adds a third repair case: a truncated base with no receipt index from the update check through the start of activation. Successful activation republishes receipts, returns the original base bytes through the manifest-verified host projection, leaves `active.json` unchanged, and the next check reports current. The malformed and immutable index rollback cases remain covered.

| Guarded suite | Result |
| --- | --- |
| `swift test --package-path apple/shared --jobs 2` | 66 passed (10 + 47 + 9); focused `sameReleaseBaseRepair` also passed all three cases. |
| macOS `BridgeTests` product build and direct `xcrun xctest` | 108 passed, including the snapshot regression. |
| macOS `FrameGateTests` product build and direct `xcrun xctest` | 116 XCTest and 3 Swift Testing passed. |
| Linked iOS `RustFFISmokeTests` (archive and fixture as above) | 21 passed. |

No physical-device or concurrent filesystem mutation tests were run. The protected unstaged FFI and Task 6 diff retained the SHA-256 recorded above. No reset, stash or push.

### Review 14e15c22-ea6b-402c-9495-fd45bd308f64 against `04e22c5b`

Both service regressions (explicit reinstall and rollback) first failed with `Malformed dictionary verification receipt` when only the base entry lacked `file_identity`. After whole-release preflight, target publication now rebuilds an undecodable or incorrectly bound receipt from the verified resource. Healthy entries, including unknown fields, survive the atomic index merge. Startup, backfill and outgoing-release validation retain their prior rules.

The service test covers six cases: a broken index, a missing identity and a wrong digest, each on reinstall and rollback. An immutable index prevented reinstall from changing the damaged base or active pointer; direct activation then reused the staged download. An immutable rollback pointer left the previous index bytes and active projection intact. The test also checks native rejection before publication.

| Suite | Result |
| --- | --- |
| `swift test --package-path apple/shared --jobs 2` | 67 passed (10 + 48 + 9), including the six recovery cases. |
| macOS `BridgeTests` and `FrameGateTests` product builds and direct `xcrun xctest` | 108 and 116 XCTest passed, plus 3 Swift Testing in FrameGateTests. |
| Linked iOS `RustFFISmokeTests` (archive and fixture as above) | 21 passed. |

No physical-device, concurrent-writer or crash-interruption testing. The protected FFI and Task 6 diff was not changed.

### Review 081a1e74-b537-4107-a67d-cdb75004d0b9 against `819e98a0`

On the reviewed commit, a due `check()` with automatic installation enabled followed by `activatePrepared()` silently rewrote the damaged receipt in all three cases: broken JSON, missing identity and wrong digest. The regression uses the HTTP fixture and real service and storage, not a mock coordinator.

Prepared releases now retain their install intent. Both receipt publication points require an explicit install request or rollback before replacing malformed data. An automatic attempt encountering that damage leaves the receipt bytes and active pointer unchanged and makes the release available for explicit reinstall. That action repairs the index after validation. Ordinary startup/backfill and retries after failed writes retain their prior behavior.

| Suite | Result |
| --- | --- |
| `swift test --package-path apple/shared --jobs 2` | 69 passed (10 + 50 + 9). Includes the three due-check/activation cases, strict preparation for first installs and different releases, and existing failed-write retries. |
| macOS `BridgeTests` and `FrameGateTests` product builds and direct `xcrun xctest` | 108 and 116 XCTest passed, plus 3 Swift Testing in FrameGateTests. |
| Linked iOS `RustFFISmokeTests` (archive and fixture as above) | 21 passed. |

No physical-device, UI or concurrent-writer testing. The protected FFI and Task 6 diff retained SHA-256 `ef1963406a45d10463c9a30bbd4b6311ce55bcc2465b889727726bab09649480`.

### Review 693cc9e8-6413-4888-9c12-450b96abe94c against `1dfea339`

Legacy imports check staging and destination parents before directory creation, copying or moving. macOS checks both library import directories before preparing either one. Tests cover links at staging, the category and the imported directory. Rejection leaves the outside directory empty and the import registry byte-for-byte unchanged.

Same-release checks now verify all manifest payloads and their receipt bindings when an index exists. The keyboard still uses the healthy base if an optional resource is unavailable. HTTP service tests cover a missing English file, same-length English corruption and a malformed domain receipt. Automatic installation and activation leave the malformed receipt unchanged. Explicit reinstall restores the resource, and the next check reports `.current`.

| Check | Result |
| --- | --- |
| `swift test --package-path apple/shared --jobs 2` | 71 passed (10 + 52 + 9). Both new parameterized tests also passed under a focused filter. |
| `swift test --package-path apple/ios --jobs 2` | 297 passed. |
| macOS `HostSupportTests` build and direct `xcrun xctest -XCTest HostSupportTests.DictionaryLibraryTests` | 4 passed. Full `swift test` still fails at the documented `newFrameDecodeHeaderTests.swift` missing pinyin initializer arguments. |

The protected diff retained the SHA-256 above. No UI, physical-device or concurrent filesystem mutation tests were run.

## Review follow-up after `a85ea81f`: root link, marker-skipped preflight, identifier boundary

Review artifact `86899c87-6252-4b46-8212-ed11d56f47d8_coding-reviewer_output.md` left three accepted findings. Same-release optional repair was not changed.

1. `DictionaryInstallation.validateImportDirectory` started traversal at `root.resolvingSymlinksInPath()`, so a link at `dict` itself was followed and the shared legacy import wrote into the link target before the receipt rejected the path. `requireTrustedRoot()` now rejects a root that is a symbolic link (via `attributesOfItem`, which reports the item itself even for a dangling link) and requires an existing root to resolve to the expected child of its resolved parent; a missing root is created later and has nothing to follow. `validateImportDirectory`, `receipt(resourceID:releaseID:file:)` and `importReceiptMatches` share that policy, so receipt generation and matching use the same root trust as the pre-write check. Directory traversal still starts at the root and rejects `.`/`..` components.
2. `DictionaryLibrary.backfillLegacyImports` inherited its link check from `migrateLegacy()`, which returns immediately once `legacy-library-migrated` exists. Both canonical import directories are now verified through `validateImportDirectories(in:)` right after the installation is built and before any rebind, registration, selection or state write; `prepareDirectories` uses the same helper. Before the fix the marker-present case threw only at `saveState` after `imports.json` had grown from 3 to 569 bytes.
3. `withNativePayload` derived the destination filename from the persisted record ID after checking only the source parent, so the first hard link was attempted outside the verified directory and only the publish step failed (`User dictionary payload changed during rebinding`). The directory is now checked, then the ID is validated with `DictionaryRelease.validName(String(id.prefix(100)))`, and the destination is built as a direct child of the checked directory with an explicit parent assertion before `linkItem`. Rejection uses the new `DictionaryLibraryError.invalidImportedIdentity`.

Regressions: `legacyImportRejectsLinkedDictionaryRoot` (shared; pre-fix the import did not throw and wrote payload plus receipt into the link target), `testBackfillRejectsLinkedImportParentWhenLegacyMigrationIsMarkedComplete` (pre-fix: registry mutated before failure), `testBackfillRejectsUnsafeIdentifierBeforeLinking` (pre-fix: a hard link was materialized at `root/extensions/escaped.lx` and the failure surfaced as a distribution error), `testBackfillRenamesLegacyPayloadWithValidIdentifier` (healthy rebind to `extensions/imported/import-legacy.lx` retained).

| Check | Result |
| --- | --- |
| `cd apple/shared && swift test --jobs 2` | Exit 0; 72 passed (10 + 53 + 9) |
| `cd apple/ios && swift test --jobs 2` | Exit 0; 297 passed |
| `cd apple/macos && swift build --jobs 2 --product HostSupportTests` then `xcrun xctest -XCTest HostSupportTests.DictionaryLibraryTests .build/out/Products/Debug/HostSupportTests.xctest` | Exit 0; 7 passed |
| `cd apple/macos && swift build --jobs 2 --target InputController` | Build complete |
| `git diff --check` | Exit 0 |
| Protected unstaged diff SHA-256 (task-6-report.md, host.rs, lib.rs) | Unchanged at `ef1963406a45d10463c9a30bbd4b6311ce55bcc2465b889727726bab09649480` |

Baseline limitations, unchanged by this round and unrelated to the diff: full `swift test` in `apple/macos` still fails to build `Tests/FFIBridgeTests/newFrameDecodeHeaderTests.swift:42` and `:160` (missing `pinyin_choices_ptr`, `pinyin_choices_count`, `pinyin_choices_stride`); running the whole `HostSupportTests` bundle reports 12 failures from the single `LingxiConfigurationTests.testAllEightInputSchemesRoundTripAndPreserveOtherSettings` settings round-trip, which also fails when run alone and touches no dictionary code. Hosted iOS XCTest dependency failure noted earlier was not rerun.
