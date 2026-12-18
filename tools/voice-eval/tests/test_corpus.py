import collections
import unittest
from pathlib import Path

from voice_eval import corpus, metrics

CORPUS = Path(__file__).resolve().parents[1] / "corpus.jsonl"


class CorpusTest(unittest.TestCase):
    def setUp(self):
        self.items = corpus.load(CORPUS)

    def test_corpus_quota_and_unique_ids(self):
        counts = collections.Counter(item.category for item in self.items)
        self.assertEqual(dict(counts), corpus.QUOTA)
        self.assertEqual(sum(corpus.QUOTA.values()), 200)
        ids = [item.id for item in self.items]
        self.assertEqual(len(ids), len(set(ids)))
        for item in self.items:
            self.assertTrue(item.id.startswith(item.category + "-"), item.id)

    def test_annotations_match_text(self):
        for item in self.items:
            normalized = metrics.normalize_numbers(item.text)
            for number in item.numbers:
                self.assertIn(number, normalized, item.id)
            for entity in item.entities:
                self.assertIn(entity, item.text, item.id)

    def test_category_specific_annotations(self):
        for item in self.items:
            if item.category == "numbers":
                self.assertTrue(item.numbers, item.id)
            if item.category in ("dev", "names"):
                self.assertTrue(item.entities, item.id)
            if item.category == "mixed":
                self.assertRegex(item.text, "[A-Za-z]", item.id)

    def test_load_rejects_unknown_category(self):
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.jsonl"
            path.write_text('{"id":"x-001","category":"x","text":"你好"}\n', encoding="utf-8")
            with self.assertRaises(ValueError):
                corpus.load(path)


if __name__ == "__main__":
    unittest.main()
