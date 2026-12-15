"""英文词表解析：ESDB（merge 格式）、CSpell 软件术语、typos 词典。

三类来源各自带一个类别前缀，最终合并去重：同一个词出现一次，类别取并集。

产物有两档格式（`--format`）：

- `v2`（默认）：`english-resource-v2`，首行版本头
  `# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories`,
  其后六列。key 是 ASCII 小写折叠键（唯一、按字节序排序），display 保留 canonical 大小写，
  frequency_milli / frequency_source 在真实频率源未审计前固定为 `-` / `rank-fallback`，
  provenance 是上游数据集 id，categories 是原类别清单。
- `v1`：两列 `词形<TAB>类别`，无版本头；只作为对照旧两列解析器的逃生舱。

v2 的字符集、唯一键、条目数与字节上限刻意与计划 Phase 1 交给 Rust 加载器的常量对齐：
生成端先一步拒绝，避免产出宿主会整层丢弃的资源。默认是 v2 —— Rust `EnglishIndex` 已按版本头
解析 v2，宿主的 Swift `EnglishLexicon` 也已有版本头 precheck / 空资源回退。v1 需要显式
`--format v1`，旧的两列解析器只认它（默认流水线不再产出）。
"""

from __future__ import annotations

import csv
import re
from dataclasses import dataclass, field
from pathlib import Path

from .common import WordIndex, write_tsv, write_versioned_tsv

ESDB_CATEGORY = "esdb-{size}"
CSPELL_CATEGORY = "cspell-software-terms"
TYPOS_CORRECT_CATEGORY = "typos-correct"
TYPOS_ENGLISH_CATEGORY = "typos-english"
TYPOS_ALLOWED_CATEGORY = "typos-allowed"

WORD_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9'.-]*$")
# CSpell 的软件术语表里混着哈希串（`000ff1ce`），不是词；要求首字符是字母。
CSPELL_RE = re.compile(r"^[A-Za-z]")

# --- 资源格式 ---------------------------------------------------------------

#: 资源格式：`v1` 历史两列；`v2` 带版本头的六列（见模块 docstring）。
RESOURCE_FORMAT_V1 = "v1"
RESOURCE_FORMAT_V2 = "v2"
RESOURCE_FORMATS = (RESOURCE_FORMAT_V1, RESOURCE_FORMAT_V2)

#: v2 魔数与头行。头行不含 TAB：旧的两列解析器会整行跳过而不是误读成词条。
RESOURCE_V2_MAGIC = "lingxi-english-resource-v2"
RESOURCE_V2_HEADER = (
    f"# {RESOURCE_V2_MAGIC} key display frequency_milli frequency_source provenance categories"
)

#: 没有通过审计的真实频率源时，频率列写哨兵 `-`、来源标 `rank-fallback`。下游（Rust/Swift）
#: 必须据此走「类别派生 rank」分支，**不得**把这一列当成测量词频。
UNKNOWN_FREQUENCY = "-"
FREQUENCY_SOURCE_RANK_FALLBACK = "rank-fallback"

#: 加载上限。与计划 Phase 1 要交给 Rust 的 `MAX_ENGLISH_FILE_BYTES` /
#: `MAX_ENGLISH_ENTRIES` / `MAX_ENGLISH_WORD_BYTES` 同名同值：生成端先拒绝。
MAX_RESOURCE_BYTES = 16 * 1024 * 1024
MAX_RESOURCE_ENTRIES = 250_000
MAX_WORD_BYTES = 128

#: 类别 -> 上游数据集 id（v2 的 provenance 列）。取值与 `core/dictionaries.toml` 里
#: `english-words` 的 `sources = ["esdb", "cspell-software-terms", "typos"]` 一致：
#: provenance 表达「这条词形来自哪份有许可证边界的上游数据」，不是类别清单。
#: 封闭映射：未登记的类别直接报错，不猜也不静默丢弃。
SOURCE_BY_CATEGORY = {
    "cspell-software-terms": "cspell-software-terms",
    "typos-correct": "typos",
    "typos-english": "typos",
    "typos-allowed": "typos",
}
ESDB_CATEGORY_PREFIX = "esdb-"
ESDB_SOURCE = "esdb"

#: 同一折叠键有多个大小写变体时用哪个当 canonical display；数字小者优先：
#: 词典（ESDB 带正确大小写）> 软件术语（CSpell 保留产品大小写）> 纠错词表 > allowed。
DISPLAY_PRIORITY = {
    "esdb": 0,
    "cspell-software-terms": 1,
    "typos-correct": 2,
    "typos-english": 3,
    "typos-allowed": 4,
}

