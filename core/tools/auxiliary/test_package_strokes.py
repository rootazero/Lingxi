"""The published stroke metadata is slim: display and verification fields only."""

import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import package_strokes
from package_strokes import METADATA_FIELDS, build_metadata, check_inputs
from verify_manifest import REQUIRED_FIELDS


MAX_METADATA_BYTES = 64 * 1024


def audit_manifest():
    return {
        "schema_version": 1,
        "id": "builtin-strokes",
        "display_name": "Lingxi 内置笔画",
        "format": "lingxi-aux-tsv-v1",
        "word_rule": "stroke",
        "table_sha256": "0" * 64,
        "source_kind": "bundled",
        "source_name": "CNS11643 / GF0023-2020",
        "redistribution": "bundled_audited",
        "license_evidence": "CNS11643:OFL-1.1;GF0023-2020:source-fact",
        "record_counts": {"read": 2, "usable": 2, "skipped": 0},
        "source_urls": ["https://data.gov.tw/dataset/5961"],
        "characters": {char: "GF0023-2020" for char in "一二三"},
        "regional_differences": {"三": {"gf_code": "hhh", "cns_codes": ["hhh"], "code_differs": False}},
    }


class StrokeMetadataTests(unittest.TestCase):
    def test_metadata_only_keeps_required_fields_and_source_urls(self):
        metadata = build_metadata(audit_manifest())
        self.assertEqual(set(metadata), set(REQUIRED_FIELDS) | {"source_urls"})
        self.assertEqual(set(metadata), set(METADATA_FIELDS))

    def test_metadata_drops_audit_only_fields(self):
        metadata = build_metadata(audit_manifest())
        self.assertNotIn("characters", metadata)
        self.assertNotIn("regional_differences", metadata)

    def test_metadata_stays_below_the_publish_limit(self):
        manifest = audit_manifest()
        manifest["characters"] = {f"字{index}": "GF0023-2020" for index in range(20000)}
        payload = json.dumps(build_metadata(manifest), ensure_ascii=False, indent=2).encode("utf-8")
        self.assertLess(len(payload), MAX_METADATA_BYTES)

    def test_missing_required_field_is_reported(self):
        manifest = audit_manifest()
        del manifest["license_evidence"]
        with self.assertRaisesRegex(ValueError, "license_evidence"):
            build_metadata(manifest)


class PinnedInputTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.sources = Path(directory.name) / "sources"
        self.sources.mkdir()
        self.output = Path(directory.name) / "output"
        pins = {}
        for name in package_strokes.INPUT_SHA256:
            payload = f"invented {name}".encode()
            (self.sources / name).write_bytes(payload)
            pins[name] = hashlib.sha256(payload).hexdigest()
        patcher = mock.patch.object(package_strokes, "INPUT_SHA256", pins)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_pinned_inputs_are_accepted(self):
        check_inputs(self.sources)

    def test_a_changed_input_is_named_with_both_digests(self):
        (self.sources / "Properties.zip").write_bytes(b"rolling update")
        actual = hashlib.sha256(b"rolling update").hexdigest()
        with self.assertRaises(ValueError) as raised:
            check_inputs(self.sources)
        message = str(raised.exception)
        self.assertIn("Properties.zip", message)
        self.assertIn(actual, message)
        self.assertIn(package_strokes.INPUT_SHA256["Properties.zip"], message)

    def test_packaging_stops_before_writing_anything(self):
        (self.sources / "gf0023-2020.pdf").write_bytes(b"redirected page")
        before = sorted(path.name for path in self.sources.iterdir())
        argv = ["package_strokes.py", "--sources", str(self.sources), "--output", str(self.output)]
        with mock.patch("sys.argv", argv), mock.patch("sys.stderr"), self.assertRaises(SystemExit):
            package_strokes.main()
        self.assertEqual(sorted(path.name for path in self.sources.iterdir()), before)
        self.assertFalse(self.output.exists())


class DocumentedPinTests(unittest.TestCase):
    def test_readme_lists_the_pinned_digests(self):
        readme = (Path(package_strokes.__file__).parent / "README.md").read_text(encoding="utf-8")
        for digest in [*package_strokes.INPUT_SHA256.values(), package_strokes.TABLE_SHA256]:
            self.assertIn(digest, readme)


if __name__ == "__main__":
    unittest.main()
