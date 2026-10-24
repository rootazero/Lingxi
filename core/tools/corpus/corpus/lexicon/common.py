"""词表公共结构：词到类别的索引、去重合并与按 UTF-8 字节序输出。

外加两个词表来源共用的编码约束：`is_han`（汉字判定）与 `MAX_SYLLABLES`。
"""

from __future__ import annotations

from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path

#: 单个词条允许的最大音节数；与 `crates/dict/src/record.rs` 的 `MAX_SYLLABLES = 8` 一致
#: （一个汉字一个音节）。超过它的词条 `import-*` 会以 `TooLong` 丢弃。
MAX_SYLLABLES = 8

#: 汉字（含扩展区）的码位区间。扩展 B 起步的字（如 𠮷）也算汉字。
_HAN_RANGES = (
    (0x3400, 0x4DBF),  # 扩展 A
    (0x4E00, 0x9FFF),  # 基本区
    (0xF900, 0xFAFF),  # 兼容表意文字
    (0x20000, 0x2A6DF),  # 扩展 B
    (0x2A700, 0x2EBEF),  # 扩展 C-F
    (0x2F800, 0x2FA1F),  # 兼容补充
    (0x30000, 0x3134F),  # 扩展 G
)


def is_han(ch: str) -> bool:
    """判断单个字符是否是汉字（含扩展区）。

    只收基本区会把扩展 B 起的真实用字（𠮷、𠼞）判成非汉字，所以区间表必须完整；
    反过来 U+3007（〇）、U+00B7（·）这类「看着像汉字」的字符不在区间内，按非汉字处理。
    """
    cp = ord(ch)
    return any(lo <= cp <= hi for lo, hi in _HAN_RANGES)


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


def _reject_embedded_break(text: str, *, label: str) -> None:
    """拒绝会在文件里伪造行边界或截断记录的字符（LF / CR / NUL）。"""
    for char, name in (("\n", "LF"), ("\r", "CR"), ("\x00", "NUL")):
        if char in text:
            raise ValueError(f"{label} 含 {name}，会破坏「一物理行 = 一条记录」契约：{text!r}")


def write_versioned_tsv(out_path: Path, header: str, rows: Iterable[str]) -> int:
    """写带版本头的 TSV：首行 header，其后逐行原样写入；返回数据行数。

    头行必须是**单行 ASCII、以 `#` 开头、不含 TAB**。不含 TAB 是刻意的：只认两列布局的
    旧解析器读不到 TAB 会把整行当脏行跳过，而不是把魔数误读成一条词条。数据行除
    CR/LF/NUL 外不做限制，换行符固定 LF、无 BOM。
    """
    out_path = Path(out_path)
    if not header.startswith("#") or not header.isascii() or "\t" in header:
        raise ValueError(f"版本头必须是以 '#' 开头、不含 TAB 的 ASCII 单行：{header!r}")
    _reject_embedded_break(header, label="版本头")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    count = 0
    with out_path.open("w", encoding="utf-8", newline="\n") as out:
        out.write(f"{header}\n")
        for row in rows:
            _reject_embedded_break(row, label="数据行")
            out.write(f"{row}\n")
            count += 1
    return count
