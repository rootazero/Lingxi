"""Packaging boundaries: App builds do not need or contain dictionary artifacts."""
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
LEXICAL_FILES = ("base.lx", "domain.lx", "seed.lx", "lingxi_dictionary.lx",
                 "english-words.tsv", "emoji-annotations.tsv", "emoji-search.tsv", "levels-en.tsv",
                 "aux-strokes.tsv", "aux-strokes-metadata.json", "aux-strokes-manifest.json",
                 "wanxiang.tsv", "wanxiang-metadata.json", "moqi.tsv", "moqi-metadata.json", "table.tsv",
                 "dictionary-manifest.json", "NOTICE-base.txt", "NOTICE-wanxiang.txt", "NOTICE-moqi.txt",
                 "NOTICE-auxiliary.txt")


def windows_forbidden_names(script: Path) -> list[str]:
    """Names the Windows package script rejects by exact match, read without PowerShell."""
    name_list = re.search(r"\$_\.Name -in @\(([^)]*)\)", script.read_text(encoding="utf-8"))
    if name_list is None:
        raise AssertionError(f"forbidden name list not found: {script}")
    return re.findall(r"'([^']+)'", name_list.group(1))


class PackagingTests(unittest.TestCase):
    def test_windows_package_script_forbids_auxiliary_sidecar_names(self):
        names = windows_forbidden_names(ROOT / "nsh/desktop/scripts/validate-package-resources.ps1")
        expected = {"aux-strokes-manifest.json", "aux-strokes-metadata.json", "wanxiang-metadata.json",
                    "moqi-metadata.json", "NOTICE-wanxiang.txt", "NOTICE-moqi.txt", "NOTICE-auxiliary.txt"}
        self.assertEqual(expected - set(names), set())

    def test_ios_preparation_removes_legacy_bundle_data_without_canonical_outputs(self):
        with tempfile.TemporaryDirectory() as temporary:
            repo = Path(temporary)
            scripts = repo / "apple/ios/Scripts"
            scripts.mkdir(parents=True)
            for name in ("prepare-ios-resources.sh", "ios_dictionary_resources.py"):
                shutil.copy2(ROOT / "apple/ios/Scripts" / name, scripts / name)
            dictionaries = repo / "apple/ios/LingxiKeyboard/Dictionaries"
            dictionaries.mkdir(parents=True)
            for name in LEXICAL_FILES:
                (dictionaries / name).write_text("old generated resource\n")
            (dictionaries / ".gitkeep").touch()
            result = subprocess.run(["bash", str(scripts / "prepare-ios-resources.sh")], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(sorted(path.name for path in dictionaries.iterdir()), [".gitkeep"])
            self.assertFalse((repo / "core/data/out").exists())

    def test_obsolete_ios_bundle_flags_are_rejected(self):
        for flag in ("--full-dictionaries", "--dictionary"):
            result = subprocess.run(["bash", str(ROOT / "apple/ios/Scripts/prepare-ios-resources.sh"), flag, "/missing"], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("independent", result.stderr.lower())

    @unittest.skipUnless(shutil.which("swift"), "SwiftPM unavailable on this runner")
    def test_keyboard_package_depends_on_storage_without_download_service(self):
        result = subprocess.run(["swift", "package", "dump-package"], cwd=ROOT / "apple/ios", capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        package = json.loads(result.stdout)
        for target in package["targets"]:
            if target["name"] not in ("LingxiIOSShared", "LingxiIOSRustBridge"):
                continue
            products = [dependency["product"][0] for dependency in target["dependencies"] if "product" in dependency]
            self.assertIn("LingxiDictionaryStorage", products)
            self.assertNotIn("LingxiDictionaryDistribution", products)

    @unittest.skipUnless(shutil.which("pwsh"), "PowerShell unavailable on this runner")
    def test_windows_package_accepts_no_dictionary_and_rejects_stale_lexical_files(self):
        script = ROOT / "nsh/desktop/scripts/validate-package-resources.ps1"
        with tempfile.TemporaryDirectory() as temporary:
            package = Path(temporary)
            resources = package / "nsh/assets/resources/dictionaries"
            resources.mkdir(parents=True)

            def validate():
                return subprocess.run(["pwsh", "-NoProfile", "-File", str(script),
                                       "-PackageDirectory", str(package)], capture_output=True, text=True,
                                      encoding="utf-8", errors="replace")

            result = validate()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            forbidden_names = ["base.lx", "custom.tsv", *windows_forbidden_names(script)]
            for name in forbidden_names:
                with self.subTest(name=name):
                    path = resources / name
                    path.write_text("stale generated lexical data\n")
                    result = validate()
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("forbidden", result.stderr.lower())
                    path.unlink()

    @unittest.skipUnless(shutil.which("pwsh"), "PowerShell unavailable on this runner")
    def test_windows_staging_removes_legacy_data_without_canonical_outputs(self):
        with tempfile.TemporaryDirectory() as temporary:
            repo = Path(temporary)
            scripts = repo / "nsh/desktop/scripts"
            scripts.mkdir(parents=True)
            script = scripts / "stage-resources.ps1"
            shutil.copy2(ROOT / "nsh/desktop/scripts/stage-resources.ps1", script)
            dictionaries = repo / "nsh/desktop/resources/dictionaries"
            dictionaries.mkdir(parents=True)
            for name in LEXICAL_FILES:
                (dictionaries / name).write_text("old generated resource\n")
            (dictionaries / "manifest.json").write_text("{}")
            result = subprocess.run(["pwsh", "-NoProfile", "-File", str(script)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse(any(path.is_file() for path in dictionaries.rglob("*") if path.name != ".gitkeep"))
            self.assertFalse((repo / "core/data/out").exists())


if __name__ == "__main__":
    unittest.main()
