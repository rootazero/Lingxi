# Long-run UI latency failure verification

Date: 2026-10-27. Worktree: `/Volumes/TBU/Workspace/Lingxi/.worktrees/longrun-fix`; branch: `longrun-fix`; base HEAD: `caff04e7096e50a22f425718b8f6ed9df3f2722f` (`docs: add long-run latency failure fix prompt`).

## Root cause and harness change

The first failure was caused by the test environment having macOS secure input enabled. `SecureInputState.isSecure()` returned `true`; the real FFI returned a valid generation-1 frame with candidates and preedit, `InputController.handle` returned `true`, and `SecureInputPolicy` correctly suppressed the candidate panel and composition text. The unconditional `NSWindow`/`currentFrame` assertions therefore described an invalid measurement environment. `DisableSecureEventInput()` could not clear the state while the Remote Desktop session owned it.

The only source change is an explicit guard in `MixedInputUILatencyTests.swift`: the opt-in measurement skips with a clear reason when secure input is enabled. Production secure-input behavior is unchanged. Temporary probe and controller diagnostic output was removed. No production state-machine, Rust, FFI, candidate ordering, or trace code was changed.

## Environment and identity

- Secure input: `false` for every valid run after disconnecting the Remote Desktop session; the guard was also verified to skip with `secure=true` before that.
- OS: `macOS-27.0.1-arm64-arm-64bit-Mach-O`.
- Release FFI archive SHA-256: `2d401c1dda8b3a28793e956b02d744a9b46d094fe0d268dc8edd800c0d66fb42`.
- `seed.lx` SHA-256: `1ebb768e5e0a74b69c005c3122c2ea5b1cad2f86e174f67d627c5a5d5c4e9910`.
- `english-words.tsv` SHA-256: `4b06de5e9cb9f4158e56703ec38eedb1a85f84f949af466be57c77cf6abc3540`.
- AI provider: none; learning paused; isolated temporary configuration and learning directory.
- Matrix: quanpin/xiaohe × horizontal/vertical × app/net/application/wall/can/an/nihao-or-nihc; page size 8; horizontal width 420; 25 warmups + 250 recorded compositions; no inter-key sleeps.
- Measurement boundary: `handler_ms` through synchronous `InputController.handle`; `appkit_draw_submit_ms` includes `displayIfNeeded()` and `CATransaction.flush()`; external IMK IPC, OS event dispatch, physical display scanout, and compositor scanout are excluded.

## Reproduction and controls

Commands used for the valid measurements:

```sh
LINGXI_UI_PERF=1 LINGXI_FFI_ARCHIVE="$work/core/target/release/libffi.a" \
LINGXI_UI_PERF_DICT="$work/core/data/out/seed.lx" LINGXI_UI_PERF_ENGLISH="$work/core/data/out/english-words.tsv" \
LINGXI_UI_PERF_REPORT="$run/ui-latency.json" LINGXI_UI_PERF_SAMPLES=250 \
swift test -c release --package-path "$work/apple/macos" --filter MixedInputUILatencyTests
```

- Current default trace-disabled, 100 rounds: 28/28 groups passed, 0 failures, 116.227 seconds.
- Current default trace-disabled, 250 rounds, run 1: 28/28 groups passed, 0 failures, 239.781 seconds. Raw report: `.superpowers/sdd/longrun-fix/repro-secure-off-250-current/ui-latency.json`.
- Current default trace-disabled, 250 rounds, run 2: 28/28 groups passed, 0 failures, 249.043 seconds. Raw report: `.superpowers/sdd/longrun-fix/after-250-run-2/ui-latency.json`.
- Current trace-enabled, 100 rounds: 28/28 groups passed, 0 failures; maximum handler P95 9.9715 ms.
- Parent `7af8f6b` trace behavior, 100 rounds: 28/28 groups passed, 0 failures; maximum handler P95 8.435833 ms.
- The controls do not support a trace-caused functional regression. Trace changes the latency distribution, so trace-on values are not used as after performance evidence.

## Valid after run 1: complete per-group quantiles

