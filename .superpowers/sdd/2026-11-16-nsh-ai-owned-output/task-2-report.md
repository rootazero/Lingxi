# D2 owned asynchronous WinHTTP transport implementation report

## Scope and source

Implemented only the Windows transport primitive requested by task 2, against base `3ae687bd44ba4845c5b7aa37c256c27c2b5a8939`. The production source commit is `c74f9c40` (`feat(windows): add owned async WinHTTP transport`). The implementation does not add L2 scheduling, UI, credentials, provider configuration, cloud access, TLS policy, or logging.

Changed source files:

- `platform-only/windows/Cargo.toml`: adds the approved exact `windows = 0.62.2` target dependency with only `Win32_Foundation` and `Win32_Networking_WinHttp`.
- `platform-only/windows/src/lib.rs`: exports the Windows-only `transport` module.
- `platform-only/windows/src/transport.rs`: endpoint validation, bounded async POST transport, owner/callback lifecycle, loopback tests, and deterministic lifecycle tests.

The ignored generated `platform-only/windows/Cargo.lock` was left uncommitted. No other dependency was introduced.

## API and policy

`LocalEndpoint::parse` accepts only `http://127.0.0.1[:port]/path`; it rejects HTTPS, DNS names, empty paths, fragments, port zero, and malformed authorities. `start_post` owns a copy of the request body before spawning the named owner thread. `AsyncRequest::cancel` and `AsyncRequest::wait` are the public completion controls.

The fixed limits are:

- request body: 16,384 bytes;
- response body: 65,536 bytes;
- raw response headers: 16,384 bytes;
- endpoint string: 2,048 bytes.

WinHTTP is opened with `WINHTTP_FLAG_ASYNC` and `WINHTTP_ACCESS_TYPE_NO_PROXY`. Redirect policy is explicitly `WINHTTP_OPTION_REDIRECT_POLICY_NEVER`. The transport never resolves a DNS name, contacts an external endpoint, emits request/response bodies, or stores credentials.

## Ownership and lifetime proof

Each request has exactly one owner thread. That thread owns the session, connection, request handle, request body, read buffer, response state, and callback context. It alone calls `WinHttpSendRequest`, `WinHttpReceiveResponse`, `WinHttpReadData`, and `WinHttpCloseHandle` during the normal request lifecycle.

The callback only admits a callback frame, copies `READ_COMPLETE` bytes into an owned `Vec<u8>`, and sends an `OwnerMessage` to the owner channel. It never calls a WinHTTP API. Cancellation uses the same channel, so the owner can receive cancellation while waiting for callback messages; no periodic polling or key/UI-thread wait is used.

`Lifecycle` tracks `api_frames`, `callback_frames`, `closing`, and `terminal`. API admission takes and releases the mutex before the WinHTTP call. `begin_close` succeeds only after all active API frames have exited and permanently prevents new ordinary API admission. The close API is admitted separately after close begins. Callback admission remains possible after close begins so a late callback can be counted and released safely.

The request body is an owner field and remains alive until the owner has received the terminal `HANDLE_CLOSING` state. The read buffer is an owner field and is retained through the `READ_COMPLETE` callback frame. The callback frame sends `FrameReleased(ReadBuffer)` only after it has copied the bytes and dropped its frame accounting; the owner then clears the read buffer and starts the next read or close. `HANDLE_CLOSING` only records terminal state. Reclamation requires terminal state plus zero API and callback frames; the callback never frees the context. The request handle is nulled at final reclamation so `Owner::Drop` cannot close it a second time. Parent handles close only after request reclamation.

## Tests and exact observations

Focused transport tests passed with exit code 0:

```text
cargo test --manifest-path platform-only/windows/Cargo.toml --lib transport::tests -- --nocapture
running 10 tests
10 passed; 0 failed
```

The real loopback fixture binds literal `127.0.0.1` and verifies:

- POST `/success`: status `200`, owned response body size 8 (`accepted`), and the server observed the 7-byte `{\"x\":1}` request body.
- POST `/redirect`: status `302`, body size 0, and the `Location` target was not followed.
- POST `/large-header`: raw header cap failure `ResponseHeadersTooLarge` before response status use; the fixture header exceeds 16,384 bytes.
- POST `/large`: `Content-Length: 65537` returns `ResponseBodyTooLarge` before body allocation/read.
- POST `/blocked`: `Content-Length: 1024` headers are sent with no body, the owner enters a pending read, cancellation is posted to the same owner channel, and the single result is `Cancelled`.

Lifecycle tests passed and exercise the actual `Lifecycle` and callback frame types:

- nested API plus callback admission observes `(api_frames=1, callback_frames=1, closing=false, terminal=false)`, then blocks close until both frames leave;
- close admission rejects late ordinary APIs and duplicate terminal observation remains idempotent;
- a late callback admitted after cancellation/close keeps reclamation blocked until its frame drops;
- a read-buffer callback frame transitions from `(0,1,...)` to `(0,0,...)` and posts `FrameReleased(ReadBuffer)`.

The canonical required Windows command was run once after final production changes from the crate directory and passed with exit code 0:

```text
cd platform-only/windows && cargo test --all-targets
```

Additional checks passed with exit code 0:

```text
rustfmt --edition 2021 platform-only/windows/src/transport.rs
rustfmt --edition 2021 --check platform-only/windows/src/transport.rs
cargo check --manifest-path platform-only/windows/Cargo.toml --all-targets
 git diff --check
```

## RED/GREEN record

The implementation was corrected through the following observed failures:

1. The unified owner/callback channel initially moved the sender into the owner closure; `cargo check` reported `E0382 use of moved value: command_tx`. Cloning the sender for the owner made cancellation and callback wakeups share one channel while retaining the request sender.
2. Endpoint unit coverage initially expected `localhost:80` to be `InvalidAuthority`; the typed policy correctly classifies it as `DnsNameNotAllowed`, and the test was corrected to the intended policy.
3. Initial loopback requests all returned `WinHttpQueryHeaders` HRESULT `2147942522` (`ERROR_INSUFFICIENT_BUFFER`, `0x8007007A`) because the raw-header probe passed no output buffer. The implementation now supplies a fixed 16 KiB buffer and classifies both raw and HRESULT forms of insufficient-buffer as the header-cap error.
4. The first success fixture declared `Content-Length: 7` for the 8-byte body `accepted`; the fixture was corrected, and the success test then passed.
5. The first blocked-read fixture did not drain the uploaded request body and produced `OwnerDisconnected`, then `WinHttp` error `12030`/`2147954430` (`0x80072EFE`) before cancellation. The fixture now drains the declared request body and uses the same keep-alive, bodyless response shape as the feasibility probe. The cancellation test then passed with cancellation admitted and completed while the read was pending.
6. A final header-cap test first exposed the HRESULT form of insufficient buffer; matching `0x8007007A` produced the intended bounded error and the final 10-test focused suite passed.

The feasibility probe at `C:/Temp/lingxi-nsh-ai-20261116/winhttp-async-probe/` was not copied as lifecycle code and remains prior observation only.

## Limitations and residual risks

The loopback fixture proves the owner state machine, caps, redirect policy, request body ownership, and cancellation behavior on this Windows host. It cannot by itself prove every kernel-level ordering of WinHTTP callbacks under arbitrary reentrancy. The deterministic lifecycle tests exercise the real ownership state machine and explicitly prevent reclamation while frames remain active; they do not claim to synthesize all native callback schedules.

The unrelated untracked `.audit/lingxi-expanded-20261116.tsv` was present in the worktree and was not staged or changed. No staged files remain after the implementation commit.
