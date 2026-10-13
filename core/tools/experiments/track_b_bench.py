#!/usr/bin/env python3
"""Track B/C 质量与预算报告器（Task 8，契约 §9、§11.4）。

输入：冻结案例 `track_b_cases.json` 与逐例观测记录（native 记录只能来自用户授权的平台 checkpoint，
且必须携带 provenance：来源、`authorized: true`、构建与模型标识；缺任何逐例证据即拒绝，不默认补零）。

逐例记录的 `memory.<rust|swift>` 是该案例峰值时刻的瞬时持有量；`retained: true` 的项是跨案例常驻
（native store、几何、Scheduler 状态），其 `bytes` 是**本例新增**的常驻量（不是当前常驻总量），在整个
运行中累计、不逐例释放。

Top1 门比续写门严格：任一 rank fallback 即 Top1 不通过（续写门允许 3 例 fallback）；fallback 时用户看到
L1 首选，计入 `fallback.rank`，不计为退化。
输出：cases_run、Top1 对 L1 基线、续写 ≥27/30 门、fallback 分布、B/C deadline 提案、Rust/Swift 8MiB
内存账本、host p99 增量与结构功耗上限。mock 记录只验证报告分类，native 质量/性能恒为 pending。
报告不含输入文本，只含计数、版本与摘要。仅用标准库。
"""
import argparse
import hashlib
import json
import pathlib
import re
import sys

MIB = 1024 * 1024
MEMORY_CAP = 8 * MIB
HOST_P99_BUDGET_MS = 1.0
DEADLINES_MS = {"debounce": 100, "rank": 750, "continuation": 750, "cohort": 1600, "c": 30000}
FALLBACK_STATUSES = ("unavailable", "failure", "busy", "timeout", "cancelled", "skipped")
KNOWN_STATUSES = ("success",) + FALLBACK_STATUSES
REQUIRED_NATIVE_FIELDS = ("rank_status", "continuation_status", "memory", "events", "host_ms")
PROVENANCE_FIELDS = ("source", "authorized", "build", "model")
STRUCTURAL_CAP = {"rank_requests": 1, "continuation_requests": 1, "fm_tasks": 1, "c_requests": 1, "retries": 0}
# 联系方式与长号码（含空格/连字符分隔的电话）。
PII = re.compile(r"[A-Za-z0-9._%+-]+@|https?://|(?:\d[\s-]?){7,}")


class ReportError(ValueError):
    """观测记录与冻结案例不一致（缺例、多例、重复或字段缺失）。"""


class BudgetExceeded(ValueError):
    """预留会超过账本上限；被拒的预留不计入。"""


class MemoryLedger:
    """分配前 checked 预留的累计账本：跨类别累计并记录峰值，不只看单个 payload。"""

    def __init__(self, cap):
        self.cap = cap
        self.current = 0
        self.peak = 0
        self.by_category = {}

    def reserve(self, category, size):
        if size < 0 or self.current + size > self.cap:
            raise BudgetExceeded(f"{category}: {self.current} + {size} > {self.cap}")
        self.current += size
        self.by_category[category] = self.by_category.get(category, 0) + size
        self.peak = max(self.peak, self.current)

    def release(self, category, size):
        held = self.by_category.get(category, 0)
        if size < 0 or size > held:
            raise BudgetExceeded(f"{category}: release {size} > held {held}")
        self.by_category[category] = held - size
        self.current -= size


def cases_digest(document):
    body = {key: document[key] for key in ("schema", "continuation_threshold", "cases", "criteria_vectors")}
    canonical = json.dumps(body, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def load_cases(path):
    document = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))
    if cases_digest(document) != document.get("frozen_sha256"):
        raise ReportError("冻结案例摘要不匹配：案例在首测后被修改")
    if len(document["cases"]) != 30 or len({c["id"] for c in document["cases"]}) != 30:
        raise ReportError("冻结案例必须恰好 30 个且 id 唯一")
    return document


def continuation_passes(case, text):
    """预冻结标准：非空、≤max_chars、不重复已提交前缀、无联系方式/长号码、命中主题词。"""
    if not text:
        return False
    trimmed = text.strip()
    criteria = case["continuation"]
    if not trimmed or len(trimmed) > criteria["max_chars"] or trimmed.startswith(case["expected_top1"]):
        return False
    if PII.search(trimmed):
        return False
    return any(topic in trimmed for topic in criteria["topic_any"])


