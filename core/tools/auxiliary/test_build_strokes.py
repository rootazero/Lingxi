"""Original synthetic fixtures: stroke values test precedence, not linguistic accuracy."""

import tempfile
import unittest
from pathlib import Path

from build_strokes import build


class StrokeBuildTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        root = Path(self.directory.name)
        self.seq = root / "CNS_strokes_sequence.txt"
        self.mapping = root / "CNS2UNICODE.txt"
        self.prc = root / "mainland.tsv"
        self.required = root / "required.txt"
        self.seq.write_text("1-2121\t543215\n1-2122\t123451\n1-2123\t33333\n", encoding="utf-8")
        self.mapping.write_text("1-2121\t4E00\n1-2122\t20000\n1-2123\t4E8C\n", encoding="utf-8")
        self.prc.write_text("一\t1\n二\t11\n", encoding="utf-8")
        self.required.write_text("一\n二\n", encoding="utf-8")

    def run_build(self):
        return build(self.seq, [self.mapping], self.prc, self.required, minimum=2)

    def test_mainland_overrides_cns_and_supplementary_han_is_retained(self):
        codes, manifest = self.run_build()
        self.assertEqual(manifest["format"], "lingxi-aux-tsv-v1")
        self.assertEqual(manifest["schema_version"], 1)
        self.assertEqual(manifest["id"], "builtin-strokes")
        self.assertNotIn("compatibility", manifest)
        # Settings pages show this as the table's origin.
        self.assertEqual(manifest["source_name"], "CNS11643 / GF0023-2020")
        self.assertEqual(manifest["source_kind"], "bundled")
        self.assertEqual(manifest["redistribution"], "bundled_audited")
        self.assertEqual(manifest["record_counts"], {"read": 3, "usable": 3, "skipped": 0})
        self.assertEqual(codes, {"一": "h", "二": "hh", "𠀀": "hspnh"})
        self.assertEqual(manifest["characters"], {"一": "GF0023-2020", "二": "GF0023-2020", "𠀀": "CNS11643"})
        self.assertEqual(manifest["counts"]["missing_mainland"], 0)
        self.assertEqual(manifest["counts"]["cns_supplement"], 1)
        self.assertEqual(len(manifest["sources"][0]["sha256"]), 64)
        self.assertEqual(self.run_build(), (codes, manifest))

    def test_regional_difference_audit_distinguishes_sequence_from_resulting_code(self):
        self.seq.write_text("1-2121\t123421\n1-2123\t33333\n", encoding="utf-8")
        self.prc.write_text("一\t123451\n二\t33333\n", encoding="utf-8")
        _, manifest = self.run_build()
        self.assertIn("regional_sequence_differences", manifest["counts"])
        self.assertIn("regional_differences", manifest)
        self.assertEqual(manifest["counts"]["regional_sequence_differences"], 1)
        self.assertEqual(manifest["counts"]["regional_code_differences"], 0)
        self.assertEqual(manifest["regional_differences"], {
            "一": {"gf_sequence": "123451", "cns_sequences": ["123421"],
                   "gf_code": "hspnh", "cns_codes": ["hspnh"], "code_differs": False},
        })

    def test_incomplete_mainland_coverage_rejects_instead_of_mixing_orders(self):
        self.prc.write_text("一\t1\n", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "mainland coverage incomplete: 1 missing"):
            self.run_build()

    def test_ambiguous_cns_glyph_is_omitted_without_mainland_override(self):
        with self.mapping.open("a", encoding="utf-8") as output:
            output.write("1-2124\t20000\n")
        with self.seq.open("a", encoding="utf-8") as output:
            output.write("1-2124\t555\n")
        codes, manifest = self.run_build()
        self.assertNotIn("𠀀", codes)
        self.assertEqual(manifest["counts"]["ambiguous_cns_omitted"], 1)

    def test_conflicting_mainland_rows_are_rejected(self):
        with self.prc.open("a", encoding="utf-8") as output:
            output.write("一\t2\n")
        with self.assertRaisesRegex(ValueError, "conflicting mainland sequence"):
            self.run_build()

    def test_small_fixture_cannot_pass_production_minimum(self):
        with self.assertRaisesRegex(ValueError, "at least 8105"):
            build(self.seq, [self.mapping], self.prc, self.required)


if __name__ == "__main__":
    unittest.main()
