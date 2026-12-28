"""Release gates: incomplete/licence-less/corrupt output must never promote."""
from contextlib import redirect_stdout
from copy import deepcopy
import hashlib
import io
import json
from pathlib import Path
import re
import shutil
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


def auxiliary_metadata(resource_id, table, *, word_rule="first_last", redistribution="bundled_audited"):
    return {
        "schema_version": 1,
        "id": resource_id,
        "display_name": f"Synthetic {resource_id}",
        "format": "lingxi-aux-tsv-v1",
        "word_rule": word_rule,
        "table_sha256": hashlib.sha256(table).hexdigest(),
        "source_kind": "bundled",
        "source_name": "invented distribution fixture",
        "redistribution": redistribution,
        "license_evidence": "synthetic-fixture-only",
        "record_counts": {"read": 1, "usable": 1, "skipped": 0},
    }


class DevelopmentReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_dev_release_includes_levels_with_source_notice(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            repo = root / "repo"
            data = repo / "core" / "data"
            out = data / "out"
            out.mkdir(parents=True)
            for filename in ("base.lx", "domain.lx", "english-words.tsv", "emoji-annotations.tsv"):
                (out / filename).write_bytes(b"Synthetic test data\n")
            auxiliary = out / "auxiliary"
            auxiliary.mkdir()
            for resource_id, code in (("wanxiang", "qa"), ("moqi", "wb")):
                table = f"䷀\t{code}\n".encode("utf-8")
                (auxiliary / f"{resource_id}.tsv").write_bytes(table)
                (auxiliary / f"{resource_id}-metadata.json").write_text(
                    json.dumps(auxiliary_metadata(resource_id, table)), encoding="utf-8")
                (auxiliary / f"NOTICE-{resource_id}.txt").write_text(
                    f"Synthetic {resource_id} licence notice\n", encoding="utf-8")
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
            self.assertEqual(manifest["capabilities"], {"lx": 1, "english": 1, "emoji": 1, "auxiliary": 1})
            release.validate_publication(manifest, root / "releases" / release_id)
            for resource_id in ("builtin-strokes", "wanxiang", "moqi"):
                self.assertNotIn(resource_id, manifest["default_resource_ids"])
            for resource_id in ("wanxiang", "moqi"):
                resource = resources[resource_id]
                self.assertEqual(resource["kind"], "auxiliary")
                self.assertEqual(resource["dependencies"], [f"{resource_id}-metadata", f"{resource_id}-notice"])
                self.assertEqual(resources[f"{resource_id}-metadata"]["kind"], "metadata")
                self.assertEqual(resources[f"{resource_id}-notice"]["kind"], "license")
                self.assertIn(f"NOTICE-{resource_id}.txt", resource["license"])
            self.assertNotIn("builtin-strokes", resources)
            for resource_id, (kind, filename, contents) in sources.items():
                with self.subTest(resource_id=resource_id):
                    resource = resources[resource_id]
                    self.assertEqual(resource["kind"], kind)
                    self.assertEqual(resource["filename"], filename)
                    self.assertEqual(resource["byte_length"], len(contents))
                    self.assertEqual(resource["sha256"], hashlib.sha256(contents).hexdigest())
                    self.assertEqual((root / "releases" / release_id / filename).read_bytes(), contents)

    def test_dev_release_requires_generated_wanxiang_and_moqi(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            data = root / "repo/core/data"
            (data / "out").mkdir(parents=True)
            (data / "levels").mkdir()
            for filename in ("base.lx", "domain.lx", "english-words.tsv", "emoji-annotations.tsv"):
                (data / "out" / filename).write_bytes(b"Synthetic test data\n")
            for filename in ("levels-en.tsv", "NOTICE-levels-en.txt"):
                (data / "levels" / filename).write_bytes(b"Synthetic test data\n")
            with patch.object(dev_local_channel, "repository_revision", return_value="a" * 40):
                with self.assertRaisesRegex(FileNotFoundError, "make auxiliary-wanxiang"):
                    dev_local_channel.make_release(root / "repo", root, "2026.11.24.1", "http://127.0.0.1:1234")


    def make_stroke_repository(self, root):
        repo = root / "repo"
        data = repo / "core/data"
        out = data / "out"
        auxiliary = out / "auxiliary"
        auxiliary.mkdir(parents=True)
        for filename in ("base.lx", "domain.lx", "english-words.tsv", "emoji-annotations.tsv"):
            (out / filename).write_bytes(b"Synthetic test data\n")
        for resource_id, code in (("wanxiang", "qa"), ("moqi", "wb")):
            table = f"䷀\t{code}\n".encode("utf-8")
            (auxiliary / f"{resource_id}.tsv").write_bytes(table)
            (auxiliary / f"{resource_id}-metadata.json").write_text(
                json.dumps(auxiliary_metadata(resource_id, table)), encoding="utf-8")
            (auxiliary / f"NOTICE-{resource_id}.txt").write_text(
                f"Synthetic {resource_id} licence notice\n", encoding="utf-8")
        levels = data / "levels"
        levels.mkdir()
        (levels / "levels-en.tsv").write_bytes(b"apple\tA1\n")
        (levels / "NOTICE-levels-en.txt").write_bytes(b"Synthetic levels notice\n")
        return repo

    @staticmethod
    def stroke_payloads():
        table = "䷀\th\n".encode("utf-8")
        metadata = json.dumps(auxiliary_metadata("builtin-strokes", table, word_rule="stroke")).encode("utf-8")
        return {
            "aux-strokes.tsv": table,
            "aux-strokes-metadata.json": metadata,
            "NOTICE-auxiliary.txt": b"Synthetic auxiliary notice\n",
            "LICENSE-OFL-1.1.txt": b"Synthetic OFL test notice\n",
        }

    def test_dev_release_ignores_absent_pack_and_notice_only_leftovers(self):
        cases = ((), ("LICENSE-OFL-1.1.txt",), ("NOTICE-auxiliary.txt",),
                 ("LICENSE-OFL-1.1.txt", "NOTICE-auxiliary.txt"))
        payloads = self.stroke_payloads()
        for index, names in enumerate(cases):
            with self.subTest(names=names):
                root = self.root / f"absent-{index}"
                root.mkdir()
                repo = self.make_stroke_repository(root)
                for name in names:
                    (repo / "core/data/out" / name).write_bytes(payloads[name])
                with patch.object(dev_local_channel, "repository_revision", return_value="a" * 40), \
                        redirect_stdout(io.StringIO()) as stdout:
                    manifest = dev_local_channel.make_release(repo, root / "channel", "2026.11.24.1",
                                                               "http://127.0.0.1:1234")
                self.assertIn("Builtin strokes artifacts are absent", stdout.getvalue())
                self.assertIn("cd core && make auxiliary-pack", stdout.getvalue())
                self.assertNotIn("builtin-strokes", {resource["id"] for resource in manifest["resources"]})
                release.validate_publication(manifest, root / "channel/releases/2026.11.24.1")

    def test_dev_release_rejects_partial_stroke_table_or_metadata(self):
        payloads = self.stroke_payloads()
        for index, names in enumerate((("aux-strokes.tsv",), ("aux-strokes-metadata.json",),
                                       ("aux-strokes.tsv", "NOTICE-auxiliary.txt", "LICENSE-OFL-1.1.txt"))):
            with self.subTest(names=names):
                root = Path(self.temp.name) / f"partial-{index}"
                root.mkdir()
                repo = self.make_stroke_repository(root)
                for name in names:
                    (repo / "core/data/out" / name).write_bytes(payloads[name])
                with patch.object(dev_local_channel, "repository_revision", return_value="a" * 40):
                    with self.assertRaisesRegex(FileNotFoundError, "Incomplete builtin strokes"):
                        dev_local_channel.make_release(repo, root / "channel", "2026.11.24.1",
                                                       "http://127.0.0.1:1234")

    def test_dev_release_reads_complete_stroke_pack_from_make_output(self):
        root = Path(self.temp.name) / "complete"
        root.mkdir()
        repo = self.make_stroke_repository(root)
        for name, payload in self.stroke_payloads().items():
            (repo / "core/data/out" / name).write_bytes(payload)
        with patch.object(dev_local_channel, "repository_revision", return_value="a" * 40):
            manifest = dev_local_channel.make_release(repo, root / "channel", "2026.11.24.1",
                                                       "http://127.0.0.1:1234")
        resources = {resource["id"]: resource for resource in manifest["resources"]}
        self.assertIn("builtin-strokes", resources)
        self.assertEqual(resources["builtin-strokes"]["filename"], "aux-strokes.tsv")
        release.validate_publication(manifest, root / "channel/releases/2026.11.24.1")

    def test_makefile_and_channel_stroke_output_paths_stay_aligned(self):
        makefile = (Path(__file__).resolve().parents[1] / "core/Makefile").read_text(encoding="utf-8")
        data = re.search(r"(?m)^DATA\s*\?=\s*(\S+)\s*$", makefile)
        output = re.search(r"(?m)^OUT\s*:=\s*\$\(DATA\)/(\S+)\s*$", makefile)
        pack = re.search(r"(?ms)^auxiliary-pack:\n(.*?)(?=^\S|\Z)", makefile)
        self.assertIsNotNone(data)
        self.assertIsNotNone(output)
        self.assertIsNotNone(pack)
        self.assertEqual(data.group(1), "data")
        self.assertIn('--output "$(OUT)"', pack.group(1))
        expected = [f"{output.group(1)}/{name}" for name in self.stroke_payloads()]
        self.assertEqual([entry[2] for entry in dev_local_channel.STROKE_ENTRIES], expected)


class AuxiliaryPublicationGateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        fixture = Path(__file__).parent / "fixtures/synthetic-v3"
        self.source = self.root / "source"
        shutil.copytree(fixture / "release", self.source)
        shutil.copy2(fixture / "recipe.json", self.source / "recipe.json")
        self.original_recipe = json.loads((self.source / "recipe.json").read_text(encoding="utf-8"))

    def assert_rejected_by_build_and_promotion(self, label, resource_id, mutate):
        fixture = Path(__file__).parent / "fixtures/synthetic-v3"
        for entry_point in ("build", "promote"):
            with self.subTest(case=label, entry_point=entry_point):
                shutil.rmtree(self.source)
                shutil.copytree(fixture / "release", self.source)
                shutil.copy2(fixture / "recipe.json", self.source / "recipe.json")
                recipe = deepcopy(self.original_recipe)
                mutate(recipe)
                (self.source / "recipe.json").write_text(json.dumps(recipe), encoding="utf-8")
                output = self.root / f"{label}-{entry_point}"
                if entry_point == "build":
                    with self.assertRaisesRegex(ValueError, re.escape(resource_id)):
                        release.build_release(self.source, output, "2026.12.22.3",
                                              "https://example.org/releases/download/2026.12.22.3")
                else:
                    # Simulate an already-built release from before this publication gate existed.
                    with patch.object(release, "validate_publication"):
                        release.build_release(self.source, output, "2026.12.22.3",
                                              "https://example.org/releases/download/2026.12.22.3")
                    with self.assertRaisesRegex(ValueError, re.escape(resource_id)):
                        release.promote_channel(
                            {"schema_version": 1, "releases": []}, output, "lx1-tables",
                            "https://example.org/releases/download/2026.12.22.3/manifest.json")
                if entry_point == "build":
                    self.assertFalse(output.exists())

    @staticmethod
    def resource(recipe, resource_id):
        return next(resource for resource in recipe["resources"] if resource["id"] == resource_id)

    def test_relabelled_auxiliary_is_rejected_by_build_and_promotion(self):
        for kind in ("english", "extension", "levels", "license"):
            def mutate(recipe, kind=kind):
                self.resource(recipe, "wanxiang")["kind"] = kind
            self.assert_rejected_by_build_and_promotion(f"relabelled-{kind}", "wanxiang", mutate)

    def test_renamed_auxiliary_content_is_rejected_without_metadata(self):
        cases = (("english", "english-words.tsv"), ("extension", "extra.lx"))
        for kind, filename in cases:
            for cut in (None, 1, 2):
                label = f"renamed-{kind}-cut-{cut}"
                resource_id = f"relabelled-{kind}"

                def mutate(recipe, kind=kind, filename=filename, resource_id=resource_id, cut=cut):
                    resource = self.resource(recipe, "wanxiang")
                    resource.update(id=resource_id, kind=kind, filename=filename,
                                    dependencies=["wanxiang-notice"])
                    removed_ids = {"wanxiang-metadata"}
                    if kind == "english":
                        removed_ids.add("english")
                        self.resource(recipe, "official-base")["dependencies"].remove("english")
                    recipe["resources"] = [item for item in recipe["resources"]
                                           if item["id"] not in removed_ids]
                    table = (self.source / "wanxiang.tsv").read_bytes()
                    if cut is not None:
                        rows = "一\tabc\n".encode("utf-8") * 8000
                        comment = b"#" + b"x" * (1533 - cut) + b"\n\n"
                        table = rows + comment + "二\tzz\n".encode("utf-8")
                        self.assertEqual(len(rows + comment), 64 * 1024 - cut)
                    (self.source / filename).write_bytes(table)

                self.assert_rejected_by_build_and_promotion(label, resource_id, mutate)

    def test_auxiliary_content_with_bom_or_trailing_whitespace_is_rejected(self):
        table = (self.source / "wanxiang.tsv").read_bytes()
        bom = b"\xef\xbb\xbf"
        variants = {
            "bom": bom + table,
            "bom-comment": bom + b"# synthetic comment\n" + table,
            "trailing-space": table.replace(b"\n", b" \n"),
            "trailing-tab": table.replace(b"\n", b"\t\n"),
        }
        for variant, content in variants.items():
            resource_id = f"relabelled-{variant}"

            def mutate(recipe, content=content, resource_id=resource_id):
                resource = self.resource(recipe, "wanxiang")
                resource.update(id=resource_id, kind="extension", filename="extra.lx",
                                dependencies=["wanxiang-notice"])
                recipe["resources"] = [item for item in recipe["resources"] if item["id"] != "wanxiang-metadata"]
                (self.source / "extra.lx").write_bytes(content)

            self.assert_rejected_by_build_and_promotion(variant, resource_id, mutate)

    def test_invalid_auxiliary_metadata_names_the_resource_and_keeps_the_cause(self):
        path = self.source / "wanxiang-metadata.json"
        metadata = json.loads(path.read_text(encoding="utf-8"))
        for invalid_format, cause in (("unsupported", ValueError), ([], TypeError)):
            with self.subTest(cause=cause.__name__):
                path.write_text(json.dumps(metadata | {"format": invalid_format}), encoding="utf-8")
                output = self.root / f"invalid-metadata-{cause.__name__}"
                with self.assertRaisesRegex(ValueError, "wanxiang") as raised:
                    release.build_release(self.source, output, "2026.12.22.3",
                                          "https://example.org/releases/download/2026.12.22.3")
                self.assertIsInstance(raised.exception.__cause__, cause)
                self.assertFalse(output.exists())

    def test_synthetic_v3_channel_matches_its_release_manifest(self):
        fixture = Path(__file__).parent / "fixtures/synthetic-v3"
        (entry,) = json.loads((fixture / "channel.json").read_text(encoding="utf-8"))["releases"]
        manifest_bytes = (fixture / "release/manifest.json").read_bytes()
        manifest = json.loads(manifest_bytes)
        self.assertEqual(entry["manifest_sha256"], hashlib.sha256(manifest_bytes).hexdigest())
        self.assertEqual(entry["release_id"], manifest["release_id"])
        self.assertEqual(entry["capabilities"], manifest["capabilities"])

    def test_orphan_metadata_is_rejected_without_any_auxiliary_resource(self):
        def mutate(recipe):
            recipe["resources"] = [resource for resource in recipe["resources"]
                                   if resource["kind"] != "auxiliary"]
        self.assert_rejected_by_build_and_promotion("orphan-metadata", "builtin-strokes-metadata", mutate)

    def test_official_auxiliary_id_cannot_have_another_kind(self):
        def mutate(recipe):
            resource = self.resource(recipe, "wanxiang")
            resource.update(kind="extension", filename="extra.lx", dependencies=["wanxiang-notice"])
            recipe["resources"] = [item for item in recipe["resources"] if item["id"] != "wanxiang-metadata"]
            (self.source / "extra.lx").write_bytes(b"ordinary synthetic extension data\n")
        self.assert_rejected_by_build_and_promotion("official-id-kind", "wanxiang", mutate)

    def test_resource_filenames_are_bound_to_their_kinds(self):
        cases = (
            ("official-base", "base.tsv"), ("official-domain", "domain.tsv"),
            ("english", "english.tsv"), ("emoji", "emoji.tsv"),
            ("emoji-search", "emoji-search.txt"), ("levels", "levels.tsv"),
            ("base-notice", "NOTICE-base.json"),
            ("builtin-strokes-metadata", "builtin-strokes-metadata.txt"),
            ("wanxiang", "wanxiang.lx"),
        )
        for resource_id, filename in cases:
            def mutate(recipe, resource_id=resource_id, filename=filename):
                resource = self.resource(recipe, resource_id)
                shutil.copyfile(self.source / resource["filename"], self.source / filename)
                resource["filename"] = filename
                if resource_id not in {"builtin-strokes-metadata", "wanxiang"}:
                    (self.source / filename).write_bytes(b"ordinary synthetic resource data\n")
            self.assert_rejected_by_build_and_promotion(f"filename-{resource_id}", resource_id, mutate)

    def test_non_utf8_non_auxiliary_content_is_not_an_auxiliary_table(self):
        (self.source / "base.lx").write_bytes(b"\xff\xfe\x80\x00binary synthetic lexicon")
        output = self.root / "non-utf8"
        release.build_release(self.source, output, "2026.12.22.3",
                              "https://example.org/releases/download/2026.12.22.3")
        release.promote_channel({"schema_version": 1, "releases": []}, output, "lx1-tables",
                                "https://example.org/releases/download/2026.12.22.3/manifest.json")

    def test_synthetic_v3_builds_and_promotes(self):
        output = self.root / "accepted"
        release.build_release(self.source, output, "2026.12.22.3",
                              "https://example.org/releases/download/2026.12.22.3")
        channel = release.promote_channel(
            {"schema_version": 1, "releases": []}, output, "lx1-tables",
            "https://example.org/releases/download/2026.12.22.3/manifest.json")
        self.assertEqual(channel["releases"][0]["release_id"], "2026.12.22.3")

    def test_synthetic_v3_upstream_fields_are_explicitly_synthetic(self):
        for resource_id in ("wanxiang", "moqi"):
            with self.subTest(resource_id=resource_id):
                metadata = json.loads((self.source / f"{resource_id}-metadata.json").read_text(encoding="utf-8"))
                notice = (self.source / f"NOTICE-{resource_id}.txt").read_text(encoding="utf-8")
                self.assertIn("synthetic", metadata["source_name"].lower())
                self.assertIn("synthetic", notice.lower())
                self.assertNotRegex(metadata["source_name"], r"[0-9a-f]{40}")
                self.assertNotRegex(notice, r"[0-9a-f]{40}")
                self.assertNotIn("b6d11f632427501a159ddb899a8bb600d7990374844c8ab91bcfc4ab576108ea", notice)
                self.assertNotIn("https://github.com/", notice)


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
            ("builtin-strokes", "auxiliary", "aux-strokes.tsv", ["builtin-strokes-metadata", "notice"]),
            ("builtin-strokes-metadata", "metadata", "aux-strokes-metadata.json", ["notice"]),
            ("notice", "license", "NOTICE.txt", []),
        ]
        for _, _, filename, _ in entries:
            (self.source / filename).write_text("Synthetic licensed test data\n")
        stroke_table = (self.source / "aux-strokes.tsv").read_bytes()
        (self.source / "aux-strokes-metadata.json").write_text(json.dumps(
            auxiliary_metadata("builtin-strokes", stroke_table, word_rule="stroke")), encoding="utf-8")
        self.recipe = {
            "tool_revision": "a" * 40,
            "source_revision": "b" * 40,
            "capabilities": {"lx": 1, "english": 1, "emoji": 1, "auxiliary": 1},
            "default_resource_ids": ["official-base", "official-domain"],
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

    def test_verify_command_checks_the_series(self):
        self.build()
        command = [sys.executable, str(Path(release.__file__).resolve()), "verify", str(self.output), "--series"]
        subprocess.run(command + ["lx1"], cwd=self.root, check=True, capture_output=True, text=True)
        mismatch = subprocess.run(command + ["wubi86-v1"], cwd=self.root, capture_output=True, text=True)
        self.assertNotEqual(mismatch.returncode, 0)
        self.assertIn("wubi86-v1", mismatch.stderr)

        manifest = json.loads((self.output / "manifest.json").read_text())
        for invalid in (0, 2, True, 1.0, "1", None):
            manifest["capabilities"]["wubi86"] = invalid
            for series in ("lx1", "wubi86-v1"):
                with self.subTest(capability=repr(invalid), series=series), self.assertRaisesRegex(ValueError, "wubi86"):
                    release.validate_release_series(manifest, series)

    def test_golden_lexical_companions_share_the_release_contract(self):
        manifest = release.verify_release(Path(__file__).parent / "fixtures/synthetic-v2/release")
        self.assertEqual(manifest["capabilities"]["lexical_tables"], 1)
        self.assertTrue({"emoji_search", "levels"} <= {resource["kind"] for resource in manifest["resources"]})

    def save_recipe(self):
        (self.source / "recipe.json").write_text(json.dumps(self.recipe))

    def build(self):
        return release.build_release(self.source, self.output, "2026.11.13.1",
                                     "https://example.org/releases/download/2026.11.13.1")

    def reject_recipe(self, recipe, pattern, label):
        original_recipe, original_output = self.recipe, self.output
        output = self.root / f"rejected-{label}"
        try:
            self.recipe = recipe
            self.save_recipe()
            self.output = output
            with self.assertRaisesRegex(ValueError, pattern):
                self.build()
        finally:
            self.recipe, self.output = original_recipe, original_output
        self.assertFalse(output.exists())

    def test_optional_kinds_cannot_be_default(self):
        auxiliary = deepcopy(self.recipe)
        auxiliary["default_resource_ids"].append("builtin-strokes")
        self.reject_recipe(auxiliary, "default", "auxiliary")
        transitive_auxiliary = deepcopy(self.recipe)
        transitive_auxiliary["resources"][0]["dependencies"].append("builtin-strokes")
        self.reject_recipe(transitive_auxiliary, "default", "auxiliary-dependency")

        wubi = deepcopy(self.recipe)
        wubi["capabilities"]["wubi86"] = 1
        wubi["default_resource_ids"].append("official-wubi86")
        wubi["resources"].append(dict(id="official-wubi86", kind="wubi86", filename="wubi86.lx",
                                      format_version=1, dependencies=["notice"], license="test-only"))
        (self.source / "wubi86.lx").write_bytes(b"Synthetic wubi fixture\n")
        self.reject_recipe(wubi, "default", "wubi86")
        transitive_wubi = deepcopy(wubi)
        transitive_wubi["default_resource_ids"].remove("official-wubi86")
        transitive_wubi["resources"][0]["dependencies"].append("official-wubi86")
        self.reject_recipe(transitive_wubi, "default", "wubi86-dependency")

    def test_defaults_are_pinned(self):
        direct = deepcopy(self.recipe)
        direct["default_resource_ids"].append("official-domain-extra")
        self.reject_recipe(direct, "official-domain", "extra-default")

        transitive = deepcopy(self.recipe)
        transitive["resources"][0]["dependencies"].append("official-domain-extra")
        self.reject_recipe(transitive, "official-domain", "extra-dependency")

    def test_unaudited_auxiliary_cannot_be_published(self):
        for state in ("user_supplied", "blocked"):
            with self.subTest(redistribution=state):
                recipe = deepcopy(self.recipe)
                metadata_path = self.source / "aux-strokes-metadata.json"
                metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
                metadata["redistribution"] = state
                metadata_path.write_text(json.dumps(metadata), encoding="utf-8")
                self.reject_recipe(recipe, "bundled_audited", state)

        recipe = deepcopy(self.recipe)
        metadata_path = self.source / "aux-strokes-metadata.json"
        metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
        metadata["source_kind"] = "user_supplied"
        metadata["redistribution"] = "user_supplied"
        metadata_path.write_text(json.dumps(metadata), encoding="utf-8")
        self.reject_recipe(recipe, "bundled_audited", "source-kind")

        unapproved = deepcopy(self.recipe)
        unapproved["resources"][7]["id"] = "unapproved-table"
        metadata["id"] = "unapproved-table"
        metadata["source_kind"] = "bundled"
        metadata["redistribution"] = "bundled_audited"
        metadata_path.write_text(json.dumps(metadata), encoding="utf-8")
        self.reject_recipe(unapproved, "unapproved", "unapproved-table")

        missing_metadata = deepcopy(self.recipe)
        missing_metadata["resources"][7]["dependencies"] = ["notice"]
        self.reject_recipe(missing_metadata, "metadata", "missing-metadata")

        missing_license = deepcopy(self.recipe)
        missing_license["resources"][7]["dependencies"] = ["builtin-strokes-metadata"]
        self.reject_recipe(missing_license, "license", "missing-license")

    def test_auxiliary_metadata_is_bounded(self):
        path = self.source / "aux-strokes-metadata.json"
        exact = path.read_bytes().ljust(64 * 1024, b" ")
        path.write_bytes(exact)
        self.build()
        release.verify_release(self.output)

        path.write_bytes(exact + b" ")
        self.output = self.root / "oversize-metadata"
        with self.assertRaisesRegex(ValueError, "64 KiB"):
            self.build()
        self.assertFalse(self.output.exists())

    def test_legacy_release_still_verifies(self):
        manifest = release.verify_release(Path(__file__).parent / "fixtures/synthetic-v2/release")
        self.assertIn("builtin-strokes", manifest["default_resource_ids"])

    def test_legacy_default_auxiliary_cannot_be_promoted(self):
        legacy = Path(__file__).parent / "fixtures/synthetic-v2/release"
        release.verify_release(legacy)
        with self.assertRaisesRegex(ValueError, "default"):
            release.promote_channel({"schema_version": 1, "releases": []}, legacy, "lx1-tables",
                                    "https://example.org/releases/download/2026.11.14.1/manifest.json")

    def test_synthetic_v3_passes_publication_gates(self):
        fixture = Path(__file__).parent / "fixtures/synthetic-v3/release"
        manifest = release.verify_release(fixture)
        release.validate_publication(manifest, fixture)
        self.assertEqual({"builtin-strokes", "wanxiang", "moqi"},
                         {r["id"] for r in manifest["resources"] if r["kind"] == "auxiliary"})
        self.assertFalse({"builtin-strokes", "wanxiang", "moqi"} & set(manifest["default_resource_ids"]))

    def test_scope_cases_are_self_consistent(self):
        cases = json.loads((Path(__file__).parent / "fixtures/resource-scope/cases.json").read_text(encoding="utf-8"))
        self.assertEqual(["no-wanted", "one-table", "optional-dependency", "unknown-wanted",
                          "legacy-default-auxiliary", "optional-wubi", "undownloaded-sidecars"],
                         [case["name"] for case in cases])
        for case in cases:
            with self.subTest(case=case["name"]):
                manifest = case["manifest"]
                resources = {resource["id"]: resource for resource in manifest["resources"]}

                def closure(ids):
                    result = set()
                    pending = list(ids)
                    while pending:
                        resource_id = pending.pop()
                        if resource_id in result:
                            continue
                        result.add(resource_id)
                        pending.extend(resources[resource_id]["dependencies"])
                    return result

                required = closure(manifest["default_resource_ids"]) | {
                    resource_id for resource_id, resource in resources.items()
                    if resource["kind"] in {"metadata", "license"}
                }
                optional = set(resources) - required
                wanted = set(case["wanted"]) & set(resources)
                expected = required | closure(wanted)
                self.assertEqual(sorted(required), case["required"])
                self.assertEqual(sorted(optional), case["optional"])
                self.assertEqual(sorted(expected), case["expected"])

    def test_non_lx_lexicon_names_are_rejected(self):
        names = {"official-base": "base.bin", "official-domain": "extension.bin"}
        for resource in self.recipe["resources"]:
            if resource["id"] in names:
                resource["filename"] = names[resource["id"]]
                (self.source / resource["filename"]).write_bytes(b"synthetic lexicon payload\n")
        self.reject_recipe(self.recipe, "filename", "bin-lexicons")

    def test_build_release_includes_runtime_dependencies(self):
        manifest = self.build()
        release.verify_release(self.output)
        self.assertEqual({x["filename"] for x in manifest["resources"]},
                         {"base.lx", "domain.lx", "domain-extra.lx", "english-words.tsv",
                          "emoji-annotations.tsv", "emoji-search.tsv", "levels-en.tsv",
                          "aux-strokes.tsv", "aux-strokes-metadata.json", "NOTICE.txt"})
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

    def test_release_ids_match_the_shared_cases(self):
        folder = Path(__file__).parent
        cases = json.loads((folder / "fixtures/release-id/cases.json").read_text(encoding="utf-8"))
        schema = json.loads((folder / "schema/manifest.schema.json").read_text(encoding="utf-8"))
        pattern = schema["properties"]["release_id"]["pattern"]
        for value in cases["valid"]:
            release.require_release_id(value)
            self.assertRegex(value, pattern)
        for value in cases["invalid"]:
            with self.assertRaises(ValueError, msg=value):
                release.require_release_id(value)
            self.assertNotRegex(value, pattern)

    def test_versions_are_real_dates(self):
        self.assertEqual(release.parse_version("28.2.29"), (28, 2, 29))
        for value in ["27.2.29", "26.13.1", "26.4.31", "26.12.27.2", "2026.12.27.1"]:
            with self.assertRaises(ValueError, msg=value):
                release.parse_version(value)

    def test_withdrawal_removes_only_that_release(self):
        other = dict(series="legacy", release_id="2025.01.01.1")
        channel = {"schema_version": 1, "releases": [other, dict(series="lx1", release_id="2026.11.13.1")],
                   "withdrawn_release_ids": ["2026.11.12.1"]}
        result = release.withdraw_release(channel, "2026.11.13.1")
        self.assertEqual(result["releases"], [other])
        self.assertEqual(result["withdrawn_release_ids"], ["2026.11.12.1", "2026.11.13.1"])
        self.assertEqual(release.withdraw_release(result, "2026.11.13.1"), result)

    def test_withdrawal_of_an_invalid_id_is_refused(self):
        with self.assertRaisesRegex(ValueError, "invalid version"):
            release.withdraw_release({"schema_version": 1, "releases": [], "withdrawn_release_ids": []}, "latest")

    def test_withdrawn_release_cannot_be_promoted(self):
        self.build()
        with self.assertRaisesRegex(ValueError, "withdrawn"):
            release.promote_channel({"schema_version": 1, "releases": [],
                                     "withdrawn_release_ids": ["2026.11.13.1"]}, self.output,
                                    "current", "https://example.org/manifest.json")


if __name__ == "__main__":
    unittest.main()
