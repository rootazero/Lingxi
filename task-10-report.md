# Task 10 report: offline dictation pipeline

Date: 2026-10-31
Base: integration HEAD `767e173`
Commit: `test(voice): verify offline dictation pipeline`
Environment: `Mac15,10`, macOS `27.2 (Build 26B123)`, arm64e; SwiftPM debug test products; default live-test gate disabled.

## Delivered

- Added deterministic replay support under `apple/macos/Tests/LingxiVoiceHostTests/`.
  The replay uses the real `AudioCapture`, `AudioFormatConverter`, `AppleSpeechProvider` transcript assembly, `VoiceHost`, overlay state, and `RustVoiceBridgeFFI`. Fakes are limited to hardware capture, Apple recognition/model inventory, route monitoring, and output/refinement boundaries.
- Added fixed valid WAV fixtures for `zh-CN`, `en-US`, and `fr-FR`, plus `Fixtures/README.md`. Each is 19,244 bytes: 48 kHz stereo PCM16, 4,800 frames, 0.100 s. They contain synthetic tones and verify transport/format conversion, not Apple ASR accuracy.
- Covered start → preview/stable → final → accepted, stop drain with final tail, cancellation with no output, and old-take isolation. Twenty completed replay cycles observe release of host/capture/source/provider/bridge/session weak references.
- Added opt-in live Apple transport smoke tests. They run only with `LINGXI_VOICE_LIVE_TEST=1`, require existing permissions and an already-ready model, never prompt or download, and skip truthfully when unavailable. The default run skipped all 3 locale tests.
- Added measurements that print unit, sample count, P50/P95/P99, machine, OS, and test environment. These are observations without acceptance thresholds. RSS is reported as a process high-water observation and is explicitly not a per-take allocation or leak measurement.
- Added `docs/voice-input.md` covering user flow, architecture, permissions, locales, offline model behavior, refinement/raw fallback, privacy, accepted versus visible output, and future standalone boundaries.
- Updated only the implementation/validation status section of `docs/superpowers/specs/2026-10-31-independent-voice-host-design.md`.
- Added `LingxiHost.entitlements` with the microphone and speech recognition capabilities required by the voice host. The build script validates source usage descriptions and entitlements, signs with the entitlements, and the bundle verifier inspects the embedded signed entitlements. `Package.swift` excludes the non-Swift entitlement file.
- Extended the isolated build/install gate fixture and added 25-case validation for missing, empty, and mistyped usage descriptions and entitlements, including valid re-signing with invalid embedded entitlements.
- Fixed the existing `NavigationTests` isolated build fixture to copy the new metadata verifier and entitlement source into its temporary tree.

## Focused voice results

`cd apple/macos && swift test --no-parallel --filter LingxiVoiceHostTests` passed.

- XCTest target: `VoiceLiveTests` executed 3, skipped 3, failed 0.
- Swift Testing: 86 tests in 13 suites passed, with 1 recorded known issue.
- `VoiceReplayTests`: 7 logical tests passed, with 1 recorded known issue. The parameterized locale test had 3 cases.
- Default live behavior: all three Apple locale smoke tests skipped with `LINGXI_VOICE_LIVE_TEST=1` guidance.

Final observed values from the focused run:

| Measurement | N | P50 | P95 | P99 | Unit |
| --- | ---: | ---: | ---: | ---: | --- |
| cold object start → capturing | 1 | 11.156625 | 11.156625 | 11.156625 | ms |
| warm start → capturing | 19 | 0.835375 | 0.959667 | 0.959667 | ms |
| backend preview → overlay state | 20 | 0.0345 | 0.071167 | 0.123833 | ms |
| stop → raw accepted | 20 | 2.444542 | 2.578459 | 2.586959 | ms |
| virtual 750 ms executor deadline → timeout observation | 20 | 3.113833 | 3.21325 | 3.216 | ms |
| completed replay → owned-resource release observation | 20 | 8.907084 | 15.084917 | 17.120666 | ms |

Resource observation: 20 cycles; CPU user `0.065591 s`; CPU system `0.011017 s`; process peak RSS high-water changed from `74,416,128` to `75,890,688` bytes. This does not prove or disprove a leak.

## Known issue retained at the requested scope

The real Rust bridge refinement path on base `767e173` is recorded by `knownIssueRealBridgeRefinementMustReachExecutor`. Rust returns a refinement acknowledgement with a runtime generation such as `3` while the Swift `VoiceTake` has generation `1`; `VoiceEffectExecutor` rejects it. Independently, the acknowledgement is marked terminal, so `VoiceHost` can complete and cancel before refinement starts. The test records this as one known issue rather than masking it. Task 10 does not change Tasks 1–9 runtime semantics. A future repair needs an explicit host-take versus Rust-runtime identity contract and a non-terminal refinement acknowledgement state.

## Required checks

- Guarded `cargo fmt --all --check`: passed.
- Guarded `cargo clippy --workspace --all-targets --all-features -- -D warnings`: passed.
- Guarded `cargo test --workspace`: 1,874 passed, 0 failed, 3 ignored across the reported test-result lines.
- Full `cd apple/macos && swift test --no-parallel`: passed on the final rerun. Exact XCTest target results:

| Target | Executed | Skipped | Failed |
| --- | ---: | ---: | ---: |
| TrackCTests | 31 | 0 | 0 |
| TrackBTests | 370 | 4 | 0 |
| PanelGeometryTests | 232 | 1 | 0 |
| NavigationTests | 78 | 0 | 0 |
| NavigationPerformanceTests | 5 | 2 | 0 |
| LingxiVoiceHostTests XCTest layer | 3 | 3 | 0 |
| KeyEventNormalizerTests | 64 | 0 | 0 |
| HostSupportTests | 196 | 0 | 0 |
| FrameGateTests | 83 | 0 | 0 |
| FFIBridgeTests | 40 | 9 | 0 |
| CloudAITests | 32 | 0 | 0 |
| CloudAISafetyTests | 50 | 0 | 0 |
| ClientSessionTests | 9 | 0 | 0 |
| BridgeTests | 96 | 0 | 0 |
| AIProviderTests | 67 | 0 | 0 |
| AIHostBridgeTests | 128 | 0 | 0 |

The XCTest layers total 1,484 executed and 19 skipped. The same full run also reported the Swift Testing suites, including 86 voice-host tests with the one explicit known issue above.

- `bash apple/macos/Scripts/test-build-install-gates.sh`: 25 tests, all passed.
- `bash apple/macos/Scripts/build-input-method.sh --allow-dirty`: not completed. The first run lacked ignored Unicode inputs; after those were supplied, it reached emoji generation and stopped before compilation because the worktree still lacked ignored `core/data/out/seed.lx`. Exact error: `缺少 seed.lx: /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-native-host/core/data/out/seed.lx。请先在 core/ 运行 make seed`. No install was requested, no app was installed, and no user configuration was modified.

No push was performed. The ignored Unicode inputs and any generated build artifacts are not part of the commit.
