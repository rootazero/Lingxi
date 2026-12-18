"""Read-aloud recorder: shows each prompt, records 16 kHz mono PCM16 WAV with ffmpeg (macOS).

Usage:
    LINGXI_VOICE_EVAL_DIR=~/lingxi-voice-eval python3 -m voice_eval.record --speaker spk1
    python3 -m voice_eval.record --list-devices

Recordings go to $LINGXI_VOICE_EVAL_DIR/recordings/<speaker>/<id>.wav and never leave the
machine. Already recorded items are skipped, so a session can stop and resume at any time.
"""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path

from . import corpus, manifest

CATEGORY_HINT = {
    "accent": "请用你家乡口音或平时带口音的说话方式朗读。",
    "noise": "请在真实噪声环境（街道、地铁、餐厅、开着电视等）中朗读，不要后期混音。",
    "long": "按自然语速朗读，保留停顿和改口，不要读出省略号。",
}


def _ffmpeg() -> str:
    return shutil.which("ffmpeg") or "ffmpeg"


def ffmpeg_command(device: str, out: Path) -> list[str]:
    return [
        _ffmpeg(), "-hide_banner", "-loglevel", "error", "-f", "avfoundation", "-i", device,
        "-ac", "1", "-ar", "16000", "-sample_fmt", "s16", "-f", "wav", "-y", str(out),
    ]


def valid_speaker(name: str) -> bool:
    """Anonymous codes only (spk1, spk2...): speaker names would identify the voice owner."""
    return re.fullmatch(r"[a-z][a-z0-9_-]{0,15}", name) is not None


def pending(items: list[corpus.Item], speaker_dir: Path) -> list[corpus.Item]:
    return [item for item in items if not (speaker_dir / f"{item.id}.wav").exists()]


def select(items: list[corpus.Item], category: str | None = None,
           start: str | None = None) -> list[corpus.Item]:
    if category:
        items = [item for item in items if item.category == category]
    if start:
        ids = [item.id for item in items]
        items = items[ids.index(start):] if start in ids else []
    return items


def _record_one(device: str, out: Path) -> bool:
    part = out.with_name(out.name + ".part")
    process = subprocess.Popen(ffmpeg_command(device, part), stdin=subprocess.PIPE)
    input("  ● 录音中，读完按回车停止 ")
    try:
        process.communicate(b"q", timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
    if process.returncode != 0 or not part.exists():
        print("  录音失败（检查麦克风权限与 --device）")
        part.unlink(missing_ok=True)
        return False
    part.replace(out)
    return True


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python3 -m voice_eval.record")
    parser.add_argument("--speaker", help="匿名代号，例如 spk1")
    parser.add_argument("--category", choices=sorted(corpus.QUOTA))
    parser.add_argument("--from", dest="start", help="从这个 id 开始")
    parser.add_argument("--device", default=":0", help="avfoundation 音频设备，默认 :0")
    parser.add_argument("--list-devices", action="store_true")
    args = parser.parse_args(argv)
    if args.list_devices:
        subprocess.run([_ffmpeg(), "-hide_banner", "-f", "avfoundation",
                        "-list_devices", "true", "-i", ""])
        return 0
    if not args.speaker or not valid_speaker(args.speaker):
        parser.error("--speaker 需要匿名代号（小写字母开头，如 spk1）")
    speaker_dir = manifest.eval_dir() / "recordings" / args.speaker
    speaker_dir.mkdir(parents=True, exist_ok=True)
    todo = pending(select(corpus.load(), args.category, args.start), speaker_dir)
    print(f"待录 {len(todo)} 条。每条：回车开始 → 朗读 → 回车停止；s 跳过，q 退出。")
    for index, item in enumerate(todo, 1):
        while True:
            print(f"\n[{index}/{len(todo)}] {item.id}  {CATEGORY_HINT.get(item.category, '')}")
            print(f"  {item.text}")
            choice = input("  回车开始 / s 跳过 / q 退出 > ").strip().lower()
            if choice == "q":
                return 0
            if choice == "s":
                break
            out = speaker_dir / f"{item.id}.wav"
            if not _record_one(args.device, out):
                continue
            again = input("  已保存。回车下一条 / r 重录 > ").strip().lower()
            if again != "r":
                break
            out.unlink(missing_ok=True)
    print("\n本轮完成。录完后运行：python3 -m voice_eval.manifest build")
    return 0


if __name__ == "__main__":
    sys.exit(main())
