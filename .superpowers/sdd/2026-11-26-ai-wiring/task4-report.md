# Task 4 — partial regression coverage

No production changes, so no product red/green. Swift's reverse order complements the existing A-before-B coordinator test. Rust's existing replacement-dispatch test already checks distinct true dispatch IDs and rejection of A after B dispatch; the existing public navigation/learning test checks rebound selection and now explicitly retries the committed token at the current generation. The public scheme test checks revocation at the real post-switch generation, and the Swift host fixture now drives real deactivation in addition to its existing typing and escape cases. Existing same-word and readiness tests were not duplicated.

Still missing: combined Rust A/B result orders with public navigation and snapshot invariance; Rust public focus invalidation at current generation; configured 1/2 slot and ordinary wrong-reading pure-L1 coverage; readiness via public navigation and a Swift reverse-order surface test backed by the real Rust host.

Commands and final results (from repository root unless preceded by `cd core`):

- `root=$PWD; cd core && "$root/apple/Scripts/cargo-guarded.sh" cargo fmt --all -- --check` — exit 0.
- `root=$PWD; cd core && "$root/apple/Scripts/cargo-guarded.sh" cargo test -p ai -p ffi -- --test-threads=1` — exit 0, 1101 passed, 4 ignored. Includes rebound replay and public scheme revocation. Final Rust log: `task4-rust-scheme.log`. Earlier serial baseline and replay-only runs used the same guarded command (`task4-rust.log`, `task4-rust-final.log`).
- `LINGXI_FFI_ARCHIVE="$PWD/core/target/debug/libffi.a" swift test --package-path apple/macos --filter 'CloudCoordinatorTests|L1CandidateStabilityTests|L2PromotionFFITests|PromotionProjectionPanelTests'` — exit 0; 11 coordinator and 3 panel XCTest cases passed; 3 L1 Swift Testing tests passed (including focus-loss parameter case); 3 L2PromotionFFITests skipped because LINGXI_T7_DICT was not set. Existing archive reused; no production Rust was changed. Final Swift log: `task4-swift.log`.
- `git diff --check` — passed.

## Rust completion — `5c51f411` (base `714b1277`)

- Combined the real Local L2 debounce and timing-eligible follow-up with public publication, navigation, projection selection, and persisted learning. A and B use distinct request IDs and the same composition. A-before-B emits no stale effects; B-before-A mounts without waiting, and stale A cannot change the exact rebound projection bytes, display order/revision, highlight, or overlay token. Move-selection and page/exact-view paths are exercised. The old-generation payload is rejected; the rebound payload commits, replay at the current generation is rejected, and persisted learning contains exactly one recorded selection. A smaller independent check retains coverage of the ordinary (unpromoted) token-selection ABI after navigation.
- Real wire deactivation revokes the published supplement and Engine token; the old token is refused even at the actual current frame generation. Existing public scheme coverage remains.
- Real dispatch with configured 1/2 tail slots retains the same complete L1 order and publishes exactly 1/2 ordinary tokens with no promotion. A structurally valid ordinary supplement with the wrong reading fails local proof and acknowledges pure L1 with no installed token; the empty result path still has the same contract. Existing same-word replacement proofs were reused without changes.
- A public no-op move freezes promotion readiness even without a generation change: the ABI reports `Frozen`, and apply with the matching IDs is stale. The manual navigation/epoch projection test was removed in favor of the public A/B regression.
- Initial targeted fixture run: 91 passed, 3 failed, 0 ignored, 205 filtered in the FFI unit binary (`task4-rust-completion-targeted-initial.log`). The prepared composition's generation was one behind the synthetic AI key. The activation now replays one generation earlier so the AI key and the real dispatch use the Engine composition's generation. The probe shows the former stale delivery; the aligned targeted run passed 94 cases (`task4-rust-completion-probe*.log`, `task4-rust-completion-targeted-aligned.log`). No production code changed.