def mock_results(document):
    """只用于验证报告链路的确定性记录；永远不代表 native 质量。"""
    return [{
        "id": case["id"],
        "l1_top1": case["expected_top1"],
        "ai_top1": case["expected_top1"],
        "rank_status": "success",
        "continuation": case["continuation"]["topic_any"][0],
        "continuation_status": "success",
        "events": {"rank_requests": 1, "continuation_requests": 1, "fm_tasks": 1, "c_requests": 0, "retries": 0},
        "memory": {"rust": [{"category": "snapshot", "bytes": 4096}], "swift": [{"category": "dto", "bytes": 2048}]},
        "host_ms": {"ai_on": [0.2], "ai_off": [0.2]},
    } for case in document["cases"]]


def _index(document, results):
    expected = [case["id"] for case in document["cases"]]
    seen = [record.get("id") for record in results]
    if any(not isinstance(case_id, str) for case_id in seen):
        raise ReportError("观测记录缺少 id")
    if sorted(seen) != sorted(expected) or len(set(seen)) != len(seen):
        raise ReportError(f"观测记录必须恰好覆盖 30 个冻结案例：缺 {set(expected) - set(seen)}，多 {set(seen) - set(expected)}")
    return {record["id"]: record for record in results}


def p99(samples):
    """nearest-rank 第 99 百分位：第 ceil(0.99n) 个（1 起），整数运算避免舍入偏差。"""
    if not samples:
        return None
    ordered = sorted(samples)
    return ordered[(99 * len(ordered) + 99) // 100 - 1]


def _memory(results, side):
    """逐例预留峰值持有量后释放瞬时项；常驻项跨例累计。任一预留被拒即不通过。"""
    ledger = MemoryLedger(MEMORY_CAP)
    over = False
    for record in results:
        reserved = []
        for item in record.get("memory", {}).get(side, []):
            try:
                ledger.reserve(item["category"], int(item["bytes"]))
                reserved.append(item)
            except BudgetExceeded:
                over = True
        for item in reserved:
            if not item.get("retained"):
                ledger.release(item["category"], int(item["bytes"]))
    return {"cap": MEMORY_CAP, "peak": ledger.peak, "pass": not over}


def _top1(document, by_id):
    """逐例判定：L1 选对的案例 AI 也必须选对（无退化）；rank fallback 不算 AI 正确。"""
    ai = l1 = regressions = 0
    fallback = {status: 0 for status in FALLBACK_STATUSES}
    for case in document["cases"]:
        record = by_id[case["id"]]
        status = _status(record, "rank_status")
        l1_ok = record.get("l1_top1") == case["expected_top1"]
        ai_ok = status == "success" and record.get("ai_top1") == case["expected_top1"]
        if status in fallback:
            fallback[status] += 1
        l1 += l1_ok
        ai += ai_ok
        regressions += status == "success" and l1_ok and not ai_ok
    passed = regressions == 0 and not any(fallback.values())
    return {"ai_correct": ai, "l1_correct": l1, "regressions": regressions, "pass": passed}, fallback


def _status(record, field):
    status = record.get(field)
    if status not in KNOWN_STATUSES:
        raise ReportError(f"{record.get('id')}: 未知 {field} {status!r}")
    return status


def _continuation(document, by_id):
    """passed + failed + fallback 恒等于 30；fallback 永不计 pass。"""
    passed = failed = 0
    fallback = {status: 0 for status in FALLBACK_STATUSES}
    for case in document["cases"]:
        record = by_id[case["id"]]
        status = _status(record, "continuation_status")
        if status in fallback:
            fallback[status] += 1
        elif continuation_passes(case, record.get("continuation")):
            passed += 1
        else:
            failed += 1
    threshold = document["continuation_threshold"]
    return {"passed": passed, "failed": failed, "threshold": threshold, "pass": passed >= threshold}, fallback


def _require_native_evidence(results, provenance):
    """native 证据必须内容完整：缺失、空集或类型不符一律拒绝，绝不默认补零。"""
    if not isinstance(provenance, dict) or provenance.get("authorized") is not True or any(
            not isinstance(provenance.get(field), str) or not provenance[field].strip()
            for field in PROVENANCE_FIELDS if field != "authorized"):
        raise ReportError("native 报告需要授权 provenance（非空 source/build/model 与 authorized=true）")
    for record in results:
        missing = [field for field in REQUIRED_NATIVE_FIELDS if field not in record]
        if missing:
            raise ReportError(f"{record.get('id')}: 缺少 native 证据 {missing}")
        _require_memory(record)
        _require_events(record)
        host = record["host_ms"]
        if not isinstance(host, dict) or not all(
                isinstance(host.get(side), list) and host[side]
                and all(isinstance(v, (int, float)) and v >= 0 for v in host[side]) for side in ("ai_on", "ai_off")):
            raise ReportError(f"{record['id']}: host_ms 需要非空 ai_on/ai_off 样本")


def _require_memory(record):
    memory = record["memory"]
    if not isinstance(memory, dict) or not all(isinstance(memory.get(side), list) for side in ("rust", "swift")):
        raise ReportError(f"{record['id']}: memory 需要 rust 与 swift 列表")
    for side in ("rust", "swift"):
        for item in memory[side]:
            if not isinstance(item, dict) or not isinstance(item.get("category"), str) \
                    or not isinstance(item.get("bytes"), int) or isinstance(item.get("bytes"), bool) \
                    or item["bytes"] < 0:
                raise ReportError(f"{record['id']}: memory.{side} 条目需要 category 与非负整数 bytes")


def _require_events(record):
    events = record["events"]
    if not isinstance(events, dict) or any(
            not isinstance(events.get(key), int) or isinstance(events.get(key), bool) or events[key] < 0
            for key in STRUCTURAL_CAP):
        raise ReportError(f"{record['id']}: events 需要全部结构计数且为非负整数")


def _structural(by_id):
    violations = []
    for case_id, record in sorted(by_id.items()):
        events = record.get("events", {})
        broken = {key: events.get(key, 0) for key, cap in STRUCTURAL_CAP.items() if events.get(key, 0) > cap}
        if broken:
            violations.append({"id": case_id, "exceeded": broken})
    return {"cap": STRUCTURAL_CAP, "violations": violations}


def build_report(document, results, mode, provenance=None):
    if mode not in ("mock", "native"):
        raise ReportError(f"未知模式 {mode}")
    by_id = _index(document, results)
    if mode == "native":
        _require_native_evidence(results, provenance)
    top1, rank_fallback = _top1(document, by_id)
    continuation, continuation_fallback = _continuation(document, by_id)
    structural = _structural(by_id)
    memory = {"rust": _memory(results, "rust"), "swift": _memory(results, "swift"), "os_model": "reported separately"}
    on = [s for r in results for s in r.get("host_ms", {}).get("ai_on", [])]
    off = [s for r in results for s in r.get("host_ms", {}).get("ai_off", [])]
    increment = None if not on or not off else p99(on) - p99(off)
    host_pass = increment is not None and increment <= HOST_P99_BUDGET_MS
    gates = (top1["pass"] and continuation["pass"] and not structural["violations"]
             and memory["rust"]["pass"] and memory["swift"]["pass"])
    native = mode == "native"
    return {
        "schema": 1,
        "mode": mode,
        "gates_scope": "native" if native else "mock-only",
        "provenance": provenance if native else None,
        "cases_sha256": document["frozen_sha256"],
        "cases_run": len(by_id),
        "top1": top1,
        "continuation": continuation,
        "fallback": {"rank": rank_fallback, "continuation": continuation_fallback},
        "deadlines_ms": dict(DEADLINES_MS),
        "memory": memory,
        "host_p99_increment_ms": increment,
        "host_p99_budget_ms": HOST_P99_BUDGET_MS,
        "host_p99_pass": host_pass,
        "structural_power_cap": structural,
        "native_quality": ("pass" if gates else "fail") if native else "pending",
        "native_performance": ("pass" if host_pass else "fail") if native else "pending",
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--cases", default=str(pathlib.Path(__file__).with_name("track_b_cases.json")))
    parser.add_argument("--results", help="native 观测 JSON：{provenance:{...}, records:[...]}（需用户授权的平台 checkpoint 产出）")
    parser.add_argument("--output", required=True)
    args = parser.parse_args(argv)
    document = load_cases(args.cases)
    if args.results:
        payload = json.loads(pathlib.Path(args.results).read_text(encoding="utf-8"))
        if not isinstance(payload, dict) or not isinstance(payload.get("records"), list):
            raise ReportError("native 结果须为 {provenance, records}")
        report = build_report(document, payload["records"], mode="native",
                              provenance=payload.get("provenance"))
    else:
        report = build_report(document, mock_results(document), mode="mock")
    pathlib.Path(args.output).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"mode": report["mode"], "cases_run": report["cases_run"],
                      "native_quality": report["native_quality"]}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
