"""留出：按句子哈希取 1%，从训练集剔除；留出句按非 CJK 字符切成 4–40 字的短句给评测。"""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from pathlib import Path

NON_CJK = re.compile(r"[^㐀-䶿一-鿿]+")
MIN_CLAUSE = 4
MAX_CLAUSE = 40
HELDOUT_MOD = 100


@dataclass
class SplitStats:
    train: int = 0
    heldout_sentences: int = 0
    heldout_clauses: int = 0


def is_heldout(sentence: str) -> bool:
    digest = hashlib.blake2b(sentence.encode("utf-8"), digest_size=8).digest()
    return int.from_bytes(digest, "big") % HELDOUT_MOD == 0


def clauses(sentence: str) -> list[str]:
    return [c for c in NON_CJK.split(sentence) if MIN_CLAUSE <= len(c) <= MAX_CLAUSE]


def split(all_path: Path, train_path: Path, heldout_path: Path, cap: int = 20000) -> SplitStats:
    stats = SplitStats()
    train_path = Path(train_path)
    heldout_path = Path(heldout_path)
    train_path.parent.mkdir(parents=True, exist_ok=True)
    heldout_path.parent.mkdir(parents=True, exist_ok=True)
    with (
        Path(all_path).open("r", encoding="utf-8") as src,
        train_path.open("w", encoding="utf-8") as train,
        heldout_path.open("w", encoding="utf-8") as held,
    ):
        for line in src:
            sentence = line.rstrip("\n")
            if not sentence:
                continue
            if not is_heldout(sentence):
                stats.train += 1
                train.write(sentence + "\n")
                continue
            stats.heldout_sentences += 1
            for clause in clauses(sentence):
                if stats.heldout_clauses >= cap:
                    break
                stats.heldout_clauses += 1
                held.write(clause + "\n")
    return stats
