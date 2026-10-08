#!/usr/bin/env python3
"""T1 离线保真适配与审计；不测量、不放宽 runner，不生成正式 baseline/budget。

矩阵来自 probe 源码固定循环，独立于观测。保留 synthetic rebuild 原名，
即使当前 runner 不接受它；不能删除记录或改名成别的测量来通过冻结门。
"""
import argparse
import copy
import hashlib
import json
import pathlib
import shutil

import candidate_navigation_perf as runner

FIXTURES = ("sample", "homophones_128", "homophones_4096")
ENGINE_OPS = ("engine_key", "cold_publish", "rebuild", "prefix_scan", "memory")
FFI_OPS = ("warm_navigation", "cold_publish", "rebuild", "memory")
SWIFTFFI_OPS = ("warm_navigation", "cold_publish", "rebuild", "memory")
LAYOUT_OPS = ("forward", "previous_anchor", "cold_publish", "rebuild", "prefix_scan", "expand_collapse")


def strict_json(text):
    def pairs(items):
        result = {}
        for key, value in items:
            if key in result:
                raise ValueError("duplicate JSON key: " + key)
            result[key] = value
        return result

    def constant(value):
        raise ValueError("nonfinite JSON value: " + value)
    return json.loads(text, object_pairs_hook=pairs, parse_constant=constant)


def read_records(path):
    records = []
    for line in path.read_text().splitlines():
        if line.startswith("NAV_PERF "):
            record = strict_json(line[len("NAV_PERF "):])
            if not isinstance(record, dict):
                raise ValueError("NAV_PERF must be an object")
            records.append(record)
    if not records:
        raise ValueError("no NAV_PERF records: " + str(path))
    return records


def producer_matrices():
    """源码声明：3 Engine、3 FFI、12 layout workloads，全部 5 rounds。

    synthetic-layout/rebuild 被如实声明；runner 当前 REQUIRED_OPS 未接纳该项，
    故保守失败。此 adapter 不擅自改 runner schema 或剔除真实观测。
    """
    matrices = {probe: {} for probe in ("engine", "ffi", "swift", "swiftffi")}
    for fixture in FIXTURES:
        cid = "swiftffi-" + fixture
        matrices["swiftffi"][cid] = {cid: {"category": "real-FFI",
                                    "operations": {op: [None] for op in SWIFTFFI_OPS}}}
    for probe, category, operations in (("engine", "real-Engine", ENGINE_OPS),
                                         ("ffi", "real-FFI", FFI_OPS)):
        for fixture in FIXTURES:
            cid = probe + "-" + fixture
            matrices[probe][cid] = {cid: {"category": category,
                                "operations": {op: [None] for op in operations}}}
    for count in (128, 4096):
        for width in (280, 420, 800):
            for scale in (1, 2):
                cid = "layout-n%d-w%d-s%d" % (count, width, scale)
                operations = {"warm_navigation": ["forward", "previous_anchor"],
                              "memory": list(LAYOUT_OPS)}
                operations.update({op: [op] for op in LAYOUT_OPS[2:]})
                matrices["swift"][cid] = {cid: {"category": "synthetic-layout", "operations": operations}}
    return matrices


def expected_matrix():
    """完整声明是各 producer 固定声明的并集；不接受 records 输入。"""
    return {workload: cases for matrix in producer_matrices().values()
            for workload, cases in matrix.items()}


def canonical_alias(target, key, value):
    """已有 canonical 字段不能掩盖原始 scope/variant/metadata。"""
    if key in target and target[key] != value:
        raise ValueError("conflicting canonical alias: " + key)
    target[key] = copy.deepcopy(value)


def normalize(record):
    """仅增加分组及 canonical 别名；完整 raw_record 保留原字段与身份。"""
    raw = copy.deepcopy(record)
    result = copy.deepcopy(record)
    probe = raw["probe"]
    md = result["metadata"]
    if probe in ("engine", "ffi"):
        result["case_id"] = probe + "-" + raw["case_id"]
        if "scope" in md:
            canonical_alias(md, "measured_scope", md["scope"])
        if probe == "engine":
            tools = {key: md[source] for key, source in
                     (("rustc", "rust_version"), ("swift", "swift_version")) if source in md}
            if tools:
                canonical_alias(md, "tool_versions", tools)
            timing = md.get("event_timing")
            if isinstance(timing, dict) and "logical_100hz_injection" in timing:
                canonical_alias(md, "logical_100hz_injection", timing["logical_100hz_injection"])
    elif probe == "swift" and raw.get("category") == "real-FFI":
        # Swift 真实 FFI 切片：raw probe 为 swift，规范 producer 角色为 swiftffi（独立源码身份）。
        if not raw["case_id"].startswith("swiftffi-"):
            raise ValueError("swift real-FFI case_id must start with swiftffi-")
        result["probe"] = "swiftffi"
        for old, new in (("font_postscript", "font_postscript_name"),
                         ("font_size", "font_size_pt"), ("width", "width_pt"),
                         ("measurement_scope", "measured_scope")):
            if old in md:
                canonical_alias(md, new, md[old])
        if "swift_version" in md:
            canonical_alias(md, "tool_versions", {"swift": md["swift_version"]})
    elif probe == "swift":
        variant = md["measured_operation"]
        suffix = "-" + variant
        if not raw["case_id"].endswith(suffix):
            raise ValueError("layout case_id / measured_operation mismatch")
        result["case_id"] = raw["case_id"][:-len(suffix)]
        canonical_alias(result, "variant", variant)
        if "variant" in md and md["variant"] != variant:
            raise ValueError("conflicting canonical alias: metadata.variant")
        for old, new in (("font_postscript", "font_postscript_name"),
                         ("font_size", "font_size_pt"), ("width", "width_pt"),
                         ("measurement_scope", "measured_scope")):
            if old in md:
                canonical_alias(md, new, md[old])
        if "swift_version" in md:
            canonical_alias(md, "tool_versions", {"swift": md["swift_version"]})
    else:
        raise ValueError("unknown raw producer: " + str(probe))
    result["workload"] = result["case_id"]
    result["raw_record"] = raw
    return result


