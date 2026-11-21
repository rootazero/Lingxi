# macOS baseline failures and TrackB crash — 2026-11-14

## Result

The complete `apple/macos` package test run now exits successfully. The previously failing `ControllerInputV2Tests`, `PromotionControllerTests` and `ActiveSelectionIntentTests` pass, and the entire TrackB test product completes without SIGTRAP.

This follow-up was implemented in the existing `dictionary-updates` worktree, starting from `ff47f228`. It also repairs the obsolete bundle fixtures exposed once the full suite could complete. No production input-method installation or branch integration was performed.

## Root cause and controlled reproduction

The synthetic `InputController` initializer supplied a fake text client and bridge but still read the process's real `IsSecureEventInputEnabled()` state. A password field elsewhere on the desktop could therefore change learning, panel publication and cloud own-commit proof in these tests. Production suppression in secure input is intentional; the synthetic tests did not control their security boundary.

The original crash report, `/Users/zouguojun/Library/Logs/DiagnosticReports/xctest-2026-11-13-222332.ips`, identifies this stack:

```text
EXC_BREAKPOINT / SIGTRAP
_assertionFailure(_:_:file:line:flags:)
CloudL2HostHarness.seedOwnContext()
CloudL2HostHarness.init(...)
CloudL2IntegrationTests.testAuthorizedCloudResponseDeliversCandidateThroughRealFFI()
```

`seedOwnContext()` used a `precondition` requiring a successful Lingxi own-commit proof. Secure input correctly prevents that proof, so this fixture assertion terminated the entire XCTest process instead of reporting a failed test.

An unchanged checkout initially passed the affected suites. A one-variable experiment temporarily made `SecureInputState.isSecure()` return `true` in the test build, without changing macOS secure input or user configuration. It reproduced the 20 ControllerInputV2 issues, 35 Promotion issues, 16 ActiveSelectionIntent issues and the same crash stack. The original logs did not record the OS flag, so its historical value was not directly observed; the controlled reproduction establishes the external dependency and the crash mechanism. The diagnostic edit was restored immediately.

## Fix and trade-off

- `InputController` now receives a `@Sendable () -> Bool` security provider. Its production IMK initializer always uses the real `SecureInputState.isSecure()` query. The existing internal synthetic-client initializer defaults to a normal test field and accepts an explicit provider for security tests.
- Controller, cloud, quick-reply, translation and utility callbacks use that provider consistently. Quick reply continues to reject operation when its controller has disappeared. Independent clipboard and voice security boundaries retain their existing providers.
- A normal → secure → normal regression checks learning and candidate-panel suppression while L1 composition continues. The expression fixture no longer skips based on unrelated desktop secure input.
- Cloud fixture seeding throws a descriptive `NSError` when proof is absent. Its regression forces secure input, checks the error, verifies no cloud request was made and confirms that no own-commit proof was created.

This introduces one internal dependency that controller callbacks must consistently use. It avoids changing the OS flag, adding a global test override or exposing a production preference that disables secure-input protections.

## Remaining full-suite failure and packaging correction

After the security fixes, the first complete run reached old Navigation and LocalContext packaging fixtures. Those fixtures still embedded seed/English/emoji/CEFR/auxiliary dictionaries and omitted the HTTPS dictionary channel, contradicting the independent-distribution contract. The real verifier correctly rejected them.

The shared bundle fixture now creates only App resources, writes an explicit test-only HTTPS channel and calls the real verifier directly. Synthetic auxiliary validators and unused lexical fixture generation were removed. Tests explicitly reject all nine legacy lexical filenames, a missing/non-HTTPS channel and performance artifacts. Existing executable/archive/header hash, provenance, icon, model, notice, unsigned-install and receipt checks remain covered.

A focused rerun then exposed an unused prerequisite in `verify-navigation-bundle.sh`: it required `validate-emoji-resource.py` despite no longer calling it. That check and its two unused validator path declarations were removed. The bundle whitelist still rejects dictionaries; this does not authorize any lexical resource inside an App.

## Verification

All commands ran from `apple/macos` in the development worktree unless noted.

| Check | Result |
| --- | --- |
| Original affected suites with unchanged source | Passed in the current ambient OS state |
| Controlled secure-input reproduction before the fix | Reproduced the three failure groups and the original SIGTRAP stack |
| `swift test --filter 'ControllerInputV2Tests\|PromotionControllerTests\|ActiveSelectionIntentTests\|TrackBTests\|ExpressionBoundaryTests'` | Exit 0 |
| Same targeted command with the OS query forced true only in the test build | Exit 0; diagnostic source edit restored |
| `swift test --filter 'BundleCompatibilityTests\|LocalContextPackagingTests'` | Exit 0; real packaging verifier and receipt mismatch checks passed |
| Final unfiltered `swift test` | Exit 0; XCTest: 1,595 passed, 31 skipped; Swift Testing: 493 passed; no failure lines |
| Entire TrackB XCTest product within that run | 439 discovered, 12 existing gated skips, 427 passed; no crash |
| `bash -n Scripts/verify-navigation-bundle.sh` | Exit 0 |
| `git diff --check` | Exit 0 |

Final full-run log: `/tmp/lingxi-macos-baseline-fixed-full.log`; exit marker: `/tmp/lingxi-macos-baseline-fixed-full.exit`. Targeted normal and forced-secure logs: `/tmp/lingxi-secure-fix-targeted.log` and `/tmp/lingxi-secure-fix-forced.log`. The original one-variable reproduction is recorded in `/tmp/lingxi-secure-state-experiment.log`.

The 31 skipped XCTest cases retain existing opt-in or fixture prerequisites: live providers/Apple models/voice, performance and rendering measurements, verified model/helper paths, isolated synthetic homes, and optional real dictionary resources. This run does not establish live model quality, latency targets or real input-method behavior in a system password field. No tests were disabled to make these fixes pass.

## Not performed

No input-method installation, system secure-input toggle, live cloud request, real-device or Windows run, push, merge or deployment was performed for this macOS test repair. Previously documented dictionary deployment prerequisites remain separate from these resolved macOS baseline failures.