Final validation from `core/` with `guard="$root/apple/Scripts/cargo-guarded.sh"` (all Cargo and fmt calls under the wrapper's 4 GiB gate):
- `"$guard" cargo fmt --all` and `"$guard" cargo fmt --all -- --check` — exit 0 (`task4-rust-completion-fmt.log`, `task4-rust-completion-fmt-check.log`).
- `"$guard" cargo test -p ffi host::l2::tests -- --test-threads=1` — exit 0, 94 passed, 0 failed, 0 ignored; 205 filtered in the unit binary, 542 across all harnesses (`task4-rust-completion-targeted.log`).
- `"$guard" cargo test -p ai -p ffi -- --test-threads=1` — exit 0, 1103 passed, 0 failed, 4 ignored, 0 filtered across 72 harnesses (`task4-rust-completion-full.log`). The four pre-existing opt-in cases are `offline_local_validation_and_apply_distribution`, `formal_resource_engine_key_latency`, `productive_probes_enter_the_first_l1_page_and_commit_exactly`, and `real_ffi_navigation_measurement`.
- `git diff --check` and `git diff --cached --check` — passed. Only two Rust test files committed; the report and logs remain ignored.

Remaining Task 4 gaps are Swift/platform-side: the reverse-order Swift surface backed by a real Rust host remains deferred, and three `L2PromotionFFITests` were previously skipped without `LINGXI_T7_DICT`. No Swift or other platform runs were attempted this round.

## Swift completion (base `5c51f411`)

- Added one real `CloudL2HostHarness` regression: the stub cloud returns 我 (wo) claiming exact `ni`; the test waits for the real Rust terminal overlay matching the dispatched stamp, then checks complete panel L1 order and highlight, no supplement or selectable token, no committed text, and empty persisted selection learning. An initial assertion incorrectly required the empty readiness overlay to be absent; the final test checks actual selection authority. No production change.
- No real B-first/late-A Swift regression: `AIL2ProviderDispatcher` invalidates older generations and removes superseded same-generation entries before registering B. Its post-provider token/cancellation checks prevent A from reaching the coordinator even if the URL stub delays A. Faking two live dispatcher owners would bypass the real path. Rust tests exercise actual A/B ABI deliveries in both orders, navigation, matching token authority and persisted learning; the existing mocked Swift coordinator test separately exercises B-first publication and rejection of stale A at the Swift boundary. Existing real Swift focus-loss coverage still runs.
- `LINGXI_T7_DICT="$PWD/apple/ios/.build/ffi-fixtures/sample.lx" LINGXI_FFI_ARCHIVE="$PWD/core/target/debug/libffi.a" swift test --package-path apple/macos --filter 'CloudCoordinatorTests|L1CandidateStabilityTests|L2PromotionFFITests|PromotionProjectionPanelTests'` — exit 0. XCTest: CloudCoordinatorTests 11/11, L2PromotionFFITests 3/3, PromotionProjectionPanelTests 3/3; zero skips. Swift Testing: L1CandidateStabilityTests 4/4 test functions (7 cases counting parameters), zero failures/skips. Logs: `task4-swift-completion.log`, `task4-swift-completion-initial.log`. No Cargo commands run.

## Rust independent-review follow-up — `d69151f7` (base `74760997`)

- The real timer dispatch fixture copies each effect's `LxAiIdentity` and decodes its request stamp. For both A and B, it checks the ABI identity's request ID and generation against the wire envelope and stamp, as well as the effect args against the envelope. Each completion sends its original effect identity unchanged.
- In both A/B completion orders, the regression copies and decodes B's returned ABI overlay before another ABI call, then verifies its identity, request stamp, sole word, and exact token used by the existing promotion/selection assertions. The stale-A, projection, highlight, order, replay, and persisted-learning checks remain intact.
- The public scheme-switch test previews the Engine token successfully before `lx_host_set_scheme`, confirms overlay and Engine authority are gone afterward, reads the actual generation via `lx_host_current_frame`, and requires `LxStatus::StaleResult` at that generation.
- Strengthened tests passed without any product changes. Only the two Rust test files were committed. No Swift changes or rerun; the report and logs remain ignored.

Validation from `core/` with `guard="$root/apple/Scripts/cargo-guarded.sh"` (every Cargo invocation under the wrapper's 4 GiB minimum):

| Command | Evidence |
| --- | --- |
| `"$guard" cargo fmt --all` | Exit 0; `task4-rust-review-fmt.log` |
| `"$guard" cargo fmt --all -- --check` | Exit 0; `task4-rust-review-fmt-check.log` |
| `"$guard" cargo test -p ffi host::l2::tests -- --test-threads=1` | Exit 0; 94 passed, 0 failed, 0 ignored; 205 filtered in the FFI unit binary (542 across all harnesses); `task4-rust-review-targeted.log` |
| `"$guard" cargo test -p ai -p ffi -- --test-threads=1` | Exit 0; 1103 passed, 0 failed, 4 pre-existing opt-in tests ignored, 0 filtered across 72 harnesses; `task4-rust-review-full.log` |
| `"$guard" cargo clippy -p ai -p ffi --all-targets --all-features -- -D warnings` | Exit 0; `task4-rust-review-clippy.log` |
| `git diff --check` / `git diff --cached --check` | Both passed; post-commit worktree and index clean |

## Swift review follow-up — terminal result proof

- Updated `apple/macos/Tests/TrackBTests/L1CandidateStabilityTests.swift:95-145` so the wrong-reading case captures the matching-stamp `.l2Overlay` from the recorded `h.bridge.batches` terminal effects with `try #require`, then asserts its candidates and token IDs are empty. It also asserts `after.promotionSnapshot == nil`; the existing L1 order/highlight, supplement, selection, insertion, persistence, and bounded settle checks remain unchanged.
- `LINGXI_T7_DICT="$PWD/apple/ios/.build/ffi-fixtures/sample.lx" LINGXI_FFI_ARCHIVE="$PWD/core/target/debug/libffi.a" swift test --package-path apple/macos --filter 'CloudCoordinatorTests|L1CandidateStabilityTests|L2PromotionFFITests|PromotionProjectionPanelTests'` — exit 0. XCTest: CloudCoordinatorTests 11/11, L2PromotionFFITests 3/3, PromotionProjectionPanelTests 3/3 (17 cases total); Swift Testing: L1CandidateStabilityTests 4/4 test functions, 7/7 parameterized cases (0 failures/skips). Combined: 24/24 cases passed, 0 failures/skips. No Cargo commands run.
