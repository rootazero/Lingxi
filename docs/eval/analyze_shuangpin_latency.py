#!/usr/bin/env python3
"""
Analyze shuangpin latency comparison data.

Parses INSTDICT_LATENCY_OP records from baseline (a1.jsonl, a2.jsonl)
and 7 rounds (round-N-main.jsonl, round-N-branch.jsonl).

Validates:
- 19 operations across schemes (8 schemes × 2 ops + 3 quanpin-only ops)
- 57 total records per file (19 ops × 3 words)
- Consistent matrix across all files

Computes:
- Nearest-rank P50/P95/P99 median across 7 rounds
- Paired P95 regression per scheme/operation
- Task1 |A2-A1|/A1 P95 noise
- Gate: max(5%, noise)
- Absolute budgets: key P95 ≤ 5ms, L1 P95 ≤ 20ms

Exits nonzero on missing data or gate failure.
"""

import json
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

def extract_p95(ops: List[Dict], scheme: str, operation: str) -> float:
    """Extract median P95 for scheme/operation across 3 words."""
    p95s = []
    for op in ops:
        if op["scheme"] == scheme and op["op"] == operation:
            p95s.append(op["p95_ns"])
    if len(p95s) != 3:
        raise ValueError(f"Expected 3 P95 values for {scheme}/{operation}, got {len(p95s)}")
    p95s.sort()
    return p95s[1]  # median

def main():
    # Parse baseline A/A
    a1_ops = parse_jsonl(BASELINE_DIR / "a1.jsonl")
    a2_ops = parse_jsonl(BASELINE_DIR / "a2.jsonl")

    if not validate_matrix(a1_ops) or not validate_matrix(a2_ops):
        sys.exit(1)

    # Compute A/A noise for each scheme/operation
    aa_noise = {}
    for scheme in SCHEMES:
        ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
        for operation in ops:
            a1_p95 = extract_p95(a1_ops, scheme, operation)
            a2_p95 = extract_p95(a2_ops, scheme, operation)
            noise = abs(a2_p95 - a1_p95) / a1_p95 * 100
            aa_noise[(scheme, operation)] = noise

    # Parse 7 rounds
    main_p95s = {(s, o): [] for s in SCHEMES for o in (COMMON_OPS if s != "quanpin" else COMMON_OPS + QUANPIN_OPS)}
    branch_p95s = {(s, o): [] for s in SCHEMES for o in (COMMON_OPS if s != "quanpin" else COMMON_OPS + QUANPIN_OPS)}

    for round_num in range(1, 8):
        main_ops = parse_jsonl(BASELINE_DIR / f"round-{round_num}-main.jsonl")
        branch_ops = parse_jsonl(BASELINE_DIR / f"round-{round_num}-branch.jsonl")

        if not validate_matrix(main_ops) or not validate_matrix(branch_ops):
            sys.exit(1)

        for scheme in SCHEMES:
            ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
            for operation in ops:
                main_p95s[(scheme, operation)].append(extract_p95(main_ops, scheme, operation))
                branch_p95s[(scheme, operation)].append(extract_p95(branch_ops, scheme, operation))

    # Compute median P95 across 7 rounds
    main_medians = {}
    branch_medians = {}
    for key in main_p95s:
        vals = sorted(main_p95s[key])
        main_medians[key] = vals[3]  # median of 7
        vals = sorted(branch_p95s[key])
        branch_medians[key] = vals[3]

    # Check gates
    print("\nScheme/Operation Gate Check:")
    print("=" * 100)
    all_pass = True

    for scheme in SCHEMES:
        ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
        for operation in ops:
            main_p95 = main_medians[(scheme, operation)]
            branch_p95 = branch_medians[(scheme, operation)]
            noise = aa_noise[(scheme, operation)]
            gate = max(5.0, noise)
            regression = (branch_p95 - main_p95) / main_p95 * 100

            # Absolute gates
            if operation == "key_tail_char" and branch_p95 > 5_000_000:
                status = "FAIL (abs)"
                all_pass = False
            elif operation == "l1_first_page_query" and branch_p95 > 20_000_000:
                status = "FAIL (abs)"
                all_pass = False
            # Relative gate
            elif regression > gate:
                status = "FAIL (reg)"
                all_pass = False
            else:
                status = "PASS"

            print(f"{scheme:12s} {operation:20s} | Main: {main_p95/1000:8.1f}µs  Branch: {branch_p95/1000:8.1f}µs  "
                  f"Reg: {regression:+6.1f}%  Gate: {gate:5.1f}%  | {status}")

    print("=" * 100)
    if all_pass:
        print("✓ All gates PASSED")
        sys.exit(0)
    else:
        print("✗ Gate FAILED")
        sys.exit(1)

if __name__ == "__main__":
    main()
