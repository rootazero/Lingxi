#!/usr/bin/env python3
"""candidate_navigation_perf — offline runner for Task 1 navigation performance baseline.

Stdlib-only. Consumes the shared `NAV_PERF ` JSON envelope (see task-1-lane-contract.md),
validates report completeness/identity, freezes an immutable budget (baseline phase) and
compares an after report against it (after phase). No measurement is performed here; every
timing/count must come from the probe records.

Public interface (per brief):
    validate(report: dict) -> Validation
    freeze(baseline: dict) -> dict
    compare(after: dict, budget: dict) -> Validation
    main(argv: list[str]) -> int

CLI: --phase baseline|after --rust-report PATH --swift-report PATH --budget PATH [--self-test]

Aggregate report schema (runner-internal, built by build_report):
    schema_version: 1
    producers: {probe: {"source_commit", "source_tree_sha256"}}  # identity is per-producer;
        consistent within each producer, legitimately distinct across producers (the Rust
        and Swift harnesses are built independently). Never rewritten to integration HEAD.
    records: the raw NAV_PERF records
    cases[case_id]: {category, probe, fixture_sha256, actual_total, fixture_entry_count,
                     comparison_signature, ops}
    comparison_signature: documented structured comparison dimensions extracted from record
        metadata, one per case; a changed dimension fails compare even if case_id matches:
        os_build, machine, tool_versions, font_postscript_name, font_size_pt, width_pt,
        scale, logical_100hz_injection, measured_scope. Null only where genuinely not
        applicable (e.g. font/width/scale for non-layout cases). Code commit/hash are
        traceability data, NOT comparison dimensions; baseline and after legitimately
        differ in code identity, so producer identity is never compared across phases.
    swift_suite_peak_rss: {bytes, metric: "maximum resident set size",
        scope: "swift_suite_aggregate", source: "time.txt"} or null. Suite-level process
        RSS evidence from macOS `/usr/bin/time -l` time.txt; never phys_footprint, never
        per-case fabricated samples. Required when any swift-probe record is present.
    top-level aggregates (*_p99_ns / memory_peak_*) = max over cases/rounds; null when the
        operation is absent (never a default-0 disguise for missing measurements).
"""

import argparse
import copy
import hashlib
import json
import math
import os
import re
import sys
from collections import defaultdict
from dataclasses import dataclass, field

# --- frozen constants (brief / engine spec §4) -------------------------------
ENGINE_KEY_HARD_LIMIT_NS = 5_000_000  # Engine single-key p99 <= 5ms (spec §4); NOT a generic pacing
EXPERIMENT_BUDGET_CYCLE_MS = 10       # 100Hz injection metadata; never a threshold
WARMUP_COUNT = 100
SAMPLE_COUNT = 10000
ROUNDS = (0, 1, 2, 3, 4)
ALLOWED_PROBES = ("engine", "ffi", "swift")
ALLOWED_CATEGORIES = ("real-Engine", "real-FFI", "synthetic-layout")
ALLOWED_OPERATIONS = (
    "engine_key", "warm_navigation", "cold_publish", "rebuild",
    "prefix_scan", "expand_collapse", "memory",
)
# Required (and only allowed) operations per category — this runner's aggregate schema.
# Pure Engine has no host page/visible-row navigation API, so real-Engine requires no
# warm_navigation benchmark; host navigation remains real-FFI only.
REQUIRED_OPS = {
    "real-Engine": ("engine_key", "cold_publish", "rebuild", "prefix_scan", "memory"),
    "real-FFI": ("warm_navigation", "cold_publish", "rebuild", "memory"),
    "synthetic-layout": ("warm_navigation", "cold_publish", "prefix_scan", "expand_collapse", "memory"),
}
# Each category is produced by exactly one probe role.
CATEGORY_PROBE = {"real-Engine": "engine", "real-FFI": "ffi", "synthetic-layout": "swift"}
# operation -> aggregate report key (timed ops)
OP_AGG = {
    "engine_key": "engine_key_p99_ns",
    "warm_navigation": "warm_nav_p99_ns",
    "cold_publish": "cold_publish_p99_ns",
    "rebuild": "rebuild_p99_ns",
    "prefix_scan": "prefix_p99_ns",
    "expand_collapse": "expand_collapse_p99_ns",
}
# Documented structured comparison dimensions extracted from record metadata (see docstring).
COMPARISON_METADATA_KEYS = (
    "os_build", "machine", "tool_versions",
    "font_postscript_name", "font_size_pt", "width_pt", "scale",
    "logical_100hz_injection", "measured_scope",
)


@dataclass
class Validation:
    ok: bool
    errors: list = field(default_factory=list)


# --- canonical JSON + sha256 -------------------------------------------------
def _canonical(obj) -> bytes:
    return json.dumps(obj, sort_keys=True, ensure_ascii=True, separators=(",", ":")).encode("utf-8")


def _sha256_hex(obj) -> str:
    return hashlib.sha256(_canonical(obj)).hexdigest()


def _is_number(v) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def _valid_number(v) -> bool:
    """Finite, nonnegative int/float; bool and NaN/inf/str rejected."""
    return _is_number(v) and v >= 0


