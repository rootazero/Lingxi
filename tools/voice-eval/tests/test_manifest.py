import json
import os
import tempfile
import unittest
import wave
from pathlib import Path
from unittest import mock

from voice_eval import corpus, manifest

REPO = Path(__file__).resolve().parents[3]


def write_wav(path: Path, rate=16000, channels=1, width=2, frames=1600):
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(channels)
        w.setsampwidth(width)
        w.setframerate(rate)
        w.writeframes(b"\x00" * frames * channels * width)


ITEMS = [
    corpus.Item("daily-001", "daily", "今天天气很好", [], []),
    corpus.Item("daily-002", "daily", "我们去吃饭吧", [], []),
]


class ManifestTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_build_records_sha_duration_and_category(self):
        write_wav(self.dir / "recordings/spk1/daily-001.wav", frames=8000)
        data = manifest.build(self.dir, ITEMS)
        self.assertEqual(len(data["items"]), 1)
        entry = data["items"][0]
        self.assertEqual(entry["speaker"], "spk1")
        self.assertEqual(entry["category"], "daily")
        self.assertEqual(entry["path"], "recordings/spk1/daily-001.wav")
        self.assertEqual(entry["duration_ms"], 500)
        self.assertEqual(len(entry["sha256"]), 64)
        saved = json.loads((self.dir / "manifest.json").read_text())
        self.assertEqual(saved, data)

    def test_manifest_rejects_bad_wav(self):
        for name, kwargs in {
            "daily-001": {"rate": 44100},
            "daily-002": {"channels": 2},
        }.items():
            write_wav(self.dir / f"recordings/spk1/{name}.wav", **kwargs)
        write_wav(self.dir / "recordings/spk2/daily-001.wav", width=1)
        with self.assertRaises(ValueError) as caught:
            manifest.build(self.dir, ITEMS)
        message = str(caught.exception)
        for key in ("spk1/daily-001", "spk1/daily-002", "spk2/daily-001"):
            self.assertIn(key, message)

    def test_unknown_id_rejected(self):
        write_wav(self.dir / "recordings/spk1/daily-999.wav")
        with self.assertRaises(ValueError):
            manifest.build(self.dir, ITEMS)

    def test_verify_detects_tamper_and_missing(self):
        write_wav(self.dir / "recordings/spk1/daily-001.wav")
        write_wav(self.dir / "recordings/spk1/daily-002.wav")
        manifest.build(self.dir, ITEMS)
        self.assertEqual(manifest.verify(self.dir), [])
        write_wav(self.dir / "recordings/spk1/daily-001.wav", frames=3200)
        (self.dir / "recordings/spk1/daily-002.wav").unlink()
        problems = manifest.verify(self.dir)
        self.assertEqual(len(problems), 2)
        self.assertIn("spk1/daily-001", problems[0] + problems[1])
        self.assertIn("spk1/daily-002", problems[0] + problems[1])

    def test_list_lines(self):
        write_wav(self.dir / "recordings/spk1/daily-001.wav")
        manifest.build(self.dir, ITEMS)
        lines = manifest.list_lines(self.dir)
        self.assertEqual(
            lines, [f"spk1/daily-001\t{self.dir / 'recordings/spk1/daily-001.wav'}"]
        )
        self.assertEqual(
            manifest.list_lines(self.dir, rate=22050, root="C:/eval"),
            ["spk1/daily-001\tC:/eval/derived/22050/spk1/daily-001.wav"],
        )

    def test_eval_dir_inside_repo_rejected(self):
        with mock.patch.dict(os.environ, {"LINGXI_VOICE_EVAL_DIR": str(REPO / "x")}):
            with self.assertRaises(SystemExit):
                manifest.eval_dir()
        with mock.patch.dict(os.environ, {}, clear=True):
            with self.assertRaises(SystemExit):
                manifest.eval_dir()
        # TMPDIR can be a worktree-local build directory. This check only resolves a path.
        outside = REPO.parent / "voice-eval-test-external"
        with mock.patch.dict(os.environ, {"LINGXI_VOICE_EVAL_DIR": str(outside)}):
            self.assertEqual(manifest.eval_dir(), outside.resolve())


if __name__ == "__main__":
    unittest.main()
