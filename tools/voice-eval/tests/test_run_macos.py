import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class MacOSRunTests(unittest.TestCase):
    def test_lists_only_current_outputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script = root / "tools/voice-eval/scripts/run-macos.sh"
            script.parent.mkdir(parents=True)
            shutil.copyfile(Path(__file__).resolve().parents[1] / "scripts/run-macos.sh", script)
            (root / "apple/macos/Scripts").mkdir(parents=True)
            (root / "apple/macos/Scripts/build-voice-helper.sh").write_text("exit 0\n")
            # Stand in for the toolchain and verification. No corpus, model or network is used.
            for relative in ["swift", "python3", ".build/voice-tier/mac/release/lingxi-voice-eval"]:
                executable = root / relative
                executable.parent.mkdir(parents=True, exist_ok=True)
                executable.write_text("#!/bin/sh\nexit 0\n")
                executable.chmod(0o755)
            env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}", LINGXI_VOICE_EVAL_DIR=str(root))
            for with_model in [True, False]:
                env["LINGXI_VOICE_MODEL_DIR"] = str(root / "model") if with_model else ""
                run = subprocess.run(["bash", script], env=env, capture_output=True, text=True, check=True)
                routes = ["apple-speech", "apple-dictation"] + (["local-x-asr"] if with_model else [])
                expected = [str(root / f"results/macos-{route}-{pace}.jsonl")
                            for route in routes for pace in ["fast", "realtime"]]
                self.assertCountEqual(run.stdout.splitlines(), expected)
            self.assertEqual(len(list((root / "results").glob("*.jsonl"))), 6)
