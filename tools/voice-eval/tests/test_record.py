import tempfile
import unittest
from pathlib import Path

from voice_eval import corpus, record


class RecordTest(unittest.TestCase):
    def test_ffmpeg_command_shape(self):
        command = record.ffmpeg_command(":1", Path("/x/a.wav.part"))
        self.assertEqual(command[0].rsplit("/", 1)[-1], "ffmpeg")
        self.assertEqual(
            command[1:],
            ["-hide_banner", "-loglevel", "error", "-f", "avfoundation", "-i", ":1",
             "-ac", "1", "-ar", "16000", "-sample_fmt", "s16", "-f", "wav", "-y",
             "/x/a.wav.part"],
        )

    def test_pending_skips_existing(self):
        items = [corpus.Item(f"daily-00{i}", "daily", "x") for i in (1, 2, 3)]
        with tempfile.TemporaryDirectory() as tmp:
            speaker = Path(tmp)
            (speaker / "daily-002.wav").write_bytes(b"")
            (speaker / "daily-003.wav.part").write_bytes(b"")
            self.assertEqual(
                [item.id for item in record.pending(items, speaker)],
                ["daily-001", "daily-003"],
            )

    def test_select_filters_category_and_start(self):
        items = corpus.load()
        chosen = record.select(items, category="dev", start="dev-019")
        self.assertEqual([item.id for item in chosen], ["dev-019", "dev-020"])

    def test_speaker_name_must_be_anonymous_code(self):
        self.assertTrue(record.valid_speaker("spk1"))
        for bad in ("", "../x", "张三", "spk 1"):
            self.assertFalse(record.valid_speaker(bad), bad)


if __name__ == "__main__":
    unittest.main()
