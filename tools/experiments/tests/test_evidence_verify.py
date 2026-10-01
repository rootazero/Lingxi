"""缺原证据或字节被覆盖时不能宣称完整核验成功。"""
import importlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
from evidence_common import run_fixture
from lingxi_experiments.evidence_extract import extract_run


def make_index(group):
    return {"schema_version": 1, "batch": "d", "generated_from": {}, "roots": {},
            "groups": [group], "coverage": {"expected": {}, "observed": {}}}


class EvidenceVerifyTest(unittest.TestCase):
    def api(self):
        name = "lingxi_experiments.evidence_verify"
        self.assertIsNotNone(importlib.util.find_spec(name), "verifier missing")
        return importlib.import_module(name)

    def test_receipt_hash_beats_current_file_hash(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            index = make_index(extract_run(directory, roots, mappings))
            (directory / "report.json").write_text("{}")
            result = api.verify_index(index, roots, scope="full")
            self.assertFalse(result["ok"])
            self.assertTrue(any("report.json" in m["path"] for m in result["mismatches"]))

    def test_public_success_does_not_imply_full_success(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            index = make_index(extract_run(directory, roots, mappings))
            (directory / "report.json").unlink()
            self.assertTrue(api.verify_index(index, roots, scope="public")["ok"])
            full = api.verify_index(index, roots, scope="full")
            self.assertFalse(full["ok"])
            self.assertTrue(full["missing"])

    def test_wrong_coverage_and_path_escape_fail(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            index = make_index(extract_run(directory, roots, mappings))
            index["coverage"] = {"expected": {"measured": 8}, "observed": {"measured": 7}}
            self.assertFalse(api.verify_index(index, roots, scope="public")["ok"])
            index["groups"][0]["outputs"][0]["path"] = "../escape"
            with self.assertRaises(ValueError):
                api.verify_index(index, roots, scope="full")

    def test_coverage_cannot_hide_omitted_groups(self):
        api = self.api()
        value = make_index({})
        value["groups"] = []
        value["coverage"] = {"expected": {"measurements": 8},
                              "observed": {"measurements": 8}}
        self.assertFalse(api.verify_index(value, {}, scope="public")["ok"])

    def test_changed_public_command_fails_its_recorded_hash(self):
        from lingxi_experiments.evidence_publish import publish_index
        import json
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            output = Path(tmp) / "published/d.json"
            publish_index(make_index(extract_run(directory, roots, mappings)), output, roots=roots)
            index = json.loads(output.read_text())
            index["groups"][0]["commands"][0]["public"]["argv"].append("--changed")
            roots["INDEX"] = output.parent
            result = self.api().verify_index(index, roots, scope="public")
            self.assertFalse(result["ok"])
            self.assertTrue(any("command" in m["path"] for m in result["mismatches"]))
