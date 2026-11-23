# Task 17 pathological-v2 gate analysis (A/A + 7 A/B rounds)

**Overall verdict: BLOCKED** — 22 FAIL, 0 unresolved.

Reproduce with:

```bash
python3 docs/eval/analyze_shuangpin_pathological_v2.py \
  --dir .gstack/baseline/pathological-v2 \
  --markdown docs/eval/2026-11-23-task17-pathological-v2-analysis.md
```

## Input identity and environment

- Source commit: `0024f0c876efaf2f4a929fb3107a9b43770c5b52`.
- Working tree at analysis time was not clean (the analyzer, its result and reports are the scoped changes):

```
  M docs/eval/2026-11-22-shuangpin-correctness-performance.md
  ?? docs/eval/2026-11-23-task17-pathological-v2-analysis.md
  ?? docs/eval/2026-11-23-task17-pathological-v2-capture-sha256.txt
  ?? docs/eval/analyze_shuangpin_pathological_v2.py
  ?? docs/eval/test_analyze_shuangpin_pathological_v2.py
```
- Captures: 21 = 7 A/A (`aa-a1`..`aa-a7`, probe-main) + 7 A/B rounds (`round-N-main`, `round-N-branch`).
- Capture SHA256 manifest: `docs/eval/2026-11-23-task17-pathological-v2-capture-sha256.txt` (21 entries, one per capture).
- Dictionary: `/Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx` size 53270120 bytes, sha256 `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef`.
- Machine: Mac15,10 / Apple M3 Max / 14 logical CPUs; macOS 27.2.1 (26B131); rustc 1.99.1 (58cf8f9c3 2026-10-13); profile release, debug_assertions False.
- Probe protocol: version 3, abi 1, mode `pathological`, quantile `nearest-rank`, warmup 200, samples 2000, init rounds 5, page size 9, query batch 64.
- Pathological scope: production candidate cap 48, 21 acceptance identities, metrics ['key48_candidate_generation', 'l1_first_page_query'].
- Display scope: projection only, 28 identities, 4 cases x 7 schemes, cap/page independent.
- Probe binary identities (`binaries.sha256`):

```
ab8ecbba54b953891d3c4e8ae2a89cf1955a9eca1f5597cd29af25639f175139  probe-main
6033ac82e414e15b5e0d95b52ac2a79690bc6596360c801d66ed11d444d1e896  probe-branch
```

## Validation

All 21 captures passed strict parsing and identity checks: exact record counts, 21 accepted 48-key identities with raw readback / rejected 49th key / raw Enter readback, 42 gated pathological operations plus 2 `empty_composition` smoke operations, 28 display operations, exact scheme codes, keys, cap 48, warmup 200, samples 2000, nearest-rank quantiles, monotone quantiles, page/has_more bounds, zero proof, skip and DONE records. Static payloads are byte-identical across all 21 captures (INIT compared without its informational `each_ms`). Duplicate, missing, malformed, ordinary-record and cross-capture setting mismatches are rejected.

## Gate result summary

- Gated identities: **70** (42 pathological metric + 28 display).
- PASS: **48**
- FAIL: **22**
- BLOCKED/unresolved: **0**
- Worst failing relative P95 regression: `display_projection/jiajia/separators` +67.20% (gate 10.16%).
- Largest passing relative P95 regression: `key48_candidate_generation/ziranma/valid_repeated_syllables` +5.58% (gate 5.88%).

### Failures and unresolved identities

