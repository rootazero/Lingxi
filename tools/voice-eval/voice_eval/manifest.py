"""Recording manifest: what was recorded, by whom, and the bytes' SHA-256.

Layout under `$LINGXI_VOICE_EVAL_DIR` (always outside the repository; recordings are personal
biometric data and never enter Git, logs or any external service):

    recordings/<speaker>/<item-id>.wav   16 kHz mono PCM16, written by voice_eval.record
    derived/<rate>/<speaker>/<id>.wav    resampled copies (Windows SAPI needs 22050 Hz)
    manifest.json
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import wave
from pathlib import Path

from . import corpus

REPO = Path(__file__).resolve().parents[3]
RATE = 16000


def eval_dir() -> Path:
    raw = os.environ.get("LINGXI_VOICE_EVAL_DIR")
    if not raw:
        sys.exit("LINGXI_VOICE_EVAL_DIR is not set; point it at a directory outside the repository")
    path = Path(raw).expanduser().resolve()
    if path == REPO or REPO in path.parents:
        sys.exit("LINGXI_VOICE_EVAL_DIR must be outside the repository")
    return path


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 16), b""):
            digest.update(block)
    return digest.hexdigest()


def _duration_ms(path: Path) -> tuple[int | None, str | None]:
    try:
        with wave.open(str(path), "rb") as w:
            if (w.getframerate(), w.getnchannels(), w.getsampwidth()) != (RATE, 1, 2):
                return None, (
                    f"{w.getframerate()} Hz, {w.getnchannels()} ch, {8 * w.getsampwidth()} bit"
                    " (need 16000 Hz mono 16 bit)"
                )
            return w.getnframes() * 1000 // RATE, None
    except (wave.Error, EOFError) as error:
        return None, f"not a PCM WAV: {error}"


def build(directory: Path, items: list[corpus.Item]) -> dict:
    by_id = {item.id: item for item in items}
    entries, problems = [], []
    for path in sorted((directory / "recordings").glob("*/*.wav")):
        speaker, item_id = path.parent.name, path.stem
        key = f"{speaker}/{item_id}"
        if item_id not in by_id:
            problems.append(f"{key}: id not in corpus")
            continue
        duration, problem = _duration_ms(path)
        if problem:
            problems.append(f"{key}: {problem}")
            continue
        entries.append({
            "id": item_id,
            "speaker": speaker,
            "category": by_id[item_id].category,
            "path": path.relative_to(directory).as_posix(),
            "sha256": _sha256(path),
            "duration_ms": duration,
        })
    if problems:
        raise ValueError("\n".join(problems))
    data = {"version": 1, "items": entries}
    (directory / "manifest.json").write_text(
        json.dumps(data, ensure_ascii=False, indent=1) + "\n", encoding="utf-8"
    )
    return data


def load(directory: Path) -> dict:
    return json.loads((directory / "manifest.json").read_text(encoding="utf-8"))


def verify(directory: Path) -> list[str]:
    problems = []
    for entry in load(directory)["items"]:
        key = f"{entry['speaker']}/{entry['id']}"
        path = directory / entry["path"]
        if not path.exists():
            problems.append(f"{key}: missing")
        elif _sha256(path) != entry["sha256"]:
            problems.append(f"{key}: sha256 mismatch")
    return problems


def list_lines(directory: Path, rate: int | None = None, root: str | None = None) -> list[str]:
    """Runner input: `speaker/id<TAB>path`. `root` rewrites the base for a remote host."""
    base = root if root is not None else str(directory)
    lines = []
    for entry in load(directory)["items"]:
        key = f"{entry['speaker']}/{entry['id']}"
        relative = entry["path"] if rate is None else f"derived/{rate}/{key}.wav"
        separator = "/" if root is not None else os.sep
        lines.append(f"{key}\t{base}{separator}{relative.replace('/', separator)}")
    return lines


def derive(directory: Path, rate: int) -> None:
    ffmpeg = shutil.which("ffmpeg") or sys.exit("ffmpeg not found")
    for entry in load(directory)["items"]:
        out = directory / "derived" / str(rate) / entry["speaker"] / f"{entry['id']}.wav"
        out.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            [ffmpeg, "-hide_banner", "-loglevel", "error", "-y", "-i",
             str(directory / entry["path"]), "-ac", "1", "-ar", str(rate),
             "-sample_fmt", "s16", str(out)],
            check=True,
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python3 -m voice_eval.manifest")
    parser.add_argument("command", choices=["build", "verify", "derive", "list"])
    parser.add_argument("--rate", type=int)
    parser.add_argument("--root", help="list: path prefix of the eval dir on the runner host")
    args = parser.parse_args(argv)
    directory = eval_dir()
    if args.command == "build":
        data = build(directory, corpus.load())
        speakers = {e["speaker"] for e in data["items"]}
        print(f"{len(data['items'])} recordings, {len(speakers)} speakers")
    elif args.command == "verify":
        problems = verify(directory)
        print("\n".join(problems) if problems else "ok")
        return 1 if problems else 0
    elif args.command == "derive":
        derive(directory, args.rate or sys.exit("derive needs --rate"))
    else:
        print("\n".join(list_lines(directory, args.rate, args.root)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