# --- input loading -----------------------------------------------------------
def _extract_from_text(text: str) -> list:
    out = []
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("NAV_PERF "):
            payload = s[len("NAV_PERF "):].strip()
            try:
                obj = json.loads(payload)
            except json.JSONDecodeError:
                continue
            if isinstance(obj, dict):
                out.append(obj)
    return out


def _load_records_from_path(path: str) -> list:
    p = os.path.abspath(path)
    if os.path.isdir(p):
        records = []
        for name in ("engine.log", "ffi.log", "swift.log"):
            fp = os.path.join(p, name)
            if os.path.isfile(fp):
                records.extend(_extract_from_text(open(fp, encoding="utf-8").read()))
        return records
    if not os.path.isfile(p):
        raise OSError("report not found: %s" % path)
    raw = open(p, encoding="utf-8").read()
    if p.endswith(".json"):
        obj = json.loads(raw)
        if isinstance(obj, list):
            return obj
        if isinstance(obj, dict):
            if "records" in obj:
                return obj["records"]
            if "rust" in obj and "swift" in obj:
                return list(obj["rust"]) + list(obj["swift"])
            return obj.get("records", [])
    return _extract_from_text(raw)


def _parse_time_txt_max_rss(path: str):
    """macOS `/usr/bin/time -l` 'maximum resident set size' (bytes); None if absent."""
    if not os.path.isfile(path):
        return None
    text = open(path, encoding="utf-8", errors="replace").read()
    m = re.search(r"(\d+)\s+maximum resident set size", text)
    return int(m.group(1)) if m else None


def _find_swift_suite_rss(swift_report_path: str):
    """Suite-level process RSS evidence: time.txt inside the report dir or next to the report file."""
    p = os.path.abspath(swift_report_path)
    cand = os.path.join(p, "time.txt") if os.path.isdir(p) \
        else os.path.join(os.path.dirname(p), "time.txt")
    return _parse_time_txt_max_rss(cand)


# --- aggregation -------------------------------------------------------------
def _comparison_signature(metadata) -> dict:
    md = metadata if isinstance(metadata, dict) else {}
    return {k: md.get(k) for k in COMPARISON_METADATA_KEYS}


def _max_num(old, new):
    """Aggregate max over measured numbers only; non-numbers never poison the aggregate."""
    if not _is_number(new):
        return old
    return new if old is None else max(old, new)


def build_report(records: list, swift_suite_rss_bytes=None) -> dict:
    cases = {}
    producers = {}
    for r in records:
        probe = r.get("probe")
        if probe is not None and probe not in producers:
            producers[probe] = {
                "source_commit": r.get("source_commit"),
                "source_tree_sha256": r.get("source_tree_sha256"),
            }
        cid = r.get("case_id")
        op = r.get("operation")
        if cid is None or op is None:
            continue
        c = cases.setdefault(cid, {
            "category": r.get("category"),
            "probe": probe,
            "fixture_sha256": r.get("fixture_sha256"),
            "actual_total": r.get("actual_total"),
            "fixture_entry_count": r.get("fixture_entry_count"),
            "comparison_signature": _comparison_signature(r.get("metadata")),
            "ops": {},
        })
        o = c["ops"].setdefault(op, {"p99_ns": None, "peak_retained_bytes": None, "peak_rss_bytes": None})
        t = r.get("timing_ns") or {}
        o["p99_ns"] = _max_num(o["p99_ns"], t.get("p99"))
        m = r.get("memory") or {}
        o["peak_retained_bytes"] = _max_num(o["peak_retained_bytes"], m.get("retained_bytes"))
        o["peak_rss_bytes"] = _max_num(o["peak_rss_bytes"], m.get("peak_process_rss_bytes"))

    report = {
        "schema_version": 1,
        "producers": producers,
        "records": records,
        "cases": cases,
        "swift_suite_peak_rss": None,
    }
    if swift_suite_rss_bytes is not None:
        report["swift_suite_peak_rss"] = {
            "bytes": swift_suite_rss_bytes,
            "metric": "maximum resident set size",
            "scope": "swift_suite_aggregate",
            "source": "time.txt",
        }

    def agg(op):
        vals = [c["ops"][op]["p99_ns"] for c in cases.values()
                if op in c["ops"] and c["ops"][op]["p99_ns"] is not None]
        return max(vals) if vals else None

    for op, key in OP_AGG.items():
        report[key] = agg(op)
    mem_retained = [c["ops"]["memory"]["peak_retained_bytes"] for c in cases.values()
                    if "memory" in c["ops"] and c["ops"]["memory"]["peak_retained_bytes"] is not None]
    mem_rss = [c["ops"]["memory"]["peak_rss_bytes"] for c in cases.values()
               if "memory" in c["ops"] and c["ops"]["memory"]["peak_rss_bytes"] is not None]
    report["memory_peak_retained_bytes"] = max(mem_retained) if mem_retained else None
    report["memory_peak_rss_bytes"] = max(mem_rss) if mem_rss else None
    return report