| scheme | orientation | word | handler p50 | handler p95 | handler p99 | draw p50 | draw p95 | draw p99 | first p50 | first p95 | first p99 | terminal p50 | terminal p95 | terminal p99 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| quanpin | horizontal | app | 2.266417 | 6.642625 | 7.399459 | 6.460958 | 14.156208 | 15.485625 | 6.827916 | 8.725542 | 10.224375 | 11.912667 | 15.254625 | 16.637042 |
| quanpin | horizontal | net | 3.188416 | 6.286291 | 6.954542 | 5.168792 | 12.946500 | 14.456583 | 5.562084 | 7.336125 | 7.621875 | 11.132458 | 14.082291 | 14.732833 |
| quanpin | horizontal | application | 1.836167 | 5.754459 | 7.263958 | 5.492125 | 11.874292 | 14.272584 | 6.599500 | 9.248375 | 10.479250 | 5.490333 | 8.750125 | 10.057959 |
| quanpin | horizontal | wall | 3.267500 | 5.766791 | 6.275833 | 4.925167 | 12.567958 | 13.651584 | 6.244458 | 7.178250 | 7.637334 | 3.910583 | 5.638125 | 7.925000 |
| quanpin | horizontal | can | 3.686584 | 6.237667 | 6.689750 | 6.002625 | 13.437416 | 14.178583 | 6.103666 | 7.438083 | 7.882042 | 11.501917 | 13.911875 | 14.860125 |
| quanpin | horizontal | an | 3.122792 | 6.660542 | 7.305958 | 4.859958 | 7.863333 | 8.849083 | 7.171875 | 8.134417 | 9.349792 | 3.409250 | 4.925334 | 8.584292 |
| quanpin | horizontal | nihao | 2.931459 | 5.678291 | 6.099250 | 4.676791 | 12.930250 | 14.222417 | 5.893917 | 6.827291 | 7.241083 | 4.864333 | 6.791792 | 8.854125 |
| quanpin | vertical | app | 3.942792 | 6.780583 | 7.351917 | 5.507916 | 10.530917 | 11.940583 | 5.365042 | 8.155084 | 9.961583 | 6.691042 | 11.781667 | 12.404500 |
| quanpin | vertical | net | 3.953292 | 6.743167 | 7.497083 | 5.431333 | 10.420125 | 11.989750 | 5.267333 | 7.705542 | 8.433625 | 7.187208 | 11.774042 | 12.618083 |
| quanpin | vertical | application | 3.896750 | 7.058709 | 7.769667 | 5.559709 | 8.484000 | 9.230666 | 4.490041 | 7.591709 | 8.068083 | 5.982417 | 8.612208 | 9.044584 |
| quanpin | vertical | wall | 4.111250 | 6.933709 | 7.383166 | 5.444250 | 8.094292 | 8.547250 | 5.105667 | 7.811625 | 8.254041 | 5.794541 | 8.153917 | 8.406208 |
| quanpin | vertical | can | 3.847708 | 6.475375 | 7.196250 | 5.490208 | 7.861209 | 8.755750 | 5.873958 | 7.695792 | 8.120500 | 4.868125 | 7.960584 | 8.854042 |
| quanpin | vertical | an | 3.069833 | 6.994250 | 7.546417 | 4.775416 | 8.134291 | 8.565208 | 7.164500 | 8.292541 | 8.666125 | 3.889584 | 4.588125 | 8.178792 |
| quanpin | vertical | nihao | 3.526084 | 7.314375 | 7.985167 | 5.179583 | 8.526583 | 9.286834 | 5.896334 | 8.698208 | 9.126000 | 4.947458 | 8.186375 | 8.925292 |
| xiaohe | horizontal | app | 0.900084 | 7.301000 | 8.460834 | 7.219417 | 14.550792 | 16.635709 | 7.573250 | 10.116417 | 11.244750 | 12.196333 | 16.237375 | 18.161917 |
| xiaohe | horizontal | net | 1.521416 | 6.999167 | 8.334750 | 6.777792 | 14.279958 | 15.972583 | 7.036917 | 9.760709 | 11.272625 | 12.605167 | 15.601166 | 16.824750 |
| xiaohe | horizontal | application | 0.996417 | 6.064125 | 7.910875 | 5.008917 | 11.740834 | 14.612750 | 7.669083 | 10.427917 | 13.730833 | 5.012625 | 10.188458 | 11.516041 |
| xiaohe | horizontal | wall | 2.144458 | 6.287209 | 8.131834 | 4.896250 | 13.046083 | 15.091583 | 6.105208 | 8.987875 | 14.347625 | 3.015625 | 6.566792 | 8.874833 |
| xiaohe | horizontal | can | 1.376584 | 7.545500 | 9.240292 | 6.488458 | 15.240542 | 16.445667 | 6.838208 | 10.612084 | 13.614959 | 12.961916 | 16.192250 | 16.991542 |
| xiaohe | horizontal | an | 3.939042 | 7.475541 | 8.065041 | 5.387291 | 8.868459 | 10.038750 | 6.317833 | 9.219083 | 10.718417 | 3.229167 | 6.197042 | 8.689250 |
| xiaohe | horizontal | nihc | 2.608625 | 5.878125 | 7.802666 | 4.497750 | 13.990042 | 14.941750 | 5.722125 | 8.680167 | 9.954709 | 3.485166 | 6.358750 | 10.466291 |
| xiaohe | vertical | app | 1.073834 | 4.576291 | 5.020083 | 1.575666 | 5.830541 | 6.387667 | 5.191333 | 6.181458 | 6.557000 | 1.362250 | 3.671709 | 5.223958 |
| xiaohe | vertical | net | 3.184958 | 6.359333 | 7.014583 | 4.488375 | 7.533625 | 8.526458 | 5.268583 | 7.611375 | 8.259375 | 4.909042 | 7.991084 | 8.840542 |
| xiaohe | vertical | application | 1.288250 | 6.082375 | 9.316250 | 2.295000 | 14.517500 | 16.776417 | 7.619667 | 13.818584 | 15.956125 | 1.967125 | 5.297333 | 6.313167 |
| xiaohe | vertical | wall | 4.259792 | 6.290666 | 6.830833 | 5.729791 | 7.676417 | 8.406167 | 5.929625 | 7.857334 | 8.368625 | 5.936000 | 7.676417 | 8.112000 |
| xiaohe | vertical | can | 3.362833 | 5.288417 | 5.955500 | 4.566708 | 6.631167 | 7.383875 | 5.996042 | 7.032250 | 7.423459 | 4.366250 | 6.348750 | 7.382750 |
| xiaohe | vertical | an | 3.204000 | 6.024041 | 6.424709 | 4.838500 | 7.159708 | 7.543292 | 5.725166 | 7.358167 | 7.617125 | 3.853292 | 5.405083 | 6.695167 |
| xiaohe | vertical | nihc | 3.887875 | 6.758333 | 7.637542 | 5.342167 | 7.947958 | 9.023333 | 5.690458 | 8.127125 | 9.377792 | 5.867208 | 7.833708 | 8.317958 |

