# Local context delivery acceptance — 2026-11-11

Status: **DONE_WITH_CONCERNS within the agreed non-install plan scope.** Final UI control and independent scoped review passed. Resource packaging, refreshed ad-hoc development bundle/signature/tamper checks and ordinary regressions passed. Handler P95 still exceeds 5 ms in 31/40 groups and remains an explicit product-performance concern. The user chose plan-scoped completion, then local merge to main, a fresh clean main build and system installation. This report captures pre-merge evidence; subsequent main build/install identities belong in a separate local receipt.

## Source and evidence identity

- Worktree: `/Volumes/TBU/Workspace/Lingxi/.worktrees/context-delivery`; branch `context-delivery`.
- Source HEAD: `577285be23ad295c0fb470bdd2e22ee7ab69d4ea`; tree: `c1f70b5a68c12cc420cf4604cffe33f6d9f1358b`. This includes implementation commit `3091725041e350fe657df4332413726b9a2c4a6c`.
- Changes are this aggregate report, execution-plan annotations and the two-line conditional-compilation repair in `apple/macos/Sources/LingxiVoiceHost/VoiceEffectExecutor.swift` described below. The source HEAD/tree above identify the base, not the dirty working tree. Model, scorer, policy, permission profile and default L2 configuration are unchanged.
- Local evidence root: `.superpowers/sdd/2026-11-11-local-context-delivery-acceptance/` within this worktree. Raw logs, resource inventories, screenshots if produced, binaries and the tampered copy remain ignored and local.
- Current intake: `resource-intake-v2.json`, SHA-256 `d98ff86d7c87d8ffd0769109bae712d79664ccfc7bfe4bcdab54257ee6e94f24`; supersedes the retained initial blocked `resource-intake.json`. The initial intake and initial verification log describe historical conditions, not the current guard/resource state.
- Handoff archive: 693,693,431 bytes, SHA-256 `5a5fdee36a3206c374fe9ac838e8ca2f92ab3b34d40509c5c9ce503d15a2353c`; inventory: 145,321 bytes, SHA-256 `44b3d6a92fe435fe703d1790d14e9369ccd56db304dd04b3cd7c6252755d93bb`.

## Offline resource intake

Intake result: **VERIFIED_WITH_CONCERNS** for reuse of these existing resources. Nine `core/data/out` files were copied from the main checkout; the two levels files were already tracked and identical. All eleven sizes/hashes were checked against the recorded source identities. No shared mutable symlinks, downloads, dictionary substitution or full dictionary rebuild were used.

| Resource | Bytes | SHA-256 |
| --- | ---: | --- |
| `base.lx` | 53270120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| `domain.lx` | 38329568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |
| `seed.lx` | 6814528 | `1ebb768e5e0a74b69c005c3122c2ea5b1cad2f86e174f67d627c5a5d5c4e9910` |
| `NOTICE-base.txt` | 48110 | `9b87b46834209043e35d90f978a947c1c049082e07fb4ab16f3a33b578efb14d` |
| `NOTICE-domain.txt` | 48259 | `96e813e7bb85e8ee7b73aff9afddf8d57b7a423a8ee78f052a4bac090c0c9818` |
| `NOTICE-seed.txt` | 5617 | `428e17dce597031346edd4f90b8af17c29d377c2be8bfcca91ff3b1f9b1ce08e` |
| `english-words.tsv` | 10464985 | `4b06de5e9cb9f4158e56703ec38eedb1a85f84f949af466be57c77cf6abc3540` |
| `emoji-annotations.tsv` | 125031 | `a0981f980cbcbc4693017f15553c3f8802b779e17c69cdda86bf7ebc8d7313d4` |
| `NOTICE-emoji.txt` | 2478 | `0c98bc59645fe376a654c242d7b63ff677a4e4be2fec9c9c7fbe3ab3c970ade3` |
| `levels-en.tsv` | 102356 | `9b47b17c3235052a4d7fe319db4ca55667ffcc2132db43570b1e22c614609597` |
| `NOTICE-levels-en.txt` | 741 | `9eb94ac8725d6b86c3e01321a81fb2b64fb633cb911c9c027a7aacb1d969cd5d` |

