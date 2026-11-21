"""Manual installed-release copying; synthetic bytes test copying, not native formats."""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "Scripts/copy-simulator-dictionaries.py"


class SimulatorDictionaryCopyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.assertTrue(SCRIPT.is_file(), "manual simulator dictionary copy tool is missing")
        spec = importlib.util.spec_from_file_location("simulator_dictionary_copy", SCRIPT)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)
        self.temporary = tempfile.TemporaryDirectory(prefix="simulator dictionaries ")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.source = self.root / "source/dict"
        self.target = self.root / "target/dict"
        self.release_id = "2026.11.17.1"
        resources = []
        for kind, filename, category in [
            ("base", "base.lx", "base/official"),
            ("extension", "domain.lx", "extensions/official"),
            ("english", "words.tsv", "base/official"),
            ("emoji", "emoji.tsv", "base/official"),
            ("auxiliary", "aux.tsv", "auxiliary/official"),
            ("license", "NOTICE.txt", "releases"),
        ]:
            path = self.source / category / self.release_id / filename
            path.parent.mkdir(parents=True, exist_ok=True)
            data = f"fixture {kind}\n".encode()
            path.write_bytes(data)
            resources.append({"id": kind, "kind": kind, "filename": filename,
                              "byte_length": len(data), "sha256": hashlib.sha256(data).hexdigest()})
        self.manifest = {"schema_version": 1, "release_id": self.release_id,
                         "capabilities": {"lx": 1, "english": 1, "emoji": 1},
                         "default_resource_ids": ["base", "extension", "english", "emoji"],
                         "resources": resources}
        self.manifest_path = self.source / "releases" / self.release_id / "manifest.json"
        self.manifest_path.write_text(json.dumps(self.manifest))
        (self.source / "active.json").write_text(json.dumps({"active": self.release_id, "blocked": []}))

    def test_copy_restores_complete_release_and_preserves_unrelated_state(self) -> None:
        self.target.mkdir(parents=True)
        (self.target / "update-state.json").write_text("destination update policy")
        (self.source / "update-state.json").write_text("source update policy")
        (self.source.parent / "config.json").write_text("source private configuration")
        self.module.copy_installation(self.source, self.target)
        self.assertEqual(json.loads((self.target / "active.json").read_text())["active"], self.release_id)
        for resource in self.manifest["resources"]:
            source = next(p for p in self.source.rglob(resource["filename"]))
            self.assertEqual((self.target / source.relative_to(self.source)).read_bytes(), source.read_bytes())
        self.assertEqual((self.target / "update-state.json").read_text(), "destination update policy")
        self.assertFalse((self.target.parent / "config.json").exists())
        self.module.copy_installation(self.source, self.target)
        self.assertEqual(json.loads((self.target / "active.json").read_text())["active"], self.release_id)

    def test_corrupt_source_does_not_publish_or_change_destination(self) -> None:
        source = self.source / "base/official" / self.release_id / "base.lx"
        content_length = source.stat().st_size
        for content in [b"truncated", b"x" * content_length]:
            with self.subTest(content=content):
                source.write_bytes(content)
                with self.assertRaisesRegex(ValueError, "mismatch"):
                    self.module.copy_installation(self.source, self.target)
                self.assertFalse(self.target.exists())

    def test_missing_source_resource_does_not_publish(self) -> None:
        (self.source / "extensions/official" / self.release_id / "domain.lx").unlink()
        with self.assertRaises((ValueError, FileNotFoundError)):
            self.module.copy_installation(self.source, self.target)
        self.assertFalse(self.target.exists())

    def test_different_active_destination_is_preserved(self) -> None:
        self.target.mkdir(parents=True)
        active = self.target / "active.json"
        active.write_text(json.dumps({"active": "2026.11.01.1", "blocked": []}))
        before = active.read_bytes()
        with self.assertRaisesRegex(ValueError, "different active"):
            self.module.copy_installation(self.source, self.target)
        self.assertEqual(active.read_bytes(), before)

    def test_manifest_identity_must_match_active_record(self) -> None:
        self.manifest["release_id"] = "2026.11.01.1"
        self.manifest_path.write_text(json.dumps(self.manifest))
        with self.assertRaisesRegex(ValueError, "identity"):
            self.module.copy_installation(self.source, self.target)
        self.assertFalse(self.target.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
