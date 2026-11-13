"""The real release gate accepts the audited pack and rejects missing or contradictory evidence."""

import copy
import hashlib
import json
from pathlib import Path
import shutil
import tempfile
import unittest

from verify_strokes import validate, validate_provenance

GF_HASH = "0ff0890afc34c5e486edeebafb05350dec69a7bf0d1d75044d7d3f7b722ec3d0"
ROLES = ["CNS_strokes_sequence.txt", "CNS2UNICODE_Unicode 15.txt", "CNS2UNICODE_Unicode 2.txt",
         "CNS2UNICODE_Unicode 3.txt", "CNS2UNICODE_Unicode BMP.txt", "mainland.tsv", "mainland-characters.txt"]


class StrokeVerificationTests(unittest.TestCase):
    def valid_manifest(self):
        return {
            "source_urls": ["https://data.gov.tw/dataset/5961",
                "https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf"],
            "cns_license": "OFL-1.1", "mainland_basis": "GF0023-2020",
            "sources": [{"name": name, "sha256": hashlib.sha256(name.encode()).hexdigest()} for name in ROLES],
            "gf_extraction": {"standard": "GF0023-2020",
                "source_url": "https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf",
                "pdf_sha256": GF_HASH, "records": 8105,
                "method": "numeric UCS/sequence/count text-layer extraction; no glyph artwork"},
            "counts": {"required_mainland": 8105},
        }

    def test_complete_provenance_passes(self):
        validate_provenance(self.valid_manifest())

    def test_each_required_provenance_group_is_required(self):
        for field in ["source_urls", "cns_license", "mainland_basis", "sources", "gf_extraction", "counts"]:
            with self.subTest(field=field):
                manifest = self.valid_manifest()
                del manifest[field]
                with self.assertRaises(ValueError):
                    validate_provenance(manifest)

    def test_every_source_role_is_required_and_unique(self):
        for role in ROLES:
            with self.subTest(role=role):
                manifest = self.valid_manifest()
                manifest["sources"] = [row for row in manifest["sources"] if row["name"] != role]
                with self.assertRaises(ValueError):
                    validate_provenance(manifest)
        manifest = self.valid_manifest()
        manifest["sources"].append(copy.deepcopy(manifest["sources"][0]))
        with self.assertRaises(ValueError):
            validate_provenance(manifest)
        manifest = self.valid_manifest()
        manifest["sources"].append({"name": "../unapproved-source", "sha256": "0" * 64})
        with self.assertRaises(ValueError):
            validate_provenance(manifest)

    def test_wrong_extraction_identity_and_hashes_are_rejected(self):
        for key, value in [("standard", "synthetic"), ("source_url", "https://wrong.invalid/gf.pdf"),
                           ("pdf_sha256", "0" * 64), ("pdf_sha256", "not-a-hash"), ("records", 8104)]:
            with self.subTest(key=key, value=value):
                manifest = self.valid_manifest()
                manifest["gf_extraction"][key] = value
                with self.assertRaises(ValueError):
                    validate_provenance(manifest)
        manifest = self.valid_manifest()
        manifest["sources"][0]["sha256"] = "wrong"
        with self.assertRaises(ValueError):
            validate_provenance(manifest)

    def test_explicit_synthetic_manifest_is_not_a_release_resource(self):
        manifest = self.valid_manifest()
        manifest["synthetic_fixture"] = True
        with self.assertRaisesRegex(ValueError, "synthetic"):
            validate_provenance(manifest)

    def test_real_release_pack_and_notice_identity(self):
        root = Path(__file__).resolve().parents[2]
        pack = root / "data/out"
        if not (pack / "aux-strokes.tsv").is_file():
            self.skipTest("requires independently generated release pack; run make auxiliary-pack")
        self.assertEqual(validate(pack)["mainland"], 8105)
        with tempfile.TemporaryDirectory() as temporary:
            pending = Path(temporary)
            for name in ["aux-strokes.tsv", "aux-strokes-manifest.json", "NOTICE-auxiliary.txt", "LICENSE-OFL-1.1.txt"]:
                shutil.copyfile(pack / name, pending / name)
            notice = pending / "NOTICE-auxiliary.txt"
            notice.write_text(notice.read_text().replace(GF_HASH, "0" * 64))
            with self.assertRaisesRegex(ValueError, "identity|digest"):
                validate(pending)
            manifest = json.loads((pending / "aux-strokes-manifest.json").read_text())
            manifest["synthetic_fixture"] = "all-h test table"
            (pending / "aux-strokes-manifest.json").write_text(json.dumps(manifest))
            with self.assertRaisesRegex(ValueError, "synthetic"):
                validate(pending)


if __name__ == "__main__":
    unittest.main()