Registry, recipe, source pins, existing NOTICE text, build reports and embedded `.lx` metadata were cross-checked. Base report size/build ID match. The old domain report records 38,328,344 bytes versus the frozen file's 38,329,568 bytes: its META length is 434 bytes versus the current 1,662 bytes; eight-byte alignment accounts for the exact 1,224-byte total difference (1,664 − 440). The other eight section lengths, build ID `0xd6bf9caa1ab4c8ee` and entry count 862,255 match. Embedded six-source names/revisions/licenses agree with the tracked recipe and pins. Equal section lengths do not prove equal section contents; this reconciliation is not a newly reconstructed, from-source build receipt.

Existing governance notes missing full GFDL license text in the dictionary notices. This local development acceptance does not close that public-distribution licensing issue or certify source-release obligations.

The first normal app build exposed missing ignored raw Unicode inputs in the new worktree. Exact existing `cldr-zh.xml`, `cldr-en.xml` and `emoji-test.txt` were copied from main after their SHA values matched `NOTICE-emoji.txt`; see `unicode-raw-materialization.json`. The existing build then ran its ordinary emoji preparation target. Post-build hashes of the eleven accepted corpus/levels files and eight model files remained unchanged. No recipe or first-party implementation fix was needed.

The eight fixed model files were explicitly copied using `prepare-local-context-model.py --copy` into `apple/macos/.build/local-context-model`; `--verify` passed. `lm_step.ort` is 30,834,960 bytes, SHA-256 `827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f`; model manifest SHA-256 `809aed26fcba75f8116a9aa1a33a4f14f6ad04d0b20f84b9dcda4c0adf35d81e`. All eight file identities are retained in the intake. The fixed `local-context-v1` policy is unchanged. No model inference was requested for copy/hash acceptance. Official ORT 1.24.2 was available from the verified local SwiftPM cache, archive SHA-256 `f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54`.

## Authorized guard recovery

The two required `/tmp` scripts were initially missing. After separate explicit user authorization, exact archived bytes were restored exclusively, without overwrite, mode 0700:

- `/tmp/lingxi-cargo-guard.sh`: `afc744fd63a664f21490eabd303776e376b1bd120195bd721a271be064858b23`.
- `/tmp/lingxi-cargo-dual-wrap.sh`: `4f2fc3a4c719dc6fe2325b5d842fac366828f7d01cbc65ec363598a90eba462e`.

Original memory checks, lock ordering, signal forwarding and exit status behavior were retained, including the originally authorized `purge` / `sudo -n purge` attempts if memory is below the original threshold. See `guard-restoration.json`. No weak fixture guard was used. This permission does not authorize installation or Git integration.

## Real development app and rejection evidence

A new release FFI archive was built from this worktree under the original dual wrapper (`cargo build -p ffi --release --locked --offline`). The real packaging selection ran with only `LINGXI_PACKAGING_MODEL_DIR` opted in:

```bash
swift test --package-path apple/macos --disable-automatic-resolution \
  --filter 'LocalContextPackagingTests|BundleCompatibilityTests'
```

Exit 0: XCTest 28 tests passed, zero failures/skips; Swift Testing 8 tests passed, including the parameterized notice/model damage cases. `actualPinnedModelPackagePassesWithoutInference` actually ran and passed; it was not skipped. Logs: `packaging-tests.log`, `packaging-tests.exit`.

The regular app-only build succeeded in a fresh dist, using explicit full dictionaries and fixed model directories. After the release-test repair, a second successful normal build refreshed the real app from that source. `--allow-dirty` was explicit because the getter repair and report/plan annotations were uncommitted. `committedTree.dirty=true` is disclosed; this is an ad-hoc development app, not a clean-tree release or reusable installation receipt. No `--no-sign`, unknown binary reuse or verifier bypass was used. An intervening attempt correctly refused to generate a receipt because report edits overlapped its source snapshot; that attempt is rejected. The successful refreshed build held working-tree files stable throughout compilation and assembly.

Current app: `apple/macos/dist/local-context-acceptance-postrepair-v2/Lingxi.app`. Earlier app evidence remains local history. The one changed production file, `apple/macos/Sources/LingxiVoiceHost/VoiceEffectExecutor.swift`, has SHA-256 `3dee3f8b9f89e40bcc12dfa9415d1cbd7ddd343dbf0282ca0773b4a3ced50ee1`; post-build report annotations do not change that file.