# --- public API ---------------------------------------------------------------
def validate(report) -> Validation:
    if not isinstance(report, dict):
        return Validation(ok=False, errors=["report is not a dict"])
    errors = []
    if report.get("schema_version") != 1:
        errors.append("schema_version must be 1")
    records = report.get("records") or []
    if not records:
        errors.append("no records")
        return Validation(ok=False, errors=errors)

    seen = set()
    case_sig = {}
    case_meta_sig = {}
    case_ops = defaultdict(set)
    rounds_by = defaultdict(set)
    probe_identity = {}
    probes_present = set()
    categories_present = set()
    for r in records:
        cid = r.get("case_id")
        op = r.get("operation")
        cat = r.get("category")
        probe = r.get("probe")
        if r.get("schema_version") != 1:
            errors.append("record schema_version != 1: %s" % cid)
        if probe not in ALLOWED_PROBES:
            errors.append("unknown probe: %r" % probe)
        else:
            probes_present.add(probe)
        if cat not in ALLOWED_CATEGORIES:
            errors.append("unknown category: %r" % cat)
        else:
            categories_present.add(cat)
            if probe in ALLOWED_PROBES and probe != CATEGORY_PROBE[cat]:
                errors.append("probe %s does not match category %s (expected %s): %s"
                              % (probe, cat, CATEGORY_PROBE[cat], cid))
        if op not in ALLOWED_OPERATIONS:
            errors.append("unknown operation: %r" % op)
        elif cat in REQUIRED_OPS and op not in REQUIRED_OPS[cat]:
            errors.append("unknown operation %s for category %s" % (op, cat))
        commit = r.get("source_commit")
        tree = r.get("source_tree_sha256")
        if not commit:
            errors.append("record missing source_commit: %s" % cid)
        if not tree:
            errors.append("record missing source_tree_sha256: %s" % cid)
        if probe in ALLOWED_PROBES:
            ident = (commit, tree)
            if probe in probe_identity and probe_identity[probe] != ident:
                errors.append("mixed identity within probe %s (source_commit/source_tree_sha256): %s"
                              % (probe, cid))
            else:
                probe_identity[probe] = ident
        if r.get("round") not in ROUNDS:
            errors.append("round out of range %r: %s" % (r.get("round"), cid))
        if r.get("warmup_count") != WARMUP_COUNT:
            errors.append("warmup_count != %d: %s" % (WARMUP_COUNT, cid))
        if r.get("sample_count") != SAMPLE_COUNT:
            errors.append("sample_count != %d: %s" % (SAMPLE_COUNT, cid))
        if r.get("actual_total") is not None and not _valid_number(r.get("actual_total")):
            errors.append("actual_total invalid: %s" % cid)
        if cat in ("real-Engine", "real-FFI") and r.get("actual_total") is None:
            errors.append("actual_total missing (fixture_entry_count is not a substitute): %s" % cid)
        if op == "memory":
            mem = r.get("memory") or {}
            if mem.get("peak_process_rss_bytes") is None and mem.get("retained_bytes") is None:
                errors.append("memory peak missing: %s" % cid)
            for mk in ("peak_process_rss_bytes", "retained_bytes"):
                mv = mem.get(mk)
                if mv is not None and not _valid_number(mv):
                    errors.append("memory.%s invalid (need finite nonnegative number): %s" % (mk, cid))
        elif op in ALLOWED_OPERATIONS:
            t = r.get("timing_ns")
            if not isinstance(t, dict):
                errors.append("timing_ns missing for %s: %s" % (op, cid))
            else:
                vals = {}
                for tk in ("p50", "p95", "p99"):
                    tv = t.get(tk)
                    if not _valid_number(tv):
                        errors.append("timing_ns.%s invalid (need finite nonnegative number) for %s: %s"
                                      % (tk, op, cid))
                    vals[tk] = tv
                if all(_valid_number(v) for v in vals.values()) \
                        and not (vals["p50"] <= vals["p95"] <= vals["p99"]):
                    errors.append("timing_ns not monotonic p50<=p95<=p99 for %s: %s" % (op, cid))

        key = (cid, op, r.get("round"))
        if key in seen:
            errors.append("duplicate (case_id, operation, round): %r" % (key,))
        seen.add(key)
        sig = (probe, cat, r.get("fixture_sha256"), r.get("actual_total"))
        if cid in case_sig and case_sig[cid] != sig:
            errors.append("case %s inconsistent category/fixture/actual_total" % cid)
        else:
            case_sig[cid] = sig
        msig = _canonical(_comparison_signature(r.get("metadata")))
        if cid in case_meta_sig and case_meta_sig[cid] != msig:
            errors.append("case %s inconsistent comparison metadata across records" % cid)
        else:
            case_meta_sig[cid] = msig
        case_ops[cid].add(op)
        rounds_by[(cid, op)].add(r.get("round"))

    for (cid, op), rounds in rounds_by.items():
        missing = [x for x in ROUNDS if x not in rounds]
        if missing:
            errors.append("case %s op %s missing rounds %s" % (cid, op, missing))
    # I2: every allowed category must be present; an absent category cannot freeze a budget.
    for cat in ALLOWED_CATEGORIES:
        if cat not in categories_present:
            errors.append("missing required category %s" % cat)
    # I1: per-case required operations; a complete case cannot cover a deficient second case.
    for cid, ops in case_ops.items():
        cat = case_sig.get(cid, (None, None, None, None))[1]
        if cat in REQUIRED_OPS:
            for op in REQUIRED_OPS[cat]:
                if op not in ops:
                    errors.append("case %s missing required operation %s" % (cid, op))
    # Swift lane suite-level process RSS evidence (time.txt maximum resident set size).
    if "swift" in probes_present:
        s = report.get("swift_suite_peak_rss")
        if not isinstance(s, dict) or not _valid_number(s.get("bytes")) or s.get("bytes") <= 0:
            errors.append("swift suite peak RSS missing/invalid (time.txt maximum resident set size)")
    return Validation(ok=not errors, errors=sorted(set(errors)))


