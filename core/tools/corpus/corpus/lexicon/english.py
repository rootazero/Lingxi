"""英文词表解析：ESDB（merge 格式）、CSpell 软件术语、typos 词典。

三类来源各自带一个类别前缀，最终合并去重：同一个词出现一次，类别取并集。
"""

from __future__ import annotations

import csv
import re
from dataclasses import dataclass, field
from pathlib import Path

from .common import WordIndex, write_tsv

ESDB_CATEGORY = "esdb-{size}"
CSPELL_CATEGORY = "cspell-software-terms"
TYPOS_CORRECT_CATEGORY = "typos-correct"
TYPOS_ENGLISH_CATEGORY = "typos-english"
TYPOS_ALLOWED_CATEGORY = "typos-allowed"

WORD_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9'.-]*$")
# CSpell 的软件术语表里混着哈希串（`000ff1ce`），不是词；要求首字符是字母。
CSPELL_RE = re.compile(r"^[A-Za-z]")


def is_word(candidate: str) -> bool:
    """判断一个候选串是不是单个英文词。

    允许字母、数字、连字符、撇号与点（`3-D`、`4WD`、`T-shirt`、`e-mail`、`a.`），
    但至少要含一个字母，且不能含空白（多词条目按短语处理，不进单词表）。
    """
    return bool(WORD_RE.match(candidate)) and any(ch.isalpha() for ch in candidate)


@dataclass
class SourceStat:
    """一个英文词表来源的统计。"""

    source: str
    path: Path | None = None
    lines: int = 0
    accepted: int = 0
    rejected: int = 0
    reasons: dict[str, int] = field(default_factory=dict)

    def reject(self, reason: str) -> None:
        """记一次拒绝及原因。"""
        self.rejected += 1
        self.reasons[reason] = self.reasons.get(reason, 0) + 1


@dataclass
class EnglishStats:
    """整份英文词表的统计。"""

    sources: list[SourceStat] = field(default_factory=list)
    unique_words: int = 0
    typo_pairs: int = 0

    def __str__(self) -> str:
        return (
            f"{self.unique_words} words, {self.typo_pairs} typo pairs, "
            f"{len(self.sources)} sources"
        )


def esdb_path(raw_dir: Path) -> Path:
    """ESDB 输入路径：<raw>/esdb/data/scowl-pre.txt。"""
    return Path(raw_dir) / "esdb" / "data" / "scowl-pre.txt"


def cspell_dir(raw_dir: Path) -> Path:
    """CSpell 输入目录：<raw>/cspell-software-terms/*.txt。"""
    return Path(raw_dir) / "cspell-software-terms"


def typos_dir(raw_dir: Path) -> Path:
    """typos 输入目录：<raw>/typos/crates/typos-dict/assets/。"""
    return Path(raw_dir) / "typos" / "crates" / "typos-dict" / "assets"


def _word_candidates(rest: str) -> list[str]:
    """从冒号后的文本里取出可能的词，按可信度排序。

    merge 格式的尾部有三种形态：词后接 `<...>` 词性标注、词前有标记子句
    （`A Bv C: abettor`）、词后有 `: variant` 变体子句（`AA <n/upper>: AA's`）。
    """
    annotation = rest.find("<")
    if annotation >= 0:
        before = rest[:annotation].strip()
        # 词紧贴 `<...>` 标注；标注之前可能还有标记子句，取最后一段。
        return [before.rsplit(": ", 1)[-1].strip(), before]
    segments = [segment.strip() for segment in rest.split(": ")]
    if len(segments) > 1 and segments[-1] == segments[-2] + "'s":
        # 形如 `word: word's` 的所有格变体子句：词是前一段。
        return [segments[-2], segments[-1]]
    # 无标注时，词是最后一个子句（前面可能是标记子句）。
    return [segments[-1], segments[-2] if len(segments) > 1 else ""]


