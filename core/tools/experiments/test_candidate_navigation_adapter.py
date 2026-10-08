#!/usr/bin/env python3
"""离线 adapter 回归；真实 slice 审计不是 T1 完成证据。无需 Cargo/Swift。"""
import copy
import pathlib
import tempfile
import unittest

import candidate_navigation_adapter as adapter
import candidate_navigation_perf as runner

ROOT = pathlib.Path(__file__).resolve().parents[3]


class AdapterTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.raw = (adapter.read_records(ROOT / ".local/nav-perf/engine/engine-final.log")
                   + adapter.read_records(ROOT / "core/tools/experiments/artifacts/2026-10-07-ffi-navigation/full.log")
                   + adapter.read_records(ROOT / ".local/nav-perf/swift/layout-records.jsonl")
                   + adapter.read_records(ROOT / "core/tools/experiments/artifacts/2026-10-08-swiftffi-navigation/records.reassembled.log"))

    def report(self, records):
        # 故意不补 suite RSS；测试缺失证据的拒绝门。
        return runner.build_report([adapter.normalize(r) for r in records],
                                   expected_matrix=adapter.expected_matrix())

    def test_complete_raw_slice_inventory(self):
        result = adapter.inventory(self.raw)
        self.assertTrue(result["ok"], result["errors"])
        self.assertEqual([result["summary"][p]["records"] for p in ("engine", "ffi", "swift", "swiftffi")],
                         [75, 60, 720, 60])
        self.assertEqual(result["summary"]["swift"]["timed_sample_counts"], 3600000)
        # Swift memory 观察是同批采样边界，不得算第二批独立 timing。
        self.assertEqual(result["summary"]["swift"]["record_sample_counts"], 7200000)

    def test_preserve_every_raw_value(self):
        for raw in self.raw:
            original = copy.deepcopy(raw)
            normalized = adapter.normalize(raw)
            self.assertEqual(raw, original)
            self.assertEqual(normalized["raw_record"], raw)
            for field in ("source_commit", "source_tree_sha256", "fixture_sha256", "actual_total",
                          "fixture_entry_count", "sample_count", "warmup_count", "round", "category",
                          "operation", "timing_ns", "memory"):
                self.assertEqual(normalized[field], raw[field])
            # 只有 swift 真实 FFI 切片的 producer 角色被规范化为 swiftffi；raw 值在 raw_record 保留。
            expected_probe = "swiftffi" if raw["case_id"].startswith("swiftffi-") else raw["probe"]
            self.assertEqual(normalized["probe"], expected_probe)
            for key, value in raw["metadata"].items():
                self.assertEqual(normalized["metadata"][key], value)

    def test_declared_matrix_independent_of_observation(self):
        before = adapter.expected_matrix()
        truncated = self.raw[:-1]
        self.assertFalse(adapter.inventory(truncated)["ok"])
        self.assertEqual(adapter.expected_matrix(), before)
        errors = self.report(truncated)
        self.assertTrue(any("missing rounds" in e for e in runner.validate(errors).errors))

    def test_entire_category_missing_fails(self):
        # swiftffi 也是 real-FFI；整类缺失必须同时去掉两个 producer。
        only_host = [r for r in self.raw if r["probe"] != "ffi"]
        self.assertTrue(adapter.inventory(only_host)["errors"])
        records = [r for r in self.raw if r["category"] != "real-FFI"]
        self.assertFalse(adapter.inventory(records)["ok"])
        self.assertIn("missing required category real-FFI", runner.validate(self.report(records)).errors)

    def test_missing_forward_variant_not_covered_by_previous(self):
        records = [r for r in self.raw if not (r["category"] == "synthetic-layout" and
                   r["metadata"]["measured_operation"] == "forward")]
        errors = runner.validate(self.report(records)).errors
        self.assertTrue(any("missing required variant 'forward'" in e for e in errors))

    def test_duplicate_raw_record_rejected(self):
        self.assertFalse(adapter.inventory(self.raw + [self.raw[0]])["ok"])

    def test_metadata_missing_not_filled(self):
        raw = copy.deepcopy(self.raw[0])
        for key in ("scope", "rust_version", "swift_version"):
            del raw["metadata"][key]
        result = adapter.normalize(raw)
        self.assertNotIn("measured_scope", result["metadata"])
        self.assertNotIn("tool_versions", result["metadata"])
        self.assertTrue(runner._metadata_errors(result))

    def test_mixed_identity_and_wrong_count_fail(self):
        records = copy.deepcopy(self.raw)
        records[0]["source_commit"] = "0" * 40
        records[0]["sample_count"] = 9999
        result = adapter.inventory(records)
        self.assertFalse(result["ok"])
        self.assertTrue(any("mixed raw identity" in e for e in result["errors"]))
        self.assertTrue(any("raw count mismatch" in e for e in result["errors"]))

    def test_actual_total_never_inferred_from_entries(self):
        sample = adapter.normalize(self.raw[0])
        self.assertEqual(sample["actual_total"], 5)
        self.assertEqual(sample["fixture_entry_count"], 54)
        ffi = adapter.normalize(next(r for r in self.raw if r["probe"] == "ffi"))
        self.assertEqual(ffi["actual_total"], 6)
        self.assertIsNone(ffi["fixture_entry_count"])

    def test_rebuild_preserved_and_observed_scopes_freeze(self):
        report = self.report(self.raw)
        self.assertEqual(sum(r["operation"] == "rebuild" and r["probe"] == "swift"
                             for r in report["records"]), 60)
        # 缺 time 证据仍拒绝；加真实文件解析值后所有 scope 必须合法。
        self.assertIn("swift suite peak RSS missing/invalid (time.txt maximum resident set size)",
                      runner.validate(report).errors)
        report["swift_suite_peak_rss"] = {"bytes": 1037303808, "metric": "maximum resident set size",
                                          "scope": "swift_suite_aggregate", "source": "time.txt"}
        self.assertIn("swiftffi suite peak RSS missing/invalid (time-swiftffi.txt maximum resident set size)",
                      runner.validate(report).errors)
        report["swiftffi_suite_peak_rss"] = {"bytes": 331186176, "metric": "maximum resident set size",
                                             "scope": "swiftffi_suite_aggregate", "source": "time-swiftffi.txt"}
        self.assertTrue(runner.validate(report).ok, runner.validate(report).errors)
        budget = runner.freeze(report)
        self.assertTrue(runner.compare(report, budget).ok)
        self.assertEqual(budget["rebuild_p99_ns"], report["rebuild_p99_ns"])

    def test_matrix_strictly_isomorphic_after_explicit_workload_mapping(self):
        expected, errors = runner._declared_scopes(adapter.expected_matrix())
        self.assertFalse(errors, errors)
        observed = set()
        for raw in self.raw:
            row = adapter.normalize(raw)
            self.assertIsNone(raw.get("workload"))
            self.assertEqual(row["workload"], row["case_id"])
            observed.add((row["workload"], row["case_id"], row["operation"], runner._variant(row)))
        self.assertEqual(set(expected), observed)
        self.assertEqual(len(expected), 171 + 12)

    def test_missing_memory_variant_cannot_shrink_contract(self):
        rows = [r for r in self.raw if not (r["category"] == "synthetic-layout" and r["operation"] == "memory"
                and r["metadata"]["measured_operation"] == "rebuild")]
        errors = runner.validate(self.report(rows)).errors
        self.assertTrue(any("op memory missing required variant 'rebuild'" in e for e in errors))

    def test_each_producer_declares_matrix_without_observations(self):
        matrices = adapter.producer_matrices()
        self.assertEqual(set(matrices), {"engine", "ffi", "swift", "swiftffi"})
        self.assertEqual([len(matrices[p]) for p in ("engine", "ffi", "swift", "swiftffi")], [3, 3, 12, 3])
        combined = {}
        for matrix in matrices.values():
            combined.update(matrix)
        self.assertEqual(combined, adapter.expected_matrix())
        self.assertIn("rebuild", matrices["swift"]["layout-n128-w280-s1"]
                      ["layout-n128-w280-s1"]["operations"])

    def test_conflicting_canonical_aliases_rejected(self):
        for probe, field, value in (("engine", "measured_scope", "unrelated scope"),
                                    ("ffi", "measured_scope", "full E2E"),
                                    ("swift", "width_pt", 999),
                                    ("swift", "variant", "prefix_scan")):
            with self.subTest(probe=probe, field=field):
                row = copy.deepcopy(next(r for r in self.raw if r["probe"] == probe))
                target = row if field == "variant" else row["metadata"]
                target[field] = value
                with self.assertRaisesRegex(ValueError, "conflicting canonical"):
                    adapter.normalize(row)

    def test_runner_rejects_each_mutated_contract_dimension(self):
        changes = (("source_commit", "0" * 40, "mixed identity"),
                   ("round", 5, "round out of range"),
                   ("sample_count", 9999, "sample_count"),
                   ("actual_total", 54, "inconsistent category/fixture/actual_total"),
                   ("variant", "invented", "undeclared workload/case/operation/variant"))
        for field, value, message in changes:
            with self.subTest(field=field):
                records = copy.deepcopy(self.raw)
                records[0][field] = value
                report = self.report(records)
                self.assertTrue(any(message in e for e in runner.validate(report).errors))
                with self.assertRaisesRegex(ValueError, "cannot freeze invalid baseline"):
                    runner.freeze(report)
        records = copy.deepcopy(self.raw)
        del records[0]["metadata"]["machine"]
        self.assertTrue(any("metadata.machine" in e for e in runner.validate(self.report(records)).errors))

    def test_cli_audits_without_formal_baseline_or_budget(self):
        with tempfile.TemporaryDirectory() as temp:
            output = pathlib.Path(temp)
            self.assertEqual(adapter.main(["--root", str(ROOT), "--output", str(output)]), 3)
            audit = adapter.strict_json((output / "audit.json").read_text())
            self.assertTrue(audit["raw_inventory"]["ok"])
            self.assertFalse(audit["validate"]["ok"])
            self.assertFalse(audit["freeze"]["ok"])
            self.assertEqual(set(audit["producer_expected_matrices"]), {"engine", "ffi", "swift", "swiftffi"})
            self.assertEqual(audit["status"], "BLOCKED")
            self.assertIn("swiftffi time log absent; swiftffi suite RSS unproven.", audit["contract_blockers"])
            self.assertEqual(audit["scope_validation"]["engine"]["freeze"]["ok"], False)
            self.assertEqual(set(p.name for p in output.iterdir()), {"rust.json", "swift.json", "audit.json"})

    def test_strict_json_rejects_duplicate_and_nonfinite(self):
        for text in ('{"a":1,"a":2}', '{"a":NaN}', '{"a":Infinity}'):
            with self.assertRaises(ValueError):
                adapter.strict_json(text)


if __name__ == "__main__":
    unittest.main()