| Artifact | SHA-256 |
| --- | --- |
| `Contents/MacOS/LingxiHost` | `477f4b23610c42a8703de7d503367f2e75e7b07e4fed019eae5a95ec69ea5b26` |
| `Contents/Resources/navigation-build.json` | `9febbe88478e49bd4d0b3ed597565638a59115b0a826a00b387e04d546bdb387` |
| `core/target/release/libffi.a` | `a73c1c114faa991754e35c22c1d3628cf5d964116f623d4ae2e90b2d996fab39` |

These identify individual artifacts; no single-file hash is described as the hash of the entire app directory.

Independent `codesign --verify --deep --strict` passed for the refreshed app. The strict bundle verifier passed with `--allow-dirty --require-signature`, matching the explicit dirty-development build policy. The earlier verification without `--allow-dirty` correctly rejected its dirty receipt. Current evidence: `postrepair-bundle-verification.json`, `postrepair-app-build-v2.log`, `postrepair-codesign.log` and `postrepair-verifier.log`.

A separate ignored refreshed copy at `postrepair-tamper-copy/Lingxi.app` had the first byte of `LocalContextModel/lm_step.ort` flipped, without re-signing. `codesign` returned 1 (`a sealed resource is missing or invalid`); the resource verifier returned 1 and rejected the damaged fixed resources/signature. The original model retained its frozen hash. Current evidence is in `postrepair-bundle-verification.json` and the `postrepair-tamper-*` logs; earlier `bundle-verification.json` and `tamper-verification.json` describe the pre-repair app only. This negative test complements the existing parameterized refusal tests; it does not replace them.

## Release test repair and final UI control

The initial required release invocation failed before running tests: `VoiceEffectExecutorTests.swift` references `pendingRequestCount`, whose existing internal getter was enclosed in `#if DEBUG`. The compiler reported `value of type 'VoiceEffectExecutor' has no member 'pendingRequestCount'`. SwiftPM builds this target even when only the UI test is selected.

The minimal production repair removes that getter's two conditional-compilation lines in `Sources/LingxiVoiceHost/VoiceEffectExecutor.swift`. Its expression remains `requests.count`; no voice execution logic, stored state or public API changed. The trade-off is availability of this internal diagnostic getter in release builds. Existing release cancellation/pending-work tests provide RED/GREEN coverage; all 11 passed. See `release-test-repair.json`.

The first completed control exited 1 with ten stale semantic assertions. The approved mixed-input design (`docs/superpowers/specs/2026-10-27-mixed-input-ranking-design.md`, including its 2026-10-30 amendment) requires lowercase English resource keys and exact Chinese words before English. Thus full-pinyin `ok` correctly yields `["ok", "👌"]`; Xiaohe `ok` decodes to ou-ke and correctly begins `["欧克", "欧凯"]`. Only those obsolete assertions were corrected; production ranking was not changed. The Xiaohe case still verifies its exact Chinese head and non-English kind. Other English-first, Chinese-first and immediate emoji-pair checks remain. English/emoji behavior beyond the Xiaohe first page is not asserted by this control. Failed-run logs and numbers remain as historical evidence, not a passing run.

**The final control exited 0: UI XCTest passed and all 11 release voice tests passed.** It uses the same command and resources:
```bash
swift test -c release --package-path apple/macos --disable-automatic-resolution \
  --filter 'VoiceEffectExecutorTests|MixedInputUILatencyTests'
```
See `ui-l1-control-final-command.json`, `ui-l1-control-final.log`, `ui-l1-control-final.exit`, `ui-l1-control-final.json` and `ui-expectation-repair.json`. All 40 records were written; secure-input=false and GUI preconditions passed. AI was disabled, no provider was attached, learning was paused, page size was 8, horizontal width was 420 and the production panel used offscreen presentation. The metric covers synthetic NSEvent → production controller → FFI → layout → AppKit draw and `CATransaction.flush`; it excludes OS event dispatch, external IMK IPC and physical display scanout.

