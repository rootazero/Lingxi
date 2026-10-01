"""终审I1/I2/I3：合法配置、原路径语义与typed/canonical行为。"""
import importlib
import json
from pathlib import Path
import tempfile
import unittest
from common import inputs, repository, fake_build, fake_eval
from evidence_common import run_fixture, put
from test_evidence_verify import make_index
from lingxi_experiments.evidence_extract import extract_run
from lingxi_experiments.evidence_publish import publish_index, materialize_config
from lingxi_experiments.json_io import sha256, load_json
from lingxi_experiments.cli import _inputs


def replay_fixture(root):
    directory, roots, mappings = run_fixture(root)
    validated = inputs(roots["ARCHIVE"] / "experiments")
    provenance = load_json(directory / "provenance.json")
    provenance["run"].update(dataset="tiny", role="development", learning_mode="cold",
                             learner_config={}, engine_tunes={}, seed=20260930, variant="typed")
    provenance["inputs"] = {"/old/source/data/experiments/" + str(p.relative_to(
        roots["ARCHIVE"] / "experiments")): digest for p, digest in validated.hashes.items()}
    put(directory / "provenance.json", provenance)
    receipt = load_json(directory / "success.json")
    receipt["identity"] = provenance
    receipt["artifacts"]["provenance.json"] = sha256(directory / "provenance.json")
    put(directory / "success.json", receipt)
    return directory, roots, mappings, validated


def materialized(root, directory, roots, mappings):
    output = root / "public/index.json"
    group = extract_run(directory, roots, mappings)
    publish_index(make_index(group), output, roots=roots)
    config = load_json(output)["groups"][0]["config"]["public"]
    target = root / "fresh/config.json"
    materialize_config(load_json(output.parent / config["path"]),
                       {**roots, "INDEX": output.parent}, target)
    return target


class FinalReplayTest(unittest.TestCase):
    def test_cold_public_config_is_accepted_by_real_loader(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            directory, roots, mappings, validated = replay_fixture(root)
            config = extract_run(directory, roots, mappings)["config"]["value"]
            self.assertNotIn("learner_config", config)
            target = materialized(root, directory, roots, mappings)
            actual = _inputs(target)
            self.assertEqual(actual.config["learning_mode"], "cold")

    def test_relative_dictionary_survives_new_config_directory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            directory, roots, mappings, validated = replay_fixture(root)
            target = materialized(root, directory, roots, mappings)
            self.assertEqual(Path(load_json(target)["dict"]["path"]), validated.dictionary)
            self.assertEqual(_inputs(target).dictionary, validated.dictionary)

    def test_replay_entry_runs_recorded_canonical_instead_of_typed(self):
        api = importlib.import_module("lingxi_experiments.evidence_replay")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            validated = inputs(root)
            data = validated.datasets[0].path
            data.write_text("好的\thade\thcde\n")
            reading = put(root / "readings.json", {"schema_version": 1, "rows": [{
                "data_row": 1, "sentence": "好的", "syllables": ["hao", "de"],
                "canonical_quanpin": "haode", "canonical_xiaohe": "hcde",
                "tags": [], "source": "manual"}]})
            manifest = load_json(validated.manifest.path)
            manifest["datasets"][0].update(input_kind="typed", sha256=sha256(data),
                readings=reading.name, readings_sha256=sha256(reading))
            put(validated.manifest.path, manifest)
            from lingxi_experiments.provenance import build
            repo = repository(root)
            record = build(repo, repo / "data/build", executor=fake_build)
            for variant, expected in (("typed", "hade"), ("canonical", "haode")):
                output = repo / "data" / variant
                api.replay_run(validated.config_path, record.path, output,
                               dataset="tiny", scheme="quanpin", variant=variant, executor=fake_eval)
                report = load_json(output / "report.json")
                self.assertEqual(report["passes"][0]["cases"][0]["typed_keys"], expected)
                self.assertEqual(load_json(output / "provenance.json")["run"]["variant"], variant)