| metric | scheme | case | main P95 ns | branch P95 ns | reg% | A/A noise% | gate% | verdict | reason |
|---|---|---|---:|---:|---:|---:|---:|---|---|
| key48_candidate_generation | xiaohe | repeated_separators | 250250 | 287708 | +14.97 | 2.96 | 5.00 | FAIL | relative P95 regression +14.97% > gate 5.00% |
| l1_first_page_query | xiaohe | repeated_separators | 244 | 290 | +18.85 | 3.93 | 5.00 | FAIL | relative P95 regression +18.85% > gate 5.00% |
| key48_candidate_generation | ziranma | invalid_exact_pair | 331083 | 348542 | +5.27 | 3.65 | 5.00 | FAIL | relative P95 regression +5.27% > gate 5.00% |
| key48_candidate_generation | ziranma | repeated_separators | 257250 | 283583 | +10.24 | 5.03 | 5.03 | FAIL | relative P95 regression +10.24% > gate 5.03% |
| l1_first_page_query | ziranma | repeated_separators | 242 | 287 | +18.60 | 7.16 | 7.16 | FAIL | relative P95 regression +18.60% > gate 7.16% |
| key48_candidate_generation | microsoft | repeated_separators | 247750 | 284875 | +14.98 | 4.58 | 5.00 | FAIL | relative P95 regression +14.98% > gate 5.00% |
| l1_first_page_query | microsoft | repeated_separators | 244 | 292 | +19.67 | 4.36 | 5.00 | FAIL | relative P95 regression +19.67% > gate 5.00% |
| key48_candidate_generation | sogou | repeated_separators | 256833 | 277000 | +7.85 | 5.12 | 5.12 | FAIL | relative P95 regression +7.85% > gate 5.12% |
| l1_first_page_query | sogou | repeated_separators | 248 | 292 | +17.74 | 3.67 | 5.00 | FAIL | relative P95 regression +17.74% > gate 5.00% |
| key48_candidate_generation | abc | repeated_separators | 368833 | 394666 | +7.00 | 1.52 | 5.00 | FAIL | relative P95 regression +7.00% > gate 5.00% |
| l1_first_page_query | abc | repeated_separators | 246 | 289 | +17.48 | 3.29 | 5.00 | FAIL | relative P95 regression +17.48% > gate 5.00% |
| key48_candidate_generation | jiajia | repeated_separators | 284167 | 309750 | +9.00 | 4.71 | 5.00 | FAIL | relative P95 regression +9.00% > gate 5.00% |
| l1_first_page_query | jiajia | repeated_separators | 246 | 289 | +17.48 | 3.24 | 5.00 | FAIL | relative P95 regression +17.48% > gate 5.00% |
| key48_candidate_generation | ziguang | repeated_separators | 388291 | 422208 | +8.73 | 1.77 | 5.00 | FAIL | relative P95 regression +8.73% > gate 5.00% |
| l1_first_page_query | ziguang | repeated_separators | 245 | 289 | +17.96 | 4.27 | 5.00 | FAIL | relative P95 regression +17.96% > gate 5.00% |
| display_projection | xiaohe | separators | 167 | 209 | +25.15 | 0.00 | 5.00 | FAIL | relative P95 regression +25.15% > gate 5.00% |
| display_projection | ziranma | separators | 167 | 209 | +25.15 | 0.00 | 5.00 | FAIL | relative P95 regression +25.15% > gate 5.00% |
| display_projection | microsoft | separators | 167 | 209 | +25.15 | 22.13 | 22.13 | FAIL | relative P95 regression +25.15% > gate 22.13% |
| display_projection | sogou | separators | 167 | 209 | +25.15 | 9.86 | 9.86 | FAIL | relative P95 regression +25.15% > gate 9.86% |
| display_projection | abc | separators | 167 | 209 | +25.15 | 0.30 | 5.00 | FAIL | relative P95 regression +25.15% > gate 5.00% |
| display_projection | jiajia | separators | 125 | 209 | +67.20 | 10.16 | 10.16 | FAIL | relative P95 regression +67.20% > gate 10.16% |
| display_projection | ziguang | separators | 167 | 209 | +25.15 | 0.00 | 5.00 | FAIL | relative P95 regression +25.15% > gate 5.00% |

## Pathological metrics: 42 gated identities

Values are per-side medians across the 7 rounds of per-capture nearest-rank percentiles. `reg%` compares branch P95 to main P95. `A/A%` is the median of six adjacent A/A P95 noises. `gate%` is `max(5%, A/A%)`. Absolute ceilings are applied to branch P95 (generation 5 ms, query 20 ms).

