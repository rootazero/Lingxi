"""Release gates: incomplete/licence-less/corrupt output must never promote."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

try:
    from . import dev_local_channel, release
except ImportError:
    import dev_local_channel
    import release


class DevelopmentReleaseTests(unittest.TestCase):
    def test_dev_release_includes_levels_with_source_notice(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            repo = root / "repo"
            data = repo / "core" / "data"
            out = data / "out"
            out.mkdir(parents=True)
            for filename in ("base.lx", "domain.lx", "english-words.tsv", "emoji-annotations.tsv"):
                (out / filename).write_bytes(b"Synthetic test data\n")
            levels = data / "levels"
            levels.mkdir()
            sources = {
                "official-levels": ("levels", "levels-en.tsv", b"apple\tA1\n"),
                "levels-notice": ("license", "NOTICE-levels-en.txt", b"CEFR-J and Octanove test notice\n"),
            }
            for _, filename, contents in sources.values():
                (levels / filename).write_bytes(contents)

            release_id = "2026.11.24.1"
            with patch.object(dev_local_channel, "repository_revision", return_value="a" * 40):
                manifest = dev_local_channel.make_release(repo, root, release_id, "http://127.0.0.1:1234")
            resources = {resource["id"]: resource for resource in manifest["resources"]}
            self.assertIn("official-levels", manifest["default_resource_ids"])
            self.assertEqual(resources["official-levels"]["dependencies"], ["levels-notice"])
            self.assertIn("NOTICE-levels-en.txt", resources["official-levels"]["license"])
            self.assertEqual(manifest["capabilities"], {"lx": 1, "english": 1, "emoji": 1})
            for resource_id, (kind, filename, contents) in sources.items():
                with self.subTest(resource_id=resource_id):
                    resource = resources[resource_id]
                    self.assertEqual(resource["kind"], kind)
                    self.assertEqual(resource["filename"], filename)
                    self.assertEqual(resource["byte_length"], len(contents))
                    self.assertEqual(resource["sha256"], hashlib.sha256(contents).hexdigest())
                    self.assertEqual((root / "releases" / release_id / filename).read_bytes(), contents)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = self.root / "source"
        self.source.mkdir()
        entries = [
            ("official-base", "base", "base.lx", ["english", "emoji", "notice"]),
            ("official-domain", "extension", "domain.lx", ["notice"]),
            ("official-domain-extra", "extension", "domain-extra.lx", ["notice"]),
            ("english", "english", "english-words.tsv", ["notice"]),
            ("emoji", "emoji", "emoji-annotations.tsv", ["notice"]),
            ("emoji-search", "emoji_search", "emoji-search.tsv", ["notice"]),
            ("levels", "levels", "levels-en.tsv", ["notice"]),
            ("builtin-strokes", "auxiliary", "aux-strokes.tsv", ["notice"]),
            ("metadata", "metadata", "metadata.json", ["notice"]),
            ("notice", "license", "NOTICE.txt", []),
        ]
        for _, _, filename, _ in entries:
            (self.source / filename).write_text("Synthetic licensed test data\n")
        self.recipe = {
            "tool_revision": "a" * 40,
            "source_revision": "b" * 40,
            "capabilities": {"lx": 1, "english": 1, "emoji": 1, "auxiliary": 1},
            "default_resource_ids": ["official-base", "official-domain", "official-domain-extra", "builtin-strokes"],
            "resources": [dict(id=i, kind=k, filename=f, format_version=1,
                               dependencies=d, license="test-only") for i, k, f, d in entries],
        }
        self.save_recipe()
        self.output = self.root / "release"

    def testWubiChannelPreservesLegacySeries(self):
        legacy = self.build()
        channel = {"schema_version": 1, "releases": []}
        url = "https://example.com/manifest.json"
        release.verify_release(self.output, series="legacy")
        with self.assertRaisesRegex(ValueError, "wubi86-v1"):
            release.verify_release(self.output, series="wubi86-v1")
        with self.assertRaisesRegex(ValueError, "wubi86-v1"):
            release.promote_channel(channel, self.output, "wubi86-v1", url)
        channel = release.promote_channel(channel, self.output, "legacy", url)
        wubi = dict(legacy["resources"][0], id="official-wubi86", kind="wubi86", filename="wubi86.lx")
        manifest = dict(legacy, resources=[*legacy["resources"], wubi])
        with self.assertRaises(ValueError):
            release.validate_manifest(manifest)
        manifest["capabilities"] = dict(legacy["capabilities"], wubi86=1)
        with self.assertRaises(ValueError):
            release.validate_manifest(dict(manifest, resources=[*manifest["resources"], dict(wubi, id="duplicate", filename="duplicate.lx")]))
        with self.assertRaises(ValueError):
            release.validate_manifest(dict(manifest, resources=[*legacy["resources"], dict(wubi, filename="../wubi86.lx")]))
        (self.output / "wubi86.lx").write_bytes((self.output / "base.lx").read_bytes())
        release.write_json(self.output / "manifest.json", manifest)
        release.verify_release(self.output, series="wubi86-v1")
        with self.assertRaisesRegex(ValueError, "wubi86-v1"):
            release.verify_release(self.output, series="legacy")
        with self.assertRaisesRegex(ValueError, "wubi86-v1"):
            release.promote_channel(channel, self.output, "legacy", url)
        promoted = release.promote_channel(channel, self.output, "wubi86-v1", url)
        self.assertEqual(promoted["releases"][:-1], channel["releases"])
        self.assertEqual([r for r in promoted["releases"] if r["capabilities"] == legacy["capabilities"]], channel["releases"])

    def test_workflow_verifier_accepts_legacy_release_without_recipe_tools(self):
        self.build()
        script = Path(__file__).parent / "repository/verify_release_series.py"
        verifier = self.root / script.name
        verifier.write_bytes(script.read_bytes())
        command = [sys.executable, str(verifier), str(self.output / "manifest.json"), "--series"]
        subprocess.run(command + ["lx1"], cwd=self.root, check=True, capture_output=True, text=True)
        mismatch = subprocess.run(command + ["wubi86-v1"], cwd=self.root, capture_output=True, text=True)
        self.assertNotEqual(mismatch.returncode, 0)
        self.assertIn("wubi86-v1", mismatch.stderr)

        manifest_path = self.output / "manifest.json"
        manifest = json.loads(manifest_path.read_text())
        for invalid in (0, 2, True, 1.0, "1", None):
            with self.subTest(capability=repr(invalid)):
                manifest["capabilities"]["wubi86"] = invalid
                release.write_json(manifest_path, manifest)
                for series in ("lx1", "wubi86-v1"):
                    result = subprocess.run(command + [series], cwd=self.root, capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("wubi86", result.stderr)

    def test_golden_lexical_companions_share_the_release_contract(self):
        manifest = release.verify_release(Path(__file__).parent / "fixtures/synthetic-v2/release")
        self.assertEqual(manifest["capabilities"]["lexical_tables"], 1)
        self.assertTrue({"emoji_search", "levels"} <= {resource["kind"] for resource in manifest["resources"]})

    def save_recipe(self):
        (self.source / "recipe.json").write_text(json.dumps(self.recipe))

    def build(self):
        return release.build_release(self.source, self.output, "2026.11.13.1",
                                     "https://example.org/releases/download/2026.11.13.1")

    def test_safe_bin_names_preserve_official_lx_payloads(self):
        lx = (Path(__file__).resolve().parents[1] / "apple/macos/Tests/Fixtures/candidate-reload.lx").read_bytes()
        names = {"official-base": "base.bin", "official-domain": "extension.bin"}
        for resource in self.recipe["resources"]:
            if resource["id"] in names:
                resource["filename"] = names[resource["id"]]
                (self.source / resource["filename"]).write_bytes(lx)
        self.save_recipe()
        self.build()
        manifest = release.verify_release(self.output)
        self.assertEqual({r["id"]: r["filename"] for r in manifest["resources"] if r["id"] in names}, names)
        for filename in names.values():
            self.assertEqual((self.output / filename).read_bytes(), lx)

    def test_build_release_includes_runtime_dependencies(self):
        manifest = self.build()
        release.verify_release(self.output)
        self.assertEqual({x["filename"] for x in manifest["resources"]},
                         {"base.lx", "domain.lx", "domain-extra.lx", "english-words.tsv",
                          "emoji-annotations.tsv", "emoji-search.tsv", "levels-en.tsv",
                          "aux-strokes.tsv", "metadata.json", "NOTICE.txt"})
        for resource in manifest["resources"]:
            payload = (self.output / resource["filename"]).read_bytes()
            self.assertEqual(resource["byte_length"], len(payload), resource["id"])
            self.assertEqual(resource["sha256"], hashlib.sha256(payload).hexdigest(), resource["id"])
        self.assertEqual({r["kind"] for r in manifest["resources"]},
                         {"base", "extension", "english", "emoji", "emoji_search", "levels",
                          "auxiliary", "metadata", "license"})
        self.assertEqual(sum(r["kind"] == "extension" for r in manifest["resources"]), 2)
        aux_resource = next(r for r in manifest["resources"] if r["kind"] == "auxiliary")
        self.assertTrue((self.output / aux_resource["filename"]).is_file())
        self.assertEqual(manifest["tool_revision"], "a" * 40)

    def test_non_license_resource_requires_direct_license_dependency(self):
        self.recipe["resources"][0]["dependencies"] = ["official-domain"]
        # The extension itself still directly depends on the license. The base does not.
        self.save_recipe()
        with self.assertRaisesRegex(ValueError, "license dependency"):
            self.build()
        self.assertFalse(self.output.exists())

    def test_corruption_is_rejected(self):
        self.build()
        (self.output / "emoji-annotations.tsv").write_text("broken")
        with self.assertRaisesRegex(ValueError, "mismatch"):
            release.verify_release(self.output)

    def test_publication_lexicon_limit_excludes_sidecars(self):
        extension = self.recipe["resources"][1]

        def add(index):
            name = f"domain-{index}.lx"
            self.recipe["resources"].append({**extension, "id": f"domain-{index}", "filename": name})
            (self.source / name).write_bytes(b"extension")

        for index in range(253):  # one base and two extensions already present
            add(index)
        self.save_recipe()
        self.build()
        self.assertTrue(self.output.is_dir())
        add(253)
        self.save_recipe()
        self.output = self.root / "overflow"
        with self.assertRaisesRegex(ValueError, "256 lexicon"):
            self.build()
        self.assertFalse(self.output.exists())

    def test_oversize_release_is_not_published(self):
        self.recipe["resources"][0]["license"] = "x" * (256 * 1024)
        self.save_recipe()
        with self.assertRaisesRegex(ValueError, "manifest too large"):
            self.build()
        self.assertFalse(self.output.exists())

    def test_promotion_checks_exact_serialized_size(self):
        self.build()
        path = self.output / "manifest.json"
        exact = path.read_bytes().ljust(256 * 1024, b" ")
        path.write_bytes(exact)
        args = ({"schema_version": 1, "releases": []}, self.output, "lx1", "https://example.org/manifest.json")
        self.assertEqual(release.promote_channel(*args)["releases"][0]["manifest_sha256"], hashlib.sha256(exact).hexdigest())
        path.write_bytes(exact + b" ")
        with self.assertRaisesRegex(ValueError, "manifest too large"):
            release.promote_channel(*args)

    def test_missing_license_is_rejected(self):
        del self.recipe["resources"][0]["license"]
        self.save_recipe()
        with self.assertRaisesRegex(ValueError, "license"):
            self.build()
        self.assertFalse(self.output.exists())

    def test_published_output_is_not_overwritten(self):
        self.build()
        original = (self.output / "manifest.json").read_bytes()
        with self.assertRaises(FileExistsError):
            self.build()
        self.assertEqual((self.output / "manifest.json").read_bytes(), original)

    def test_channel_preserves_other_compatibility_series(self):
        self.build()
        old = {"schema_version": 1, "releases": [dict(series="legacy", release_id="2025.01.01.1")],
               "withdrawn_release_ids": ["2026.11.12.1"]}
        channel = release.promote_channel(old, self.output, "current",
                                          "https://example.org/releases/download/2026.11.13.1/manifest.json")
        self.assertEqual(channel["releases"][0], old["releases"][0])
        self.assertEqual(channel["withdrawn_release_ids"], ["2026.11.12.1"])
        self.assertEqual(channel["releases"][1]["release_id"], "2026.11.13.1")
        self.assertEqual(channel["releases"][1]["manifest_sha256"],
                         hashlib.sha256((self.output / "manifest.json").read_bytes()).hexdigest())

    def test_paths_cannot_escape_release(self):
        for path in ["../outside", "/absolute", "nested/name", "..", "bad\\\\name"]:
            with self.subTest(path=path):
                self.recipe["resources"][0]["filename"] = path
                self.save_recipe()
                with self.assertRaises(ValueError):
                    self.build()
        self.assertFalse(self.output.exists())

    def test_resource_filename_manifest_json_is_reserved(self):
        self.recipe["resources"][0]["filename"] = "manifest.json"
        self.save_recipe()
        with self.assertRaises(ValueError):
            self.build()
        self.assertFalse(self.output.exists())

    def test_missing_dependency_does_not_publish(self):
        self.recipe["resources"][0]["dependencies"] = ["missing"]
        self.save_recipe()
        with self.assertRaisesRegex(ValueError, "dependency"):
            self.build()
        self.assertFalse(self.output.exists())

    def test_http_and_unpinned_revision_are_rejected(self):
        self.recipe["tool_revision"] = "main"
        self.save_recipe()
        with self.assertRaisesRegex(ValueError, "revision"):
            self.build()

    def test_withdrawn_release_cannot_be_promoted(self):
        self.build()
        with self.assertRaisesRegex(ValueError, "withdrawn"):
            release.promote_channel({"schema_version": 1, "releases": [],
                                     "withdrawn_release_ids": ["2026.11.13.1"]}, self.output,
                                    "current", "https://example.org/manifest.json")


if __name__ == "__main__":
    unittest.main()
