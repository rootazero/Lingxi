# Key handler latency optimization verification

Date: 2026-10-27

## Scope

This record covers the performance work requested by [`2026-10-27-key-handler-latency-optimization-prompt.md`](./2026-10-27-key-handler-latency-optimization-prompt.md) in the isolated `key-latency` worktree. The change targets diagnostic candidate-panel trace overhead on the synchronous macOS input path.

The measurement boundaries are unchanged:

- `handler_ms`: entry to `InputController.handle` through its synchronous candidate layout/display call and return.
- `appkit_draw_submit_ms`: `handler_ms` plus `window.displayIfNeeded()` and `CATransaction.flush()`.
- First-candidate and terminal samples use the existing test definitions.
- The test uses synthetic input only and does not include external application IPC, system event dispatch, or physical display scanout.

## Attribution

The temporary in-memory diagnostic run used 28 groups and 100 compositions per group. It measured the existing file trace without recording user text or credentials. Across the run it recorded:

| Trace label | Calls | Total time | Bytes |
|---|---:|---:|---:|
| `[display.begin]` | 13,794 | 1,805.852 ms | 1,232,257 |
| `[display.measure]` | 7,625 | 637.936 ms | 549,375 |
| `[display.result]` | 7,625 | 551.778 ms | 472,750 |
| `[panel.hide]` | 4,952 | 497.386 ms | 287,216 |
| `[panel.show.viewport]` | 7,625 | 386.469 ms | 745,586 |
| **Total trace work** | **41,621** | **3,879.421 ms** | **3,287,184** |

The trace writes a timestamped interpolated string, allocates UTF-8 data, locks a process-global `NSLock`, opens/appends/closes `/tmp/lingxi-candidate-panel.log`, and performs this work synchronously in the candidate display path. That is direct evidence for removing the default I/O and interpolation overhead. The diagnostic run was used for attribution, not for final latency claims.

## Implementation

`CandidatePanelDebugTrace.write` now accepts an `@autoclosure` and checks `LINGXI_CANDIDATE_PANEL_TRACE` before evaluating the message, timestamping, allocating, locking, or writing. The default production path therefore performs only the static environment-backed branch. Setting `LINGXI_CANDIDATE_PANEL_TRACE=1` retains the explicit diagnostic file trace for investigations.

Temporary counters and test-only trace report fields were removed after attribution. No Rust, FFI, queue ownership, AppKit layout, candidate ordering, or learning behavior was changed.

## Evidence

The two clean 250-composition baseline runs were complete and used the same release FFI and resources:

- FFI archive SHA-256: `2d401c1dda8b3a28793e956b02d744a9b46d094fe0d268dc8edd800c0d66fb42`
- `seed.lx` SHA-256: `1ebb768e5e0a74b69c005c3122c2ea5b1cad2f86e174f67d627c5a5d5c4e9910`
- `english-words.tsv` SHA-256: `4b06de5e9cb9f4158e56703ec38eedb1a85f84f949af466be57c77cf6abc3540`

The valid post-change regression run used 100 compositions per group and passed functionally. It demonstrates that disabling the default trace preserves candidate behavior, but it is not a substitute for the required 250-composition formal after pair.

| Run | Groups | Compositions | Max handler P95 | Mean handler P95 | Max draw P95 | Mean draw P95 | Status |
|---|---:|---:|---:|---:|---:|---:|---|
| baseline-run1 | 28 | 250 | 8.438 ms | 6.737 ms | 15.285 ms | 10.117 ms | complete |
| baseline-run2 | 28 | 250 | 9.772 ms | 6.747 ms | 15.129 ms | 10.726 ms | complete |
| after-diagnostic-off | 28 | 100 | 8.927 ms | 6.204 ms | 15.235 ms | 9.881 ms | complete functional regression |
| after-run1 | 28 | 250 | 8.907 ms | 5.729 ms | 15.215 ms | 9.769 ms | rejected: 2,192 assertion failures |
| after-run2 | 28 | 250 | — | — | — | — | rejected: 6,938 assertion failures; final Xiaohe `nihc` result was `net` instead of `你好` |

The complete exploratory per-group comparison below is baseline-run1 against the valid 100-composition post-change run. It is useful for checking behavior and direction, but the different sample count means it cannot establish the formal 250-sample acceptance result.

