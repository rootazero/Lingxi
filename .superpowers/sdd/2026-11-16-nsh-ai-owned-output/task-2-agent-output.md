# Task 2 agent output: D2 secure async WinHTTP transport

Implemented D2 only. Production source commit: `c74f9c40` (`feat(windows): add owned async WinHTTP transport`), based on `3ae687bd44ba4845c5b7aa37c256c27c2b5a893`.

Changed files:

- `platform-only/windows/Cargo.toml`: exact approved `windows = 0.62.2` dependency with `Win32_Foundation` and `Win32_Networking_WinHttp` only.
- `platform-only/windows/src/lib.rs`: Windows-only `transport` export.
- `platform-only/windows/src/transport.rs`: typed loopback endpoint parser, bounded owned async POST, owner/callback lifecycle, real loopback fixture, and lifecycle tests.

The implementation uses `WINHTTP_FLAG_ASYNC`, `WINHTTP_ACCESS_TYPE_NO_PROXY`, literal `127.0.0.1` endpoint validation, and `WINHTTP_OPTION_REDIRECT_POLICY_NEVER`. Caps are request body 16,384 bytes, response body 65,536 bytes, raw response headers 16,384 bytes, and endpoint 2,048 bytes. No DNS, external network, credentials, provider config, UI, raw-body logging, or new dependency was added. Ignored generated `platform-only/windows/Cargo.lock` remains uncommitted.

One owner thread exclusively issues `WinHttpSendRequest`, `WinHttpReceiveResponse`, `WinHttpReadData`, and `WinHttpCloseHandle`. Callback code only admits/releases a callback frame, copies read bytes, and sends facts through the same `OwnerMessage` channel used by cancellation. The owner has no mutex held over a potentially reentrant WinHTTP call. `Lifecycle` counts API and callback frames, blocks close admission while an API frame is active, records terminal `HANDLE_CLOSING`, admits late callbacks for accounting, and permits reclamation only when terminal plus all frames are quiescent. Context, request body, and read buffer are owner-owned through terminal callback and frame release. Final reclamation nulls the request handle before owner drop, preventing a second close.

Validation passed:

```text
rustfmt --edition 2021 platform-only/windows/src/transport.rs
rustfmt --edition 2021 --check platform-only/windows/src/transport.rs
cargo check --manifest-path platform-only/windows/Cargo.toml --all-targets
cargo test --manifest-path platform-only/windows/Cargo.toml --lib transport::tests -- --nocapture
# 10 passed; 0 failed
cd platform-only/windows && cargo test --all-targets
# passed, exit code 0
 git diff --check
```

The real literal loopback tests passed for:

- `200` success with owned 8-byte `accepted` body and observed 7-byte request body;
- `302` redirect returned without following the Location target;
- header cap rejection above 16,384 bytes;
- `Content-Length: 65537` body cap rejection before body read;
- cancellation while a `Content-Length: 1024` read remained pending, returning exactly `Cancelled`.

Lifecycle tests cover nested API/callback frames, close admission, duplicate terminal notifications, late callback after cancellation, and read-buffer release events. The focused suite reached GREEN after fixing: moved unified sender (`E0382`), typed localhost endpoint expectation, raw header query `2147942522`/`0x8007007A` insufficient-buffer handling, a fixture content-length mismatch, and a blocked fixture that failed with `OwnerDisconnected` / WinHTTP `12030` (`0x80072EFE`) until it drained the uploaded request body.

Full implementer report: `.superpowers/sdd/2026-11-16-nsh-ai-owned-output/task-2-report.md`.

Residual worktree state: unrelated untracked `.audit/lingxi-expanded-20261116.tsv` was preserved; no staged files remain. Native callback ordering beyond the exercised owner/frame state machine remains a platform limitation of this local test fixture; the prior feasibility probe was not treated as product proof.
