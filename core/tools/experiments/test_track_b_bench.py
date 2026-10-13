#!/usr/bin/env python3
"""Track B/C 质量与预算报告器回归（Task 8）。只验证冻结案例与报告分类，不伪造 native FM 质量。"""
import json
import pathlib
import re
import unittest

import track_b_bench as bench

HERE = pathlib.Path(__file__).resolve().parent
CASES = HERE / "track_b_cases.json"
# 首测前冻结的 canonical 摘要：固化在测试里，案例与摘要不能在同一次改动中一起漂移。
FROZEN_SHA256 = "2a8786530a2fc1081fe133ec766c069197ffab2535e157d1327e54e5730b91e9"
PROVENANCE = {"source": "native-apple-foundation-models", "authorized": True, "build": "test", "model": "system"}


def result(case_id, **overrides):
    """一条合法的逐例观测记录（默认：排序与续写均成功、结构上限内）。"""
    record = {
        "id": case_id,
        "l1_top1": "错",
        "ai_top1": "对",
        "rank_status": "success",
        "continuation": "合理续写",
        "continuation_status": "success",
        "events": {"rank_requests": 1, "continuation_requests": 1, "fm_tasks": 1, "c_requests": 0, "retries": 0},
        "memory": {"rust": [{"category": "snapshot", "bytes": 1024}], "swift": [{"category": "dto", "bytes": 512}]},
        "host_ms": {"ai_on": [0.4, 0.5], "ai_off": [0.3, 0.4]},
    }
    record.update(overrides)
    return record


class FrozenCasesTests(unittest.TestCase):
    def setUp(self):
        self.document = json.loads(CASES.read_text(encoding="utf-8"))

    def test_exactly_thirty_original_cases_with_predeclared_criteria(self):
        cases = self.document["cases"]
        self.assertEqual(len(cases), 30)
        self.assertEqual(len({c["id"] for c in cases}), 30)
        self.assertEqual(self.document["continuation_threshold"], 27)
        for case in cases:
            for field in ("id", "context", "keys", "expected_top1", "continuation"):
                self.assertIn(field, case, case.get("id"))
            criteria = case["continuation"]
            self.assertGreater(criteria["max_chars"], 0)
            self.assertTrue(criteria["topic_any"], case["id"])

    def test_cases_carry_no_keys_contacts_or_licensed_markers(self):
        # 只扫描案例与判定向量的内容（摘要本身是十六进制，不属于案例文本）。
        text = json.dumps([self.document["cases"], self.document["criteria_vectors"]], ensure_ascii=False)
        for pattern in (r"sk-[A-Za-z0-9]", r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", r"https?://",
                        r"\d{7,}", r"GPL", r"rime"):
            self.assertIsNone(re.search(pattern, text, re.IGNORECASE), pattern)

    def test_freeze_digest_matches_the_case_file_and_the_pinned_constant(self):
        self.assertEqual(bench.cases_digest(self.document), self.document["frozen_sha256"])
        self.assertEqual(self.document["frozen_sha256"], FROZEN_SHA256)

    def test_shared_criteria_vectors_hold(self):
        cases = {c["id"]: c for c in self.document["cases"]}
        self.assertGreaterEqual(len(self.document["criteria_vectors"]), 5)
        for vector in self.document["criteria_vectors"]:
            self.assertEqual(bench.continuation_passes(cases[vector["case"]], vector["text"]), vector["passes"], vector)


