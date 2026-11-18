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
