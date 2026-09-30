import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
import subprocess

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lingxi_experiments.manifest import load_manifest, validate_inputs, partition_rows, validate_output
from lingxi_experiments.partition import RECIPE


class ManifestTests(unittest.TestCase):
    def test_versioned_manifest_and_cli_validate_all_real_datasets(self):
        repo = Path(__file__).resolve().parents[3]
        actual = repo/"assets/eval/manifest.json"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _, config, _ = self.fixture(root)
            request = json.loads(config.read_text()) | {
                "manifest": str(actual), "datasets": ["hand-200", "hand-long-60"],
                "schemes": ["quanpin", "xiaohe"], "purpose": "acceptance"}
            config.write_text(json.dumps(request))
            inputs = validate_inputs(load_manifest(actual), config)
            self.assertEqual(len(inputs.datasets), 2)
            request.update(datasets=["spelling-dev"], schemes=["quanpin"], purpose="scan")
            config.write_text(json.dumps(request))
            validate_inputs(load_manifest(actual), config)
            result = subprocess.run([sys.executable, "-m", "lingxi_experiments", "validate", "--config", str(config)],
                                    cwd=repo/"tools/experiments", capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)["status"], "valid")

    def fixture(self, root, role="development"):
        data = root / "输入 数据.tsv"
        data.write_text("# comment\n好的\thaode\thcde\n")
        digest = hashlib.sha256(data.read_bytes()).hexdigest()
        path = root / "manifest.json"
        path.write_text(json.dumps({"schema_version": 1, "datasets": [{
            "id": "tiny", "path": data.name, "sha256": digest, "readings": None,
            "readings_sha256": None, "role": role, "input_kind": "canonical",
            "applicable_schemes": ["quanpin", "xiaohe"], "subsets": []}]}))
        dictionary = root / "dict.lx"
        dictionary.write_bytes(b"fixture")
        config = root / "config.json"
        config.write_text(json.dumps({"schema_version": 1, "recipe_version": 1,
            "manifest": path.name, "dict": {"path": dictionary.name, "sha256": hashlib.sha256(b"fixture").hexdigest()},
            "datasets": ["tiny"], "schemes": ["quanpin"], "purpose": "scan",
            "learning_mode": "cold", "engine_tunes": {}, "seed": 20260930}))
        return path, config, data

    def test_manifest_rejects_hash_mismatch_and_unknown_fields(self):
        with tempfile.TemporaryDirectory() as tmp:
            path, config, data = self.fixture(Path(tmp))
            data.write_text("changed")
            with self.assertRaisesRegex(ValueError, "hash"):
                validate_inputs(load_manifest(path), config)
            source = json.loads(path.read_text())
            source["unknown"] = True
            path.write_text(json.dumps(source))
            with self.assertRaisesRegex(ValueError, "unknown"):
                load_manifest(path)

    def test_derived_acceptance_cannot_be_scanned(self):
        with tempfile.TemporaryDirectory() as tmp:
            path, config, _ = self.fixture(Path(tmp), "acceptance")
            with self.assertRaisesRegex(ValueError, "acceptance"):
                validate_inputs(load_manifest(path), config)
            source = json.loads(path.read_text())
            child = dict(source["datasets"][0], id="child", role="development", parent="tiny")
            source["datasets"].append(child)
            path.write_text(json.dumps(source))
            request = json.loads(config.read_text())
            request["datasets"] = ["child"]
            config.write_text(json.dumps(request))
            with self.assertRaisesRegex(ValueError, "role|acceptance"):
                validate_inputs(load_manifest(path), config)

    def test_partition_groups_duplicate_texts_with_exact_seed_recipe(self):
        rows = [{"data_row": i+1, "sentence": s} for i,s in enumerate(["好的", "你好", "好的", "山叶", "清茶"])]
        partitions = partition_rows(rows)
        development = {r["sentence"] for r in partitions.development}
        acceptance = {r["sentence"] for r in partitions.acceptance}
        self.assertFalse(development & acceptance)
        for row in rows:
            expected = int.from_bytes(hashlib.sha256(("20260930\n"+row["sentence"]).encode()).digest()[:8], "big") % 5 == 0
            self.assertEqual(row["sentence"] in development, expected)
        self.assertEqual(len(partitions.development)+len(partitions.acceptance), 5)

    def test_paths_with_spaces_and_unicode_resolve_from_config(self):
        with tempfile.TemporaryDirectory(prefix="灵犀 输入 ") as tmp:
            root = Path(tmp)
            path, config, data = self.fixture(root)
            validated = validate_inputs(load_manifest(path), config)
            self.assertEqual(validated.datasets[0].path, data.resolve())
            self.assertEqual(validated.dictionary, (root/"dict.lx").resolve())
            for output in (data, root, path):
                with self.assertRaisesRegex(ValueError, "conflict"):
                    validate_output(validated, output)
            alias = root/"alias.tsv"
            alias.symlink_to(data)
            with self.assertRaisesRegex(ValueError, "conflict"):
                validate_output(validated, alias)
            self.assertEqual(validate_output(validated, root/"new output"), (root/"new output").resolve())

    def test_frozen_external_partition_requires_exact_source_rows(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path, config, data = self.fixture(root, "historical")
            sentences = ["句子"+str(i) for i in range(50)]
            data.write_text("".join(s+"\thaode\thcde\n" for s in sentences))
            source = json.loads(path.read_text())
            parent = source["datasets"][0]
            parent["sha256"] = hashlib.sha256(data.read_bytes()).hexdigest()
            rows = [dict(data_row=i+1, sentence=s) for i,s in enumerate(sentences)]
            selected = partition_rows(rows).development
            child_path = root/"partition.tsv"
            child_path.write_text("".join(r["sentence"]+"\thaode\thcde\n" for r in selected))
            child = dict(parent, id="dev", path=child_path.name, role="development", parent="tiny",
                         partition="development", partition_recipe=RECIPE,
                         source_data_rows=[r["data_row"] for r in selected],
                         sha256=hashlib.sha256(child_path.read_bytes()).hexdigest())
            source["datasets"].append(child)
            path.write_text(json.dumps(source))
            request = json.loads(config.read_text()) | {"datasets": ["dev"]}
            config.write_text(json.dumps(request))
            validate_inputs(load_manifest(path), config)
            child["source_data_rows"] = [1]
            path.write_text(json.dumps(source))
            with self.assertRaisesRegex(ValueError, "source_data_rows"):
                validate_inputs(load_manifest(path), config)

    def test_typed_learning_requires_readings_and_learner_hashes_are_checked(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path, config, _ = self.fixture(root)
            request = json.loads(config.read_text()) | {"learning_mode": "learner"}
            directory = root/"learning source"
            directory.mkdir()
            hashes = {}
            for name in ("words.tsv", "counts.tsv", "ngram.tsv"):
                (directory/name).write_text("# lingxi fixture\n")
                hashes[name] = hashlib.sha256((directory/name).read_bytes()).hexdigest()
            request["learner"] = {"path": directory.name, "hashes": hashes}
            config.write_text(json.dumps(request))
            validate_inputs(load_manifest(path), config)
            (directory/"ngram.tsv").write_text("changed")
            with self.assertRaisesRegex(ValueError, "hash"):
                validate_inputs(load_manifest(path), config)
            del request["learner"]
            request["learning_mode"] = "learn"
            config.write_text(json.dumps(request))
            source = json.loads(path.read_text())
            source["datasets"][0]["input_kind"] = "typed"
            path.write_text(json.dumps(source))
            with self.assertRaisesRegex(ValueError, "requires canonical"):
                validate_inputs(load_manifest(path), config)

    def test_duplicate_json_keys_and_invalid_configs_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            path, config, _ = self.fixture(Path(tmp))
            original = json.loads(config.read_text())
            for patch in [{"limit": 1}, {"engine_tunes":{"no_such_setting":1}},
                          {"learner_config":{"personal_mu_cap":1.1}},
                          {"schemes":["unknown"]}, {"seed":True}]:
                config.write_text(json.dumps(original | patch))
                with self.assertRaises(ValueError):
                    validate_inputs(load_manifest(path), config)
            config.write_text(json.dumps(original|{"learning_mode":"learn","learner_config":{"personal_k":"8"}}))
            with self.assertRaisesRegex(ValueError,"numeric"):
                validate_inputs(load_manifest(path),config)
            path.write_text('{"schema_version":1,"schema_version":1,"datasets":[]}')
            with self.assertRaisesRegex(ValueError, "duplicate"):
                load_manifest(path)


if __name__ == "__main__":
    unittest.main()
