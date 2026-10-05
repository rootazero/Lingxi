"""公开配置转换与失败保护；不改写原字节。"""
import importlib
import importlib.util
from copy import deepcopy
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
            api.publish_index(index, output, roots=roots)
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
                api.publish_index({}, output, roots={})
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
                                  destination / "d.json", roots=roots)
            self.assertEqual(list(outside.iterdir()), [])

    def test_large_index_has_bounded_navigation_pages(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            base = extract_run(directory, roots, mappings)
            value = make_index(base)
            value["groups"] = []
            for number in range(100):
                group = deepcopy(base)
                group["group_id"] = f"run-{number:03}"
                value["groups"].append(group)
            output = Path(tmp) / "published/d.json"
            api.publish_index(value, output, roots=roots)
            pages = list(output.parent.rglob('*.md'))
            self.assertGreater(len(pages), 1)
            self.assertTrue(all(len(p.read_text().splitlines()) <= 800 for p in pages))

    def test_materialize_expands_manifest_into_new_local_file(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            original = put(root / "public-manifest.json", {"schema_version": 1,
                "datasets": [{"id": "original", "path": "${DATA}/original.tsv",
                              "sha256": "a" * 64, "role": "development"}]})
            before = original.read_bytes()
            target = root / "new/config.json"
            api.materialize_config({"manifest": "${INDEX}/public-manifest.json"},
                                   {"INDEX": root, "DATA": root}, target)
            actual = json.loads(target.read_text())
            self.assertNotEqual(actual["manifest"], str(original))
            manifest = json.loads(Path(actual["manifest"]).read_text())
            self.assertEqual(manifest["datasets"][0]["path"], str(root / "original.tsv"))
            self.assertEqual(manifest["datasets"][0]["role"], "development")
            self.assertEqual(original.read_bytes(), before)

    def test_identical_raw_manifests_in_distinct_directories_keep_both_paths(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            base = extract_run(directory, roots, mappings)
            value = make_index(base)
            first = deepcopy(base)
            second = deepcopy(base)
            second["group_id"] += "-other"
            for group, folder in ((first, "fixture"), (second, "fixture-v2")):
                raw = put(roots["ARCHIVE"] / folder / "manifest.json",
                          {"datasets": [{"path": "train.tsv"}]})
                group["config"]["manifest"] = {
                    "original": {"root": "ARCHIVE", "path": folder + "/manifest.json",
                                 "sha256": sha256(raw), "availability": "local"},
                    "value": {"datasets": [{"path": "${ARCHIVE}/" + folder + "/train.tsv"}]}}
            value["groups"] = [first, second]
            output = Path(tmp) / "published/d.json"
            api.publish_index(value, output, roots=roots)
            groups = json.loads(output.read_text())["groups"]
            refs = [g["config"]["manifest"]["public"]["path"] for g in groups]
            self.assertNotEqual(*refs)
            paths = [json.loads((output.parent / ref).read_text())["datasets"][0]["path"]
                     for ref in refs]
            self.assertEqual(paths, ["${ARCHIVE}/fixture/train.tsv",
                                     "${ARCHIVE}/fixture-v2/train.tsv"])

    def test_large_manifest_uses_bounded_machine_representation(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            base = extract_run(directory, roots, mappings)
            raw = put(roots["ARCHIVE"] / "manifest.json", {"schema_version": 1})
            base["config"]["manifest"] = {
                "original": {"root": "ARCHIVE", "path": "manifest.json",
                             "sha256": sha256(raw), "availability": "local"},
                "value": {"datasets": [{"id": str(i), "path": "${ARCHIVE}/train.tsv",
                                        "source_data_rows": list(range(1000))}
                                       for i in range(20)]}}
            output = Path(tmp) / "published/d.json"
            api.publish_index(make_index(base), output, roots=roots)
            paths = list((output.parent / "manifests").rglob("*.json"))
            self.assertTrue(all(len(p.read_text().splitlines()) <= 800 for p in paths))
            self.assertLess(output.stat().st_size, paths[0].stat().st_size)