def parse_esdb_record(line: str) -> tuple[str | None, str | None, str | None]:
    """解析一条 ESDB merge 记录，返回 (词, 类别, 拒绝原因)。

    记录形如 `60 [12dicts] 70 [3of6] [moby]: 3-D <n/upper>`：第一个冒号前是尺寸与
    标签，冒号后是词（可带标注、标记子句与变体子句）。类别是最大尺寸 `esdb-<maxsize>`。
    """
    if ": " not in line:
        return None, None, "no-colon"
    head, rest = line.split(": ", 1)
    sizes = [int(token) for token in head.split() if token.isdigit()]
    if not sizes:
        return None, None, "no-size"
    for candidate in _word_candidates(rest):
        if is_word(candidate):
            return candidate, ESDB_CATEGORY.format(size=max(sizes)), None
    return None, None, "not-a-single-word"


def _collect_esdb(path: Path, index: WordIndex, stats: EnglishStats) -> None:
    """读取 ESDB merge 格式文件。"""
    stat = SourceStat(source="esdb", path=path)
    stats.sources.append(stat)
    if not path.exists():
        return
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            text = line.strip()
            if not text:
                continue
            stat.lines += 1
            if text.startswith("#"):
                stat.reject("comment")
                continue
            word, category, reason = parse_esdb_record(text)
            if word is None or category is None:
                stat.reject(reason or "invalid-record")
                continue
            index.add(word, category)
            stat.accepted += 1


def _collect_cspell(directory: Path, index: WordIndex, stats: EnglishStats) -> None:
    """读取 CSpell 软件术语目录下的所有 .txt。"""
    stat = SourceStat(source=CSPELL_CATEGORY, path=directory)
    stats.sources.append(stat)
    if not directory.is_dir():
        return
    for path in sorted(directory.glob("*.txt")):
        with path.open("r", encoding="utf-8") as f:
            for line in f:
                text = line.strip()
                if not text:
                    continue
                stat.lines += 1
                if text.startswith("#"):
                    # `# cspell-tools: keep-case no-split` 之类的指令行，不是词条。
                    stat.reject("directive")
                    continue
                if not CSPELL_RE.match(text):
                    # 哈希串一类的非词条目。
                    stat.reject("not-starting-with-letter")
                    continue
                index.add(text, CSPELL_CATEGORY)
                stat.accepted += 1


def _collect_typos(
    directory: Path,
    index: WordIndex,
    stats: EnglishStats,
    pairs: list[tuple[str, str]],
) -> None:
    """读取 typos 词典的三个 CSV：words.csv / english.csv / allowed.csv。"""
    words_csv = directory / "words.csv"
    english_csv = directory / "english.csv"
    allowed_csv = directory / "allowed.csv"

    stat = SourceStat(source="typos-words", path=words_csv)
    stats.sources.append(stat)
    if words_csv.exists():
        with words_csv.open("r", encoding="utf-8", newline="") as f:
            for row in csv.reader(f):
                if not row or not row[0].strip():
                    continue
                stat.lines += 1
                typo = row[0].strip()
                corrections = [cell.strip() for cell in row[1:] if cell.strip()]
                if not corrections:
                    stat.reject("no-correction")
                    continue
                for correction in corrections:
                    pairs.append((typo, correction))
                    index.add(correction, TYPOS_CORRECT_CATEGORY)
                stat.accepted += 1

    stat = SourceStat(source=TYPOS_ENGLISH_CATEGORY, path=english_csv)
    stats.sources.append(stat)
    if english_csv.exists():
        with english_csv.open("r", encoding="utf-8") as f:
            for line in f:
                word = line.strip()
                if not word:
                    continue
                stat.lines += 1
                index.add(word, TYPOS_ENGLISH_CATEGORY)
                stat.accepted += 1

    stat = SourceStat(source=TYPOS_ALLOWED_CATEGORY, path=allowed_csv)
    stats.sources.append(stat)
    if allowed_csv.exists():
        with allowed_csv.open("r", encoding="utf-8", newline="") as f:
            for row in csv.reader(f):
                if not row or not row[0].strip():
                    continue
                stat.lines += 1
                index.add(row[0].strip(), TYPOS_ALLOWED_CATEGORY)
                stat.accepted += 1


