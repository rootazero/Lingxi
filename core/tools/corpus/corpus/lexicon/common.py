"""词表公共结构：词到类别的索引、去重合并与按 UTF-8 字节序输出。"""

from __future__ import annotations

from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path


@dataclass
class WordIndex:
    """词 -> 类别集合；同一个词只保留一条，类别取并集。"""

    categories: dict[str, set[str]] = field(default_factory=dict)

    def add(self, text: str, category: str) -> None:
        """登记一个词及其类别；空词忽略。"""
        if not text:
            return
        self.categories.setdefault(text, set()).add(category)

    def merge(self, text: str, categories: Iterable[str]) -> None:
        """给一个词登记多个类别。"""
        for category in categories:
            self.add(text, category)

    def words(self) -> list[str]:
        """按 UTF-8 字节序返回全部词。"""
        return sorted(self.categories, key=lambda word: word.encode("utf-8"))

    def categories_of(self, text: str) -> list[str]:
        """返回某个词的类别列表（字母序）。"""
        return sorted(self.categories.get(text, ()))

    def category_counts(self) -> list[tuple[str, int]]:
        """返回 (类别, 词数)，按词数降序、类别名升序。"""
        counts: dict[str, int] = {}
        for categories in self.categories.values():
            for category in categories:
                counts[category] = counts.get(category, 0) + 1
        return sorted(counts.items(), key=lambda item: (-item[1], item[0]))

    def __len__(self) -> int:
        return len(self.categories)


def write_tsv(index: WordIndex, out_path: Path) -> int:
    """写两列 TSV（text<TAB>categories）：UTF-8、LF、无表头；返回词条数。"""
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8", newline="\n") as out:
        for word in index.words():
            out.write(f"{word}\t{','.join(index.categories_of(word))}\n")
    return len(index)
