# D6b implementer report

## Result

Implemented and committed the Windows-only D6b bounded unit in commit `a903f0a1` (`feat(windows): add default-off L3 admission gate`). The change adds independent persisted `l3_auto_consent` with a default of `false`, preserves the existing AI config merge/redaction behavior, and adds a typed side-effect-free `WindowsHost::admit_l3_auto` fence for the existing CloudAuto scope.

The D6a explicit `prepare_l3_correction` and `apply_l3_correction` transaction remains unchanged in its consent requirements and continues to work with default-off L3 consent.

## Changed files

- `platform-only/windows/src/ai.rs`
  - Added `l3_auto_consent` to preferences, view, update application, disk merge, owned-key filtering, defaults, and redacted diagnostics.
  - Added typed `L3AutomaticAdmissionRequest` and `L3AutomaticDenialReason`.
- `platform-only/windows/src/host.rs`
  - Added opaque `L3AutomaticAdmissionPermit`.
  - Added side-effect-free `WindowsHost::admit_l3_auto`, checking master, independent consent, exact CloudAuto scope, current admission/config identity, deadline, cloud provider/key/endpoint, proof eligibility, and exact same-owner readback.
  - Preserved the prior runtime admission gate when `configure_ai` persistence fails; successful changes still revoke proof, advance output identity, cancel tracked work, and publish only after save.
- `platform-only/windows/src/lib.rs`
  - Re-exported the typed permit.
- `platform-only/windows/tests/config.rs`
  - Updated unknown-field fixture for the now-owned boolean key and asserted the default-off value.
- `platform-only/windows/tests/host_ai.rs`, `platform-only/windows/tests/host_l2.rs`, `platform-only/windows/tests/host_provider.rs`
  - Updated existing settings updates for the independent consent field.
- `platform-only/windows/tests/host_output.rs`
  - Added real `WindowsHost`/engine tests for defaults and round trip, unknown-field preservation and redacted views, denial reasons, scope fail-closed behavior, proof/identity/deadline invalidation, config/provider/catalog transitions, cancellation, failed-save gate preservation, and side-effect-free admission.

No Core/C ABI, macOS, NSH, UI, provider transport, network, generated, dependency, or automatic correction changes were made.

## Guidance and setup evidence

Read the full root/worktree `AGENTS.md` and `CLAUDE.md`, the D6b brief, D6a report/reviews, and the Windows plan/design materials before editing. The project-referenced files were absent in this worktree and recorded here:

- `platform-only/windows/AGENTS.md`: absent (`ENOENT`)
- `platform-only/windows/CLAUDE.md`: absent (`ENOENT`)
- `.opencode/skills/unit-tests/SKILL.md`: absent (`ENOENT`)

Repository Rust test and formatting rules were used. The pre-existing untracked `.audit/` and `nul` were preserved and never staged.

The first 900-second wrapper attempt at the canonical all-targets command produced a partial log while existing `host_library` real-engine tests were still running and no exit file. It is retained separately at:

- `C:/Temp/lingxi-nsh-ai-20261117/l3-gate/setup-timeout-partial.log`
- `C:/Temp/lingxi-nsh-ai-20261117/l3-gate/setup-timeout-partial.log.sha256`

## Focused RED/GREEN validation

Commands were run from `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity` unless the command used `--manifest-path`:

- RED/GREEN D6b admission iteration: `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output automatic_l3_admission_is_typed_fail_closed_and_side_effect_free -- --exact --nocapture`; the corrected run passed 1/1 after the initial precedence/deadlock findings were fixed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output automatic_l3_admission_rejects_stale_proof_identity_and_deadline -- --exact --nocapture`: 1 passed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output successful_l3_consent_change_revokes_proof_and_cancels_work -- --exact --nocapture`: 1 passed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output failed_l3_config_save_preserves_previous_runtime_gate -- --exact --nocapture`: 1 passed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output l3_consent_defaults_from_old_config_and_round_trips_without_secret_leakage -- --exact --nocapture`: 1 passed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output automatic_l3_admission_is_invalidated_by_config_provider_and_catalog_changes -- --exact --nocapture`: 1 passed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test config --no-fail-fast`: 19 passed, 0 failed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_ai --no-fail-fast`: 9 passed, 0 failed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_l2 --no-fail-fast`: 17 passed, 0 failed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_provider --no-fail-fast`: 10 passed, 0 failed.
- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_output --no-fail-fast`: 26 passed, 0 failed.
- `cargo fmt --all -- --check`: passed.
- `git diff --check`: passed; only expected LF/CRLF working-copy warnings were reported.

## Canonical validation

Exactly one completed canonical command was run from `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/platform-only/windows`:

```text
cargo test --all-targets
```

Durable evidence:

- Exit: `C:/Temp/lingxi-nsh-ai-20261117/l3-gate/cargo-test-all-targets.exit` = `0`
- Full log: `C:/Temp/lingxi-nsh-ai-20261117/l3-gate/cargo-test-all-targets.log`
- Per-target counts: `C:/Temp/lingxi-nsh-ai-20261117/l3-gate/counts.txt`
- Aggregate counts: `C:/Temp/lingxi-nsh-ai-20261117/l3-gate/aggregate-counts.txt`
- Log SHA-256: `C:/Temp/lingxi-nsh-ai-20261117/l3-gate/cargo-test-all-targets.log.sha256` = `80a34effb555a14752a2e10ab10d5c086a51e574399a0cc0980da1227dc83904`

Aggregate result: 14 result lines; 230 passed, 0 failed, 0 ignored, 0 measured, 0 filtered.

## Limitations and review boundary

This unit does not add a cloud provider, network request, automatic correction, UI, local L3 scope, model-quality claim, external-application probe/readback, NSH integration, packaging, or performance measurement. Local remains unavailable for L3 because the shared contract defines only CloudAuto. Unknown scopes fail closed.

Fresh independent read-only review remains required; this report does not self-accept D6b.
