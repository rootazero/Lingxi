"""THUOCL 解析：data/THUOCL_*.txt 的「词<TAB>DF」行；DF 丢弃，只保留词与类别。

只收**可编码**的词：灵犀的 .lx 键空间只有无声调拼音音节，词条必须逐字是汉字、
不含空白，且长度不超过 MAX_SYLLABLES（与 lx-build 的 `MAX_SYLLABLES = 8` 一致：
一个汉字一个音节）。THUOCL 原始数据里混着 C 预处理指令（`#define`、`%d`）、
中英混排术语（`Android系统`）、超长词和个别带空格的词，这些在拼音输入里
根本无法成词，在源头就滤掉，并在报告里给出逐类计数与样例，避免"看着很多、
其实不能用"。
"""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path

from .common import WordIndex, write_tsv

CATEGORY_PREFIX = "THUOCL_"

#: 单个词条允许的最大音节数；与 lx-build `MAX_SYLLABLES = 8` 保持一致。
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

#: 不可编码的原因标签。
REASON_NON_CHINESE = "non-chinese"
REASON_WHITESPACE = "whitespace"
REASON_TOO_LONG = "too-long"


def is_han(ch: str) -> bool:
    """判断单个字符是否是汉字（含扩展区）。"""
    cp = ord(ch)
    return any(lo <= cp <= hi for lo, hi in _HAN_RANGES)


def reject_reason(word: str) -> str | None:
    """返回该词条不可编码的原因；可编码则返回 None。

    - 含空白 → whitespace（词条内部有空格，拼音串无法表达）
    - 存在非汉字字符 → non-chinese（拉丁字母、数字、代码记号）
    - 长度超过 MAX_SYLLABLES → too-long（音节数超上限）
    """
    if any(ch.isspace() for ch in word):
        return REASON_WHITESPACE
    if not all(is_han(ch) for ch in word):
        return REASON_NON_CHINESE
    if len(word) > MAX_SYLLABLES:
        return REASON_TOO_LONG
    return None


@dataclass
class FileStat:
    """单个 THUOCL 文件的统计。"""

    name: str
    category: str
    lines: int = 0
    malformed: int = 0
    accepted: int = 0
    skipped: dict[str, int] = field(default_factory=dict)


@dataclass
class ThuoclStats:
    """整份 THUOCL 词表的统计。"""

    files: list[FileStat] = field(default_factory=list)
    unique_words: int = 0
    multi_file_words: int = 0
    malformed: int = 0
    skipped: dict[str, int] = field(default_factory=dict)
    dropped_examples: list[tuple[str, str]] = field(default_factory=list)

    def __str__(self) -> str:
        skipped = sum(self.skipped.values())
        return (
            f"{self.unique_words} words, {self.multi_file_words} from multiple files, "
            f"{self.malformed} malformed lines, {skipped} skipped as unencodable, "
            f"{len(self.files)} files"
        )


def find_files(raw_dir: Path) -> list[Path]:
    """列出 THUOCL 输入文件：<raw>/thuocl/data/THUOCL_*.txt。"""
    return sorted((Path(raw_dir) / "thuocl" / "data").glob("THUOCL_*.txt"))


def category_of(path: Path) -> str:
    """类别取自文件名并小写（THUOCL_IT.txt -> it）。"""
    stem = path.stem
    if stem.startswith(CATEGORY_PREFIX):
        stem = stem[len(CATEGORY_PREFIX) :]
    return stem.lower()


def parse_file(path: Path) -> tuple[list[str], FileStat]:
    """解析一个 THUOCL 文件，返回 (词列表, 统计)。

    行格式为「词<TAB>DF」，DF（文档频率）刻意丢弃：权重由自建语料重新统计。
    没有制表符或词为空视为格式错误，跳过并计数，不中断整个文件。
    不可编码的词（见 `reject_reason`）同样跳过，但按原因分类计数。
    """
    stat = FileStat(name=path.name, category=category_of(path))
    words: list[str] = []
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            stat.lines += 1
            text = line.rstrip("\n")
            if "\t" not in text:
                stat.malformed += 1
                continue
            word = text.split("\t", 1)[0].strip()
            if not word:
                stat.malformed += 1
                continue
            reason = reject_reason(word)
            if reason is not None:
                stat.skipped[reason] = stat.skipped.get(reason, 0) + 1
                continue
            words.append(word)
            stat.accepted += 1
    return words, stat