## Valid after run 2: complete per-group quantiles

| scheme | orientation | word | handler p50 | handler p95 | handler p99 | draw p50 | draw p95 | draw p99 | first p50 | first p95 | first p99 | terminal p50 | terminal p95 | terminal p99 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| quanpin | horizontal | app | 2.414875 | 5.103125 | 6.982625 | 5.297833 | 11.921875 | 13.895291 | 4.854958 | 7.463000 | 13.601083 | 8.425875 | 12.967708 | 15.423625 |
| quanpin | horizontal | net | 3.076542 | 5.346208 | 6.470542 | 5.498792 | 9.544875 | 11.597917 | 4.423042 | 6.463500 | 7.490167 | 7.569709 | 10.976084 | 12.798208 |
| quanpin | horizontal | application | 1.848583 | 5.336458 | 7.944834 | 4.674000 | 15.099833 | 16.629625 | 5.081792 | 11.454542 | 13.452708 | 5.134125 | 15.211834 | 16.629625 |
| quanpin | horizontal | wall | 2.977583 | 5.377625 | 6.347500 | 4.510250 | 12.232875 | 13.451584 | 4.376417 | 11.854958 | 12.297250 | 3.794416 | 6.684500 | 8.350833 |
| quanpin | horizontal | can | 3.181917 | 5.803292 | 6.579041 | 5.892583 | 9.039875 | 11.432416 | 4.339208 | 5.327542 | 6.254625 | 7.422500 | 10.947125 | 11.915500 |
| quanpin | horizontal | an | 2.708875 | 4.429083 | 5.513042 | 3.917833 | 10.453625 | 11.151333 | 5.067292 | 10.786292 | 11.397958 | 3.203875 | 5.400833 | 6.176083 |
| quanpin | horizontal | nihao | 2.984666 | 5.819833 | 6.421500 | 4.964791 | 13.629084 | 14.842458 | 4.273833 | 11.229000 | 11.705625 | 6.320250 | 14.732416 | 15.362833 |
| quanpin | vertical | app | 3.094292 | 6.797666 | 7.398875 | 5.894084 | 8.201458 | 8.870542 | 3.952958 | 4.491875 | 4.826750 | 6.319208 | 8.562875 | 9.552042 |
| quanpin | vertical | net | 3.134917 | 6.899916 | 7.463542 | 5.890000 | 8.329125 | 8.908250 | 4.001333 | 4.478459 | 4.845750 | 6.207500 | 8.592458 | 9.165875 |
| quanpin | vertical | application | 4.343708 | 6.936333 | 7.510459 | 6.014834 | 8.430875 | 9.087583 | 3.960291 | 7.326250 | 8.264584 | 6.284042 | 8.778542 | 9.159209 |
| quanpin | vertical | wall | 3.632833 | 6.527166 | 7.712417 | 5.309458 | 7.967000 | 9.057792 | 4.199209 | 6.117166 | 7.865125 | 4.879333 | 7.593541 | 9.017167 |
| quanpin | vertical | can | 4.107958 | 7.104166 | 7.568083 | 5.735083 | 8.334375 | 8.835208 | 4.439583 | 5.402625 | 8.149250 | 6.147583 | 8.491750 | 8.914625 |
| quanpin | vertical | an | 4.459083 | 6.355917 | 7.180084 | 5.592500 | 7.619709 | 8.342708 | 5.316209 | 7.478209 | 8.272875 | 5.667125 | 7.740000 | 8.754292 |
| quanpin | vertical | nihao | 3.520292 | 6.766250 | 7.516250 | 4.981833 | 8.069416 | 8.872667 | 4.013041 | 6.419084 | 7.680458 | 5.394250 | 8.134542 | 8.844334 |
| xiaohe | horizontal | app | 1.335625 | 10.500291 | 12.351167 | 6.853625 | 14.661125 | 17.006042 | 8.454583 | 14.816833 | 17.050042 | 10.040250 | 15.556792 | 17.392125 |
| xiaohe | horizontal | net | 2.020208 | 9.050417 | 11.384041 | 6.016417 | 13.943708 | 16.428666 | 7.229167 | 13.690166 | 15.241292 | 8.398166 | 15.336833 | 19.700917 |
| xiaohe | horizontal | application | 1.710125 | 8.647250 | 12.038875 | 7.030416 | 15.709083 | 18.049208 | 11.438209 | 16.170958 | 18.689584 | 7.795083 | 12.335875 | 16.553750 |
| xiaohe | horizontal | wall | 2.305125 | 6.338542 | 9.823333 | 5.058500 | 13.487792 | 15.617833 | 7.071417 | 11.787958 | 12.263250 | 3.205625 | 9.136458 | 11.615417 |
| xiaohe | horizontal | can | 1.631666 | 10.615500 | 11.948708 | 6.520292 | 14.050000 | 15.791250 | 8.432208 | 14.074875 | 15.051083 | 9.609667 | 15.063958 | 16.375208 |
| xiaohe | horizontal | an | 3.219500 | 5.256333 | 5.914042 | 4.390541 | 6.596334 | 7.630750 | 4.705875 | 6.913458 | 8.527250 | 3.469750 | 6.271292 | 7.050500 |
| xiaohe | horizontal | nihc | 2.789250 | 5.683542 | 8.376417 | 4.761667 | 13.182125 | 14.613209 | 4.855000 | 11.648042 | 12.463666 | 3.678667 | 8.295792 | 8.747417 |
| xiaohe | vertical | app | 2.553209 | 5.117750 | 8.150750 | 3.064000 | 6.772542 | 9.570625 | 4.300500 | 9.156000 | 11.780375 | 2.034375 | 3.805792 | 4.118792 |
| xiaohe | vertical | net | 3.113917 | 5.133417 | 6.660209 | 4.415834 | 6.379292 | 7.941583 | 4.392583 | 6.082167 | 8.262125 | 4.396500 | 6.640583 | 8.577042 |
| xiaohe | vertical | application | 1.289209 | 5.533167 | 8.714167 | 2.143458 | 13.090166 | 14.744667 | 6.842916 | 12.817042 | 14.783500 | 2.026291 | 5.431250 | 9.720917 |
| xiaohe | vertical | wall | 3.241458 | 6.495333 | 7.196500 | 4.671250 | 7.849375 | 8.547416 | 4.247500 | 5.806083 | 7.021334 | 4.500625 | 7.966708 | 8.547416 |
| xiaohe | vertical | can | 2.916958 | 4.325333 | 5.033417 | 3.979000 | 5.367708 | 6.262709 | 4.175334 | 5.243583 | 6.185792 | 3.350084 | 5.428208 | 6.000833 |
| xiaohe | vertical | an | 3.162417 | 6.680250 | 7.060959 | 4.386584 | 7.650750 | 8.039291 | 4.050875 | 5.710708 | 6.581750 | 4.826584 | 7.854583 | 8.181042 |
| xiaohe | vertical | nihc | 3.025791 | 6.688583 | 7.310000 | 4.354292 | 7.967666 | 8.534334 | 4.025625 | 5.521375 | 5.996459 | 4.457417 | 8.060041 | 8.603500 |

