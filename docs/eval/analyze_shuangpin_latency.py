#!/usr/bin/env python3
"""
Analyze shuangpin latency comparison data.

Parses INSTDICT_LATENCY_OP records from baseline (a1-a7.jsonl for expanded A/A)
and 7 rounds (round-N-main.jsonl, round-N-branch.jsonl).

Validates:
- 19 operations across schemes (8 schemes × 2 ops + 3 quanpin-only ops)
- 57 total records per file (19 ops × 3 words)
- Consistent matrix across all files

Computes:
- Nearest-rank P50/P95/P99 median across 7 rounds
- Paired P95 regression per scheme/operation
- Original A/A noise: |a2-a1|/a1 P95
- Expanded A/A noise: median of 6 adjacent pair noises (a1,a2)...(a6,a7)
- Gate: max(5%, expanded A/A noise)
- Absolute budgets: key P95 ≤ 5ms, L1 P95 ≤ 20ms (typing_full labeled separately)

Exits nonzero on missing data or gate failure.
"""

import json
import statistics
import sys
from pathlib import Path
from typing import Dict, List, Tuple

BASELINE_DIR = Path(".gstack/baseline")
SCHEMES = ["xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang", "quanpin"]
COMMON_OPS = ["key_tail_char", "l1_first_page_query"]
QUANPIN_OPS = ["typing_full", "key_backspace", "l1_next_page_nav"]

def parse_jsonl(path: Path) -> List[Dict]:
    """Parse INSTDICT_LATENCY_OP records from jsonl file."""
    ops = []
    with open(path) as f:
        for line in f:
            if line.startswith("INSTDICT_LATENCY_OP "):
                json_str = line[len("INSTDICT_LATENCY_OP "):]
                record = json.loads(json_str)
                ops.append(record)
    return ops

def validate_matrix(ops: List[Dict]) -> bool:
    """Validate 57 operations: 8 schemes × 2 × 3 words + 3 quanpin-only × 3."""
    if len(ops) != 57:
        print(f"ERROR: Expected 57 operations, got {len(ops)}", file=sys.stderr)
        return False

    scheme_op_counts = {}
    for op in ops:
        scheme = op["scheme"]
        operation = op["op"]
        key = (scheme, operation)
        scheme_op_counts[key] = scheme_op_counts.get(key, 0) + 1

    # Validate common ops: each scheme should have 3 of each
    for scheme in SCHEMES:
        for operation in COMMON_OPS:
            count = scheme_op_counts.get((scheme, operation), 0)
            if count != 3:
                print(f"ERROR: {scheme}/{operation} has {count} records, expected 3", file=sys.stderr)
                return False

    # Validate quanpin-only ops
    for operation in QUANPIN_OPS:
        count = scheme_op_counts.get(("quanpin", operation), 0)
        if count != 3:
            print(f"ERROR: quanpin/{operation} has {count} records, expected 3", file=sys.stderr)
            return False

    return True

def extract_percentiles(ops: List[Dict], scheme: str, operation: str) -> Tuple[float, float, float]:
    """Extract median P50/P95/P99 for scheme/operation across 3 words."""
    p50s, p95s, p99s = [], [], []
    for op in ops:
        if op["scheme"] == scheme and op["op"] == operation:
            p50s.append(op["p50_ns"])
            p95s.append(op["p95_ns"])
            p99s.append(op["p99_ns"])
    if len(p50s) != 3:
        raise ValueError(f"Expected 3 values for {scheme}/{operation}, got {len(p50s)}")
    p50s.sort()
    p95s.sort()
    p99s.sort()
    return p50s[1], p95s[1], p99s[1]  # median

