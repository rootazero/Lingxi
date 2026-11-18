import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("copy-simulator-dictionaries.py")
SPEC = importlib.util.spec_from_file_location("simulator_dictionaries", SCRIPT)
COPY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(COPY)


class ProvisioningTests(unittest.TestCase):
    def test_repeat_does_not_publish_any_files(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            source, destination = root / "source", root / "destination"
            fixture = SCRIPT.parents[3] / "distribution/fixtures/synthetic-v1/release"
            manifest = json.loads((fixture / "manifest.json").read_text())
            release = manifest["release_id"]
            for resource in manifest["resources"]:
                category = COPY.CATEGORIES.get(resource["kind"])
                path = source / (f"{category}/official" if category else "releases") / release / resource["filename"]
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes((fixture / resource["filename"]).read_bytes())
            (source / "releases" / release / "manifest.json").write_text(json.dumps(manifest))
            (source / "active.json").write_text(json.dumps({"active": release}))
            real_replace = COPY.os.replace

            def interrupt_before_receipts(staged, target):
                if target == destination / "receipts.json":
                    raise InterruptedError("receipt publication interrupted")
                real_replace(staged, target)

            with patch.object(COPY.os, "replace", side_effect=interrupt_before_receipts):
                with self.assertRaises(InterruptedError):
                    COPY.copy_installation(source, destination)
            self.assertFalse((destination / "active.json").exists())
            self.assertEqual(COPY.copy_installation(source, destination), release)
            with patch.object(COPY.os, "replace", side_effect=InterruptedError("publication interrupted")) as replace:
                self.assertEqual(COPY.copy_installation(source, destination), release)
                replace.assert_not_called()
            receipts = json.loads((destination / "receipts.json").read_text())
            self.assertEqual(json.loads((destination / "active.json").read_text())["active"], release)
            for receipt in receipts.values():
                identity = receipt["file_identity"]
                self.assertEqual((destination / receipt["relative_path"]).stat().st_mtime_ns,
                                 identity["modified_seconds"] * 1_000_000_000 + identity["modified_nanoseconds"])
