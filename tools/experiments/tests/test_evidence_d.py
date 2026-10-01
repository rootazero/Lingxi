"""D 最终选择按明确版本；旧证据不能增加最终覆盖计数。"""
import importlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
from evidence_common import run_fixture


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
