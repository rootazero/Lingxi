# Keyboard L1 candidate ranking validation

Date: 2026-11-04
Branch/worktree: `keyboard-ranking`
Base: `origin/main` at `f5a946e1`

This document records Task 5 validation for the approved unified `CandidateEvidence` ranking implementation. The validation scope is L1 candidate ranking, real dictionary behavior, FFI latency, dead-code review, and documentation. No comparator policy, rescue comparator, protocol/public FFI layout, or L2/L3/L4/voice/provider behavior was changed.

## Real resource and ranking probes

All real-resource probes used:

```text
/Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx
SHA-256: 31d530c19534491850ae8ffe4d635bea3a13b57562f2986a8c549d942e51fe7a
```

The exact quanpin CLI commands were:

```text
cargo run -q -p cli -- query shiyi --dict /Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx --scheme quanpin --limit 20 --explain
cargo run -q -p cli -- query zuheci --dict /Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx --scheme quanpin --limit 20 --explain
```

The commands passed. Exact output for `shiyi`:

```text
preedit: shiyi
1. 是以  [5 keys]
2. 十一  [5 keys]
3. 事宜  [5 keys]
4. 食邑  [5 keys]
5. 施以  [5 keys]
6. 时已  [5 keys]
7. 诗意  [5 keys]
8. 失忆  [5 keys]
9. 适宜  [5 keys]
10. 失意  [5 keys]
11. 示意  [5 keys]
12. 释义  [5 keys]
13. 拾遗  [5 keys]
14. 饰以  [5 keys]
15. 使役  [5 keys]
16. 十亿  [5 keys]
17. 世遗  [5 keys]
18. 释疑  [5 keys]
19. 时宜  [5 keys]
20. 时移  [5 keys]
...
explain:
  是  [0..3]  unigram -5.17  spelling 0.00  transition -5.25  total -5.25
  一  [3..5]  unigram -7.65  spelling 0.00  transition -6.64  total -11.90
losers:
  是伊  -12.93
  是义  -13.07
  是以  -13.84
  十一  -14.82
  事宜  -14.84
```

This is the measured corrected ranking behavior: `是以` is first even though the explain trace's segmented `是` + `一` path has the higher raw lattice score. The correction is evidence based and uses the unified comparator.

Exact output for `zuheci`:

```text
preedit: zu he ci
1. 组合此  [6 keys]
2. 组合次  [6 keys]
3. 组合茨  [6 keys]
4. 组合  [4 keys]
5. 组  [2 keys]
6. 族  [2 keys]
7. 祖  [2 keys]
8. 足  [2 keys]
9. 租  [2 keys]
10. 卒  [2 keys]
11. 阻  [2 keys]
12. 镞  [2 keys]
13. 诅  [2 keys]
14. 俎  [2 keys]
15. 菹  [2 keys]
16. 崒  [2 keys]
17. 爼  [2 keys]
18. 葅  [2 keys]
19. 珇  [2 keys]
20. 㰵  [2 keys]
...
explain:
  组合  [0..4]  unigram -9.62  spelling 0.00  transition -13.62  total -13.62
  此  [4..6]  unigram -8.33  spelling 0.00  transition -12.33  total -25.95
losers:
  组合次  -26.07
  组合茨  -26.85
  组合兹  -27.22
  组合赐  -27.90
  组合词  -27.95
```

`zuheci` remains resource scored: `组合此` is first and `组合词` is not promoted. This is an observed resource/model limitation, not a comparator failure and not a reason to add a rescue path.

## FFI latency probe

The example source was inspected at `core/crates/ffi/examples/installed_dictionary_latency.rs`. Its documented usage is:

```text
LINGXI_INSTALLED_DICT=/path/to/base.lx cargo run --release -p ffi --example installed_dictionary_latency -- [--dict PATH] [--warmup 200] [--samples 2000] [--init-rounds 5] [--page-size 9] [--english PATH] [--emoji PATH]
```

The requested help invocation was run with the Cargo memory guard:

```text
cargo run -q -p ffi --example installed_dictionary_latency -- --help
```

It exited with status 1 because this example has no `--help` flag:

```text
INSTDICT_LATENCY_ERROR {"message":"未知参数 --help"}
```

The documented real-resource run was:

```text
cargo run --release -q -p ffi --example installed_dictionary_latency -- --dict /Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx --warmup 200 --samples 2000 --init-rounds 5 --page-size 9
```

It passed with `version:1`, `quantile:nearest-rank`, `units:ns`, `warmup:200`, `samples:2000`, `init_rounds:5`, and the base SHA-256 above. The probe measures Rust FFI calls on the calling thread, including `lx_host_create`, `lx_host_process` for character/backspace/page movement, and `lx_host_query_slice`. It excludes AppKit/Swift, event delivery, candidate-panel rendering, process launch, cloud/network, local AI, keyboard hardware, and end-to-end visible latency. The enhanced section was skipped because no `--english` or `--emoji` argument was supplied, and the run ended with `INSTDICT_LATENCY_DONE {"status":"ok"}`.

All latency values below are nanoseconds, nearest-rank quantiles, with 2,000 measured samples after 200 warmup samples. `page_candidates` was 9 for the listed cases.

