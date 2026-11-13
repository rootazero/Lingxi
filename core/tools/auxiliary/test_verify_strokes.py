"""Release-gate provenance checks reject self-declared or incomplete manifests."""

import unittest

from verify_strokes import validate_provenance


class StrokeVerificationTests(unittest.TestCase):
    def valid_manifest(self):
        return {
            "source_urls": [
                "https://data.gov.tw/dataset/5961",
                "https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf",
            ],
            "cns_license": "OFL-1.1",
            "mainland_basis": "GF0023-2020",
            "sources": [
                {"name": name, "sha256": "0" * 64}
                for name in ["CNS_strokes_sequence.txt", "mainland.tsv", "mainland-characters.txt"]
            ],
            "gf_extraction": {
                "standard": "GF0023-2020",
                "source_url": "https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf",
                "pdf_sha256": "0" * 64,
                "records": 8105,
                "method": "numeric UCS/sequence/count text-layer extraction; no glyph artwork",
            },
            "counts": {"required_mainland": 8105},
        }

    def test_complete_provenance_passes(self):
        validate_provenance(self.valid_manifest())

    def test_missing_provenance_is_rejected(self):
        manifest = self.valid_manifest()
        del manifest["sources"]
        with self.assertRaisesRegex(ValueError, "source manifest"):
            validate_provenance(manifest)

    def test_forged_gf_identity_is_rejected(self):
        manifest = self.valid_manifest()
        manifest["gf_extraction"]["standard"] = "synthetic"
        with self.assertRaisesRegex(ValueError, "GF extraction identity"):
            validate_provenance(manifest)


if __name__ == "__main__":
    unittest.main()