| metric | scheme | case | P50 main | P95 main | P99 main | P50 branch | P95 branch | P99 branch | reg% | A/A% | gate% | verdict |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| key48_candidate_generation | xiaohe | valid_repeated_syllables | 281084 | 316417 | 335625 | 281959 | 327208 | 349000 | +3.41 | 2.22 | 5.00 | PASS |
| l1_first_page_query | xiaohe | valid_repeated_syllables | 169 | 215 | 229 | 166 | 212 | 231 | -1.40 | 0.95 | 5.00 | PASS |
| key48_candidate_generation | xiaohe | invalid_exact_pair | 297500 | 346791 | 377708 | 296250 | 335167 | 367000 | -3.35 | 6.44 | 6.44 | PASS |
| l1_first_page_query | xiaohe | invalid_exact_pair | 165 | 213 | 237 | 164 | 209 | 224 | -1.88 | 1.93 | 5.00 | PASS |
| key48_candidate_generation | xiaohe | repeated_separators | 223125 | 250250 | 269125 | 247458 | 287708 | 323583 | +14.97 | 2.96 | 5.00 | FAIL |
| l1_first_page_query | xiaohe | repeated_separators | 192 | 244 | 257 | 230 | 290 | 313 | +18.85 | 3.93 | 5.00 | FAIL |
| key48_candidate_generation | ziranma | valid_repeated_syllables | 278959 | 312750 | 332792 | 283583 | 330209 | 357834 | +5.58 | 5.88 | 5.88 | PASS |
| l1_first_page_query | ziranma | valid_repeated_syllables | 167 | 212 | 227 | 165 | 209 | 223 | -1.42 | 6.21 | 6.21 | PASS |
| key48_candidate_generation | ziranma | invalid_exact_pair | 300625 | 331083 | 351458 | 305667 | 348542 | 395333 | +5.27 | 3.65 | 5.00 | FAIL |
| l1_first_page_query | ziranma | invalid_exact_pair | 183 | 232 | 246 | 183 | 235 | 249 | +1.29 | 3.17 | 5.00 | PASS |
| key48_candidate_generation | ziranma | repeated_separators | 224166 | 257250 | 308500 | 247583 | 283583 | 303084 | +10.24 | 5.03 | 5.03 | FAIL |
| l1_first_page_query | ziranma | repeated_separators | 192 | 242 | 257 | 231 | 287 | 311 | +18.60 | 7.16 | 7.16 | FAIL |
| key48_candidate_generation | microsoft | valid_repeated_syllables | 277375 | 316000 | 341500 | 280084 | 318625 | 334167 | +0.83 | 4.37 | 5.00 | PASS |
| l1_first_page_query | microsoft | valid_repeated_syllables | 166 | 211 | 227 | 166 | 209 | 225 | -0.95 | 1.95 | 5.00 | PASS |
| key48_candidate_generation | microsoft | invalid_exact_pair | 292541 | 326708 | 347625 | 299417 | 343125 | 380167 | +5.02 | 6.17 | 6.17 | PASS |
| l1_first_page_query | microsoft | invalid_exact_pair | 164 | 208 | 222 | 164 | 210 | 222 | +0.96 | 2.40 | 5.00 | PASS |
| key48_candidate_generation | microsoft | repeated_separators | 221917 | 247750 | 265167 | 246625 | 284875 | 303458 | +14.98 | 4.58 | 5.00 | FAIL |
| l1_first_page_query | microsoft | repeated_separators | 192 | 244 | 257 | 231 | 292 | 312 | +19.67 | 4.36 | 5.00 | FAIL |
| key48_candidate_generation | sogou | valid_repeated_syllables | 277375 | 312084 | 338458 | 279375 | 313625 | 337792 | +0.49 | 6.24 | 6.24 | PASS |
| l1_first_page_query | sogou | valid_repeated_syllables | 167 | 214 | 229 | 162 | 209 | 225 | -2.34 | 6.71 | 6.71 | PASS |
| key48_candidate_generation | sogou | invalid_exact_pair | 293583 | 327042 | 354333 | 298292 | 342084 | 372334 | +4.60 | 7.50 | 7.50 | PASS |
| l1_first_page_query | sogou | invalid_exact_pair | 165 | 211 | 225 | 164 | 208 | 219 | -1.42 | 4.92 | 5.00 | PASS |
| key48_candidate_generation | sogou | repeated_separators | 223042 | 256833 | 300917 | 243958 | 277000 | 307833 | +7.85 | 5.12 | 5.12 | FAIL |
| l1_first_page_query | sogou | repeated_separators | 192 | 248 | 271 | 231 | 292 | 315 | +17.74 | 3.67 | 5.00 | FAIL |
| key48_candidate_generation | abc | valid_repeated_syllables | 446625 | 501167 | 541041 | 449666 | 507250 | 570625 | +1.21 | 3.37 | 5.00 | PASS |
| l1_first_page_query | abc | valid_repeated_syllables | 168 | 214 | 237 | 166 | 211 | 228 | -1.40 | 3.01 | 5.00 | PASS |
| key48_candidate_generation | abc | invalid_exact_pair | 81875 | 98458 | 111958 | 82042 | 95750 | 102333 | -2.75 | 2.89 | 5.00 | PASS |
| l1_first_page_query | abc | invalid_exact_pair | 182 | 235 | 256 | 182 | 229 | 243 | -2.55 | 2.86 | 5.00 | PASS |
| key48_candidate_generation | abc | repeated_separators | 316000 | 368833 | 414000 | 349584 | 394666 | 423125 | +7.00 | 1.52 | 5.00 | FAIL |
| l1_first_page_query | abc | repeated_separators | 193 | 246 | 261 | 232 | 289 | 311 | +17.48 | 3.29 | 5.00 | FAIL |
| key48_candidate_generation | jiajia | valid_repeated_syllables | 308709 | 342709 | 365333 | 311666 | 355792 | 391833 | +3.82 | 3.65 | 5.00 | PASS |
| l1_first_page_query | jiajia | valid_repeated_syllables | 168 | 214 | 229 | 164 | 209 | 223 | -2.34 | 4.55 | 5.00 | PASS |
| key48_candidate_generation | jiajia | invalid_exact_pair | 299083 | 334167 | 359750 | 302167 | 341500 | 363708 | +2.19 | 5.63 | 5.63 | PASS |
| l1_first_page_query | jiajia | invalid_exact_pair | 37 | 48 | 55 | 37 | 48 | 55 | +0.00 | 9.93 | 9.93 | PASS |
| key48_candidate_generation | jiajia | repeated_separators | 251792 | 284167 | 305625 | 276292 | 309750 | 328125 | +9.00 | 4.71 | 5.00 | FAIL |
| l1_first_page_query | jiajia | repeated_separators | 193 | 246 | 261 | 233 | 289 | 313 | +17.48 | 3.24 | 5.00 | FAIL |
| key48_candidate_generation | ziguang | valid_repeated_syllables | 470125 | 524458 | 554625 | 473000 | 521709 | 554292 | -0.52 | 1.92 | 5.00 | PASS |
| l1_first_page_query | ziguang | valid_repeated_syllables | 168 | 214 | 232 | 165 | 211 | 223 | -1.40 | 4.48 | 5.00 | PASS |
| key48_candidate_generation | ziguang | invalid_exact_pair | 286667 | 320750 | 344000 | 286417 | 324916 | 355042 | +1.30 | 4.65 | 5.00 | PASS |
| l1_first_page_query | ziguang | invalid_exact_pair | 166 | 211 | 227 | 164 | 208 | 222 | -1.42 | 3.07 | 5.00 | PASS |
| key48_candidate_generation | ziguang | repeated_separators | 349291 | 388291 | 468167 | 379250 | 422208 | 447750 | +8.73 | 1.77 | 5.00 | FAIL |
| l1_first_page_query | ziguang | repeated_separators | 194 | 245 | 260 | 231 | 289 | 315 | +17.96 | 4.27 | 5.00 | FAIL |

