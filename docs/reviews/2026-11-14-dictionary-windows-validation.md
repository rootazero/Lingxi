# Windows dictionary update validation — 2026-11-14

Implemented the platform adapter, process worker and desktop controls for the independent dictionary protocol. Official resources use `%APPDATA%/Lingxi/dict/{base,extensions,auxiliary}/official/<release-id>` with one atomic activation record; the host adopts a fully constructed replacement only with an empty composition and no unconsumed commit. Failed preflight or host construction retains the existing engine.

## Verified locally

- Guarded `cargo test` from `platform-only/windows`: 40 tests pass, including four distribution filesystem/protocol tests, four real loopback HTTP tests and 16 real engine host tests. Canonical base/domain/English/emoji files were linked from the main checkout into the ignored development output directory for the host tests; no production resource was added to Git or an App bundle.
- Real HTTP covers first initialization, request coalescing, preactivation staging, ETag/304, corrupted manifest/file, 429 Retry-After, native preflight rejection and cancellation. Last-handle drop joins the worker before test directory cleanup.
- A parallel test failure was traced to three test threads receiving the same system timestamp and deleting the same temporary root. Test roots now include an atomic sequence. A subsequent regression exposed terminal status before persistence/coalescing ownership ended; terminal snapshots and prepared resources now wait for operation completion.
- Actual desktop controller source: 18 NSH tests pass, including first-install recovery, native generation restart without lost commits, independent policy toggles and disposal. The two new regressions failed against the previous controller.
- Actual dictionary update component: NSH TypeScript check and two component interaction tests pass. The fixture grants the same `dictionaryUpdateCommand` capability used by the App and captures all commands locally.

## Platform limits

This machine runs macOS. Portable Rust and native engine behavior ran locally; the Windows filesystem replacement branch, generated Windows desktop bindings and the complete Windows workbench were not executed here. The `windows-dictionaries` CI job runs protocol/HTTP checks on Windows and checks the real desktop Rust binding crate. That job has been added locally and has not yet run remotely.

NSH controller and component checks used isolated projects containing unchanged production sources with the Windows-only Rust stanza omitted. They do not represent a Windows App launch or a type-check of the complete workbench against generated Windows bindings. No public release, live download endpoint or production update was activated.
