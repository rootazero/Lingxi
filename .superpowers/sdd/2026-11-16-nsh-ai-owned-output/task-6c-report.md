# D6c report — CloudAuto request carrier from admitted native proof

## Scope

Implemented D6c on D6b evidence base `52bfbe8b3c78de41f02dba9d87ee522b9c0a359a`.

The Windows-only boundary now converts a current `L3AutomaticAdmissionPermit` into the existing public shared `ai::l3_contract::L3ProviderRequest`. The carrier is constructed with the existing schema, `CorrectionKind::TypoOnly`, `L3ProviderScope::CloudAuto`, the exact same-owner proof readback, the shared UTF-8 digest, and scalar count. The permit stores its admission deadline so conversion can reject an expired permit.

At conversion, `WindowsHost::prepare_l3_provider_request` rechecks deadline, config/host/output identity, admission state, current proof equality, same-owner readback, eligible proof source, and the shared request validator. Failures are typed by `L3ProviderRequestError`. The method has no provider, transport, network, output, learning, commit, cancellation, configuration, or revision side effect. API keys, endpoints, and unrelated composition data are absent from the request carrier and its debug output.

D6a correction methods and D6b admission behavior remain unchanged. No Core, C ABI, macOS, NSH, UI, dependency, or shared-contract files changed.

## Tests added or updated

Updated `platform-only/windows/tests/host_output.rs` with real `WindowsHost`/engine and isolated temporary `ConfigStore` fixture coverage for:

- exact valid request fields and `L3ProviderRequest::validate()`;
- request debug secret/endpoint exclusion and output/identity/preferences/pending-commit side-effect checks;
- stale identity, changed output, missing proof, and cross-owner permit rejection;
- unknown/local scope rejection before conversion and expired admission rejection;
- preservation of existing D6a correction and D6b admission tests.

No mock provider, fake ABI, sleep, timer, or test-only setter was added.

## Validation

Focused tests were run before the final suite:

- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output automatic_l3_permit_converts_to_valid_shared_cloud_request_without_side_effects -- --nocapture` — passed, 1 test.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output automatic_l3_permit_conversion_rejects_stale_changed_missing_and_cross_owner_proofs -- --nocapture` — first run timed out after 360 seconds because the test held the real-engine fixture mutex while creating another fixture; this was a real RED. The test was corrected with explicit fixture drops and rerun — passed, 1 test in 34.13s.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output automatic_l3_admission_rejects_unknown_and_local_scopes_before_conversion -- --nocapture` — passed, 1 test.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output automatic_l3 -- --nocapture` — passed, 6 tests, 128.36s.

Exactly one final all-targets run was executed from `platform-only/windows`:

- command: `cargo test --all-targets`
- durable log: `C:/Temp/lingxi-nsh-ai-20261118/l3-request/cargo-test-all-targets.log`
- exit: `C:/Temp/lingxi-nsh-ai-20261118/l3-request/cargo-test-all-targets.exit` = `0`
- counts: `C:/Temp/lingxi-nsh-ai-20261118/l3-request/cargo-test-all-targets.counts` = 14 result lines, 233 passed, 0 failed, 0 ignored, 0 measured, 0 filtered
- log SHA-256: `a0cf5f4b81a5f98ca5ccb656dc97820b5ef2b75983cd4dfd20ef8350593caef1`, recorded in `C:/Temp/lingxi-nsh-ai-20261118/l3-request/cargo-test-all-targets.log.sha256`

## Review status

This is implementer evidence only and does not self-accept D6c. A fresh independent reviewer must inspect the actual diff and durable evidence before closure.

## Changed files

- `platform-only/windows/src/host.rs`
- `platform-only/windows/src/lib.rs`
- `platform-only/windows/tests/host_output.rs`
- `.superpowers/sdd/2026-11-16-nsh-ai-owned-output/task-6c-report.md`
- `.superpowers/sdd/2026-11-16-nsh-ai-owned-output/task-6c-agent-output.md`

Pre-existing `.audit/lingxi-expanded-20261116.tsv` and `nul` were preserved and were not staged.
