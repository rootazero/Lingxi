from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lingxi_experiments.provenance import build
from lingxi_experiments.runner import run
from lingxi_experiments.models import RunConfig
from lingxi_experiments.json_io import sha256
from tests.common import repository, inputs, fake_build, fake_eval


class RunnerTests(unittest.TestCase):
    def setup(self, root, mode="cold"):
        repo = repository(root)
        record = build(repo, root/"build", executor=fake_build)
        source = inputs(root, mode)
        return record, source, RunConfig("tiny", "quanpin", mode)

    def test_run_output_conflict_and_nonempty_learning_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record, source, config = self.setup(root, "learn")
            with self.assertRaisesRegex(ValueError, "conflict"):
                run(config, source, record, source.datasets[0].path, executor=fake_eval)
            output = root/"run"
            (output/"learner").mkdir(parents=True)
            (output/"learner"/"old.tsv").write_text("old")
            with self.assertRaisesRegex(ValueError, "nonempty"):
                run(config, source, record, output, executor=fake_eval)

    def test_learner_source_hashes_are_preserved(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record, source, config = self.setup(root, "learner")
            before = {p.name: sha256(p) for p in source.learner.iterdir()}
            def change_copy(argv, **kwargs):
                copied = Path(argv[argv.index("--learner")+1])
                self.assertNotEqual(copied, source.learner)
                (copied/"words.tsv").write_text("changed copied words")
                return fake_eval(argv, **kwargs)
            run(config, source, record, root/"run", executor=change_copy)
            self.assertEqual(before, {p.name: sha256(p) for p in source.learner.iterdir()})

    def test_changed_input_after_process_has_no_success_marker(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record, source, config = self.setup(root)
            def change_input(argv, **kwargs):
                result = fake_eval(argv, **kwargs)
                source.datasets[0].path.write_text("changed")
                return result
            with self.assertRaisesRegex(ValueError, "hash"):
                run(config, source, record, root/"run", executor=change_input)
            self.assertFalse((root/"run"/"success.json").exists())
            self.assertTrue((root/"run"/"failure.json").exists())

    def test_failed_retry_requires_fresh_subrun_and_resume_checks_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record, source, config = self.setup(root)
            def failure(argv, **kwargs):
                return subprocess.CompletedProcess(argv, 1, "", "failed")
            with self.assertRaises(ValueError):
                run(config, source, record, root/"failed", executor=failure)
            with self.assertRaisesRegex(ValueError, "nonempty"):
                run(config, source, record, root/"failed", executor=fake_eval)
            run(config, source, record, root/"fresh", executor=fake_eval)
            run(config, source, record, root/"fresh", resume=True, executor=failure)
            different = RunConfig("tiny", "quanpin", engine_tunes={"max_keys":96})
            with self.assertRaisesRegex(ValueError, "identity"):
                run(different, source, record, root/"fresh", resume=True, executor=fake_eval)
            (root/"fresh"/"report.json").write_text("changed")
            with self.assertRaisesRegex(ValueError, "hash"):
                run(config, source, record, root/"fresh", resume=True, executor=fake_eval)

    def test_argv_handles_spaces_without_shell(self):
        with tempfile.TemporaryDirectory(prefix="灵犀 输入 ") as tmp:
            root = Path(tmp)
            record, source, config = self.setup(root)
            def check(argv, **kwargs):
                self.assertIsInstance(argv, list)
                self.assertNotIn("shell", kwargs)
                self.assertEqual(argv[argv.index("--set")+1], str(source.datasets[0].path))
                return fake_eval(argv, **kwargs)
            run(config, source, record, root/"run output", executor=check)
            self.assertTrue((root/"run output"/"success.json").exists())

    def test_changed_binary_after_process_has_no_success_marker(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record, source, config = self.setup(root)
            def change_binary(argv, **kwargs):
                result = fake_eval(argv, **kwargs)
                Path(argv[0]).write_text("changed during eval")
                return result
            with self.assertRaisesRegex(ValueError, "hash"):
                run(config, source, record, root/"run", executor=change_binary)
            self.assertFalse((root/"run"/"success.json").exists())

    def test_learning_runs_have_independent_empty_directories(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record, source, config = self.setup(root, "learn")
            seen = []
            def check(argv, **kwargs):
                directory = Path(argv[argv.index("--learn")+1])
                self.assertFalse(directory.exists())
                seen.append(directory)
                return fake_eval(argv, **kwargs)
            run(config, source, record, root/"one", executor=check)
            run(config, source, record, root/"two", executor=check)
            self.assertNotEqual(*seen)


if __name__ == "__main__":
    unittest.main()
