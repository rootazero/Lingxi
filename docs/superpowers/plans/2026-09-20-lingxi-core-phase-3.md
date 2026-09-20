# 灵犀核心引擎 计划 3（分期 3：整句转换、评测、主读音平局修正）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 引擎能把按键序列转换成整句（词图 + 束搜索 Viterbi，接入 `lingxi-lm`）、按 §7.3 分层组装候选、完成上屏状态机与联想；`lingxi eval` 在 `heldout-wiki` / `heldout-lccc` / `hand-200` 三个集合上跑出基线报告；`lx-build` 用 kMandarin 主读音修正「并列最高先验」并重建数据；对比两种剪枝定 `Makefile` 参数。

**Architecture:** `lingxi-engine` 新增 `scorer`（一处定义的转移分）、`lattice`（节点按键偏移 0..=n；节点 j 只由 `keys[..j]` 与首词上下文决定，追加键只算新节点，退格弹节点，上下文变化整体重放；每节点按末词合并后留 8 条可延伸路径，末尾半音节路径单独保留只供输出）、`candidates`（整句在前、前缀词分「全精确音节」两层、按文本去重）、`composition`（已上屏段 + 剩余键的纯数据）与 `explain`；`engine.rs` 只做事件分发。`lingxi-cli` 加 `eval`（逐键喂、计时、按位置算字准确率、markdown 报告）与 `query --explain/--tune`。`lx-build` 加 `primary.rs`：并列最高先验的读音集合按 kMandarin 主读音匹配位数打破平局（唯一最大者拿 0.8），`import-rime --primary` 接入，`Makefile` 重建 `base.lx` 与留出集。

**Tech Stack:** Rust 1.96.0（edition 2024）；引擎 crate 零新依赖；`lingxi-cli` 仍只有 clap 4（不引入日期库，日期由 `Makefile` 放进文件名）；`lx-build` 沿用 clap/rayon/foldhash；GNU make。

**Spec:** `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`（`373cab7`；本计划覆盖 §4 评测指标的度量方法、§7.1–7.5 全部「2026-09-20 修订（计划 3）」处、§9.2 主读音平局修正、§10 `eval` 错误处理、§11.1 引擎测试与固定件、§11.2 评测、§12 分期 3、附录 B 新增两行）

## Global Constraints

- Rust stable 1.96.0，edition 2024，`rust-toolchain.toml` 钉版本；许可 `MIT OR Apache-2.0`。
- 引擎 crate（lingxi-format / pinyin / dict / lm / engine）不调用系统 API、不联网；文件 I/O 只在加载与落盘入口。本计划引擎侧**零新依赖**（`lingxi-engine` 的 `Cargo.toml` 只加 feature `testkit` 与自身 dev-dependency）。
- 热路径依赖白名单：`memmap2`、`zerocopy`、`thiserror`、`foldhash`、`log`。`serde` 只准在 `tools/` 与 `lingxi-cli`（本计划不引入）；`tokio` 不进引擎；`rayon` 只准在 `tools/`。
- `unsafe` 只允许在 `lingxi-format`；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 `unwrap`/`expect`（clippy `unwrap_used`、`expect_used` 拒绝）；测试模块用 `#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]`；集成测试文件与 `testkit.rs` 顶部 `#![allow(clippy::unwrap_used, clippy::expect_used)]`。
- 文件 200–400 行、上限 800；函数 50 行内；嵌套 ≤ 4 层。
- 引擎对外接口按值返回新对象；**按键处理永不 panic、永不返回错误**（切片一律 `get(..)`，索引来自磁盘或计算结果时不信任）。
- 覆盖率 ≥ 80%（`cargo llvm-cov --workspace --fail-under-lines 80`）。
- 不引入 GPL 代码；GPL 数据只经 `lx-build import-rime` 运行时读取。**测试固定件、样例、注释、`--report` 输出不得含 rime-ice 词条**；含 rime 文本的样例只进 `--samples` 文件。`assets/eval/hand-200.tsv` 的句子必须原创，不抄 LCCC / 维基 / rime。
- 数据文件不入库：`data/` 与 `*.lx` 已 gitignore（`assets/**/*.lx` 例外，本计划不往 `assets/` 放 `.lx`）。入库的新数据只有 `assets/sample/sample-bigram.tsv`、`assets/eval/hand-200.tsv`、`crates/lingxi-cli/tests/fixtures/eval-sample.tsv`、`docs/eval/*.md`、`docs/data/reports/*.md`。
- 提交信息 `<type>: <description>`，type ∈ feat/fix/refactor/docs/test/chore/perf/ci；**不加任何署名行**。每个任务结束前 `cargo fmt --all` 与 `cargo clippy --all-targets --all-features -- -D warnings` 必须干净。
- 所有命令在仓库根 `/Volumes/TBU/Workspace/Resonance/lingxi-core` 执行（执行时先用 superpowers:using-git-worktrees 建 `plan-3-phase-3` 工作树；`data/` 是 gitignore 的，工作树里没有——Task 3、16、17、18 需要真实数据，用 `DATA=/Volumes/TBU/Workspace/Resonance/lingxi-core/data make …` 指向主检出的 `data/`，或在主检出上跑这几个任务）。
- 真实数据任务（Task 3 重建 ≈ 20 分钟、Task 17 六份报告、Task 18 两个变体）耗时长，用 `--release`；CI 不跑它们。

---

## 文件结构

```
lingxi-core/
├── Makefile                                   vocab 加 --primary；eval / hand-keys 目标；BASE_NAME、PACK_FLAGS、DATE 变量
├── assets/
│   ├── sample/sample-bigram.tsv               新：样例语言模型固定件（prev \t next \t logp，<s> 句首）
│   └── eval/hand-200.tsv                      新：200 句原创手机输入评测集（句子、全拼、小鹤；# 注释）
├── crates/lingxi-engine/
│   ├── Cargo.toml                             [features] testkit = []；[dev-dependencies] 自身开 testkit
│   └── src/
│       ├── lib.rs                             注册新模块、re-export Explain/ArcTrace
│       ├── constants.rs                       补 BEAM_WIDTH、SPAN_CANDIDATES、ABBREV_SPAN_CANDIDATES、BACKOFF_PENALTY、PLACEHOLDER_SCORE、SENTENCE_ALTERNATIVES、EXPLAIN_LOSERS
│       ├── config.rs                          EngineConfig 全部字段 + set(name, value) + TUNABLES
│       ├── error.rs                           UnknownTunable / BadTunable
│       ├── scorer.rs                          新：Context、Scorer::transition / breakdown
│       ├── lattice/mod.rs                     新：Lattice { nodes, ctx }：push_key / pop_key / rebuild / best_traces
│       ├── lattice/arcs.rs                    新：Arc、arcs_into(end)、placeholder、top_words、is_tail_half
│       ├── lattice/beam.rs                    新：PartialPath、Node（paths / tail 两束、末词合并）
│       ├── candidates/mod.rs                  注册 sentence / prefix / assemble
│       ├── candidates/sentence.rs             新：Sentence、Bound、sentences()
│       ├── candidates/prefix.rs               重写：Ranked 去 bounds、加 exact/score、按转移分排序
│       ├── candidates/assemble.rs             新：assemble() → Vec<Candidate>
│       ├── composition.rs                     新：Segment、Composition、Push
│       ├── preedit.rs                         重写：build_preedit(&Composition, Option<&Sentence>)
│       ├── explain.rs                         新：Explain、ArcTrace、explain()
│       ├── testkit.rs                         新（cfg(any(test, feature = "testkit"))）：样例词库 + 语言模型固定件
│       ├── engine.rs                          重写：状态机、commit、predictions、explain
│       └── dag.rs                             不变
│   └── tests/
│       ├── golden.rs                          重写：含语言模型的整句/上屏/联想黄金用例
│       ├── engine_prop.rs                     扩事件流与不变量
│       └── lattice_prop.rs                    新：push/pop 与 rebuild 一致
├── crates/lingxi-pinyin/src/scheme.rs         删除 placeholder_len 与其测试
├── crates/lingxi-cli/
│   ├── Cargo.toml                             [dev-dependencies] lingxi-engine = { workspace = true, features = ["testkit"] }
│   ├── src/main.rs                            Query 加 --tune/--explain；新 Eval 子命令
│   ├── src/tune.rs                            新：apply(config, &["k=v"]) 
│   ├── src/commands/query.rs                  加 --tune、--explain 渲染
│   ├── src/commands/eval/mod.rs               新：run()
│   ├── src/commands/eval/set.rs               新：parse_set()
│   ├── src/commands/eval/metrics.rs           新：Stats、char_matches、分桶、百分位
│   ├── src/commands/eval/report.rs            新：render() / summary()
│   └── tests/cli.rs、tests/fixtures/eval-sample.tsv
├── tools/lx-build/
│   ├── src/main.rs                            mod primary
│   ├── src/primary.rs                         新：Primaries、break_ties、TieStats
│   ├── src/seed.rs                            load_primaries 迁到 primary.rs
│   ├── src/commands/import_rime.rs            --primary / --primary-share；Tables.primaries；finish 接 break_ties
│   ├── src/commands/keys.rs                   输出 ties-kept
│   ├── src/report.rs                          render_import_report 加 primary tie-break 段；render_dropped_samples 加 kept ties
│   └── tests/cli.rs                           import_rime_primary_breaks_ties、keys_reports_kept_ties
├── docs/data/reports/<日期>-base-primary.md   重建报告
├── docs/eval/<日期>-{wiki,lccc,hand-200}-{quanpin,xiaohe}.md、<日期>-baseline.md、<日期>-pruning.md
├── README.md、CLAUDE.md、docs/data/base-lx-recipe.md   命令与数字同步
```

**核心数据流（一次按键）**：`Engine::handle(Char)` → `Composition::push_key` → `Lattice::push_key(&base, &config, keys)`（`arcs_into(end)` 对每个起点 `paths_from(keys[..end], i)` 取 `key_end == end` 的路径查词 → 对每条弧、前驱节点 `paths` 里每条路径 `Scorer::transition` → `Node::from_candidates` 末词合并取前 8） → `Engine::frame()`（`sentences()` 回溯终点最优路径 → `rank()` 前缀词 → `assemble()` → `build_preedit()`）。

**「末尾半音节」（tail）规则——实现者必须理解**：全拼的 `edges_at` 只在「该边正好结束于 `keys.len()`」或「文本是声母」时才产出区间边（`quanpin.rs::push_edges`），双拼的单键边只在最后一键产出。所以在前缀 `keys[..j]` 上算出的落在 j 的弧里，有一类只在 j 是末尾时合法（例如 `xia` → 想/先/线 的区间、双拼末尾单键 `d`）。这类弧标 `tail = true`：它们进入节点 j 的 `tail` 束，**只用于 j 是当前末节点时的输出**，永远不作为后续弧的前驱。可延伸的路径在 `paths` 束。占位弧只在「落在 j 的可延伸弧为空」时加，从 `j-1` 的 `paths` 出发，保证每个节点的 `paths` 非空（归纳：节点 0 有虚根）。

---

### Task 1: `lx-build` 主读音表与平局修正（`primary.rs`）

**Files:**
- Create: `tools/lx-build/src/primary.rs`
- Modify: `tools/lx-build/src/main.rs`（`mod primary;`）
- Modify: `tools/lx-build/src/seed.rs`（删 `load_primaries`，改用 `Primaries::load`）

**Interfaces:**
- Consumes: `crate::infer::{SkippedLines, is_blank_or_comment, parse_codepoint_line}`（已有，`pub(crate)`/`pub`）、`crate::vocab::{VocabEntry, syllable_names}`、`crate::error::{Result, read_to_string}`、`lingxi_pinyin::syllable_id`。
- Produces: `pub struct Primaries`（`load(&Path) -> Result<(Primaries, usize)>`、`from_pairs(impl IntoIterator<Item = (char, u16)>)`、`get(char) -> Option<u16>`、`len()`、`is_empty()`）；`pub struct TieStats { groups, broken, kept, kept_samples: Vec<String> }`；`pub fn break_ties(entries: &mut [VocabEntry], primaries: &Primaries, share: f32) -> TieStats`；`pub const DEFAULT_SHARE: f32 = 0.8`。Task 2 用这些。

- [ ] **Step 1: 写失败的单元测试**

新建 `tools/lx-build/src/primary.rs`，先只放测试与最小骨架（让 `cargo test` 能编译到测试）：

```rust
//! kMandarin_8105 主读音表，与「并列最高先验」的平局修正。seed（主读音先验）与
//! import-rime（`--primary`）共用；取 `#` 前的声明值，忽略 `->`/`?` 校验标注。
//!
//! 规则（spec §9.2）：一个文本的读音里并列最高先验的集合 T（|T| ≥ 2）才动；T 内每个读音按
//! 「音节与该位汉字主读音相同的位数」打分，唯一最大者拿 T 总质量的 `share`，其余 T 成员均分
//! 剩下的，T 以外的读音不动；无唯一最大者保持平局并计数。
use std::path::Path;

use foldhash::HashMap;
use lingxi_pinyin::syllable_id;

use crate::error::{Result, read_to_string};
use crate::infer::{SkippedLines, is_blank_or_comment, parse_codepoint_line};
use crate::vocab::{VocabEntry, syllable_names};

pub const DEFAULT_SHARE: f32 = 0.8;
const MAX_KEPT_SAMPLES: usize = 20;
const TIE_EPSILON: f32 = 1e-6;

#[derive(Default)]
pub struct Primaries {
    map: HashMap<char, u16>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct TieStats {
    /// 有 ≥ 2 个读音并列最高先验的文本数
    pub groups: usize,
    pub broken: usize,
    pub kept: usize,
    /// 残余平局样例「文本: 读音1 | 读音2」，最多 20 条。可能含 rime 词条，只准进 `--samples`。
    pub kept_samples: Vec<String>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::reading::syllable_ids;

    fn entry(text: &str, pinyin: &str, prior: f32) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: syllable_ids(pinyin).unwrap(),
            weight: 100,
            prior,
            flags: 0,
        }
    }

    fn id(name: &str) -> u16 {
        lingxi_pinyin::syllable_id(name).unwrap()
    }

    fn priors(entries: &[VocabEntry]) -> Vec<f32> {
        entries.iter().map(|e| e.prior).collect()
    }

    #[test]
    fn tie_between_char_readings_goes_to_primary() {
        let mut entries = vec![entry("长", "chang", 0.5), entry("长", "zhang", 0.5)];
        let primaries = Primaries::from_pairs([('长', id("zhang"))]);
        let stats = break_ties(&mut entries, &primaries, 0.8);
        assert_eq!(priors(&entries), vec![0.2, 0.8]);
        assert_eq!(
            stats,
            TieStats {
                groups: 1,
                broken: 1,
                kept: 0,
                kept_samples: vec![]
            }
        );
    }

    #[test]
    fn inferred_word_tie_is_broken_per_char() {
        let mut entries = vec![
            entry("这一天", "zhei yi tian", 0.5),
            entry("这一天", "zhe yi tian", 0.5),
        ];
        let primaries =
            Primaries::from_pairs([('这', id("zhe")), ('一', id("yi")), ('天', id("tian"))]);
        break_ties(&mut entries, &primaries, 0.8);
        assert_eq!(priors(&entries), vec![0.2, 0.8]);
    }

    #[test]
    fn informative_priors_and_single_readings_are_untouched() {
        let mut entries = vec![
            entry("着", "zhe", 0.9),
            entry("着", "zhao", 0.05),
            entry("着", "zhuo", 0.05),
            entry("好", "hao", 1.0),
        ];
        let primaries = Primaries::from_pairs([('着', id("zhuo")), ('好', id("hao"))]);
        let stats = break_ties(&mut entries, &primaries, 0.8);
        assert_eq!(priors(&entries), vec![0.9, 0.05, 0.05, 1.0]);
        assert_eq!(stats.groups, 0);
    }

    #[test]
    fn no_unique_winner_keeps_the_tie_and_samples_it() {
        let mut entries = vec![entry("行", "hang", 0.5), entry("行", "xing", 0.5)];
        let stats = break_ties(&mut entries, &Primaries::default(), 0.8);
        assert_eq!(priors(&entries), vec![0.5, 0.5]);
        assert_eq!(stats.groups, 1);
        assert_eq!(stats.kept, 1);
        assert_eq!(stats.kept_samples, vec!["行: hang | xing".to_string()]);
    }

    #[test]
    fn lower_readings_outside_the_tie_keep_their_prior() {
        let mut entries = vec![
            entry("行", "hang", 0.5),
            entry("行", "heng", 0.0),
            entry("行", "xing", 0.5),
        ];
        let primaries = Primaries::from_pairs([('行', id("xing"))]);
        break_ties(&mut entries, &primaries, 0.8);
        let p = priors(&entries);
        assert!((p[0] - 0.2).abs() < 1e-6 && p[1] == 0.0 && (p[2] - 0.8).abs() < 1e-6);
    }

    #[test]
    fn loads_declared_reading_and_ignores_annotations() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("primary.txt");
        std::fs::write(
            &path,
            "# 注释\nU+957F: zhǎng  # 长 -> cháng\nU+4E3A: wèi  # 为 ? -> wéi\nU+0041: xyz\nbad line\n",
        )
        .unwrap();
        let (primaries, unmappable) = Primaries::load(&path).unwrap();
        assert_eq!(primaries.get('长'), Some(id("zhang")));
        assert_eq!(primaries.get('为'), Some(id("wei")));
        assert_eq!(primaries.get('A'), None);
        assert_eq!(unmappable, 1);
        assert_eq!(primaries.len(), 2);
    }
}
```

- [ ] **Step 2: 注册模块并运行，确认编译失败（缺 `break_ties` 等）**

在 `tools/lx-build/src/main.rs` 的 `mod infer;` 后加一行 `mod primary;`。

Run: `cargo test -p lx-build primary:: 2>&1 | tail -20`
Expected: 编译错误 `cannot find function `break_ties``、`no function or associated item named `from_pairs``。

- [ ] **Step 3: 实现 `Primaries` 与 `break_ties`**

在 `primary.rs` 的 `TieStats` 定义之后、`#[cfg(test)]` 之前加入：

```rust
impl Primaries {
    /// 读 kMandarin_8105 格式；返回表与「首读音映射不到音节表」的行数。坏行告警跳过。
    pub fn load(path: &Path) -> Result<(Primaries, usize)> {
        let mut map = HashMap::default();
        let mut unmappable = 0;
        let mut skipped = SkippedLines::new(path);
        for (number, line) in read_to_string(path)?.lines().enumerate() {
            if is_blank_or_comment(line) {
                continue;
            }
            let Some((ch, names)) = parse_codepoint_line(line) else {
                skipped.warn(number + 1);
                continue;
            };
            match names.first().and_then(|n| syllable_id(n)) {
                Some(id) => {
                    map.insert(ch, id);
                }
                None => unmappable += 1,
            }
        }
        skipped.finish();
        Ok((Primaries { map }, unmappable))
    }

    pub fn from_pairs(pairs: impl IntoIterator<Item = (char, u16)>) -> Primaries {
        Primaries {
            map: pairs.into_iter().collect(),
        }
    }

    pub fn get(&self, ch: char) -> Option<u16> {
        self.map.get(&ch).copied()
    }

    pub fn len(&self) -> usize {
        self.map.len()
    }

    pub fn is_empty(&self) -> bool {
        self.map.is_empty()
    }
}

/// 原地改先验。`entries` 应已由 `assign_priors` 赋好先验（同文本之和为 1）；本函数只在并列
/// 最高先验的集合内部重新分配质量，所以之和不变。
pub fn break_ties(entries: &mut [VocabEntry], primaries: &Primaries, share: f32) -> TieStats {
    let mut stats = TieStats::default();
    for group in groups_by_text(entries) {
        let top = group
            .iter()
            .map(|&i| entries[i].prior)
            .fold(f32::MIN, f32::max);
        let tied: Vec<usize> = group
            .iter()
            .copied()
            .filter(|&i| (entries[i].prior - top).abs() < TIE_EPSILON)
            .collect();
        if tied.len() < 2 {
            continue;
        }
        stats.groups += 1;
        let scores: Vec<usize> = tied
            .iter()
            .map(|&i| primary_matches(&entries[i], primaries))
            .collect();
        let best = scores.iter().copied().max().unwrap_or(0);
        if scores.iter().filter(|&&s| s == best).count() != 1 {
            stats.kept += 1;
            if stats.kept_samples.len() < MAX_KEPT_SAMPLES {
                stats.kept_samples.push(sample_line(entries, &tied));
            }
            continue;
        }
        let mass = top * tied.len() as f32;
        let rest = mass * (1.0 - share) / (tied.len() - 1) as f32;
        for (&i, &score) in tied.iter().zip(&scores) {
            entries[i].prior = if score == best { mass * share } else { rest };
        }
        stats.broken += 1;
    }
    stats
}

/// 同文本条目的下标分组，按文本首次出现顺序，保证输出确定。
fn groups_by_text(entries: &[VocabEntry]) -> Vec<Vec<usize>> {
    let mut index: HashMap<&str, usize> = HashMap::default();
    let mut groups: Vec<Vec<usize>> = Vec::new();
    for (i, entry) in entries.iter().enumerate() {
        match index.get(entry.text.as_str()) {
            Some(&g) => groups[g].push(i),
            None => {
                index.insert(entry.text.as_str(), groups.len());
                groups.push(vec![i]);
            }
        }
    }
    groups
}

/// 音节与该位汉字主读音相同的位数；字数与音节数不等的条目按 zip 截断。
fn primary_matches(entry: &VocabEntry, primaries: &Primaries) -> usize {
    entry
        .text
        .chars()
        .zip(&entry.syllables)
        .filter(|(ch, &id)| primaries.get(*ch) == Some(id))
        .count()
}

fn sample_line(entries: &[VocabEntry], tied: &[usize]) -> String {
    let text = tied
        .first()
        .map_or("", |&i| entries[i].text.as_str());
    let readings: Vec<String> = tied
        .iter()
        .map(|&i| syllable_names(&entries[i].syllables))
        .collect();
    format!("{text}: {}", readings.join(" | "))
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lx-build primary:: 2>&1 | tail -15`
Expected: `test result: ok. 6 passed`。

- [ ] **Step 5: 把 `seed.rs` 迁到 `Primaries`**

`tools/lx-build/src/seed.rs`：
1. `use` 行：删掉 `use lingxi_pinyin::syllable_id;` 之外不再需要的项——保留 `syllable_id`（`build_seed` 循环里还在用），把 `use crate::infer::{SkippedLines, is_blank_or_comment, parse_codepoint_line};` 保留（`build_seed` 仍用它们解析 kTGHZ2013），新增 `use crate::primary::Primaries;`。
2. `build_seed` 里 `let primaries = load_primaries(primary, &mut stats)?;` 改为：
```rust
    let (primaries, unmappable) = Primaries::load(primary)?;
    stats.unmappable += unmappable;
```
3. `if let Some(&first) = primaries.get(&ch) {` 改为 `if let Some(first) = primaries.get(ch) {`；`primaries.contains_key(&ch)` 改为 `primaries.get(ch).is_some()`。
4. 删除整个 `fn load_primaries(...)`。`HashMap` 若因此不再使用，删掉 `use foldhash::HashMap;`（`collect_phrase_readings` 可能还在用——以编译器为准）。

Run: `cargo test -p lx-build 2>&1 | tail -5 && cargo clippy -p lx-build --all-targets -- -D warnings`
Expected: 全部通过（seed 的既有测试 `chars_get_primary_prior_and_phrases_share`、`primary_missing_from_reading_list_is_added_in_front` 行为不变），clippy 干净。

- [ ] **Step 6: 提交**

```bash
cargo fmt --all
git add tools/lx-build/src/primary.rs tools/lx-build/src/main.rs tools/lx-build/src/seed.rs
git commit -m "feat(lx-build): 主读音表模块与并列最高先验的平局修正"
```

---

### Task 2: `import-rime --primary` 接入、报告与 `keys` 的 `ties-kept`

**Files:**
- Modify: `tools/lx-build/src/commands/import_rime.rs`（`Options`、`Tables`、`load_tables`、`finish`）
- Modify: `tools/lx-build/src/report.rs`（`render_import_report` 加 tie 段；`render_dropped_samples` 加 kept ties）
- Modify: `tools/lx-build/src/commands/keys.rs`（`count_ties`、输出行）
- Test: `tools/lx-build/tests/cli.rs`

**Interfaces:**
- Consumes: Task 1 的 `Primaries::load`、`break_ties`、`TieStats`、`DEFAULT_SHARE`。
- Produces: CLI `lx-build import-rime --primary <path> [--primary-share 0.8]`；`render_import_report(files: &[(String, FileStats)], ties: Option<&TieStats>) -> String`；`render_dropped_samples(samples: &[String], kept_ties: &[String]) -> String`；`keys::count_ties(vocab: &[VocabEntry]) -> usize`；`keys` 输出 `kept: N, dropped: M, ties-kept: T, wrote …`。

- [ ] **Step 1: 写失败的集成测试**

在 `tools/lx-build/tests/cli.rs` 末尾追加：

