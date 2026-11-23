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

import argparse
import json
import statistics
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

BASELINE_DIR = Path(".gstack/baseline")
SCHEMES = ["xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang", "quanpin"]
COMMON_OPS = ["key_tail_char", "l1_first_page_query"]
QUANPIN_OPS = ["typing_full", "key_backspace", "l1_next_page_nav"]
EXPECTED_WORDS = {"你好", "飞翔", "组织"}
EXPECTED_WARMUP = 200
EXPECTED_SAMPLES = 2000
EXPECTED_PAGE_SIZE = 9
EXPECTED_QUANTILE = "nearest-rank"
SCHEME_CODES = {
    "quanpin": 0,
    "xiaohe": 1,
    "ziranma": 2,
    "microsoft": 3,
    "sogou": 4,
    "abc": 5,
    "jiajia": 6,
    "ziguang": 7,
}
ENCODE_BY_SCHEME = {
    scheme: (
        "full-pinyin letters"
        if scheme == "quanpin"
        else "shuangpin two-key encoding from pinyin tables"
    )
    for scheme in SCHEMES
}
# Exact historical matrix, captured from .gstack/baseline/a1.jsonl. Any change in the
# probe's encoding is a behavioral change and must fail ordinary identity validation.
EXPECTED_KEYS = {
    ("abc", "你好"): "nihk",
    ("abc", "组织"): "zuai",
    ("abc", "飞翔"): "fqxt",
    ("jiajia", "你好"): "nihd",
    ("jiajia", "组织"): "zuvi",
    ("jiajia", "飞翔"): "fwxh",
    ("microsoft", "你好"): "nihk",
    ("microsoft", "组织"): "zuvi",
    ("microsoft", "飞翔"): "fzxd",
    ("quanpin", "你好"): "nihao",
    ("quanpin", "组织"): "zuzhi",
    ("quanpin", "飞翔"): "feixiang",
    ("sogou", "你好"): "nihk",
    ("sogou", "组织"): "zuvi",
    ("sogou", "飞翔"): "fzxd",
    ("xiaohe", "你好"): "nihc",
    ("xiaohe", "组织"): "zuvi",
    ("xiaohe", "飞翔"): "fwxl",
    ("ziguang", "你好"): "nihq",
    ("ziguang", "组织"): "zuui",
    ("ziguang", "飞翔"): "fkxg",
    ("ziranma", "你好"): "nihk",
    ("ziranma", "组织"): "zuvi",
    ("ziranma", "飞翔"): "fzxd",
}


def parse_capture(path: Path) -> Tuple[Optional[Dict], List[Dict], List[str]]:
    """Parse one ordinary capture, rejecting pathological records/files."""
    protocol = None
    ops: List[Dict] = []
    pathological: List[str] = []
    with open(path) as f:
        for line in f:
            if line.startswith("INSTDICT_LATENCY_PROTOCOL "):
                protocol = json.loads(line[len("INSTDICT_LATENCY_PROTOCOL ") :])
            elif line.startswith("INSTDICT_LATENCY_OP "):
                ops.append(json.loads(line[len("INSTDICT_LATENCY_OP ") :]))
            elif line.startswith("INSTDICT_LATENCY_PATHOLOGICAL_"):
                pathological.append(line.strip())
    return protocol, ops, pathological


def parse_jsonl(path: Path) -> List[Dict]:
    """Parse INSTDICT_LATENCY_OP records from jsonl file."""
    return parse_capture(path)[1]


