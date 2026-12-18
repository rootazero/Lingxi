import json
import tempfile
import unittest
from pathlib import Path

from voice_eval import corpus, report

ITEMS = [
    corpus.Item("daily-001", "daily", "今天天气很好", [], []),
    corpus.Item("numbers-001", "numbers", "会议改到12月18日。", ["12", "18"], []),
    corpus.Item("names-001", "names", "张伟去杭州。", [], ["张伟", "杭州"]),
]
MANIFEST = {"version": 1, "items": [
    {"id": "daily-001", "speaker": "spk1", "category": "daily"},
    {"id": "numbers-001", "speaker": "spk1", "category": "numbers"},
    {"id": "names-001", "speaker": "spk2", "category": "names"},
]}


def row(key, text, error=None, first=None, final=None, audio=1000, compute=100):
    return {"key": key, "text": text, "audio_ms": audio, "compute_ms": compute,
            "first_partial_ms": first, "final_after_stop_ms": final, "error": error}


def run(pace, rows, recognizer="r"):
    summary = {"summary": True, "recognizer": recognizer, "pace": pace, "load_ms": 5,
               "idle_rss_kb": 1000, "peak_rss_kb": 2000}
    return report.Run(summary=summary, rows={r["key"]: r for r in rows})


class ReportTest(unittest.TestCase):
    def test_missing_items_counted(self):
        result = report.score(MANIFEST, ITEMS, [run("fast", [
            row("spk1/daily-001", "今天天气很好"),
            row("spk1/numbers-001", "会议改到十二月十八日"),
        ])])["r"]
        self.assertEqual(result["coverage"], (2, 3))
        # names-001 is missing: all 5 tokens count as deletions.
        # Strict: 十二/十八 vs 1 2/1 8 are 4 substitutions; normalized they match.
        self.assertEqual(result["errors"], 5 + 4)
        self.assertEqual(result["ref_tokens"], 6 + 10 + 5)
        self.assertEqual(result["norm_errors"], 5)
        self.assertEqual(result["speakers"], 2)

    def test_error_item_counts_as_deletion(self):
        result = report.score(MANIFEST, ITEMS, [run("fast", [
            row("spk1/daily-001", "今天天气很好", error="recognizer_failed"),
        ])])["r"]
        self.assertEqual(result["coverage"], (0, 3))
        self.assertEqual(result["by_category"]["daily"], (6, 6))

    def test_latency_only_from_realtime(self):
        fast = run("fast", [row("spk1/daily-001", "今天天气很好", first=1, final=1)])
        realtime = run("realtime", [
            row("spk1/daily-001", "今天天气很好", first=300, final=200),
            row("spk2/names-001", "张伟去杭州", first=500, final=400),
        ])
        result = report.score(MANIFEST, ITEMS, [fast, realtime])["r"]
        self.assertEqual(result["first_partial_ms"], (300, 500, 500))
        self.assertEqual(result["final_after_stop_ms"], (200, 400, 400))
        # Accuracy comes from the fast pass when both exist.
        self.assertEqual(result["coverage"], (1, 3))

    def test_no_realtime_means_no_latency(self):
        result = report.score(MANIFEST, ITEMS, [run("fast", [])])["r"]
        self.assertIsNone(result["first_partial_ms"])

    def test_number_and_entity_errors(self):
        result = report.score(MANIFEST, ITEMS, [run("fast", [
            row("spk1/numbers-001", "会议改到十二月十七日"),
            row("spk2/names-001", "张威去杭州"),
        ])])["r"]
        self.assertEqual(result["number_errors"], (1, 2))
        self.assertEqual(result["entity_errors"], (1, 2))
        self.assertEqual(result["sentence_correct"], (0, 3))

    def test_markdown_renders_each_recognizer(self):
        scored = report.score(MANIFEST, ITEMS, [run("fast", [], "a"), run("fast", [], "b")])
        text = report.markdown(scored)
        self.assertIn("| a |", text)
        self.assertIn("| b |", text)
        self.assertNotIn("今天", text)  # aggregate only, no transcripts

    def test_read_runs_from_jsonl(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "r.jsonl"
            path.write_text(
                json.dumps(row("spk1/daily-001", "x")) + "\n"
                + json.dumps({"summary": True, "recognizer": "r", "pace": "fast"}) + "\n",
                encoding="utf-8",
            )
            loaded = report.read_run(path)
            self.assertEqual(loaded.summary["recognizer"], "r")
            self.assertIn("spk1/daily-001", loaded.rows)

    def test_read_run_without_summary_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "r.jsonl"
            path.write_text(json.dumps(row("spk1/daily-001", "x")) + "\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                report.read_run(path)


if __name__ == "__main__":
    unittest.main()