def freeze(baseline) -> dict:
    v = validate(baseline)
    if not v.ok:
        raise ValueError("cannot freeze invalid baseline: " + "; ".join(v.errors))
    budget = {
        "schema_version": 1,
        "baseline_digest": _sha256_hex(baseline),
        # deep copies: mutating the baseline afterwards must not alias-mutate the frozen budget
        "producers": copy.deepcopy(baseline["producers"]),
        "engine_key_hard_limit_ns": ENGINE_KEY_HARD_LIMIT_NS,
        "warm_nav_p99_ns": baseline["warm_nav_p99_ns"],
        "cold_publish_p99_ns": baseline["cold_publish_p99_ns"],
        "rebuild_p99_ns": baseline["rebuild_p99_ns"],
        "prefix_p99_ns": baseline["prefix_p99_ns"],
        "expand_collapse_p99_ns": baseline["expand_collapse_p99_ns"],
        "engine_key_p99_ns": baseline["engine_key_p99_ns"],
        "memory_peak_retained_bytes": baseline["memory_peak_retained_bytes"],
        "memory_peak_rss_bytes": baseline["memory_peak_rss_bytes"],
        "swift_suite_peak_rss": copy.deepcopy(baseline.get("swift_suite_peak_rss")),
        "cases": copy.deepcopy(baseline["cases"]),
    }
    budget["checksum"] = _sha256_hex({k: v for k, v in budget.items() if k != "checksum"})
    return budget


def compare(after, budget) -> Validation:
    if not isinstance(budget, dict):
        return Validation(ok=False, errors=["budget is not a dict"])
    errors = []
    expected = budget.get("checksum")
    if not expected:
        errors.append("budget missing checksum")
    elif _sha256_hex({k: v for k, v in budget.items() if k != "checksum"}) != expected:
        errors.append("budget checksum mismatch (tampered after freeze)")
    va = validate(after)
    if not va.ok:
        errors.extend("after report invalid: " + e for e in va.errors)
        return Validation(ok=False, errors=errors)

    limit = budget.get("engine_key_hard_limit_ns", ENGINE_KEY_HARD_LIMIT_NS)
    engine_key = after.get("engine_key_p99_ns")
    if _is_number(engine_key) and engine_key > limit:
        errors.append("engine_key p99 %d exceeds 5ms hard limit" % engine_key)

    for cid, bcase in budget.get("cases", {}).items():
        acase = after.get("cases", {}).get(cid)
        if acase is None:
            errors.append("after missing case %s" % cid)
            continue
        for f in ("category", "fixture_sha256", "actual_total"):
            if acase.get(f) != bcase.get(f):
                errors.append("case %s %s mismatch (after=%r budget=%r)"
                              % (cid, f, acase.get(f), bcase.get(f)))
        # structured comparison dimensions: any changed dimension fails, even if case_id matches
        bsig = bcase.get("comparison_signature")
        if not isinstance(bsig, dict):
            errors.append("budget case %s missing comparison signature" % cid)
        else:
            asig = acase.get("comparison_signature")
            asig = asig if isinstance(asig, dict) else {}
            for k in COMPARISON_METADATA_KEYS:
                if asig.get(k) != bsig.get(k):
                    errors.append("case %s comparison dimension %s changed (baseline=%r after=%r)"
                                  % (cid, k, bsig.get(k), asig.get(k)))
        for op, bop in bcase.get("ops", {}).items():
            aop = acase.get("ops", {}).get(op)
            if aop is None:
                errors.append("after case %s missing op %s" % (cid, op))
                continue
            # explicit None checks: a frozen zero threshold is still compared, never skipped as falsy
            if bop.get("p99_ns") is not None:
                av = aop.get("p99_ns")
                if not _is_number(av) or av > bop["p99_ns"]:
                    errors.append("case %s op %s p99 %r > budget %d"
                                  % (cid, op, av, bop["p99_ns"]))
            if bop.get("peak_retained_bytes") is not None:
                av = aop.get("peak_retained_bytes")
                if not _is_number(av) or av > bop["peak_retained_bytes"]:
                    errors.append("case %s op %s retained_bytes %r > budget %d"
                                  % (cid, op, av, bop["peak_retained_bytes"]))
            if bop.get("peak_rss_bytes") is not None:
                av = aop.get("peak_rss_bytes")
                if not _is_number(av) or av > bop["peak_rss_bytes"]:
                    errors.append("case %s op %s rss_bytes %r > budget %d"
                                  % (cid, op, av, bop["peak_rss_bytes"]))
    brss = budget.get("swift_suite_peak_rss")
    arss = after.get("swift_suite_peak_rss")
    if isinstance(brss, dict) and _valid_number(brss.get("bytes")):
        abytes = arss.get("bytes") if isinstance(arss, dict) else None
        if not _valid_number(abytes) or abytes > brss["bytes"]:
            errors.append("swift suite peak RSS %r > budget %d" % (abytes, brss["bytes"]))
    return Validation(ok=not errors, errors=errors)