Each full-pinyin/Xiaohe × horizontal/vertical × predefined-input group has 25 warmup and 250 measured compositions: 1,000 warmup and 10,000 measured compositions overall. Handler/draw-submit each have 42,000 samples overall; first/terminal draw-submit each have 10,000. Quantiles use nearest rank without inter-key sleeps. No sampler, concurrent build or concurrent test ran during this final control. The earlier diagnostic run's three-second stack sample does not apply to the table below. Differences between runs do not establish a performance improvement.

**Performance remains below the product handler target: 31/40 groups exceed 5 ms P95.** Per-group handler P95 ranges from 4.164958 to 10.528166 ms. The slowest group is full-pinyin / vertical / `shuiguo`: P50/P95/P99 = 7.714083 / 10.528166 / 12.352292 ms. All first-candidate draw-submit P95 values are below 20 ms (5.619334–10.585583 ms); this narrower metric cannot prove live first-visible latency. On 2026-11-11 the user explicitly chose the existing acceptance-plan scope: preserve these misses rather than make handler optimization an integration/install gate. Test completion and plan completion do not mean performance compliance or full product acceptance.

All table values are milliseconds, rounded to three decimals; full precision and predefined candidate snapshots remain local. Each group is computed separately, never pooled.

| Scheme / orientation / input | Handler n | Handler P50/P95/P99 | First draw-submit P50/P95/P99 | Draw-submit P50/P95/P99 | Terminal P50/P95/P99 |
| --- | ---: | --- | --- | --- | --- |
| full pinyin / horizontal / `app` | 750 | 3.417 / 5.257 / 6.255 | 5.335 / 7.224 / 7.513 | 4.360 / 6.335 / 7.303 | 3.874 / 5.464 / 6.393 |
| full pinyin / horizontal / `net` | 750 | 4.448 / 6.657 / 7.693 | 5.138 / 7.855 / 8.463 | 5.427 / 7.720 / 8.675 | 6.119 / 7.508 / 8.813 |
| full pinyin / horizontal / `application` | 2750 | 2.727 / 4.520 / 5.929 | 4.624 / 6.414 / 9.330 | 3.983 / 7.065 / 8.960 | 3.655 / 7.386 / 10.083 |
| full pinyin / horizontal / `wall` | 1000 | 4.180 / 7.266 / 12.158 | 5.306 / 7.717 / 11.988 | 5.271 / 8.470 / 13.367 | 5.292 / 8.617 / 13.743 |
| full pinyin / horizontal / `can` | 750 | 5.268 / 6.911 / 7.930 | 6.402 / 7.989 / 9.107 | 6.324 / 8.075 / 9.136 | 6.328 / 8.088 / 8.682 |
| full pinyin / horizontal / `an` | 500 | 3.495 / 5.202 / 6.335 | 4.690 / 7.090 / 7.883 | 4.573 / 6.367 / 7.548 | 4.381 / 5.427 / 6.212 |
| full pinyin / horizontal / `nihao` | 1250 | 4.130 / 6.130 / 6.918 | 5.334 / 7.595 / 8.284 | 5.255 / 7.250 / 8.057 | 5.256 / 7.280 / 8.199 |
| full pinyin / horizontal / `ok` | 500 | 2.949 / 4.766 / 6.010 | 4.591 / 6.616 / 7.702 | 4.006 / 6.050 / 7.225 | 2.779 / 4.157 / 4.821 |
| full pinyin / horizontal / `haha` | 1000 | 4.829 / 6.526 / 7.476 | 6.219 / 8.305 / 8.814 | 5.885 / 7.618 / 8.685 | 5.982 / 7.521 / 8.107 |
| full pinyin / horizontal / `shuiguo` | 1750 | 7.055 / 8.859 / 9.868 | 6.301 / 8.098 / 9.668 | 8.115 / 9.989 / 11.075 | 8.307 / 10.071 / 11.074 |
| full pinyin / vertical / `app` | 750 | 3.863 / 5.819 / 6.556 | 5.879 / 7.246 / 8.225 | 5.053 / 6.939 / 7.673 | 4.777 / 5.995 / 7.337 |
| full pinyin / vertical / `net` | 750 | 4.785 / 6.653 / 7.299 | 6.242 / 7.554 / 8.450 | 5.938 / 7.859 / 8.537 | 5.666 / 8.191 / 8.812 |
| full pinyin / vertical / `application` | 2750 | 4.001 / 5.589 / 6.446 | 5.509 / 6.798 / 7.873 | 5.257 / 6.937 / 7.873 | 5.544 / 7.583 / 8.193 |
| full pinyin / vertical / `wall` | 1000 | 4.648 / 6.035 / 6.989 | 5.771 / 7.049 / 8.050 | 5.783 / 7.126 / 8.065 | 5.752 / 7.348 / 8.403 |
| full pinyin / vertical / `can` | 750 | 5.908 / 7.757 / 8.499 | 6.727 / 8.887 / 9.642 | 7.003 / 8.902 / 9.642 | 7.241 / 9.014 / 9.892 |
| full pinyin / vertical / `an` | 500 | 4.142 / 6.080 / 7.028 | 5.240 / 6.985 / 7.452 | 5.177 / 7.166 / 8.219 | 5.058 / 7.525 / 8.962 |
| full pinyin / vertical / `nihao` | 1250 | 5.586 / 8.028 / 9.362 | 6.213 / 8.546 / 9.607 | 6.710 / 9.190 / 10.500 | 6.709 / 9.713 / 11.193 |
| full pinyin / vertical / `ok` | 500 | 4.077 / 8.478 / 12.645 | 5.002 / 8.726 / 9.549 | 5.212 / 9.549 / 14.016 | 5.915 / 13.648 / 14.953 |
| full pinyin / vertical / `haha` | 1000 | 5.799 / 8.481 / 11.070 | 6.204 / 9.365 / 11.864 | 6.895 / 9.677 / 12.194 | 7.662 / 9.754 / 11.622 |
| full pinyin / vertical / `shuiguo` | 1750 | 7.714 / 10.528 / 12.352 | 7.729 / 10.079 / 10.639 | 8.864 / 11.733 / 13.549 | 9.149 / 11.871 / 13.797 |
| Xiaohe / horizontal / `app` | 750 | 3.326 / 4.288 / 4.809 | 4.673 / 5.619 / 6.114 | 4.228 / 5.347 / 5.822 | 1.497 / 2.033 / 2.284 |
| Xiaohe / horizontal / `net` | 750 | 2.331 / 4.314 / 4.992 | 5.131 / 5.788 / 6.263 | 3.341 / 5.534 / 6.058 | 3.186 / 3.889 / 4.494 |
| Xiaohe / horizontal / `application` | 2750 | 1.354 / 4.165 / 6.585 | 4.745 / 7.416 / 8.358 | 3.998 / 8.413 / 10.088 | 1.870 / 6.622 / 9.813 |
| Xiaohe / horizontal / `wall` | 1000 | 3.154 / 4.689 / 4.893 | 5.284 / 5.987 / 6.192 | 4.118 / 5.892 / 6.496 | 4.166 / 6.362 / 6.797 |
| Xiaohe / horizontal / `can` | 750 | 2.197 / 5.867 / 6.138 | 6.116 / 7.080 / 7.441 | 3.104 / 6.889 / 7.196 | 3.042 / 3.631 / 4.052 |
| Xiaohe / horizontal / `an` | 500 | 3.306 / 4.392 / 4.852 | 4.476 / 5.680 / 6.419 | 4.320 / 5.491 / 5.932 | 3.985 / 4.951 / 5.302 |
| Xiaohe / horizontal / `nihc` | 1000 | 3.494 / 5.147 / 6.356 | 5.288 / 6.831 / 7.916 | 4.555 / 6.363 / 7.441 | 4.400 / 6.082 / 7.054 |
| Xiaohe / horizontal / `ok` | 500 | 3.174 / 5.215 / 6.027 | 4.340 / 6.453 / 7.326 | 4.195 / 6.172 / 7.080 | 3.934 / 5.738 / 6.393 |
| Xiaohe / horizontal / `haha` | 1000 | 2.033 / 7.017 / 8.068 | 6.993 / 9.074 / 10.430 | 3.144 / 8.230 / 9.171 | 3.817 / 7.129 / 8.952 |
| Xiaohe / horizontal / `uvgo` | 1000 | 3.250 / 5.974 / 7.017 | 6.162 / 7.972 / 8.916 | 4.354 / 7.106 / 8.070 | 3.957 / 6.120 / 6.835 |
| Xiaohe / vertical / `app` | 750 | 3.441 / 5.488 / 7.307 | 4.523 / 6.289 / 7.654 | 4.520 / 6.599 / 8.581 | 1.684 / 4.470 / 6.929 |
| Xiaohe / vertical / `net` | 750 | 4.200 / 7.661 / 12.981 | 5.592 / 9.051 / 11.140 | 5.296 / 8.744 / 14.160 | 4.857 / 8.701 / 14.359 |
| Xiaohe / vertical / `application` | 2750 | 2.541 / 4.698 / 6.142 | 5.024 / 6.805 / 7.512 | 3.156 / 5.714 / 7.183 | 2.388 / 3.772 / 6.267 |
| Xiaohe / vertical / `wall` | 1000 | 4.140 / 6.791 / 8.466 | 6.040 / 8.797 / 12.673 | 5.263 / 7.974 / 9.716 | 5.018 / 7.470 / 8.080 |
| Xiaohe / vertical / `can` | 750 | 4.989 / 7.734 / 12.779 | 6.772 / 9.254 / 16.414 | 6.128 / 8.878 / 14.062 | 5.069 / 8.114 / 14.062 |
| Xiaohe / vertical / `an` | 500 | 3.732 / 7.892 / 19.735 | 4.664 / 10.056 / 22.726 | 4.803 / 9.113 / 22.541 | 4.962 / 9.113 / 21.093 |
| Xiaohe / vertical / `nihc` | 1000 | 4.243 / 8.984 / 9.528 | 5.998 / 10.586 / 10.912 | 5.365 / 10.085 / 10.655 | 5.623 / 6.998 / 8.126 |
| Xiaohe / vertical / `ok` | 500 | 3.412 / 4.715 / 5.369 | 4.420 / 5.807 / 6.266 | 4.466 / 5.768 / 6.449 | 4.546 / 5.707 / 7.604 |
| Xiaohe / vertical / `haha` | 1000 | 4.622 / 8.209 / 9.000 | 7.379 / 10.032 / 10.719 | 5.786 / 9.307 / 10.206 | 5.181 / 7.757 / 9.465 |
| Xiaohe / vertical / `uvgo` | 1000 | 4.575 / 8.560 / 9.158 | 6.581 / 7.927 / 10.488 | 5.723 / 9.677 / 10.301 | 5.075 / 6.433 / 7.795 |