def inventory(records):
    """核对声明的原始测量 slice；不是完整 T1 validate 的替代品。"""
    expected = set()
    for fixture in FIXTURES:
        for probe, ops in (("engine", ENGINE_OPS), ("ffi", FFI_OPS)):
            expected.update((probe, fixture, op, r) for op in ops for r in range(5))
    for count in (128, 4096):
        for width in (280, 420, 800):
            for scale in (1, 2):
                for variant in LAYOUT_OPS:
                    cid = "layout-n%d-w%d-s%d-%s" % (count, width, scale, variant)
                    op = "warm_navigation" if variant in LAYOUT_OPS[:2] else variant
                    expected.update(("swift", cid, operation, r)
                                    for operation in (op, "memory") for r in range(5))
    for fixture in FIXTURES:
        expected.update(("swift", "swiftffi-" + fixture, op, r) for op in SWIFTFFI_OPS for r in range(5))
    seen, errors, identities, totals = set(), [], {}, {}
    for record in records:
        key = tuple(record[k] for k in ("probe", "case_id", "operation", "round"))
        if key in seen:
            errors.append("duplicate raw scope: %r" % (key,))
        seen.add(key)
        if record["warmup_count"] != 100 or record["sample_count"] != 10000:
            errors.append("raw count mismatch: %r" % (key,))
        identity = (record["source_commit"], record["source_tree_sha256"])
        role = "swiftffi" if record["case_id"].startswith("swiftffi-") else record["probe"]
        if identities.setdefault(role, identity) != identity:
            errors.append("mixed raw identity: " + role)
        case = (record["probe"], record["case_id"])
        sig = (record["fixture_sha256"], record["actual_total"], record["fixture_entry_count"])
        if totals.setdefault(case, sig) != sig:
            errors.append("mixed raw fixture/total: %r" % (case,))
    errors.extend("missing raw scope: %r" % (s,) for s in sorted(expected - seen))
    errors.extend("unexpected raw scope: %r" % (s,) for s in sorted(seen - expected))
    summary = {}
    for probe in ("engine", "ffi", "swift", "swiftffi"):
        rows = [r for r in records if ("swiftffi" if r["case_id"].startswith("swiftffi-") else r["probe"]) == probe]
        timed = [r for r in rows if r["operation"] != "memory"]
        summary[probe] = {"records": len(rows), "record_sample_counts": sum(r["sample_count"] for r in rows),
                          "timed_sample_counts": sum(r["sample_count"] for r in timed),
                          "identity": identities.get(probe)}
    return {"ok": not errors, "errors": errors, "summary": summary}


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def dump(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False) + "\n")