```rust
#[test]
fn import_rime_primary_breaks_ties() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let report = dir.path().join("import.md");
    let samples = dir.path().join("samples.md");
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &fixture("mini.dict.yaml"),
        "--char-table",
        &fixture("mini.dict.yaml"),
        "--char-fallback",
        &fixture("chars.txt"),
        "--phrases",
        &fixture("phrases.txt"),
        "--primary",
        &fixture("primary.txt"),
        "--out",
        out.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
        "--samples",
        samples.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    // 长 chang/zhang 权重相同 → 并列 0.5/0.5；primary.txt 说 zhǎng → 0.8/0.2
    assert!(text.contains("长\tzhang\t500\t0.800000\t0\n"), "{text}");
    assert!(text.contains("长\tchang\t500\t0.200000\t0\n"), "{text}");
    // 的 de/di 权重不同 → 不是并列，不动
    assert!(text.contains("的\tde\t9500\t0.989583\t0\n"), "{text}");
    let report_text = std::fs::read_to_string(&report).unwrap();
    assert!(report_text.contains("## primary tie-break"), "{report_text}");
    assert!(report_text.contains("| 1 | 1 | 0 |"), "{report_text}");
    assert!(stdout(&output).contains("primary table: 5 chars"), "{}", stdout(&output));
}

#[test]
fn import_rime_without_primary_keeps_ties() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let report = dir.path().join("import.md");
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &fixture("mini.dict.yaml"),
        "--out",
        out.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(output.status.success());
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("长\tchang\t500\t0.500000\t0\n"), "{text}");
    let report_text = std::fs::read_to_string(&report).unwrap();
    assert!(!report_text.contains("primary tie-break"), "{report_text}");
}

#[test]
fn keys_reports_kept_ties() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let input = dir.path().join("heldout.txt");
    std::fs::write(&input, "你好的\n").unwrap();
    let out = dir.path().join("heldout.tsv");
    let output = lx_build(&[
        "keys",
        "--vocab",
        vocab.to_str().unwrap(),
        "--input",
        input.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(output.status.success());
    // tiny_vocab 里 长 chang/zhang 各 50 → 一组残余平局
    assert!(
        stdout(&output).contains("kept: 1, dropped: 0, ties-kept: 1"),
        "{}",
        stdout(&output)
    );
}
```

`的` 的先验 `0.989583` = 9500 / (9500 + 100)，保留六位小数；若实际输出是 `0.989583` 之外的舍入（例如 `0.989584`），以 `assign_priors` 的既有输出为准改断言，不改实现。

- [ ] **Step 2: 运行确认失败**

Run: `cargo test -p lx-build --test cli import_rime_primary keys_reports 2>&1 | tail -20`
Expected: `import_rime_primary_breaks_ties` 因 `unexpected argument '--primary'` 失败；`keys_reports_kept_ties` 因缺 `ties-kept` 失败；`import_rime_without_primary_keeps_ties` 通过。

- [ ] **Step 3: `import_rime.rs` 接入**

`Options` 末尾加两个字段：

```rust
    /// kMandarin_8105 格式的主读音表：并列最高先验的读音按每字主读音匹配位数打破平局
    #[arg(long)]
    pub primary: Option<PathBuf>,
    /// 平局修正时唯一胜出的读音拿到的份额，其余并列读音均分剩下的
    #[arg(long, default_value_t = crate::primary::DEFAULT_SHARE)]
    pub primary_share: f32,
```

`Tables` 加字段 `pub primaries: Option<Primaries>,`（`use crate::primary::{Primaries, TieStats, break_ties};`）。`load_tables` 在 `Ok(tables)` 前加：

```rust
    if let Some(path) = &options.primary {
        let (primaries, unmappable) = Primaries::load(path)?;
        println!(
            "primary table: {} chars ({unmappable} unmappable)",
            primaries.len()
        );
        tables.primaries = Some(primaries);
    }
```

`run` 改为 `finish(importer, &tables, options.primary_share, &options.out, options.report.as_deref(), options.samples.as_deref())`。`finish` 改签名与实现：

```rust
pub fn finish(
    mut importer: Importer,
    tables: &Tables,
    primary_share: f32,
    out: &Path,
    report: Option<&Path>,
    samples: Option<&Path>,
) -> Result<()> {
    assign_priors(&mut importer.entries);
    let ties: Option<TieStats> = tables
        .primaries
        .as_ref()
        .map(|primaries| break_ties(&mut importer.entries, primaries, primary_share));
    write_vocab(out, &importer.entries)?;
    let md = render_import_report(&importer.files, ties.as_ref());
    if let Some(report) = report {
        write_bytes(report, md.as_bytes())?;
    }
    if let Some(samples_path) = samples {
        let kept = ties.as_ref().map_or(&[][..], |t| t.kept_samples.as_slice());
        write_bytes(
            samples_path,
            render_dropped_samples(&importer.samples, kept).as_bytes(),
        )?;
    }
    println!(
        "wrote {} entries to {}",
        importer.entries.len(),
        out.display()
    );
    print!("{md}");
    Ok(())
}
```

用 `grep -rn "finish(" tools/lx-build/src` 找其他调用方（`import_tsv.rs` 目前不调用 `finish`；若有，按新签名传 `&Tables::default(), DEFAULT_SHARE`）。

- [ ] **Step 4: `report.rs` 的两处渲染**

`render_import_report` 签名改为 `pub fn render_import_report(files: &[(String, FileStats)], ties: Option<&TieStats>) -> String`（`use crate::primary::TieStats;`），在函数 `out` 返回前加：

```rust
    if let Some(t) = ties {
        out.push_str("\n## primary tie-break\n\n");
        out.push_str("| tied texts | broken | kept |\n|---:|---:|---:|\n");
        out.push_str(&format!("| {} | {} | {} |\n", t.groups, t.broken, t.kept));
        out.push_str(
            "\n规则：只动并列最高先验的读音集合，唯一主读音匹配最多者拿 share，其余均分；残余平局样例见 --samples。\n",
        );
    }
```

`render_dropped_samples` 改为 `pub fn render_dropped_samples(samples: &[String], kept_ties: &[String]) -> String`，末尾追加：

```rust
    if !kept_ties.is_empty() {
        out.push_str("\n## kept ties (no unique primary match)\n\n");
        for sample in kept_ties {
            out.push_str(&format!("- {sample}\n"));
        }
    }
```

`report.rs` 里既有的单元测试若直接调用这两个函数，补上新参数（`None` / `&[]`）。

- [ ] **Step 5: `keys.rs` 输出残余平局数**

在 `best_readings` 之后加：

```rust
/// 最高先验并列（差 < 1e-6）的文本数——`best_readings` 对这些文本取先出现的读音。
pub fn count_ties(vocab: &[VocabEntry]) -> usize {
    let mut top: HashMap<&str, (f32, usize)> = HashMap::default();
    for entry in vocab {
        let slot = top.entry(entry.text.as_str()).or_insert((f32::MIN, 0));
        if entry.prior > slot.0 + 1e-6 {
            *slot = (entry.prior, 1);
        } else if (entry.prior - slot.0).abs() <= 1e-6 {
            slot.1 += 1;
        }
    }
    top.values().filter(|(_, n)| *n >= 2).count()
}
```

`run` 里 `let best = best_readings(&vocab);` 后加 `let ties = count_ties(&vocab);`，最后的 `println!` 改为：

```rust
    println!(
        "kept: {kept}, dropped: {dropped}, ties-kept: {ties}, wrote {}",
        options.out.display()
    );
```

既有测试 `keys_adds_quanpin_and_xiaohe_columns` 断言 `contains("kept: 2, dropped: 2")` 仍成立（前缀匹配）。

- [ ] **Step 6: 跑全部 lx-build 测试与 clippy**

Run: `cargo test -p lx-build 2>&1 | tail -5 && cargo clippy -p lx-build --all-targets -- -D warnings`
Expected: 全部通过，含 Step 1 的三个新测试；clippy 干净。

- [ ] **Step 7: 提交**

```bash
cargo fmt --all
git add tools/lx-build
git commit -m "feat(lx-build): import-rime --primary 平局修正接入报告，keys 输出残余平局数"
```

---

### Task 3: `Makefile` 加 `--primary`，重建数据，写重建报告

**Files:**
- Modify: `Makefile`（`vocab` 目标）
- Create: `docs/data/reports/<日期>-base-primary.md`
- Modify: `README.md`（数字表）、`docs/data/base-lx-recipe.md`（配方加 `--primary`）

**Interfaces:**
- Consumes: Task 2 的 CLI。
- Produces: 重建后的 `data/generated/vocab-base.tsv`、`data/out/base.lx`、`data/corpus/heldout-{wiki,lccc}.tsv`（Task 16–18 的输入）。`seed.lx` 不受影响（seed 本来就用主读音先验）。

- [ ] **Step 1: 记录重建前的基线摘要，供事后对比**

```bash
mkdir -p /tmp/plan3-before
md5 -q data/generated/counts/base/unigram.tsv data/generated/counts/base/bigram.tsv > /tmp/plan3-before/counts.md5
wc -c data/out/base.lx data/out/seed.lx > /tmp/plan3-before/sizes.txt
grep -P "^这\t|^地\t|^得\t|^长\t|^行\t" data/generated/vocab-base.tsv > /tmp/plan3-before/chars.tsv
grep -c "zhei" data/corpus/heldout-wiki.tsv > /tmp/plan3-before/zhei-lines.txt
cat /tmp/plan3-before/*
```

- [ ] **Step 2: 改 `Makefile`**

`vocab` 目标里 `import-rime` 的参数，在 `--phrases $(PHR)/pinyin.txt \` 之后加一行：

```make
	  --primary $(PYD)/kMandarin_8105.txt \
```

（`import-seed` 已有 `--primary`，不动。）

- [ ] **Step 3: 重建**

Run: `time make all 2>&1 | tee /tmp/plan3-rebuild.log | tail -40`
Expected（≈20 分钟）：`download` 全部 `skip`；`import-rime` 打印 `primary table: 8105 chars (…)` 与 `## primary tie-break` 表（tied texts ≈ 11,969，broken 占绝大多数）；`check` 通过（`seed.lx ≤ 8MB`，`base.lx ≤ 60 MiB`）；`keys` 两行各打印 `ties-kept: N`。

- [ ] **Step 4: 核对**

```bash
grep -P "^这\t|^地\t|^得\t|^长\t|^行\t" data/generated/vocab-base.tsv
# 期望：这 zhe 0.8 / zhei 0.2；地 di 0.8 / de 0.2；得 de 0.8 / dei 0.2；长 zhang 0.8 / chang 0.2；行 xing 0.8 / hang 0.2 / heng 0
md5 -q data/generated/counts/base/unigram.tsv data/generated/counts/base/bigram.tsv | diff - /tmp/plan3-before/counts.md5 && echo "counts unchanged"
# 期望：一致（count 不用先验）。不一致就停下来查原因，写进报告，不要带着疑问继续。
grep -c "zhei" data/corpus/heldout-wiki.tsv   # 期望远小于重建前（只剩真读 zhèi 的词，如「这一天」被短语表覆盖的除外）
wc -c data/out/base.lx data/out/seed.lx       # seed 字节数应与重建前完全相同
cargo run --release -q -p lingxi-cli -- query zhe --dict data/out/base.lx --limit 3
cargo run --release -q -p lx-build -- report data/out/base.lx --word 这 --top 5
```

- [ ] **Step 5: 写重建报告与同步文档**

新建 `docs/data/reports/$(date +%F)-base-primary.md`，内容按以下模板填真实数字（不留空）：

```markdown
# base 重建报告：主读音平局修正（`import-rime --primary`）

- 日期：<date>；命令：`make all`；耗时：<time 输出>
- 变更：`vocab` 目标加 `--primary data/raw/pinyin-data/kMandarin_8105.txt`（份额 0.8，只动并列最高先验的读音集合）

## import-rime 平局统计

| tied texts | broken | kept |
|---:|---:|---:|
| <n> | <n> | <n> |

残余平局样例（来自 `data/generated/import-base-samples.md`，不含在本报告；此处只写数量）。

## 先验变化抽样

| 文本 | 重建前 | 重建后 |
|---|---|---|
| 这 | zhei 0.5 / zhe 0.5 | zhe 0.8 / zhei 0.2 |
| 地 | … | … |
| 得 | … | … |
| 长 | … | … |（kMandarin 声明 zhǎng，标注「-> cháng 待验证」，照声明）
| 行 | … | … |

## 产物

| 文件 | 重建前字节 | 重建后字节 | build_id |
|---|---:|---:|---|
| base.lx | 61,013,464 | <n> | <id> |
| seed.lx | 6,814,344 | <n>（应相同） | <id> |

counts 目录 md5 重建前后一致：是/否（否则写原因）。

## 留出集

| 集合 | kept | dropped | ties-kept | 含 `zhei` 的行（前/后） |
|---|---:|---:|---:|---|

## 探针

`lx-build report data/out/base.lx --word 这 --top 5` 与 `lingxi query zhe --limit 3` 的输出原样贴此。
```

`README.md` 的产物数字表更新 `base.lx` 字节数（seed 不变）；`docs/data/base-lx-recipe.md` 的 `import-rime` 配方段加 `--primary` 一行并写明规则一句话。

- [ ] **Step 6: 提交**

```bash
git add Makefile README.md docs/data/base-lx-recipe.md docs/data/reports/
git commit -m "chore(data): vocab 导入接入主读音平局修正并重建 base.lx 与留出集"
```

---

### Task 4: 引擎常数、`EngineConfig` 全字段与 `set`

**Files:**
- Modify: `crates/lingxi-engine/src/constants.rs`
- Modify: `crates/lingxi-engine/src/config.rs`
- Modify: `crates/lingxi-engine/src/error.rs`

**Interfaces:**
- Produces: `constants::{MAX_KEYS, MAX_CANDIDATES, MAX_PATHS_PER_START, MAX_WORD_SYLLABLES, BEAM_WIDTH, SPAN_CANDIDATES, ABBREV_SPAN_CANDIDATES, BACKOFF_PENALTY, PLACEHOLDER_SCORE, SENTENCE_ALTERNATIVES, EXPLAIN_LOSERS}`；`EngineConfig { scheme, max_keys, max_candidates, max_paths_per_start, max_word_syllables, beam_width, span_candidates, abbrev_span_candidates, backoff_penalty, placeholder_score }`（`Clone, Copy, Debug, PartialEq`，**不再 `Eq`**）；`EngineConfig::set(&mut self, name: &str, value: &str) -> Result<(), Error>`；`config::TUNABLES: &str`；`Error::UnknownTunable { name: String, valid: &'static str }`、`Error::BadTunable { name: String, value: String }`。后续所有任务读这些字段。

- [ ] **Step 1: 写失败的测试**