## Ordinary regression and focused review

All model/final/replay/performance opt-ins were removed for ordinary regressions. Commands and per-command exit files are local in `regression-commands.json` and corresponding logs.

- Guarded `cargo fmt --all --check`: exit 0.
- Guarded `cargo clippy --all-targets --all-features --locked --offline -- -D warnings`: exit 0.
- Guarded `cargo test --workspace --locked --offline`: exit 0; 2,215 passed, zero failed, seven ignored across 146 result summaries, including doc-test summaries.
- Ordinary `swift test --package-path apple/macos --disable-automatic-resolution`: exit 0 both before and after the getter repair. The post-repair run reports XCTest 1,551 tests including 27 skipped, zero failures (1,524 passed), plus Swift Testing summaries reporting 490 tests across 19 executables and eight explicit skip lines. Swift Testing reported totals are not added to skip counts to invent a combined passed count. See `postrepair-swift-tests.log` and `postrepair-swift-summary.json`. The final post-UI full rerun also exited 0 with the same totals; `final-ordinary-swift-summary.json` and its command/log retain the current result.
- The eight named Swift Testing skips are `actualPinnedModelPackagePassesWithoutInference` (ordinary run only; its separate real-resource run passed), `selectionPreferenceScenarios`, `offlineCopyVerifiesManifestAndRejectsCorruption`, `nativeColdLoadDistribution`, `sealedFinalExportsProductionScoresOnce`, `nativeScoringArmDistributions`, `calibrationReplayUsesProductionScorer` and `pinnedNativeGraphScoresBothArmsAndAlignsSources`. The 27 XCTest skips include explicit GUI/performance, configured-provider/live/model-authorization and isolated real-FFI fixture gates; the failed historical UI run and corrected passing final opt-in run are separately reported above.
- `bash apple/macos/Scripts/test-build-install-gates.sh`: exit 0, 27 passed, zero failures. Its temporary installation fixtures do not target the real installed app; original `/tmp` guards already existed. Rust/shell validations preceded the Swift getter repair; the only production diff is that getter's conditional availability, with no Rust, shell or packaging-policy change, so these checks were not redundantly rerun.
- Focused independent review: **approved within the agreed pre-merge scope**, with no blocking finding. Pi-native `coding-reviewer`, model `88api/gpt-6.1-sol`, run `fe58a4ef-46a4-4971-ac8c-a59fa74fb8c7`, reviewed the four-file diff and relevant approved mixed-input specification. One non-blocking stale installation-authorization phrase in the plan was corrected. Local artifact `final-independent-review.md` SHA-256: `8e41c657e3b41a185cbc4b1a0f4b3e6a245bf2b8bd7b247a27f2c4faf6938359`; metadata: `final-independent-review.json`. The reviewer did not rerun tests and explicitly retained performance/live-acceptance limitations. Historical four timeouts, one model-access rejection and one later synchronous timeout remain recorded; none was treated as approval.