| Scheme/case | Operation | P50 | P95 | P99 | Total candidates |
| --- | --- | ---: | ---: | ---: | ---: |
| quanpin `组织` / `zuzhi` | `key_backspace` | 2,625,666 | 2,797,500 | 2,859,959 | 3,964 |
| quanpin `组织` / `zuzhi` | `l1_first_page_query` | 333 | 709 | 2,833 | 3,964 |
| quanpin `组织` / `zuzhi` | `l1_next_page_nav` | 500 | 875 | 1,250 | 3,964 |
| quanpin `飞翔` / `feixiang` | `key_tail_char` | 1,203,625 | 1,294,250 | 1,333,542 | 1,336 |
| quanpin `飞翔` / `feixiang` | `typing_full` | 8,577,625 | 9,020,167 | 9,123,000 | 1,336 |
| quanpin `飞翔` / `feixiang` | `key_backspace` | 939,708 | 1,004,416 | 1,045,375 | 1,336 |
| quanpin `飞翔` / `feixiang` | `l1_first_page_query` | 291 | 583 | 958 | 1,336 |
| sogou `飞翔` / `fzxd` | `key_tail_char` | 265,208 | 294,459 | 306,417 | 175 |
| sogou `飞翔` / `fzxd` | `l1_first_page_query` | 209 | 334 | 584 | 175 |
| sogou `组织` / `zuvi` | `key_tail_char` | 249,375 | 278,708 | 294,875 | 109 |
| sogou `组织` / `zuvi` | `l1_first_page_query` | 209 | 375 | 625 | 109 |

## Performance target interpretation

The project acceptance targets are key handling P95 ≤5 ms, first visible L1 candidate P95 ≤20 ms, and local L2 apply P95 ≤2 ms. These thresholds are separate from the example's raw FFI operation timings.

The measured single-operation key cases are below the 5 ms key-handling target at P95: `key_backspace` is 2.7975 ms for the largest quanpin case, 1.004416 ms for the other quanpin case, and below 0.3 ms for the listed shuangpin cases; `key_tail_char` is 1.29425 ms for the largest quanpin case and below 0.3 ms for the listed shuangpin cases. `l1_first_page_query` is below 1 ms P95 in every listed case, but it measures the Rust candidate query only.

`typing_full` is an aggregate sequence measurement, not a single key event: its P95 is 9.020167 ms for the `飞翔` quanpin fixture. It must not be treated as a key-handling P95 failure or as a single-key latency claim.

The example excludes AppKit, keyboard event delivery, candidate-panel rendering, and process-level scheduling. Therefore first visible L1 latency cannot be established from `l1_first_page_query`, and no ≤20 ms visible-L1 pass claim is made. L2 prepare/install and local L2 apply are not exposed by this probe and remain unmeasured; no ≤2 ms L2 pass claim is made.
## Checks and tests

Every Cargo command in this validation was preceded by a `vm_stat` memory check using free + inactive + speculative pages, with a 4 GiB threshold. The observed pre-command values were above the threshold; no wait/recheck was needed.

From `core`:

```text
cargo fmt --check
PASS (no output)

cargo check -p engine -p ffi -p cli
PASS (no output)
```

Previously completed Task 4 verification, retained as the integration baseline:

```text
cargo test -p engine --no-fail-fast
PASS: 445 passed, 0 failed, 1 ignored across lib and integration targets
  lib target: 263 passed, 0 failed, 0 ignored
  candidate_ranking integration: 7 passed
cargo test -p engine --test candidate_ranking --no-fail-fast
PASS: 7 passed
cargo test -p ffi --test real_resources --no-fail-fast
PASS: 8 passed
cargo test -p ffi host::l2 --no-fail-fast
PASS: 75 passed, 0 failed
cargo fmt --all -- --check
PASS
git diff --check
PASS
```

From the worktree root, the required canonical command was attempted after the package checks:

```text
bun run check
```

It could not run because this repository has no `check` script at the root:

```text
error: Script not found "check"
```

This is an environment/repository-script limitation, not a source check failure. No replacement root script was invented.

## Cleanup review

No additional source cleanup was made in Task 5. The following obsolete sentence-first structures were already absent from `core/crates/engine/src/candidates/assemble.rs`: `CandidateSource`, `CandidatePool`, `OrderedCandidates`, `assemble_sources`, and `taken`.

The following current helpers were inspected and retained because they are live: `compare_evidence`, `sort_and_dedupe`, `ResourcePolicy`, `sort_and_place_resources`, and `full_span_chinese` in `core/crates/engine/src/candidates/evidence.rs`. The implementation intentionally has two different resource stages: initial resource insertion during source assembly in `assemble.rs`, followed by exactly one final `sort_and_place_resources` pass after personal enrichment in `engine.rs`. The latter is required because personal evidence is added after assembly and must still enter the final global sort/dedup boundary. The final stage is covered by the assembly resource-placement tests and mixed-input L2 Raw-preedit tests; it must not be removed or treated as a duplicate final pass. No dead imports, dead helpers, obsolete sentence-first path, or stale ranking comments were confirmed. No focused cleanup test was needed because no cleanup change was made.

## Measured and unmeasured claims / residual risks

Measured here:

- Real `base.lx` SHA-256 and the exact `shiyi`/`zuheci` candidate outputs and explain traces.
- Rust FFI L1 operation distributions for the listed quanpin and shuangpin cases, using 2,000 samples and nearest-rank P50/P95/P99.
- `shiyi` correction and `zuheci` resource-scored ordering.
- Package formatting and type/check compilation, plus the Task 4 integration tests listed above.

Unmeasured here:

- L2 prepare/install and L2 latency, because no public FFI entry exists and the probe must not enable the AI wire proposal path.
- AppKit/Swift, keyboard event delivery, candidate panel visibility, process launch, cloud/network, local AI, keyboard hardware, and end-to-end user-visible latency.
- Root `bun run check`, because the repository has no root `check` script.
- Performance claims outside the exact real-resource cases and environment recorded by the probe.

Residual risks are limited to resource/model quality for cases such as `zuheci`, the unmeasured L2 and end-to-end paths, and the missing root Bun check script. The implementation retains the existing L2 Raw-preedit boundary and public layouts validated by Task 4.
