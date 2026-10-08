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

Adapter 输入契约（2026-10-07 修订）：完整 baseline/after 必须独立声明 expected_matrix，
    结构为 {workload: {case_id: {category, operations: {operation: [variant, ...]}}}}。
    case_id 在整个矩阵内唯一；每个 case 声明所属类别的全部 REQUIRED_OPS。
    每个 scope 声明全部 variants；旧无 variant
    scope 显式写 [null]（固定 LEGACY_VARIANTS），不能根据 records 自动选择 legacy 模式。
    所有类别都必须声明，所有声明 scope 都必须有且仅有 5 rounds；额外 scope 也拒绝。
    CLI JSON envelope 带 records 和 expected_matrix；日志目录可带 contract.json 声明矩阵。
    两个 lane 可共用一份完整矩阵；若各自声明，两份必须相同。裸数组/日志没有契约时拒绝，
    当前 probe 的合法 partial scope 仍只是测量片段，不可直接冻结完整预算。

Aggregate report schema (runner-internal, built by build_report):
    schema_version: 1
    expected_matrix: 上述独立于观测 records 的完整声明
    producers: {probe: {"source_commit", "source_tree_sha256"}}  # identity is per-producer;
        consistent within each producer, legitimately distinct across producers (the Rust
        and Swift harnesses are built independently). Never rewritten to integration HEAD.
    records: the raw NAV_PERF records
    cases[case_id]: {category, workload, probe, fixture_sha256, actual_total, fixture_entry_count,
                     comparison_signature, ops}
    ops[operation].variants[variant]: per-scope measurements + comparison_signature;
        empty key denotes legacy records without variant. Operation aggregates are display
        summaries only. The case signature describes its first record, not all operations.
    comparison_signature: documented structured comparison dimensions extracted from record
        metadata, per operation/variant; a changed dimension fails compare even if case_id matches:
        os_build, machine, tool_versions, font_postscript_name, font_size_pt, width_pt,
        scale, logical_100hz_injection, measured_scope, variant. Null only where genuinely not
        applicable (e.g. font/width/scale for non-layout cases, injection for operation timings).
        Raw Swift field names are explicitly mapped by the local adapter. Code commit/hash are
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
LEGACY_VARIANTS = (None,)  # 旧记录的明确 variant 集，永不从观测值推导。
ALLOWED_PROBES = ("engine", "ffi", "swift", "swiftffi")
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
    "synthetic-layout": ("warm_navigation", "cold_publish", "rebuild", "prefix_scan", "expand_collapse", "memory"),
}
# Each category is produced by exactly one probe role.
CATEGORY_PROBE = {"real-Engine": "engine", "real-FFI": "ffi", "synthetic-layout": "swift"}
# 2026-10-07 修订（Swift real-FFI 切片）：swift 探针经真实 FFI + 真实字体布局产出的 real-FFI
# case 以 case_id 前缀区分；它由独立 producer 角色 swiftffi 独占（与 synthetic swift 不同源码身份，
# 不得混成同一 producer identity），ops 与 ffi lane 相同（prefix 参考成本由 real-Engine
# 与 synthetic-layout 覆盖；4096 逐页前向扫描实测约 15h，裁决见 ledger）。其它 real-FFI case 仍只属 ffi。
SWIFT_FFI_CASE_PREFIX = "swiftffi-"
SWIFT_FFI_REQUIRED_OPS = ("warm_navigation", "cold_publish", "rebuild", "memory")


def _is_swift_ffi_case(category, case_id):
    return category == "real-FFI" and isinstance(case_id, str) and case_id.startswith(SWIFT_FFI_CASE_PREFIX)


def _required_ops(category, case_id):
    return SWIFT_FFI_REQUIRED_OPS if _is_swift_ffi_case(category, case_id) else REQUIRED_OPS[category]


def _expected_probe(category, case_id):
    return "swiftffi" if _is_swift_ffi_case(category, case_id) else CATEGORY_PROBE[category]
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


def _load_expected_matrix_from_path(path: str):
    """读取独立声明；裸 NAV_PERF 日志和数组不隐式生成矩阵。"""
    p = os.path.abspath(path)
    if os.path.isdir(p):
        p = os.path.join(p, "contract.json")
        if not os.path.isfile(p):
            return None
    if not p.endswith(".json"):
        return None
    with open(p, encoding="utf-8") as f:
        obj = json.load(f)
    return obj.get("expected_matrix") if isinstance(obj, dict) else None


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


def _find_swiftffi_suite_rss(swift_report_path: str):
    """swiftffi 测量是独立 xctest 进程；其 RSS 证据是同目录 time-swiftffi.txt。"""
    p = os.path.abspath(swift_report_path)
    cand = os.path.join(p, "time-swiftffi.txt") if os.path.isdir(p) \
        else os.path.join(os.path.dirname(p), "time-swiftffi.txt")
    return _parse_time_txt_max_rss(cand)


# --- aggregation -------------------------------------------------------------
def _normalize_metadata(metadata) -> dict:
    """本地 Swift adapter：保留原字段，显式映射，不补造测量身份。"""
    md = dict(metadata) if isinstance(metadata, dict) else {}
    for raw, canonical in (("font_postscript", "font_postscript_name"),
                           ("font_size", "font_size_pt"), ("width", "width_pt"),
                           ("measurement_scope", "measured_scope")):
        if canonical not in md and raw in md:
            md[canonical] = md[raw]
    if "tool_versions" not in md and "swift_version" in md:
        md["tool_versions"] = {"swift": md["swift_version"]}
    if md.get("logical_100hz_injection") == "N/A":
        md["logical_100hz_injection"] = None
    return md