## Display projection: 28 gated identities

No absolute display ceiling is asserted. Timer quantization is a known limitation (see below).

| scheme | case | P50 main | P95 main | P99 main | P50 branch | P95 branch | P99 branch | reg% | A/A% | gate% | verdict |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| xiaohe | short_valid | 83 | 84 | 84 | 83 | 84 | 84 | +0.00 | 0.00 | 5.00 | PASS |
| xiaohe | long_valid_256 | 6042 | 7500 | 7959 | 6125 | 7291 | 7917 | -2.79 | 11.30 | 11.30 | PASS |
| xiaohe | invalid_pair | 41 | 42 | 42 | 41 | 42 | 42 | +0.00 | 0.00 | 5.00 | PASS |
| xiaohe | separators | 125 | 167 | 167 | 167 | 209 | 209 | +25.15 | 0.00 | 5.00 | FAIL |
| ziranma | short_valid | 83 | 84 | 84 | 83 | 84 | 84 | +0.00 | 0.00 | 5.00 | PASS |
| ziranma | long_valid_256 | 6000 | 7459 | 7958 | 6084 | 7750 | 7959 | +3.90 | 5.33 | 5.33 | PASS |
| ziranma | invalid_pair | 41 | 42 | 42 | 41 | 42 | 42 | +0.00 | 0.00 | 5.00 | PASS |
| ziranma | separators | 125 | 167 | 208 | 167 | 209 | 250 | +25.15 | 0.00 | 5.00 | FAIL |
| microsoft | short_valid | 83 | 84 | 125 | 83 | 84 | 84 | +0.00 | 0.00 | 5.00 | PASS |
| microsoft | long_valid_256 | 6250 | 7834 | 8042 | 6083 | 7750 | 8000 | -1.07 | 4.51 | 5.00 | PASS |
| microsoft | invalid_pair | 41 | 42 | 42 | 41 | 42 | 42 | +0.00 | 0.00 | 5.00 | PASS |
| microsoft | separators | 125 | 167 | 208 | 167 | 209 | 250 | +25.15 | 22.13 | 22.13 | FAIL |
| sogou | short_valid | 83 | 84 | 125 | 83 | 84 | 84 | +0.00 | 0.00 | 5.00 | PASS |
| sogou | long_valid_256 | 6125 | 7834 | 8125 | 6083 | 7750 | 7958 | -1.07 | 9.51 | 9.51 | PASS |
| sogou | invalid_pair | 41 | 42 | 42 | 41 | 42 | 42 | +0.00 | 0.00 | 5.00 | PASS |
| sogou | separators | 125 | 167 | 208 | 167 | 209 | 250 | +25.15 | 9.86 | 9.86 | FAIL |
| abc | short_valid | 42 | 84 | 84 | 42 | 84 | 84 | +0.00 | 0.00 | 5.00 | PASS |
| abc | long_valid_256 | 5875 | 7333 | 7709 | 5958 | 7542 | 7750 | +2.85 | 5.30 | 5.30 | PASS |
| abc | invalid_pair | 83 | 84 | 84 | 83 | 84 | 84 | +0.00 | 0.00 | 5.00 | PASS |
| abc | separators | 125 | 167 | 167 | 167 | 209 | 209 | +25.15 | 0.30 | 5.00 | FAIL |
| jiajia | short_valid | 42 | 84 | 84 | 42 | 84 | 84 | +0.00 | 0.00 | 5.00 | PASS |
| jiajia | long_valid_256 | 5750 | 7333 | 7625 | 5959 | 7583 | 7834 | +3.41 | 8.66 | 8.66 | PASS |
| jiajia | invalid_pair | 41 | 42 | 42 | 41 | 42 | 42 | +0.00 | 0.00 | 5.00 | PASS |
| jiajia | separators | 125 | 125 | 167 | 167 | 209 | 250 | +67.20 | 10.16 | 10.16 | FAIL |
| ziguang | short_valid | 42 | 84 | 84 | 42 | 84 | 84 | +0.00 | 0.00 | 5.00 | PASS |
| ziguang | long_valid_256 | 5875 | 7541 | 7709 | 5875 | 7459 | 7667 | -1.09 | 8.34 | 8.34 | PASS |
| ziguang | invalid_pair | 83 | 84 | 84 | 83 | 84 | 125 | +0.00 | 16.40 | 16.40 | PASS |
| ziguang | separators | 125 | 167 | 208 | 167 | 209 | 250 | +25.15 | 0.00 | 5.00 | FAIL |