def _is_int(value) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def validate_capture(
    ops: List[Dict],
    protocol: Optional[Dict],
    label: str,
    require_protocol: bool = True,
) -> List[str]:
    """Validate one ordinary 57-record capture and return every error found."""
    errors: List[str] = []
    if len(ops) != 57:
        errors.append(f"{label}: expected 57 operations, got {len(ops)}")
    if protocol is None:
        if require_protocol:
            errors.append(f"{label}: missing INSTDICT_LATENCY_PROTOCOL header")
    else:
        for field, expected in (
            ("warmup", EXPECTED_WARMUP),
            ("samples", EXPECTED_SAMPLES),
            ("page_size", EXPECTED_PAGE_SIZE),
            ("quantile", EXPECTED_QUANTILE),
        ):
            if protocol.get(field) != expected:
                errors.append(
                    f"{label}: protocol {field}={protocol.get(field)!r}, expected {expected!r}"
                )

    required = (
        "op",
        "scheme",
        "scheme_code",
        "word",
        "keys",
        "encode",
        "warmup",
        "samples",
        "quantile",
        "total_candidates",
        "page_candidates",
        "has_more",
        "p50_ns",
        "p95_ns",
        "p99_ns",
        "min_ns",
        "max_ns",
        "mean_ns",
    )
    counted: Dict[Tuple[str, str], int] = {}
    seen = set()
    units_presence = []
    query_batch_presence = []
    for index, record in enumerate(ops):
        where = f"{label}: record {index}"
        missing = [field for field in required if field not in record]
        if missing:
            errors.append(f"{where}: missing fields {missing}")
            continue
        scheme = record["scheme"]
        operation = record["op"]
        word = record["word"]
        identity = (scheme, operation, word)
        if identity in seen:
            errors.append(f"{where}: duplicate record {identity}")
        seen.add(identity)
        counted[(scheme, operation)] = counted.get((scheme, operation), 0) + 1

        if scheme not in SCHEME_CODES:
            errors.append(f"{where}: unknown scheme {scheme!r}")
        elif record["scheme_code"] != SCHEME_CODES[scheme]:
            errors.append(
                f"{where}: {scheme} scheme_code={record['scheme_code']!r}, expected {SCHEME_CODES[scheme]}"
            )
        if word not in EXPECTED_WORDS:
            errors.append(f"{where}: unexpected word {word!r}")
        expected_keys = EXPECTED_KEYS.get((scheme, word))
        if record["keys"] != expected_keys:
            errors.append(
                f"{where}: {scheme}/{word} keys={record['keys']!r}, expected {expected_keys!r}"
            )
        if record["encode"] != ENCODE_BY_SCHEME.get(scheme):
            errors.append(
                f"{where}: {scheme} encode={record['encode']!r}, expected {ENCODE_BY_SCHEME.get(scheme)!r}"
            )
        for field, expected in (
            ("warmup", EXPECTED_WARMUP),
            ("samples", EXPECTED_SAMPLES),
            ("quantile", EXPECTED_QUANTILE),
        ):
            if record[field] != expected:
                errors.append(
                    f"{where}: {field}={record[field]!r}, expected {expected!r}"
                )

        units_present = "units" in record
        units_presence.append(units_present)
        if units_present:
            units = record["units"]
            expected_units = (
                "ns_per_sequence" if operation == "typing_full" else "ns_per_call"
            )
            if units != expected_units:
                errors.append(
                    f"{where}: units={units!r}, expected {expected_units!r}"
                )
        query_batch_present = "query_batch" in record
        query_batch_presence.append(query_batch_present)
        if query_batch_present:
            query_batch = record["query_batch"]
            if operation != "l1_first_page_query":
                if query_batch is not None:
                    errors.append(
                        f"{where}: query_batch={query_batch!r} on non-query op {operation}"
                    )
            elif not _is_int(query_batch) or query_batch < 1:
                errors.append(f"{where}: invalid query_batch {query_batch!r}")
            elif protocol and query_batch != protocol.get("query_batch", 1):
                errors.append(
                    f"{where}: query_batch={query_batch!r}, protocol says {protocol.get('query_batch', 1)!r}"
                )
        elif operation == "l1_first_page_query" and protocol and protocol.get("query_batch") is not None:
            errors.append(f"{where}: query op missing query_batch={protocol['query_batch']}")

        numeric = [
            record[field]
            for field in (
                "total_candidates",
                "page_candidates",
                "has_more",
                "p50_ns",
                "p95_ns",
                "p99_ns",
                "min_ns",
                "max_ns",
                "mean_ns",
            )
        ]
        if not all(_is_int(value) for value in numeric):
            errors.append(f"{where}: non-integer count/quantile field in {numeric!r}")
            continue
        total, page, has_more = numeric[0], numeric[1], numeric[2]
        p50, p95, p99, minimum, maximum, mean = numeric[3:]
        if not 0 <= page <= EXPECTED_PAGE_SIZE:
            errors.append(f"{where}: page_candidates={page} outside 0..={EXPECTED_PAGE_SIZE}")
        if total < page:
            errors.append(f"{where}: total_candidates={total} < page_candidates={page}")
        if has_more not in (0, 1):
            errors.append(f"{where}: has_more={has_more} is not 0/1")
        if not (minimum <= p50 <= p95 <= p99 <= maximum):
            errors.append(
                f"{where}: quantiles not monotone min={minimum} p50={p50} p95={p95} p99={p99} max={maximum}"
            )
        if not minimum <= mean <= maximum:
            errors.append(f"{where}: mean={mean} outside [{minimum}, {maximum}]")

    # Schema presence is capture-wide: every file in a comparison must either be a
    # legacy v1 capture (no per-record units/query_batch) or a newer capture with both.
    if any(units_presence) and not all(units_presence):
        errors.append(f"{label}: mixed presence of per-record units")
    if any(query_batch_presence) and not all(query_batch_presence):
        errors.append(f"{label}: mixed presence of query_batch")

    for scheme in SCHEMES:
        expected_ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
        for operation in expected_ops:
            count = counted.get((scheme, operation), 0)
            if count != 3:
                errors.append(
                    f"{label}: {scheme}/{operation} has {count} records, expected 3"
                )
    for (scheme, operation), count in counted.items():
        expected_ops = COMMON_OPS if scheme != "quanpin" else COMMON_OPS + QUANPIN_OPS
        if operation not in expected_ops:
            errors.append(f"{label}: unexpected operation {scheme}/{operation} ({count} records)")
    return errors


