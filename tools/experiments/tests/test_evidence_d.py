"""D 最终选择按明确版本；旧证据不能增加最终覆盖计数。"""
import importlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
from evidence_common import run_fixture, put
from lingxi_experiments.json_io import sha256, load_json


class EvidenceDTest(unittest.TestCase):
    def test_final_version_and_old_run_separate(self):
        name = "lingxi_experiments.evidence_d"
        self.assertIsNotNone(importlib.util.find_spec(name), "D adapter missing")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _, roots, mappings = run_fixture(root)
            run_fixture(root, "hand-cold-quanpin-v2")
            groups = importlib.import_module(name).collect_d(roots["ARCHIVE"], root, mappings)
            final = [g for g in groups if g["status"] == "success"]
            self.assertEqual(len(final), 1)
            self.assertEqual(final[0]["scheme"], "quanpin")
            self.assertEqual(len([g for g in groups if g["status"] == "superseded"]), 1)

    def test_summary_rows_attach_to_run_and_reject_mismatch(self):
        api = importlib.import_module("lingxi_experiments.evidence_d")
        self.assertTrue(hasattr(api, "attach_summary"), "summary attachment missing")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            directory, roots, mappings = run_fixture(root)
            case = {"data_row": 1, "physical_line": 1, "reference": "好的",
                    "hypothesis": "好的", "typed_keys": "haode", "matched": 2,
                    "ref_chars": 2, "exact": True, "status": "evaluated", "reason": None}
            totals = {"evaluated": 1, "skipped": 0, "exact": 1, "matched": 2,
                      "ref_chars": 2, "keys": 5, "char_accuracy": 1.0, "sentence_accuracy": 1.0}
            put(directory / "report.json", {"schema_version": 1, "scheme": "quanpin",
                "passes": [{"kind": "eval", "cases": [case], "totals": totals}]})
            row = dict(totals, experiment="hand-cold", scheme="quanpin", dataset="hand-200",
                       subset="all", **{"pass": "eval"})
            summary = put(roots["ARCHIVE"] / "experiments/measured-summary-v3/summary.json", [row])
            groups = api.collect_d(roots["ARCHIVE"], root, mappings)
            api.attach_summary(groups, roots["ARCHIVE"])
            self.assertEqual(groups[0]["report_refs"][-1]["matched"], 2)
            row["matched"] = 1
            put(summary, [row])
            with self.assertRaises(ValueError):
                api.attach_summary(groups, roots["ARCHIVE"])

    def test_matrix_selected_rows_exclude_same_directory_success_retry(self):
        api = importlib.import_module("lingxi_experiments.evidence_d")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            first, roots, mappings = run_fixture(root, "fixture-v3/spelling-matrix/subrun-00001")
            run_fixture(root, "fixture-v3/spelling-matrix/subrun-00002")
            matrix = put(first.parent / "matrix.json", [{"directory": first.name,
                "config": load_json(first / "provenance.json")["run"]}])
            put(first.parent / "success.json", {"artifacts": {"matrix.json": sha256(matrix),
                first.name + "/success.json": sha256(first / "success.json")}})
            groups = api.collect_d(roots["ARCHIVE"], root, mappings)
            self.assertEqual(api.counts_d(groups)["spelling_subruns"], 1)
            other = next(g for g in groups if g["group_id"].endswith("subrun-00002"))
            self.assertFalse(other["final"])
            self.assertEqual(other["status"], "superseded")