def main(argv) -> int:
    if "--self-test" in argv:
        return _run_self_tests()
    parser = argparse.ArgumentParser(prog="candidate_navigation_perf")
    parser.add_argument("--phase", choices=["baseline", "after"], required=True)
    parser.add_argument("--rust-report", required=True)
    parser.add_argument("--swift-report", required=True)
    parser.add_argument("--budget", required=True)
    args = parser.parse_args(argv)

    try:
        rust_records = _load_records_from_path(args.rust_report)
        swift_records = _load_records_from_path(args.swift_report)
    except (OSError, ValueError) as e:
        print("error: cannot load source reports: %s" % e, file=sys.stderr)
        return 2
    # I2: both source lanes must be nonempty and carry their producer roles;
    # an empty Rust or Swift lane cannot freeze a budget.
    if not rust_records:
        print("error: rust report has no NAV_PERF records: %s" % args.rust_report, file=sys.stderr)
        return 2
    if not swift_records:
        print("error: swift report has no NAV_PERF records: %s" % args.swift_report, file=sys.stderr)
        return 2
    if not any(r.get("probe") in ("engine", "ffi") for r in rust_records):
        print("error: rust report contains no engine/ffi producer records", file=sys.stderr)
        return 2
    if not any(r.get("probe") == "swift" for r in swift_records):
        print("error: swift report contains no swift producer records", file=sys.stderr)
        return 2
    suite_rss = _find_swift_suite_rss(args.swift_report)
    report = build_report(rust_records + swift_records, swift_suite_rss_bytes=suite_rss)
    v = validate(report)
    if not v.ok:
        print("error: report invalid:", file=sys.stderr)
        for e in v.errors:
            print("  - %s" % e, file=sys.stderr)
        return 3
    if args.phase == "baseline":
        budget = freeze(report)
        with open(args.budget, "w", encoding="utf-8") as f:
            json.dump(budget, f, sort_keys=True, indent=2)
        print("froze budget: %s" % args.budget)
        return 0
    try:
        with open(args.budget, encoding="utf-8") as f:
            budget = json.load(f)
    except (OSError, ValueError) as e:
        print("error: cannot load budget: %s" % e, file=sys.stderr)
        return 2
    if not isinstance(budget, dict):
        print("error: budget is not a JSON object: %s" % args.budget, file=sys.stderr)
        return 2
    c = compare(report, budget)
    if c.ok:
        print("after: PASS")
        return 0
    print("after: FAIL", file=sys.stderr)
    for e in c.errors:
        print("  - %s" % e, file=sys.stderr)
    return 4


# --- self-test fixtures (synthetic unit data, NOT a measured baseline) -------
# Fixture identities are synthetic placeholders, never real commits/hashes.
RUST_LANE_COMMIT = "a" * 40
RUST_LANE_TREE = "b" * 64
SWIFT_LANE_COMMIT = "c" * 40
SWIFT_LANE_TREE = "d" * 64
_PROBE_FOR = {"real-Engine": "engine", "real-FFI": "ffi", "synthetic-layout": "swift"}


def _fixture_metadata(category):
    layout = category == "synthetic-layout"
    return {
        "os_build": "synthetic-build-1",
        "machine": "synthetic-arm64",
        "tool_versions": {"probe": "synthetic-0"},
        "font_postscript_name": "PingFangSC-Regular" if layout else None,
        "font_size_pt": 16 if layout else None,
        "width_pt": 420 if layout else None,
        "scale": 1 if layout else None,
        "logical_100hz_injection": True,
        "measured_scope": "synthetic-unit-fixture",
        "budget_cycle_ms": EXPERIMENT_BUDGET_CYCLE_MS,
    }


def _rec(case_id, category, operation, round_, probe=None, fixture_sha256="e" * 64,
         actual_total=128, fixture_entry_count=128, p50=1_000_000, p95=1_500_000,
         p99=2_000_000, peak_retained=100_000, peak_rss=5_000_000,
         source_commit=None, source_tree_sha256=None, metadata=None):
    if probe is None:
        probe = _PROBE_FOR[category]
    swift_lane = probe == "swift"
    timed = operation != "memory"
    return {
        "schema_version": 1,
        "probe": probe,
        "case_id": case_id,
        "category": category,
        "operation": operation,
        "round": round_,
        "warmup_count": WARMUP_COUNT,
        "sample_count": SAMPLE_COUNT,
        "fixture_sha256": fixture_sha256,
        "actual_total": actual_total,
        "fixture_entry_count": fixture_entry_count,
        "source_commit": source_commit or (SWIFT_LANE_COMMIT if swift_lane else RUST_LANE_COMMIT),
        "source_tree_sha256": source_tree_sha256 or (SWIFT_LANE_TREE if swift_lane else RUST_LANE_TREE),
        "metadata": metadata if metadata is not None else _fixture_metadata(category),
        "timing_ns": {"p50": p50, "p95": p95, "p99": p99} if timed else None,
        "memory": None if timed else {"peak_process_rss_bytes": peak_rss, "retained_bytes": peak_retained},
    }


