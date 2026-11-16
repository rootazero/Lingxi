# Task 3b implementation report

Implemented the Windows-only canonical shared L2 adapter through the existing public FFI ABI.

## Changed behavior

- Activates and configures the shared L2 runtime with public `lx_host_ai_process` entry points.
- Routes eligible Windows host key events into the shared scheduler after L1 processing.
- Copies borrowed AI effect and request storage into owned adapter state.
- Captures the production rank wake (`kind=1`, `arg0=1`) and its timer token, then delivers the public debounce timer event (`kind=7`).
- Exposes pending wake/request inspection, first-row count forwarding, result delivery, and explicit L2 candidate selection through `WindowsHost`.
- Invalidates pending L2 state on host input-context changes while preserving the L1 frame.
- Keeps L2 selection output marked unverified when it is appended to host output.

## Validation

Focused real-host tests:

- `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_l2 -- --test-threads=1`
- Result: 3 passed, 0 failed.

Final required gate:

- Command: `cargo test --manifest-path platform-only/windows/Cargo.toml --all-targets -- --test-threads=1`
- Durable log: `C:/Temp/lingxi-ai-20261116/l2-boundary/final-all-targets.log`
- Durable numeric exit: `C:/Temp/lingxi-ai-20261116/l2-boundary/final-all-targets.exit`
- Exit: `0`
- Result groups: 24, 19, 20, 9, 25, 21, 3, 12, 11, 20, 9, 17, and 0 tests; every group passed with 0 failures.

`cargo check --manifest-path platform-only/windows/Cargo.toml --all-targets --message-format=short` also passed with exit 0.

## Scope and limitations

This change is limited to `platform-only/windows` and its Windows integration test. It does not change Core, the C ABI, macOS, UI, NSH, provider implementation, networking, or model acceptance. The adapter uses the existing public schema-4 request/result codecs and public activation/configuration/event APIs. The working tree preserves the pre-existing untracked `.audit/lingxi-expanded-20261116.tsv` and `nul` files.