## Frozen evaluation protection

The four frozen files are identity checks only; final inference/bootstrap/scorer calibration were not rerun:

| File under `docs/eval` | SHA-256 |
| --- | --- |
| `2026-11-10-local-context-reranker.json` | `71fd787f25dc076d25bc88506e4b84723367fc571288c822731db207a84b8fdd` |
| `2026-11-10-local-context-reranker-manifest.json` | `a230cc61c15938919bb4d5d336ad5fee136a7df269d95141c8b213036e735a87` |
| `2026-11-10-local-context-reranker-final.json` | `1bae677058b81f3032752599d040420a09b7f195c1ec02c60fdeea0c224fa351` |
| `2026-11-10-local-context-reranker-final-manifest.json` | `d323409add6827e55a73551e87c7ad9e4ad49bf19b93e75aa86e8994e708f10a` |

## Environment and future live gate

Machine: Mac15,10, Apple M3 Max, 36 GiB RAM; macOS 27.2.1; Swift 6.4.2 (`swiftlang-6.4.2.1.9`, target `arm64-apple-macosx27.2.0`); Rust 1.99.1 (`58cf8f9c3`, 2026-10-13). Original build/test logs are local.

Read-only inspection found the existing app at `/Library/Input Methods/Lingxi.app`; `~/Library/Input Methods/Lingxi.app` is absent. The development script defaults to the latter, so a future live procedure must explicitly select the existing system installation path and avoid creating a duplicate input source. No installed app, user configuration or input-source registration was changed here.

