# Independent dictionary distribution — final local validation

Date: 2026-11-14  
Branch: `dictionary-updates`; implementation base: `d718b651`.  
Status: local implementation complete; production hosting, channel provisioning and publication have not run.

## Implemented contract

- macOS, iOS host App and Windows desktop support first-run initialization, default automatic checks with reminders, optional automatic installation, manual checks, cancellation, compatibility selection, conditional HTTP caching and persisted retry policy.
- All installed data stays below the platform configuration root in `dict/base`, `dict/extensions` and `dict/auxiliary`. Official versions, imported files, licenses, update policy and active/previous records move with the configuration directory; stored references derive from the destination root.
- Hash, length and native format checks precede publication. One active record selects the complete set; composition/commit boundaries govern native adoption. Failed downloads retain the previous active version. Explicit rollback blocks automatic reinstallation and cannot toggle forward into the rejected release.
- English, Emoji candidates, Emoji search, CEFR levels and audited auxiliary metadata/licenses travel with the compatible release. The native CLI validates all lexical companion formats.
- `LingxiDictionaryStorage` contains local storage/catalog code. Host-only `LingxiDictionaryDistribution` owns networking. The iOS keyboard has no updater dependency or download permission requirement.
- App packaging removes dictionary generation/copy prerequisites and rejects leaked lexical assets. Production builds require an explicit HTTPS `LINGXI_DICTIONARY_CHANNEL_URL`; no production URL has been invented.
- The independent data-repository template builds immutable releases, verifies draft bytes, publishes through an approval environment, anonymously verifies published assets, then promotes the latest channel branch. Promotion can retry an already published release using its exact original manifest digest.

Linux and Android configuration roots are specified in the design; this repository has no Linux/Android App targets to implement or test.

## Verification

| Area | Command/evidence | Result |
| --- | --- | --- |
| Release tooling and packaging | From `distribution`: `python3 -m unittest test_release test_packaging` | 14 cases: 13 passed; PowerShell execution skipped because local pwsh is unavailable |
| Shared Apple storage/service | From `apple/shared`: `swift test` | 37 tests passed: 10 voice, 18 distribution/storage, 9 AI |
| Full update lifecycle | Real loopback HTTP test in `DictionaryServiceTests` | First installation → reminder → opt-in automatic update using 304 cache → corrupt later download retains active version → rollback → rejected version stays blocked after reopen |
| Native resource ABI | Guarded `cargo test -p ffi --test resource_validation` | 2 passed, including actual Emoji search and CEFR parsers |
| Release CLI | Guarded `cargo test -p cli --test cli` | 15 passed; valid companions accepted and each semantic corruption rejected |
| macOS affected suites | `swift test --filter 'BridgeTests\|FFITests\|EnglishLexicon\|CloudCoordinatorTests'` | Bridge 106 and FFI 139 XCTest tests passed; selected Swift Testing products 14 + 1 + 9 passed |
| macOS build/install gates | `apple/macos/Scripts/test-build-install-gates.sh` | 28 passed; isolated compiler/signing/install fixtures, no actual system installation |
| iOS pure packages | From `apple/ios`: `swift test` | 262 passed: 92 + 67 + 35 + 32 + 36 |
| iOS tooling | Tooling unittest discovery | 78 passed, including source-graph/network ownership, packaging and provenance contracts |
| Clean iOS native build | Unsigned arm64 simulator build in fresh `/tmp/lingxi-dictionary-ios-clean-derived` | App and keyboard compiled successfully; no test plug-ins or lexical files in the clean App |
| Actual iOS bundle audit | `check-ios-inputs.py bundle …/Lingxi.app` | Resource/embed/metadata/imported-symbol and source/dependency audits passed; keyboard excludes Distribution |
| Windows platform crate on macOS | Guarded full `cargo test` from `platform-only/windows` | 41 passed, including real-engine idle/commit adoption and failure preservation |
| Windows HTTP regression after shared fixture update | Guarded `cargo test --test distribution_http` | 4 passed using a real local server |
| NSH actual pure controller/component | Isolated projects using unchanged production/test sources | Controller 18 tests, component 2 tests and component TypeScript check passed |
| Tooling syntax | YAML parse + bash syntax of all workflow run blocks; modified shell/Python scripts; guarded Rust formatting | Passed |
| Diff hygiene | `git diff --check` | Passed |

Task 4 also ran simulator host settings and keyboard lifecycle tests: 66 + 27 passed before the final Storage/Distribution split. The final split was subsequently checked by pure tests, a fresh native build and actual bundle/dependency audit.

## Independent review and corrections

Three scoped independent Pi reviews completed using `88api/gpt-6.1-sol`:

1. Release publication: a stale dispatch-time checkout could make channel promotion unrecoverable after publishing. Promotion now refreshes the branch, retries boundedly and supports digest-verified `promote_existing`.
2. Apple install/update: completed-install reuse now rechecks actual installed bytes; rollback revalidates its target, clears the forward pointer and blocks the rejected version. New regressions failed before the fix and pass afterward. Rust rollback parity was fixed and tested.
3. Windows updater/desktop: HTTP stalls now have bounded resolve/connect/response/read timeouts, while large healthy transfers retain a longer overall deadline.

Two reported mechanisms were rejected after checking the code: Swift missing-manifest load throws instead of returning nil into a force unwrap; Windows download staging includes distinct OS PIDs, so distinct live processes do not use the same staging path. The force unwrap was nevertheless replaced with an explicit guard.

Whole-branch review attempts timed out without a report. The three scoped reviews and local integration checks do not constitute an exhaustive independent review of every changed file.

## Limits and deployment prerequisites

- No remote repository was created, no release/channel was published, no push/merge occurred, and no installed user configuration or dictionaries were changed.
- The Windows-specific atomic replacement path and actual NSH Windows bridge build need the newly added Windows CI job. That remote job has not run. Pure NSH checks do not certify native Windows execution.
- No signed device archive, real-device keyboard, runtime network interception or public GitHub end-to-end exercise ran. iOS periodic discovery is guaranteed only while the host is foregrounded; the keyboard does not download.
- The default pinned-archive iOS prerequisite rejects the locally rebuilt archive digest, as expected after native changes. The final native build and bundle audit passed; a production current-source receipt/signing lane remains to run.
- At the original validation checkpoint, the full macOS suite had failures reproduced in a detached baseline: ControllerInputV2Tests 20 issues, PromotionControllerTests 35, ActiveSelectionIntentTests 16, plus a whole-product TrackB signal-5 crash. **Resolved in the 2026-11-14 follow-up:** synthetic controller tests depended on the ambient OS secure-input flag, and cloud fixture seeding used a process-terminating precondition. After fixing that boundary and updating obsolete bundle fixtures, the complete macOS suite exits 0 (1,595 XCTest passes, 31 existing gated skips, 493 Swift Testing passes). See [the root-cause and validation report](2026-11-14-macos-baseline-failures.md).
- Windows cancellation is advisory between bounded blocking I/O operations. The worker registry coordinates one worker per configuration root within a process, with no distributed or cross-process execution guarantee.
- First use without installed resources and without network cannot initialize Lingxi. Existing working resources remain usable during failed later updates.
- Final data recipes require real source/tool revisions, license evidence, production owner/repository and an HTTPS channel. Synthetic fixtures are test data and must never be published as real dictionaries.

Temporary development symlinks used for full-resource native tests were removed after validation. Canonical source dictionaries were preserved.