`config.rs` 的 `mod tests` 替换为：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_follow_constants() {
        let config = EngineConfig::default();
        assert_eq!(config.scheme, InputScheme::QuanPin);
        assert_eq!(config.max_keys, 48);
        assert_eq!(config.max_candidates, 64);
        assert_eq!(config.max_paths_per_start, 64);
        assert_eq!(config.max_word_syllables, 8);
        assert_eq!(config.beam_width, 8);
        assert_eq!(config.span_candidates, 6);
        assert_eq!(config.abbrev_span_candidates, 20);
        assert_eq!(config.backoff_penalty, -4.0);
        assert_eq!(config.placeholder_score, -30.0);
    }

    #[test]
    fn set_updates_counts_and_scores() {
        let mut config = EngineConfig::default();
        config.set("beam_width", "3").unwrap();
        config.set("backoff_penalty", "-2.5").unwrap();
        config.set("max_word_syllables", "4").unwrap();
        assert_eq!(config.beam_width, 3);
        assert_eq!(config.backoff_penalty, -2.5);
        assert_eq!(config.max_word_syllables, 4);
    }

    #[test]
    fn set_rejects_unknown_zero_overflow_and_nan() {
        let mut config = EngineConfig::default();
        assert!(matches!(
            config.set("nope", "1"),
            Err(Error::UnknownTunable { .. })
        ));
        assert!(matches!(
            config.set("beam_width", "0"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("max_word_syllables", "9"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("placeholder_score", "nan"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("span_candidates", "x"),
            Err(Error::BadTunable { .. })
        ));
        assert_eq!(config, EngineConfig::default());
        let message = config.set("nope", "1").unwrap_err().to_string();
        assert!(message.contains("beam_width"), "{message}");
    }
}
```

- [ ] **Step 2: 运行确认失败**

Run: `cargo test -p lingxi-engine config:: 2>&1 | tail -15`
Expected: 编译错误（无 `beam_width` 字段、无 `set`）。

- [ ] **Step 3: 实现**

`constants.rs` 整体替换为：

```rust
//! 可调常数的默认值（spec 附录 B）。运行时值在 `EngineConfig`，CLI `--tune 名=值` 可覆盖。
pub const MAX_KEYS: usize = 48;
pub const MAX_CANDIDATES: usize = 64;
pub const MAX_PATHS_PER_START: usize = 64;
pub const MAX_WORD_SYLLABLES: usize = 8;
/// 每节点保留的可延伸路径数（末尾半音节路径另计同样数量）。
pub const BEAM_WIDTH: usize = 8;
/// 全精确音节格子取前几个词 / 含区间音节（简拼、半音节）的格子取前几个词。
pub const SPAN_CANDIDATES: usize = 6;
pub const ABBREV_SPAN_CANDIDATES: usize = 20;
/// bigram 未命中时：一元对数概率 + 此惩罚（奈特）。
pub const BACKOFF_PENALTY: f32 = -4.0;
/// 占位弧（无法解释的一个按键）的分。
pub const PLACEHOLDER_SCORE: f32 = -30.0;
/// 终点保留的整句备选条数 K（第 1 条进候选，其余给 explain / SentenceScorer）。
pub const SENTENCE_ALTERNATIVES: usize = 3;
/// `explain` 列出的落选整句条数。
pub const EXPLAIN_LOSERS: usize = 5;
```

`error.rs` 加两个变体：

```rust
    #[error("unknown tunable `{name}`; valid names: {valid}")]
    UnknownTunable { name: String, valid: &'static str },
    #[error("bad value `{value}` for tunable `{name}`")]
    BadTunable { name: String, value: String },
```

`config.rs`（测试模块之上）整体替换为：

```rust
//! 运行时可调常数。默认值来自 `constants.rs`；`set` 承接 CLI `--tune 名=值`。
use lingxi_pinyin::InputScheme;

use crate::constants::{
    ABBREV_SPAN_CANDIDATES, BACKOFF_PENALTY, BEAM_WIDTH, MAX_CANDIDATES, MAX_KEYS,
    MAX_PATHS_PER_START, MAX_WORD_SYLLABLES, PLACEHOLDER_SCORE, SPAN_CANDIDATES,
};
use crate::error::Error;

/// `set` 接受的名字，报错时原样列出。
pub const TUNABLES: &str = "max_keys, max_candidates, max_paths_per_start, max_word_syllables, beam_width, span_candidates, abbrev_span_candidates, backoff_penalty, placeholder_score";

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EngineConfig {
    pub scheme: InputScheme,
    pub max_keys: usize,
    pub max_candidates: usize,
    pub max_paths_per_start: usize,
    pub max_word_syllables: usize,
    pub beam_width: usize,
    pub span_candidates: usize,
    pub abbrev_span_candidates: usize,
    pub backoff_penalty: f32,
    pub placeholder_score: f32,
}

impl EngineConfig {
    pub fn new(scheme: InputScheme) -> EngineConfig {
        EngineConfig {
            scheme,
            max_keys: MAX_KEYS,
            max_candidates: MAX_CANDIDATES,
            max_paths_per_start: MAX_PATHS_PER_START,
            max_word_syllables: MAX_WORD_SYLLABLES,
            beam_width: BEAM_WIDTH,
            span_candidates: SPAN_CANDIDATES,
            abbrev_span_candidates: ABBREV_SPAN_CANDIDATES,
            backoff_penalty: BACKOFF_PENALTY,
            placeholder_score: PLACEHOLDER_SCORE,
        }
    }

    /// 计数项必须 ≥ 1（`max_word_syllables` 还 ≤ 8），分数项必须有限；名字未知报错并列出合法名。
    pub fn set(&mut self, name: &str, value: &str) -> Result<(), Error> {
        match name {
            "max_keys" => self.max_keys = parse_count(name, value, usize::MAX)?,
            "max_candidates" => self.max_candidates = parse_count(name, value, usize::MAX)?,
            "max_paths_per_start" => {
                self.max_paths_per_start = parse_count(name, value, usize::MAX)?;
            }
            "max_word_syllables" => {
                self.max_word_syllables = parse_count(name, value, MAX_WORD_SYLLABLES)?;
            }
            "beam_width" => self.beam_width = parse_count(name, value, usize::MAX)?,
            "span_candidates" => self.span_candidates = parse_count(name, value, usize::MAX)?,
            "abbrev_span_candidates" => {
                self.abbrev_span_candidates = parse_count(name, value, usize::MAX)?;
            }
            "backoff_penalty" => self.backoff_penalty = parse_score(name, value)?,
            "placeholder_score" => self.placeholder_score = parse_score(name, value)?,
            _ => {
                return Err(Error::UnknownTunable {
                    name: name.to_string(),
                    valid: TUNABLES,
                });
            }
        }
        Ok(())
    }
}

impl Default for EngineConfig {
    fn default() -> Self {
        EngineConfig::new(InputScheme::QuanPin)
    }
}

fn bad(name: &str, value: &str) -> Error {
    Error::BadTunable {
        name: name.to_string(),
        value: value.to_string(),
    }
}

fn parse_count(name: &str, value: &str, max: usize) -> Result<usize, Error> {
    value
        .parse::<usize>()
        .ok()
        .filter(|&v| (1..=max).contains(&v))
        .ok_or_else(|| bad(name, value))
}

fn parse_score(name: &str, value: &str) -> Result<f32, Error> {
    value
        .parse::<f32>()
        .ok()
        .filter(|v| v.is_finite())
        .ok_or_else(|| bad(name, value))
}
```

- [ ] **Step 4: 跑测试与全 workspace 编译**

Run: `cargo test -p lingxi-engine config:: 2>&1 | tail -8 && cargo build --workspace 2>&1 | tail -3`
Expected: 3 个测试通过；workspace 编译通过（`EngineConfig` 去掉 `Eq` 不影响现有调用）。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
git add crates/lingxi-engine/src/constants.rs crates/lingxi-engine/src/config.rs crates/lingxi-engine/src/error.rs
git commit -m "feat(engine): 补齐 spec 附录 B 常数，EngineConfig::set 承接 --tune"
```

---

### Task 5: `sample-bigram.tsv` 与 `testkit` 固定件

**Files:**
- Create: `assets/sample/sample-bigram.tsv`
- Create: `crates/lingxi-engine/src/testkit.rs`
- Modify: `crates/lingxi-engine/Cargo.toml`（feature + 自身 dev-dependency）
- Modify: `crates/lingxi-engine/src/lib.rs`

**Interfaces:**
- Produces（`cfg(any(test, feature = "testkit"))`）：`testkit::SAMPLE_TSV`、`testkit::SAMPLE_BIGRAM_TSV`、`testkit::sample_dictionary() -> Dictionary`、`testkit::sample_lm_tables(&Dictionary) -> LmTables`、`testkit::sample_base_with_lm() -> Base`、`testkit::write_sample_lx(&Path) -> PathBuf`（写 `<dir>/sample-lm.lx`）。Task 6–14 的测试用。

- [ ] **Step 1: 写固定件**

`assets/sample/sample-bigram.tsv`：

```
# 灵犀样例 bigram：只用于测试，不是产品数据。列：前词 \t 后词 \t 对数概率（奈特）；<s> 是句首。
# 词文本必须出现在 sample.tsv；同文本多个读音槽（如「行」）时对每个槽都写一条。
<s>	我	-1.0
<s>	你好	-1.2
<s>	好的	-1.5
我	线	-0.2
我	是	-0.4
我	爱	-0.5
是	中国	-0.7
爱	北京	-0.3
你	好	-0.3
你好	的	-0.5
```

（`我→线 -0.2` 是刻意的：让全拼 `woxian` 在有语言模型时首选「我线」、没有时首选「我先」，用来证明 bigram 生效；数值不对应任何真实语料。）

- [ ] **Step 2: 写失败的测试与 `testkit.rs`**

`crates/lingxi-engine/Cargo.toml` 加：

```toml
[features]
# 把 testkit 模块暴露给其他 crate 的测试（lingxi-cli）；不是引擎 API。
testkit = []

[dev-dependencies]
lingxi-engine = { path = ".", features = ["testkit"] }
proptest.workspace = true
tempfile.workspace = true
```

（保留原有 dev-dependencies；自身 dev-dependency 让 `tests/` 下的集成测试也能用 `lingxi_engine::testkit`。）

`lib.rs` 在 `pub mod types;` 后加：

```rust
#[cfg(any(test, feature = "testkit"))]
pub mod testkit;
```

新建 `crates/lingxi-engine/src/testkit.rs`：

```rust
//! 测试固定件：样例词库 + `sample-bigram.tsv` 语言模型。只在 `cfg(test)` 或 feature
//! `testkit` 下编译，给 lingxi-cli 的测试复用；不是引擎 API，随时可改。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::collections::HashMap;
use std::path::{Path, PathBuf};

use lingxi_dict::Dictionary;
use lingxi_format::{Kind, Writer};
use lingxi_lm::{LanguageModel, LmTables};
use lingxi_pinyin::TABLE_HASH;

use crate::base::Base;

pub const SAMPLE_TSV: &str = include_str!("../../../assets/sample/sample.tsv");
pub const SAMPLE_BIGRAM_TSV: &str = include_str!("../../../assets/sample/sample-bigram.tsv");

pub fn sample_dictionary() -> Dictionary {
    Dictionary::parse_tsv(SAMPLE_TSV).expect("sample.tsv parses")
}

/// `prev\tnext\tlogp`；`<s>` 为句首。同文本多个槽时对每个槽都写一条。
pub fn sample_lm_tables(dict: &Dictionary) -> LmTables {
    let mut ids: HashMap<&str, Vec<u32>> = HashMap::new();
    for entry in dict.entries() {
        ids.entry(entry.text).or_default().push(entry.id);
    }
    let mut rows = vec![Vec::new(); dict.len()];
    let mut start = Vec::new();
    for line in SAMPLE_BIGRAM_TSV.lines() {
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut cols = line.split('\t');
        let prev = cols.next().expect("prev column");
        let next = cols.next().expect("next column");
        let logp: f32 = cols.next().expect("logp column").parse().expect("logp is f32");
        let nexts = ids
            .get(next)
            .unwrap_or_else(|| panic!("`{next}` is not in sample.tsv"));
        if prev == "<s>" {
            start.extend(nexts.iter().map(|&n| (n, logp)));
            continue;
        }
        let prevs = ids
            .get(prev)
            .unwrap_or_else(|| panic!("`{prev}` is not in sample.tsv"));
        for &p in prevs {
            rows[p as usize].extend(nexts.iter().map(|&n| (n, logp)));
        }
    }
    LmTables::from_rows(rows, start).expect("sample bigram tables build")
}

pub fn sample_base_with_lm() -> Base {
    let dict = sample_dictionary();
    let lm = LanguageModel::from_tables(sample_lm_tables(&dict));
    Base { dict, lm: Some(lm) }
}

/// 写出带语言模型的样例 `.lx`（`<dir>/sample-lm.lx`）并返回路径；CLI 测试用。
pub fn write_sample_lx(dir: &Path) -> PathBuf {
    let dict = sample_dictionary();
    let tables = sample_lm_tables(&dict);
    let mut writer = Writer::new(Kind::Base, 3, TABLE_HASH);
    dict.write(&mut writer);
    tables.write(&mut writer);
    let path = dir.join("sample-lm.lx");
    writer.write_to(&path).expect("write sample-lm.lx");
    path
}

#[cfg(test)]
mod tests {
    use super::*;

    fn id(dict: &Dictionary, text: &str) -> u32 {
        dict.entries().find(|e| e.text == text).unwrap().id
    }

    #[test]
    fn bigrams_from_tsv_are_queryable() {
        let base = sample_base_with_lm();
        let lm = base.lm.as_ref().unwrap();
        let (wo, xian, shi) = (
            id(&base.dict, "我"),
            id(&base.dict, "线"),
            id(&base.dict, "是"),
        );
        assert!((lm.bigram(wo, xian).unwrap() + 0.2).abs() < 0.01);
        assert!((lm.start_bigram(wo).unwrap() + 1.0).abs() < 0.01);
        assert_eq!(lm.bigram(xian, wo), None);
        assert_eq!(lm.successors(Some(wo), 2).len(), 2);
        assert!(lm.bigram(wo, shi).is_some());
        assert_eq!(lm.word_count(), base.dict.len());
    }

    #[test]
    fn written_lx_opens_with_language_model() {
        let dir = tempfile::tempdir().unwrap();
        let base = Base::open(&write_sample_lx(dir.path())).unwrap();
        assert_eq!(base.lm.map(|lm| lm.word_count()), Some(44));
    }
}
```

- [ ] **Step 3: 跑测试**

Run: `cargo test -p lingxi-engine testkit:: 2>&1 | tail -8`
Expected: 2 个通过。若 `LmTables::from_rows` 因某行文本不在 `sample.tsv` 而 panic，说明 `sample-bigram.tsv` 写错了词——改 TSV，不改代码。

- [ ] **Step 4: 提交**

```bash
cargo fmt --all
git add assets/sample/sample-bigram.tsv crates/lingxi-engine/Cargo.toml crates/lingxi-engine/src/lib.rs crates/lingxi-engine/src/testkit.rs
git commit -m "test(engine): 样例 bigram 固定件与 testkit 模块"
```

---

### Task 6: `scorer.rs`——一处定义的转移分

**Files:**
- Create: `crates/lingxi-engine/src/scorer.rs`
- Modify: `crates/lingxi-engine/src/lib.rs`（`pub mod scorer;`）

**Interfaces:**
- Consumes: `lingxi_dict::{Dictionary, WordId}`、`lingxi_lm::LanguageModel`。
- Produces: `pub enum Context { Start, Word(WordId) }`（`Clone, Copy, Debug, PartialEq, Eq`）；`pub struct Transition { pub unigram: f32, pub score: f32, pub bigram_hit: bool }`；`pub struct Scorer<'a>`：`new(dict: &'a Dictionary, lm: Option<&'a LanguageModel>, backoff_penalty: f32)`、`has_model() -> bool`、`unigram(WordId) -> f32`、`breakdown(Context, WordId) -> Transition`、`transition(Context, WordId) -> f32`；`pub const MISSING_LOGP: f32 = -40.0`。Task 8、9、12 用。

- [ ] **Step 1: 写失败的测试**

新建 `scorer.rs`（先只有测试；`use super::*` 引用尚不存在的类型）：

```rust
//! 转移分（spec §7.2）：一处定义，束搜索与前缀候选共用。
//! 有语言模型：命中 bigram（句首查 `SSUC`）取其值，否则一元 + 回退惩罚；无模型：一元。
use lingxi_dict::{Dictionary, WordId};
use lingxi_lm::LanguageModel;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};

    fn id(dict: &Dictionary, text: &str) -> WordId {
        dict.entries().find(|e| e.text == text).unwrap().id
    }

    #[test]
    fn bigram_hit_start_row_and_backoff() {
        let base = sample_base_with_lm();
        let scorer = Scorer::new(&base.dict, base.lm.as_ref(), -4.0);
        let (wo, xian, xian2) = (
            id(&base.dict, "我"),
            id(&base.dict, "线"),
            id(&base.dict, "先"),
        );
        assert!(scorer.has_model());
        assert!((scorer.transition(Context::Start, wo) + 1.0).abs() < 0.01);
        let hit = scorer.breakdown(Context::Word(wo), xian);
        assert!(hit.bigram_hit && (hit.score + 0.2).abs() < 0.01);
        let miss = scorer.breakdown(Context::Word(wo), xian2);
        assert!(!miss.bigram_hit);
        assert!((miss.score - (scorer.unigram(xian2) - 4.0)).abs() < 1e-6);
        assert!((miss.unigram - base.dict.logp(xian2).unwrap()).abs() < 1e-6);
    }

    #[test]
    fn without_model_transition_is_unigram() {
        let dict = sample_dictionary();
        let scorer = Scorer::new(&dict, None, -4.0);
        let wo = id(&dict, "我");
        assert!(!scorer.has_model());
        assert_eq!(scorer.transition(Context::Start, wo), dict.logp(wo).unwrap());
        assert_eq!(scorer.transition(Context::Word(3), wo), dict.logp(wo).unwrap());
    }

    #[test]
    fn missing_word_gets_floor_not_panic() {
        let dict = sample_dictionary();
        let scorer = Scorer::new(&dict, None, -4.0);
        assert_eq!(scorer.unigram(9999), MISSING_LOGP);
        assert_eq!(scorer.transition(Context::Start, 9999), MISSING_LOGP);
    }
}
```

`lib.rs` 加 `pub mod scorer;`。

- [ ] **Step 2: 运行确认失败**

Run: `cargo test -p lingxi-engine scorer:: 2>&1 | tail -8`
Expected: 编译错误 `cannot find type `Scorer``。

- [ ] **Step 3: 实现**

在 `use` 行与 `#[cfg(test)]` 之间加：

```rust
/// 词 id 越界（词库损坏）时的一元下限：量化范围是 [-20, 0]，-40 比任何真实值都低。
pub const MISSING_LOGP: f32 = -40.0;

/// 转移的前文：句首查 `SSUC`；前词已知查它的后继行。无语言模型时两者都退化为一元。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Context {
    Start,
    Word(WordId),
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Transition {
    pub unigram: f32,
    pub score: f32,
    pub bigram_hit: bool,
}

pub struct Scorer<'a> {
    dict: &'a Dictionary,
    lm: Option<&'a LanguageModel>,
    backoff_penalty: f32,
}

impl<'a> Scorer<'a> {
    pub fn new(
        dict: &'a Dictionary,
        lm: Option<&'a LanguageModel>,
        backoff_penalty: f32,
    ) -> Scorer<'a> {
        Scorer {
            dict,
            lm,
            backoff_penalty,
        }
    }

    pub fn has_model(&self) -> bool {
        self.lm.is_some()
    }

    pub fn unigram(&self, word: WordId) -> f32 {
        self.dict.logp(word).unwrap_or(MISSING_LOGP)
    }

    pub fn breakdown(&self, ctx: Context, word: WordId) -> Transition {
        let unigram = self.unigram(word);
        let hit = self.lm.and_then(|lm| match ctx {
            Context::Start => lm.start_bigram(word),
            Context::Word(prev) => lm.bigram(prev, word),
        });
        match (self.lm, hit) {
            (None, _) => Transition {
                unigram,
                score: unigram,
                bigram_hit: false,
            },
            (Some(_), Some(score)) => Transition {
                unigram,
                score,
                bigram_hit: true,
            },
            (Some(_), None) => Transition {
                unigram,
                score: unigram + self.backoff_penalty,
                bigram_hit: false,
            },
        }
    }

    pub fn transition(&self, ctx: Context, word: WordId) -> f32 {
        self.breakdown(ctx, word).score
    }
}
```

- [ ] **Step 4: 跑测试**

Run: `cargo test -p lingxi-engine scorer:: 2>&1 | tail -8`
Expected: 3 个通过。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
git add crates/lingxi-engine/src/scorer.rs crates/lingxi-engine/src/lib.rs
git commit -m "feat(engine): Scorer 统一 bigram/回退/无模型三种转移分"
```

---

### Task 7: `lattice/arcs.rs`——落在某个偏移上的弧

**Files:**
- Create: `crates/lingxi-engine/src/lattice/mod.rs`（本任务只放 `pub mod arcs;`，Task 8 填其余）
- Create: `crates/lingxi-engine/src/lattice/arcs.rs`
- Modify: `crates/lingxi-engine/src/lib.rs`（`pub mod lattice;`）

**Interfaces:**
- Consumes: `crate::dag::paths_from`、`crate::config::EngineConfig`、`lingxi_pinyin::{InputScheme, SyllableSpec, is_initial}`、`lingxi_dict::{Dictionary, WordId}`。
- Produces: `pub struct Arc { pub start: usize, pub end: usize, pub word: Option<WordId>, pub exact: bool, pub tail: bool, pub bounds: Vec<usize>, pub logp: f32 }`（`Clone, Debug, PartialEq`；`is_placeholder()`）；`pub fn arcs_into(dict: &Dictionary, config: &EngineConfig, keys: &[u8], end: usize) -> Vec<Arc>`（要求 `keys.len() == end`）；`pub fn placeholder(end: usize, score: f32) -> Arc`；`pub fn top_words(dict: &Dictionary, specs: &[SyllableSpec], limit: usize) -> Vec<(WordId, f32)>`；`pub fn is_tail_half(scheme: InputScheme, keys: &[u8], path: &SpanPath) -> bool`。Task 8 用。

- [ ] **Step 1: 写失败的测试**

`lattice/mod.rs`：

```rust
//! 词图与束搜索（spec §7.2）。节点 j 只由 `keys[..j]` 与首词上下文决定。
pub mod arcs;
```

`lattice/arcs.rs` 先写测试：

```rust
//! 词图的弧：终点为某个按键偏移的 (起点, 词)。对每个起点用 `dag::paths_from` 在前缀
//! `keys[..end]` 上枚举音节路径，只留 `key_end == end` 的，每条路径（一个格子）查词取前 N。
//!
//! `tail`：末音节是「只在末尾合法」的半音节（全拼非声母的区间边、双拼单键边）。这类弧只能
//! 出现在当前末节点的输出里，不能被后续弧延伸——见 lattice/mod.rs 顶部说明。
use lingxi_dict::{Dictionary, WordId};
use lingxi_pinyin::quanpin::SEPARATOR_KEY;
use lingxi_pinyin::{InputScheme, SyllableSpec, is_initial};

use crate::config::EngineConfig;
use crate::dag::{SpanPath, paths_from};

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::sample_dictionary;

    fn config(scheme: &str) -> EngineConfig {
        EngineConfig::new(InputScheme::by_name(scheme).unwrap())
    }

    fn texts<'a>(dict: &'a Dictionary, arcs: impl Iterator<Item = &'a Arc>) -> Vec<&'a str> {
        arcs.map(|a| dict.text(a.word.unwrap()).unwrap()).collect()
    }

    #[test]
    fn xiaohe_hcde_has_word_and_char_arcs_into_four() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&dict, &config("xiaohe"), b"hcde", 4);
        assert_eq!(
            texts(&dict, arcs.iter().filter(|a| a.start == 0)),
            vec!["好的", "好得"]
        );
        assert_eq!(
            texts(&dict, arcs.iter().filter(|a| a.start == 2)),
            vec!["的", "得", "地"]
        );
        assert!(arcs.iter().all(|a| a.end == 4));
        assert!(arcs.iter().filter(|a| a.start != 3).all(|a| a.exact && !a.tail));
        // 从 3 出发的末尾单键 e 是半音节：tail
        assert!(arcs.iter().filter(|a| a.start == 3).all(|a| a.tail && !a.exact));
        let first = arcs.iter().find(|a| a.start == 0).unwrap();
        assert_eq!(first.bounds, vec![2, 4]);
    }

    #[test]
    fn quanpin_xian_marks_tail_half_and_exact_split() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&dict, &config("quanpin"), b"xian", 4);
        let tails: Vec<&str> = texts(&dict, arcs.iter().filter(|a| a.tail));
        assert!(tails.contains(&"想") && tails.contains(&"先"), "{tails:?}");
        let xian = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("西安"))
            .unwrap();
        assert!(xian.exact && !xian.tail && xian.start == 0);
        assert_eq!(xian.bounds, vec![2, 4]);
        let exact_first = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("先") && !a.tail)
            .unwrap();
        assert!(exact_first.exact);
        // 从 3 出发的声母简拼 `n` 可延伸，不是 tail
        assert!(arcs.iter().any(|a| a.start == 3 && !a.exact && !a.tail));
    }

    #[test]
    fn shuangpin_single_trailing_key_is_tail() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&dict, &config("xiaohe"), b"hcd", 3);
        let from2: Vec<&Arc> = arcs.iter().filter(|a| a.start == 2).collect();
        assert!(!from2.is_empty() && from2.iter().all(|a| a.tail && !a.exact));
    }

    #[test]
    fn nothing_into_unreadable_key_and_placeholder_shape() {
        let dict = sample_dictionary();
        assert!(arcs_into(&dict, &config("quanpin"), b"i", 1).is_empty());
        let arc = placeholder(1, -30.0);
        assert!(arc.is_placeholder() && arc.start == 0 && arc.end == 1);
        assert_eq!(arc.bounds, vec![1]);
        assert_eq!(arc.logp, -30.0);
        assert!(!arc.tail && !arc.exact);
    }

    #[test]
    fn top_words_truncates_by_logp_then_id() {
        let dict = sample_dictionary();
        let (lo, hi) = lingxi_pinyin::prefix_range("x").unwrap();
        let top = top_words(&dict, &[SyllableSpec::range(lo, hi)], 3);
        assert_eq!(top.len(), 3);
        let names: Vec<&str> = top.iter().map(|(id, _)| dict.text(*id).unwrap()).collect();
        // 先 4000 与 行(xing) 4000 并列最高，按 id 升序；第三是 想 3500
        assert!(names[..2].contains(&"先") && names[..2].contains(&"行"), "{names:?}");
        assert_eq!(names[2], "想");
        assert!(top[0].1 >= top[1].1 && top[1].1 >= top[2].1);
    }

    #[test]
    fn abbrev_cells_get_the_larger_limit() {
        let dict = sample_dictionary();
        let mut config = config("quanpin");
        config.span_candidates = 1;
        config.abbrev_span_candidates = 2;
        let arcs = arcs_into(&dict, &config, b"x", 1);
        assert_eq!(arcs.len(), 2);
        let arcs = arcs_into(&dict, &config, b"hao", 3);
        assert_eq!(arcs.iter().filter(|a| a.start == 0).count(), 1);
    }

    #[test]
    fn arcs_never_start_on_a_separator() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&dict, &config("quanpin"), b"wo'ai", 5);
        assert!(arcs.iter().all(|a| a.start != 2), "{arcs:?}");
        let ai = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("爱"))
            .unwrap();
        assert_eq!((ai.start, ai.bounds.clone()), (3, vec![5]));
    }
}
```

`lib.rs` 加 `pub mod lattice;`。

- [ ] **Step 2: 运行确认失败**

Run: `cargo test -p lingxi-engine lattice::arcs 2>&1 | tail -8`
Expected: 编译错误（`Arc`、`arcs_into` 未定义）。

- [ ] **Step 3: 实现**

在 `use` 与 `#[cfg(test)]` 之间加：

```rust
#[derive(Clone, Debug, PartialEq)]
pub struct Arc {
    pub start: usize,
    pub end: usize,
    /// `None` 是占位弧（一个无法解释的按键）。
    pub word: Option<WordId>,
    /// 路径上全部音节精确（§7.3 的分层依据）。
    pub exact: bool,
    /// 末音节只在末尾合法：不可被后续弧延伸。
    pub tail: bool,
    /// 每个音节结束后的按键偏移（含折进去的撇号）；占位弧为 `[end]`。
    pub bounds: Vec<usize>,
    /// 一元对数概率；占位弧存占位分。
    pub logp: f32,
}

impl Arc {
    pub fn is_placeholder(&self) -> bool {
        self.word.is_none()
    }
}

/// 终点恰为 `end` 的全部真实弧。`keys` 必须正好是前缀 `keys[..end]`——节点只看前缀，这是
/// 增量正确性的前提；长度不符时按 `keys` 的实际长度算，不 panic。
pub fn arcs_into(dict: &Dictionary, config: &EngineConfig, keys: &[u8], end: usize) -> Vec<Arc> {
    let keys = keys.get(..end.min(keys.len())).unwrap_or(&[]);
    let end = keys.len();
    let mut arcs = Vec::new();
    for start in 0..end {
        // 撇号归前一个音节（quanpin.rs 把紧跟的撇号折进边长），所以不从撇号位置起弧；
        // 折了撇号的同一条弧会从更早的起点、以 end 为终点再出现一次。
        if keys.get(start) == Some(&SEPARATOR_KEY) {
            continue;
        }
        let paths = paths_from(
            config.scheme,
            keys,
            start,
            config.max_word_syllables,
            config.max_paths_per_start,
        );
        for path in paths.into_iter().filter(|p| p.key_end() == end) {
            let exact = path.specs.iter().all(SyllableSpec::is_exact);
            let tail = is_tail_half(config.scheme, keys, &path);
            let limit = if exact {
                config.span_candidates
            } else {
                config.abbrev_span_candidates
            };
            for (word, logp) in top_words(dict, &path.specs, limit) {
                arcs.push(Arc {
                    start,
                    end,
                    word: Some(word),
                    exact,
                    tail,
                    bounds: path.bounds.clone(),
                    logp,
                });
            }
        }
    }
    arcs
}

/// 从 `end - 1` 到 `end` 的占位弧。
pub fn placeholder(end: usize, score: f32) -> Arc {
    Arc {
        start: end.saturating_sub(1),
        end,
        word: None,
        exact: false,
        tail: false,
        bounds: vec![end],
        logp: score,
    }
}

/// 格子查词取前 `limit` 个：区间格子的结果跨多个键块，统一按 (logp 降序, id 升序) 选。
pub fn top_words(dict: &Dictionary, specs: &[SyllableSpec], limit: usize) -> Vec<(WordId, f32)> {
    let mut words: Vec<(WordId, f32)> = dict
        .lookup(specs)
        .into_iter()
        .filter_map(|id| dict.logp(id).map(|logp| (id, logp)))
        .collect();
    words.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
    words.truncate(limit);
    words
}

/// 末音节是否「只在末尾合法」：区间音节里，全拼的声母简拼可以出现在任何位置（`is_initial`），
/// 其余区间边（如 `xia`、`ha`）只有在正好结束于 `keys.len()` 时才由 `edges_at` 产出；双拼的
/// 区间边只有末尾单键一种。
pub fn is_tail_half(scheme: InputScheme, keys: &[u8], path: &SpanPath) -> bool {
    let Some(last) = path.specs.last() else {
        return false;
    };
    if last.is_exact() {
        return false;
    }
    match scheme {
        InputScheme::ShuangPin(_) => true,
        InputScheme::QuanPin => {
            let n = path.bounds.len();
            let start = if n >= 2 { path.bounds[n - 2] } else { 0 };
            let end = path.key_end();
            let text = keys
                .get(start..end)
                .and_then(|slice| std::str::from_utf8(slice).ok())
                .unwrap_or("")
                .trim_end_matches('\'');
            !is_initial(text)
        }
    }
}
```

（`path.bounds[n - 2]` 有 `n >= 2` 守卫，是安全索引；clippy 不禁索引，只禁 unwrap/expect。）

- [ ] **Step 4: 跑测试**

