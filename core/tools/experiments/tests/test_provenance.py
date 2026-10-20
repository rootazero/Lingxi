from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from experiments.provenance import build, verify_build, load_build, source_identity
from tests.common import repository, fake_build, git


class ProvenanceTests(unittest.TestCase):
    def test_core_workspace_checks_whole_monorepo_without_cargo(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = repository(Path(tmp))
            core = repo/"core"
            core.mkdir()
            (core/"README.md").write_text("fixture workspace\n")
            git(repo, "add", ".")
            git(repo, "commit", "-qm", "move workspace")
            identity = source_identity(core)
            self.assertEqual(identity["source_commit"], git(repo, "rev-parse", "HEAD"))
            (repo/"source.rs").write_text("root changed")
            with self.assertRaisesRegex(ValueError, "dirty"):
                source_identity(core)
            git(repo, "checkout", "--", "source.rs")
            (repo/"outside-core.txt").write_text("untracked root input")
            with self.assertRaisesRegex(ValueError, "dirty"):
                source_identity(core)

    def test_dirty_or_changed_source_cannot_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = repository(root)
            (repo/"source.rs").write_text("changed")
            with self.assertRaisesRegex(ValueError, "dirty"):
                build(repo, root/"dirty", executor=fake_build)
            git(repo, "checkout", "--", "source.rs")
            (repo/"untracked.rs").write_text("source")
            with self.assertRaisesRegex(ValueError, "dirty"):
                build(repo, root/"untracked", executor=fake_build)
            (repo/"untracked.rs").unlink()
            def changed(argv, **kwargs):
                result = fake_build(argv, **kwargs)
                (repo/"source.rs").write_text("changed during build")
                return result
            with self.assertRaisesRegex(ValueError, "dirty|changed"):
                build(repo, root/"changed", executor=changed)
            self.assertFalse((root/"changed"/"build.json").exists())

    def test_stale_or_modified_binary_cannot_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = repository(root)
            record = build(repo, root/"build", executor=fake_build)
            verify_build(record, repo)
            load_build(root/"build"/"build.json", repo)
            (root/"build"/"target"/"release"/"lingxi").write_text("modified")
            with self.assertRaisesRegex(ValueError, "hash"):
                verify_build(record, repo)
            second = build(repo, root/"second", executor=fake_build)
            git(repo, "commit", "--allow-empty", "-qm", "new source commit")
            with self.assertRaisesRegex(ValueError, "commit|source"):
                verify_build(second, repo)

    def test_offline_build_failure_and_nonempty_directory_have_no_record(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = repository(root)
            def failure(argv, **kwargs):
                self.assertIn("--offline", argv)
                self.assertIn("--locked", argv)
                return subprocess.CompletedProcess(argv, 101, "", "offline dependency missing")
            with self.assertRaisesRegex(ValueError, "101"):
                build(repo, root/"failed", executor=failure)
            self.assertFalse((root/"failed"/"build.json").exists())
            with self.assertRaisesRegex(ValueError, "nonempty"):
                build(repo, root/"failed", executor=fake_build)
            arbitrary = root/"hand-written.json"
            arbitrary.write_text('{"schema_version":1}')
            with self.assertRaises(ValueError):
                load_build(arbitrary, repo)


if __name__ == "__main__":
    unittest.main()
