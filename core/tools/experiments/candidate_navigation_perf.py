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
"""

import argparse
import hashlib
import json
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
REQUIRED_OPS = {
    "real-Engine": ("engine_key", "warm_navigation", "cold_publish", "prefix_scan", "memory"),
    "real-FFI": ("warm_navigation", "cold_publish", "rebuild", "memory"),
    "synthetic-layout": ("warm_navigation", "cold_publish", "prefix_scan", "expand_collapse", "memory"),
}
# operation -> aggregate report key (timed ops)
OP_AGG = {
    "engine_key": "engine_key_p99_ns",
    "warm_navigation": "warm_nav_p99_ns",
    "cold_publish": "cold_publish_p99_ns",
    "rebuild": "rebuild_p99_ns",
    "prefix_scan": "prefix_p99_ns",
    "expand_collapse": "expand_collapse_p99_ns",
}


@dataclass
class Validation:
    ok: bool
    errors: list = field(default_factory=list)


# --- canonical JSON + sha256 -------------------------------------------------
def _canonical(obj) -> bytes:
    return json.dumps(obj, sort_keys=True, ensure_ascii=True, separators=(",", ":")).encode("utf-8")


def _sha256_hex(obj) -> str:
    return hashlib.sha256(_canonical(obj)).hexdigest()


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


# --- aggregation -------------------------------------------------------------
def build_report(records: list) -> dict:
    cases = {}
    for r in records:
        cid = r.get("case_id")
        op = r.get("operation")
        if cid is None or op is None:
            continue
        c = cases.setdefault(cid, {
            "category": r.get("category"),
            "probe": r.get("probe"),
            "fixture_sha256": r.get("fixture_sha256"),
            "actual_total": r.get("actual_total"),
            "fixture_entry_count": r.get("fixture_entry_count"),
            "ops": {},
        })
        o = c["ops"].setdefault(op, {"p99_ns": 0, "peak_retained_bytes": 0, "peak_rss_bytes": 0})
        t = r.get("timing_ns") or {}
        if t.get("p99") is not None:
            o["p99_ns"] = max(o["p99_ns"], t["p99"])
        m = r.get("memory") or {}
        if m.get("retained_bytes") is not None:
            o["peak_retained_bytes"] = max(o["peak_retained_bytes"], m["retained_bytes"])
        if m.get("peak_process_rss_bytes") is not None:
            o["peak_rss_bytes"] = max(o["peak_rss_bytes"], m["peak_process_rss_bytes"])

    report = {
        "schema_version": 1,
        "source_commit": (records[0].get("source_commit") if records else ""),
        "source_tree_sha256": (records[0].get("source_tree_sha256") if records else ""),
        "records": records,
        "cases": cases,
    }

    def agg(op):
        return max((c["ops"][op]["p99_ns"] for c in cases.values() if op in c["ops"]), default=0)

    for op, key in OP_AGG.items():
        report[key] = agg(op)
    report["memory_peak_retained_bytes"] = max(
        (c["ops"]["memory"]["peak_retained_bytes"] for c in cases.values() if "memory" in c["ops"]), default=0)
    report["memory_peak_rss_bytes"] = max(
        (c["ops"]["memory"]["peak_rss_bytes"] for c in cases.values() if "memory" in c["ops"]), default=0)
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
    if not report.get("source_commit"):
        errors.append("source_commit missing (identity)")
    if not report.get("source_tree_sha256"):
        errors.append("source_tree_sha256 missing (source-tree hash)")

    seen = set()
    case_sig = {}
    rounds_by = defaultdict(set)
    present = defaultdict(set)
    for r in records:
        cid = r.get("case_id")
        op = r.get("operation")
        cat = r.get("category")
        if r.get("schema_version") != 1:
            errors.append("record schema_version != 1: %s" % cid)
        if r.get("probe") not in ALLOWED_PROBES:
            errors.append("unknown probe: %r" % r.get("probe"))
        if cat not in ALLOWED_CATEGORIES:
            errors.append("unknown category: %r" % cat)
        if op not in ALLOWED_OPERATIONS:
            errors.append("unknown operation: %r" % op)
        elif cat in REQUIRED_OPS and op not in REQUIRED_OPS[cat]:
            errors.append("unknown operation %s for category %s" % (op, cat))
        if not r.get("source_commit"):
            errors.append("record missing source_commit: %s" % cid)
        if not r.get("source_tree_sha256"):
            errors.append("record missing source_tree_sha256: %s" % cid)
        if r.get("source_commit") != report.get("source_commit"):
            errors.append("mixed source_commit: %s" % cid)
        if r.get("source_tree_sha256") != report.get("source_tree_sha256"):
            errors.append("mixed source_tree_sha256: %s" % cid)
        if r.get("round") not in ROUNDS:
            errors.append("round out of range %r: %s" % (r.get("round"), cid))
        if r.get("warmup_count") != WARMUP_COUNT:
            errors.append("warmup_count != %d: %s" % (WARMUP_COUNT, cid))
        if r.get("sample_count") != SAMPLE_COUNT:
            errors.append("sample_count != %d: %s" % (SAMPLE_COUNT, cid))
        if cat in ("real-Engine", "real-FFI") and r.get("actual_total") is None:
            errors.append("actual_total missing (fixture_entry_count is not a substitute): %s" % cid)
        if op == "memory":
            mem = r.get("memory") or {}
            if mem.get("peak_process_rss_bytes") is None and mem.get("retained_bytes") is None:
                errors.append("memory peak missing: %s" % cid)
        elif not (r.get("timing_ns") or {}).get("p99"):
            errors.append("timing_ns.p99 missing for %s: %s" % (op, cid))

        key = (cid, op, r.get("round"))
        if key in seen:
            errors.append("duplicate (case_id, operation, round): %r" % (key,))
        seen.add(key)
        sig = (r.get("probe"), cat, r.get("fixture_sha256"), r.get("actual_total"))
        if cid in case_sig and case_sig[cid] != sig:
            errors.append("case %s inconsistent category/fixture/actual_total" % cid)
        else:
            case_sig[cid] = sig
        rounds_by[(cid, op)].add(r.get("round"))
        present[cat].add(op)

    for (cid, op), rounds in rounds_by.items():
        missing = [x for x in ROUNDS if x not in rounds]
        if missing:
            errors.append("case %s op %s missing rounds %s" % (cid, op, missing))
    for cat, ops in REQUIRED_OPS.items():
        if cat in present:
            for op in ops:
                if op not in present[cat]:
                    errors.append("missing required operation %s for category %s" % (op, cat))
    return Validation(ok=not errors, errors=sorted(set(errors)))


def freeze(baseline) -> dict:
    v = validate(baseline)
    if not v.ok:
        raise ValueError("cannot freeze invalid baseline: " + "; ".join(v.errors))
    budget = {
        "schema_version": 1,
        "baseline_digest": _sha256_hex(baseline),
        "source_commit": baseline["source_commit"],
        "source_tree_sha256": baseline["source_tree_sha256"],
        "engine_key_hard_limit_ns": ENGINE_KEY_HARD_LIMIT_NS,
        "warm_nav_p99_ns": baseline["warm_nav_p99_ns"],
        "cold_publish_p99_ns": baseline["cold_publish_p99_ns"],
        "rebuild_p99_ns": baseline["rebuild_p99_ns"],
        "prefix_p99_ns": baseline["prefix_p99_ns"],
        "expand_collapse_p99_ns": baseline["expand_collapse_p99_ns"],
        "engine_key_p99_ns": baseline["engine_key_p99_ns"],
        "memory_peak_retained_bytes": baseline["memory_peak_retained_bytes"],
        "memory_peak_rss_bytes": baseline["memory_peak_rss_bytes"],
        "cases": baseline["cases"],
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
    if after.get("engine_key_p99_ns", 0) > limit:
        errors.append("engine_key p99 %d exceeds 5ms hard limit" % after["engine_key_p99_ns"])

    for cid, bcase in budget.get("cases", {}).items():
        acase = after.get("cases", {}).get(cid)
        if acase is None:
            errors.append("after missing case %s" % cid)
            continue
        for f in ("category", "fixture_sha256", "actual_total"):
            if acase.get(f) != bcase.get(f):
                errors.append("case %s %s mismatch (after=%r budget=%r)"
                              % (cid, f, acase.get(f), bcase.get(f)))
        for op, bop in bcase.get("ops", {}).items():
            aop = acase.get("ops", {}).get(op)
            if aop is None:
                errors.append("after case %s missing op %s" % (cid, op))
                continue
            if bop.get("p99_ns") and aop.get("p99_ns", 0) > bop["p99_ns"]:
                errors.append("case %s op %s p99 %d > budget %d"
                              % (cid, op, aop["p99_ns"], bop["p99_ns"]))
            if bop.get("peak_retained_bytes") and aop.get("peak_retained_bytes", 0) > bop["peak_retained_bytes"]:
                errors.append("case %s op %s retained_bytes %d > budget %d"
                              % (cid, op, aop["peak_retained_bytes"], bop["peak_retained_bytes"]))
            if bop.get("peak_rss_bytes") and aop.get("peak_rss_bytes", 0) > bop["peak_rss_bytes"]:
                errors.append("case %s op %s rss_bytes %d > budget %d"
                              % (cid, op, aop["peak_rss_bytes"], bop["peak_rss_bytes"]))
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
    records = rust_records + swift_records
    if not records:
        print("error: no NAV_PERF records from either report", file=sys.stderr)
        return 2
    report = build_report(records)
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
    with open(args.budget, encoding="utf-8") as f:
        budget = json.load(f)
    c = compare(report, budget)
    if c.ok:
        print("after: PASS")
        return 0
    print("after: FAIL", file=sys.stderr)
    for e in c.errors:
        print("  - %s" % e, file=sys.stderr)
    return 4


# --- self-test fixtures (synthetic unit data, NOT a measured baseline) -------
def _rec(case_id, category, operation, round_, probe="engine", fixture_sha256="a" * 64,
         actual_total=128, fixture_entry_count=128, p99=2_000_000, peak_retained=100_000,
         peak_rss=5_000_000):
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
        "source_commit": "1ff878b7138cc25519902778ccdb3bc581d8cecc",
        "source_tree_sha256": "b" * 64,
        "metadata": {"logical_100hz_injection": True, "budget_cycle_ms": EXPERIMENT_BUDGET_CYCLE_MS},
        "timing_ns": {"p50": 1_000_000, "p95": 1_500_000, "p99": p99} if timed else None,
        "memory": None if timed else {"peak_process_rss_bytes": peak_rss, "retained_bytes": peak_retained},
    }


def _valid_records():
    records = []

    def add_case(case_id, category, probe, ops, **kw):
        for op in ops:
            for r in ROUNDS:
                records.append(_rec(case_id, category, op, r, probe=probe, **kw))

    add_case("engine-hom128", "real-Engine", "engine",
             ["engine_key", "warm_navigation", "cold_publish", "prefix_scan", "memory"])
    add_case("ffi-hom128", "real-FFI", "ffi",
             ["warm_navigation", "cold_publish", "rebuild", "memory"])
    add_case("layout-420pt-scale1", "synthetic-layout", "swift",
             ["warm_navigation", "cold_publish", "prefix_scan", "expand_collapse", "memory"])
    return records


def _valid_report():
    return build_report(_valid_records())


# --- self-tests --------------------------------------------------------------
def _run_self_tests():
    def t_identity_missing():
        rep = _valid_report()
        rep["source_commit"] = ""
        v = validate(rep)
        assert v.ok is False and any("source_commit" in e for e in v.errors)

    def t_source_tree_hash_missing():
        rep = _valid_report()
        rep["source_tree_sha256"] = ""
        v = validate(rep)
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
            if r["case_id"] == "engine-hom128" and r["operation"] == "warm_navigation" and r["round"] == 1:
                r["fixture_sha256"] = "c" * 64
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
        recs2.append(_rec("engine-hom128", "real-Engine", "rebuild", 0, probe="engine"))
        v2 = validate(build_report(recs2))
        assert v2.ok is False and any("rebuild" in e for e in v2.errors)

        recs3 = _valid_records()
        recs3.append(_rec("engine-hom128", "real-Engine", "engine_key", 0, probe="engine"))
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
        base = _valid_report()
        budget = freeze(base)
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
        c = compare(build_report(recs), budget)
        assert c.ok is False and any("warm" in e for e in c.errors)

    def t_engine_key_5ms_not_10ms():
        budget = freeze(_valid_report())
        recs = _valid_records()
        for r in recs:
            if r["operation"] == "engine_key":
                r["timing_ns"]["p99"] = 6_000_000  # 6ms: >5ms limit, <10ms experiment cycle
        c = compare(build_report(recs), budget)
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

    def t_main_baseline_writes_budget():
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            recs = _valid_records()
            rust = os.path.join(d, "rust.json")
            swift = os.path.join(d, "swift.json")
            json.dump([r for r in recs if r["probe"] in ("engine", "ffi")], open(rust, "w"))
            json.dump([r for r in recs if r["probe"] == "swift"], open(swift, "w"))
            bp = os.path.join(d, "budget.json")
            rc = main(["--phase", "baseline", "--rust-report", rust,
                       "--swift-report", swift, "--budget", bp])
            assert rc == 0
            assert os.path.exists(bp)
            loaded = json.load(open(bp))
            assert loaded.get("checksum") and loaded.get("baseline_digest")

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
