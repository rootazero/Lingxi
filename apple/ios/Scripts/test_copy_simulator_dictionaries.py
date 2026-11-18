import importlib.util
import json
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("copy-simulator-dictionaries.py")
SPEC = importlib.util.spec_from_file_location("simulator_dictionaries", SCRIPT)
COPY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(COPY)


class ProvisioningTests(unittest.TestCase):
    def test_adopts_verified_old_format_destination_without_replacing_payloads(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            source, destination = root / "source", root / "destination"
            fixture = SCRIPT.parents[3] / "distribution/fixtures/synthetic-v1/release"
            manifest = json.loads((fixture / "manifest.json").read_text())
            release = manifest["release_id"]
            relative_manifest = Path("releases") / release / "manifest.json"
            for resource in manifest["resources"]:
                category = COPY.CATEGORIES.get(resource["kind"])
                path = source / (f"{category}/official" if category else "releases") / release / resource["filename"]
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes((fixture / resource["filename"]).read_bytes())
            shutil.copyfile(fixture / "manifest.json", source / relative_manifest)
            (source / "active.json").write_text(json.dumps({"active": release}))
            # The previous script published the payloads, manifest and active record only.
            shutil.copytree(source, destination, copy_function=shutil.copyfile)
            receipts_file = destination / "receipts.json"
            payloads = [path for path in destination.rglob("*") if path.is_file()]
            identities = {path: (path.stat().st_ino, path.stat().st_mtime_ns) for path in payloads}

            base = next(path for path in payloads if path.name == "base.lx")
            original = base.read_bytes()
            base.write_bytes(bytes([original[0] ^ 1]) + original[1:])
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                COPY.copy_installation(source, destination)
            self.assertFalse(receipts_file.exists())
            base.write_bytes(original)
            identities[base] = (base.stat().st_ino, base.stat().st_mtime_ns)

            with patch.object(COPY.os, "link", wraps=COPY.os.link) as link, \
                    patch.object(COPY.os, "replace", wraps=COPY.os.replace) as replace:
                self.assertEqual(COPY.copy_installation(source, destination), release)
                self.assertEqual([call.args[1] for call in link.call_args_list], [receipts_file])
                replace.assert_not_called()
            self.assertEqual({path: (path.stat().st_ino, path.stat().st_mtime_ns) for path in payloads}, identities)
            self.assertEqual(COPY.copy_installation(source, destination), release)
            receipts = json.loads(receipts_file.read_text())
            receipts[f"{release}/official-base"]["sha256"] = "invalid"
            receipts_file.write_text(json.dumps(receipts))
            with patch.object(COPY.os, "replace", wraps=COPY.os.replace) as replace:
                with self.assertRaisesRegex(ValueError, "Active destination receipt mismatch"):
                    COPY.copy_installation(source, destination)
                replace.assert_not_called()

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
