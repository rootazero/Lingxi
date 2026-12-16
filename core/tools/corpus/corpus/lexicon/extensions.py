"""扩展词库的词源：CC-CEDICT 词条与中文维基条目名 → `import-tsv` 三列（文本、无调拼音、权重）。

两本扩展词库都只补基础词库的短板；「不在基础词库里」由 `lx-build filter-vocab
--exclude-vocab` 统一剔除，这里只负责取词与注音：

- CEDICT 自带带调拼音：转成无调音节；跳过异体、姓氏、古旧、台湾/方言用法、缩写与专名
  （拼音首字母大写的词条，人名交给人名扩展词库）。
- 维基条目名没有读音：在基础词表上按「片数最少、首片最长」切词，逐片取先验最高的读音
  （`长江` 取 chang、`佛山` 取 fo，逐字注音会读错多音字）；读不出的条目丢弃。
  只收正文 ≥ `min_article_chars` 字的条目，并丢掉列表、年表一类的组合式标题。

两者的音节都必须是基础词表里出现过的音节，否则 `import-tsv` 无法编码。
"""

from __future__ import annotations

import gzip
import re
import unicodedata
from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass
from pathlib import Path

from .common import MAX_SYLLABLES, is_han

#: CEDICT 词条释义里的这些标记说明它不是值得补的现代通用词。
CEDICT_SKIP_GLOSS = re.compile(
    r"variant of|surname |\(archaic\)|\(old\)|old name|\(Tw\)|\(dialect\)|abbr\. for|see also|used in "
)
_CEDICT_LINE = re.compile(r"(\S+) (\S+) \[([^\]]+)\] /(.*)/")

#: 组合式条目名：由「X + 列表/年表…」拼成，输入法按词组就能打出来，不必收词。
WIKI_SKIP_SUFFIXES = ("列表", "年表", "大事记", "一览", "名单", "历史", "选举", "赛季")
WIKI_MIN_ARTICLE_CHARS = 3000


@dataclass(frozen=True)
class BaseVocab:
    """基础词表里每个文本先验最高的读音，以及出现过的全部音节。"""

    readings: dict[str, str]
    syllables: frozenset[str]

    @classmethod
    def load(cls, path: Path) -> BaseVocab:
        best: dict[str, tuple[float, str]] = {}
        syllables: set[str] = set()
        with open(path, encoding="utf-8") as stream:
            for line in stream:
                if line.startswith("#"):
                    continue
                text, reading, _weight, prior, _flags = line.rstrip("\n").split("\t")
                syllables.update(reading.split())
                if text not in best or float(prior) > best[text][0]:
                    best[text] = (float(prior), reading)
        return cls({text: reading for text, (_, reading) in best.items()}, frozenset(syllables))

    def encodable(self, reading: str) -> bool:
        return all(syllable in self.syllables for syllable in reading.split())

    def read(self, text: str) -> str | None:
        """片数最少、首片最长的切分；任一位置读不出就返回 None。"""
        n = len(text)
        best: list[tuple[int, list[str]] | None] = [None] * (n + 1)
        best[n] = (0, [])
        for i in range(n - 1, -1, -1):
            for j in range(min(n, i + MAX_SYLLABLES), i, -1):
                rest = best[j]
                reading = self.readings.get(text[i:j])
                if reading is None or rest is None:
                    continue
                candidate = (rest[0] + 1, [reading, *rest[1]])
                current = best[i]
                if current is None or candidate[0] < current[0]:
                    best[i] = candidate
        whole = best[0]
        return None if whole is None else " ".join(whole[1])


def _is_word(text: str) -> bool:
    return 2 <= len(text) <= MAX_SYLLABLES and all(is_han(ch) for ch in text)


def toneless(syllable: str) -> str:
    """CEDICT 音节（`lu:4`、`Zhong1`）→ 无调小写（`lv`、`zhong`）。"""
    s = unicodedata.normalize("NFD", syllable.lower()).replace("u\u0308", "v").replace("u:", "v")
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    return re.sub(r"[1-5]$", "", s)


def cedict_rows(lines: Iterable[str], vocab: BaseVocab) -> list[tuple[str, str]]:
    """CEDICT 正文行 → 去重排序的 (简体, 无调拼音)。"""
    rows: set[tuple[str, str]] = set()
    for line in lines:
        if line.startswith("#"):
            continue
        match = _CEDICT_LINE.match(line)
        if not match:
            continue
        _traditional, simplified, pinyin, gloss = match.groups()
        syllables = pinyin.split()
        if not _is_word(simplified) or len(syllables) != len(simplified):
            continue
        if CEDICT_SKIP_GLOSS.search(gloss) or any(s[:1].isupper() for s in syllables):
            continue
        reading = " ".join(toneless(s) for s in syllables)
        if vocab.encodable(reading):
            rows.add((simplified, reading))
    return sorted(rows, key=lambda row: (row[0].encode("utf-8"), row[1]))


def wiki_title_rows(
    articles: Iterable[tuple[str, int]],
    vocab: BaseVocab,
    t2s: Callable[[str], str],
    min_article_chars: int = WIKI_MIN_ARTICLE_CHARS,
) -> list[tuple[str, str]]:
    """(条目名, 正文字数) → 去重排序的 (简体条目名, 推断读音)。同名条目取最长正文。"""
    longest: dict[str, int] = {}
    for title, length in articles:
        simplified = t2s(title)
        if _is_word(simplified) and not simplified.endswith(WIKI_SKIP_SUFFIXES):
            longest[simplified] = max(longest.get(simplified, 0), length)
    rows = []
    for title, length in longest.items():
        if length < min_article_chars:
            continue
        reading = vocab.read(title)
        if reading is not None and len(reading.split()) == len(title) and vocab.encodable(reading):
            rows.append((title, reading))
    return sorted(rows, key=lambda row: row[0].encode("utf-8"))


def iter_cedict_lines(path: Path) -> Iterator[str]:
    with gzip.open(path, "rt", encoding="utf-8") as stream:
        yield from stream


def iter_wiki_articles(paths: Iterable[Path]) -> Iterator[tuple[str, int]]:
    import pyarrow.compute as pc
    import pyarrow.parquet as pq

    for path in paths:
        for batch in pq.ParquetFile(path).iter_batches(columns=["title", "text"], batch_size=4096):
            titles = batch.column("title").to_pylist()
            lengths = pc.utf8_length(batch.column("text")).to_pylist()
            yield from zip(titles, lengths)


def write_rows(rows: list[tuple[str, str]], out: Path) -> None:
    """`import-tsv` 三列：文本、无调拼音、权重（同一文本的多个读音等权）。"""
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_suffix(out.suffix + ".tmp")
    tmp.write_text("".join(f"{text}\t{reading}\t1\n" for text, reading in rows), encoding="utf-8")
    tmp.replace(out)
