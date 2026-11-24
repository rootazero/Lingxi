# Task 17: pathological-v2 gate analysis (21 captures)

**Status:** COMPLETE (analysis), gate result **BLOCKED**
**Date:** 2026-11-23
**Source HEAD:** `0024f0c8` (no product/probe edits this task)

## What was done

- Added a standalone tracked analyzer `docs/eval/analyze_shuangpin_pathological_v2.py`.
  It validates the 21 pathological-v2 captures independently of the ignored
  guide validator and of `analyze_shuangpin_latency.py`, enforces the exact
  42 pathological + 28 display gated identities, excludes the two
  `empty_composition` smoke ops, and applies the approved §8 D3 gate:
  - per-side median of 7 per-capture nearest-rank P50/P95/P99
    (`statistics.median`, central two ranks for even length);
  - A/A noise = median of six adjacent A/A P95 `abs(new-old)/old`;
  - fail when branch P95 regression > `max(5%, A/A noise)`;
  - absolute P95 ceilings only for generation (5 ms) and query (20 ms);
  - zero denominator / missing noise => BLOCKED, never PASS.
- Added focused tests `docs/eval/test_analyze_shuangpin_pathological_v2.py`
  (11 cases): real captures, duplicate, mismatched keys/cap/quantile/fixture,
  malformed JSON, missing capture, zero-denominator BLOCKED, allowed candidate
  count delta, allowed display-text delta. All 11 pass.
- Wrote the full per-identity result to
  `docs/eval/2026-11-23-task17-pathological-v2-analysis.md`, the 21-capture
  SHA256 manifest to
  `docs/eval/2026-11-23-task17-pathological-v2-capture-sha256.txt`, and updated
  the performance report's Task 17 section (including clarifying the historical
  `skipped_no_ffi_display_entry` bullet).
- Verified the existing ordinary analysis is unchanged:
  `analyze_shuangpin_latency.py` still validates 21 captures and its full output
  is byte-identical to `docs/eval/task8-analysis-output.txt`.

## Gate result

70 gated identities: **48 PASS / 22 FAIL / 0 BLOCKED**.

- 15 pathological FAILs:
  - `repeated_separators` fails on both metrics for all 7 schemes
    (generation +7.00%..+14.98%, query +17.48%..+19.67%);
  - `key48_candidate_generation/ziranma/invalid_exact_pair` +5.27%.
- 7 display FAILs: `separators` on all 7 schemes
  (six schemes +25.15%, 167→209 ns; jiajia +67.20%, 125→209 ns).
- Largest pathological regression:
  `l1_first_page_query/microsoft/repeated_separators` +19.67%.
  Largest display regression: `display_projection/jiajia/separators` +67.20%.
- Branch produces 7 more candidates on `repeated_separators` (126→133 for five
  schemes, jiajia 153→160, ziguang 137→144). Reported explicitly; no latency
  normalization was applied.

## Limitations

- Sub-500 ns values are quantized to the ~41.67 ns Mach timer tick; the display
  and query `separators` deltas are 1–2 ticks. Quantization is documented as a
  measurement limitation, not a waiver — the formal gate still fails.
- Display measurement covers the pure `display_pinyin` projection only, not
  AppKit/Swift rendering or end-to-end visible latency.
- `DISPLAY_SCOPE.samples` is 7 (probe metadata bug: `cases.len()/4`), while each
  `DISPLAY_OP` records 2000; the gate uses the per-op value.

## Reproduce

```bash
python3 docs/eval/analyze_shuangpin_pathological_v2.py \
  --dir .gstack/baseline/pathological-v2 \
  --markdown docs/eval/2026-11-23-task17-pathological-v2-analysis.md
python3 docs/eval/test_analyze_shuangpin_pathological_v2.py
python3 docs/eval/analyze_shuangpin_latency.py --validate-only
```

## Not done (per instruction)

No production, probe, threshold, or capture changes; no reruns; no push/merge.
Task 17 remains blocked on the 22 failing identities.