def check_with_runner(records, matrix, rss=None, ffi_rss=None):
    """整合及分层都经过同一 validate/freeze；不私自放宽必需类别。"""
    report = runner.build_report(records, swift_suite_rss_bytes=rss, expected_matrix=matrix,
                                 swiftffi_suite_rss_bytes=ffi_rss)
    validation = runner.validate(report)
    try:
        runner.freeze(report)
        freeze_error = None
    except ValueError as exc:
        freeze_error = str(exc)
    return report, {"validate": {"ok": validation.ok, "errors": validation.errors},
                    "freeze": {"ok": freeze_error is None, "error": freeze_error}}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=pathlib.Path, required=True)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    parser.add_argument("--swift-time", type=pathlib.Path)
    parser.add_argument("--swiftffi-time", type=pathlib.Path)
    args = parser.parse_args(argv)
    sources = {"engine": args.root / ".local/nav-perf/engine/engine-final.log",
               "ffi": args.root / "core/tools/experiments/artifacts/2026-10-07-ffi-navigation/full.log",
               "swift": args.root / ".local/nav-perf/swift/layout-records.jsonl",
               "swiftffi": args.root / "core/tools/experiments/artifacts/2026-10-08-swiftffi-navigation/records.reassembled.log"}
    raw = {probe: read_records(path) for probe, path in sources.items()}
    swift_report_path = args.root / ".local/nav-perf/swift/layout-synthetic-report.json"
    swift_report = strict_json(swift_report_path.read_text())
    if swift_report["records"] != raw["swift"]:
        raise ValueError("Swift report/JSONL records differ")
    normalized = {probe: [normalize(r) for r in rows] for probe, rows in raw.items()}
    args.output.mkdir(parents=True, exist_ok=True)
    matrix = expected_matrix()
    matrices = producer_matrices()
    for lane, probes in (("rust", ("engine", "ffi")), ("swift", ("swift", "swiftffi"))):
        rows = [row for probe in probes for row in normalized[probe]]
        dump(args.output / (lane + ".json"), {"records": rows, "expected_matrix": matrix,
             "producer_expected_matrices": {p: matrices[p] for p in probes}})
    rss = None
    if args.swift_time:
        rss = runner._parse_time_txt_max_rss(str(args.swift_time))
        if rss != swift_report["external_peak_process_rss_bytes"]:
            raise ValueError("actual time log RSS does not match Swift report")
        shutil.copyfile(args.swift_time, args.output / "time.txt")
    ffi_rss = None
    if args.swiftffi_time:
        ffi_rss = runner._parse_time_txt_max_rss(str(args.swiftffi_time))
        if ffi_rss is None:
            raise ValueError("swiftffi time log has no maximum resident set size")
        shutil.copyfile(args.swiftffi_time, args.output / "time-swiftffi.txt")
    report, checked = check_with_runner(sum(normalized.values(), []), matrix, rss, ffi_rss)
    scope_validation = {p: check_with_runner(rows, matrices[p], rss if p == "swift" else None,
                                             ffi_rss if p == "swiftffi" else None)[1]
                        for p, rows in normalized.items()}
    # 无合法预算；{} 只是明确的拒绝探针，不是伪造冻结预算。
    comparison = runner.compare(report, {})
    complete = checked["validate"]["ok"] and checked["freeze"]["ok"] and inventory(sum(raw.values(), []))["ok"]
    audit = {"status": "READY_FOR_FREEZE" if complete else "BLOCKED",
             "sources": {p: {"path": str(path), "sha256": sha256(path)} for p, path in sources.items()},
             "raw_inventory": inventory(sum(raw.values(), [])),
             "strict_swift_report_matches_jsonl": True,
             **checked,
             "producer_expected_matrices": matrices,
             "scope_validation": scope_validation,
             "compare_without_legal_budget": {"ok": comparison.ok, "errors": comparison.errors},
             "swift_suite_rss_bytes": rss,
             "swiftffi_suite_rss_bytes": ffi_rss,
             # 已知 scope 限制（不是阻塞，必须随预算一起如实陈述）。
             "scope_limits": ["swiftffi real-FFI covers RustHostBridge queue + lx_host_process + FrameSnapshot copy + real-font layout; excludes NSPanel draw and IMK client round trip.",
                              "swiftffi omits prefix_scan: forward page-walk on 4096 measured ~15h per run; prefix cost is budgeted by real-Engine prefix_scan and synthetic-layout prefix_scan.",
                              "Synthetic and swiftffi memory payloads are logical lower bounds, not allocator/cache peaks; suite RSS from time logs is the process-level evidence.",
                              "Runner does not budget FFI peak_allocated_bytes or synthetic observed_peak_payload_bytes; raw fields preserved, not substituted for retained_bytes.",
                              "swiftffi stdout had one XCTest status line interleaved into a NAV_PERF record; reassembly is recorded in reassembly-notes.json, no value altered."],
             "contract_blockers": []}
    if args.swiftffi_time is None:
        audit["contract_blockers"].append("swiftffi time log absent; swiftffi suite RSS unproven.")
    if rss is None:
        audit["contract_blockers"].append("Original Swift time.txt is absent; report RSS alone cannot establish time.txt suite evidence.")
    if args.swift_time:
        audit["swift_time_source"] = {"path": str(args.swift_time), "sha256": sha256(args.swift_time)}
    dump(args.output / "audit.json", audit)
    print(json.dumps({"status": audit["status"], "inventory_ok": audit["raw_inventory"]["ok"],
                      "validate_ok": checked["validate"]["ok"],
                      "validation_errors": len(checked["validate"]["errors"]),
                      "freeze_ok": checked["freeze"]["ok"], "compare_ok": comparison.ok}))
    return 0 if audit["status"] == "READY_FOR_FREEZE" and not audit["contract_blockers"] else 3


if __name__ == "__main__":
    raise SystemExit(main())