The user subsequently authorized this sequence explicitly: close todos #3/#4/#8/#9, merge locally to main, build on main, install to `/Library/Input Methods/Lingxi.app`, and clean old app/caches. Handler optimization is outside the chosen acceptance-plan scope. Integration and installation remain gated by actual independent review and fresh clean-main build verification. Preserve an external verified backup of the old app before replacement; rollback restores that backup to the same system path. Installation needs macOS administrator authorization; no password is read or logged. Clean only identified Lingxi app duplicates and disposable caches; retain configuration, user dictionaries, evidence and rollback backup. Refresh the existing app registration and restart its old process as needed. This pre-merge report does not assert those later operations have already occurred, and the dirty development bundle above must not be used as the installable receipt.

After separate installation and measurement authorization, the live matrix still needs AI-off/L2-off/local-enabled/model-missing cases; full pinyin and Xiaohe; rapid cancellation/stale generation; provider/config/focus/privacy allow→sensitive→allow transitions; candidate freeze/manual choice/undo; original non-sensitive diagnostic inputs for 起床→la and the 参考→shili negative boundary. These diagnostics do not replace or rerun the frozen 163-case evaluation. Agree on sample counts, context/candidate boundaries, handler/L1-first-visible/L2-final-visible P50/P95/P99 and an attributable memory method before measuring.

At this pre-merge checkpoint, production changes are limited to the voice getter's compilation guard; the existing UI harness has corrected mixed-input assertions. No new copy/hash test framework, frozen inference, calibration or bootstrap was added or rerun. No push or publication is authorized. Live IMK/L2-final-visible latency, model-only memory and broader product performance remain unaccepted. Preserve the worktree and raw local evidence for traceability; record later main build/install/backup identities separately.
