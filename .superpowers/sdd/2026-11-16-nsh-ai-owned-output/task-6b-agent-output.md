# D6b agent output

Implemented the authorized Windows-only D6b unit.

- Commit: `a903f0a1` — `feat(windows): add default-off L3 admission gate`
- Added persisted default-off `l3_auto_consent`, view/update plumbing, unknown-field preservation, and secret-safe diagnostics.
- Added typed side-effect-free `WindowsHost::admit_l3_auto` admission for the existing `cloud-l3-auto-v1:produced-sentence` scope. Master, consent, provider/config admission, identity, deadline, proof, and exact same-owner readback checks fail closed. No network, provider call, correction, commit consumption, learning, or output mutation occurs.
- Preserved D6a explicit correction consent behavior.
- Failed AI config persistence restores the previous runtime admission gate and preferences; successful changes retain the existing revoke/cancel transaction.

Validation:

- Focused real-engine suites: config 19/19, host_ai 9/9, host_l2 17/17, host_provider 10/10, host_output 26/26.
- `cargo fmt --all -- --check`: passed.
- `git diff --check`: passed.
- Canonical command, run once to completion from `platform-only/windows`: `cargo test --all-targets`.
- Canonical exit: `0`.
- Canonical aggregate: 230 passed, 0 failed, 0 ignored, 0 measured, 0 filtered across 14 result lines.
- Canonical log SHA-256: `80a34effb555a14752a2e10ab10d5c086a51e574399a0cc0980da1227dc83904`.
- Evidence directory: `C:/Temp/lingxi-nsh-ai-20261117/l3-gate/`.
- Required report: `task-6b-report.md` beside this file.

The Windows package `AGENTS.md`, Windows package `CLAUDE.md`, and `.opencode/skills/unit-tests/SKILL.md` were absent (`ENOENT`) and recorded in the implementer report. Pre-existing `.audit/` and `nul` remain untracked and untouched. The implementation is ready for fresh independent read-only review; this output is not a self-acceptance.