def _variant(record):
    value = record.get("variant")
    if value is None:
        metadata = record.get("metadata")
        value = metadata.get("variant") if isinstance(metadata, dict) else None
    if value is None:
        return None  # 旧记录无 variant，独立于任何具名 variant。
    if not isinstance(value, str) or not value.strip():
        return ""  # validate 拒绝，不伪装为旧记录。
    return re.sub(r"[\s-]+", "_", value.strip().lower())


def _variant_key(variant):
    return "" if variant is None else variant


def _comparison_signature(metadata, variant=None) -> dict:
    md = _normalize_metadata(metadata)
    return {**{k: md.get(k) for k in COMPARISON_METADATA_KEYS}, "variant": variant}


def _metadata_errors(record):
    md = _normalize_metadata(record.get("metadata"))
    required = ("font_postscript_name", "font_size_pt", "width_pt", "scale", "measured_scope") \
        if record.get("category") == "synthetic-layout" else \
        ("os_build", "machine", "tool_versions", "measured_scope")
    errors = []
    for key in required:
        value = md.get(key)
        if key in ("font_size_pt", "width_pt", "scale"):
            valid = _is_number(value) and value > 0
        elif key == "tool_versions":
            valid = isinstance(value, dict) and bool(value) and all(
                isinstance(k, str) and k.strip() and isinstance(v, str) and v.strip()
                for k, v in value.items())
        else:
            valid = isinstance(value, str) and bool(value.strip())
        if not valid:
            errors.append("metadata.%s missing/invalid: %s" % (key, record.get("case_id")))
    injection = md.get("logical_100hz_injection")
    # 单独 operation timing 不等于输入节拍实验，允许显式 N/A 或省略。
    if injection is not None and injection != "N/A" and not isinstance(injection, bool):
        errors.append("metadata.logical_100hz_injection invalid: %s" % record.get("case_id"))
    return errors


def _max_num(old, new):
    """Aggregate max over measured numbers only; non-numbers never poison the aggregate."""
    if not _is_number(new):
        return old
    return new if old is None else max(old, new)