def validate_consistency(captures: List[Dict]) -> List[str]:
    """Require the same identities, encoding and applicable metadata across captures."""
    errors: List[str] = []
    if not captures:
        return ["no captures loaded"]
    first = captures[0]
    for capture in captures[1:]:
        label = capture["label"]
        if capture["protocol"] != first["protocol"]:
            errors.append(f"{label}: protocol differs from {first['label']}")
        first_units = [("units" in op) for op in first["ops"]]
        units = [("units" in op) for op in capture["ops"]]
        if units != first_units:
            errors.append(f"{label}: units presence differs from {first['label']}")
        first_batch = [("query_batch" in op) for op in first["ops"]]
        batch = [("query_batch" in op) for op in capture["ops"]]
        if batch != first_batch:
            errors.append(f"{label}: query_batch presence differs from {first['label']}")

    baseline = {
        (op["scheme"], op["op"], op["word"]): op for op in first["ops"]
    }
    for capture in captures[1:]:
        label = capture["label"]
        current = {
            (op["scheme"], op["op"], op["word"]): op for op in capture["ops"]
        }
        if set(current) != set(baseline):
            errors.append(f"{label}: identity set differs from {first['label']}")
            continue
        for identity, op in current.items():
            reference = baseline[identity]
            for field in ("keys", "encode", "warmup", "samples", "quantile"):
                if op.get(field) != reference.get(field):
                    errors.append(
                        f"{label}: {identity} {field}={op.get(field)!r} differs from {first['label']} {reference.get(field)!r}"
                    )
            if op.get("units") != reference.get("units"):
                errors.append(
                    f"{label}: {identity} units={op.get('units')!r} differs from {first['label']} {reference.get('units')!r}"
                )
            if op.get("query_batch") != reference.get("query_batch"):
                errors.append(
                    f"{label}: {identity} query_batch={op.get('query_batch')!r} differs from {first['label']} {reference.get('query_batch')!r}"
                )
    return errors


def validate_matrix(ops: List[Dict]) -> bool:
    """Validate 57 operations: 8 schemes × 2 × 3 words + 3 quanpin-only × 3."""
    errors = validate_capture(ops, None, "capture", require_protocol=False)
    for error in errors:
        print(f"ERROR: {error}", file=sys.stderr)
    return not errors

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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--dir",
        type=Path,
        default=BASELINE_DIR,
        help="directory containing a1..a7 and round-N-{main,branch}.jsonl",
    )
    parser.add_argument(
        "--validate-only",
        action="store_true",
        help="validate ordinary captures/metadata and exit without running the gate",
    )
    cli = parser.parse_args()
    baseline_dir: Path = cli.dir

    # Parse and validate every ordinary capture before any arithmetic.
    a_ops = []
    captures = []
    errors: List[str] = []
    for i in range(1, 8):
        path = baseline_dir / f"a{i}.jsonl"
        if not path.exists():
            errors.append(f"{path}: missing capture")
            continue
        protocol, ops, pathological = parse_capture(path)
        if pathological:
            errors.append(
                f"{path}: pathological records are not valid in ordinary analysis"
            )
        label = path.name
        errors.extend(validate_capture(ops, protocol, label))
        a_ops.append(ops)
        captures.append({"label": label, "protocol": protocol, "ops": ops})

    for round_num in range(1, 8):
        for side in ("main", "branch"):
            path = baseline_dir / f"round-{round_num}-{side}.jsonl"
            if not path.exists():
                errors.append(f"{path}: missing capture")
                continue
            protocol, ops, pathological = parse_capture(path)
            if pathological:
                errors.append(
                    f"{path}: pathological records are not valid in ordinary analysis"
                )
            label = path.name
            errors.extend(validate_capture(ops, protocol, label))
            captures.append({"label": label, "protocol": protocol, "ops": ops})

    errors.extend(validate_consistency(captures))
    if errors:
        for error in errors:
            print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
    if cli.validate_only:
        print(
            f"VALID: {len(captures)} ordinary captures, 57 records each, "
            f"warmup={EXPECTED_WARMUP}, samples={EXPECTED_SAMPLES}, "
            f"page_size={EXPECTED_PAGE_SIZE}"
        )
        sys.exit(0)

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
        main_ops = parse_jsonl(baseline_dir / f"round-{round_num}-main.jsonl")
        branch_ops = parse_jsonl(baseline_dir / f"round-{round_num}-branch.jsonl")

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