def main():
    # Parse baseline A/A (7 probes)
    a_ops = []
    for i in range(1, 8):
        ops = parse_jsonl(BASELINE_DIR / f"a{i}.jsonl")
        if not validate_matrix(ops):
            sys.exit(1)
        a_ops.append(ops)

    # Compute original A/A noise (a1 vs a2)
    original_aa_noise = {}
    for scheme in SCHEMES:
        ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
        for operation in ops:
            _, a1_p95, _ = extract_percentiles(a_ops[0], scheme, operation)
            _, a2_p95, _ = extract_percentiles(a_ops[1], scheme, operation)
            noise = abs(a2_p95 - a1_p95) / a1_p95 * 100
            original_aa_noise[(scheme, operation)] = noise

    # Compute expanded A/A noise (median of 6 adjacent pair noises)
    expanded_aa_noise = {}
    for scheme in SCHEMES:
        ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
        for operation in ops:
            pair_noises = []
            for i in range(6):  # pairs (a1,a2), (a2,a3), ..., (a6,a7)
                _, p95_i, _ = extract_percentiles(a_ops[i], scheme, operation)
                _, p95_j, _ = extract_percentiles(a_ops[i+1], scheme, operation)
                noise = abs(p95_j - p95_i) / p95_i * 100
                pair_noises.append(noise)
            pair_noises.sort()
            expanded_aa_noise[(scheme, operation)] = statistics.median(pair_noises)

    # Parse 7 rounds
    main_p50s = {(s, o): [] for s in SCHEMES for o in (COMMON_OPS if s != "quanpin" else COMMON_OPS + QUANPIN_OPS)}
    main_p95s = {(s, o): [] for s in SCHEMES for o in (COMMON_OPS if s != "quanpin" else COMMON_OPS + QUANPIN_OPS)}
    main_p99s = {(s, o): [] for s in SCHEMES for o in (COMMON_OPS if s != "quanpin" else COMMON_OPS + QUANPIN_OPS)}
    branch_p50s = {(s, o): [] for s in SCHEMES for o in (COMMON_OPS if s != "quanpin" else COMMON_OPS + QUANPIN_OPS)}
    branch_p95s = {(s, o): [] for s in SCHEMES for o in (COMMON_OPS if s != "quanpin" else COMMON_OPS + QUANPIN_OPS)}
    branch_p99s = {(s, o): [] for s in SCHEMES for o in (COMMON_OPS if s != "quanpin" else COMMON_OPS + QUANPIN_OPS)}

    for round_num in range(1, 8):
        main_ops = parse_jsonl(BASELINE_DIR / f"round-{round_num}-main.jsonl")
        branch_ops = parse_jsonl(BASELINE_DIR / f"round-{round_num}-branch.jsonl")

        if not validate_matrix(main_ops) or not validate_matrix(branch_ops):
            sys.exit(1)

        for scheme in SCHEMES:
            ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
            for operation in ops:
                p50_m, p95_m, p99_m = extract_percentiles(main_ops, scheme, operation)
                p50_b, p95_b, p99_b = extract_percentiles(branch_ops, scheme, operation)
                main_p50s[(scheme, operation)].append(p50_m)
                main_p95s[(scheme, operation)].append(p95_m)
                main_p99s[(scheme, operation)].append(p99_m)
                branch_p50s[(scheme, operation)].append(p50_b)
                branch_p95s[(scheme, operation)].append(p95_b)
                branch_p99s[(scheme, operation)].append(p99_b)

    # Compute median across 7 rounds
    main_medians = {}
    branch_medians = {}
    for key in main_p50s:
        p50s = sorted(main_p50s[key])
        p95s = sorted(main_p95s[key])
        p99s = sorted(main_p99s[key])
        main_medians[key] = (p50s[3], p95s[3], p99s[3])
        p50s = sorted(branch_p50s[key])
        p95s = sorted(branch_p95s[key])
        p99s = sorted(branch_p99s[key])
        branch_medians[key] = (p50s[3], p95s[3], p99s[3])

    # Print detailed results
    print("\n" + "=" * 120)
    print("SHUANGPIN LATENCY GATE CHECK (Task 8 Round 3/5 - Expanded A/A Measurement)")
    print("=" * 120)
    print()

    # Print all 19 operations with P50/P95/P99
    print("DETAILED LATENCY MEASUREMENTS (all values in nanoseconds)")
    print("-" * 120)
    print(f"{'Scheme':<12s} {'Operation':<20s} {'P50 Main':>12s} {'P50 Branch':>12s} {'P95 Main':>12s} {'P95 Branch':>12s} {'P99 Main':>12s} {'P99 Branch':>12s}")
    print("-" * 120)

    for scheme in SCHEMES:
        ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
        for operation in ops:
            p50_m, p95_m, p99_m = main_medians[(scheme, operation)]
            p50_b, p95_b, p99_b = branch_medians[(scheme, operation)]
            print(f"{scheme:<12s} {operation:<20s} {p50_m:>12.0f} {p50_b:>12.0f} {p95_m:>12.0f} {p95_b:>12.0f} {p99_m:>12.0f} {p99_b:>12.0f}")

    print()
    print("GATE CHECK RESULTS")
    print("-" * 120)
    print((f"{'Scheme':<12s} {'Operation':<20s} {'Main P95':>10s} {'Branch P95':>10s} {'Reg%':>7s} {'Orig A/A%':>10s} {'Exp A/A%':>9s} {'Gate%':>7s} Status").rstrip())
    print("-" * 120)

    all_pass = True
    failed_ops = []

    for scheme in SCHEMES:
        ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
        for operation in ops:
            _, main_p95, _ = main_medians[(scheme, operation)]
            _, branch_p95, _ = branch_medians[(scheme, operation)]
            orig_noise = original_aa_noise[(scheme, operation)]
            exp_noise = expanded_aa_noise[(scheme, operation)]
            gate = max(5.0, exp_noise)
            regression = (branch_p95 - main_p95) / main_p95 * 100

            # Absolute gates (typing_full is a sequence, not a single-key operation)
            if operation == "key_tail_char" and branch_p95 > 5_000_000:
                status = "FAIL (abs>5ms)"
                all_pass = False
                failed_ops.append((scheme, operation, "absolute"))
            elif operation == "key_backspace" and branch_p95 > 5_000_000:
                status = "FAIL (abs>5ms)"
                all_pass = False
                failed_ops.append((scheme, operation, "absolute"))
            elif operation == "l1_next_page_nav" and branch_p95 > 5_000_000:
                status = "FAIL (abs>5ms)"
                all_pass = False
                failed_ops.append((scheme, operation, "absolute"))
            elif operation == "l1_first_page_query" and branch_p95 > 20_000_000:
                status = "FAIL (abs>20ms)"
                all_pass = False
                failed_ops.append((scheme, operation, "absolute"))
            # Relative gate
            elif regression > gate:
                status = "FAIL (reg)"
                all_pass = False
                failed_ops.append((scheme, operation, "regression"))
            else:
                status = "PASS"

            # Format note for typing_full
            op_label = operation
            if operation == "typing_full":
                op_label += "*"  # mark as sequence

            print((f"{scheme:<12s} {op_label:<20s} {main_p95/1000:>9.1f}µs {branch_p95/1000:>9.1f}µs {regression:>6.1f}% {orig_noise:>9.1f}% {exp_noise:>8.1f}% {gate:>6.1f}% {status}").rstrip())

    print("-" * 120)
    print("* typing_full is a full typing sequence, not subject to single-key 5ms budget")
    print()

    # Summary
    print("=" * 120)
    if all_pass:
        print("✓ ALL GATES PASSED (Expanded A/A measurement)")
        print()
        print("Gate method: median of 6 adjacent baseline pair noises (a1,a2), (a2,a3), ..., (a6,a7)")
        print("Relative gate: max(5%, expanded A/A noise)")
        print("Absolute gates: key operations ≤ 5ms, L1 candidate query ≤ 20ms")
        sys.exit(0)
    else:
        print("✗ GATE FAILED")
        print()
        print(f"Failed operations ({len(failed_ops)}):")
        for scheme, operation, reason in failed_ops:
            orig_noise = original_aa_noise[(scheme, operation)]
            exp_noise = expanded_aa_noise[(scheme, operation)]
            _, main_p95, _ = main_medians[(scheme, operation)]
            _, branch_p95, _ = branch_medians[(scheme, operation)]
            regression = (branch_p95 - main_p95) / main_p95 * 100
            gate = max(5.0, exp_noise)
            print(f"  - {scheme}/{operation}: {reason}")
            print(f"    Main P95={main_p95:.0f}ns, Branch P95={branch_p95:.0f}ns, Regression={regression:+.1f}%")
            print(f"    Original A/A noise={orig_noise:.1f}%, Expanded A/A noise={exp_noise:.1f}%, Gate={gate:.1f}%")
        print()
        print("Gate method: median of 6 adjacent baseline pair noises (a1,a2), (a2,a3), ..., (a6,a7)")
        print("Note: Original A/A noise (a1 vs a2) is preserved for comparison")
        sys.exit(1)

if __name__ == "__main__":
    main()
