"""万象拼音词库清洗：rime-wanxiang 的 dicts/{zi,jichu,diming}.dict.yaml → `import-rime` 能直接吃的副本。

上游三本词表**不能**直接喂 `lx-build import-rime`：`rime.rs` 对权重列做 `field.parse()`，
遇到非数字就 `bad weight` 并中止整个文件（jichu 有 15 行 `6N` / `45N` / `720N` / `10s`）。
另有缺权重列的行、非汉字文本（`2型糖尿病`、`八五〇农场`、`李·卡斯利`）和超过 8 个音节的
行政区划全名。这些异常都在 Python 侧处理，产物保持「上游 YAML 头 + Tab 三列」不变：

- 没问题的行**原样复制**（逐字节，不重排、不改缩进），`import-rime` 的
  「同 (文本, 读音) 首次出现的权重生效」依赖原文件顺序；
- 只重写被清洗的行，只丢弃确实进不了 .lx 键空间的行。

清洗规则（每条在 `--report` 里单独计数，便于审计）：

1. 权重尾缀 `N` / `s` → 只留数字部分（`6N` → `6`、`10s` → `10`）。上游用它标「新词 /
   语料统计」来源，灵犀不区分这两种来源：权重会在 `count` 阶段用自有语料重算。
2. 缺权重列 → 补 `0`（`count` 会按自有语料重算频次，`0` 表示无上游先验）。
3. 非汉字文本 → 丢弃。.lx 的键空间只有无声调拼音音节，词条必须逐字是汉字
   （`is_han`，含扩展区；`·` U+00B7、`〇` U+3007、阿拉伯数字都算非汉字）。
   `〇` 的读音不会丢：`pinyin.txt` 有 U+3007，`--char-fallback` 会把它补进字表。
4. 音节数 > `MAX_SYLLABLES`（= 8，与 `crates/dict/src/record.rs` 一致）→ 丢弃。
5. 权重既不全是数字、也没有 `N` / `s` 尾缀 → 丢弃并计数：语义未知时猜一个数字
   等于伪造上游数据，宁可让它在报告里显形。

`en.dict.yaml` / `mixed` / `abbrev` / `t9_abbrev` / `cuoyin` 不在取用范围内
（理由见 `core/assets/licenses/rime-wanxiang/SOURCE.md`），因此这里只处理三本词表。
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from pathlib import Path

from .common import MAX_SYLLABLES, is_han

#: 取用的三本词表（不含扩展名），顺序即处理与报告顺序。
FILE_NAMES = ("zi", "jichu", "diming")

#: 人名扩展词库取用的三本人名表（白名单同样固定，不随上游新增文件扩张）。
NAME_FILE_NAMES = ("mingren", "renming", "yiren")

#: `--set` 取值 → 词表白名单。
FILE_SETS = {"base": FILE_NAMES, "names": NAME_FILE_NAMES}

#: 每本词表的用途，写进报告，说明「为什么是这几本」。
PURPOSES = {
    "zi": "单字表（同时作为 import-rime --char-table）",
    "jichu": "基础词组表（主要词量来源）",
    "diming": "地名表（专名补充）",
    "mingren": "名人表（人名扩展词库）",
    "renming": "常见人名表（人名扩展词库）",
    "yiren": "艺人表（人名扩展词库）",
}

#: 输入目录（相对 --raw）：rime-wanxiang 仓库的 dicts/。
DICT_DIR = ("rime-wanxiang", "dicts")

SUFFIX = ".dict.yaml"

#: YAML 头结束行：`...` 之后才是正文。
HEADER_END = "..."

#: 权重尾缀形式：数字 + 字母（`6N`、`10s`）。
_WEIGHT_SUFFIX_RE = re.compile(r"^(\d+)[A-Za-z]+$")

# 清洗动作 / 丢弃原因。动作与原因分开命名，报告里两张表不串。
NORMALIZED_SUFFIX = "weight-suffix"
NORMALIZED_MISSING = "weight-missing"

REASON_NON_HAN = "non-han"
REASON_WHITESPACE = "whitespace"
REASON_TOO_LONG = "too-long"
REASON_BAD_WEIGHT = "bad-weight"
REASON_MALFORMED = "malformed"


def find_files(raw_dir: Path, names: tuple[str, ...] = FILE_NAMES) -> list[Path]:
    """列出取用的词表：<raw>/rime-wanxiang/dicts/<name>.dict.yaml（默认 zi/jichu/diming）。"""
    directory = Path(raw_dir).joinpath(*DICT_DIR)
    return [directory / f"{name}{SUFFIX}" for name in names]


def missing_files(raw_dir: Path, names: tuple[str, ...] = FILE_NAMES) -> list[str]:
    """返回缺失的词表名（空列表表示齐全）。"""
    return [p.name for p in find_files(raw_dir, names) if not p.is_file()]


def normalize_weight(field_text: str) -> tuple[str | None, str | None]:
    """把权重列转成 `import-rime` 能 parse 的十进制数字串。

    返回 `(权重, 动作)`：动作为 None 表示原样保留；权重为 None 表示该行必须丢弃，
    此时动作是丢弃原因。空列按「缺权重」补 0。
    """
    weight = field_text.strip()
    if not weight:
        return "0", NORMALIZED_MISSING
    if weight.isdigit():
        return weight, None
    match = _WEIGHT_SUFFIX_RE.match(weight)
    if match:
        return match.group(1), NORMALIZED_SUFFIX
    return None, REASON_BAD_WEIGHT


def reject_reason(text: str, syllables: list[str]) -> str | None:
    """返回该行不能进 .lx 的原因；可编码则返回 None。"""
    if not text or not syllables:
        return REASON_MALFORMED
    if any(ch.isspace() for ch in text):
        return REASON_WHITESPACE
    if not all(is_han(ch) for ch in text):
        return REASON_NON_HAN
    if len(syllables) > MAX_SYLLABLES:
        return REASON_TOO_LONG
    return None


@dataclass
class FileStat:
    """单本词表的统计。"""

    name: str
    purpose: str
    data_lines: int = 0
    written: int = 0
    normalized: dict[str, int] = field(default_factory=dict)
    dropped: dict[str, int] = field(default_factory=dict)

    def normalize(self, action: str) -> None:
        self.normalized[action] = self.normalized.get(action, 0) + 1

    def drop(self, reason: str) -> None:
        self.dropped[reason] = self.dropped.get(reason, 0) + 1


@dataclass
class WanxiangStats:
    """整份万象词表的统计。"""

    files: list[FileStat] = field(default_factory=list)

    def __str__(self) -> str:
        written = sum(f.written for f in self.files)
        normalized = sum(sum(f.normalized.values()) for f in self.files)
        dropped = sum(sum(f.dropped.values()) for f in self.files)
        return (
            f"{written} rows written from {len(self.files)} files, "
            f"{normalized} weights normalized, {dropped} rows dropped"
        )


def clean_file(path: Path, out_path: Path) -> FileStat:
    """清洗一本词表并写到 out_path；返回统计。

    找不到 YAML 头结束行（`...`）时抛 ValueError：那种文件不是 rime 词表，
    继续猜边界只会产出垃圾。
    """
    path = Path(path)
    name = path.name[: -len(SUFFIX)] if path.name.endswith(SUFFIX) else path.stem
    stat = FileStat(name=name, purpose=PURPOSES.get(name, name))
    lines = path.read_text(encoding="utf-8").split("\n")
    body_start = None
    for index, line in enumerate(lines):
        if line.strip() == HEADER_END:
            body_start = index + 1
            break
    if body_start is None:
        raise ValueError(f"{path}: 找不到 YAML 头结束行 `{HEADER_END}`")

    out: list[str] = lines[:body_start]
    for line in lines[body_start:]:
        if not line.strip() or line.startswith("#"):
            out.append(line)
            continue
        stat.data_lines += 1
        fields = line.split("\t")
        if len(fields) not in (2, 3):
            stat.drop(REASON_MALFORMED)
            continue
        text = fields[0]
        code = fields[1]
        syllables = code.split()
        reason = reject_reason(text, syllables)
        if reason is not None:
            stat.drop(reason)
            continue
        weight, action = normalize_weight(fields[2] if len(fields) == 3 else "")
        if weight is None:
            stat.drop(action or REASON_BAD_WEIGHT)
            continue
        if action is None:
            out.append(line)
        else:
            stat.normalize(action)
            out.append(f"{text}\t{code}\t{weight}")
        stat.written += 1

    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    # 逐字节回写：按 "\n" 切开的行再按 "\n" 合并，行尾与原文一致。
    out_path.write_text("\n".join(out), encoding="utf-8", newline="\n")
    return stat


def write_report(stats: WanxiangStats, report_path: Path) -> None:
    """写 markdown 报告：每本词表的数据行数、清洗动作、丢弃原因与规则说明。"""
    report_path = Path(report_path)
    report_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "# 万象拼音词库清洗报告",
        "",
        f"输入：`rime-wanxiang` 仓库 `dicts/{{{','.join(stat.name for stat in stats.files)}}}.dict.yaml`（取用范围与许可",
        "风险见 `core/assets/licenses/rime-wanxiang/SOURCE.md`）。产物：清洗后的同名副本，",
        "保持上游 YAML 头与 Tab 三列，仅重写异常行、丢弃不可编码行。",
        "",
        "## 逐文件统计",
        "",
        "| 文件 | 用途 | 数据行 | 写入行 | 丢弃行 |",
        "| --- | --- | --- | --- | --- |",
    ]
    for stat in stats.files:
        dropped = sum(stat.dropped.values())
        lines.append(
            f"| {stat.name}{SUFFIX} | {stat.purpose} | {stat.data_lines} | "
            f"{stat.written} | {dropped} |"
        )
    total_dropped = sum(sum(f.dropped.values()) for f in stats.files)
    total_written = sum(f.written for f in stats.files)
    lines += [
        "",
        f"- 写入条目合计：{total_written}",
        f"- 丢弃条目合计：{total_dropped}",
        "",
        "## 清洗动作（保留该行，只改权重列）",
        "",
        "| 动作 | 含义 | 行数 |",
        "| --- | --- | --- |",
    ]
    normalized_labels = {
        NORMALIZED_SUFFIX: "权重带 `N` / `s` 尾缀 → 只保留数字部分",
        NORMALIZED_MISSING: "缺权重列 → 补 `0`（无上游先验，`count` 阶段重算）",
    }
    normalized_counts: dict[str, int] = {}
    for stat in stats.files:
        for action, count in stat.normalized.items():
            normalized_counts[action] = normalized_counts.get(action, 0) + count
    for action in (NORMALIZED_SUFFIX, NORMALIZED_MISSING):
        count = normalized_counts.get(action, 0)
        lines.append(f"| {action} | {normalized_labels[action]} | {count} |")
    lines.append(f"| 合计 | | {sum(normalized_counts.values())} |")

    lines += [
        "",
        "## 丢弃的条目",
        "",
        "| 原因 | 含义 | 行数 |",
        "| --- | --- | --- |",
    ]
    dropped_labels = {
        REASON_NON_HAN: "文本含非汉字字符（`·`、`〇`、阿拉伯数字等），.lx 键空间无法编码",
        REASON_WHITESPACE: "文本含空白字符",
        REASON_TOO_LONG: f"音节数超过 {MAX_SYLLABLES}（与 crates/dict/src/record.rs 一致）",
        REASON_BAD_WEIGHT: "权重既非纯数字也无 `N` / `s` 尾缀，语义未知，不猜数字",
        REASON_MALFORMED: "列数不是 2/3，或文本 / 读音为空",
    }
    dropped_counts: dict[str, int] = {}
    for stat in stats.files:
        for reason, count in stat.dropped.items():
            dropped_counts[reason] = dropped_counts.get(reason, 0) + count
    for reason, count in sorted(dropped_counts.items(), key=lambda kv: (-kv[1], kv[0])):
        lines.append(f"| {reason} | {dropped_labels.get(reason, reason)} | {count} |")
    lines.append(f"| 合计 | | {sum(dropped_counts.values())} |")

    lines += [
        "",
        "## 逐文件明细",
        "",
    ]
    for stat in stats.files:
        lines.append(f"### {stat.name}{SUFFIX}")
        lines.append("")
        if not stat.normalized and not stat.dropped:
            lines += ["未发现异常行，逐字节原样复制。", ""]
            continue
        lines += ["| 类别 | 项目 | 行数 |", "| --- | --- | --- |"]
        for action, count in sorted(stat.normalized.items()):
            lines.append(f"| 清洗 | {action} | {count} |")
        for reason, count in sorted(stat.dropped.items()):
            lines.append(f"| 丢弃 | {reason} | {count} |")
        lines.append("")

    lines += [
        "## 规则来源",
        "",
        "- 权重必须是十进制整数：`core/tools/lx-build/src/rime.rs` 对权重列 `field.parse()`，",
        "  失败即 `bad weight \\`{field}\\`` 中止整个文件。",
        "- 音节上限 8：`crates/dict/src/record.rs` 的 `MAX_SYLLABLES`。",
        "- 汉字判定：`corpus/lexicon/common.py` 的 `is_han`（含扩展 A-G，不含 U+3007 / U+00B7）。",
        "- 不做去重、不排序、不改读音列：这些是 `import-rime` / `merge-vocab` 的职责。",
    ]
    report_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def convert(
    raw_dir: Path,
    out_dir: Path,
    report_path: Path | None = None,
    names: tuple[str, ...] = FILE_NAMES,
) -> WanxiangStats:
    """清洗一组白名单词表到 out_dir，可选写报告；缺文件时抛 FileNotFoundError。"""
    if names not in FILE_SETS.values():
        raise ValueError(f"not a whitelisted rime-wanxiang dict set: {names}")
    missing = missing_files(raw_dir, names)
    if missing:
        raise FileNotFoundError(f"missing rime-wanxiang dicts: {', '.join(missing)}")
    out_dir = Path(out_dir)
    stats = WanxiangStats()
    for path in find_files(raw_dir, names):
        stats.files.append(clean_file(path, out_dir / path.name))
    if report_path is not None:
        write_report(stats, report_path)
    return stats