def build_report(records: list, swift_suite_rss_bytes=None, expected_matrix=None,
                 swiftffi_suite_rss_bytes=None) -> dict:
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
            "workload": r.get("workload"),
            "probe": probe,
            "fixture_sha256": r.get("fixture_sha256"),
            "actual_total": r.get("actual_total"),
            "fixture_entry_count": r.get("fixture_entry_count"),
            "comparison_signature": _comparison_signature(r.get("metadata"), _variant(r)),
            "ops": {},
        })
        o = c["ops"].setdefault(op, {
            "p99_ns": None, "peak_retained_bytes": None, "peak_rss_bytes": None, "variants": {},
        })
        variant = _variant(r)
        scope = o["variants"].setdefault(_variant_key(variant), {
            "comparison_signature": _comparison_signature(r.get("metadata"), variant),
            "p99_ns": None, "peak_retained_bytes": None, "peak_rss_bytes": None,
        })
        t = r.get("timing_ns") or {}
        m = r.get("memory") or {}
        # 顶层最大值仅作汇总；compare 必须逐 operation/variant 比较。
        for target in (o, scope):
            target["p99_ns"] = _max_num(target["p99_ns"], t.get("p99"))
            target["peak_retained_bytes"] = _max_num(target["peak_retained_bytes"], m.get("retained_bytes"))
            target["peak_rss_bytes"] = _max_num(target["peak_rss_bytes"], m.get("peak_process_rss_bytes"))

    report = {
        "schema_version": 1,
        "expected_matrix": copy.deepcopy(expected_matrix),
        "producers": producers,
        "records": records,
        "cases": cases,
        "swift_suite_peak_rss": None,
        "swiftffi_suite_peak_rss": None,
    }
    if swiftffi_suite_rss_bytes is not None:
        report["swiftffi_suite_peak_rss"] = {
            "bytes": swiftffi_suite_rss_bytes,
            "metric": "maximum resident set size",
            "scope": "swiftffi_suite_aggregate",
            "source": "time-swiftffi.txt",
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


def _declared_scopes(matrix):
    """校验声明并展开 scope；绝不读取 records 推导必需维度。"""
    errors, scopes, categories, cases = [], {}, set(), set()
    if not isinstance(matrix, dict) or not matrix:
        return {}, ["expected_matrix missing/invalid (declare the complete workload/case/operation/variant matrix)"]
    for workload, declared_cases in matrix.items():
        if not isinstance(workload, str) or not workload.strip() or not isinstance(declared_cases, dict) or not declared_cases:
            errors.append("expected_matrix workload/cases invalid: %r" % workload)
            continue
        for cid, case in declared_cases.items():
            if not isinstance(cid, str) or not cid.strip() or not isinstance(case, dict):
                errors.append("expected_matrix case invalid: %r" % cid)
                continue
            if cid in cases:
                errors.append("expected_matrix case_id reused across workloads: %s" % cid)
            cases.add(cid)
            cat, ops = case.get("category"), case.get("operations")
            if not isinstance(cat, str) or cat not in REQUIRED_OPS or not isinstance(ops, dict):
                errors.append("expected_matrix category/operations invalid: %s" % cid)
                continue
            categories.add(cat)
            if set(ops) != set(_required_ops(cat, cid)):
                errors.append("expected_matrix case %s must declare required operations %s"
                              % (cid, _required_ops(cat, cid)))
            for op, variants in ops.items():
                if not isinstance(variants, list) or not variants:
                    errors.append("expected_matrix variants missing/invalid: %s/%s" % (cid, op))
                    continue
                normalized = [_variant({"variant": v}) for v in variants]
                if any(v == "" for v in normalized) or normalized != variants or len(set(normalized)) != len(variants):
                    errors.append("expected_matrix variants must be unique canonical names or null: %s/%s" % (cid, op))
                    continue
                for variant in variants:
                    scopes[(workload, cid, op, variant)] = cat
    for cat in ALLOWED_CATEGORIES:
        if cat not in categories:
            errors.append("expected_matrix missing required category %s" % cat)
    return scopes, errors


# --- public API ---------------------------------------------------------------
def validate(report) -> Validation:
    if not isinstance(report, dict):
        return Validation(ok=False, errors=["report is not a dict"])
    errors = []
    if report.get("schema_version") != 1:
        errors.append("schema_version must be 1")
    expected_scopes, matrix_errors = _declared_scopes(report.get("expected_matrix"))
    errors.extend(matrix_errors)
    records = report.get("records") or []
    if not records:
        errors.append("no records")
        return Validation(ok=False, errors=errors)

    seen = set()
    case_sig = {}
    scope_meta_sig = {}
    rounds_by = defaultdict(set)
    probe_identity = {}
    probes_present = set()
    categories_present = set()
    for r in records:
        cid = r.get("case_id")
        op = r.get("operation")
        cat = r.get("category")
        probe = r.get("probe")
        variant = _variant(r)
        workload = r.get("workload")
        declared = (workload, cid, op, variant)
        if declared not in expected_scopes:
            errors.append("undeclared workload/case/operation/variant: %r" % (declared,))
        elif expected_scopes[declared] != cat:
            errors.append("case %s category does not match expected_matrix" % cid)
        if not isinstance(cid, str) or not cid.strip():
            errors.append("case_id missing/invalid")
        if variant == "":
            errors.append("variant missing/invalid: %s" % cid)
        errors.extend(_metadata_errors(r))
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
            if probe in ALLOWED_PROBES and probe != _expected_probe(cat, cid):
                errors.append("probe %s does not match category %s (expected %s): %s"
                              % (probe, cat, _expected_probe(cat, cid), cid))
        if op not in ALLOWED_OPERATIONS:
            errors.append("unknown operation: %r" % op)
        elif cat in REQUIRED_OPS and op not in _required_ops(cat, cid):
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

        key = (cid, op, variant, r.get("round"))
        if key in seen:
            errors.append("duplicate (case_id, operation, variant, round): %r" % (key,))
        seen.add(key)
        sig = (probe, cat, r.get("fixture_sha256"), r.get("actual_total"), r.get("workload"))
        if cid in case_sig and case_sig[cid] != sig:
            errors.append("case %s inconsistent category/fixture/actual_total" % cid)
        else:
            case_sig[cid] = sig
        scope = (cid, op, variant)
        msig = _canonical(_comparison_signature(r.get("metadata"), variant))
        if scope in scope_meta_sig and scope_meta_sig[scope] != msig:
            errors.append("case %s op %s variant %r inconsistent comparison metadata across records"
                          % scope)
        else:
            scope_meta_sig[scope] = msig
        rounds_by[declared].add(r.get("round"))

    for workload, cid, op, variant in expected_scopes:
        rounds = rounds_by.get((workload, cid, op, variant), set())
        missing = [x for x in ROUNDS if x not in rounds]
        if missing:
            errors.append("workload %s case %s op %s missing required variant %r: missing rounds %s"
                          % (workload, cid, op, variant, missing))
    # I2: every allowed category must be present; an absent category cannot freeze a budget.
    for cat in ALLOWED_CATEGORIES:
        if cat not in categories_present:
            errors.append("missing required category %s" % cat)
    # Swift lane suite-level process RSS evidence (time.txt maximum resident set size).
    if "swift" in probes_present:
        s = report.get("swift_suite_peak_rss")
        if not isinstance(s, dict) or not _valid_number(s.get("bytes")) or s.get("bytes") <= 0:
            errors.append("swift suite peak RSS missing/invalid (time.txt maximum resident set size)")
    if "swiftffi" in probes_present:
        s = report.get("swiftffi_suite_peak_rss")
        if not isinstance(s, dict) or not _valid_number(s.get("bytes")) or s.get("bytes") <= 0:
            errors.append("swiftffi suite peak RSS missing/invalid (time-swiftffi.txt maximum resident set size)")
    return Validation(ok=not errors, errors=sorted(set(errors)))


def freeze(baseline) -> dict:
    v = validate(baseline)
    if not v.ok:
        raise ValueError("cannot freeze invalid baseline: " + "; ".join(v.errors))
    budget = {
        "schema_version": 1,
        "baseline_digest": _sha256_hex(baseline),
        "expected_matrix": copy.deepcopy(baseline["expected_matrix"]),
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
        "swiftffi_suite_peak_rss": copy.deepcopy(baseline.get("swiftffi_suite_peak_rss")),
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

    if after.get("expected_matrix") != budget.get("expected_matrix"):
        errors.append("expected_matrix changed from frozen baseline contract")
    limit = budget.get("engine_key_hard_limit_ns", ENGINE_KEY_HARD_LIMIT_NS)
    engine_key = after.get("engine_key_p99_ns")
    if _is_number(engine_key) and engine_key > limit:
        errors.append("engine_key p99 %d exceeds 5ms hard limit" % engine_key)

    for cid, bcase in budget.get("cases", {}).items():
        acase = after.get("cases", {}).get(cid)
        if acase is None:
            errors.append("after missing case %s" % cid)
            continue
        for f in ("category", "workload", "fixture_sha256", "actual_total"):
            if acase.get(f) != bcase.get(f):
                errors.append("case %s %s mismatch (after=%r budget=%r)"
                              % (cid, f, acase.get(f), bcase.get(f)))
        for op, bop in bcase.get("ops", {}).items():
            aop = acase.get("ops", {}).get(op)
            if aop is None:
                errors.append("after case %s missing op %s" % (cid, op))
                continue
            bvariants = bop.get("variants", {})
            avariants = aop.get("variants", {})
            if not bvariants:
                errors.append("budget case %s op %s missing variant comparison scopes" % (cid, op))
            if set(bvariants) != set(avariants):
                errors.append("case %s op %s variant set mismatch (baseline=%r after=%r)"
                              % (cid, op, sorted(bvariants), sorted(avariants)))
            for variant, bscope in bvariants.items():
                ascope = avariants.get(variant)
                if ascope is None:
                    errors.append("after case %s op %s missing variant %r" % (cid, op, variant))
                    continue
                label = "case %s op %s variant %r" % (cid, op, variant)
                bsig = bscope.get("comparison_signature")
                asig = ascope.get("comparison_signature")
                if not isinstance(bsig, dict) or not isinstance(asig, dict):
                    errors.append("%s missing comparison signature" % label)
                    continue
                for k in (*COMPARISON_METADATA_KEYS, "variant"):
                    if asig.get(k) != bsig.get(k):
                        errors.append("%s comparison dimension %s changed (baseline=%r after=%r)"
                                      % (label, k, bsig.get(k), asig.get(k)))
                # 逐 variant 比较，不能用另一 variant 的最大值掩盖退化。
                for metric in ("p99_ns", "peak_retained_bytes", "peak_rss_bytes"):
                    bv = bscope.get(metric)
                    av = ascope.get(metric)
                    if bv is not None and (not _is_number(av) or av > bv):
                        errors.append("%s %s %r > budget %r" % (label, metric, av, bv))
    for key, label in (("swift_suite_peak_rss", "swift"), ("swiftffi_suite_peak_rss", "swiftffi")):
        brss = budget.get(key)
        arss = after.get(key)
        if isinstance(brss, dict) and _valid_number(brss.get("bytes")):
            abytes = arss.get("bytes") if isinstance(arss, dict) else None
            if not _valid_number(abytes) or abytes > brss["bytes"]:
                errors.append("%s suite peak RSS %r > budget %d" % (label, abytes, brss["bytes"]))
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
        rust_matrix = _load_expected_matrix_from_path(args.rust_report)
        swift_matrix = _load_expected_matrix_from_path(args.swift_report)
        if rust_matrix is not None and swift_matrix is not None and rust_matrix != swift_matrix:
            raise ValueError("source reports declare conflicting expected_matrix contracts")
        expected_matrix = rust_matrix if rust_matrix is not None else swift_matrix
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
    if not any(r.get("probe") in ("swift", "swiftffi") for r in swift_records):
        print("error: swift report contains no swift producer records", file=sys.stderr)
        return 2
    suite_rss = _find_swift_suite_rss(args.swift_report)
    report = build_report(rust_records + swift_records, swift_suite_rss_bytes=suite_rss,
                          expected_matrix=expected_matrix,
                          swiftffi_suite_rss_bytes=_find_swiftffi_suite_rss(args.swift_report))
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
# 测试专用批准矩阵，独立于 _valid_records；删 records 不会缩小契约。
_FIXTURE_MATRIX = {"synthetic-unit": {
    cid: {"category": cat, "operations": {op: list(LEGACY_VARIANTS) for op in REQUIRED_OPS[cat]}}
    for cid, cat in (("engine-hom128", "real-Engine"), ("ffi-hom128", "real-FFI"),
                     ("layout-420pt-scale1", "synthetic-layout"))
}}
_VARIANT_FIXTURE_MATRIX = copy.deepcopy(_FIXTURE_MATRIX)
_VARIANT_FIXTURE_MATRIX["synthetic-unit"]["layout-420pt-scale1"]["operations"]["warm_navigation"] = [
    "forward", "previous_anchor",
]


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
        "workload": "synthetic-unit",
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
             ["warm_navigation", "cold_publish", "rebuild", "prefix_scan", "expand_collapse", "memory"])
    return records


def _report(recs, expected_matrix=_FIXTURE_MATRIX):
    rep = build_report(recs, expected_matrix=expected_matrix)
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
        v = validate(_report(recs))
        assert v.ok is False and any("source_commit" in e for e in v.errors)

    def t_source_tree_hash_missing():
        recs = _valid_records()
        for r in recs:
            if r["probe"] == "engine":
                r["source_tree_sha256"] = ""
        v = validate(_report(recs))
        assert v.ok is False and any("source_tree_sha256" in e for e in v.errors)

    def t_prefix_scan_missing():
        recs = [r for r in _valid_records()
                if not (r["category"] == "real-Engine" and r["operation"] == "prefix_scan")]
        v = validate(_report(recs))
        assert v.ok is False and any("prefix_scan" in e for e in v.errors)

    def t_memory_peak_missing():
        recs = _valid_records()
        for r in recs:
            if r["operation"] == "memory":
                r["memory"] = None
        v = validate(_report(recs))
        assert v.ok is False and any("peak" in e for e in v.errors)

    def t_rounds_complete_and_counts():
        recs = [r for r in _valid_records()
                if not (r["case_id"] == "engine-hom128" and r["category"] == "real-Engine"
                        and r["operation"] == "engine_key" and r["round"] == 4)]
        v = validate(_report(recs))
        assert v.ok is False and any("missing rounds" in e for e in v.errors)

        recs2 = _valid_records()
        recs2[0]["sample_count"] = 9999
        assert validate(_report(recs2)).ok is False

        recs3 = _valid_records()
        recs3[0]["warmup_count"] = 99
        assert validate(_report(recs3)).ok is False

    def t_case_consistency():
        recs = _valid_records()
        for r in recs:
            if r["case_id"] == "engine-hom128" and r["operation"] == "cold_publish" and r["round"] == 1:
                r["fixture_sha256"] = "f" * 64
        v = validate(_report(recs))
        assert v.ok is False and any("inconsistent" in e for e in v.errors)

    def t_fixture_entry_count_not_total():
        recs = _valid_records()
        for r in recs:
            if r["category"] in ("real-Engine", "real-FFI"):
                r["actual_total"] = None  # fixture_entry_count still present; must not substitute
        v = validate(_report(recs))
        assert v.ok is False and any("actual_total" in e for e in v.errors)

    def t_unknown_and_duplicate():
        recs = _valid_records()
        recs[0]["probe"] = "bogus"
        assert validate(_report(recs)).ok is False

        recs2 = _valid_records()
        recs2.append(_rec("engine-hom128", "real-Engine", "expand_collapse", 0))
        v2 = validate(_report(recs2))
        assert v2.ok is False and any("expand_collapse" in e for e in v2.errors)

        recs3 = _valid_records()
        recs3.append(_rec("engine-hom128", "real-Engine", "engine_key", 0))
        v3 = validate(_report(recs3))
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
        json.dump({"expected_matrix": _FIXTURE_MATRIX,
                   "records": [r for r in recs if r["probe"] in ("engine", "ffi")]}, open(rust, "w"))
        json.dump({"expected_matrix": _FIXTURE_MATRIX,
                   "records": [r for r in recs if r["probe"] == "swift"]}, open(swift, "w"))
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
        matrix = copy.deepcopy(_FIXTURE_MATRIX)
        matrix["synthetic-unit"]["engine-hom4k"] = copy.deepcopy(matrix["synthetic-unit"]["engine-hom128"])
        v = validate(_report(recs, matrix))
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
            assert validate(_report(recs)).ok is False, repr(bad)
        recs = _valid_records()
        recs[0]["timing_ns"]["p50"] = 9_000_000  # p50 > p95: non-monotonic
        assert validate(_report(recs)).ok is False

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
        rep = build_report(_valid_records(), expected_matrix=_FIXTURE_MATRIX)  # no suite RSS evidence attached
        v = validate(rep)
        assert v.ok is False and any("RSS" in e for e in v.errors)
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            tp = os.path.join(d, "time.txt")
            open(tp, "w").write("        0.61 real         0.44 user\n   268435456  maximum resident set size\n")
            assert _parse_time_txt_max_rss(tp) == 268435456
            assert _parse_time_txt_max_rss(os.path.join(d, "nope.txt")) is None

    def t_swift_real_ffi_probe_accepted():
        swift_ops = ("warm_navigation", "cold_publish", "rebuild", "memory")
        matrix = copy.deepcopy(_FIXTURE_MATRIX)
        matrix["synthetic-unit"]["swiftffi-hom128"] = {
            "category": "real-FFI", "operations": {op: [None] for op in swift_ops}}

        def swift_ffi_recs(cid="swiftffi-hom128", probe="swiftffi", ops=swift_ops):
            return [_rec(cid, "real-FFI", op, r, probe=probe, source_commit=SWIFT_LANE_COMMIT,
                         source_tree_sha256=SWIFT_LANE_TREE) for op in ops for r in ROUNDS]

        rep = _report(_valid_records() + swift_ffi_recs(), matrix)
        v = validate(rep)
        assert not v.ok and any("swiftffi suite peak RSS" in e for e in v.errors), v.errors
        rep["swiftffi_suite_peak_rss"] = {"bytes": 300_000_000, "metric": "maximum resident set size",
                                          "scope": "swiftffi_suite_aggregate", "source": "time-swiftffi.txt"}
        v = validate(rep)
        assert v.ok, v.errors
        budget = freeze(rep)
        assert compare(rep, budget).ok
        worse = copy.deepcopy(rep)
        worse["swiftffi_suite_peak_rss"]["bytes"] = 300_000_001
        assert any("swiftffi suite peak RSS" in e for e in compare(worse, budget).errors)
        # swift 只能产出 swiftffi- 前缀的 real-FFI；ffi 不能冒充 swiftffi-。
        bad = _valid_records() + swift_ffi_recs()
        for r in bad:
            if r["case_id"] == "ffi-hom128":
                r["probe"] = "swiftffi"
                r["source_commit"], r["source_tree_sha256"] = SWIFT_LANE_COMMIT, SWIFT_LANE_TREE
        assert not validate(_report(bad, matrix)).ok
        # synthetic swift 角色不能冒充 swiftffi- real-FFI case。
        assert not validate(_report(_valid_records() + swift_ffi_recs(probe="swift"), matrix)).ok
        bad = _valid_records() + swift_ffi_recs(probe="ffi")
        for r in bad:
            if r["case_id"] == "swiftffi-hom128":
                r["source_commit"], r["source_tree_sha256"] = RUST_LANE_COMMIT, RUST_LANE_TREE
        assert not validate(_report(bad, matrix)).ok
        # swiftffi- case 必须声明并产出全部 ops；缺 memory 失败。
        assert not validate(_report(_valid_records() + swift_ffi_recs(
            ops=[o for o in swift_ops if o != "memory"]), matrix)).ok

    def _variant_records():
        recs = []
        for r in _valid_records():
            if r["probe"] == "swift" and r["operation"] == "warm_navigation":
                for variant, p99 in (("forward", 2_000_000), ("previous_anchor", 4_000_000)):
                    scoped = copy.deepcopy(r)
                    scoped["variant"] = variant
                    scoped["timing_ns"]["p99"] = p99
                    scoped["metadata"]["measured_scope"] = "operation:" + variant
                    recs.append(scoped)
            else:
                recs.append(r)
        return recs

    def _variant_report(recs):
        return _report(recs, _VARIANT_FIXTURE_MATRIX)

    def t_two_operation_variants_complete():
        rep = _variant_report(_variant_records())
        v = validate(rep)
        assert v.ok, v.errors
        variants = rep["cases"]["layout-420pt-scale1"]["ops"]["warm_navigation"]["variants"]
        assert set(variants) == {"forward", "previous_anchor"}
        assert variants["forward"]["comparison_signature"]["variant"] == "forward"
        assert compare(rep, freeze(rep)).ok
        # 其他 operations 仍为旧无 variant 记录，不应强制套用导航的 variants。
        assert set(rep["cases"]["layout-420pt-scale1"]["ops"]["cold_publish"]["variants"]) == {""}

    def t_missing_variant_rounds_and_whole_variant():
        complete = _variant_records()
        recs = [r for r in complete if not (r.get("variant") == "previous_anchor" and r["round"] == 4)]
        v = validate(_variant_report(recs))
        assert not v.ok and any("previous_anchor" in e and "missing rounds" in e for e in v.errors)
        recs = [r for r in complete if r.get("variant") != "previous_anchor"]
        rep = _variant_report(recs)
        _assert_baseline_rejected(rep, "previous_anchor")
        c = compare(rep, freeze(_variant_report(complete)))
        assert not c.ok and any("missing required variant" in e and "previous_anchor" in e for e in c.errors)
        # 同组完整 case 不能掩盖第二个 case 的整个 variant 缺失。
        for r in complete:
            if r["probe"] == "swift" and r.get("variant") != "previous_anchor":
                second = copy.deepcopy(r)
                second["case_id"] = "layout-second"
                recs.append(second)
        recs.extend(r for r in complete if r.get("variant") == "previous_anchor")
        matrix = copy.deepcopy(_VARIANT_FIXTURE_MATRIX)
        matrix["synthetic-unit"]["layout-second"] = copy.deepcopy(matrix["synthetic-unit"]["layout-420pt-scale1"])
        v = validate(_report(recs, matrix))
        assert not v.ok and any("layout-second" in e and "missing required variant" in e
                                and "previous_anchor" in e for e in v.errors), v.errors

    def t_variant_normalization_and_duplicate():
        recs = _variant_records()
        for r in recs:
            if r.get("variant") == "previous_anchor":
                r["variant"] = " Previous-Anchor "
        rep = _variant_report(recs)
        assert validate(rep).ok
        assert compare(rep, freeze(_variant_report(_variant_records()))).ok
        duplicate = copy.deepcopy(next(r for r in recs if r.get("variant") == "forward"))
        duplicate["variant"] = " Forward "
        recs.append(duplicate)
        assert any("duplicate" in e for e in validate(_variant_report(recs)).errors)

    def t_variant_measurements_not_mixed():
        recs = _variant_records()
        budget = freeze(_variant_report(recs))
        for r in recs:
            if r.get("variant") == "forward":
                r["timing_ns"]["p99"] = 3_000_000  # 仍小于 previous_anchor 的 4ms。
        c = compare(_variant_report(recs), budget)
        assert not c.ok and any("forward" in e and "p99_ns" in e for e in c.errors)
        recs = _variant_records()
        for r in recs:
            if r.get("variant") == "previous_anchor":
                r["metadata"]["measured_scope"] = "changed-operation-scope"
        c = compare(_variant_report(recs), budget)
        assert not c.ok and any("previous_anchor" in e and "measured_scope" in e for e in c.errors)

    def _raw_swift_records():
        recs = _valid_records()
        for r in recs:
            if r["probe"] == "swift":
                md = r["metadata"]
                for canonical, raw in (("font_postscript_name", "font_postscript"),
                                       ("font_size_pt", "font_size"), ("width_pt", "width"),
                                       ("measured_scope", "measurement_scope")):
                    md[raw] = md.pop(canonical)
                md["swift_version"] = "synthetic-0"
                md.pop("tool_versions")
                md["logical_100hz_injection"] = "N/A"
        return recs

    def t_raw_swift_mapping():
        recs = _raw_swift_records()
        before = copy.deepcopy(recs)
        rep = _report(recs)
        v = validate(rep)
        assert v.ok, v.errors
        sig = rep["cases"]["layout-420pt-scale1"]["ops"]["warm_navigation"]["variants"][""]["comparison_signature"]
        assert sig["font_postscript_name"] == "PingFangSC-Regular"
        assert (sig["font_size_pt"], sig["width_pt"]) == (16, 420)
        assert sig["tool_versions"] == {"swift": "synthetic-0"}
        assert sig["measured_scope"] == "synthetic-unit-fixture"
        assert sig["logical_100hz_injection"] is None
        assert recs == before  # 不改写提供方原始记录。
        canonical = copy.deepcopy(recs)
        for r in canonical:
            r["metadata"] = _normalize_metadata(r["metadata"])
        assert compare(_report(canonical), freeze(rep)).ok

    def t_mapping_missing_core_metadata_fails():
        for raw in ("font_postscript", "font_size", "width", "scale", "measurement_scope"):
            recs = _raw_swift_records()
            for r in recs:
                if r["probe"] == "swift":
                    r["metadata"].pop(raw)
            v = validate(_report(recs))
            assert not v.ok and any("metadata." in e for e in v.errors), raw
        for category, keys in (("real-Engine", ("os_build", "machine", "tool_versions", "measured_scope")),
                               ("real-FFI", ("os_build", "machine", "tool_versions", "measured_scope"))):
            for key in keys:
                for empty in (None, "", {}, " "):
                    recs = _valid_records()
                    for r in recs:
                        if r["category"] == category:
                            r["metadata"][key] = empty
                    v = validate(_report(recs))
                    assert not v.ok and any("metadata." + key in e for e in v.errors), (category, key, empty)
        recs = _raw_swift_records()
        for r in recs:
            if r["probe"] == "swift":
                r["metadata"]["font_postscript_name"] = ""  # canonical 空值不能被 raw 遮盖。
        assert not validate(_report(recs)).ok

    def t_logical_injection_operation_timing():
        for value in (None, "N/A", False, True):
            recs = _valid_records()
            for r in recs:
                r["metadata"]["logical_100hz_injection"] = value
            v = validate(_report(recs))
            assert v.ok, (value, v.errors)
        for value in ("unknown", "true", 100, {}, []):
            recs = _valid_records()
            recs[0]["metadata"]["logical_100hz_injection"] = value
            assert any("logical_100hz_injection invalid" in e for e in validate(_report(recs)).errors)

    def t_legacy_no_variant_compatible():
        rep = _valid_report()
        assert validate(rep).ok
        assert compare(rep, freeze(rep)).ok
        for case in rep["cases"].values():
            for op in case["ops"].values():
                assert set(op["variants"]) == {""}
                assert op["variants"][""]["comparison_signature"]["variant"] is None

    def t_partial_raw_swift_still_invalid():
        # 原生 Swift raw metadata 兼容不代表只有 Swift 的 partial 输入已完整。
        recs = [r for r in _raw_swift_records() if r["probe"] == "swift"]
        recs[0]["timing_ns"] = None
        v = validate(_report(recs))
        assert not v.ok
        assert any("missing required category real-Engine" in e for e in v.errors)
        assert any("missing required category real-FFI" in e for e in v.errors)
        assert any("timing_ns missing" in e for e in v.errors)
        assert not any("metadata." in e for e in v.errors), v.errors
        assert not validate(build_report([])).ok

    def _assert_baseline_rejected(rep, dimension):
        v = validate(rep)
        assert not v.ok and any(dimension in e for e in v.errors), v.errors
        try:
            freeze(rep)
        except ValueError as e:
            assert "cannot freeze invalid baseline" in str(e) and dimension in str(e), str(e)
        else:
            raise AssertionError("incomplete matrix frozen: " + dimension)

    def _multi_workload_fixture():
        # 契约先定义，再产生测试数据；删任何记录不会改变声明。
        matrix = copy.deepcopy(_VARIANT_FIXTURE_MATRIX)
        matrix["synthetic-unit"]["layout-second"] = copy.deepcopy(
            matrix["synthetic-unit"]["layout-420pt-scale1"])
        matrix["secondary-unit"] = {
            "secondary-" + cid: copy.deepcopy(case)
            for cid, case in matrix["synthetic-unit"].items()
        }
        records = []
        for workload, cases in matrix.items():
            for cid, case in cases.items():
                for op, variants in case["operations"].items():
                    for variant in variants:
                        for rd in ROUNDS:
                            r = _rec(cid, case["category"], op, rd)
                            r["workload"] = workload
                            if variant is not None:
                                r["variant"] = variant
                            records.append(r)
        rep = _report(records, matrix)
        assert validate(rep).ok, validate(rep).errors
        assert compare(rep, freeze(rep)).ok
        return records, matrix

    def t_missing_entire_workload_baseline_fails():
        recs, matrix = _multi_workload_fixture()
        recs = [r for r in recs if r["workload"] != "secondary-unit"]
        # 三个 category 仍存在，不能仅靠类别完整性发现缺失。
        assert {r["category"] for r in recs} == set(ALLOWED_CATEGORIES)
        _assert_baseline_rejected(_report(recs, matrix), "workload secondary-unit")

    def t_missing_entire_case_baseline_fails():
        recs, matrix = _multi_workload_fixture()
        recs = [r for r in recs if r["case_id"] != "layout-second"]
        _assert_baseline_rejected(_report(recs, matrix), "case layout-second")

    def t_missing_group_previous_anchor_baseline_fails():
        recs, matrix = _multi_workload_fixture()
        recs = [r for r in recs if not (r["workload"] == "synthetic-unit"
                                      and r.get("variant") == "previous_anchor")]
        rep = _report(recs, matrix)
        _assert_baseline_rejected(rep, "previous_anchor")
        errors = validate(rep).errors
        for cid in ("layout-420pt-scale1", "layout-second"):
            assert any("case " + cid in e and "previous_anchor" in e for e in errors), errors

    def t_empty_baseline_fails():
        _assert_baseline_rejected(_report([], _VARIANT_FIXTURE_MATRIX), "no records")
        _assert_baseline_rejected({}, "expected_matrix")

    def t_frozen_matrix_preserved_and_after_contract_changes_fail():
        recs, matrix = _multi_workload_fixture()
        base = _report(recs, matrix)
        budget = freeze(base)
        assert budget["expected_matrix"] == matrix
        # 从另一份契约删除整个 workload 后，remaining report 自身完整，仍不能绕过预算。
        narrower = copy.deepcopy(matrix)
        del narrower["secondary-unit"]
        remaining = [r for r in recs if r["workload"] != "secondary-unit"]
        after = _report(remaining, narrower)
        assert validate(after).ok, validate(after).errors
        c = compare(after, budget)
        assert not c.ok and "expected_matrix changed from frozen baseline contract" in c.errors
        base["expected_matrix"]["synthetic-unit"]["layout-second"]["operations"]["warm_navigation"].clear()
        assert budget["expected_matrix"] == matrix  # 深拷贝，不随源对象变动。

    def t_explicit_contract_required_and_not_narrowed():
        _assert_baseline_rejected(build_report(_valid_records(), swift_suite_rss_bytes=268_435_456),
                                  "expected_matrix")
        for dimension in ("operations", "variants"):
            matrix = copy.deepcopy(_FIXTURE_MATRIX)
            case = matrix["synthetic-unit"]["engine-hom128"]
            if dimension == "operations":
                del case["operations"]["prefix_scan"]
            else:
                case["operations"]["prefix_scan"] = []
            _assert_baseline_rejected(_report(_valid_records(), matrix), "expected_matrix")
        # after 不得通过缩小声明规避冻结矩阵；新增未声明 scope 也失败。
        base = _valid_report()
        narrowed = copy.deepcopy(_FIXTURE_MATRIX)
        del narrowed["synthetic-unit"]["engine-hom128"]
        recs = [r for r in _valid_records() if r["probe"] != "engine"]
        assert not compare(_report(recs, narrowed), freeze(base)).ok
        recs = _valid_records() + [_rec("undeclared-case", "real-Engine", "engine_key", 0)]
        _assert_baseline_rejected(_report(recs), "undeclared")

    def t_cli_matrix_contract_required_and_conflicts_rejected():
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            rust, swift = _write_lane_files(d, _valid_records())
            bp = os.path.join(d, "budget.json")
            rust_obj, swift_obj = json.load(open(rust)), json.load(open(swift))
            json.dump(rust_obj["records"], open(rust, "w"))
            json.dump(swift_obj["records"], open(swift, "w"))
            argv = ["--phase", "baseline", "--rust-report", rust,
                    "--swift-report", swift, "--budget", bp]
            assert main(argv) == 3 and not os.path.exists(bp)
            json.dump(rust_obj, open(rust, "w"))
            swift_obj["expected_matrix"] = _VARIANT_FIXTURE_MATRIX
            json.dump(swift_obj, open(swift, "w"))
            assert main(argv) == 2 and not os.path.exists(bp)
            # 一份完整声明可服务两个 lanes；不推导裸 lane 的矩阵。
            json.dump(swift_obj["records"], open(swift, "w"))
            assert main(argv) == 0 and os.path.exists(bp)

    def t_log_directory_declared_contract():
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            rust, swift = os.path.join(d, "rust"), os.path.join(d, "swift")
            os.mkdir(rust)
            os.mkdir(swift)
            for probe in ALLOWED_PROBES:
                lane = swift if probe == "swift" else rust
                with open(os.path.join(lane, probe + ".log"), "w") as f:
                    for r in _valid_records():
                        if r["probe"] == probe:
                            f.write("NAV_PERF " + json.dumps(r) + "\n")
            open(os.path.join(swift, "time.txt"), "w").write("268435456 maximum resident set size\n")
            bp = os.path.join(d, "budget.json")
            argv = ["--phase", "baseline", "--rust-report", rust,
                    "--swift-report", swift, "--budget", bp]
            assert main(argv) == 3 and not os.path.exists(bp)
            json.dump({"expected_matrix": _FIXTURE_MATRIX}, open(os.path.join(rust, "contract.json"), "w"))
            assert main(argv) == 0 and os.path.exists(bp)
            assert json.load(open(bp))["expected_matrix"] == _FIXTURE_MATRIX

    tests = [
        ("log_directory_declared_contract", t_log_directory_declared_contract),
        ("missing_entire_workload_baseline_fails", t_missing_entire_workload_baseline_fails),
        ("missing_entire_case_baseline_fails", t_missing_entire_case_baseline_fails),
        ("missing_group_previous_anchor_baseline_fails", t_missing_group_previous_anchor_baseline_fails),
        ("empty_baseline_fails", t_empty_baseline_fails),
        ("frozen_matrix_preserved_and_after_contract_changes_fail", t_frozen_matrix_preserved_and_after_contract_changes_fail),
        ("explicit_contract_required_and_not_narrowed", t_explicit_contract_required_and_not_narrowed),
        ("cli_matrix_contract_required_and_conflicts_rejected", t_cli_matrix_contract_required_and_conflicts_rejected),
        ("two_operation_variants_complete", t_two_operation_variants_complete),
        ("missing_variant_rounds_and_whole_variant", t_missing_variant_rounds_and_whole_variant),
        ("variant_normalization_and_duplicate", t_variant_normalization_and_duplicate),
        ("variant_measurements_not_mixed", t_variant_measurements_not_mixed),
        ("raw_swift_mapping", t_raw_swift_mapping),
        ("mapping_missing_core_metadata_fails", t_mapping_missing_core_metadata_fails),
        ("logical_injection_operation_timing", t_logical_injection_operation_timing),
        ("legacy_no_variant_compatible", t_legacy_no_variant_compatible),
        ("partial_raw_swift_still_invalid", t_partial_raw_swift_still_invalid),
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
        ("swift_real_ffi_probe_accepted", t_swift_real_ffi_probe_accepted),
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
