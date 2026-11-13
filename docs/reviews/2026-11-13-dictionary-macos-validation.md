# Dictionary distribution macOS validation

2026-11-13. Implementation worktree: `dictionary-updates`, baseline `fd2e37dd`.

## Scoped checks

- `cd apple/shared && swift test`: 33 shared tests passed, including real loopback HTTP download, hash mismatch, retry, cancellation, atomic install, rollback and offline configuration relocation.
- `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -p ffi --test resource_validation`: native parser validation passed.
- `cd apple/macos && swift test --filter 'BridgeTests|FFITests|EnglishLexicon'`: affected bridge/native/English suites passed. Four `DownloadedDictionaryTests` cover categorized installed paths, disabled domain and selected imported base, legacy imports, official auxiliary provenance and deletion protection.
- Full macOS build completed with the rebuilt worktree `libffi.a`. Using the old main-checkout archive initially failed because it lacked already-required auxiliary ABI symbols; it is not a valid archive for this branch.

## Full-suite limitations

`cd apple/macos && swift test` did not pass. Before classifying these as unrelated, checked out unchanged `fd2e37dd` in a detached baseline worktree and ran:

```sh
cd apple/macos
LINGXI_FFI_ARCHIVE=/Volumes/TBU/Workspace/Lingxi/.worktrees/dictionary-updates/core/target/release/libffi.a swift test --filter 'ControllerInputV2Tests|PromotionControllerTests|ActiveSelectionIntentTests|HostDomainConfigTests'
```

The unchanged baseline reproduced the same 20 `ControllerInputV2Tests.swift` issues, 35 `PromotionControllerTests.swift` issues, and 16 `ActiveSelectionIntentTests.swift` issues. Symptoms include missing panel snapshots and `selection-preferences-v1.tsv` not being created. These are baseline failures in this local test environment and are not covered by a claim that the full suite passes.

Two additional `HostDomainConfigTests` assertions on the implementation branch were caused by tests writing old `dictionaries/` settings after the one-time migration had already completed. Those tests now write the canonical `dict/` state and pass in the scoped suite. Legacy migration itself remains explicitly tested.

The full run also reported a signal-5 exit from the TrackB XCTest product. That product was not included in the isolated baseline comparison; its cause remains unclassified. No real input-method installation, signed application launch, typing latency measurement, or public resource download was performed by these unit tests.
