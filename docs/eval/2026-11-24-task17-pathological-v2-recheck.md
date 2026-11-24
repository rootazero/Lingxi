# Task 17: pathological-v2 performance recheck

**BLOCKED: 69 PASS, 1 FAIL, 0 unresolved.** This rechecks the [original 48 PASS / 22 FAIL run](2026-11-23-task17-pathological-v2-analysis.md) after the performance fixes through `baa932c3fed18c13c86ffcde842a12982238dade`. It does not replace the historical evidence or change the acceptance rule.

All 42 candidate-generation and FFI first-page query identities pass their relative and absolute P95 gates. Of the 28 display identities, only `display_projection/xiaohe/separators` fails. FFI query timing is not host-visible candidate latency.

| Metric (ns) | A P50 / P95 / P99 | B P50 / P95 / P99 | P95 change | A/A noise | Gate |
| --- | ---: | ---: | ---: | ---: | ---: |
| Xiaohe separator display | 125 / 167 / 167 | 167 / 208 / 209 | +24.55% | 0.30% | 5.00% |

The exact 11-byte input and display output are both `'ma'ma''ma'`. P95 was higher in four paired captures and tied in three; P50 was higher in all seven. The timer tick is approximately 41.67 ns; it limits resolution but does not establish that the difference is noise. Older batch measurements used branch `411234ed` and different output-drop timing; they support the direction, not the magnitude for this build, and do not replace the formal single-call verdict. Inspection of the exact frozen binaries found the shared parser already inlined, with no redundant standalone-separator span check. It did not identify a justified bounded fix. New targeted timings were not taken: retained idle samples of 93.83%, 89.18%, and 87.90% failed the ≥90% preflight. No service was paused for the targeted diagnosis.

## Reproduce

Frozen A: `9b95bf37807b99073da1d69806f410d432caa880`; B: `baa932c3fed18c13c86ffcde842a12982238dade`. Both use the benchmark overlay from `0024f0c876efaf2f4a929fb3107a9b43770c5b52`. The installed dictionary fixture is `core/data/out/base.lx` (53,270,120 bytes, SHA-256 `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef`). Mac15,10 / M3 Max, macOS 27.2.1 (26B131), Rust 1.99.1 release, 200 warmups, 2,000 samples, 5 cold initializations, page size 9 and query batch 64. Query batching does not apply to display.

The unchanged [analyzer](analyze_shuangpin_pathological_v2.py) validated 21 captures (seven A/A captures and seven A/B pairs), each with 21 proofs of accepted 48 keys, rejected 49th key and raw Enter. Repeated-separator candidate counts still differ by +7 per scheme; no timing is normalized by candidate count. The analyzer uses the median of the seven per-capture nearest-rank percentiles and `max(5%, median adjacent A/A relative P95 noise)` for each identity.

Run from the worktree with the local captures present:

```sh
D=.gstack/baseline/pathological-v2-recheck-baa932c3
(cd "$D" && shasum -a 256 -c SHA256SUMS-cp7-21.txt && shasum -a 256 -c binaries.sha256)
python3 docs/eval/analyze_shuangpin_pathological_v2.py --dir "$D" --validate-only
python3 docs/eval/analyze_shuangpin_pathological_v2.py --dir "$D" \
  --markdown "$D/reproduced.md" --json "$D/reproduced.json"
```

The analysis command exits `1` for the remaining failure. The 42-entry local manifest was verified; its own SHA-256 is `c9f9934c1323a93f281dfa0910bbed49fd84c39e2aedb36b8f53e5f3d15a7be4`. Full per-identity data and acquisition records are in `$D/formal-recheck.{md,json}`, `$D/provenance.txt`, and `$D/checkpoint-*-completion.md`; the focused diagnosis is in `.gstack/baseline/task17-stage-j-baa932c3/report.md`. These local artifacts are not tracked. No gate waiver, final branch approval, merge, package build, or installation follows from this recheck.