def _valid_records():
    records = []

    def add_case(case_id, category, ops, **kw):
        for op in ops:
            for r in ROUNDS:
                records.append(_rec(case_id, category, op, r, **kw))

    add_case("engine-hom128", "real-Engine",
             ["engine_key", "cold_publish", "rebuild", "prefix_scan", "memory"])
    add_case("ffi-hom128", "real-FFI",
             ["warm_navigation", "cold_publish", "rebuild", "memory"])
    add_case("layout-420pt-scale1", "synthetic-layout",
             ["warm_navigation", "cold_publish", "prefix_scan", "expand_collapse", "memory"])
    return records


def _report(recs):
    rep = build_report(recs)
    rep["swift_suite_peak_rss"] = {
        "bytes": 268_435_456,
        "metric": "maximum resident set size",
        "scope": "swift_suite_aggregate",
        "source": "time.txt",
    }
    return rep


def _valid_report():
    return _report(_valid_records())


# --- self-tests --------------------------------------------------------------
def _run_self_tests():
    def t_identity_missing():
        recs = _valid_records()
        for r in recs:
            if r["probe"] == "engine":
                r["source_commit"] = ""
        v = validate(build_report(recs))
        assert v.ok is False and any("source_commit" in e for e in v.errors)

    def t_source_tree_hash_missing():
        recs = _valid_records()
        for r in recs:
            if r["probe"] == "engine":
                r["source_tree_sha256"] = ""
        v = validate(build_report(recs))
        assert v.ok is False and any("source_tree_sha256" in e for e in v.errors)

    def t_prefix_scan_missing():
        recs = [r for r in _valid_records()
                if not (r["category"] == "real-Engine" and r["operation"] == "prefix_scan")]
        v = validate(build_report(recs))
        assert v.ok is False and any("prefix_scan" in e for e in v.errors)

    def t_memory_peak_missing():
        recs = _valid_records()
        for r in recs:
            if r["operation"] == "memory":
                r["memory"] = None
        v = validate(build_report(recs))
        assert v.ok is False and any("peak" in e for e in v.errors)

    def t_rounds_complete_and_counts():
        recs = [r for r in _valid_records()
                if not (r["case_id"] == "engine-hom128" and r["category"] == "real-Engine"
                        and r["operation"] == "engine_key" and r["round"] == 4)]
        v = validate(build_report(recs))
        assert v.ok is False and any("missing rounds" in e for e in v.errors)

        recs2 = _valid_records()
        recs2[0]["sample_count"] = 9999
        assert validate(build_report(recs2)).ok is False

        recs3 = _valid_records()
        recs3[0]["warmup_count"] = 99
        assert validate(build_report(recs3)).ok is False

    def t_case_consistency():
        recs = _valid_records()
        for r in recs:
            if r["case_id"] == "engine-hom128" and r["operation"] == "cold_publish" and r["round"] == 1:
                r["fixture_sha256"] = "f" * 64
        v = validate(build_report(recs))
        assert v.ok is False and any("inconsistent" in e for e in v.errors)

    def t_fixture_entry_count_not_total():
        recs = _valid_records()
        for r in recs:
            if r["category"] in ("real-Engine", "real-FFI"):
                r["actual_total"] = None  # fixture_entry_count still present; must not substitute
        v = validate(build_report(recs))
        assert v.ok is False and any("actual_total" in e for e in v.errors)

    def t_unknown_and_duplicate():
        recs = _valid_records()
        recs[0]["probe"] = "bogus"
        assert validate(build_report(recs)).ok is False

        recs2 = _valid_records()
        recs2.append(_rec("engine-hom128", "real-Engine", "expand_collapse", 0))
        v2 = validate(build_report(recs2))
        assert v2.ok is False and any("expand_collapse" in e for e in v2.errors)

        recs3 = _valid_records()
        recs3.append(_rec("engine-hom128", "real-Engine", "engine_key", 0))
        v3 = validate(build_report(recs3))
        assert v3.ok is False and any("duplicate" in e for e in v3.errors)

    def t_freeze_preserves_values():
        base = _valid_report()
        budget = freeze(base)
        assert budget["warm_nav_p99_ns"] == base["warm_nav_p99_ns"]

    def t_freeze_has_digest_and_checksum():
        base = _valid_report()
        budget = freeze(base)
        assert budget["baseline_digest"] == _sha256_hex(base)
        assert budget["checksum"] == _sha256_hex({k: v for k, v in budget.items() if k != "checksum"})
        assert budget["engine_key_hard_limit_ns"] == ENGINE_KEY_HARD_LIMIT_NS

    def t_compare_tampered_budget_fails():
        budget = freeze(_valid_report())
        after = _valid_report()
        tampered = dict(budget)
        tampered["warm_nav_p99_ns"] = 1
        assert compare(after, tampered).ok is False

    def t_compare_within_budget_passes():
        budget = freeze(_valid_report())
        assert compare(_valid_report(), budget).ok is True

    def t_compare_over_budget_fails():
        budget = freeze(_valid_report())
        recs = _valid_records()
        for r in recs:
            if r["operation"] == "warm_navigation":
                r["timing_ns"]["p99"] = 1_000_000_000
        c = compare(_report(recs), budget)
        assert c.ok is False and any("warm" in e for e in c.errors)

    def t_engine_key_5ms_not_10ms():
        budget = freeze(_valid_report())
        recs = _valid_records()
        for r in recs:
            if r["operation"] == "engine_key":
                r["timing_ns"]["p99"] = 6_000_000  # 6ms: >5ms limit, <10ms experiment cycle
        c = compare(_report(recs), budget)
        assert c.ok is False and any("5ms" in e or "hard limit" in e for e in c.errors)

    def t_main_no_source_no_budget():
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            bp = os.path.join(d, "budget.json")
            rc = main(["--phase", "baseline",
                       "--rust-report", os.path.join(d, "nope.json"),
                       "--swift-report", os.path.join(d, "nope2.json"),
                       "--budget", bp])
            assert rc != 0
            assert not os.path.exists(bp)

    def _write_lane_files(d, recs):
        rust = os.path.join(d, "rust.json")
        swift = os.path.join(d, "swift.json")
        json.dump([r for r in recs if r["probe"] in ("engine", "ffi")], open(rust, "w"))
        json.dump([r for r in recs if r["probe"] == "swift"], open(swift, "w"))
        open(os.path.join(d, "time.txt"), "w").write("   268435456  maximum resident set size\n")
        return rust, swift

    def t_main_baseline_writes_budget():
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            rust, swift = _write_lane_files(d, _valid_records())
            bp = os.path.join(d, "budget.json")
            rc = main(["--phase", "baseline", "--rust-report", rust,
                       "--swift-report", swift, "--budget", bp])
            assert rc == 0
            assert os.path.exists(bp)
            loaded = json.load(open(bp))
            assert loaded.get("checksum") and loaded.get("baseline_digest")
            assert loaded["producers"]["swift"]["source_commit"] == SWIFT_LANE_COMMIT
            assert loaded["swift_suite_peak_rss"]["bytes"] == 268435456

    def t_missing_entire_category_fails():
        recs = [r for r in _valid_records() if r["category"] != "synthetic-layout"]
        v = validate(_report(recs))
        assert v.ok is False and any("synthetic-layout" in e for e in v.errors)

    def t_empty_or_wrong_lane_cli_fails():
        import tempfile
        # empty Swift lane: must not freeze a budget
        with tempfile.TemporaryDirectory() as d:
            recs = _valid_records()
            rust, swift = _write_lane_files(d, recs)
            json.dump([], open(swift, "w"))
            bp = os.path.join(d, "budget.json")
            rc = main(["--phase", "baseline", "--rust-report", rust,
                       "--swift-report", swift, "--budget", bp])
            assert rc != 0 and not os.path.exists(bp)
        # wrong producer role: swift records delivered as the rust report
        with tempfile.TemporaryDirectory() as d2:
            rust = os.path.join(d2, "rust.json")
            swift = os.path.join(d2, "swift.json")
            swift_recs = [r for r in _valid_records() if r["probe"] == "swift"]
            json.dump(swift_recs, open(rust, "w"))
            json.dump(swift_recs, open(swift, "w"))
            open(os.path.join(d2, "time.txt"), "w").write("268435456 maximum resident set size\n")
            bp2 = os.path.join(d2, "budget.json")
            rc2 = main(["--phase", "baseline", "--rust-report", rust,
                        "--swift-report", swift, "--budget", bp2])
            assert rc2 != 0 and not os.path.exists(bp2)

    def t_case_missing_op_not_covered_by_complete_case():
        # I1: a complete case must not cover a deficient second case of the same category
        recs = _valid_records()
        for op in ["engine_key", "cold_publish", "rebuild", "memory"]:  # no prefix_scan
            for rd in ROUNDS:
                recs.append(_rec("engine-hom4k", "real-Engine", op, rd,
                                 fixture_sha256="f" * 64, actual_total=4096))
        v = validate(_report(recs))
        assert v.ok is False and any("engine-hom4k" in e and "prefix_scan" in e for e in v.errors)

    def t_within_probe_mixed_identity_fails():
        recs = _valid_records()
        for r in recs:
            if r["probe"] == "ffi" and r["operation"] == "rebuild" and r["round"] == 0:
                r["source_commit"] = "f" * 40
        v = validate(_report(recs))
        assert v.ok is False and any("mixed identity" in e and "ffi" in e for e in v.errors)

    def t_distinct_producer_identities_ok():
        # legitimate: independently built Rust and Swift harnesses have different identities
        rep = _valid_report()
        v = validate(rep)
        assert v.ok is True, v.errors
        commits = {p["source_commit"] for p in rep["producers"].values()}
        assert commits == {RUST_LANE_COMMIT, SWIFT_LANE_COMMIT}

    def t_comparison_dimension_change_fails():
        budget = freeze(_valid_report())
        for dim, val in (("width_pt", 500),
                         ("font_postscript_name", "Helvetica"),
                         ("measured_scope", "other-scope")):
            recs = _valid_records()
            for r in recs:
                if r["case_id"] == "layout-420pt-scale1":
                    r["metadata"][dim] = val
            c = compare(_report(recs), budget)
            assert c.ok is False and any(dim in e for e in c.errors), dim

    def t_malformed_budget_controlled_exit():
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            rust, swift = _write_lane_files(d, _valid_records())
            bp = os.path.join(d, "budget.json")
            open(bp, "w").write("{not valid json")
            rc = main(["--phase", "after", "--rust-report", rust,
                       "--swift-report", swift, "--budget", bp])
            assert rc == 2
            open(bp, "w").write("[1, 2, 3]")
            rc = main(["--phase", "after", "--rust-report", rust,
                       "--swift-report", swift, "--budget", bp])
            assert rc == 2

    def t_freeze_deep_copy_preserves_budget():
        base = _valid_report()
        budget = freeze(base)
        base["cases"]["engine-hom128"]["ops"]["engine_key"]["p99_ns"] = 42
        assert budget["cases"]["engine-hom128"]["ops"]["engine_key"]["p99_ns"] != 42

    def t_invalid_timing_values_rejected():
        for bad in (-1, float("nan"), "fast"):
            recs = _valid_records()
            recs[0]["timing_ns"]["p99"] = bad
            assert validate(build_report(recs)).ok is False, repr(bad)
        recs = _valid_records()
        recs[0]["timing_ns"]["p50"] = 9_000_000  # p50 > p95: non-monotonic
        assert validate(build_report(recs)).ok is False

    def t_zero_threshold_compared():
        # a frozen zero threshold must still be compared, not skipped as falsy
        base_recs = _valid_records()
        for r in base_recs:
            if r["operation"] == "warm_navigation":
                r["timing_ns"] = {"p50": 0, "p95": 0, "p99": 0}
        budget = freeze(_report(base_recs))
        after_recs = _valid_records()
        for r in after_recs:
            if r["operation"] == "warm_navigation":
                r["timing_ns"] = {"p50": 0, "p95": 0, "p99": 0}
        for r in after_recs:
            if r["operation"] == "warm_navigation" and r["case_id"] == "ffi-hom128" and r["round"] == 2:
                r["timing_ns"]["p99"] = 1
        c = compare(_report(after_recs), budget)
        assert c.ok is False and any("warm_navigation" in e for e in c.errors)

    def t_swift_suite_rss_required_and_parsed():
        rep = build_report(_valid_records())  # no suite RSS evidence attached
        v = validate(rep)
        assert v.ok is False and any("RSS" in e for e in v.errors)
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            tp = os.path.join(d, "time.txt")
            open(tp, "w").write("        0.61 real         0.44 user\n   268435456  maximum resident set size\n")
            assert _parse_time_txt_max_rss(tp) == 268435456
            assert _parse_time_txt_max_rss(os.path.join(d, "nope.txt")) is None

    tests = [
        ("identity_missing", t_identity_missing),
        ("source_tree_hash_missing", t_source_tree_hash_missing),
        ("prefix_scan_missing", t_prefix_scan_missing),
        ("memory_peak_missing", t_memory_peak_missing),
        ("rounds_complete_and_counts", t_rounds_complete_and_counts),
        ("case_consistency", t_case_consistency),
        ("fixture_entry_count_not_total", t_fixture_entry_count_not_total),
        ("unknown_and_duplicate", t_unknown_and_duplicate),
        ("freeze_preserves_values", t_freeze_preserves_values),
        ("freeze_has_digest_and_checksum", t_freeze_has_digest_and_checksum),
        ("compare_tampered_budget_fails", t_compare_tampered_budget_fails),
        ("compare_within_budget_passes", t_compare_within_budget_passes),
        ("compare_over_budget_fails", t_compare_over_budget_fails),
        ("engine_key_5ms_not_10ms", t_engine_key_5ms_not_10ms),
        ("main_no_source_no_budget", t_main_no_source_no_budget),
        ("main_baseline_writes_budget", t_main_baseline_writes_budget),
        ("missing_entire_category_fails", t_missing_entire_category_fails),
        ("empty_or_wrong_lane_cli_fails", t_empty_or_wrong_lane_cli_fails),
        ("case_missing_op_not_covered_by_complete_case", t_case_missing_op_not_covered_by_complete_case),
        ("within_probe_mixed_identity_fails", t_within_probe_mixed_identity_fails),
        ("distinct_producer_identities_ok", t_distinct_producer_identities_ok),
        ("comparison_dimension_change_fails", t_comparison_dimension_change_fails),
        ("malformed_budget_controlled_exit", t_malformed_budget_controlled_exit),
        ("freeze_deep_copy_preserves_budget", t_freeze_deep_copy_preserves_budget),
        ("invalid_timing_values_rejected", t_invalid_timing_values_rejected),
        ("zero_threshold_compared", t_zero_threshold_compared),
        ("swift_suite_rss_required_and_parsed", t_swift_suite_rss_required_and_parsed),
    ]
    failed = []
    for name, fn in tests:
        try:
            fn()
            print("PASS %s" % name)
        except Exception as e:  # noqa: BLE001
            failed.append(name)
            print("FAIL %s: %s: %s" % (name, type(e).__name__, e))
    print("self-test: %d passed, %d failed" % (len(tests) - len(failed), len(failed)))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
