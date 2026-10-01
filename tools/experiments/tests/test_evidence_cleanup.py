"""隔离前核对身份，恢复时不覆盖新内容。"""
import importlib
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


class EvidenceCleanupTest(unittest.TestCase):
    def api(self):
        name = "lingxi_experiments.evidence_cleanup"
        self.assertIsNotNone(importlib.util.find_spec(name), "cleanup module missing")
        return importlib.import_module(name)

    def fixture(self, root):
        source = root / "data/old.bin"
        source.parent.mkdir()
        source.write_bytes(b"historical")
        saved = root / "data/archive/old.bin"
        saved.parent.mkdir()
        saved.write_bytes(source.read_bytes())
        return source, saved

    def authorized(self, root, source, saved):
        value = self.api().inventory_candidates(root, [source], set())
        item = value["items"][0]
        item.update(action="quarantine", purpose="archived historical duplicate",
                    rebuild="versioned build/run entry", preserved_copy=str(saved.relative_to(root)))
        return value

    def test_protected_reference_and_unknown_source_keep(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            source, saved = self.fixture(root)
            value = api.inventory_candidates(root, [source, saved], {source})
            self.assertTrue(all(i["action"] == "keep" for i in value["items"]))
            item = next(i for i in value["items"] if i["path"] == "data/old.bin")
            self.assertTrue(item["protected"])
            item["action"] = "quarantine"
            with self.assertRaises(ValueError):
                api.quarantine_candidates(value, root, root / "data/quarantine")
            self.assertTrue(source.exists())

    def test_hardlink_or_changed_identity_aborts(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            source, saved = self.fixture(root)
            value = self.authorized(root, source, saved)
            source.write_bytes(b"changed")
            with self.assertRaises(ValueError):
                api.quarantine_candidates(value, root, root / "data/quarantine")
            source.write_bytes(b"historical")
            os.link(source, root / "data/alias")
            with self.assertRaises(ValueError):
                api.quarantine_candidates(value, root, root / "data/quarantine")
            self.assertTrue(source.exists())

    def test_restore_preserves_new_file(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            source, saved = self.fixture(root)
            result = api.quarantine_candidates(self.authorized(root, source, saved),
                                                root, root / "data/quarantine")
            self.assertFalse(source.exists())
            self.assertEqual(result["quarantined_bytes"], len(b"historical"))
            self.assertEqual(result["freed_bytes"], 0)
            source.write_bytes(b"new")
            with self.assertRaises(ValueError):
                api.restore_candidates(result, root)
            self.assertEqual(source.read_bytes(), b"new")
            source.unlink()
            api.restore_candidates(result, root)
            self.assertEqual(source.read_bytes(), b"historical")

    def test_missing_copy_or_rebuild_entry_cannot_move(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            source, saved = self.fixture(root)
            value = self.authorized(root, source, saved)
            saved.unlink()
            with self.assertRaises(ValueError):
                api.quarantine_candidates(value, root, root / "data/quarantine")
            self.assertTrue(source.exists())

    def test_symlink_and_path_escape_are_rejected(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve() / "repo"
            root.mkdir()
            outside = Path(tmp) / "outside"
            outside.write_bytes(b"outside")
            with self.assertRaises(ValueError):
                api.inventory_candidates(root, [outside], set())
            link = root / "linked"
            link.symlink_to(outside)
            with self.assertRaises(ValueError):
                api.inventory_candidates(root, [link], set())

    def test_inventory_decisions_require_matching_copy_and_keep_protection(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            source, saved = self.fixture(root)
            decisions = {"data/old.bin": {
                "purpose": "archived duplicate", "rebuild": "versioned run",
                "preserved_copy": "data/archive/old.bin"}}
            value = api.inventory_candidates(root, [source], set())
            api.classify_candidates(value, root, decisions)
            self.assertEqual(value["items"][0]["action"], "quarantine")
            protected = api.inventory_candidates(root, [source], {source})
            api.classify_candidates(protected, root, decisions)
            self.assertEqual(protected["items"][0]["action"], "keep")

    def test_restore_rejects_new_file_created_between_moves(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            source, saved = self.fixture(root)
            second = root / "data/second.bin"
            second.write_bytes(b"historical")
            value = self.authorized(root, source, saved)
            other = self.authorized(root, second, saved)
            value["items"].extend(other["items"])
            log = api.quarantine_candidates(value, root, root / "data/quarantine")
            name = "_rename_noreplace" if hasattr(api, "_rename_noreplace") else "rename"
            owner = api if hasattr(api, "_rename_noreplace") else api.os
            original = getattr(owner, name)
            called = []
            def interleaved(first, target):
                result = original(first, target)
                called.append(target)
                if len(called) == 1:
                    second.write_bytes(b"new user data")
                return result
            with patch.object(owner, name, side_effect=interleaved):
                with self.assertRaises((OSError, ValueError)):
                    api.restore_candidates(log, root)
            self.assertEqual(second.read_bytes(), b"new user data")
            self.assertEqual((root / log["moves"][1]["target"]).read_bytes(), b"historical")
