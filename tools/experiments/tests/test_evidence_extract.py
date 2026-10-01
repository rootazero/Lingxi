"""共享配置不能吞掉方案/角色，提取不能写原始证据。"""
import importlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
from evidence_common import run_fixture, put
from lingxi_experiments.json_io import sha256


class EvidenceExtractTest(unittest.TestCase):
    def api(self):
        name = "lingxi_experiments.evidence_extract"
        self.assertIsNotNone(importlib.util.find_spec(name), "extractor missing")
        return importlib.import_module(name)

    def test_one_config_two_schemes_and_roles(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            q, roots, mappings = run_fixture(root)
            x, _, _ = run_fixture(root, "hand-cold-xiaohe-v3", "xiaohe", "development")
            before = {p: sha256(p) for p in root.rglob('*') if p.is_file()}
            first = api.extract_run(q, roots, mappings)
            second = api.extract_run(x, roots, mappings)
            self.assertNotEqual(first["group_id"], second["group_id"])
            self.assertEqual(first["scheme"], "quanpin")
            self.assertEqual(second["scheme"], "xiaohe")
            self.assertEqual(first["config"]["original"]["sha256"],
                             second["config"]["original"]["sha256"])
            self.assertEqual(first["config"]["effective"]["role"], "acceptance")
            self.assertEqual(second["config"]["effective"]["role"], "development")
            self.assertEqual(first, api.extract_run(q, roots, mappings))
            self.assertEqual(before, {p: sha256(p) for p in root.rglob('*') if p.is_file()})

    def test_generation_script_is_not_claimed_as_original_config(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            put(directory / "provenance.json", {"source_commit": "a" * 40,
                                                  "parent": "original", "inputs": {}})
            (directory / "success.json").unlink()
            result = api.extract_run(directory, roots, mappings)
            self.assertIsNone(result["config"]["original"])
            self.assertEqual(result["config"]["origin"], "command-defined")
            self.assertEqual(result["status"], "missing_evidence")
