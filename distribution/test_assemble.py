"""The assembled release must carry every file and the full license text of every source."""
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

try:
    from . import assemble, release
except ImportError:
    import assemble
    import release

RELEASE_ID = "2026.01.02.1"
AUXILIARY = {"builtin-strokes": "stroke", "wanxiang": "first_last", "moqi": "first_last"}


class AssembledRelease:
    """Invented files for every resource, with the real license texts."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.data = self.root / "data"
        self.output = self.root / "release"
        paths = {rid: self.data / "out" / path for rid, _, path, _ in assemble.RESOURCES}
        for rid, path in paths.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f"invented {rid}\n", encoding="utf-8")
        for rid, rule in AUXILIARY.items():
            paths[f"{rid}-metadata"].write_text(json.dumps({
                "schema_version": 1, "id": rid, "display_name": f"Synthetic {rid}",
                "format": "lingxi-aux-tsv-v1", "word_rule": rule,
                "table_sha256": hashlib.sha256(paths[rid].read_bytes()).hexdigest(),
                "source_kind": "bundled", "source_name": "invented distribution fixture",
                "redistribution": "bundled_audited", "license_evidence": "synthetic-fixture-only",
                "record_counts": {"read": 1, "usable": 1, "skipped": 0},
            }), encoding="utf-8")
        registry = assemble.registry()
        kinds = {rid: kind for rid, kind, _, _ in assemble.RESOURCES}
        for rid, _, _, dependencies in assemble.RESOURCES:
            if rid not in assemble.REGISTERED:
                continue
            notice = paths[next(d for d in dependencies if kinds[d] == "license")]
            for source in registry[assemble.REGISTERED[rid]]["notice"]:
                for path in sorted((assemble.REPOSITORY / "core/assets/licenses" / source).glob("LICENSE*")):
                    with notice.open("a", encoding="utf-8") as stream:
                        stream.write(path.read_text(encoding="utf-8"))
        self.base_notice = paths["base-notice"]


class AssembleTests(AssembledRelease, unittest.TestCase):
    def assemble(self):
        return assemble.assemble(self.data, self.output, RELEASE_ID,
                                 f"{assemble.DOWNLOADS}/dict-{RELEASE_ID}")

    def test_complete_release_is_built_and_verifies(self):
        manifest = self.assemble()
        self.assertEqual({r["id"] for r in manifest["resources"]}, {row[0] for row in assemble.RESOURCES})
        self.assertFalse(set(AUXILIARY) & set(manifest["default_resource_ids"]))
        release.verify_release(self.output)
        self.assertEqual([p.name for p in self.root.iterdir() if p.name.startswith(".assemble-")], [])

    def test_notice_without_a_full_license_text_is_refused(self):
        text = (assemble.REPOSITORY / "core/assets/licenses/wikipedia/LICENSE-GFDL-1.3.txt").read_text(encoding="utf-8")
        notice = self.base_notice.read_text(encoding="utf-8")
        self.assertIn(text, notice)
        self.base_notice.write_text(notice.replace(text, ""), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "official-base.*LICENSE-GFDL-1.3.txt"):
            self.assemble()
        self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