## Excluded smoke identity: empty composition

Validated but **not gated** (zero candidates by construction).

| metric | P50 main | P95 main | P99 main | P50 branch | P95 branch | P99 branch |
|---|---:|---:|---:|---:|---:|---:|
| key48_candidate_generation | 83 | 125 | 125 | 84 | 125 | 125 |
| l1_first_page_query | 19 | 24 | 26 | 19 | 24 | 26 |

## Candidate-count delta (reported, never normalized)

Candidate counts may legitimately differ between sides. Latency values above are used exactly as captured; no per-candidate or other normalization is applied. Acceptance `total_candidates` per identity:

| scheme | case | A/A | main | branch | delta |
|---|---|---|---:|---:|---:|
| xiaohe | valid_repeated_syllables | 133 | 133 | 133 | +0 |
| xiaohe | invalid_exact_pair | 8 | 8 | 8 | +0 |
| xiaohe | repeated_separators | 126 | 126 | 133 | +7 |
| ziranma | valid_repeated_syllables | 133 | 133 | 133 | +0 |
| ziranma | invalid_exact_pair | 15 | 15 | 15 | +0 |
| ziranma | repeated_separators | 126 | 126 | 133 | +7 |
| microsoft | valid_repeated_syllables | 133 | 133 | 133 | +0 |
| microsoft | invalid_exact_pair | 8 | 8 | 8 | +0 |
| microsoft | repeated_separators | 126 | 126 | 133 | +7 |
| sogou | valid_repeated_syllables | 133 | 133 | 133 | +0 |
| sogou | invalid_exact_pair | 8 | 8 | 8 | +0 |
| sogou | repeated_separators | 126 | 126 | 133 | +7 |
| abc | valid_repeated_syllables | 133 | 133 | 133 | +0 |
| abc | invalid_exact_pair | 14 | 14 | 14 | +0 |
| abc | repeated_separators | 126 | 126 | 133 | +7 |
| jiajia | valid_repeated_syllables | 160 | 160 | 160 | +0 |
| jiajia | invalid_exact_pair | 1 | 1 | 1 | +0 |
| jiajia | repeated_separators | 153 | 153 | 160 | +7 |
| ziguang | valid_repeated_syllables | 144 | 144 | 144 | +0 |
| ziguang | invalid_exact_pair | 8 | 8 | 8 | +0 |
| ziguang | repeated_separators | 137 | 137 | 144 | +7 |