Run: `cargo test -p lingxi-engine lattice::arcs 2>&1 | tail -10`
Expected: 7 个通过。若 `quanpin_xian_marks_tail_half_and_exact_split` 里从 3 出发的 `n` 断言失败，先用 `paths_from(InputScheme::QuanPin, b"xian", 3, 8, 64)` 打印确认 DAG 是否产出 `range("n")`，再判断是测试预期错还是 `is_tail_half` 错（`is_initial("n")` 应为 true）。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
git add crates/lingxi-engine/src/lattice crates/lingxi-engine/src/lib.rs
git commit -m "feat(engine): 词图弧枚举，区分全精确、简拼与末尾半音节"
```

---

### Task 8: `lattice/beam.rs` 与 `lattice/mod.rs`——节点束与增量词图

**Files:**
- Create: `crates/lingxi-engine/src/lattice/beam.rs`
- Modify: `crates/lingxi-engine/src/lattice/mod.rs`
- Create: `crates/lingxi-engine/tests/lattice_prop.rs`

**Interfaces:**
- Consumes: Task 6 `Scorer`/`Context`、Task 7 `Arc`/`arcs_into`/`placeholder`、`crate::base::Base`、`EngineConfig`。
- Produces: `beam::PartialPath { pub score: f32, pub back: Option<(usize, usize)>, pub arc: Option<Arc>, pub ctx: Context }`；`beam::Node { pub paths: Vec<PartialPath>, pub tail: Vec<PartialPath> }`：`root(ctx)`、`from_candidates(Vec<PartialPath>, width) -> Node`、`best(limit) -> Vec<&PartialPath>`；`lattice::Lattice`（`Clone, Debug, PartialEq`）：`new(ctx)`、`context()`、`key_count()`、`push_key(&Base, &EngineConfig, keys: &[u8])`、`pop_key()`、`rebuild(&Base, &EngineConfig, keys, ctx)`、`best_traces(limit) -> Vec<Trace<'_>>`；`lattice::Trace<'a> { pub score: f32, pub arcs: Vec<&'a Arc> }`。Task 9、11、12 用。

- [ ] **Step 1: 写失败的单元测试（beam）**

`lattice/beam.rs`：

```rust
//! 一个节点上的束。可延伸路径 `paths` 与末尾半音节路径 `tail` 分开保留，各自按末词合并
//! （Viterbi merge：bigram 下未来只看末词）后取前 `width`；输出时两束合并。
use std::collections::HashSet;

use lingxi_dict::WordId;

use crate::lattice::arcs::Arc;
use crate::scorer::Context;

#[cfg(test)]
mod tests {
    use super::*;

    fn arc(start: usize, word: Option<WordId>, tail: bool) -> Arc {
        Arc {
            start,
            end: start + 1,
            word,
            exact: true,
            tail,
            bounds: vec![start + 1],
            logp: 0.0,
        }
    }

    fn path(score: f32, back: (usize, usize), a: Arc) -> PartialPath {
        PartialPath {
            score,
            back: Some(back),
            arc: Some(a),
            ctx: Context::Start,
        }
    }

    #[test]
    fn root_has_one_extendable_path() {
        let node = Node::root(Context::Word(7));
        assert_eq!(node.paths.len(), 1);
        assert!(node.tail.is_empty());
        assert_eq!(node.paths[0].ctx, Context::Word(7));
        assert!(node.paths[0].arc.is_none() && node.paths[0].back.is_none());
    }

    #[test]
    fn merges_same_last_word_keeps_best_and_truncates() {
        let node = Node::from_candidates(
            vec![
                path(-3.0, (0, 0), arc(0, Some(1), false)),
                path(-1.0, (0, 1), arc(0, Some(1), false)),
                path(-2.0, (0, 0), arc(0, Some(2), false)),
                path(-0.5, (0, 0), arc(0, Some(3), false)),
            ],
            2,
        );
        let words: Vec<Option<WordId>> = node.paths.iter().map(|p| p.arc.as_ref().unwrap().word).collect();
        assert_eq!(words, vec![Some(3), Some(1)]);
        assert_eq!(node.paths[1].score, -1.0);
    }

    #[test]
    fn tail_paths_are_kept_apart_and_merged_for_output() {
        let node = Node::from_candidates(
            vec![
                path(-1.0, (0, 0), arc(0, Some(1), false)),
                path(-0.2, (0, 0), arc(0, Some(2), true)),
            ],
            8,
        );
        assert_eq!(node.paths.len(), 1);
        assert_eq!(node.tail.len(), 1);
        let best: Vec<f32> = node.best(5).iter().map(|p| p.score).collect();
        assert_eq!(best, vec![-0.2, -1.0]);
        assert_eq!(node.best(1).len(), 1);
    }

    #[test]
    fn ordering_is_deterministic_on_ties() {
        let node = Node::from_candidates(
            vec![
                path(-1.0, (0, 1), arc(0, Some(5), false)),
                path(-1.0, (0, 0), arc(0, Some(5), false)),
                path(-1.0, (0, 0), arc(0, Some(4), false)),
            ],
            8,
        );
        let keys: Vec<(Option<WordId>, Option<(usize, usize)>)> = node
            .paths
            .iter()
            .map(|p| (p.arc.as_ref().unwrap().word, p.back))
            .collect();
        assert_eq!(keys, vec![(Some(4), Some((0, 0))), (Some(5), Some((0, 0)))]);
    }
}
```

- [ ] **Step 2: 实现 beam**

在 `use` 与 `#[cfg(test)]` 之间加：

```rust
#[derive(Clone, Debug, PartialEq)]
pub struct PartialPath {
    pub score: f32,
    /// 前驱 (节点, 该节点 `paths` 里的下标)；虚根为 `None`。
    pub back: Option<(usize, usize)>,
    /// 到达本节点走的弧；虚根为 `None`。
    pub arc: Option<Arc>,
    /// 下一条弧的前文：末词；占位弧不改前文。
    pub ctx: Context,
}

impl PartialPath {
    fn last_word(&self) -> Option<WordId> {
        self.arc.as_ref().and_then(|a| a.word)
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Node {
    /// 可延伸路径，≤ width，按分数降序。
    pub paths: Vec<PartialPath>,
    /// 末弧是 tail 的路径，≤ width；只在本节点是末节点时参与输出。
    pub tail: Vec<PartialPath>,
}

impl Node {
    pub fn root(ctx: Context) -> Node {
        Node {
            paths: vec![PartialPath {
                score: 0.0,
                back: None,
                arc: None,
                ctx,
            }],
            tail: Vec::new(),
        }
    }

    pub fn from_candidates(candidates: Vec<PartialPath>, width: usize) -> Node {
        let (tail, paths): (Vec<PartialPath>, Vec<PartialPath>) = candidates
            .into_iter()
            .partition(|p| p.arc.as_ref().is_some_and(|a| a.tail));
        Node {
            paths: prune(paths, width),
            tail: prune(tail, width),
        }
    }

    /// 输出用：两束合并后按分数降序取前 `limit`（不再按末词合并——两束里同词的路径覆盖不同）。
    pub fn best(&self, limit: usize) -> Vec<&PartialPath> {
        let mut all: Vec<&PartialPath> = self.paths.iter().chain(self.tail.iter()).collect();
        all.sort_by(|a, b| order(a, b));
        all.truncate(limit);
        all
    }
}

fn order(a: &PartialPath, b: &PartialPath) -> std::cmp::Ordering {
    b.score
        .total_cmp(&a.score)
        .then(a.last_word().cmp(&b.last_word()))
        .then(a.back.cmp(&b.back))
}

/// 按 (分数降序, 末词 id 升序, 前驱升序) 排好，同末词只留第一条，截到 `width`。
fn prune(mut paths: Vec<PartialPath>, width: usize) -> Vec<PartialPath> {
    paths.sort_by(order);
    let mut seen: HashSet<Option<WordId>> = HashSet::new();
    paths.retain(|p| seen.insert(p.last_word()));
    paths.truncate(width);
    paths
}
```

Run: `cargo test -p lingxi-engine lattice::beam 2>&1 | tail -8`
Expected: 4 个通过（先在 `lattice/mod.rs` 加 `pub mod beam;`）。

- [ ] **Step 3: 写失败的 lattice 测试**

`lattice/mod.rs` 替换为（先含测试，`Lattice` 未实现）：

```rust
//! 词图与束搜索（spec §7.2）。
//!
//! 节点是按键偏移 0..=n，节点 j 只由 `keys[..j]` 与首词上下文决定，所以追加键只算新节点、
//! 退格只弹末节点；上下文变化（部分上屏、`reset`）整体重放。每个节点有两束：可延伸路径
//! `paths`（末词合并后 ≤ width）与末尾半音节路径 `tail`（只在该节点是末节点时参与输出）。
//! 占位弧只在「落在 j 的可延伸弧为空」时加，从 j-1 的 `paths` 出发；因此每个节点的 `paths`
//! 非空（归纳自虚根），路径总能走通。
pub mod arcs;
pub mod beam;

use crate::base::Base;
use crate::config::EngineConfig;
use crate::scorer::{Context, Scorer};
use arcs::{Arc, arcs_into, placeholder};
use beam::{Node, PartialPath};

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use lingxi_pinyin::InputScheme;

    fn config(scheme: &str) -> EngineConfig {
        EngineConfig::new(InputScheme::by_name(scheme).unwrap())
    }

    fn built(base: &Base, config: &EngineConfig, keys: &[u8]) -> Lattice {
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(base, config, keys, Context::Start);
        lattice
    }

    fn texts(base: &Base, trace: &Trace<'_>, keys: &[u8]) -> Vec<String> {
        trace
            .arcs
            .iter()
            .map(|a| match a.word {
                Some(w) => base.dict.text(w).unwrap().to_string(),
                None => String::from_utf8_lossy(&keys[a.start..a.end]).into_owned(),
            })
            .collect()
    }

    #[test]
    fn single_word_wins_hcde() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, &config("xiaohe"), b"hcde");
        let traces = lattice.best_traces(3);
        assert_eq!(texts(&base, &traces[0], b"hcde"), vec!["好的"]);
        assert_eq!(lattice.key_count(), 4);
        assert!(traces[0].score > traces[1].score);
    }

    #[test]
    fn language_model_flips_woxian() {
        let with_lm = sample_base_with_lm();
        let lattice = built(&with_lm, &config("quanpin"), b"woxian");
        assert_eq!(texts(&with_lm, &lattice.best_traces(1)[0], b"woxian"), vec!["我", "线"]);
        let without = Base::from_dictionary(sample_dictionary());
        let lattice = built(&without, &config("quanpin"), b"woxian");
        assert_eq!(texts(&without, &lattice.best_traces(1)[0], b"woxian"), vec!["我", "先"]);
    }

    #[test]
    fn placeholders_keep_paths_connected() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, &config("quanpin"), b"iu");
        let traces = lattice.best_traces(1);
        assert_eq!(texts(&base, &traces[0], b"iu"), vec!["i", "u"]);
        assert!((traces[0].score + 60.0).abs() < 1e-3);
        assert!(traces[0].arcs.iter().all(|a| a.is_placeholder()));
    }

    #[test]
    fn placeholder_in_the_middle_keeps_context() {
        let base = sample_base_with_lm();
        let lattice = built(&base, &config("quanpin"), b"woiai");
        let trace = &lattice.best_traces(1)[0];
        assert_eq!(texts(&base, trace, b"woiai"), vec!["我", "i", "爱"]);
        // 占位弧不改前文：爱 仍以 我 为前词命中 bigram（-0.5），总分 = -1.0 - 30 - 0.5
        assert!((trace.score + 31.5).abs() < 0.01);
    }

    #[test]
    fn pop_key_restores_previous_state() {
        let base = sample_base_with_lm();
        let cfg = config("quanpin");
        let mut lattice = built(&base, &cfg, b"woai");
        lattice.push_key(&base, &cfg, b"woaib");
        lattice.pop_key();
        assert_eq!(lattice, built(&base, &cfg, b"woai"));
        let mut empty = Lattice::new(Context::Start);
        empty.pop_key();
        assert_eq!(empty.key_count(), 0);
        assert!(empty.best_traces(3).is_empty());
    }

    #[test]
    fn mismatched_push_falls_back_to_rebuild() {
        let base = sample_base_with_lm();
        let cfg = config("quanpin");
        let mut lattice = Lattice::new(Context::Start);
        lattice.push_key(&base, &cfg, b"woai");
        assert_eq!(lattice, built(&base, &cfg, b"woai"));
    }

    #[test]
    fn tail_paths_only_feed_output() {
        let base = Base::from_dictionary(sample_dictionary());
        let cfg = config("quanpin");
        // xia 的末节点：想/先/线 只能来自 tail 束
        let lattice = built(&base, &cfg, b"xia");
        let words = texts(&base, &lattice.best_traces(1)[0], b"xia");
        assert_eq!(words.len(), 1);
        assert!(["想", "先", "线"].contains(&words[0].as_str()), "{words:?}");
        // 再加 n：节点 3 的 tail 路径不能延伸，xian 由 [xian]/[xi an] 从头解释
        let lattice = built(&base, &cfg, b"xian");
        let words = texts(&base, &lattice.best_traces(1)[0], b"xian");
        assert_eq!(words, vec!["先"]);
    }
}
```

- [ ] **Step 4: 实现 `Lattice`**

在 `use` 与 `#[cfg(test)]` 之间加：

```rust
#[derive(Clone, Debug, PartialEq)]
pub struct Lattice {
    nodes: Vec<Node>,
    ctx: Context,
}

/// 从终点回溯出的一条全覆盖路径，弧按从前到后排列。
#[derive(Clone, Debug, PartialEq)]
pub struct Trace<'a> {
    pub score: f32,
    pub arcs: Vec<&'a Arc>,
}

impl Lattice {
    pub fn new(ctx: Context) -> Lattice {
        Lattice {
            nodes: vec![Node::root(ctx)],
            ctx,
        }
    }

    pub fn context(&self) -> Context {
        self.ctx
    }

    /// 已覆盖的键数（节点数 - 1）。
    pub fn key_count(&self) -> usize {
        self.nodes.len().saturating_sub(1)
    }

    pub fn rebuild(&mut self, base: &Base, config: &EngineConfig, keys: &[u8], ctx: Context) {
        *self = Lattice::new(ctx);
        for end in 1..=keys.len() {
            self.extend(base, config, &keys[..end]);
        }
    }

    /// `keys` 是加上新键后的全部剩余键。长度与节点数不符（调用方失配）时整体重放，不 panic。
    pub fn push_key(&mut self, base: &Base, config: &EngineConfig, keys: &[u8]) {
        if keys.len() != self.nodes.len() {
            let ctx = self.ctx;
            return self.rebuild(base, config, keys, ctx);
        }
        self.extend(base, config, keys);
    }

    /// 前提：`keys.len() == self.nodes.len()`。
    fn extend(&mut self, base: &Base, config: &EngineConfig, keys: &[u8]) {
        let end = keys.len();
        let scorer = Scorer::new(&base.dict, base.lm.as_ref(), config.backoff_penalty);
        let mut arcs = arcs_into(&base.dict, config, keys, end);
        if !arcs.iter().any(|arc| !arc.tail) {
            arcs.push(placeholder(end, config.placeholder_score));
        }
        let mut candidates = Vec::new();
        for arc in arcs {
            let Some(from) = self.nodes.get(arc.start) else {
                continue;
            };
            for (index, prev) in from.paths.iter().enumerate() {
                let (score, ctx) = match arc.word {
                    Some(word) => (
                        prev.score + scorer.transition(prev.ctx, word),
                        Context::Word(word),
                    ),
                    None => (prev.score + config.placeholder_score, prev.ctx),
                };
                candidates.push(PartialPath {
                    score,
                    back: Some((arc.start, index)),
                    arc: Some(arc.clone()),
                    ctx,
                });
            }
        }
        self.nodes
            .push(Node::from_candidates(candidates, config.beam_width));
    }

    pub fn pop_key(&mut self) {
        if self.nodes.len() > 1 {
            self.nodes.pop();
        }
    }

    /// 终点前 `limit` 条路径（两束合并、分数降序）回溯成弧序列；没有键时为空。
    pub fn best_traces(&self, limit: usize) -> Vec<Trace<'_>> {
        let Some(last) = self.nodes.last().filter(|_| self.nodes.len() > 1) else {
            return Vec::new();
        };
        last.best(limit)
            .into_iter()
            .map(|path| self.trace(path))
            .collect()
    }

    fn trace<'a>(&'a self, path: &'a PartialPath) -> Trace<'a> {
        let mut arcs = Vec::new();
        let mut current = Some(path);
        while let Some(p) = current {
            if let Some(arc) = &p.arc {
                arcs.push(arc);
            }
            current = p
                .back
                .and_then(|(node, index)| self.nodes.get(node)?.paths.get(index));
        }
        arcs.reverse();
        Trace {
            score: path.score,
            arcs,
        }
    }
}
```

Run: `cargo test -p lingxi-engine lattice:: 2>&1 | tail -12`
Expected: beam 4 个 + lattice 7 个通过。`tail_paths_only_feed_output` 的第二段若得到 `["西安"]`，说明 `先`（4000）与 `西安`（3000）的一元比较写反了——检查 `top_words` 顺序，不要改测试预期。

- [ ] **Step 5: 性质测试：逐键 == 重放，且弹键后等于短序列**

新建 `crates/lingxi-engine/tests/lattice_prop.rs`：

```rust
//! 增量正确性：逐键 push 得到的词图 == 一次 rebuild；push 多键再 pop 回来 == 短序列的词图。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::lattice::Lattice;
use lingxi_engine::scorer::Context;
use lingxi_engine::testkit::sample_base_with_lm;
use lingxi_engine::{EngineConfig, InputScheme};
use proptest::prelude::*;

fn keys() -> impl Strategy<Value = Vec<u8>> {
    prop::collection::vec(prop_oneof![9 => 97u8..=122, 1 => Just(b'\'')], 0..12)
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    #[test]
    fn incremental_equals_rebuild(a in keys(), b in keys(), xiaohe in any::<bool>()) {
        let base = sample_base_with_lm();
        let scheme = if xiaohe { InputScheme::by_name("xiaohe").unwrap() } else { InputScheme::QuanPin };
        let config = EngineConfig::new(scheme);
        let mut incremental = Lattice::new(Context::Start);
        let full: Vec<u8> = a.iter().chain(b.iter()).copied().collect();
        for end in 1..=full.len() {
            incremental.push_key(&base, &config, &full[..end]);
        }
        let mut rebuilt = Lattice::new(Context::Start);
        rebuilt.rebuild(&base, &config, &full, Context::Start);
        prop_assert_eq!(&incremental, &rebuilt);
        for _ in 0..b.len() {
            incremental.pop_key();
        }
        let mut short = Lattice::new(Context::Start);
        short.rebuild(&base, &config, &a, Context::Start);
        prop_assert_eq!(&incremental, &short);
        prop_assert_eq!(incremental.key_count(), a.len());
        if !a.is_empty() {
            let best = incremental.best_traces(1);
            prop_assert_eq!(best.len(), 1);
            prop_assert_eq!(best[0].arcs.last().unwrap().end, a.len());
            prop_assert_eq!(best[0].arcs.first().unwrap().start, 0);
        }
    }
}
```

Run: `cargo test -p lingxi-engine --test lattice_prop 2>&1 | tail -6`
Expected: 通过。

- [ ] **Step 6: 提交**

```bash
cargo fmt --all
git add crates/lingxi-engine/src/lattice crates/lingxi-engine/tests/lattice_prop.rs
git commit -m "feat(engine): 增量词图与末词合并的束搜索"
```

---

### Task 9: 候选组装——`sentence.rs`、重写 `prefix.rs`、`assemble.rs`

**Files:**
- Create: `crates/lingxi-engine/src/candidates/sentence.rs`
- Modify: `crates/lingxi-engine/src/candidates/prefix.rs`（重写）
- Create: `crates/lingxi-engine/src/candidates/assemble.rs`
- Modify: `crates/lingxi-engine/src/candidates/mod.rs`

**Interfaces:**
- Consumes: Task 8 `Lattice::best_traces`、`Trace`；Task 6 `Scorer`/`Context`；`crate::dag::paths_from`；`crate::types::{Candidate, CandidateKind, TextRef}`。
- Produces: `sentence::Bound { pub end: usize, pub raw: bool }`；`sentence::Sentence { pub text: String, pub score: f32, pub key_span: usize, pub single_word: Option<WordId>, pub all_raw: bool, pub last_word: Option<WordId>, pub word_count: usize, pub bounds: Vec<Bound> }`；`sentence::sentences(lattice: &Lattice, dict: &Dictionary, keys: &[u8], limit: usize) -> Vec<Sentence>`（按文本去重，第 1 条是最优）；`prefix::Ranked { pub word_id: WordId, pub key_span: usize, pub syllables: usize, pub exact: bool, pub score: f32 }`；`prefix::rank(base: &Base, config: &EngineConfig, keys: &[u8], ctx: Context) -> Vec<Ranked>`；`assemble::assemble(sentence: Option<&Sentence>, ranked: &[Ranked], dict: &Dictionary) -> Vec<Candidate>`。Task 10、11 用。`preedit.rs` 与 `engine.rs` 目前依赖 `prefix::Ranked.bounds`，删掉该字段后会编译失败——Step 4 给出临时改法让本任务能单独通过 `--lib` 测试，Task 10/11 随即重写这两个文件。

- [ ] **Step 1: 写 `sentence.rs`（测试 + 实现）**

```rust
//! 终点最优路径 → 整句候选：文本、覆盖、末词、音节边界（给 preedit）。
use lingxi_dict::{Dictionary, WordId};

use crate::lattice::{Lattice, Trace};

/// 一个音节（或一个占位键）的结束偏移；`raw` 表示来自占位弧。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Bound {
    pub end: usize,
    pub raw: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Sentence {
    pub text: String,
    pub score: f32,
    pub key_span: usize,
    /// 整条路径只有一个词库词时是它的 id（候选退化为 `Static`）。
    pub single_word: Option<WordId>,
    /// 全是占位弧（候选是 `Raw`）。
    pub all_raw: bool,
    /// 末弧的词；末弧是占位弧则 `None`。
    pub last_word: Option<WordId>,
    pub word_count: usize,
    pub bounds: Vec<Bound>,
}

/// 终点路径按分数降序、按文本去重，最多 `limit` 条；没有键时为空。
pub fn sentences(lattice: &Lattice, dict: &Dictionary, keys: &[u8], limit: usize) -> Vec<Sentence> {
    let mut out: Vec<Sentence> = Vec::new();
    for trace in lattice.best_traces(usize::MAX) {
        let sentence = from_trace(&trace, dict, keys);
        if out.iter().any(|s| s.text == sentence.text) {
            continue;
        }
        out.push(sentence);
        if out.len() >= limit {
            break;
        }
    }
    out
}

fn from_trace(trace: &Trace<'_>, dict: &Dictionary, keys: &[u8]) -> Sentence {
    let mut text = String::new();
    let mut bounds = Vec::new();
    let mut word_count = 0;
    let mut last_word = None;
    for arc in &trace.arcs {
        match arc.word {
            Some(word) => {
                text.push_str(dict.text(word).unwrap_or(""));
                word_count += 1;
                last_word = Some(word);
                bounds.extend(arc.bounds.iter().map(|&end| Bound { end, raw: false }));
            }
            None => {
                let raw = keys.get(arc.start..arc.end).unwrap_or(&[]);
                text.push_str(&String::from_utf8_lossy(raw));
                last_word = None;
                bounds.push(Bound {
                    end: arc.end,
                    raw: true,
                });
            }
        }
    }
    let single_word = match trace.arcs.as_slice() {
        [only] => only.word,
        _ => None,
    };
    Sentence {
        text,
        score: trace.score,
        key_span: trace.arcs.last().map_or(0, |a| a.end),
        single_word,
        all_raw: trace.arcs.iter().all(|a| a.is_placeholder()),
        last_word,
        word_count,
        bounds,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::config::EngineConfig;
    use crate::scorer::Context;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use lingxi_pinyin::InputScheme;

    fn built(base: &Base, scheme: &str, keys: &[u8]) -> Lattice {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(base, &config, keys, Context::Start);
        lattice
    }

    #[test]
    fn single_word_sentence_is_static_shaped() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, "xiaohe", b"hcde");
        let s = sentences(&lattice, &base.dict, b"hcde", 3);
        assert_eq!(s[0].text, "好的");
        assert!(s[0].single_word.is_some() && !s[0].all_raw);
        assert_eq!(s[0].key_span, 4);
        assert_eq!(s[0].word_count, 1);
        assert_eq!(
            s[0].bounds,
            vec![Bound { end: 2, raw: false }, Bound { end: 4, raw: false }]
        );
        // 按文本去重：好的 只出现一次，其后是 好得 / 好+的 之类
        assert!(s.iter().skip(1).all(|x| x.text != "好的"));
        assert!(s.len() <= 3);
    }

    #[test]
    fn multi_word_sentence_and_last_word() {
        let base = sample_base_with_lm();
        let lattice = built(&base, "quanpin", b"woaibeijing");
        let s = sentences(&lattice, &base.dict, b"woaibeijing", 3);
        assert_eq!(s[0].text, "我爱北京");
        assert_eq!(s[0].single_word, None);
        assert_eq!(s[0].word_count, 3);
        let beijing = base.dict.entries().find(|e| e.text == "北京").unwrap().id;
        assert_eq!(s[0].last_word, Some(beijing));
        let ends: Vec<usize> = s[0].bounds.iter().map(|b| b.end).collect();
        assert_eq!(ends, vec![2, 4, 7, 11]);
    }

    #[test]
    fn raw_sentence_for_unreadable_keys() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, "quanpin", b"iu");
        let s = sentences(&lattice, &base.dict, b"iu", 3);
        assert_eq!(s.len(), 1);
        assert_eq!(s[0].text, "iu");
        assert!(s[0].all_raw && s[0].last_word.is_none() && s[0].single_word.is_none());
        assert_eq!(
            s[0].bounds,
            vec![Bound { end: 1, raw: true }, Bound { end: 2, raw: true }]
        );
    }

    #[test]
    fn empty_keys_give_no_sentence() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = Lattice::new(Context::Start);
        assert!(sentences(&lattice, &base.dict, b"", 3).is_empty());
    }
}
```

- [ ] **Step 2: 重写 `prefix.rs`**

整体替换为：

```rust
//! 前缀候选（spec §7.3 第 2 条）：从剩余键起点出发的每条音节路径查词，按
//! (覆盖长, 全精确音节在前, 转移分, id) 排序，按文本去重。转移分与 §7.2 同一套（`Scorer`）。
use std::collections::HashSet;

use lingxi_dict::{Dictionary, WordId};
use lingxi_pinyin::SyllableSpec;

use crate::base::Base;
use crate::config::EngineConfig;
use crate::dag::paths_from;
use crate::scorer::{Context, Scorer};

#[derive(Clone, Debug, PartialEq)]
pub struct Ranked {
    pub word_id: WordId,
    pub key_span: usize,
    pub syllables: usize,
    pub exact: bool,
    pub score: f32,
}

pub fn rank(base: &Base, config: &EngineConfig, keys: &[u8], ctx: Context) -> Vec<Ranked> {
    let scorer = Scorer::new(&base.dict, base.lm.as_ref(), config.backoff_penalty);
    let mut ranked = Vec::new();
    for path in paths_from(
        config.scheme,
        keys,
        0,
        config.max_word_syllables,
        config.max_paths_per_start,
    ) {
        let exact = path.specs.iter().all(SyllableSpec::is_exact);
        for word_id in base.dict.lookup(&path.specs) {
            ranked.push(Ranked {
                word_id,
                key_span: path.key_end(),
                syllables: path.specs.len(),
                exact,
                score: scorer.transition(ctx, word_id),
            });
        }
    }
    ranked.sort_by(|a, b| {
        b.key_span
            .cmp(&a.key_span)
            .then(b.exact.cmp(&a.exact))
            .then(b.score.total_cmp(&a.score))
            .then(a.word_id.cmp(&b.word_id))
    });
    dedupe_by_text(&base.dict, ranked)
}

fn dedupe_by_text(dict: &Dictionary, ranked: Vec<Ranked>) -> Vec<Ranked> {
    let mut seen: HashSet<&str> = HashSet::new();
    ranked
        .into_iter()
        .filter(|r| dict.text(r.word_id).is_some_and(|text| seen.insert(text)))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use lingxi_pinyin::InputScheme;

    fn ranked(base: &Base, scheme: &str, keys: &[u8], ctx: Context) -> Vec<Ranked> {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        rank(base, &config, keys, ctx)
    }

    fn texts<'a>(base: &'a Base, ranked: &[Ranked]) -> Vec<&'a str> {
        ranked
            .iter()
            .map(|r| base.dict.text(r.word_id).unwrap())
            .collect()
    }

    #[test]
    fn longest_cover_first_then_probability() {
        let base = Base::from_dictionary(sample_dictionary());
        let r = ranked(&base, "xiaohe", b"hcde", Context::Start);
        assert_eq!(
            texts(&base, &r),
            vec!["好的", "好得", "好", "号", "豪", "浩", "耗"]
        );
        assert_eq!(r[0].key_span, 4);
        assert!(r[0].exact && r[0].syllables == 2);
    }

    #[test]
    fn exact_tier_precedes_abbreviated_matches() {
        let base = Base::from_dictionary(sample_dictionary());
        let r = ranked(&base, "quanpin", b"xian", Context::Start);
        assert_eq!(texts(&base, &r), vec!["先", "西安", "线", "想", "西", "行"]);
        assert!(r[0].exact && r[1].exact && r[2].exact && !r[3].exact);
        assert_eq!(r[1].syllables, 2);
    }

    #[test]
    fn context_bigram_reorders_within_a_tier() {
        let base = sample_base_with_lm();
        let wo = base.dict.entries().find(|e| e.text == "我").unwrap().id;
        let r = ranked(&base, "quanpin", b"xian", Context::Word(wo));
        // 我→线 -0.2 命中，先/西安 回退：线 升到精确层第一
        assert_eq!(&texts(&base, &r)[..3], ["线", "先", "西安"]);
    }

    #[test]
    fn no_candidates_for_unreadable_keys_or_empty() {
        let base = Base::from_dictionary(sample_dictionary());
        assert!(ranked(&base, "quanpin", b"iu", Context::Start).is_empty());
        assert!(ranked(&base, "quanpin", b"", Context::Start).is_empty());
    }
}
```

- [ ] **Step 3: 写 `assemble.rs`（测试 + 实现）**

```rust
//! 候选列表（spec §7.3）：整句在前（单词退化为 `Static`，全占位为 `Raw`），前缀词随后，
//! 按文本去重。分页与首帧截断由 `Engine` 做。
use lingxi_dict::Dictionary;

use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::Sentence;
use crate::types::{Candidate, CandidateKind, TextRef};

pub fn assemble(sentence: Option<&Sentence>, ranked: &[Ranked], dict: &Dictionary) -> Vec<Candidate> {
    let mut out = Vec::new();
    let taken: Option<&str> = sentence.map(|s| s.text.as_str());
    if let Some(sentence) = sentence {
        out.push(sentence_candidate(sentence, dict));
    }
    for r in ranked {
        if taken.is_some() && dict.text(r.word_id) == taken {
            continue;
        }
        out.push(Candidate {
            text: TextRef::Static { word_id: r.word_id },
            key_span: span(r.key_span),
            kind: if r.syllables == 1 {
                CandidateKind::Char
            } else {
                CandidateKind::Word
            },
        });
    }
    out
}

fn sentence_candidate(sentence: &Sentence, dict: &Dictionary) -> Candidate {
    let key_span = span(sentence.key_span);
    match sentence.single_word {
        Some(word_id) => Candidate {
            text: TextRef::Static { word_id },
            key_span,
            kind: if dict.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
                CandidateKind::Char
            } else {
                CandidateKind::Word
            },
        },
        None => Candidate {
            text: TextRef::Owned(sentence.text.clone()),
            key_span,
            kind: if sentence.all_raw {
                CandidateKind::Raw
            } else {
                CandidateKind::Sentence
            },
        },
    }
}

/// 键数 ≤ 48，转 u16 不会截断；仍用饱和转换守住不变量。
fn span(n: usize) -> u16 {
    u16::try_from(n).unwrap_or(u16::MAX)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::candidates::prefix::rank;
    use crate::candidates::sentence::sentences;
    use crate::config::EngineConfig;
    use crate::lattice::Lattice;
    use crate::scorer::Context;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use lingxi_pinyin::InputScheme;

    fn list(base: &Base, scheme: &str, keys: &[u8]) -> Vec<Candidate> {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(base, &config, keys, Context::Start);
        let s = sentences(&lattice, &base.dict, keys, 3);
        let r = rank(base, &config, keys, Context::Start);
        assemble(s.first(), &r, &base.dict)
    }

    fn text<'a>(base: &'a Base, c: &'a Candidate) -> &'a str {
        match &c.text {
            TextRef::Static { word_id } => base.dict.text(*word_id).unwrap(),
            TextRef::Owned(s) => s,
        }
    }

    #[test]
    fn single_word_sentence_dedupes_with_prefix_list() {
        let base = Base::from_dictionary(sample_dictionary());
        let list = list(&base, "xiaohe", b"hcde");
        let texts: Vec<&str> = list.iter().map(|c| text(&base, c)).collect();
        assert_eq!(texts, vec!["好的", "好得", "好", "号", "豪", "浩", "耗"]);
        assert!(matches!(list[0].text, TextRef::Static { .. }));
        assert_eq!(list[0].kind, CandidateKind::Word);
        assert_eq!(list[2].kind, CandidateKind::Char);
    }

    #[test]
    fn multi_word_sentence_is_owned_and_first() {
        let base = sample_base_with_lm();
        let list = list(&base, "quanpin", b"woaibeijing");
        assert_eq!(text(&base, &list[0]), "我爱北京");
        assert_eq!(list[0].kind, CandidateKind::Sentence);
        assert_eq!(list[0].key_span, 11);
        assert!(matches!(list[0].text, TextRef::Owned(_)));
        assert_eq!(text(&base, &list[1]), "我");
    }

    #[test]
    fn raw_sentence_for_unreadable_keys() {
        let base = Base::from_dictionary(sample_dictionary());
        let list = list(&base, "quanpin", b"iu");
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].kind, CandidateKind::Raw);
        assert_eq!(text(&base, &list[0]), "iu");
        assert_eq!(list[0].key_span, 2);
    }

    #[test]
    fn empty_keys_give_empty_list() {
        let base = Base::from_dictionary(sample_dictionary());
        assert!(list(&base, "quanpin", b"").is_empty());
    }
}
```

`candidates/mod.rs` 改为：

```rust
pub mod assemble;
pub mod prefix;
pub mod sentence;
```

- [ ] **Step 4: 让 crate 在 Task 10 之前能编译：临时改 `preedit.rs` 与 `engine.rs` 的引用**

`prefix::Ranked` 不再有 `bounds`，`preedit.rs` 与 `engine.rs` 会编译失败。Task 10 会重写 `preedit.rs`、Task 11 重写 `engine.rs`；为让本任务能单独通过测试，先做最小改动：
- `preedit.rs`：`build_preedit(keys: &[u8], top: Option<&Ranked>)` 里 `let bounds = top.map_or(&[][..], |r| r.bounds.as_slice());` 改为 `let bounds: &[usize] = top.map_or(&[][..], |r| { let _ = r; &[][..] });`——preedit 暂时全 Raw；其测试里的 `top(bounds)` 构造去掉 `bounds` 字段并把两个依赖分组的测试临时 `#[ignore]`（Task 10 会删掉整个测试模块重写）。
- `engine.rs`：`rank(&self.base.dict, self.config.scheme, &self.keys, &self.config)` 改为 `rank(&self.base, &self.config, &self.keys, crate::scorer::Context::Start)`；`to_candidate` 不变。

Run: `cargo test -p lingxi-engine 2>&1 | tail -15`
Expected: 除被 `#[ignore]` 的两个 preedit 测试外全部通过；`tests/golden.rs` 里 `quanpin_xian_keeps_both_splits` 现在因顺序变化可能失败——这是预期，Task 11 重写黄金用例；本步只要求 `candidates::`、`lattice::`、`scorer::`、`config::`、`testkit::` 全绿：`cargo test -p lingxi-engine --lib 2>&1 | tail -5`。

- [ ] **Step 5: 提交（中间态：`tests/golden.rs` 的 `xian` 用例与两个 preedit 测试暂时失败/忽略，Task 10–11 收口；本任务不跑 clippy）**

```bash
cargo fmt --all
git add crates/lingxi-engine/src
git commit -m "feat(engine): 整句候选、精确优先的前缀分层与候选组装"
```

---

### Task 10: `composition.rs` 与 `preedit.rs`

**Files:**
- Create: `crates/lingxi-engine/src/composition.rs`
- Modify: `crates/lingxi-engine/src/preedit.rs`（重写）
- Modify: `crates/lingxi-engine/src/lib.rs`（`pub mod composition;`）

**Interfaces:**
- Consumes: `lingxi_pinyin::quanpin::SEPARATOR_KEY`、Task 9 `Sentence`/`Bound`、`crate::types::{PreeditKind, PreeditSegment}`。
- Produces: `composition::Segment { pub text: String, pub last_word: Option<WordId>, pub keys: Vec<u8> }`；`composition::Composition { pub segments: Vec<Segment>, pub keys: Vec<u8>, pub truncated: bool }`（`Default`）：`total_keys()`、`is_empty()`、`committed_text() -> String`、`last_word() -> Option<WordId>`、`push_key(key, max_keys) -> Push`、`pop_key() -> bool`、`commit_partial(text, last_word, span)`、`restore_segment() -> bool`、`clear()`；`composition::Push { Pushed, Truncated, Ignored }`；`preedit::build_preedit(composition: &Composition, sentence: Option<&Sentence>) -> Vec<PreeditSegment>`（crate 内 `pub(crate)`）。Task 11 用。

- [ ] **Step 1: 写 `composition.rs`（测试 + 实现）**

```rust
//! 一次合成的纯数据：已上屏段与剩余键。不查词、不打分；引擎据此决定词图是追加还是重放。
use lingxi_dict::WordId;
use lingxi_pinyin::quanpin::SEPARATOR_KEY;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Segment {
    pub text: String,
    /// 段末词（供下一段的首词上下文）；`Raw` 上屏没有。
    pub last_word: Option<WordId>,
    /// 这一段消耗的键，退格恢复时放回剩余键。
    pub keys: Vec<u8>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Composition {
    pub segments: Vec<Segment>,
    /// 剩余（未上屏）键。
    pub keys: Vec<u8>,
    /// 达到键数上限后有字符被丢弃。
    pub truncated: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Push {
    Pushed,
    Truncated,
    Ignored,
}

impl Composition {
    pub fn total_keys(&self) -> usize {
        self.segments.iter().map(|s| s.keys.len()).sum::<usize>() + self.keys.len()
    }

    pub fn is_empty(&self) -> bool {
        self.segments.is_empty() && self.keys.is_empty()
    }

    pub fn committed_text(&self) -> String {
        self.segments.iter().map(|s| s.text.as_str()).collect()
    }

    pub fn last_word(&self) -> Option<WordId> {
        self.segments.last().and_then(|s| s.last_word)
    }

    /// 非法键忽略；键总数（含段内）达到上限时丢弃并标记。
    pub fn push_key(&mut self, key: u8, max_keys: usize) -> Push {
        if !(key.is_ascii_lowercase() || key == SEPARATOR_KEY) {
            return Push::Ignored;
        }
        if self.total_keys() >= max_keys {
            self.truncated = true;
            return Push::Truncated;
        }
        self.keys.push(key);
        Push::Pushed
    }

    /// 删一个剩余键；总是清掉 `truncated`。没有剩余键返回 false。
    pub fn pop_key(&mut self) -> bool {
        self.truncated = false;
        self.keys.pop().is_some()
    }

    /// 把剩余键的前 `span` 个连同文本存成一段；`span` 超出剩余键数按全部算。
    pub fn commit_partial(&mut self, text: String, last_word: Option<WordId>, span: usize) {
        let span = span.min(self.keys.len());
        let rest = self.keys.split_off(span);
        let keys = std::mem::replace(&mut self.keys, rest);
        self.segments.push(Segment {
            text,
            last_word,
            keys,
        });
    }

    /// 剩余键为空时弹出末段、其键回到剩余键；否则不动返回 false。
    pub fn restore_segment(&mut self) -> bool {
        if !self.keys.is_empty() {
            return false;
        }
        match self.segments.pop() {
            Some(segment) => {
                self.keys = segment.keys;
                true
            }
            None => false,
        }
    }

    pub fn clear(&mut self) {
        self.segments.clear();
        self.keys.clear();
        self.truncated = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn typed(keys: &[u8]) -> Composition {
        let mut c = Composition::default();
        for &k in keys {
            assert_eq!(c.push_key(k, 48), Push::Pushed);
        }
        c
    }

    #[test]
    fn push_ignores_invalid_and_truncates_at_limit() {
        let mut c = Composition::default();
        assert_eq!(c.push_key(b'1', 48), Push::Ignored);
        assert_eq!(c.push_key(b'H', 48), Push::Ignored);
        assert_eq!(c.push_key(b'\'', 48), Push::Pushed);
        let mut c = typed(b"ab");
        assert_eq!(c.push_key(b'c', 2), Push::Truncated);
        assert!(c.truncated && c.keys == b"ab");
        assert!(c.pop_key() && !c.truncated);
    }

    #[test]
    fn partial_commit_moves_keys_into_a_segment() {
        let mut c = typed(b"nihao");
        c.commit_partial("你".into(), Some(3), 2);
        assert_eq!(c.keys, b"hao");
        assert_eq!(c.segments[0].keys, b"ni");
        assert_eq!(c.committed_text(), "你");
        assert_eq!(c.last_word(), Some(3));
        assert_eq!(c.total_keys(), 5);
        c.commit_partial("好".into(), None, 99);
        assert!(c.keys.is_empty() && c.segments.len() == 2 && c.last_word().is_none());
    }

    #[test]
    fn restore_only_when_no_keys_remain() {
        let mut c = typed(b"nihao");
        c.commit_partial("你".into(), Some(3), 2);
        assert!(!c.restore_segment());
        while c.pop_key() {}
        assert!(c.restore_segment());
        assert_eq!(c.keys, b"ni");
        assert!(c.segments.is_empty());
        assert!(!c.restore_segment());
    }

    #[test]
    fn limit_counts_segment_keys_too() {
        let mut c = typed(b"ab");
        c.commit_partial("x".into(), None, 2);
        assert_eq!(c.push_key(b'c', 2), Push::Truncated);
        c.clear();
        assert!(c.is_empty() && !c.truncated);
    }
}
```

`lib.rs` 加 `pub mod composition;`。

- [ ] **Step 2: 重写 `preedit.rs`**

```rust
//! preedit：已上屏段各成一个 `Committed`；剩余键按最优整句路径的音节边界分 `Pending`，
//! 占位弧 `Raw`。整句路径必然全覆盖；没有整句（剩余键为空）时只有已上屏段。
use crate::candidates::sentence::Sentence;
use crate::composition::Composition;
use crate::types::{PreeditKind, PreeditSegment};

pub(crate) fn build_preedit(
    composition: &Composition,
    sentence: Option<&Sentence>,
) -> Vec<PreeditSegment> {
    let mut out: Vec<PreeditSegment> = composition
        .segments
        .iter()
        .map(|s| PreeditSegment {
            text: s.text.clone(),
            kind: PreeditKind::Committed,
        })
        .collect();
    let keys = composition.keys.as_slice();
    let mut prev = 0;
    for bound in sentence.map_or(&[][..], |s| s.bounds.as_slice()) {
        let end = bound.end.min(keys.len());
        if end <= prev {
            continue;
        }
        let kind = if bound.raw {
            PreeditKind::Raw
        } else {
            PreeditKind::Pending
        };
        out.push(segment(&keys[prev..end], kind));
        prev = end;
    }
    if prev < keys.len() {
        out.push(segment(&keys[prev..], PreeditKind::Raw));
    }
    out
}

fn segment(keys: &[u8], kind: PreeditKind) -> PreeditSegment {
    PreeditSegment {
        text: String::from_utf8_lossy(keys).into_owned(),
        kind,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::candidates::sentence::Bound;
    use crate::composition::Segment;

    fn sentence(bounds: Vec<Bound>) -> Sentence {
        Sentence {
            text: String::new(),
            score: 0.0,
            key_span: bounds.last().map_or(0, |b| b.end),
            single_word: None,
            all_raw: false,
            last_word: None,
            word_count: 0,
            bounds,
        }
    }

    fn bound(end: usize, raw: bool) -> Bound {
        Bound { end, raw }
    }

    fn typed(keys: &[u8]) -> Composition {
        Composition {
            segments: Vec::new(),
            keys: keys.to_vec(),
            truncated: false,
        }
    }

    fn texts(segments: &[PreeditSegment]) -> Vec<(&str, PreeditKind)> {
        segments.iter().map(|s| (s.text.as_str(), s.kind)).collect()
    }

    #[test]
    fn groups_keys_by_syllable_bounds() {
        let s = sentence(vec![bound(2, false), bound(4, false)]);
        assert_eq!(
            texts(&build_preedit(&typed(b"hcde"), Some(&s))),
            vec![("hc", PreeditKind::Pending), ("de", PreeditKind::Pending)]
        );
    }

    #[test]
    fn placeholder_bounds_are_raw_and_committed_segments_lead() {
        let mut c = typed(b"iai");
        c.segments.push(Segment {
            text: "我".into(),
            last_word: Some(1),
            keys: b"wo".to_vec(),
        });
        let s = sentence(vec![bound(1, true), bound(3, false)]);
        assert_eq!(
            texts(&build_preedit(&c, Some(&s))),
            vec![
                ("我", PreeditKind::Committed),
                ("i", PreeditKind::Raw),
                ("ai", PreeditKind::Pending)
            ]
        );
    }

    #[test]
    fn missing_sentence_shows_keys_raw_and_empty_is_empty() {
        assert_eq!(
            texts(&build_preedit(&typed(b"abc"), None)),
            vec![("abc", PreeditKind::Raw)]
        );
        assert!(build_preedit(&Composition::default(), None).is_empty());
    }

    #[test]
    fn out_of_range_bounds_are_clamped_not_panicking() {
        let s = sentence(vec![bound(9, false)]);
        assert_eq!(
            texts(&build_preedit(&typed(b"ab"), Some(&s))),
            vec![("ab", PreeditKind::Pending)]
        );
    }
}
```

`engine.rs` 里 `build_preedit(&self.keys, ranked.first())` 现在不匹配——在本任务里把 `engine.rs::frame` 的那一行临时改为 `let preedit = Vec::new();` 并删掉 `use crate::preedit::build_preedit;`（Task 11 立刻重写整个 `engine.rs`）。本任务与 Task 9 都是中间态：只跑 `--lib` 测试，clippy 留到 Task 11 末尾。

- [ ] **Step 3: 跑测试**

Run: `cargo test -p lingxi-engine --lib composition:: preedit:: 2>&1 | tail -8`
Expected: 4 + 4 通过。

- [ ] **Step 4: 提交**

```bash
cargo fmt --all
git add crates/lingxi-engine/src
git commit -m "feat(engine): 合成状态数据与按整句路径分组的 preedit"
```

---

### Task 11: `engine.rs` 状态机、黄金用例、事件流性质测试

**Files:**
- Modify: `crates/lingxi-engine/src/engine.rs`（重写）
- Modify: `crates/lingxi-engine/src/lib.rs`（re-export 不变，删掉「本计划只实现前缀候选」注释）
- Modify: `crates/lingxi-engine/tests/golden.rs`（重写）
- Modify: `crates/lingxi-engine/tests/engine_prop.rs`

**Interfaces:**
- Consumes: Task 8–10 全部。
- Produces: `Engine::new(Base, EngineConfig)`、`config()`、`keys() -> &[u8]`（剩余键）、`segment_count() -> usize`、`handle(KeyEvent) -> Frame`、`frame() -> Frame`、`candidates(offset, limit)`、`predictions(limit)`、`reset()`、`resolve(&TextRef) -> &str`；`pub(crate) fn scorer(&self) -> Scorer<'_>`（Task 12 用）。

- [ ] **Step 1: 重写黄金用例（先失败）**

`crates/lingxi-engine/tests/golden.rs` 整体替换为：

```rust
//! 样例词库（可选样例语言模型）上的端到端黄金用例（spec §11.1）。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::testkit::{sample_base_with_lm, sample_dictionary};
use lingxi_engine::{
    Base, CandidateKind, Engine, EngineConfig, Frame, InputScheme, KeyEvent, PreeditKind,
    PreeditSegment, TextRef,
};

fn engine(scheme: &str) -> Engine {
    Engine::new(
        Base::from_dictionary(sample_dictionary()),
        EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
    )
}

fn engine_lm(scheme: &str) -> Engine {
    Engine::new(
        sample_base_with_lm(),
        EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
    )
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    frame
}

fn texts<'a>(engine: &'a Engine, frame: &'a Frame) -> Vec<&'a str> {
    frame
        .candidates
        .iter()
        .map(|c| engine.resolve(&c.text))
        .collect()
}

fn preedit(frame: &Frame) -> Vec<(&str, PreeditKind)> {
    frame
        .preedit
        .iter()
        .map(|s| (s.text.as_str(), s.kind))
        .collect()
}

#[test]
fn xiaohe_hcde_gives_haode() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hcde");
    assert_eq!(
        texts(&engine, &frame),
        ["好的", "好得", "好", "号", "豪", "浩", "耗"]
    );
    assert_eq!(frame.candidates[0].key_span, 4);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    assert!(matches!(frame.candidates[0].text, TextRef::Static { .. }));
    assert_eq!(
        preedit(&frame),
        [("hc", PreeditKind::Pending), ("de", PreeditKind::Pending)]
    );
    assert!(!frame.has_more && !frame.truncated && frame.commit.is_none());
}

#[test]
fn quanpin_nihao() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "nihao");
    assert_eq!(texts(&engine, &frame), ["你好", "你", "泥"]);
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(
        preedit(&frame),
        [("ni", PreeditKind::Pending), ("hao", PreeditKind::Pending)]
    );
}

#[test]
fn quanpin_xian_exact_tier_first() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xian");
    assert_eq!(texts(&engine, &frame), ["先", "西安", "线", "想", "西", "行"]);
    let xian = &frame.candidates[1];
    assert_eq!(xian.key_span, 4);
    assert_eq!(xian.kind, CandidateKind::Word);
}

#[test]
fn apostrophe_forces_the_split() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xi'an");
    assert_eq!(texts(&engine, &frame)[0], "西安");
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(
        preedit(&frame),
        [("xi'", PreeditKind::Pending), ("an", PreeditKind::Pending)]
    );
}

#[test]
fn apostrophe_between_words_stays_with_the_previous_syllable() {
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "wo'ai");
    assert_eq!(texts(&engine, &frame)[0], "我爱");
    assert_eq!(
        preedit(&frame),
        [("wo'", PreeditKind::Pending), ("ai", PreeditKind::Pending)]
    );
}

#[test]
fn backspace_keeps_partial_matches() {
    let mut engine = engine("xiaohe");
    type_keys(&mut engine, "hcde");
    let frame = engine.handle(KeyEvent::Backspace);
    assert_eq!(texts(&engine, &frame)[0], "好的");
    assert_eq!(frame.candidates[0].key_span, 3);
    assert_eq!(
        preedit(&frame),
        [("hc", PreeditKind::Pending), ("d", PreeditKind::Pending)]
    );
}

#[test]
fn single_syllable_candidates_are_chars_and_paging_matches() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hc");
    assert_eq!(texts(&engine, &frame), ["好", "号", "豪", "浩", "耗"]);
    assert!(frame.candidates.iter().all(|c| c.kind == CandidateKind::Char));
    assert_eq!(engine.candidates(1, 2), frame.candidates[1..3].to_vec());
    assert!(engine.candidates(10, 5).is_empty());
}

#[test]
fn unreadable_keys_become_a_raw_candidate() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "iu");
    assert_eq!(texts(&engine, &frame), ["iu"]);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Raw);
    assert_eq!(
        frame.preedit,
        vec![PreeditSegment {
            text: "iu".into(),
            kind: PreeditKind::Raw
        }]
    );
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("iu"));
    assert!(engine.predictions(3).is_empty());
}

#[test]
fn language_model_flips_woxian() {
    let mut with = engine_lm("quanpin");
    let frame = type_keys(&mut with, "woxian");
    assert_eq!(texts(&with, &frame)[0], "我线");
    assert_eq!(frame.candidates[0].kind, CandidateKind::Sentence);
    assert_eq!(frame.candidates[0].key_span, 6);
    assert!(matches!(frame.candidates[0].text, TextRef::Owned(_)));
    let mut without = engine("quanpin");
    assert_eq!(texts(&without, &type_keys(&mut without, "woxian"))[0], "我先");
}

#[test]
fn sentence_woaibeijing_and_preedit_follows_best_path() {
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "woaibeijing");
    assert_eq!(texts(&engine, &frame)[0], "我爱北京");
    assert_eq!(
        preedit(&frame),
        [
            ("wo", PreeditKind::Pending),
            ("ai", PreeditKind::Pending),
            ("bei", PreeditKind::Pending),
            ("jing", PreeditKind::Pending)
        ]
    );
    assert_eq!(texts(&engine, &frame)[1], "我");
}

#[test]
fn partial_commit_then_space_commits_whole_text() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "nihao");
    let frame = engine.handle(KeyEvent::Select(1)); // 你
    assert!(frame.commit.is_none());
    assert_eq!(engine.segment_count(), 1);
    assert_eq!(engine.keys(), b"hao");
    assert_eq!(
        preedit(&frame),
        [("你", PreeditKind::Committed), ("hao", PreeditKind::Pending)]
    );
    assert_eq!(texts(&engine, &frame), ["好", "号", "豪", "浩", "耗"]);
    assert_eq!(frame.candidates[0].key_span, 3);
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
    assert_eq!(engine.segment_count(), 0);
}

#[test]
fn backspace_restores_the_segment() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "nihao");
    engine.handle(KeyEvent::Select(1));
    for _ in 0..3 {
        engine.handle(KeyEvent::Backspace);
    }
    assert!(engine.keys().is_empty() && engine.segment_count() == 1);
    let frame = engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"ni");
    assert_eq!(engine.segment_count(), 0);
    assert_eq!(preedit(&frame), [("ni", PreeditKind::Pending)]);
    assert_eq!(texts(&engine, &frame)[0], "你");
    let frame = engine.handle(KeyEvent::Backspace);
    let frame2 = engine.handle(KeyEvent::Backspace);
    assert_eq!(frame.preedit.len(), 1);
    assert!(frame2.preedit.is_empty() && frame2.commit.is_none());
}

#[test]
fn enter_commits_segments_plus_raw_keys() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "nihao");
    engine.handle(KeyEvent::Select(1));
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("你hao"));
    assert!(engine.keys().is_empty() && engine.segment_count() == 0);
    assert!(engine.predictions(3).is_empty());
    assert!(engine.handle(KeyEvent::Enter).commit.is_none());
}

#[test]
fn predictions_follow_last_commit_escape_keeps_it_reset_clears_it() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "wo");
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("我"));
    let predicted: Vec<&str> = engine
        .predictions(3)
        .iter()
        .map(|c| engine.resolve(&c.text))
        .collect();
    assert_eq!(predicted, ["线", "是", "爱"]);
    assert!(engine.predictions(3).iter().all(|c| c.key_span == 0));
    // 上下文延续到下一次合成：我→爱 命中 bigram
    let frame = type_keys(&mut engine, "ai");
    assert_eq!(texts(&engine, &frame)[0], "爱");
    engine.handle(KeyEvent::Escape);
    assert!(engine.keys().is_empty());
    assert_eq!(engine.predictions(1).len(), 1);
    engine.reset();
    assert!(engine.predictions(1).is_empty());
}

#[test]
fn select_out_of_range_and_space_without_candidates_echo() {
    let mut engine = engine("xiaohe");
    let before = type_keys(&mut engine, "hc");
    assert_eq!(engine.handle(KeyEvent::Select(50)), before);
    engine.handle(KeyEvent::Escape);
    let empty = engine.handle(KeyEvent::Space);
    assert_eq!(empty, Frame::default());
}

#[test]
fn no_language_model_still_converts_sentences() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "woshizhongguo");
    assert_eq!(texts(&engine, &frame)[0], "我是中国");
    assert_eq!(frame.candidates[0].kind, CandidateKind::Sentence);
    assert!(engine.predictions(3).is_empty());
}
```

Run: `cargo test -p lingxi-engine --test golden 2>&1 | tail -5`
Expected: 编译失败（`segment_count` 等不存在）。

- [ ] **Step 2: 重写 `engine.rs`**

```rust
//! 引擎门面：事件 → 合成状态 → 词图 → 候选/preedit → `Frame`。按键路径永不 panic、永不
//! 返回错误：非法键忽略，越界选择回显，上下文变化整体重放。
use lingxi_dict::WordId;

use crate::base::Base;
use crate::candidates::assemble::assemble;
use crate::candidates::prefix::rank;
use crate::candidates::sentence::{Sentence, sentences};
use crate::composition::{Composition, Push};
use crate::config::EngineConfig;
use crate::constants::SENTENCE_ALTERNATIVES;
use crate::lattice::Lattice;
use crate::preedit::build_preedit;
use crate::scorer::{Context, Scorer};
use crate::types::{Candidate, CandidateKind, Frame, KeyEvent, TextRef};

pub struct Engine {
    base: Base,
    config: EngineConfig,
    composition: Composition,
    lattice: Lattice,
    /// 上一次上屏的末词，作为下一次合成的首词上下文；`reset()` 清空。
    last_commit_word: Option<WordId>,
}

impl Engine {
    pub fn new(base: Base, config: EngineConfig) -> Engine {
        Engine {
            base,
            config,
            composition: Composition::default(),
            lattice: Lattice::new(Context::Start),
            last_commit_word: None,
        }
    }

    pub fn config(&self) -> &EngineConfig {
        &self.config
    }

    /// 剩余（未上屏）按键。
    pub fn keys(&self) -> &[u8] {
        &self.composition.keys
    }

    /// 本次合成里已上屏的段数。
    pub fn segment_count(&self) -> usize {
        self.composition.segments.len()
    }

    pub fn handle(&mut self, event: KeyEvent) -> Frame {
        let commit = match event {
            KeyEvent::Char(key) => {
                self.push_key(key);
                None
            }
            KeyEvent::Backspace => {
                self.backspace();
                None
            }
            KeyEvent::Escape => {
                self.composition.clear();
                self.relattice();
                None
            }
            KeyEvent::Space => self.select(0),
            KeyEvent::Select(index) => self.select(usize::from(index)),
            KeyEvent::Enter => self.enter(),
        };
        let mut frame = self.frame();
        frame.commit = commit;
        frame
    }

    pub fn reset(&mut self) {
        self.composition.clear();
        self.last_commit_word = None;
        self.relattice();
    }

    pub fn frame(&self) -> Frame {
        let (sentence, candidates) = self.candidate_list();
        let preedit = build_preedit(&self.composition, sentence.as_ref());
        let has_more = candidates.len() > self.config.max_candidates;
        Frame {
            preedit,
            candidates: candidates
                .into_iter()
                .take(self.config.max_candidates)
                .collect(),
            commit: None,
            has_more,
            truncated: self.composition.truncated,
        }
    }

    /// 展开面板分页：每次重算全表再切片（缓存留给分期 5）。
    pub fn candidates(&self, offset: usize, limit: usize) -> Vec<Candidate> {
        self.candidate_list()
            .1
            .into_iter()
            .skip(offset)
            .take(limit)
            .collect()
    }

    /// 当前上下文词的 bigram 后继；无语言模型或无上下文词为空。何时展示由宿主决定。
    pub fn predictions(&self, limit: usize) -> Vec<Candidate> {
        let (Some(lm), Some(word)) = (self.base.lm.as_ref(), self.context_word()) else {
            return Vec::new();
        };
        lm.successors(Some(word), limit)
            .into_iter()
            .map(|(word_id, _)| Candidate {
                text: TextRef::Static { word_id },
                key_span: 0,
                kind: kind_of(&self.base, word_id),
            })
            .collect()
    }

    pub fn resolve<'a>(&'a self, text: &'a TextRef) -> &'a str {
        match text {
            TextRef::Static { word_id } => self.base.dict.text(*word_id).unwrap_or(""),
            TextRef::Owned(owned) => owned,
        }
    }

    pub(crate) fn scorer(&self) -> Scorer<'_> {
        Scorer::new(
            &self.base.dict,
            self.base.lm.as_ref(),
            self.config.backoff_penalty,
        )
    }

    fn sentence_list(&self) -> Vec<Sentence> {
        sentences(
            &self.lattice,
            &self.base.dict,
            &self.composition.keys,
            SENTENCE_ALTERNATIVES,
        )
    }

    fn candidate_list(&self) -> (Option<Sentence>, Vec<Candidate>) {
        let mut list = self.sentence_list();
        let sentence = (!list.is_empty()).then(|| list.swap_remove(0));
        let ranked = rank(
            &self.base,
            &self.config,
            &self.composition.keys,
            self.context(),
        );
        let candidates = assemble(sentence.as_ref(), &ranked, &self.base.dict);
        (sentence, candidates)
    }

    fn context_word(&self) -> Option<WordId> {
        self.composition.last_word().or(self.last_commit_word)
    }

    fn context(&self) -> Context {
        self.context_word().map_or(Context::Start, Context::Word)
    }

    fn relattice(&mut self) {
        let ctx = self.context();
        self.lattice
            .rebuild(&self.base, &self.config, &self.composition.keys, ctx);
    }

    fn push_key(&mut self, key: u8) {
        if self.composition.push_key(key, self.config.max_keys) == Push::Pushed {
            self.lattice
                .push_key(&self.base, &self.config, &self.composition.keys);
        }
    }

    fn backspace(&mut self) {
        if self.composition.pop_key() {
            self.lattice.pop_key();
        } else if self.composition.restore_segment() {
            self.relattice();
        }
    }

    /// 越界回显；全覆盖候选上屏；部分候选追加成段并以其为上下文重放。
    fn select(&mut self, index: usize) -> Option<String> {
        let (sentence, candidates) = self.candidate_list();
        let candidate = candidates.get(index)?;
        let text = self.resolve(&candidate.text).to_string();
        let span = usize::from(candidate.key_span);
        let last_word = match &candidate.text {
            TextRef::Static { word_id } => Some(*word_id),
            TextRef::Owned(_) => sentence.as_ref().and_then(|s| s.last_word),
        };
        if span >= self.composition.keys.len() {
            let commit = self.composition.committed_text() + &text;
            self.last_commit_word = last_word;
            self.composition.clear();
            self.relattice();
            return Some(commit);
        }
        self.composition.commit_partial(text, last_word, span);
        self.relattice();
        None
    }

    /// 已上屏段文本 + 剩余原始字母；合成为空回显。
    fn enter(&mut self) -> Option<String> {
        if self.composition.is_empty() {
            return None;
        }
        let raw = String::from_utf8_lossy(&self.composition.keys).into_owned();
        let commit = self.composition.committed_text() + &raw;
        self.last_commit_word = if self.composition.keys.is_empty() {
            self.composition.last_word()
        } else {
            None
        };
        self.composition.clear();
        self.relattice();
        Some(commit)
    }
}

fn kind_of(base: &Base, word_id: WordId) -> CandidateKind {
    if base.dict.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
        CandidateKind::Char
    } else {
        CandidateKind::Word
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::sample_dictionary;
    use lingxi_pinyin::InputScheme;

    fn engine() -> Engine {
        Engine::new(
            Base::from_dictionary(sample_dictionary()),
            EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
        )
    }

    #[test]
    fn ignores_keys_outside_the_alphabet() {
        let mut engine = engine();
        for key in [b'h', b'1', b'H', b' '] {
            engine.handle(KeyEvent::Char(key));
        }
        assert_eq!(engine.keys(), b"h");
    }

    #[test]
    fn truncates_at_max_keys_and_recovers_on_backspace() {
        let mut engine = engine();
        let mut frame = Frame::default();
        for _ in 0..49 {
            frame = engine.handle(KeyEvent::Char(b'a'));
        }
        assert!(frame.truncated);
        assert_eq!(engine.keys().len(), 48);
        let frame = engine.handle(KeyEvent::Backspace);
        assert!(!frame.truncated);
        assert_eq!(engine.keys().len(), 47);
    }

    #[test]
    fn escape_and_reset_clear_everything() {
        let mut engine = engine();
        engine.handle(KeyEvent::Char(b'h'));
        let frame = engine.handle(KeyEvent::Escape);
        assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
        engine.handle(KeyEvent::Char(b'h'));
        engine.reset();
        assert!(engine.keys().is_empty());
    }

    #[test]
    fn resolves_owned_and_static_text() {
        let engine = engine();
        assert_eq!(engine.resolve(&TextRef::Owned("x".into())), "x");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 0 }), "啊");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 9999 }), "");
    }

    #[test]
    fn config_is_exposed() {
        assert_eq!(engine().config().max_keys, 48);
    }
}
```

`lib.rs` 顶部注释改为 `//! 引擎门面：按键 → Frame。平台无关；整句转换、上屏与联想在此 crate，学习在 lingxi-learning（分期 4）。`

- [ ] **Step 3: 扩事件流性质测试**

`crates/lingxi-engine/tests/engine_prop.rs` 整体替换为：

```rust
//! 任意事件流不 panic，且 Frame 自洽：Pending/Raw 段的字节数 == 剩余键数，Committed 段数
//! == 已上屏段数，键数 ≤ 48，候选 ≤ 64 且覆盖 ≤ 剩余键数，commit 文本非空。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::testkit::{sample_base_with_lm, sample_dictionary};
use lingxi_engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent, PreeditKind};
use proptest::prelude::*;

fn event() -> impl Strategy<Value = KeyEvent> {
    prop_oneof![
        6 => (97u8..=122).prop_map(KeyEvent::Char),
        1 => any::<u8>().prop_map(KeyEvent::Char),
        2 => Just(KeyEvent::Backspace),
        1 => Just(KeyEvent::Escape),
        2 => Just(KeyEvent::Space),
        1 => Just(KeyEvent::Enter),
        2 => (0u16..8).prop_map(KeyEvent::Select),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn never_panics_and_keeps_invariants(
        events in prop::collection::vec(event(), 0..80),
        xiaohe in any::<bool>(),
        with_lm in any::<bool>(),
    ) {
        let scheme = if xiaohe { InputScheme::by_name("xiaohe").unwrap() } else { InputScheme::QuanPin };
        let base = if with_lm { sample_base_with_lm() } else { Base::from_dictionary(sample_dictionary()) };
        let mut engine = Engine::new(base, EngineConfig::new(scheme));
        for event in events {
            let frame = engine.handle(event);
            let pending: usize = frame
                .preedit
                .iter()
                .filter(|s| s.kind != PreeditKind::Committed)
                .map(|s| s.text.len())
                .sum();
            let committed = frame.preedit.iter().filter(|s| s.kind == PreeditKind::Committed).count();
            prop_assert_eq!(pending, engine.keys().len());
            prop_assert_eq!(committed, engine.segment_count());
            prop_assert!(engine.keys().len() <= 48);
            prop_assert!(frame.candidates.len() <= 64);
            prop_assert!(frame.candidates.iter().all(|c| usize::from(c.key_span) <= engine.keys().len()));
            if let Some(commit) = &frame.commit {
                prop_assert!(!commit.is_empty());
                prop_assert!(engine.keys().is_empty() && engine.segment_count() == 0);
            }
            prop_assert!(engine.predictions(5).len() <= 5);
            let _ = engine.candidates(3, 7);
        }
    }
}
```

- [ ] **Step 4: 跑全 crate 测试与 clippy**

Run: `cargo test -p lingxi-engine 2>&1 | tail -12 && cargo clippy -p lingxi-engine --all-targets --all-features -- -D warnings`
Expected: 全部通过（含 golden 16 个、engine_prop、lattice_prop）；clippy 干净。若 `backspace_restores_the_segment` 最后两帧断言不符，检查 `Composition::pop_key` 在剩余键为空时返回 false 后 `restore_segment` 是否被调用两次——第一次 Backspace 恢复段（`keys = "ni"`），第二次删 `i`，第三次删 `n`，第四次什么都不做。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
git add crates/lingxi-engine
git commit -m "feat(engine): 上屏状态机、整句候选接入 Frame、联想与黄金用例"
```

---

### Task 12: `explain.rs` 与 `Engine::explain`

**Files:**
- Create: `crates/lingxi-engine/src/explain.rs`
- Modify: `crates/lingxi-engine/src/engine.rs`（加 `pub fn explain`）
- Modify: `crates/lingxi-engine/src/lib.rs`（`pub mod explain;` 与 re-export）

**Interfaces:**
- Consumes: Task 8 `Lattice::best_traces`、Task 6 `Scorer::breakdown`、Task 11 的 `pub(crate)` 访问器。
- Produces: `pub struct ArcTrace { pub text: String, pub key_range: (u16, u16), pub unigram: f32, pub transition: f32, pub total: f32 }`；`pub struct Explain { pub chosen: Vec<ArcTrace>, pub losers: Vec<(String, f32)> }`（`Default`）；`Engine::explain(&self) -> Explain`；`lib.rs` re-export `Explain, ArcTrace`。Task 13 用。

- [ ] **Step 1: 写 `explain.rs`（测试 + 实现）**

```rust
//! `query --explain`：中选路径逐弧分数拆解（词、键区间、一元、转移、累计）与 ≤ N 条落选整句。
use lingxi_dict::Dictionary;

use crate::lattice::{Lattice, Trace};
use crate::scorer::{Context, Scorer};

#[derive(Clone, Debug, PartialEq)]
pub struct ArcTrace {
    pub text: String,
    /// 在剩余键上的 [起, 止)。
    pub key_range: (u16, u16),
    pub unigram: f32,
    pub transition: f32,
    pub total: f32,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Explain {
    pub chosen: Vec<ArcTrace>,
    /// 落选的全覆盖整句（文本, 总分），按文本去重、分数降序。
    pub losers: Vec<(String, f32)>,
}

pub(crate) fn explain(
    lattice: &Lattice,
    scorer: &Scorer<'_>,
    dict: &Dictionary,
    keys: &[u8],
    placeholder_score: f32,
    max_losers: usize,
) -> Explain {
    let traces = lattice.best_traces(usize::MAX);
    let Some(first) = traces.first() else {
        return Explain::default();
    };
    let chosen = trace_arcs(first, lattice.context(), scorer, dict, keys, placeholder_score);
    let chosen_text: String = chosen.iter().map(|a| a.text.as_str()).collect();
    let mut losers: Vec<(String, f32)> = Vec::new();
    for trace in traces.iter().skip(1) {
        let text = trace_text(trace, dict, keys);
        if text == chosen_text || losers.iter().any(|(t, _)| *t == text) {
            continue;
        }
        losers.push((text, trace.score));
        if losers.len() >= max_losers {
            break;
        }
    }
    Explain { chosen, losers }
}

fn trace_arcs(
    trace: &Trace<'_>,
    initial: Context,
    scorer: &Scorer<'_>,
    dict: &Dictionary,
    keys: &[u8],
    placeholder_score: f32,
) -> Vec<ArcTrace> {
    let mut ctx = initial;
    let mut total = 0.0;
    let mut out = Vec::with_capacity(trace.arcs.len());
    for arc in &trace.arcs {
        let (text, unigram, transition) = match arc.word {
            Some(word) => {
                let t = scorer.breakdown(ctx, word);
                ctx = Context::Word(word);
                (dict.text(word).unwrap_or("").to_string(), t.unigram, t.score)
            }
            None => (raw(keys, arc.start, arc.end), 0.0, placeholder_score),
        };
        total += transition;
        out.push(ArcTrace {
            text,
            key_range: (clamp(arc.start), clamp(arc.end)),
            unigram,
            transition,
            total,
        });
    }
    out
}

fn trace_text(trace: &Trace<'_>, dict: &Dictionary, keys: &[u8]) -> String {
    trace
        .arcs
        .iter()
        .map(|arc| match arc.word {
            Some(word) => dict.text(word).unwrap_or("").to_string(),
            None => raw(keys, arc.start, arc.end),
        })
        .collect()
}

fn raw(keys: &[u8], start: usize, end: usize) -> String {
    String::from_utf8_lossy(keys.get(start..end).unwrap_or(&[])).into_owned()
}

fn clamp(n: usize) -> u16 {
    u16::try_from(n).unwrap_or(u16::MAX)
}

#[cfg(test)]
mod tests {
    use crate::config::EngineConfig;
    use crate::engine::Engine;
    use crate::testkit::sample_base_with_lm;
    use crate::types::KeyEvent;
    use lingxi_pinyin::InputScheme;

    fn typed(keys: &str) -> Engine {
        let mut engine = Engine::new(sample_base_with_lm(), EngineConfig::default());
        for &k in keys.as_bytes() {
            engine.handle(KeyEvent::Char(k));
        }
        engine
    }

    #[test]
    fn chosen_path_breakdown_and_losers() {
        let engine = typed("woxian");
        let explain = engine.explain();
        let texts: Vec<&str> = explain.chosen.iter().map(|a| a.text.as_str()).collect();
        assert_eq!(texts, ["我", "线"]);
        assert_eq!(explain.chosen[0].key_range, (0, 2));
        assert_eq!(explain.chosen[1].key_range, (2, 6));
        assert!((explain.chosen[0].transition + 1.0).abs() < 0.01);
        assert!((explain.chosen[1].total + 1.2).abs() < 0.02);
        assert!(explain.chosen[1].unigram < 0.0);
        assert!(explain.losers.iter().any(|(t, _)| t == "我先"), "{:?}", explain.losers);
        assert!(explain.losers.len() <= 5);
        assert!(explain.losers.windows(2).all(|w| w[0].1 >= w[1].1));
    }

    #[test]
    fn placeholder_arc_shows_raw_letter() {
        let engine = typed("woiai");
        let explain = engine.explain();
        assert_eq!(explain.chosen[1].text, "i");
        assert_eq!(explain.chosen[1].transition, -30.0);
        assert_eq!(explain.chosen[1].unigram, 0.0);
    }

    #[test]
    fn empty_composition_explains_nothing() {
        let engine = Engine::new(sample_base_with_lm(), EngineConfig::default());
        assert_eq!(engine.explain(), super::Explain::default());
        let _ = InputScheme::QuanPin;
    }
}
```

`engine.rs` 的 `impl Engine` 加：

```rust
    /// 中选路径的逐弧分数拆解与落选整句；没有键时为空。
    pub fn explain(&self) -> crate::explain::Explain {
        crate::explain::explain(
            &self.lattice,
            &self.scorer(),
            &self.base.dict,
            &self.composition.keys,
            self.config.placeholder_score,
            crate::constants::EXPLAIN_LOSERS,
        )
    }
```

`lib.rs`：`pub mod explain;`，re-export 行加 `pub use explain::{ArcTrace, Explain};`。

- [ ] **Step 2: 跑测试**

Run: `cargo test -p lingxi-engine explain:: 2>&1 | tail -8 && cargo clippy -p lingxi-engine --all-targets --all-features -- -D warnings`
Expected: 3 个通过，clippy 干净。

- [ ] **Step 3: 提交**

```bash
cargo fmt --all
git add crates/lingxi-engine
git commit -m "feat(engine): explain 输出中选路径分数拆解与落选整句"
```

---

### Task 13: CLI `--tune` 与 `query --explain`

**Files:**
- Create: `crates/lingxi-cli/src/tune.rs`
- Modify: `crates/lingxi-cli/src/main.rs`
- Modify: `crates/lingxi-cli/src/commands/query.rs`
- Modify: `crates/lingxi-cli/Cargo.toml`（dev-dependencies）
- Test: `crates/lingxi-cli/tests/cli.rs`

**Interfaces:**
- Consumes: Task 4 `EngineConfig::set`、Task 12 `Engine::explain`/`Explain`、Task 5 `testkit::write_sample_lx`。
- Produces: `tune::apply(config: EngineConfig, tunes: &[String]) -> Result<EngineConfig, String>`；`query::run(keys, dict, scheme, limit, tunes: &[String], explain: bool)`；`query::render_explain(&Explain) -> String`；CLI `lingxi query <keys> [--tune k=v]... [--explain]`。Task 14 复用 `tune::apply`。

- [ ] **Step 1: 写失败的 CLI 测试**

`crates/lingxi-cli/Cargo.toml` 的 `[dev-dependencies]` 加 `lingxi-engine = { workspace = true, features = ["testkit"] }`。

`tests/cli.rs` 顶部 `fn sample()` 之后加：

```rust
fn sample_lm(dir: &std::path::Path) -> String {
    lingxi_engine::testkit::write_sample_lx(dir)
        .to_str()
        .unwrap()
        .to_string()
}
```

末尾追加：

```rust
#[test]
fn query_explain_prints_breakdown_and_losers() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let output = lingxi(&["query", "woxian", "--dict", &lx, "--explain", "--limit", "2"]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let text = stdout(&output);
    assert!(text.contains("1. 我线  [6 keys]\n"), "{text}");
    assert!(text.contains("explain:\n"), "{text}");
    assert!(text.contains("  我  [0..2]  unigram "), "{text}");
    assert!(text.contains("  线  [2..6]  unigram "), "{text}");
    assert!(text.contains("losers:\n"), "{text}");
    assert!(text.contains("  我先  "), "{text}");
}

#[test]
fn query_tune_changes_behaviour_and_rejects_bad_values() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    // max_keys=2 让 xian 四键被丢弃：preedit 只剩 wo，证明 --tune 生效
    let output = lingxi(&["query", "woxian", "--dict", &lx, "--tune", "max_keys=2", "--limit", "1"]);
    assert!(output.status.success());
    assert!(stdout(&output).starts_with("preedit: wo\n"), "{}", stdout(&output));
    let bad = lingxi(&["query", "wo", "--dict", &lx, "--tune", "beam_width=0"]);
    assert!(!bad.status.success());
    assert!(String::from_utf8_lossy(&bad.stderr).contains("bad value"));
    let unknown = lingxi(&["query", "wo", "--dict", &lx, "--tune", "nope=1"]);
    assert!(!unknown.status.success());
    assert!(String::from_utf8_lossy(&unknown.stderr).contains("valid names"));
    let malformed = lingxi(&["query", "wo", "--dict", &lx, "--tune", "beam_width"]);
    assert!(!malformed.status.success());
    assert!(String::from_utf8_lossy(&malformed.stderr).contains("name=value"));
}
```

同时把既有 `unreadable_keys_report_no_candidates` 改名为 `unreadable_keys_offer_raw_candidate`，断言改为 `stdout(&output).contains("1. iu  [2 keys]\n")`（Task 11 起 `iu` 有 Raw 候选）。

Run: `cargo test -p lingxi-cli --test cli 2>&1 | tail -8`
Expected: 新测试失败（`--explain`/`--tune` 未知参数）。

- [ ] **Step 2: 实现 `tune.rs`、改 `main.rs` 与 `query.rs`**

`crates/lingxi-cli/src/tune.rs`：

```rust
//! `--tune 名=值` → `EngineConfig`。名字与取值范围由 `EngineConfig::set` 决定。
use lingxi_engine::EngineConfig;

pub fn apply(mut config: EngineConfig, tunes: &[String]) -> Result<EngineConfig, String> {
    for tune in tunes {
        let Some((name, value)) = tune.split_once('=') else {
            return Err(format!("bad --tune `{tune}`; expected name=value"));
        };
        config
            .set(name.trim(), value.trim())
            .map_err(|err| err.to_string())?;
    }
    Ok(config)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn applies_in_order_and_reports_errors() {
        let config = apply(
            EngineConfig::default(),
            &["beam_width=3".into(), " beam_width = 5 ".into()],
        )
        .unwrap();
        assert_eq!(config.beam_width, 5);
        assert!(apply(EngineConfig::default(), &["beam_width".into()])
            .unwrap_err()
            .contains("name=value"));
        assert!(apply(EngineConfig::default(), &["nope=1".into()])
            .unwrap_err()
            .contains("valid names"));
    }
}
```

`main.rs`：加 `mod tune;`；`Query` 变体加两个字段：

```rust
        /// 覆盖引擎常数，如 --tune beam_width=4；可重复
        #[arg(long = "tune")]
        tunes: Vec<String>,
        /// 打印中选路径的分数拆解与落选整句
        #[arg(long)]
        explain: bool,
```

分发处改为 `commands::query::run(&keys, &dict, &scheme, limit, &tunes, explain)`。顶部注释改为 `//! 灵犀核心引擎命令行：查询与评测。基准在计划 5，打包见 tools/lx-build。`

`query.rs`：

```rust
//! `lingxi query`：把按键逐个喂给引擎，打印最后一帧；`--explain` 再打印分数拆解。
use std::path::Path;

use lingxi_engine::{Base, Engine, EngineConfig, Explain, Frame, InputScheme, KeyEvent};

use super::CommandResult;
use crate::tune;

pub fn run(
    keys: &str,
    dict: &Path,
    scheme: &str,
    limit: usize,
    tunes: &[String],
    explain: bool,
) -> CommandResult {
    let scheme = InputScheme::by_name(scheme)
        .ok_or_else(|| format!("unknown scheme `{scheme}`; use quanpin or xiaohe"))?;
    let config = tune::apply(EngineConfig::new(scheme), tunes)?;
    let base = Base::open(dict)?;
    let mut engine = Engine::new(base, config);
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    print!("{}", render(&engine, &frame, limit));
    if explain {
        print!("{}", render_explain(&engine.explain()));
    }
    Ok(())
}

pub fn render(engine: &Engine, frame: &Frame, limit: usize) -> String {
    let preedit: Vec<&str> = frame.preedit.iter().map(|s| s.text.as_str()).collect();
    let mut out = format!("preedit: {}\n", preedit.join(" "));
    if frame.candidates.is_empty() {
        out.push_str("(no candidates)\n");
    }
    for (index, candidate) in frame.candidates.iter().take(limit).enumerate() {
        out.push_str(&format!(
            "{}. {}  [{} keys]\n",
            index + 1,
            engine.resolve(&candidate.text),
            candidate.key_span
        ));
    }
    if frame.candidates.len() > limit || frame.has_more {
        out.push_str("...\n");
    }
    out
}

pub fn render_explain(explain: &Explain) -> String {
    let mut out = String::from("explain:\n");
    for arc in &explain.chosen {
        out.push_str(&format!(
            "  {}  [{}..{}]  unigram {:.2}  transition {:.2}  total {:.2}\n",
            arc.text, arc.key_range.0, arc.key_range.1, arc.unigram, arc.transition, arc.total
        ));
    }
    if explain.losers.is_empty() {
        out.push_str("losers: (none)\n");
    } else {
        out.push_str("losers:\n");
        for (text, score) in &explain.losers {
            out.push_str(&format!("  {text}  {score:.2}\n"));
        }
    }
    out
}
```

`query.rs` 的既有单元测试保留；`renders_numbered_candidates` 里 `Base::from_tsv(SAMPLE)` 继续可用。加一个 `render_explain` 的单元测试：

```rust
    #[test]
    fn renders_explain_with_and_without_losers() {
        let explain = Explain {
            chosen: vec![lingxi_engine::ArcTrace {
                text: "我".into(),
                key_range: (0, 2),
                unigram: -2.8,
                transition: -1.0,
                total: -1.0,
            }],
            losers: vec![],
        };
        assert_eq!(
            render_explain(&explain),
            "explain:\n  我  [0..2]  unigram -2.80  transition -1.00  total -1.00\nlosers: (none)\n"
        );
    }
```

- [ ] **Step 3: 跑测试与 clippy**

Run: `cargo test -p lingxi-cli 2>&1 | tail -8 && cargo clippy -p lingxi-cli --all-targets --all-features -- -D warnings`
Expected: 全部通过（含 `query_reads_packed_lx` 等旧测试），clippy 干净。

- [ ] **Step 4: 提交**

```bash
cargo fmt --all
git add crates/lingxi-cli
git commit -m "feat(cli): query 支持 --tune 与 --explain"
```

---

### Task 14: `lingxi eval`

**Files:**
- Create: `crates/lingxi-cli/src/commands/eval/mod.rs`、`set.rs`、`metrics.rs`、`report.rs`
- Modify: `crates/lingxi-cli/src/commands/mod.rs`（`pub mod eval;`）、`src/main.rs`（`Eval` 子命令）
- Create: `crates/lingxi-cli/tests/fixtures/eval-sample.tsv`
- Test: `crates/lingxi-cli/tests/cli.rs`

**Interfaces:**
- Consumes: Task 13 `tune::apply`；`lingxi_engine::{Base, Engine, EngineConfig, Frame, InputScheme, KeyEvent}`。
- Produces: CLI `lingxi eval --set <tsv> --dict <lx> [--scheme quanpin|xiaohe] [--tune k=v]... [--limit N] [--report <md>]`；`set::{Case, parse_set}`；`metrics::{Stats, Bucket, BUCKETS, MAX_ERRORS, char_matches, percentile}`；`report::{RunInfo, render, summary}`。Task 15、17、18 用 CLI。

- [ ] **Step 1: 固定件与失败的 CLI 测试**

`crates/lingxi-cli/tests/fixtures/eval-sample.tsv`：

```
# 测试用评测集：句子 \t 全拼 \t 小鹤。第 4 行故意把参考写成「你好得」，用来测非首选与字准确率。
好的	haode	hcde
你好	nihao	nihc
你好的	nihaode	nihcde
你好得	nihaode	nihcde
```

`tests/cli.rs` 追加：

```rust
fn eval_set() -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/eval-sample.tsv")
        .to_str()
        .unwrap()
        .to_string()
}

#[test]
fn eval_reports_top1_and_char_accuracy() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let report = dir.path().join("eval/out.md");
    let output = lingxi(&[
        "eval",
        "--set",
        &eval_set(),
        "--dict",
        &lx,
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let text = stdout(&output);
    assert!(text.contains("4 evaluated, 0 skipped"), "{text}");
    assert!(text.contains("top1 75.00% (3/4)"), "{text}");
    assert!(text.contains("chars 90.00% (9/10)"), "{text}");
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.starts_with("# lingxi eval report\n"), "{md}");
    assert!(md.contains("| 整句首选率 | 75.00% (3/4) |"), "{md}");
    assert!(md.contains("| 字准确率 | 90.00% (9/10) |"), "{md}");
    assert!(md.contains("| 4 | 你好得 | 你好的 |"), "{md}");
    assert!(md.contains("语言模型：有"), "{md}");
    assert!(!md.contains("⚠"), "{md}");
}

#[test]
fn eval_skips_long_sentences_and_honours_limit_and_scheme() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let output = lingxi(&["eval", "--set", &eval_set(), "--dict", &lx, "--tune", "max_keys=6"]);
    let text = stdout(&output);
    assert!(text.contains("2 evaluated, 2 skipped (> max_keys 6)"), "{text}");
    assert!(text.contains("top1 100.00% (2/2)"), "{text}");
    let output = lingxi(&["eval", "--set", &eval_set(), "--dict", &lx, "--limit", "1"]);
    assert!(stdout(&output).contains("1 evaluated"), "{}", stdout(&output));
    let output = lingxi(&["eval", "--set", &eval_set(), "--dict", &lx, "--scheme", "xiaohe"]);
    assert!(stdout(&output).contains("top1 75.00% (3/4)"), "{}", stdout(&output));
}

#[test]
fn eval_without_language_model_warns_in_report() {
    let dir = tempfile::tempdir().unwrap();
    let report = dir.path().join("out.md");
    let output = lingxi(&[
        "eval",
        "--set",
        &eval_set(),
        "--dict",
        sample().to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(output.status.success());
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("⚠ 词库没有语言模型"), "{md}");
}

#[test]
fn eval_rejects_bad_set_lines_with_line_numbers() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let bad = dir.path().join("bad.tsv");
    std::fs::write(&bad, "好的\thaode\thcde\n你好\tnihao\n").unwrap();
    let bad_path = bad.to_str().unwrap();
    let output = lingxi(&["eval", "--set", bad_path, "--dict", &lx]);
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("line 2"));
    std::fs::write(&bad, "好的\thao1de\thcde\n").unwrap();
    let output = lingxi(&["eval", "--set", bad_path, "--dict", &lx]);
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("line 1"));
    let output = lingxi(&["eval", "--set", bad_path, "--dict", &lx, "--scheme", "nope"]);
    assert!(!output.status.success());
}
```

Run: `cargo test -p lingxi-cli --test cli eval_ 2>&1 | tail -5`
Expected: 失败（无 `eval` 子命令）。

- [ ] **Step 2: `set.rs`**

```rust
//! 评测集：三列 TSV（句子、全拼键、小鹤键），`#` 与空行跳过；列数、键字符不对报行号。
pub struct Case {
    pub line: usize,
    pub sentence: String,
    pub keys: String,
}

pub fn parse_set(src: &str, scheme: &str) -> Result<Vec<Case>, String> {
    let column = match scheme {
        "quanpin" => 1,
        "xiaohe" => 2,
        other => return Err(format!("unknown scheme `{other}`; use quanpin or xiaohe")),
    };
    let mut cases = Vec::new();
    for (index, line) in src.lines().enumerate() {
        let number = index + 1;
        if line.trim().is_empty() || line.starts_with('#') {
            continue;
        }
        let cols: Vec<&str> = line.split('\t').collect();
        if cols.len() != 3 {
            return Err(format!(
                "line {number}: expected 3 tab-separated columns, got {}",
                cols.len()
            ));
        }
        let keys = cols[column];
        if keys.is_empty() || !keys.bytes().all(|b| b.is_ascii_lowercase() || b == b'\'') {
            return Err(format!(
                "line {number}: keys `{keys}` must be non-empty and only [a-z']"
            ));
        }
        if cols[0].is_empty() {
            return Err(format!("line {number}: empty sentence"));
        }
        cases.push(Case {
            line: number,
            sentence: cols[0].to_string(),
            keys: keys.to_string(),
        });
    }
    Ok(cases)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_column_by_scheme_and_skips_comments() {
        let src = "# c\n\n好的\thaode\thcde\n";
        let q = parse_set(src, "quanpin").unwrap();
        assert_eq!((q[0].line, q[0].keys.as_str()), (3, "haode"));
        assert_eq!(parse_set(src, "xiaohe").unwrap()[0].keys, "hcde");
        assert!(parse_set(src, "nope").is_err());
    }

    #[test]
    fn reports_line_numbers() {
        assert!(parse_set("a\tb\n", "quanpin").unwrap_err().contains("line 1"));
        assert!(parse_set("好\thao\thc\n好\tha o\thc\n", "quanpin").unwrap_err().contains("line 2"));
        assert!(parse_set("\thao\thc\n", "quanpin").unwrap_err().contains("empty sentence"));
    }
}
```

- [ ] **Step 3: `metrics.rs`**

```rust
//! 指标：整句首选率、按位置的字准确率、按参考长度分桶、每键延迟百分位、错例。
pub const BUCKETS: [(&str, usize, usize); 4] = [
    ("≤5", 0, 5),
    ("6–10", 6, 10),
    ("11–15", 11, 15),
    ("16+", 16, usize::MAX),
];
pub const MAX_ERRORS: usize = 20;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Bucket {
    pub sentences: usize,
    pub exact: usize,
    pub ref_chars: usize,
    pub matched: usize,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Stats {
    pub evaluated: usize,
    pub skipped: usize,
    pub exact: usize,
    pub ref_chars: usize,
    pub matched: usize,
    pub keys: usize,
    pub buckets: [Bucket; 4],
    pub latencies_us: Vec<u32>,
    /// (行号, 参考, 假设)，最多 MAX_ERRORS 条。
    pub errors: Vec<(usize, String, String)>,
}

impl Stats {
    pub fn record(&mut self, line: usize, reference: &str, hypothesis: &str) {
        let (matched, total) = char_matches(reference, hypothesis);
        let exact = reference == hypothesis;
        self.evaluated += 1;
        self.ref_chars += total;
        self.matched += matched;
        if exact {
            self.exact += 1;
        } else if self.errors.len() < MAX_ERRORS {
            self.errors
                .push((line, reference.to_string(), hypothesis.to_string()));
        }
        let bucket = &mut self.buckets[bucket_index(total)];
        bucket.sentences += 1;
        bucket.ref_chars += total;
        bucket.matched += matched;
        if exact {
            bucket.exact += 1;
        }
    }

    pub fn p50_us(&self) -> u32 {
        percentile(&self.latencies_us, 50.0)
    }

    pub fn p99_us(&self) -> u32 {
        percentile(&self.latencies_us, 99.0)
    }
}

/// 按位置比较：匹配数 / 参考字数。假设多出的字不计，缺少的算错。
pub fn char_matches(reference: &str, hypothesis: &str) -> (usize, usize) {
    let total = reference.chars().count();
    let matched = reference
        .chars()
        .zip(hypothesis.chars())
        .filter(|(a, b)| a == b)
        .count();
    (matched, total)
}

/// 最近秩百分位；空样本为 0。
pub fn percentile(samples: &[u32], p: f64) -> u32 {
    if samples.is_empty() {
        return 0;
    }
    let mut sorted = samples.to_vec();
    sorted.sort_unstable();
    let rank = ((p / 100.0) * (sorted.len() - 1) as f64).round() as usize;
    sorted[rank.min(sorted.len() - 1)]
}

fn bucket_index(len: usize) -> usize {
    BUCKETS
        .iter()
        .position(|&(_, lo, hi)| len >= lo && len <= hi)
        .unwrap_or(BUCKETS.len() - 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn positional_char_matches() {
        assert_eq!(char_matches("你好的", "你好得"), (2, 3));
        assert_eq!(char_matches("你好", "你好啊"), (2, 2));
        assert_eq!(char_matches("你好啊", "你好"), (2, 3));
        assert_eq!(char_matches("你好", ""), (0, 2));
    }

    #[test]
    fn record_accumulates_and_buckets() {
        let mut s = Stats::default();
        s.record(1, "你好", "你好");
        s.record(2, "你好的", "你好得");
        s.record(3, "一二三四五六七八九十一", "一二三四五六七八九十一");
        assert_eq!((s.evaluated, s.exact, s.ref_chars, s.matched), (3, 2, 16, 15));
        assert_eq!(s.buckets[0].sentences, 2);
        assert_eq!(s.buckets[2].sentences, 1);
        assert_eq!(s.errors, vec![(2, "你好的".to_string(), "你好得".to_string())]);
    }

    #[test]
    fn percentiles() {
        assert_eq!(percentile(&[], 99.0), 0);
        assert_eq!(percentile(&[5, 1, 3], 50.0), 3);
        assert_eq!(percentile(&[5, 1, 3], 99.0), 5);
        assert_eq!(percentile(&[7], 0.0), 7);
    }
}
```

- [ ] **Step 4: `report.rs`**

```rust
//! markdown 报告与一行摘要。日期由 Makefile 放进文件名，这里不引日期库。
use std::path::Path;
use std::time::Duration;

use lingxi_engine::EngineConfig;

use super::metrics::{BUCKETS, Stats};

pub struct RunInfo<'a> {
    pub set: &'a Path,
    pub lines: usize,
    pub dict: &'a Path,
    pub dict_bytes: u64,
    pub scheme: &'a str,
    pub tunes: &'a [String],
    pub config: &'a EngineConfig,
    pub has_lm: bool,
    pub elapsed: Duration,
}

pub fn render(info: &RunInfo<'_>, stats: &Stats) -> String {
    let mut out = String::from("# lingxi eval report\n\n");
    if !info.has_lm {
        out.push_str("> ⚠ 词库没有语言模型：整句只按一元链打分，本报告不代表语言模型质量。\n\n");
    }
    let subset = if info.lines == 0 {
        0.0
    } else {
        100.0 * stats.evaluated as f64 / info.lines as f64
    };
    out.push_str(&format!(
        "- set: `{}`（{} 行；评测 {}，跳过 {}（按键数 > max_keys={}），评测子集占比 {subset:.1}%）\n",
        info.set.display(),
        info.lines,
        stats.evaluated,
        stats.skipped,
        info.config.max_keys
    ));
    out.push_str(&format!("- scheme: {}\n", info.scheme));
    out.push_str(&format!(
        "- dict: `{}`（{} 字节，语言模型：{}）\n",
        info.dict.display(),
        info.dict_bytes,
        if info.has_lm { "有" } else { "无" }
    ));
    out.push_str(&format!(
        "- tune: {}\n",
        if info.tunes.is_empty() {
            "无".to_string()
        } else {
            info.tunes.join(", ")
        }
    ));
    out.push_str(&format!("- config: {}\n", config_line(info.config)));
    out.push_str(&format!(
        "- build: {}，{} {}\n\n",
        if cfg!(debug_assertions) {
            "debug（延迟数字无意义）"
        } else {
            "release"
        },
        std::env::consts::OS,
        std::env::consts::ARCH
    ));
    out.push_str("## 指标\n\n| 指标 | 值 |\n|---|---:|\n");
    out.push_str(&format!("| 整句首选率 | {} |\n", pct(stats.exact, stats.evaluated)));
    out.push_str(&format!("| 字准确率 | {} |\n", pct(stats.matched, stats.ref_chars)));
    out.push_str(&format!("| 每键延迟 p50 | {} µs |\n", stats.p50_us()));
    out.push_str(&format!("| 每键延迟 p99 | {} µs |\n", stats.p99_us()));
    out.push_str(&format!("| 按键总数 | {} |\n", stats.keys));
    out.push_str(&format!("| 总耗时 | {:.1} s |\n", info.elapsed.as_secs_f64()));
    out.push_str("\n## 按参考长度分桶\n\n| 参考长度 | 句数 | 首选率 | 字准确率 |\n|---|---:|---:|---:|\n");
    for ((name, _, _), b) in BUCKETS.iter().zip(&stats.buckets) {
        out.push_str(&format!(
            "| {name} | {} | {} | {} |\n",
            b.sentences,
            pct(b.exact, b.sentences),
            pct(b.matched, b.ref_chars)
        ));
    }
    out.push_str("\n## 错例（前 20）\n\n| 行 | 参考 | 假设 |\n|---:|---|---|\n");
    for (line, reference, hypothesis) in &stats.errors {
        out.push_str(&format!("| {line} | {reference} | {hypothesis} |\n"));
    }
    out
}

pub fn summary(stats: &Stats, max_keys: usize, elapsed: Duration) -> String {
    format!(
        "eval: {} evaluated, {} skipped (> max_keys {}); top1 {}; chars {}; p50 {}µs p99 {}µs; keys {}; {:.1}s",
        stats.evaluated,
        stats.skipped,
        max_keys,
        pct(stats.exact, stats.evaluated),
        pct(stats.matched, stats.ref_chars),
        stats.p50_us(),
        stats.p99_us(),
        stats.keys,
        elapsed.as_secs_f64()
    )
}

fn pct(num: usize, den: usize) -> String {
    if den == 0 {
        return "n/a".to_string();
    }
    format!("{:.2}% ({num}/{den})", 100.0 * num as f64 / den as f64)
}

fn config_line(c: &EngineConfig) -> String {
    format!(
        "scheme {}, max_keys {}, max_candidates {}, max_paths_per_start {}, max_word_syllables {}, beam_width {}, span_candidates {}, abbrev_span_candidates {}, backoff_penalty {}, placeholder_score {}",
        c.scheme.name(),
        c.max_keys,
        c.max_candidates,
        c.max_paths_per_start,
        c.max_word_syllables,
        c.beam_width,
        c.span_candidates,
        c.abbrev_span_candidates,
        c.backoff_penalty,
        c.placeholder_score
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pct_and_summary_shapes() {
        assert_eq!(pct(3, 4), "75.00% (3/4)");
        assert_eq!(pct(0, 0), "n/a");
        let mut stats = Stats::default();
        stats.record(1, "你好", "你好");
        let line = summary(&stats, 48, Duration::from_millis(1500));
        assert!(line.starts_with("eval: 1 evaluated, 0 skipped (> max_keys 48); top1 100.00% (1/1); chars 100.00% (2/2); p50 0µs p99 0µs; keys 0; 1.5s"), "{line}");
    }
}
```

（`InputScheme::name()` 已存在于 `lingxi-pinyin/src/scheme.rs`。）

- [ ] **Step 5: `eval/mod.rs` 与 `main.rs`**

`commands/eval/mod.rs`：

```rust
//! `lingxi eval`：每句冷启动、逐键喂引擎并计时，末帧首选与参考比对，输出 markdown 报告。
mod metrics;
mod report;
mod set;

use std::path::PathBuf;
use std::time::Instant;

use clap::Args;
use lingxi_engine::{Base, Engine, EngineConfig, Frame, InputScheme, KeyEvent};

use super::CommandResult;
use crate::tune;
use metrics::Stats;
use report::RunInfo;

#[derive(Args)]
pub struct Options {
    /// 三列 TSV：句子、全拼按键、小鹤按键；# 行跳过
    #[arg(long)]
    pub set: PathBuf,
    /// 词库 .lx（.tsv 也可，但没有语言模型）
    #[arg(long)]
    pub dict: PathBuf,
    /// quanpin 或 xiaohe，决定取第 2 还是第 3 列
    #[arg(long, default_value = "quanpin")]
    pub scheme: String,
    /// 覆盖引擎常数，如 --tune max_keys=96；可重复
    #[arg(long = "tune")]
    pub tunes: Vec<String>,
    /// 只评前 N 句（开发迭代用）
    #[arg(long)]
    pub limit: Option<usize>,
    /// markdown 报告路径；父目录不存在会创建
    #[arg(long)]
    pub report: Option<PathBuf>,
}

pub fn run(options: &Options) -> CommandResult {
    let scheme = InputScheme::by_name(&options.scheme)
        .ok_or_else(|| format!("unknown scheme `{}`; use quanpin or xiaohe", options.scheme))?;
    let config = tune::apply(EngineConfig::new(scheme), &options.tunes)?;
    let src = std::fs::read_to_string(&options.set)?;
    let cases = set::parse_set(&src, &options.scheme)?;
    let dict_bytes = std::fs::metadata(&options.dict)?.len();
    let base = Base::open(&options.dict)?;
    let has_lm = base.lm.is_some();
    let mut engine = Engine::new(base, config);
    let mut stats = Stats::default();
    let started = Instant::now();
    for case in cases.iter().take(options.limit.unwrap_or(usize::MAX)) {
        if case.keys.len() > config.max_keys {
            stats.skipped += 1;
            continue;
        }
        let hypothesis = convert(&mut engine, &case.keys, &mut stats);
        stats.record(case.line, &case.sentence, &hypothesis);
    }
    let elapsed = started.elapsed();
    let info = RunInfo {
        set: &options.set,
        lines: cases.len(),
        dict: &options.dict,
        dict_bytes,
        scheme: &options.scheme,
        tunes: &options.tunes,
        config: &config,
        has_lm,
        elapsed,
    };
    if let Some(path) = &options.report {
        if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::write(path, report::render(&info, &stats))?;
    }
    println!("{}", report::summary(&stats, config.max_keys, elapsed));
    Ok(())
}

/// 冷启动后逐键喂入并记录每键延迟；返回末帧覆盖全部键的首选文本，没有则空串。
fn convert(engine: &mut Engine, keys: &str, stats: &mut Stats) -> String {
    engine.reset();
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        let t0 = Instant::now();
        frame = engine.handle(KeyEvent::Char(key));
        let micros = t0.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        stats.latencies_us.push(micros);
    }
    stats.keys += keys.len();
    frame
        .candidates
        .first()
        .filter(|c| usize::from(c.key_span) == keys.len())
        .map(|c| engine.resolve(&c.text).to_string())
        .unwrap_or_default()
}
```

`commands/mod.rs` 加 `pub mod eval;`。`main.rs` 的 `Command` 加：

```rust
    /// 在评测集上逐键跑引擎，报告整句首选率、字准确率与每键延迟
    Eval(commands::eval::Options),
```

分发加 `Command::Eval(options) => commands::eval::run(&options),`。

- [ ] **Step 6: 跑测试与 clippy**

Run: `cargo test -p lingxi-cli 2>&1 | tail -10 && cargo clippy -p lingxi-cli --all-targets --all-features -- -D warnings`
Expected: 全部通过（4 个新 CLI 测试 + 单元测试），clippy 干净。若 `eval_reports_top1_and_char_accuracy` 的 `chars 90.00% (9/10)` 不符，先用 `lingxi query nihaode --dict sample-lm.lx` 看第 4 行假设是不是「你好的」；是则检查 `char_matches`，不是则检查 `sample-bigram.tsv` 的 `你好→的`。

- [ ] **Step 7: 提交**

```bash
cargo fmt --all
git add crates/lingxi-cli
git commit -m "feat(cli): eval 子命令——逐键评测、字准确率、分桶与 markdown 报告"
```

---

### Task 15: `Makefile`：`eval`、`hand-keys`、`BASE_NAME` / `PACK_FLAGS`

**Files:**
- Modify: `Makefile`

**Interfaces:**
- Produces: `make eval [DATE=YYYY-MM-DD]`（3 集 × 2 方案 → `docs/eval/$(DATE)-<集合>-<方案>.md`）；`make hand-keys`（重生成 `assets/eval/hand-200.tsv` 的按键列）；`make base BASE_NAME=base-s256 PACK_FLAGS="--max-successors 256"`（变体打包到 `data/out/base-s256.lx`）。Task 16–18 用。

- [ ] **Step 1: 改 `Makefile`**

变量区加：

```make
DATE      ?= $(shell date +%F)
# base 变体：make base BASE_NAME=base-s256 PACK_FLAGS="--max-successors 256"
BASE_NAME ?= base
PACK_FLAGS ?=
EVAL_DIR  := docs/eval
HAND      := assets/eval/hand-200.tsv
```

`base` 目标里三处 `$(OUT)/base.lx`、`$(OUT)/NOTICE-base.txt`、`$(GEN)/report-base.md` 改为 `$(OUT)/$(BASE_NAME).lx`、`$(OUT)/NOTICE-$(BASE_NAME).txt`、`$(GEN)/report-$(BASE_NAME).md`；`--name base` 保持不变（META 里的名字仍是 base）；在 `--probe 的` 之后追加 ` $(PACK_FLAGS)`；`append_licenses` 那行的 NOTICE 路径同步改。`check` 目标不动（只查默认的 `base.lx`）。

`.PHONY` 加 `eval hand-keys`，新增目标：

```make
# 六份基线报告。用 release 二进制；每集每方案 1–5 分钟。
eval:
	mkdir -p $(EVAL_DIR)
	for set in wiki lccc; do for scheme in quanpin xiaohe; do \
	  $(LINGXI) eval --set $(CORPUS)/heldout-$$set.tsv --scheme $$scheme --dict $(OUT)/base.lx \
	    --report $(EVAL_DIR)/$(DATE)-$$set-$$scheme.md || exit 1; \
	done; done
	for scheme in quanpin xiaohe; do \
	  $(LINGXI) eval --set $(HAND) --scheme $$scheme --dict $(OUT)/base.lx \
	    --report $(EVAL_DIR)/$(DATE)-hand-200-$$scheme.md || exit 1; \
	done

# 重生成 hand-200 的按键列：句子取自现有文件第一列（跳过 # 行），头部注释原样保留。
hand-keys:
	grep '^#' $(HAND) > $(HAND).head
	grep -v '^#' $(HAND) | cut -f1 > $(HAND).src
	$(LXB) keys --vocab $(GEN)/vocab-base.tsv --unigram $(GEN)/counts/base/unigram.tsv --input $(HAND).src --out $(HAND).body
	cat $(HAND).head $(HAND).body > $(HAND)
	rm -f $(HAND).head $(HAND).src $(HAND).body
```

- [ ] **Step 2: 验证语法与变体路径（不真跑长任务）**

Run: `make -n eval | head -5 && make -n base BASE_NAME=base-s256 PACK_FLAGS="--max-successors 256" | grep -c "base-s256"`
Expected: 打印六条 `lingxi eval …` 命令（前 5 行可见前两条）；第二条命令输出 ≥ 3（`.lx`、NOTICE、report 三处）。

- [ ] **Step 3: 提交**

```bash
git add Makefile
git commit -m "chore: Makefile 加 eval / hand-keys 目标与 base 变体参数"
```

---

### Task 16: `assets/eval/hand-200.tsv`——起草、生成按键、人工核对检查点

**Files:**
- Create: `assets/eval/hand-200.tsv`

**Interfaces:**
- Consumes: Task 3 重建后的 `data/generated/vocab-base.tsv`、`counts/base/unigram.tsv`；Task 15 `make hand-keys`。
- Produces: 三列评测集，`#` 行为注释；Task 17 用。

- [ ] **Step 1: 写句子列（200 句，原创，纯汉字，4–20 字）**

先把下面 200 句写成只有一列的临时文件（每句一行，不带编号），然后用 `make hand-keys` 生成按键。**不要改句子去迁就引擎**；若某句被 `keys` 丢弃（dropped > 0），只允许把生僻字换成同义常用字，并在提交信息里说明改了哪句。

```
你现在有空吗
我马上就到
今天晚上一起吃饭吧
好的没问题
等我五分钟
你到哪儿了
我刚下班
周末有什么安排
收到谢谢
那明天见
我还在路上
这个周六有空吗
先这样吧
辛苦了早点休息
你觉得怎么样
我觉得可以
帮我看一下这个
不好意思刚才没看到
晚点再说
我今天有点累
你吃饭了吗
我们在老地方见
记得带伞
路上小心
生日快乐
新年快乐
恭喜恭喜
那太好了
没关系的
你说得对
我也是这么想的
那就这么定了
一会儿给你打电话
我先去洗澡了
晚安好梦
早上好呀
下午茶喝什么
你什么时候回来
我大概八点到家
别忘了明天的事
有事随时找我
你最近忙什么呢
好久不见
改天一起聚聚
我请你喝咖啡
照片发我一下
这个视频太搞笑了
你看到我的消息了吗
手机快没电了
我在开会晚点回
一起去看电影吧
票我已经买好了
你坐几号线
我在门口等你
快到了别急
天气转凉多穿点
今天下雨了
我感冒了
多喝热水
祝你一切顺利
会议改到下午三点
文件我发你邮箱了
这个方案需要再改一下
麻烦帮我确认一下
我今天在家办公
项目下周上线
报告写完了吗
数据还在整理
这个问题我来跟进
请大家准时参加
会议室已经订好了
今天的任务完成了
明天要交作业
老师布置了很多题
考试安排在下周三
我在图书馆复习
这道题我不会做
你能帮我讲一下吗
请假条已经批了
出差安排在月底
合同已经签好了
客户对结果很满意
预算需要重新核算
这个需求优先级很高
代码已经提交了
测试全部通过
发布计划推迟两天
需要补充一下说明
今天加班到几点
下班前把表填好
面试定在周五上午
简历更新了一版
培训材料在群里
记得打卡
工资已经到账
年底要做总结
论文初稿写好了
导师让我再查一遍资料
实验结果不太理想
课程表出来了
帮我带一杯奶茶
这件衣服有点大
有没有小一号的
多少钱一斤
可以便宜一点吗
我要一份外卖
快递到了帮我拿一下
地址是幸福路十八号
打车大概二十分钟
地铁人太多了
我坐公交回去
导航说前面堵车
下一站换乘二号线
机场大巴几点发车
酒店已经订好了
火车票抢到了
高铁比飞机方便
行李箱放后备箱
帮我叫个车
车停在地下二层
今天油价又涨了
超市在打折
买两斤苹果
顺便带瓶酱油
网上买的鞋子到了
这家店评价不错
排队的人太多了
我们换一家吧
附近有没有药店
加油站在前面路口
请问洗手间在哪里
从这里往左拐
一直走到红绿灯
就在银行对面
房租下个月到期
中介带我看了两套房
小区门口有快递柜
电梯坏了走楼梯吧
停车费一小时十块
记得带身份证
晚饭想吃什么
今天我来做饭
冰箱里没菜了
少放点辣椒
汤有点咸
米饭好了
水果洗好了
孩子睡着了
妈妈打电话来了
爸爸今天回来晚
周末带孩子去公园
家里的灯坏了
水管漏水了
明天早起去跑步
今天走了一万步
体重又涨了
早点睡别熬夜
空调开低一点
衣服洗好了记得晾
垃圾记得分类
猫又把杯子打翻了
狗要出去遛了
花该浇水了
周日去看爷爷奶奶
姐姐下个月结婚
表弟考上大学了
医生说没什么大问题
药一天吃三次
预约了下周体检
牙有点疼
眼镜找不到了
钥匙忘在家里了
门没锁好
热水器坏了
电费该交了
房间收拾一下
今天做了红烧肉
早餐吃包子豆浆
火锅还是烧烤
我不吃香菜
长江大桥真长
校长长得很高
银行的行长在开会
这行字看不清楚
我得先走了
跑得快不一定赢
好好地睡一觉
重新来一遍
这个箱子很重
头发长长了
快点发消息给我
还没还钱呢
你还好吗
都什么时候了
首都的秋天很美
因为下雨所以取消了
我认为可以试试
音乐很好听
他很乐观
差不多就行了吧
```

分布：聊天/社交 60（1–60）、工作/学习 40（61–100）、购物/出行/地址 40（101–140）、饮食/家庭/生活 40（141–180）、多音字与口语助词 20（181–200）。

- [ ] **Step 2: 生成按键**

```bash
mkdir -p assets/eval
{
  printf '# lingxi hand-200：手写手机日常输入评测集。句子为本仓库原创（MIT OR Apache-2.0），不取自任何语料或词库。\n'
  printf '# 按键由 `make hand-keys`（lx-build keys：vocab-base + 语料一元切词 + kMandarin 主读音平局修正）生成，然后人工核对。\n'
  printf '# 列：句子 \\t 全拼按键 \\t 小鹤按键。\n'
  cat /tmp/hand-200.src.txt
} > assets/eval/hand-200.tsv
make hand-keys
grep -vc '^#' assets/eval/hand-200.tsv                          # 期望 200
awk -F'\t' '!/^#/ && NF!=3' assets/eval/hand-200.tsv | wc -l   # 期望 0
```

（`/tmp/hand-200.src.txt` 是 Step 1 的 200 行；`make hand-keys` 打印 `kept: 200, dropped: 0, ties-kept: N`。dropped ≠ 0 时按 Step 1 的规则处理后重跑。）

- [ ] **Step 3: 自查多音字行，整理「优先核对」清单**

```bash
grep -n -E '长|行|得|地|重|发|还|都|为|乐|差|了|着|和|觉|教|相|数|系|将|应|便|好' assets/eval/hand-200.tsv | grep -v '^[0-9]*:#' | cut -c1-120 > /tmp/hand-200-review.txt
wc -l /tmp/hand-200-review.txt
```

对清单里每一行，人工读全拼列，确认多音字读音符合句意（例：`长江大桥真长` 应为 `changjiangdaqiaozhenchang`；`校长长得很高` 应为 `xiaozhangzhangdehengao`；`银行的行长` 应为 `yinhangdehangzhang`；`这行字` 应为 `zhehangzi`；`我得先走了` 应为 `wodeixianzoule`；`跑得快` 应为 `paodekuai`；`好好地睡一觉` 应为 `haohaodeshuiyijiao`；`重新` `chongxin`；`很重` `henzhong`；`长长了` `zhangchangle`；`还没还钱` `haimeihuanqian`；`都什么时候` `doushenmeshihou`；`首都` `shoudu`；`乐观` `leguan`；`差不多` `chabuduo`）。发现错的**直接改 TSV 里的按键列**（全拼与小鹤两列都要改；小鹤按附录 A 对照），并把改动行号记下来。

- [ ] **Step 4: 用户核对检查点（STOP）**

把 `assets/eval/hand-200.tsv` 与 `/tmp/hand-200-review.txt`（优先看的行）交给用户核对；用户改完后再继续。核对的是**按键列**，不是句子。用户改动后再跑一次 Step 2 的三条检查命令（行数 200、列数 3）。

- [ ] **Step 5: 提交**

```bash
git add assets/eval/hand-200.tsv
git commit -m "test(eval): 手写 200 句手机输入评测集（按键人工核对）"
```

---

### Task 17: 六份基线报告与汇总

**Files:**
- Create: `docs/eval/<日期>-{wiki,lccc,hand-200}-{quanpin,xiaohe}.md`（`make eval` 生成）
- Create: `docs/eval/<日期>-baseline.md`

**Interfaces:**
- Consumes: Task 3 数据、Task 14 CLI、Task 15 `make eval`、Task 16 hand-200。
- Produces: 基线数字；Task 18 对比用同一命令。

- [ ] **Step 1: 跑基线**

Run: `time make eval 2>&1 | tee /tmp/plan3-eval.log`
Expected: 六行 `eval: … evaluated, … skipped …` 摘要；`docs/eval/` 出现六个文件。留出维基全拼的 skipped 约 17%、小鹤约 3%（与 spec §11.2 一致）；总耗时每集每方案 1–5 分钟。若某集耗时 > 15 分钟，记录 p99 并继续（性能是分期 5 的事），不要现在优化。

- [ ] **Step 2: 附表：全集（`max_keys=96`）的维基全拼**

```bash
cargo run --release -q -p lingxi-cli -- eval --set data/corpus/heldout-wiki.tsv --scheme quanpin --dict data/out/base.lx --tune max_keys=96 --report docs/eval/$(date +%F)-wiki-quanpin-max96.md
```

- [ ] **Step 3: 写汇总 `docs/eval/<日期>-baseline.md`**

按模板填真实数字（全部来自七份报告，不估算）：

```markdown
# 分期 3 基线（<日期>）

数据：`data/out/base.lx`（<字节>，build_id <id>，Task 3 重建，主读音平局修正后）；引擎默认常数（附录 B）；Apple Silicon，release。

| 集合 | 方案 | 行数 | 评测 | 跳过 | 整句首选率 | 字准确率 | p50 µs | p99 µs | 耗时 |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| heldout-wiki | quanpin | | | | | | | | |
| heldout-wiki | xiaohe | | | | | | | | |
| heldout-wiki（max_keys=96） | quanpin | | | | | | | | |
| heldout-lccc | quanpin | | | | | | | | |
| heldout-lccc | xiaohe | | | | | | | | |
| hand-200 | quanpin | | | | | | | | |
| hand-200 | xiaohe | | | | | | | | |

## 对照 spec §4

- 目标：留出维基与 hand-200 字准确率 ≥ 85%（top-1）；LCCC 只报数字。
- 结果：达标 / 未达标（逐集写明差多少个百分点）。

## 错例归类（每份报告前 20 条，共 <n> 条）

| 类别 | 条数 | 典型例子（参考 → 假设） | 备注 |
|---|---:|---|---|
| 切词/词边界（整句正确但词库无该词，被拆成单字后 LM 选错） | | | |
| 多音字（按键本身取了非常用读音，或引擎选了另一读音的同音词） | | | |
| 同音近义（的/得/地、在/再、做/作 等） | | | |
| 长句累积错误（≥ 16 字桶明显低于 ≤ 5 字桶） | | | |
| 专名/数字/年代（维基特有） | | | |
| 简拼/半音节误匹配 | | | |
| 其他 | | | |

## 分桶观察

复制七份报告的分桶表里字准确率一列，说明长度与准确率的关系。

## 结论与下一步（不在本计划内实施）

- 若未达 85%：按 §13 顺序列出建议——先数据（剪枝参数见 pruning 报告、`我→们/的/是` 的切词吸收问题、多音字先验）、再算法（trigram / 神经重排）；每条写预期收益的依据（哪一类错例、多少条）。
- 若达标：写明余量，建议分期 5 的调参方向（`--tune` 扫束宽、格子候选数、回退惩罚）。
- 三个集合之间的差异（维基书面语 vs LCCC 口语 vs 手写日常）说明了什么。
```

- [ ] **Step 4: 提交**

```bash
git add docs/eval
git commit -m "docs(eval): 分期 3 基线——三个集合两种方案的评测报告与汇总"
```

---

### Task 18: 剪枝对比（`--max-successors 256` vs `--min-bigram 4`）并定 `Makefile` 参数

**Files:**
- Create: `docs/eval/<日期>-pruning.md`
- Modify（视结论）: `Makefile`、`README.md`、`docs/data/base-lx-recipe.md`

**Interfaces:**
- Consumes: Task 15 `BASE_NAME`/`PACK_FLAGS`、Task 14 CLI、Task 17 的默认基线数字。
- Produces: `Makefile` 里 `base` 目标的最终剪枝参数；若改了参数，重建后的 `base.lx` 与刷新过的六份基线。

- [ ] **Step 1: 打包两个变体（只重跑 pack，各几分钟）**

```bash
make base BASE_NAME=base-s256 PACK_FLAGS="--max-successors 256"
make base BASE_NAME=base-b4   PACK_FLAGS="--min-bigram 4"
wc -c data/out/base.lx data/out/base-s256.lx data/out/base-b4.lx
grep -h "bigram pairs\|二元" data/generated/report-base.md data/generated/report-base-s256.md data/generated/report-base-b4.md
```

- [ ] **Step 2: 在留出集上评测（8 次；报告写到 `data/eval-tmp/`，不入库）**

```bash
mkdir -p data/eval-tmp
for v in base-s256 base-b4; do for set in wiki lccc; do for scheme in quanpin xiaohe; do
  cargo run --release -q -p lingxi-cli -- eval --set data/corpus/heldout-$set.tsv --scheme $scheme \
    --dict data/out/$v.lx --report data/eval-tmp/$v-$set-$scheme.md | tee -a data/eval-tmp/summary.txt
done; done; done
```

- [ ] **Step 3: 写 `docs/eval/<日期>-pruning.md`**

```markdown
# 剪枝对比（<日期>）

| 变体 | 参数 | base.lx 字节 | 二元对数 | wiki 全拼 字准确率 | wiki 小鹤 | lccc 全拼 | lccc 小鹤 | wiki 全拼 p99 µs |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| 默认 | min_bigram 3, max_successors 512 | | | | | | | |
| s256 | max_successors 256 | | | | | | | |
| b4 | min_bigram 4 | | | | | | | |

（默认行的数字取自 Task 17 的报告。）

## 决定规则

选体积最小、且四个字准确率相对默认都下降 ≤ 0.3 个百分点的变体；没有这样的变体就保持默认。体积与 spec §4 的 40MB 预算对照：<写明选后的字节数与 40MB / 60MB 两条线的关系>。

## 结论

采用：<默认 / s256 / b4>。理由：<引用上表>。
```

- [ ] **Step 4: 落实结论**

- 保持默认：`Makefile` 不动；在 `README.md` 产物表旁加一句「剪枝对比见 `docs/eval/<日期>-pruning.md`」。
- 采用变体：在 `Makefile` 的 `base` 目标里把对应参数写死（与 seed 目标写 `--max-successors 256` 同样的方式，不靠 `PACK_FLAGS`），然后 `make base check`，再 `make eval` 刷新六份基线（覆盖同日期文件；若日期变了就用新日期并在 baseline 汇总里注明），更新 `README.md` 字节数与 `docs/data/base-lx-recipe.md` 的参数说明，`docs/eval/<日期>-baseline.md` 顶部注明「数据为采用 <变体> 后重建」。

清理：`rm -rf data/eval-tmp`（可选，gitignore 内）。

- [ ] **Step 5: 提交**

```bash
git add docs/eval Makefile README.md docs/data/base-lx-recipe.md
git commit -m "docs(eval): 剪枝对比与 base.lx 参数决定"
```

---

### Task 19: 收尾——死代码、文档、门禁

**Files:**
- Modify: `crates/lingxi-pinyin/src/scheme.rs`（删 `placeholder_len` 与其测试）
- Modify: `README.md`、`CLAUDE.md`、`docs/data/base-lx-recipe.md`
- Modify: `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`（只改状态行）

- [ ] **Step 1: 删 `placeholder_len`**

`crates/lingxi-pinyin/src/scheme.rs` 删除 `pub fn placeholder_len` 及其文档注释，以及 `mod tests` 里引用它的测试（用 `grep -rn placeholder_len crates tools` 确认只剩零处）。

Run: `cargo test -p lingxi-pinyin 2>&1 | tail -3`

- [ ] **Step 2: 文档**

- `CLAUDE.md` 「常用命令」加：
  ```bash
  cargo run --release -p lingxi-cli -- query woxian --dict data/out/base.lx --explain --tune beam_width=4
  cargo run --release -p lingxi-cli -- eval --set assets/eval/hand-200.tsv --scheme xiaohe --dict data/out/base.lx --report /tmp/hand.md
  make eval            # 六份基线报告到 docs/eval/
  make hand-keys       # 重生成 hand-200 的按键列
  ```
  顶部一句改为「设计见 spec，计划见 docs/superpowers/plans/（计划 1–3 已实施）」。
- `README.md`：命令示例加 `eval`/`--explain`；「评测」小节链接 `docs/eval/<日期>-baseline.md` 与 `-pruning.md`，列六个数字的一行摘要。
- spec 第 4 行状态：追加「；计划 3（分期 3）已实施合入 main（<日期>）」（合入时再补 commit id）。

- [ ] **Step 3: 全部门禁**

```bash
cargo fmt --all -- --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace 2>&1 | tail -5
cargo llvm-cov --workspace --all-features --fail-under-lines 80 2>&1 | tail -5
cargo check -p lingxi-engine --target aarch64-apple-ios
uv run --directory tools/corpus pytest -q
```

Expected: 全部通过；覆盖率不低于计划 2 合并时的 97.89% 太多（新代码都有单元测试，预期 ≥ 95%）。低于 90% 就找出未覆盖文件（`cargo llvm-cov --workspace --all-features --html`）补测试，不要靠删代码。

- [ ] **Step 4: 提交**

```bash
git add -A
git commit -m "chore: 删除 placeholder_len，文档同步计划 3 的命令与基线"
```

- [ ] **Step 5: 合入**

按 superpowers:finishing-a-development-branch：工作树 `plan-3-phase-3` 的分支 fast-forward 进 `main`，删工作树与分支；把 spec 状态行的 commit id 补上后再提交一次 `docs:`。

---

## 自审记录（写计划时已做，执行者可跳过）

**Spec 覆盖**：§4 度量方法 → Task 14/17；§7.1 占位边长度 1、删 `placeholder_len` → Task 7/19；§7.2 增量节点、末词合并、tail 束、转移分、K=3、无 LM 退化 → Task 6/7/8/9；§7.3 三条 → Task 9；§7.4 Select/Space/Enter/Backspace/Escape/reset/predictions/preedit → Task 10/11；§7.5 `explain`、`EngineConfig::set`、`constants.rs` 位置 → Task 4/12；§9.2 主读音平局修正与 `keys` 的 ties-kept → Task 1/2/3；§10 `eval` 错误处理、事件流性质 → Task 11/14；§11.1 引擎测试清单、`sample-bigram.tsv`、`testkit`、黄金用例 → Task 5–12；§11.2 `eval` 全部细节、`hand-200.tsv`、`Makefile eval` → Task 14/15/16/17；§12 分期 3（含剪枝对比与「85% 非门禁」）→ Task 17/18；附录 B 两行 → Task 4/1。

**刻意不做（留给后续分期，spec 已写明）**：`SpanCache`、`lookup_top`、`bench`（分期 5）；`Learner` trait 与个人 n-gram 插值（分期 4）；多词库合并（Plan 4 设计项）。

**类型一致性核对点**：`Arc.bounds: Vec<usize>` 在 Task 7 定义、Task 9 `Sentence.bounds: Vec<Bound>` 转换；`Context` 只在 `scorer.rs` 定义，`lattice`/`prefix`/`engine` 都从那里 `use`；`Ranked` 无 `bounds` 字段（Task 9 起）；`build_preedit(&Composition, Option<&Sentence>)`（Task 10 起）；`Engine::keys()` 返回剩余键、`segment_count()` 返回段数（Task 11），`engine_prop` 据此写不变量；`tune::apply` 返回 `Result<EngineConfig, String>`，`query::run`/`eval::run` 用 `?` 转 `Box<dyn Error>`；`report::summary(stats, max_keys, elapsed)` 三参数，Task 14 Step 5 的调用与之一致。