#: v2 key 的字符集（小写折叠后）：ASCII、字母/数字开头、含至少一个字母。
KEY_RE = re.compile(r"^[a-z0-9][a-z0-9'.-]*$")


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
    resource_format: str = RESOURCE_FORMAT_V1
    resource: "ResourceStats | None" = None

    def __str__(self) -> str:
        text = (
            f"{self.unique_words} words, {self.typo_pairs} typo pairs, "
            f"{len(self.sources)} sources, format {self.resource_format}"
        )
        if self.resource is not None:
            text = f"{text} ({self.resource})"
        return text


class EnglishResourceError(ValueError):
    """v2 资源违反加载契约（未登记类别 / 超上限）。生成端直接失败，不产出半成品。"""


@dataclass
class ResourceStats:
    """v2 资源的生成统计；`dropped` 按原因计数，避免脏词条被静默吞掉。"""

    entries: int = 0
    bytes: int = 0
    dropped: dict[str, int] = field(default_factory=dict)

    def reject(self, reason: str) -> None:
        """记一次丢弃及原因。"""
        self.dropped[reason] = self.dropped.get(reason, 0) + 1

    def __str__(self) -> str:
        if not self.dropped:
            return f"{self.entries} entries, {self.bytes} bytes"
        reasons = ",".join(
            f"{reason}:{count}" for reason, count in sorted(self.dropped.items())
        )
        return f"{self.entries} entries, {self.bytes} bytes, dropped({reasons})"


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
    标签，冒号后是词（可带标注、标记子句与变体子句）。类别是最小尺寸 `esdb-<minsize>`：
    SCOWL 尺寸越小越常用，词最早出现的尺寸才是它的常用度（几乎所有词都在 85 号大表里）。
    """
    if ": " not in line:
        return None, None, "no-colon"
    head, rest = line.split(": ", 1)
    sizes = [int(token) for token in head.split() if token.isdigit()]
    if not sizes:
        return None, None, "no-size"
    for candidate in _word_candidates(rest):
        if is_word(candidate):
            return candidate, ESDB_CATEGORY.format(size=min(sizes)), None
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


def source_of(category: str) -> str:
    """类别 -> 上游数据集 id；未登记类别抛 `EnglishResourceError`。

    v2 的 provenance 列要能被许可证审计直接对账，所以这里不做前缀猜测：别名表之外
    一律报错，新增类别必须先在 `SOURCE_BY_CATEGORY` 里登记来源。
    """
    if category.startswith(ESDB_CATEGORY_PREFIX):
        size = category[len(ESDB_CATEGORY_PREFIX) :]
        if size.isdigit() and 1 <= int(size) <= 99:
            return ESDB_SOURCE
    elif category in SOURCE_BY_CATEGORY:
        return SOURCE_BY_CATEGORY[category]
    raise EnglishResourceError(
        f"未登记的类别：{category!r}；v2 的 provenance 需要显式来源，"
        f"请先在 SOURCE_BY_CATEGORY 登记"
    )


def _display_priority_of(category: str) -> int:
    """单个类别的 display 优先级（数字小者优先）。"""
    if category.startswith(ESDB_CATEGORY_PREFIX):
        return DISPLAY_PRIORITY[ESDB_SOURCE]
    return DISPLAY_PRIORITY[category]


def display_priority(categories: list[str]) -> int:
    """词形的 canonical 优先级：取各类别里最高的那一个。"""
    return min(_display_priority_of(category) for category in categories)


def is_resource_key(key: str) -> bool:
    """判断一个（已小写折叠的）串能不能当 v2 key。"""
    return bool(KEY_RE.match(key)) and any(char.isalpha() for char in key)


@dataclass
class _FoldedEntry:
    """一个折叠键下合并后的词形：canonical display + 类别 / 来源并集。"""

    display: str
    rank: tuple[int, int, str]
    categories: set[str] = field(default_factory=set)
    sources: set[str] = field(default_factory=set)


def _display_rank(word: str, categories: list[str]) -> tuple[int, int, str]:
    """display 选择序：来源优先级 → SCOWL 常用度（最小尺寸）→ 字节序。

    所以普通词 `good`(35) 胜过姓氏 `Good`(50)，代词 `I`(35) 胜过字母 `i`(40)，
    人名 `Travis`(50) 胜过生僻词 `travis`(85)；同常用度保留字节序（`macOS`、`Catholic`）。
    """
    sizes = [
        int(category[len(ESDB_CATEGORY_PREFIX) :])
        for category in categories
        if category.startswith(ESDB_CATEGORY_PREFIX)
    ]
    return display_priority(categories), min(sizes, default=100), word


def build_resource_lines(index: WordIndex) -> tuple[list[str], ResourceStats]:
    """把 WordIndex 折成 v2 数据行（不含版本头），按 key 字节序排序。

    折叠规则：`key = 词形 ASCII 小写`。同一个 key 的不同大小写变体合并类别与 provenance，
    按 `_display_rank` 取变体当 display（来源优先级、常用度、字节序），所以排序与
    display 选择都是确定的。脏词条（非 ASCII / 超长 / 字符集不符）按原因计数丢弃；未登记类别直接报错。
    """
    stats = ResourceStats()
    folded: dict[str, _FoldedEntry] = {}
    for word in index.words():
        if not word.isascii():
            stats.reject("non-ascii")
            continue
        if len(word) > MAX_WORD_BYTES:
            stats.reject("too-long")
            continue
        key = word.lower()
        if not is_resource_key(key):
            stats.reject("invalid-key")
            continue
        categories = index.categories_of(word)
        # 未登记类别在这里报错：宁可失败也不让 provenance 说谎。
        sources = {source_of(category) for category in categories}
        rank = _display_rank(word, categories)
        entry = folded.get(key)
        if entry is None:
            folded[key] = _FoldedEntry(
                display=word,
                rank=rank,
                categories=set(categories),
                sources=sources,
            )
            continue
        entry.categories |= set(categories)
        entry.sources |= sources
        if rank < entry.rank:
            entry.display = word
            entry.rank = rank

    if len(folded) > MAX_RESOURCE_ENTRIES:
        raise EnglishResourceError(
            f"v2 条目数 {len(folded)} 超过加载上限 {MAX_RESOURCE_ENTRIES}；"
            "要改必须同时调 Rust 侧 MAX_ENGLISH_ENTRIES 与这里，或在上游裁剪词表"
        )

    lines: list[str] = []
    for key in sorted(folded, key=lambda text: text.encode("utf-8")):
        entry = folded[key]
        lines.append(
            "\t".join(
                (
                    key,
                    entry.display,
                    UNKNOWN_FREQUENCY,
                    FREQUENCY_SOURCE_RANK_FALLBACK,
                    ",".join(sorted(entry.sources)),
                    ",".join(sorted(entry.categories)),
                )
            )
        )
    stats.entries = len(lines)
    return lines, stats


def write_resource_v2(index: WordIndex, out_path: Path) -> ResourceStats:
    """写 `english-resource-v2`：版本头 + 六列数据行；返回统计（含条目数与字节数）。"""
    lines, stats = build_resource_lines(index)
    # 数据行按契约全为 ASCII，所以 len(line) 就是字节数。
    stats.bytes = (
        len(RESOURCE_V2_HEADER) + 1 + sum(len(line) + 1 for line in lines)
    )
    if stats.bytes > MAX_RESOURCE_BYTES:
        raise EnglishResourceError(
            f"v2 资源 {stats.bytes} 字节超过加载上限 {MAX_RESOURCE_BYTES}；"
            "要改必须同时调 Rust 侧 MAX_ENGLISH_FILE_BYTES 与这里"
        )
    stats.entries = write_versioned_tsv(Path(out_path), RESOURCE_V2_HEADER, lines)
    return stats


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
        f"- 资源格式：`{stats.resource_format}`",
    ]
    if stats.resource is not None:
        lines += [
            "",
            "## 资源 v2",
            "",
            f"- 格式：`{RESOURCE_V2_MAGIC}`",
            f"- 条目：{stats.resource.entries}",
            f"- 字节：{stats.resource.bytes}",
            f"- 频率列：`{UNKNOWN_FREQUENCY}` / `{FREQUENCY_SOURCE_RANK_FALLBACK}`"
            "（没有通过审计的真实频率源；下游只能按类别派生 rank，不得当成测量词频）",
        ]
        if stats.resource.dropped:
            lines += ["", "| 丢弃原因 | 数量 |", "| --- | --- |"]
            lines += [
                f"| {reason} | {count} |"
                for reason, count in sorted(stats.resource.dropped.items())
            ]
    lines += [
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
    resource_format: str = RESOURCE_FORMAT_V2,
) -> EnglishStats:
    """把英文词表原始文件转成去重分类的词表，可选写 typo 对与报告。

    `resource_format` 默认 `v2`（版本头 + 六列）。`v1` 是历史两列布局，只用于对照旧解析器，
    必须显式传入。
    """
    if resource_format not in RESOURCE_FORMATS:
        raise ValueError(f"未知的英文资源格式：{resource_format!r}，只支持 {RESOURCE_FORMATS}")
    index, stats, pairs = collect(raw_dir)
    stats.resource_format = resource_format
    if resource_format == RESOURCE_FORMAT_V2:
        stats.resource = write_resource_v2(index, out_path)
    else:
        write_tsv(index, out_path)
    if typos_out is not None:
        write_pairs(pairs, typos_out)
    if report_path is not None:
        write_report(index, stats, report_path)
    return stats
