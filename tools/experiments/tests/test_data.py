"""原创数据验收：捕获行错位、空长桶、标注丢失和开发集混入验收集。"""
import collections
import hashlib
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[3]
EVAL = ROOT / "assets/eval"


def tsv(name):
    return [line.split("\t") for line in (EVAL / name).read_text().splitlines()
            if line.strip() and not line.lstrip().startswith("#")]


def readings(name):
    return json.loads((EVAL / name).read_text())["rows"]


class DataTests(unittest.TestCase):
    def test_historical_rows_and_manual_readings_are_preserved(self):
        rows = tsv("hand-200.tsv")
        annotated = readings("hand-200.readings.json")
        self.assertEqual(len(rows), 200)
        self.assertEqual(len(annotated), 200)
        self.assertEqual(rows[180], ["长江大桥真长", "changjiangdaqiaozhenchang", "ihjldaqnvfih"])
        self.assertEqual(rows[189], ["头发长长了", "toufazhangchangle", "tzfavhihle"])
        self.assertEqual(annotated[189]["syllables"], ["tou", "fa", "zhang", "chang", "le"])
        manifest = json.loads((EVAL / "manifest.json").read_text())
        hand = next(d for d in manifest["datasets"] if d["id"] == "hand-200")
        self.assertEqual(hand["subsets"][0]["data_rows"], list(range(181, 201)))
        for index, (columns, annotation) in enumerate(zip(rows, annotated), 1):
            self.assertEqual(annotation["data_row"], index)
            self.assertEqual(annotation["sentence"], columns[0])
            self.assertEqual(annotation["canonical_quanpin"], columns[1])
            self.assertEqual(annotation["canonical_xiaohe"], columns[2])

    def test_long_buckets_are_original_and_complete(self):
        rows = tsv("hand-long-60.tsv")
        self.assertEqual(len(rows), 60)
        counts = collections.Counter("11-15" if 11 <= len(r[0]) <= 15 else "16-20" for r in rows)
        self.assertEqual(counts, {"11-15": 30, "16-20": 30})
        texts = [r[0] for r in rows]
        self.assertEqual(len(set(texts)), 60)
        self.assertFalse(set(texts) & {r[0] for r in tsv("hand-200.tsv")})
        annotated = readings("hand-long-60.readings.json")
        for row, annotation in zip(rows, annotated):
            self.assertTrue(11 <= len(row[0]) <= 20, row[0])
            self.assertTrue(all("\u4e00" <= c <= "\u9fff" for c in row[0]))
            self.assertLessEqual(len(row[1]), 96)
            self.assertLessEqual(len(row[2]), 96)
            self.assertEqual(len(annotation["syllables"]), len(row[0]))

    def test_spelling_dev_has_real_path_targets(self):
        rows = tsv("spelling-dev.tsv")
        annotated = readings("spelling-dev.readings.json")
        self.assertGreaterEqual(len(rows), 24)
        counts = collections.Counter(tag for a in annotated for tag in a["tags"])
        for tag in ("abbrev", "partial", "fuzzy", "correction"):
            self.assertGreaterEqual(counts[tag], 6)
        accept = {r[0] for r in tsv("hand-200.tsv") + tsv("hand-long-60.tsv")}
        self.assertFalse(accept & {r[0] for r in rows})
        for row, annotation in zip(rows, annotated):
            self.assertNotEqual(row[1], annotation["canonical_quanpin"])
            if "partial" in annotation["tags"]:
                self.assertNotIn(row[1][-1], "bpmfdtnlgkhjqxrzcsyw")

    def test_manifest_hashes_and_annotation_coverage(self):
        manifest = json.loads((EVAL / "manifest.json").read_text())
        self.assertEqual(manifest["schema_version"], 1)
        for dataset in manifest["datasets"]:
            for field, hash_field in (("path", "sha256"), ("readings", "readings_sha256")):
                self.assertEqual(hashlib.sha256((EVAL / dataset[field]).read_bytes()).hexdigest(), dataset[hash_field])
            data = tsv(dataset["path"])
            annotation = readings(dataset["readings"])
            self.assertEqual(len(data), len(annotation))
            for i, (row, annotated) in enumerate(zip(data, annotation), 1):
                self.assertEqual((annotated["data_row"], annotated["sentence"]), (i, row[0]))
                self.assertEqual(len(annotated["syllables"]), len(row[0]))


if __name__ == "__main__":
    unittest.main()