def _skipped_words(path: Path) -> list[tuple[str, str]]:
    """重扫一个文件，返回其中被判定为不可编码的 (词, 原因)。"""
    out: list[tuple[str, str]] = []
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            text = line.rstrip("\n")
            if "\t" not in text:
                continue
            word = text.split("\t", 1)[0].strip()
            if not word:
                continue
            reason = reject_reason(word)
            if reason is not None:
                out.append((word, reason))
    return out


def collect(raw_dir: Path) -> tuple[WordIndex, ThuoclStats]:
    """读取全部 THUOCL 文件，返回 (词索引, 统计)；同词只留一条、类别合并。"""
    index = WordIndex()
    stats = ThuoclStats()
    word_files: dict[str, set[str]] = {}
    examples: dict[str, str] = {}
    for path in find_files(raw_dir):
        words, stat = parse_file(path)
        stats.files.append(stat)
        stats.malformed += stat.malformed
        for reason, count in stat.skipped.items():
            stats.skipped[reason] = stats.skipped.get(reason, 0) + count
        for word, reason in _skipped_words(path):
            examples.setdefault(word, reason)
        for word in words:
            index.add(word, stat.category)
            word_files.setdefault(word, set()).add(stat.name)
    stats.unique_words = len(index)
    stats.multi_file_words = sum(1 for names in word_files.values() if len(names) > 1)
    stats.dropped_examples = sorted(examples.items())[:20]
    return index, stats


def write_report(index: WordIndex, stats: ThuoclStats, report_path: Path) -> None:
    """写 markdown 报告：每文件行数与错误数、唯一词数、多文件词数、类别词频。"""
    report_path = Path(report_path)
    report_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "# THUOCL 词表报告",
        "",
        "## 输入文件",
        "",
        "| 文件 | 类别 | 行数 | 格式错误行数 | 有效行数 |",
        "| --- | --- | --- | --- | --- |",
    ]
    for stat in stats.files:
        lines.append(
            f"| {stat.name} | {stat.category} | {stat.lines} | {stat.malformed} | {stat.accepted} |"
        )
    lines += [
        "",
        "## 汇总",
        "",
        f"- 唯一词条总数：{stats.unique_words}",
        f"- 出现在一个以上文件中的词条：{stats.multi_file_words}",
        f"- 格式错误行合计：{stats.malformed}",
        "",
        "## 类别词频（按词数降序）",
        "",
        "| 类别 | 词数 |",
        "| --- | --- |",
    ]
    for category, count in index.category_counts():
        lines.append(f"| {category} | {count} |")
    if stats.skipped:
        reason_labels = {
            REASON_NON_CHINESE: "含非汉字字符（拉丁字母、数字、代码记号）",
            REASON_WHITESPACE: "含空白字符",
            REASON_TOO_LONG: f"长度超过 {MAX_SYLLABLES} 个音节",
        }
        lines += [
            "",
            "## 未纳入的词条（拼音键空间不可编码）",
            "",
            f".lx 的键空间只有无声调拼音音节，因此词条必须逐字是汉字、不含空白、"
            f"且不超过 {MAX_SYLLABLES} 个音节。下列条目在源头就被丢弃，不进入类别词库。",
            "",
            "| 原因 | 行数 |",
            "| --- | --- |",
        ]
        for reason, count in sorted(stats.skipped.items(), key=lambda kv: -kv[1]):
            lines.append(f"| {reason_labels.get(reason, reason)} | {count} |")
        lines.append(f"| 合计 | {sum(stats.skipped.values())} |")
        if stats.dropped_examples:
            lines += ["", "样例：", ""]
            for word, reason in stats.dropped_examples:
                lines.append(f"- `{word}`（{reason}）")
    report_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def convert(raw_dir: Path, out_path: Path, report_path: Path | None = None) -> ThuoclStats:
    """把 THUOCL 原始文件转成去重分类的两列 TSV，可选写报告。"""
    index, stats = collect(raw_dir)
    write_tsv(index, out_path)
    if report_path is not None:
        write_report(index, stats, report_path)
    return stats