## Display text identity

Display text may change intentionally. Only input identity and percentiles are gated; `display_sha256` differences are reported here.

- main vs branch text differs on **0** of 28 display identities.
- Unstable text within any side/capture set: **0** identities.

## Limits of this evidence

1. **Timer quantization (limitation, not waiver).** Sub-500 ns display/query percentiles land on the Mach absolute-time tick (~41.67 ns on this machine). Observed sub-150 ns P50 values take only integer or half-integer multiples of that tick, so small percentage changes may be one-tick artifacts. They are still gated exactly as specified; this limitation explains noise, it does not excuse a regression.
2. **Display metadata field.** `DISPLAY_SCOPE.samples` is 7 (the probe writes `cases.len()/4`, i.e. the scheme count), while every `DISPLAY_OP` records `samples=2000`. The gate uses the per-operation value 2000 and treats the scope field as a mislabeled metadata quirk, not as evidence of 7 samples.
3. **Scope.** Only Rust FFI candidate generation/query and the pure `display_pinyin` projection are measured. AppKit/Swift delivery, panel rendering, IME process launch, cloud, local AI, and end-to-end visible latency are out of scope; L2 is not measured because this probe deliberately does not enable the AI proposal path.
4. **Interleaving.** A/A pairs and A/B rounds were captured sequentially on one machine with the frozen probe flags; no builds or other CPU-heavy work ran alongside. This is a valid relative comparison, not a guarantee that other machines or later system states reproduce the absolute numbers.