| Scheme | Layout | Keys | Baseline handler P95 | After handler P95 (100) | Baseline draw P95 | After draw P95 (100) |
|---:|---|---|---:|---:|---:|---:|
| 0 | horizontal | app | 6.706 | 7.005 | 13.141 | 12.363 |
| 0 | horizontal | net | 5.553 | 4.380 | 8.952 | 9.818 |
| 0 | horizontal | application | 7.710 | 5.773 | 12.101 | 15.188 |
| 0 | horizontal | wall | 5.790 | 5.395 | 9.855 | 12.738 |
| 0 | horizontal | can | 5.842 | 4.854 | 9.012 | 8.701 |
| 0 | horizontal | an | 5.047 | 5.610 | 6.466 | 8.938 |
| 0 | horizontal | nihao | 5.845 | 5.390 | 9.252 | 12.658 |
| 0 | vertical | app | 6.538 | 6.701 | 9.243 | 8.097 |
| 0 | vertical | net | 6.924 | 6.778 | 9.678 | 8.356 |
| 0 | vertical | application | 6.570 | 6.743 | 7.929 | 8.229 |
| 0 | vertical | wall | 6.611 | 6.175 | 7.776 | 7.375 |
| 0 | vertical | can | 6.891 | 6.113 | 8.251 | 7.320 |
| 0 | vertical | an | 6.983 | 4.923 | 8.502 | 6.046 |
| 0 | vertical | nihao | 6.297 | 6.070 | 7.465 | 7.323 |
| 1 | horizontal | app | 8.438 | 8.630 | 13.077 | 14.037 |
| 1 | horizontal | net | 7.618 | 8.384 | 13.588 | 12.761 |
| 1 | horizontal | application | 8.020 | 7.910 | 12.889 | 15.235 |
| 1 | horizontal | wall | 6.265 | 5.965 | 14.900 | 12.995 |
| 1 | horizontal | can | 7.717 | 8.927 | 15.285 | 13.492 |
| 1 | horizontal | an | 5.851 | 6.524 | 8.899 | 7.998 |
| 1 | horizontal | nihc | 6.493 | 4.102 | 13.959 | 9.537 |
| 1 | vertical | app | 7.891 | 6.737 | 9.817 | 9.384 |
| 1 | vertical | net | 7.108 | 6.178 | 8.633 | 7.366 |
| 1 | vertical | application | 7.787 | 5.123 | 12.898 | 11.705 |
| 1 | vertical | wall | 6.222 | 6.020 | 7.438 | 7.201 |
| 1 | vertical | can | 7.314 | 6.406 | 8.923 | 7.815 |
| 1 | vertical | an | 6.393 | 4.943 | 7.952 | 6.697 |
| 1 | vertical | nihc | 6.219 | 5.950 | 7.402 | 7.298 |

## Checks

Passed in the worktree:

```sh
swift test -c release --package-path apple/macos --filter CandidateNavigationTests
swift test -c release --package-path apple/macos --filter CandidatePanelControllerTests
```

The full 250-composition after comparison remains incomplete. The first attempt generated all 28 records but failed functional assertions near the end, including `XCTAssertTrue(consumed)` and a Chinese candidate assertion. A second attempt failed before sampling because the test panel had no `NSWindow`. A third attempt generated all 28 records but failed 6,938 assertions, with the final Xiaohe `nihc` result becoming `net` instead of `你好`. An additional trace-enabled isolation attempt also failed before sampling because the test panel had no `NSWindow`. Those artifacts remain under `.superpowers/sdd/key-latency/` and are intentionally excluded from acceptance claims.

The 5 ms `handler_ms` P95 and 20 ms first-candidate draw-submit targets are therefore not claimed as passed. The optimization removes a measured synchronous diagnostic cost; the remaining misses require a stable clean 250-sample after environment before further code changes are justified.

## Reproduction

From `/Volumes/TBU/Workspace/Lingxi/.worktrees/key-latency`, after building the release FFI:

```sh
LINGXI_FFI_ARCHIVE="$PWD/core/target/release/libffi.a" \
LINGXI_UI_PERF=1 \
LINGXI_UI_PERF_DICT="/Volumes/TBU/Workspace/Lingxi/core/data/out/seed.lx" \
LINGXI_UI_PERF_ENGLISH="/Volumes/TBU/Workspace/Lingxi/core/data/out/english-words.tsv" \
LINGXI_UI_PERF_REPORT="$PWD/.superpowers/sdd/key-latency/after-run2/ui-latency.json" \
LINGXI_UI_PERF_SAMPLES=250 \
swift test -c release --package-path apple/macos --filter MixedInputUILatencyTests
```

## Commit identity

The commit containing this record is reported in the delivery message.
