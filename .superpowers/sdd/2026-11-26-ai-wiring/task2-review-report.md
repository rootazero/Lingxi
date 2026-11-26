# Task 2 macOS review follow-up

Base: `aab23053` (`refactor/ai-wiring`). The confirmed L3 grant persists consent and leaves the refreshed capability label visible. The label captures host availability once and passes the same master/L3/provider/consent/origin/host facts to both policy queries. Production host availability is still `.unverified`.

The consent-failure tests begin with a published runtime config and an admissible `CloudGatekeeper` wired to the real coordinator. An internal pre-write hook fails the targeted config-store write; the assertion on the persisted slot change proves the settings write completed first. The L3 case also proves the L2 consent write completed. Both failures close the actual gate, preserve the published config and revision, and emit no new `ConfigChangedV2`. No save ordering, permissions, or runtime logic changed. The tests do not claim disk rollback after a later write fails.

All Swift commands used `LINGXI_FFI_ARCHIVE="$PWD/core/target/debug/libffi.a" swift test --package-path apple/macos --filter` with the following exact filter arguments. Full command output is retained locally alongside this report.

| Filter argument | Output file | Result |
|---|---|---|
| `'testSuccessfulL3GrantRetainsCapabilityLabel'` | `task2-review-red.log` | Expected failure: all three final label assertions fail; persisted grant assertions pass. |
| `'testVerifiedHostWithMasterOff\|InputControllerL2SettingsFailureTests'` | `task2-review-policy-red.log` | Expected failure: both description assertions fail before the master guard; 4 save-failure tests pass at this intermediate stage. |
| `'L3AutoConsentPolicyTests\|PreferencesBindingTests\|InputControllerL2SettingsFailureTests'` | `task2-review-green.log` | 48 passed: 18 policy, 26 preferences, 4 settings failure; zero failures. |

`git diff --check` passed. No Cargo invocation; the prebuilt FFI archive was reused. The grant regression starts after disclosure confirmation and does not automate the modal dialog.
