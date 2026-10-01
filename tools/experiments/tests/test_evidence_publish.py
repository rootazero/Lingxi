"""公开配置转换与失败保护；不改写原字节。"""
import importlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from evidence_common import run_fixture, put
from lingxi_experiments.evidence_extract import extract_run
from lingxi_experiments.json_io import sha256
from test_evidence_verify import make_index


class EvidencePublishTest(unittest.TestCase):
    def api(self):
        name = "lingxi_experiments.evidence_publish"
        self.assertIsNotNone(importlib.util.find_spec(name), "publisher missing")
        return importlib.import_module(name)

    def test_distinct_raw_and_public_hashes(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            index = make_index(extract_run(directory, roots, mappings))
            raw = roots["ARCHIVE"] / "experiments/config.json"
            original = sha256(raw)
            output = Path(tmp) / "published/d.json"
            api.publish_index(index, output)
            public = json.loads(output.read_text())["groups"][0]["config"]["public"]
            self.assertNotEqual(public["sha256"], original)
            self.assertEqual(sha256(raw), original)
            self.assertTrue(output.with_suffix('.md').is_file())

    def test_failed_publish_preserves_existing_output(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "d.json"
            output.write_text("previous")
            with self.assertRaises(ValueError):
                api.publish_index({}, output)
            self.assertEqual(output.read_text(), "previous")

    def test_materialize_preserves_values_and_rejects_unknown_root(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            config = {"dict": {"path": "${DATA}/base.lx"}, "seed": 20260930,
                      "engine_tunes": {"correction_penalty": -3}}
            target = root / "new.json"
            api.materialize_config(config, {"DATA": root}, target)
            actual = json.loads(target.read_text())
            self.assertEqual(actual["dict"]["path"], str(root / "base.lx"))
            self.assertEqual(actual["seed"], 20260930)
            self.assertEqual(actual["engine_tunes"], {"correction_penalty": -3})
            with self.assertRaises(ValueError):
                api.materialize_config(config, {}, root / "bad.json")
            with self.assertRaises(ValueError):
                api.materialize_config(config, {"DATA": root}, target)

    def test_parent_symlink_cannot_redirect_config_writes(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            directory, roots, mappings = run_fixture(root)
            destination = root / "published"
            destination.mkdir()
            outside = root / "outside"
            outside.mkdir()
            (destination / "configs").symlink_to(outside)
            with self.assertRaises(ValueError):
                api.publish_index(make_index(extract_run(directory, roots, mappings)),
                                  destination / "d.json")
            self.assertEqual(list(outside.iterdir()), [])