def collect(raw_dir: Path) -> tuple[WordIndex, EnglishStats, list[tuple[str, str]]]:
    """读取全部英文来源，返回 (词索引, 统计, typo→correct 对)。"""
    raw_dir = Path(raw_dir)
    index = WordIndex()
    stats = EnglishStats()
    pairs: list[tuple[str, str]] = []
    _collect_esdb(esdb_path(raw_dir), index, stats)
    _collect_cspell(cspell_dir(raw_dir), index, stats)
    _collect_typos(typos_dir(raw_dir), index, stats, pairs)
    stats.unique_words = len(index)
    stats.typo_pairs = len(set(pairs))
    return index, stats, pairs


def missing_sources(raw_dir: Path) -> list[str]:
    """列出缺失的输入来源名（目录或文件都不存在才算缺失）。"""
    raw_dir = Path(raw_dir)
    missing: list[str] = []
    if not esdb_path(raw_dir).exists():
        missing.append("esdb")
    if not cspell_dir(raw_dir).is_dir():
        missing.append(CSPELL_CATEGORY)
    assets = typos_dir(raw_dir)
    if not (assets / "words.csv").exists() and not (assets / "english.csv").exists():
        missing.append("typos")
    return missing


def write_pairs(pairs: list[tuple[str, str]], out_path: Path) -> int:
    """写 typo<TAB>correct 两列 TSV：按 typo 字节序再按 correct 字节序。"""
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    ordered = sorted(set(pairs), key=lambda pair: (pair[0].encode("utf-8"), pair[1].encode("utf-8")))
    with out_path.open("w", encoding="utf-8", newline="\n") as out:
        for typo, correction in ordered:
            out.write(f"{typo}\t{correction}\n")
    return len(ordered)


def write_report(index: WordIndex, stats: EnglishStats, report_path: Path) -> None:
    """写 markdown 报告：各来源行数、接受/拒绝与原因、唯一词数、类别直方图。"""
    report_path = Path(report_path)
    report_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "# English 词表报告",
        "",
        "## 来源统计",
        "",
        "| 来源 | 文件 | 原始行数 | 接受 | 拒绝 |",
        "| --- | --- | --- | --- | --- |",
    ]
    for stat in stats.sources:
        path = str(stat.path) if stat.path is not None else "-"
        lines.append(f"| {stat.source} | {path} | {stat.lines} | {stat.accepted} | {stat.rejected} |")
    lines += [
        "",
        "## 拒绝原因",
        "",
        "| 来源 | 原因 | 数量 |",
        "| --- | --- | --- |",
    ]
    for stat in stats.sources:
        for reason, count in sorted(stat.reasons.items()):
            lines.append(f"| {stat.source} | {reason} | {count} |")
    lines += [
        "",
        "## 汇总",
        "",
        f"- 最终唯一词条数：{stats.unique_words}",
        f"- typo→correct 对：{stats.typo_pairs}",
        "",
        "## 类别直方图",
        "",
        "| 类别 | 词数 |",
        "| --- | --- |",
    ]
    for category, count in index.category_counts():
        lines.append(f"| {category} | {count} |")
    report_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def convert(
    raw_dir: Path,
    out_path: Path,
    typos_out: Path | None = None,
    report_path: Path | None = None,
) -> EnglishStats:
    """把英文词表原始文件转成去重分类的两列 TSV，可选写 typo 对与报告。"""
    index, stats, pairs = collect(raw_dir)
    write_tsv(index, out_path)
    if typos_out is not None:
        write_pairs(pairs, typos_out)
    if report_path is not None:
        write_report(index, stats, report_path)
    return stats
