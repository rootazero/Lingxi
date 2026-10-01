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

    def test_public_subrun_config_applies_actual_parameters(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            from lingxi_experiments.json_io import load_json
            provenance = load_json(directory / "provenance.json")
            provenance["run"].update(engine_tunes={"correction_penalty": -4.6},
                                      learning_mode="learn", learner_config={"personal_k": 16},
                                      seed=20260930)
            put(directory / "provenance.json", provenance)
            receipt = load_json(directory / "success.json")
            receipt["identity"] = provenance
            receipt["artifacts"]["provenance.json"] = sha256(directory / "provenance.json")
            put(directory / "success.json", receipt)
            result = api.extract_run(directory, roots, mappings)
            self.assertEqual(result["config"]["value"]["engine_tunes"],
                             {"correction_penalty": -4.6})
            self.assertEqual(result["config"]["value"]["schemes"], ["quanpin"])
            self.assertEqual(result["config"]["value"]["learner_config"], {"personal_k": 16})

    def test_mounted_subrun_config_preserves_source_table_hashes(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            from lingxi_experiments.json_io import load_json
            provenance = load_json(directory / "provenance.json")
            provenance["run"]["learning_mode"] = "learner"
            expected = {}
            for name in ("words.tsv", "counts.tsv", "ngram.tsv"):
                source = roots["ARCHIVE"] / "experiments/source-learner" / name
                source.parent.mkdir(parents=True, exist_ok=True)
                source.write_text("# original learning fixture\n")
                expected[name] = sha256(source)
                provenance["inputs"]["/old/source/data/experiments/source-learner/" + name] = expected[name]
            put(directory / "provenance.json", provenance)
            receipt = load_json(directory / "success.json")
            receipt["identity"] = provenance
            receipt["artifacts"]["provenance.json"] = sha256(directory / "provenance.json")
            put(directory / "success.json", receipt)
            config = api.extract_run(directory, roots, mappings)["config"]["value"]
            self.assertIn("learner", config)
            self.assertEqual(config["learner"]["hashes"], expected)
            self.assertEqual(config["learner"]["path"], "${ARCHIVE}/experiments/source-learner")

    def test_public_manifest_resolves_source_relative_paths(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp))
            from lingxi_experiments.json_io import load_json
            manifest = put(roots["ARCHIVE"] / "experiments/manifest.json", {"schema_version": 1,
                "datasets": [{"id": "original", "path": "keys.tsv", "sha256": "a" * 64,
                              "readings": None, "role": "development"}]})
            config = roots["ARCHIVE"] / "experiments/config.json"
            data = load_json(config)
            data["manifest"] = "/old/source/data/experiments/manifest.json"
            put(config, data)
            provenance = load_json(directory / "provenance.json")
            provenance["inputs"]["/old/source/data/experiments/config.json"] = sha256(config)
            provenance["inputs"]["/old/source/data/experiments/manifest.json"] = sha256(manifest)
            put(directory / "provenance.json", provenance)
            receipt = load_json(directory / "success.json")
            receipt["identity"] = provenance
            receipt["artifacts"]["provenance.json"] = sha256(directory / "provenance.json")
            put(directory / "success.json", receipt)
            result = api.extract_run(directory, roots, mappings)["config"]
            self.assertIn("manifest", result)
            self.assertEqual(result["manifest"]["value"]["datasets"][0]["path"],
                             "${ARCHIVE}/experiments/keys.tsv")
