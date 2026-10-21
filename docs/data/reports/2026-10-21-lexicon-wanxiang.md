> 副本：`core/data/generated/report-lexicon-wanxiang.md`（`make lexicon-wanxiang` 产出，2026-10-21 全量构建）。
> 上游 `rime-wanxiang` @ `242d79e8a04a4c42d348213bcb1ee6589dd4b8bf`（tag `v18.1.4`）。

# 万象拼音词库清洗报告

输入：`rime-wanxiang` 仓库 `dicts/{zi,jichu,diming}.dict.yaml`（取用范围与许可
风险见 `core/assets/licenses/rime-wanxiang/SOURCE.md`）。产物：清洗后的同名副本，
保持上游 YAML 头与 Tab 三列，仅重写异常行、丢弃不可编码行。

## 逐文件统计

| 文件 | 用途 | 数据行 | 写入行 | 丢弃行 |
| --- | --- | --- | --- | --- |
| zi.dict.yaml | 单字表（同时作为 import-rime --char-table） | 51050 | 51049 | 1 |
| jichu.dict.yaml | 基础词组表（主要词量来源） | 1493569 | 1493340 | 229 |
| diming.dict.yaml | 地名表（专名补充） | 89419 | 88215 | 1204 |

- 写入条目合计：1632604
- 丢弃条目合计：1434

## 清洗动作（保留该行，只改权重列）

| 动作 | 含义 | 行数 |
| --- | --- | --- |
| weight-suffix | 权重带 `N` / `s` 尾缀 → 只保留数字部分 | 14 |
| weight-missing | 缺权重列 → 补 `0`（无上游先验，`count` 阶段重算） | 15 |
| 合计 | | 29 |

## 丢弃的条目

| 原因 | 含义 | 行数 |
| --- | --- | --- |
| too-long | 音节数超过 8（与 crates/dict/src/record.rs 一致） | 1428 |
| non-han | 文本含非汉字字符（`·`、`〇`、阿拉伯数字等），.lx 键空间无法编码 | 6 |
| 合计 | | 1434 |

## 逐文件明细

### zi.dict.yaml

| 类别 | 项目 | 行数 |
| --- | --- | --- |
| 丢弃 | non-han | 1 |

### jichu.dict.yaml

| 类别 | 项目 | 行数 |
| --- | --- | --- |
| 清洗 | weight-missing | 12 |
| 清洗 | weight-suffix | 14 |
| 丢弃 | non-han | 3 |
| 丢弃 | too-long | 226 |

### diming.dict.yaml

| 类别 | 项目 | 行数 |
| --- | --- | --- |
| 清洗 | weight-missing | 3 |
| 丢弃 | non-han | 2 |
| 丢弃 | too-long | 1202 |

## 规则来源

- 权重必须是十进制整数：`core/tools/lx-build/src/rime.rs` 对权重列 `field.parse()`，
  失败即 `bad weight \`{field}\`` 中止整个文件。
- 音节上限 8：`crates/dict/src/record.rs` 的 `MAX_SYLLABLES`。
- 汉字判定：`corpus/lexicon/common.py` 的 `is_han`（含扩展 A-G，不含 U+3007 / U+00B7）。
- 不做去重、不排序、不改读音列：这些是 `import-rime` / `merge-vocab` 的职责。