## Threshold result

For `after-250-run-1`, the maximum group values were:

- `handler_ms` P95: `7.545500 ms` at `xiaohe/horizontal/can`; target ≤ 5 ms.
- `appkit_draw_submit_ms` P95: `15.240542 ms` at `xiaohe/horizontal/can`; target ≤ 20 ms.
- First-candidate P95: `13.818584 ms` at `xiaohe/vertical/application`.
- Terminal P95: `16.237375 ms` at `xiaohe/horizontal/app`.

For `after-250-run-2`, the maximum group values were:

- `handler_ms` P95: `10.615500 ms` at `xiaohe/horizontal/can`; target ≤ 5 ms.
- `appkit_draw_submit_ms` P95: `15.709083 ms` at `xiaohe/horizontal/application`; target ≤ 20 ms.
- First-candidate P95: `16.170958 ms` at `xiaohe/horizontal/application`.
- Terminal P95: `15.556792 ms` at `xiaohe/horizontal/app`.

Both complete after runs are functionally valid: all 28 groups completed, every sampled key was consumed, and the expected Chinese-first/raw-key English fallback semantics passed. The `appkit_draw_submit_ms` P95 target was met in both runs. The `handler_ms` P95 target was not met: the worst group was 7.545500 ms in run 1 and 10.615500 ms in run 2. These are honest results for the stated measurement boundary and do not establish whole-device typing latency.

## Remaining risk

The original long-run assertion failures were not reproduced once secure input was disabled, so there is no evidence here for a production state-machine or `088c6cf` trace regression. The measurement remains sensitive to macOS graphical-session state; future runs must record `SecureInputState.isSecure() == false` before accepting data. External IMK IPC, system event delivery, and physical display scanout remain unmeasured.