class ReportTests(unittest.TestCase):
    def setUp(self):
        self.document = bench.load_cases(CASES)
        self.ids = [c["id"] for c in self.document["cases"]]

    def good(self, case):
        return {"l1_top1": "不对", "ai_top1": case["expected_top1"],
                "continuation": case["continuation"]["topic_any"][0]}

    def results(self, **per_case):
        return [result(c["id"], **{**self.good(c), **per_case.get(c["id"], {})}) for c in self.document["cases"]]

    def test_mock_report_never_claims_native_quality(self):
        report = bench.build_report(self.document, bench.mock_results(self.document), mode="mock")
        self.assertEqual(report["gates_scope"], "mock-only")
        self.assertEqual(report["cases_run"], 30)
        self.assertEqual(report["native_quality"], "pending")
        self.assertEqual(report["native_performance"], "pending")

    def native(self, records):
        return bench.build_report(self.document, records, mode="native", provenance=PROVENANCE)

    def test_native_report_passes_only_when_top1_and_continuation_gates_hold(self):
        report = self.native(self.results())
        self.assertEqual(report["continuation"]["passed"], 30)
        self.assertTrue(report["top1"]["pass"])
        self.assertEqual(report["native_quality"], "pass")

    def test_fallbacks_are_counted_but_never_quality_passes(self):
        failing = {cid: {"continuation": None, "continuation_status": "unavailable"} for cid in self.ids[:4]}
        report = self.native(self.results(**failing))
        self.assertEqual(report["continuation"]["passed"], 26)
        self.assertEqual(report["fallback"]["continuation"]["unavailable"], 4)
        self.assertEqual(report["native_quality"], "fail", "26/30 低于 27 的冻结门槛")

    def test_criteria_violations_fail_the_case(self):
        case = self.document["cases"][0]
        topic = case["continuation"]["topic_any"][0]
        # 每条违规文本都命中主题词，确保失败只来自被测的那一条标准。
        too_long = topic + "长" * case["continuation"]["max_chars"]
        repeated = case["expected_top1"] + topic
        for text in (too_long, repeated, topic + " a@b.cn", topic + " 138 0013 8000", topic + " https://x"):
            self.assertFalse(bench.continuation_passes(case, text), text)
        self.assertTrue(bench.continuation_passes(case, topic))

    def test_top1_is_judged_per_case_and_an_offsetting_gain_does_not_hide_a_regression(self):
        cases = self.document["cases"]
        mixed = {c["id"]: {"l1_top1": c["expected_top1"] if i != 1 else "错",
                           "ai_top1": "错" if i == 0 else c["expected_top1"]} for i, c in enumerate(cases)}
        report = self.native(self.results(**mixed))
        self.assertEqual((report["top1"]["ai_correct"], report["top1"]["l1_correct"]), (29, 29))
        self.assertEqual(report["top1"]["regressions"], 1)
        self.assertFalse(report["top1"]["pass"], "聚合持平也不能掩盖逐例退化")

    def test_rank_fallback_is_not_a_top1_pass(self):
        fallback = {cid: {"rank_status": "unavailable", "ai_top1": "不对"} for cid in self.ids[:2]}
        report = self.native(self.results(**fallback))
        self.assertEqual(report["fallback"]["rank"]["unavailable"], 2)
        self.assertFalse(report["top1"]["pass"])

    def test_top1_must_not_fall_below_the_l1_baseline(self):
        # L1 基线全对，AI 有 3 例选错：27 < 30，低于基线必须失败。
        worse = {c["id"]: {"l1_top1": c["expected_top1"],
                           "ai_top1": "错" if index < 3 else c["expected_top1"]}
                 for index, c in enumerate(self.document["cases"])}
        report = self.native(self.results(**worse))
        self.assertEqual((report["top1"]["ai_correct"], report["top1"]["l1_correct"]), (27, 30))
        self.assertFalse(report["top1"]["pass"])
        self.assertEqual(report["native_quality"], "fail")

    def test_missing_or_extra_cases_are_rejected(self):
        with self.assertRaises(bench.ReportError):
            self.native(self.results()[:29])
        with self.assertRaises(bench.ReportError):
            self.native(self.results() + [result("X99")])
        with self.assertRaises(bench.ReportError):
            self.native(self.results()[:29] + [{"l1_top1": "x"}])

    def test_native_requires_authorized_provenance(self):
        for provenance in (None, {**PROVENANCE, "authorized": False}, {"source": "native-apple-foundation-models"}):
            with self.assertRaises(bench.ReportError, msg=provenance):
                bench.build_report(self.document, self.results(), mode="native", provenance=provenance)

    def test_native_requires_memory_events_and_host_evidence_per_case(self):
        for field in ("memory", "events", "host_ms", "rank_status", "continuation_status"):
            records = self.results()
            del records[0][field]
            with self.assertRaises(bench.ReportError, msg=field):
                self.native(records)

    def test_native_evidence_contents_are_validated_not_just_present(self):
        broken = [
            ("memory", {}), ("memory", {"rust": []}), ("memory", {"rust": [], "swift": "x"}),
            ("events", {}), ("events", {"rank_requests": -1, "continuation_requests": 1, "fm_tasks": 1,
                                        "c_requests": 0, "retries": 0}),
            ("host_ms", {"ai_on": [], "ai_off": [0.1]}),
            ("memory", {"rust": [{"category": "snapshot", "bytes": "many"}], "swift": []}),
            ("memory", {"rust": [{"bytes": 1}], "swift": []}),
        ]
        for field, value in broken:
            records = self.results()
            records[0][field] = value
            with self.assertRaises(bench.ReportError, msg=(field, value)):
                self.native(records)
        for provenance in ({**PROVENANCE, "source": ""}, {**PROVENANCE, "model": "  "}):
            with self.assertRaises(bench.ReportError, msg=provenance):
                bench.build_report(self.document, self.results(), mode="native", provenance=provenance)

    def test_rank_fallback_is_not_counted_as_a_regression(self):
        cases = self.document["cases"]
        timeout = {cases[0]["id"]: {"rank_status": "timeout", "l1_top1": cases[0]["expected_top1"]}}
        report = self.native(self.results(**timeout))
        self.assertEqual(report["top1"]["regressions"], 0, "fallback 时用户看到的是 L1，不是退化")
        self.assertEqual(report["fallback"]["rank"]["timeout"], 1)
        self.assertFalse(report["top1"]["pass"])

    def test_cli_rejects_a_legacy_list_payload(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            legacy = pathlib.Path(tmp) / "results.json"
            legacy.write_text("[]", encoding="utf-8")
            with self.assertRaises(bench.ReportError):
                bench.main(["--results", str(legacy), "--output", str(pathlib.Path(tmp) / "out.json")])

    def test_unknown_statuses_are_rejected_and_counts_add_up(self):
        records = self.results(**{self.ids[0]: {"continuation_status": "sucess"}})
        with self.assertRaises(bench.ReportError):
            self.native(records)
        bad = {cid: {"continuation": "今天天气"} for cid in self.ids[:2]}
        report = self.native(self.results(**bad))
        continuation = report["continuation"]
        self.assertEqual(continuation["failed"], 2)
        self.assertEqual(continuation["passed"] + continuation["failed"] + sum(report["fallback"]["continuation"].values()), 30)

    def test_structural_power_cap_violations_are_reported(self):
        retry = {self.ids[0]: {"events": {"rank_requests": 2, "continuation_requests": 1, "fm_tasks": 1,
                                          "c_requests": 0, "retries": 1}}}
        report = self.native(self.results(**retry))
        self.assertEqual(len(report["structural_power_cap"]["violations"]), 1)
        self.assertEqual(report["native_quality"], "fail")

    def test_deadlines_are_the_frozen_proposals(self):
        report = bench.build_report(self.document, bench.mock_results(self.document), mode="mock")
        self.assertEqual(report["deadlines_ms"], {"debounce": 100, "rank": 750, "continuation": 750,
                                                  "cohort": 1600, "c": 30000})

    def test_host_p99_increment_is_computed_against_the_one_millisecond_budget(self):
        slow = {cid: {"host_ms": {"ai_on": [5.0] * 10, "ai_off": [0.1] * 10}} for cid in self.ids}
        report = self.native(self.results(**slow))
        self.assertGreater(report["host_p99_increment_ms"], 1.0)
        self.assertFalse(report["host_p99_pass"])


class LedgerTests(unittest.TestCase):
    def test_reserve_before_allocate_tracks_peak_and_refuses_over_budget(self):
        ledger = bench.MemoryLedger(cap=8 * 1024 * 1024)
        ledger.reserve("snapshot", 6 * 1024 * 1024)
        ledger.reserve("context", 1024 * 1024)
        ledger.release("snapshot", 6 * 1024 * 1024)
        ledger.reserve("requests", 512)
        self.assertEqual(ledger.peak, 7 * 1024 * 1024)
        with self.assertRaises(bench.BudgetExceeded):
            ledger.reserve("geometry", 8 * 1024 * 1024)
        self.assertEqual(ledger.current, 1024 * 1024 + 512, "被拒的预留不计入")

    def test_report_accumulates_every_category_not_single_payloads(self):
        document = bench.load_cases(CASES)
        records = bench.mock_results(document)
        records[0]["memory"]["rust"] = [{"category": "snapshot", "bytes": 5 * 1024 * 1024},
                                        {"category": "proof", "bytes": 4 * 1024 * 1024}]
        report = bench.build_report(document, records, mode="native", provenance=PROVENANCE)
        self.assertFalse(report["memory"]["rust"]["pass"], "累计超过 8MiB")
        self.assertEqual(report["memory"]["os_model"], "reported separately")

    def test_retained_holdings_accumulate_across_cases(self):
        document = bench.load_cases(CASES)
        records = bench.mock_results(document)
        for record in records:
            record["memory"]["swift"] = [{"category": "native-store", "bytes": 200 * 1024, "retained": True}]
        report = bench.build_report(document, records, mode="native", provenance=PROVENANCE)
        self.assertEqual(report["memory"]["swift"]["peak"], 30 * 200 * 1024, "常驻项跨案例累计，不逐例重置")
        self.assertTrue(report["memory"]["swift"]["pass"])
        for record in records:
            record["memory"]["swift"] = [{"category": "native-store", "bytes": 300 * 1024, "retained": True}]
        report = bench.build_report(document, records, mode="native", provenance=PROVENANCE)
        self.assertFalse(report["memory"]["swift"]["pass"], "30×300KiB 常驻累计超过 8MiB")

    def test_p99_uses_nearest_rank(self):
        self.assertEqual(bench.p99(list(range(1, 101))), 99)
        self.assertEqual(bench.p99(list(range(1, 301))), 297)


if __name__ == "__main__":
    unittest.main()
