"""Behavioral tests for the governed auxiliary-table manifest validator."""

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).with_name("verify_manifest.py")


class AuxiliaryManifestVerificationTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.table = self.root / "table.tsv"
        self.table.write_text("星\tns\n河\tds\n", encoding="utf-8")

    def manifest(self, **overrides):
        manifest = {
            "schema_version": 1,
            "id": "imported-ziranma-abc123",
            "display_name": "自然码辅助码（用户导入）",
            "compatibility": "ziranma",
            "format": "lingxi-aux-tsv-v1",
            "word_rule": "none",
            "table_sha256": hashlib.sha256(self.table.read_bytes()).hexdigest(),
            "source_kind": "user_import",
            "source_name": "user-table.tsv",
            "redistribution": "user_supplied",
            "license_evidence": "user_supplied_or_unknown",
            "record_counts": {"read": 2, "usable": 2, "skipped": 0},
        }
        manifest.update(overrides)
        return manifest

    def run_validator(self, manifest, table=None):
        manifest_path = self.root / "table.manifest.json"
        manifest_path.write_text(json.dumps(manifest, ensure_ascii=False), encoding="utf-8")
        table_path = table or self.table
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--manifest", str(manifest_path), "--table", str(table_path)],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_accepts_user_import_compatibility_manifest(self):
        result = self.run_validator(self.manifest())
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_accepts_bundled_stroke_manifest_with_license_evidence(self):
        result = self.run_validator(self.manifest(
            id="builtin-strokes",
            display_name="Lingxi 内置笔画",
            compatibility="none",
            word_rule="stroke",
            source_kind="bundled",
            source_name="aux-strokes.tsv",
            redistribution="bundled_audited",
            license_evidence="CNS11643:OFL-1.1;GF0023-2020:source-fact",
        ))
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_table_hash_mismatch(self):
        result = self.run_validator(self.manifest(table_sha256="0" * 64))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SHA-256", result.stderr)

    def test_rejects_path_like_ids_and_unknown_values(self):
        for field, value in [
            ("id", "../outside"),
            ("id", "contains_underscore"),
            ("format", "rime-yaml"),
            ("word_rule", "unknown"),
        ]:
            with self.subTest(field=field, value=value):
                result = self.run_validator(self.manifest(**{field: value}))
                self.assertNotEqual(result.returncode, 0)

    def test_ignores_legacy_compatibility_field(self):
        for value in ["none", "ziranma", "xiaohe", "natural-code-official", "", "任意历史取值"]:
            with self.subTest(value=value):
                result = self.run_validator(self.manifest(compatibility=value))
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_bundled_resource_without_license_evidence(self):
        result = self.run_validator(self.manifest(
            source_kind="bundled",
            redistribution="bundled_audited",
            license_evidence="user_supplied_or_unknown",
        ))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("license", result.stderr.lower())

    def test_rejects_negative_or_non_integer_record_counts(self):
        for counts in [
            {"read": -1, "usable": 0, "skipped": 0},
            {"read": 2, "usable": 1.5, "skipped": 0},
            {"read": 1, "usable": 2, "skipped": 0},
        ]:
            with self.subTest(counts=counts):
                result = self.run_validator(self.manifest(record_counts=counts))
                self.assertNotEqual(result.returncode, 0)

    def test_rejects_manifest_after_staged_table_replacement(self):
        replacement = self.root / "replacement.tsv"
        replacement.write_text("星\tns\n河\tzz\n", encoding="utf-8")
        result = self.run_validator(self.manifest(), table=replacement)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SHA-256", result.stderr)


if __name__ == "__main__":
    unittest.main()
