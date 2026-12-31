#!/usr/bin/env python3
"""Tests for the auxiliary table generator built from the pinned wanxiang CSV.

The fixtures below are deliberately invented: the character ``䷀`` has no row in
the upstream source table and every label and code is synthetic, so no upstream
cell value is copied into this repository.
"""

import csv
import hashlib
import json
import os
import tempfile
import tomllib
import unittest
from contextlib import ExitStack
from copy import deepcopy
from pathlib import Path
from unittest import mock

import build_wanxiang
import verify_manifest
from build_wanxiang import SCHEMES, build, collect, parse_cell

HEADER = ["#", "万象", "墨奇", "野鹤", "自然码", "虎码首末", "五笔前2", "汉心码", "首右", "首右Plus"]
CHAR = "䷀"
ROW = [
    CHAR,
    "甲乙 qa",
    "甲乙 wb",
    "甲乙 ec",
    "甲乙rd",
    "甲乙 te",
    "yf",
    "甲乙 ug",
    "甲乙 ih",
    "甲乙oj",
]
DIRTY_ROW = list(ROW)
DIRTY_ROW[5] = "甲乙 te,丙 xyz"
CODES = {
    "wanxiang": "qa",
    "moqi": "wb",
    "yehe": "ec",
    "ziranma": "rd",
    "tiger": "te",
    "wubi-prefix2": "yf",
    "hanxin": "ug",
    "shouyou": "ih",
    "shouyou-plus": "oj",
}


def write_csv(path, rows):
    with path.open("w", encoding="utf-8", newline="") as handle:
        csv.writer(handle).writerows(rows)
    return path


def expected_digest(code):
    return hashlib.sha256(f"{CHAR}\t{code}\n".encode("utf-8")).hexdigest()


def registry(records=1, invalid=0, overrides=None):
    patched = deepcopy(SCHEMES)
    for scheme_id, scheme in patched.items():
        scheme["records"] = records
        scheme["invalid_segments"] = invalid
        scheme["sha256"] = expected_digest(CODES[scheme_id])
        if overrides and scheme_id in overrides:
            scheme.update(overrides[scheme_id])
    return patched


class BuildWanxiangTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = write_csv(self.root / "aux_code.csv", [HEADER, ROW])

    def patched(self, source=None, **kwargs):
        source = source or self.source
        digest = hashlib.sha256(source.read_bytes()).hexdigest()
        stack = ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(mock.patch.object(build_wanxiang, "SCHEMES", registry(**kwargs)))
        stack.enter_context(mock.patch.object(build_wanxiang, "SOURCE_SHA256", digest))
        return stack

    def test_parse_cell_is_strict(self):
        self.assertEqual(parse_cell("甲乙 qa｜丙丁wb|ec,戊 rd"), ({"qa", "wb", "ec", "rd"}, []))
        self.assertEqual(parse_cell("丙 xyz"), (set(), ["丙 xyz"]))
        self.assertEqual(parse_cell("丁戊 q;xyzw"), (set(), ["丁戊 q;xyzw"]))

    def test_wrong_source_digest_is_rejected(self):
        output = self.root / "out"
        with self.assertRaises(ValueError):
            build(self.source, output, "release")
        self.assertFalse(output.exists())

    def test_release_mode_emits_only_cleared_schemes(self):
        output = self.root / "out"
        with self.patched():
            report = build(self.source, output, "release")
        self.assertEqual(sorted(report["tables"]), ["moqi", "wanxiang"])
        for scheme_id in ("wanxiang", "moqi"):
            self.assertTrue((output / f"{scheme_id}.tsv").is_file())
            notice = (output / f"NOTICE-{scheme_id}.txt").read_text(encoding="utf-8")
            for source in SCHEMES[scheme_id]["license_sources"]:
                text = (build_wanxiang.LICENSES / source / "LICENSE").read_text(encoding="utf-8")
                self.assertIn(text, notice)
            metadata = json.loads((output / f"{scheme_id}-metadata.json").read_text(encoding="utf-8"))
            self.assertEqual(metadata["id"], scheme_id)
            self.assertEqual(metadata["word_rule"], "first_last")
            self.assertEqual(metadata["source_kind"], "bundled")
            self.assertEqual(set(metadata), set(verify_manifest.REQUIRED_FIELDS))
            self.assertNotIn("compatibility", metadata)
        self.assertFalse((output / "yehe.tsv").exists())

    def test_local_mode_marks_user_imports(self):
        output = self.root / "out"
        with self.patched():
            report = build(self.source, output, "local")
        self.assertEqual(sorted(report["tables"]), sorted(SCHEMES))
        for scheme_id in SCHEMES:
            manifest_path = output / f"local-{scheme_id}" / "manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertEqual(manifest["id"], f"local-{scheme_id}")
            self.assertEqual(manifest["source_kind"], "user_import")
            self.assertTrue((output / f"local-{scheme_id}" / "table.tsv").is_file())

    def test_output_with_foreign_files_is_left_untouched(self):
        for mode in ("release", "local"):
            with self.subTest(mode=mode):
                output = self.root / f"tables-{mode}"
                mine = output / "my-own-table" / "table.tsv"
                mine.parent.mkdir(parents=True)
                mine.write_text("mine", encoding="utf-8")
                with self.patched(), self.assertRaisesRegex(ValueError, "my-own-table"):
                    build(self.source, output, mode)
                self.assertEqual(mine.read_text(encoding="utf-8"), "mine")
                self.assertEqual([entry.name for entry in output.iterdir()], ["my-own-table"])

    def test_rebuild_replaces_its_own_output(self):
        for mode, stale in (("release", "moqi.tsv"), ("local", "local-moqi/table.tsv")):
            with self.subTest(mode=mode):
                output = self.root / f"rebuild-{mode}"
                with self.patched():
                    build(self.source, output, mode)
                    fresh = (output / stale).read_bytes()
                    (output / stale).write_text("stale", encoding="utf-8")
                    build(self.source, output, mode)
                self.assertEqual((output / stale).read_bytes(), fresh)

    def test_unregistered_invalid_segment_fails(self):
        source = write_csv(self.root / "dirty.csv", [HEADER, DIRTY_ROW])
        output = self.root / "out"
        with self.patched(source=source):
            with self.assertRaises(ValueError) as error:
                build(source, output, "release")
        self.assertIn("tiger", str(error.exception))
        self.assertFalse(output.exists())

    def test_released_scheme_follows_current_scheme_status(self):
        """A scheme cleared for release is emitted even if it was pending at import."""
        output = self.root / "out"
        overrides = {
            "yehe": {
                "status": build_wanxiang.STATUS_RELEASABLE,
                "license_evidence": "rime-wanxiang:CC-BY-4.0",
                "license_sources": ("rime-wanxiang",),
            }
        }
        with self.patched(overrides=overrides):
            report = build(self.source, output, "release")
        self.assertIn("yehe", report["tables"])
        self.assertTrue((output / "yehe.tsv").is_file())

    def test_read_count_measures_parsed_segments(self):
        """``read`` counts parsed segments, not usable records plus invalid ones."""
        source = write_csv(self.root / "repeated.csv", [HEADER, ROW, ROW])
        output = self.root / "out"
        with self.patched(source=source):
            build(source, output, "release")
        metadata = json.loads((output / "wanxiang-metadata.json").read_text(encoding="utf-8"))
        self.assertEqual(metadata["record_counts"], {"read": 2, "usable": 1, "skipped": 0})

    def test_fixture_cells_are_absent_from_the_upstream_source(self):
        """No fixture cell may repeat an upstream cell of the same character and column."""
        source = os.environ.get("LINGXI_WANXIANG_CSV")
        if not source:
            self.skipTest("LINGXI_WANXIANG_CSV is not set")
        with Path(source).open("r", encoding="utf-8", newline="") as handle:
            rows = list(csv.reader(handle))
        upstream = {row[0]: row for row in rows[1:] if row}
        self.assertNotIn(CHAR, upstream)
        for index, cell in enumerate(ROW[1:], start=1):
            upstream_cell = upstream.get(CHAR, [None] * (index + 1))[index]
            self.assertNotEqual(cell, upstream_cell)
        labelled = {cell for cell in ROW[1:] if not cell.isascii()}
        upstream_cells = {cell for row in rows[1:] for cell in row[1:]}
        self.assertTrue(labelled.isdisjoint(upstream_cells))

    def test_real_source_matches_pinned_tables(self):
        source = os.environ.get("LINGXI_WANXIANG_CSV")
        if not source:
            self.skipTest("LINGXI_WANXIANG_CSV is not set")
        tables = collect(Path(source))
        for scheme_id, scheme in SCHEMES.items():
            stats = tables[scheme_id]
            self.assertEqual(stats["records"], scheme["records"], scheme_id)
            self.assertEqual(stats["invalid_segments"], scheme["invalid_segments"], scheme_id)
            self.assertEqual(stats["sha256"], scheme["sha256"], scheme_id)


class RegistryTests(unittest.TestCase):
    def test_exactly_the_releasable_schemes_are_registered(self):
        registry = Path(__file__).parents[2] / "dictionaries.toml"
        assets = tomllib.loads(registry.read_text(encoding="utf-8"))["asset"]
        registered = {
            asset["id"]: (asset["display_name"], asset["license"])
            for asset in assets
            if asset["build_target"] == "auxiliary-wanxiang"
        }
        releasable = {
            scheme_id: (
                scheme["display_name"],
                " AND ".join(
                    item.split(":", 1)[1] for item in scheme["license_evidence"].split(";")
                ),
            )
            for scheme_id, scheme in SCHEMES.items()
            if scheme["status"] == build_wanxiang.STATUS_RELEASABLE
        }
        self.assertEqual(registered, releasable)


if __name__ == "__main__":
    unittest.main()
