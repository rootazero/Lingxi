"""词表解析：THUOCL 中文领域词表、英文词表（ESDB / CSpell / typos）。

产出统一是两列 TSV（text<TAB>categories）：词只出现一次，类别取并集，按 UTF-8 字节序排序。
"""

from __future__ import annotations

from . import emoji, english, thuocl
from .common import WordIndex, write_tsv

__all__ = ["WordIndex", "emoji", "english", "thuocl", "write_tsv"]
