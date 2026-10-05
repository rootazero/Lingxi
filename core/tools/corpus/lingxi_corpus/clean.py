"""清洗：读 parquet / jsonl.gz，繁转简，切句，过滤，去重，一行一句。"""

from __future__ import annotations

import gzip
import json
import re
from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass
from pathlib import Path

import pyarrow.parquet as pq

CJK = re.compile(r"[㐀-䶿一-鿿]")
SPLIT = re.compile(r"[。！？；\n]")
MIN_CHARS = 4
MAX_CHARS = 200
MIN_CJK_RATIO = 0.8


@dataclass
class CleanStats:
    docs: int = 0
    sentences: int = 0
    duplicates: int = 0


def is_good(sentence: str) -> bool:
    n = len(sentence)
    if n < MIN_CHARS or n > MAX_CHARS:
        return False
    return len(CJK.findall(sentence)) / n >= MIN_CJK_RATIO


def sentences(text: str, t2s: Callable[[str], str]) -> Iterator[str]:
    for piece in SPLIT.split(t2s(text)):
        piece = piece.strip()
        if piece and is_good(piece):
            yield piece


def iter_wiki_texts(paths: Iterable[Path], limit: int | None) -> Iterator[str]:
    seen = 0
    for path in paths:
        for batch in pq.ParquetFile(path).iter_batches(columns=["text"], batch_size=1024):
            for text in batch.column("text").to_pylist():
                if limit is not None and seen >= limit:
                    return
                seen += 1
                yield text


def iter_lccc_texts(paths: Iterable[Path], limit: int | None) -> Iterator[str]:
    """每行一段对话（JSON 数组），每句字与字之间有空格；去掉全部空白。"""
    seen = 0
    for path in paths:
        with gzip.open(path, "rt", encoding="utf-8") as f:
            for line in f:
                if limit is not None and seen >= limit:
                    return
                seen += 1
                for utterance in json.loads(line):
                    yield "".join(utterance.split())


def clean(texts: Iterable[str], out_path: Path, t2s: Callable[[str], str]) -> CleanStats:
    stats = CleanStats()
    seen: set[int] = set()
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8") as out:
        for text in texts:
            stats.docs += 1
            for sentence in sentences(text, t2s):
                key = hash(sentence)
                if key in seen:
                    stats.duplicates += 1
                    continue
                seen.add(key)
                stats.sentences += 1
                out.write(sentence + "\n")
    return stats


def opencc_t2s() -> Callable[[str], str]:
    import opencc

    return opencc.OpenCC("t2s").convert
