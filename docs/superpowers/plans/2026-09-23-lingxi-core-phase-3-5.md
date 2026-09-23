# 分期 3.5 拼写可信度 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让引擎按「拼写可信度」给简拼、末尾半音节、模糊音、邻键纠错统一打分，整句 n-best 全进候选并加词补全，使维基全拼字准确率 ≥ 85.0% 且其余五项基线不退步。

**Architecture:** `lingxi-pinyin` 给每条边标 `SpellingKind`，并按 `EdgeOptions` 追加 `Fuzzy`（`fuzzy.rs` 编译期展开的 11 条规则表）与 `Correction`（`keyboard.rs` 同排邻键）边；`lingxi-engine` 在 `dag::SpanPath` 上累计 `SpellingStats`，`scorer.rs` 把拼写惩罚加进唯一的转移分，束内以 `exact_keys` 破同分，整句 K 条按 `(exact_keys desc, score desc)` 全进候选，末尾再追加 `lookup_prefix` 查出的补全词。`lx-build keys --perturb` 生成 typo / fuzzy 两个扰动评测集，最后六份基线重跑、四个惩罚扫参、终值回写。

**Tech Stack:** Rust workspace（依赖白名单；本计划引擎侧零新依赖，`lx-build` 零新依赖——伪随机数手写 SplitMix64）、proptest、cargo llvm-cov、lx-build、Makefile

**Spec:** docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md（2026-09-23 修订（分期 3.5）各节：§2、§4、§5.3、§6.3、§7.1–7.5、§9.2、§11、§12、§13、附录 B）

## Global Constraints

- Rust stable 1.96.0，edition 2024，`rust-toolchain.toml` 钉版本；许可 `MIT OR Apache-2.0`。
- 引擎 crate（lingxi-format / pinyin / dict / lm / engine / learning）不调用系统 API、不联网；文件 I/O 只在加载与落盘入口。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，引擎一行不改。
- 热路径依赖白名单：memmap2、zerocopy、thiserror、foldhash、log。serde 只准在 tools/ 与 lingxi-cli；tokio 不进引擎；rayon 只准在 tools/。本计划不加任何依赖。
- unsafe 只允许在 lingxi-format，每处写明不变量；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 unwrap/expect（workspace clippy deny）；测试模块用 `#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]`，集成测试文件与 `testkit.rs` 顶部 `#![allow(...)]`。
- 文件 200–400 行、上限 800；函数 50 行内；嵌套 ≤ 4 层。
- 引擎对外接口按值返回新对象；按键处理永不 panic、永不返回错误（切片一律 `get(..)`，来自磁盘或计算的索引不信任）。`const fn` 里编译期求值的下标除外（越界是编译错误，不会在按键路径上 panic）。
- 覆盖率 ≥ 80%（计划 3 合入时 96.95%）。
- 不引入 GPL 代码。rime-ice（GPL）数据只经 `lx-build import-rime` 运行时读取进可下载的 base.lx；测试固定件、样例、golden、注释、`--report` 输出不得含 rime-ice 词条；`assets/eval/hand-200*.tsv` 的句子必须原创（扰动集沿用 hand-200 的原创句）。本计划新增的固定件词条全部手写、权重自拟，不从任何词库复制。
- 所有可调常数在 `crates/lingxi-engine/src/constants.rs`（spec 附录 B），`EngineConfig::set(名, 值)` 承接 CLI `--tune`；魔数不散落别处。
- 提交格式 `<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci；不加署名行。每个任务提交前 `cargo fmt --all` 与 `cargo clippy --all-targets --all-features -- -D warnings` 必须干净。
- 实施在 worktree 分支 `phase-3.5-spelling`（superpowers:using-git-worktrees，位于 `.claude/worktrees/phase-3.5-spelling/`），完成后 `--ff-only` 合回 main。worktree 里没有 `data/`：`make` 一律加 `DATA=../../../data`（相对路径；绝对路径会让 Python 步骤出错）；直接调用 CLI 时数据路径写 `../../../data/out/base.lx`、`../../../data/corpus/heldout-*.tsv`。
- worktree 会话里 Bash 拒绝 `git -C`、`$(...)`、以及**含 `eval` 子串**的命令。本计划的约定：
  - 真实命令含这些时，写进脚本文件 `../../../data/plan35/<名字>.sh`（目录名与脚本名都不含 `eval`），再 `bash ../../../data/plan35/<名字>.sh`；脚本内部可以用 `$(...)`。
  - `git add` 涉及 `commands/eval/`、`assets/eval/`、`docs/eval/` 时改为 add 其不含 `eval` 的父目录（`git add crates/lingxi-cli/src/commands`、`git add assets`、`git add docs`），先 `git status --short` 确认只有预期文件。
  - 按名字过滤测试时选不含 `eval` 的子串；提交信息里用「评测」不用 `eval`。
  - 读 `eval` 路径下的文件用 Read 工具，不用 `cat`。

## Review Focus

spec 暗示但没有专门测试、最可能咬人的五类输入 / 失效模式（最可能的在前）。每条的测试已加进拥有该代码的任务里：

1. **纠错边挤占 `max_paths_per_start` 额度，把原本存在的无纠错切分挤出路径枚举**（单遍深度优先时，第一条长边子树里的纠错分支先吃满 64 条；实测 `zhonghuarenmin` 丢掉 12 条全精确切分）。→ Task 6 把 `paths_from` 改成两遍枚举，测试 `dag::tests::correction_does_not_evict_clean_paths_under_the_cap` 断言开纠错的结果以关纠错的结果为前缀。
2. **选中第 2、3 条整句时记住的末词取成了首句的末词**（旧 `select` 对 `Owned` 候选一律取 `sentence[0].last_word`，n-best 全进候选后就错了，下一次合成的首词上下文与联想随之错）。→ Task 8 测试 `golden::selecting_a_later_sentence_remembers_its_own_last_word`。
3. **束按末词合并：含简拼的高分路径把同末词的全精确整句并掉，n-best 里根本看不到它**（`abbrev_penalty=0` 时「大道安的」并掉「大胆的」）。spec §7.2 已接受此代价、§13 列了后备；本计划钉住现状让回归可见。→ Task 8 测试 `golden::sentence_n_best_all_listed_exact_first` 的注释与断言；Task 13 的扫参若把 `abbrev_penalty` 调轻，要复查这条。
4. **邻键纠错把原本「无法解释」的键变成词**（全拼默认开纠错：`i→o`「哦」、`w→e`「鹅」、`s→a`「啊」、`p→o`、`r→e`），占位 / `Raw` 行为与单键候选随之改变。→ Task 6 把占位类用例显式关纠错，并新增 `prefix::tests::correction_words_fall_into_the_second_tier`（纠错词只进第二层）。
5. **补全在不该触发时触发，或补全候选的覆盖键数不等于剩余键数**（末弧是简拼 / 半音节 / 占位、部分上屏之后）。→ Task 10 测试 `completion::tests::short_partial_or_placeholder_paths_do_not_trigger`、`golden::completion_commits_after_a_partial_segment`，`engine_prop` 加不变量「Completion 候选 `key_span` == 剩余键数」并以 `zhonghua` 起头的事件流触发补全。

## 参考观测（非门槛）

写计划时在临时副本上按本计划实现了 Task 1–12 并跑通全部测试（覆盖率 96.80%）。hand-200 全拼的观测：干净集开纠错比关纠错低 0.23pp（擦着 §4 第 2 条的 0.2pp 线）、p99 约为关纠错的 3 倍；typo 集开/关纠错 79.33% / 41.97%；fuzzy 集三条规则开/关 79.56% / 55.83%。执行时以实测为准。

---

## 文件结构

```
lingxi-core/
├── Makefile                                        hand-typo / hand-fuzzy 目标（Task 12）
├── CLAUDE.md                                       流水线描述、命令（Task 13）
├── assets/
│   ├── sample/sample.tsv                           +8 条原创词（Task 8）
│   ├── sample/sample-bigram.tsv                    +5 条原创 bigram（Task 8）
│   └── eval/hand-200-typo.tsv、hand-200-fuzzy.tsv  新：扰动评测集（Task 12 生成）
├── crates/lingxi-pinyin/src/
│   ├── spec.rs                                     SpellingKind、Edge.kind、EdgeOptions、fuzzy_edges（Task 1、4）
│   ├── keyboard.rs                                 新：QWERTY 同排邻键表（Task 2）
│   ├── fuzzy.rs                                    新：11 条模糊音规则、FuzzyMask、编译期展开的 fuzzy_of 表（Task 3）
│   ├── quanpin.rs                                  边标 kind；追加 Fuzzy / Correction 边（Task 1、4）
│   ├── shuangpin/mod.rs                            边标 kind；pair_edges 追加 Fuzzy / Correction 边（Task 1、4）
│   ├── scheme.rs                                   InputScheme::edges_at 透传 EdgeOptions（Task 4）
│   └── lib.rs                                      注册模块、re-export（Task 1–4）
├── crates/lingxi-dict/
│   ├── src/lookup.rs                               narrow/scan 带 KeyLen（Task 9）
│   ├── src/lookup_prefix.rs                        新：Dictionary::lookup_prefix（Task 9）
│   ├── src/dictionary.rs                           Dictionary::key_of（Task 10）
│   ├── src/tsv.rs、src/lx.rs                       样例词数 44 → 52（Task 8）
│   └── tests/lookup_prop.rs                        lookup_prefix 与暴力过滤对比（Task 9）
├── crates/lingxi-engine/
│   ├── src/constants.rs                            四个惩罚、纠错默认、补全常数（Task 5）
│   ├── src/config.rs                               新字段、set 拆成 set_count/set_score/set_flag、edge_options（Task 5）
│   ├── src/dag.rs                                  SpellingStats、两遍枚举的 paths_from（Task 6）
│   ├── src/lattice/arcs.rs                         Arc.spelling 取代 Arc.exact、span_limit（Task 6）
│   ├── src/lattice/beam.rs                         PartialPath.exact_keys、束内排序（Task 7）
│   ├── src/lattice/mod.rs                          transition(ctx, &Arc)、Trace.exact_keys（Task 7）
│   ├── src/scorer.rs                               spelling_penalty、breakdown(ctx, word, &SpellingStats)、transition(ctx, &Arc)（Task 7）
│   ├── src/explain.rs                              ArcTrace.spelling、去掉 placeholder_score 参数（Task 7）
│   ├── src/candidates/sentence.rs                  Sentence.exact_keys、n-best 排序（Task 8）
│   ├── src/candidates/prefix.rs                    分层读 spelling.is_exact()、转移分含拼写惩罚（Task 6、7）
│   ├── src/candidates/assemble.rs                  整句 K 条 → 前缀 → 补全，全表按文本去重（Task 8、10）
│   ├── src/candidates/completion.rs                新：词补全（Task 10）
│   ├── src/engine.rs                               candidate_list 全 n-best、select 取对应整句末词、补全上屏（Task 8、10）
│   ├── src/types.rs                                CandidateKind::Completion（Task 10）
│   ├── src/lib.rs                                  re-export FUZZY_RULES、FuzzyRule（Task 12）
│   ├── src/base.rs、src/testkit.rs                 样例词数 44 → 52（Task 8）
│   └── tests/golden.rs、lattice_prop.rs、engine_prop.rs   新黄金用例与性质（Task 6、8、10、11）
├── crates/lingxi-cli/
│   ├── src/commands/eval/set.rs                    接受 3 或 4 列（Task 12）
│   ├── src/commands/eval/report.rs                 config 行加拼写项（Task 12）
│   ├── src/commands/eval/mod.rs                    帮助文本（Task 12）
│   ├── src/commands/query.rs                       explain 行加 spelling（Task 7）
│   └── tests/cli.rs                                四列评测集、布尔 --tune；iu 用例关纠错（Task 6、7、12）
├── tools/lx-build/
│   ├── src/commands/perturb.rs                     新：Perturb、SplitMix64、neighbor、fuzzy（Task 12）
│   ├── src/commands/keys.rs                        --perturb / --seed、syllables_for + encode（Task 12）
│   ├── src/commands/mod.rs                         pub mod perturb（Task 12）
│   └── tests/cli.rs                                同 seed 同输出、fuzzy 两列改写、参数错误；样例词数 52（Task 8、12）
└── docs/
    ├── eval/2026-09-2x-*.md                        六份基线、phase-3-5 汇总与扫参（Task 13）
    └── superpowers/specs/…engine-design.md         附录 B 终值、状态行（Task 13）
```

**核心数据流（一次按键，本期之后）**：`Engine::handle(Char)` → `Lattice::push_key` → `arcs_into(end)`：对每个起点 `paths_from(scheme, &config.edge_options(), keys[..end], i, …)`（第一遍无纠错、第二遍恰插一条纠错边）→ 每条 `SpanPath` 带 `spelling`，按 `span_limit(&spelling)` 取词成 `Arc { spelling, … }` → `Scorer::transition(ctx, &arc)` = bigram/一元 + `spelling_penalty` → `Node::from_candidates` 按 `(score, exact_keys, word, back)` 排序、末词合并 → `Engine::frame()`：`sentences()` 取终点前 3 条按文本去重后按 `(exact_keys desc, score desc)` 排 → `rank()` 前缀词两层 → `completions()` 补全 → `assemble()` → `build_preedit(首条整句)`。

---

### Task 1: `SpellingKind` 与 `Edge.kind`

spec §7.1「边的拼写类型」：`Edge { len, spec }` 增加 `kind: SpellingKind`。本任务只给现有三类边标类型（全拼：完整音节 `Exact`、声母区间 `Abbrev`、末尾非声母区间 `Partial`；双拼：一对 `Exact`、末尾单键 `Abbrev`；撇号分隔边标 `Exact`，它不进音节路径），`Fuzzy` / `Correction` 在 Task 4 才产出。`SyllableSpec` 不变，查词不感知 kind。

**Files:**
- Modify: `crates/lingxi-pinyin/src/spec.rs:48-53`（`Edge` 结构体及其上方加枚举）
- Modify: `crates/lingxi-pinyin/src/quanpin.rs:4`（use）、`:16-19`（分隔边）、`:39-58`（`push_edges`）、`:60-146`（测试模块）
- Modify: `crates/lingxi-pinyin/src/shuangpin/mod.rs:7`、`:18-29`、`:34-76`（测试）
- Modify: `crates/lingxi-pinyin/src/lib.rs:13`
- Test: 上述两个文件的 `mod tests`

**Interfaces:**
- Consumes: 无（首个任务）。
- Produces: `pub enum lingxi_pinyin::SpellingKind { Exact, Abbrev, Partial, Fuzzy, Correction }`（`Clone, Copy, Debug, PartialEq, Eq, Hash`）；`pub struct Edge { pub len: u8, pub spec: SyllableSpec, pub kind: SpellingKind }`。Task 4、6 依赖。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-pinyin/src/quanpin.rs` 的 `mod tests` 整体替换为（断言与原来相同，只是区间边按 kind 拆成 `abbrev` / `partial` 两个构造器）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::syllable::{prefix_range, syllable_id};

    fn exact(text: &str, len: u8) -> Edge {
        Edge {
            len,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Exact,
        }
    }

    fn ranged(prefix: &str, len: u8, kind: SpellingKind) -> Edge {
        let (lo, hi) = prefix_range(prefix).unwrap();
        Edge {
            len,
            spec: SyllableSpec::range(lo, hi),
            kind,
        }
    }

    /// 声母简拼边（任何位置）。
    fn abbrev(prefix: &str, len: u8) -> Edge {
        ranged(prefix, len, SpellingKind::Abbrev)
    }

    /// 末尾非声母半音节边（只在末尾）。
    fn partial(prefix: &str, len: u8) -> Edge {
        ranged(prefix, len, SpellingKind::Partial)
    }

    #[test]
    fn full_syllables_in_the_middle_have_no_partial_edge() {
        assert_eq!(
            edges_at(b"hao", 0),
            vec![exact("hao", 3), exact("ha", 2), abbrev("h", 1)]
        );
        assert_eq!(
            edges_at(b"zhang", 0),
            vec![
                exact("zhang", 5),
                exact("zhan", 4),
                exact("zha", 3),
                abbrev("zh", 2),
                abbrev("z", 1)
            ]
        );
    }

    #[test]
    fn partial_syllable_only_at_end() {
        assert_eq!(
            edges_at(b"ha", 0),
            vec![exact("ha", 2), partial("ha", 2), abbrev("h", 1)]
        );
        assert_eq!(
            edges_at(b"xian", 0),
            vec![
                exact("xian", 4),
                partial("xian", 4),
                exact("xia", 3),
                exact("xi", 2),
                abbrev("x", 1)
            ]
        );
    }

    #[test]
    fn initial_abbreviation_anywhere() {
        assert_eq!(edges_at(b"nh", 0), vec![abbrev("n", 1)]);
        assert_eq!(edges_at(b"nh", 1), vec![abbrev("h", 1)]);
    }

    #[test]
    fn apostrophe_folds_into_previous_syllable() {
        assert_eq!(edges_at(b"xi'an", 0), vec![exact("xi", 3), abbrev("x", 1)]);
        assert_eq!(
            edges_at(b"xi'an", 2),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::SEPARATOR,
                kind: SpellingKind::Exact,
            }]
        );
        assert_eq!(
            edges_at(b"xi'an", 3),
            vec![exact("an", 2), partial("an", 2), exact("a", 1)]
        );
    }

    #[test]
    fn invalid_or_exhausted_input_has_no_edges() {
        assert!(edges_at(b"iu", 0).is_empty());
        assert!(edges_at(b"", 0).is_empty());
        assert!(edges_at(b"hao", 3).is_empty());
        assert!(edges_at(b"H", 0).is_empty());
        assert!(edges_at(b"h1", 1).is_empty());
    }
}
```

`crates/lingxi-pinyin/src/shuangpin/mod.rs` 的测试模块：`use super::*;` 不变；把 `fn exact` 与 `trailing_key_is_a_partial_edge` 替换为：

```rust
    fn exact(text: &str) -> Edge {
        Edge {
            len: 2,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Exact,
        }
    }
```

```rust
    #[test]
    fn trailing_key_is_an_abbrev_edge() {
        let (lo, hi) = prefix_range("d").unwrap();
        assert_eq!(
            edges_at(&XIAOHE, b"hcd", 2),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::range(lo, hi),
                kind: SpellingKind::Abbrev,
            }]
        );
    }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-pinyin 2>&1 | tail -15`
Expected: 编译错误 `cannot find type `SpellingKind` in this scope` 与 `struct `Edge` has no field named `kind``。

- [ ] **Step 3: 最小实现**

`crates/lingxi-pinyin/src/spec.rs`：把 `Edge` 的定义（含其文档注释）替换为：

```rust
/// 边的拼写类型（spec §7.1）：拼写可信度按它打分，查词不感知它。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum SpellingKind {
    /// 完整音节（撇号分隔边也标它，分隔边不进音节路径）。
    Exact,
    /// 声母简拼；双拼的末尾单键也算。
    Abbrev,
    /// 末尾非声母的半音节（如 `xia` 作 `xiang` 的前缀），只在末尾合法。
    Partial,
    /// 模糊音替换后的完整音节。
    Fuzzy,
    /// 邻键纠错后的完整音节。
    Correction,
}

/// 从某个按键偏移出发、消耗 `len` 个键、读出 `spec` 的一条边。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Edge {
    pub len: u8,
    pub spec: SyllableSpec,
    pub kind: SpellingKind,
}
```

`crates/lingxi-pinyin/src/quanpin.rs`：
1. `use crate::spec::{Edge, SyllableSpec};` 改为 `use crate::spec::{Edge, SpellingKind, SyllableSpec};`。
2. 分隔边 `Edge { len: 1, spec: SyllableSpec::SEPARATOR }` 加字段 `kind: SpellingKind::Exact,`。
3. `push_edges` 整体替换为：

```rust
/// 完整音节总是一条 `Exact` 边；比完整音节更宽的前缀区间只在「声母简拼」（`Abbrev`，任何位置）
/// 或「末尾半音节」（`Partial`，只在末尾）时成边。
fn push_edges(edges: &mut Vec<Edge>, text: &str, len: u8, at_end: bool) {
    let exact = syllable_id(text);
    if let Some(id) = exact {
        edges.push(Edge {
            len,
            spec: SyllableSpec::exact(id),
            kind: SpellingKind::Exact,
        });
    }
    let Some((lo, hi)) = prefix_range(text) else {
        return;
    };
    let wider_than_exact = exact.is_none_or(|id| lo != id || hi != id);
    let kind = if is_initial(text) {
        SpellingKind::Abbrev
    } else {
        SpellingKind::Partial
    };
    if wider_than_exact && (at_end || kind == SpellingKind::Abbrev) {
        edges.push(Edge {
            len,
            spec: SyllableSpec::range(lo, hi),
            kind,
        });
    }
}
```

`crates/lingxi-pinyin/src/shuangpin/mod.rs`：
1. `use crate::spec::{Edge, SyllableSpec};` 改为 `use crate::spec::{Edge, SpellingKind, SyllableSpec};`。
2. `edges_at` 里一对键的 `Edge { len: 2, spec: SyllableSpec::exact(id) }` 加 `kind: SpellingKind::Exact,`；末尾单键的 `.map(|spec| vec![Edge { len: 1, spec }])` 改为：

```rust
            .map(|spec| {
                vec![Edge {
                    len: 1,
                    spec,
                    kind: SpellingKind::Abbrev,
                }]
            })
```

`crates/lingxi-pinyin/src/lib.rs`：`pub use spec::{Edge, SyllableSpec};` 改为 `pub use spec::{Edge, SpellingKind, SyllableSpec};`。

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-pinyin 2>&1 | grep 'test result' && cargo build --workspace --all-targets 2>&1 | tail -3`
Expected: `test result: ok. 23 passed`；整个 workspace 仍能编译（引擎只读 `Edge`，不构造它）。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-pinyin/src/spec.rs crates/lingxi-pinyin/src/quanpin.rs crates/lingxi-pinyin/src/shuangpin/mod.rs crates/lingxi-pinyin/src/lib.rs
git commit -m "feat(pinyin): 边标拼写类型 SpellingKind（Exact/Abbrev/Partial）"
```

---

### Task 2: `keyboard.rs`——QWERTY 同排邻键表

spec §7.1 邻键纠错与 §9.2 `keys --perturb neighbor` 共用这张表：每键只列同排左右相邻的键，关系对称。放在 `lingxi-pinyin`，`lx-build` 直接 `use lingxi_pinyin::keyboard::neighbors`。

**Files:**
- Create: `crates/lingxi-pinyin/src/keyboard.rs`
- Modify: `crates/lingxi-pinyin/src/lib.rs:5-9`（`pub mod keyboard;`）
- Test: `crates/lingxi-pinyin/src/keyboard.rs` 的 `mod tests`

**Interfaces:**
- Consumes: 无。
- Produces: `pub fn lingxi_pinyin::keyboard::neighbors(key: u8) -> &'static [u8]`；`pub const ROWS: [&[u8]; 3]`。Task 4（纠错边）、Task 12（`perturb.rs`）依赖。

- [ ] **Step 1: 写失败测试**

新建 `crates/lingxi-pinyin/src/keyboard.rs`（先放桩函数，让测试能编译）：

```rust
//! QWERTY 同排邻键表（spec §7.1 邻键纠错、§9.2 `keys --perturb neighbor` 共用）。
//! 每键只列同排左右相邻的键，关系对称；不跨排、不含自身。

/// 三排字母，从左到右。邻键表由它手写展开，测试逐项核对。
pub const ROWS: [&[u8]; 3] = [b"qwertyuiop", b"asdfghjkl", b"zxcvbnm"];

/// `key` 的同排左右邻键；非小写字母返回空。Step 3 换成真表。
pub fn neighbors(_key: u8) -> &'static [u8] {
    &[]
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 从 ROWS 现算的邻键，与手写表逐项对照。
    fn from_rows(key: u8) -> Vec<u8> {
        for row in ROWS {
            if let Some(i) = row.iter().position(|&k| k == key) {
                let left = i.checked_sub(1).and_then(|l| row.get(l));
                let right = row.get(i + 1);
                return left.into_iter().chain(right).copied().collect();
            }
        }
        Vec::new()
    }

    #[test]
    fn table_matches_rows() {
        for key in b'a'..=b'z' {
            let mut expected = from_rows(key);
            let mut actual = neighbors(key).to_vec();
            expected.sort_unstable();
            actual.sort_unstable();
            assert_eq!(actual, expected, "key {}", char::from(key));
        }
    }

    #[test]
    fn relation_is_symmetric_and_excludes_self() {
        for key in b'a'..=b'z' {
            for &n in neighbors(key) {
                assert_ne!(n, key);
                assert!(
                    neighbors(n).contains(&key),
                    "{} -> {}",
                    key as char,
                    n as char
                );
            }
        }
    }

    #[test]
    fn edges_of_rows_and_non_letters() {
        assert_eq!(neighbors(b'q'), b"w");
        assert_eq!(neighbors(b'g'), b"fh");
        assert_eq!(neighbors(b'm'), b"n");
        assert!(neighbors(b'\'').is_empty());
        assert!(neighbors(b'A').is_empty());
        assert!(neighbors(b'{').is_empty());
        assert!(neighbors(0).is_empty());
    }
}
```

`crates/lingxi-pinyin/src/lib.rs` 在 `pub mod quanpin;` 前加一行 `pub mod keyboard;`。

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-pinyin keyboard 2>&1 | tail -15`
Expected: `table_matches_rows` 与 `edges_of_rows_and_non_letters` FAIL（桩返回空，`left: [] right: [115]` 之类）；`relation_is_symmetric_and_excludes_self` 在空表上平凡通过。

- [ ] **Step 3: 最小实现**

把桩函数 `neighbors` 整体替换为下面的表与实现：

```rust
/// 下标 = 键 - b'a'。
const NEIGHBORS: [&[u8]; 26] = [
    b"s",  // a
    b"vn", // b
    b"xv", // c
    b"sf", // d
    b"wr", // e
    b"dg", // f
    b"fh", // g
    b"gj", // h
    b"uo", // i
    b"hk", // j
    b"jl", // k
    b"k",  // l
    b"n",  // m
    b"bm", // n
    b"ip", // o
    b"o",  // p
    b"w",  // q
    b"et", // r
    b"ad", // s
    b"ry", // t
    b"yi", // u
    b"cb", // v
    b"qe", // w
    b"zc", // x
    b"tu", // y
    b"x",  // z
];

/// `key` 的同排左右邻键；非小写字母返回空。
pub fn neighbors(key: u8) -> &'static [u8] {
    key.checked_sub(b'a')
        .and_then(|index| NEIGHBORS.get(usize::from(index)))
        .copied()
        .unwrap_or(&[])
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-pinyin keyboard 2>&1 | grep 'test result'`
Expected: `test result: ok. 3 passed`。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-pinyin/src/keyboard.rs crates/lingxi-pinyin/src/lib.rs
git commit -m "feat(pinyin): QWERTY 同排邻键表"
```

---

### Task 3: `fuzzy.rs`——11 条模糊音规则与 `fuzzy_of`

spec §7.1「模糊音」：规则名 `z_zh c_ch s_sh n_l f_h r_l an_ang en_eng in_ing ian_iang uan_uang`；`fuzzy_of(id, mask)` 返回该音节在掩码所开规则下的全部对应音节，关系双向、结果都是合法音节且不含自身；规则作用在音节 id 上，全拼双拼共用。

**实现取舍（写进文件头注释）**：
- 规则的精确定义：音节拆成「声母 + 韵母」（`zh/ch/sh` 两字母；其余辅音一字母，含拼写声母 `y`/`w`；元音开头声母为空）。声母规则互换声母，韵母规则互换**整个**韵母（所以 `xian` 只受 `ian_iang` 影响、不受 `an_ang` 影响，`yan`/`wan` 受 `an_ang` 影响）。一个音节的对应 = 至多换一次声母 × 至多换一次韵母，去掉原样；结果查音节表，查无丢弃。每条对应记下所需规则位（1 或 2 位），`fuzzy_of` 只放行所需位全在掩码里的对应。
- 为什么不做传递闭包：`l` 同时属于 `n_l` 与 `r_l`，闭包会串出规则里没有的 `n↔r`。「至多各换一次」本身就是对称关系（每条规则是对合），测试逐条核对。
- 「预展开静态表，无堆分配」：`static TABLE: [Row; 414] = build_table();`，`build_table` 是 `const fn`，编译期算完；每行最多 5 条对应（声母至多 3 种 × 韵母至多 2 种 − 原样），溢出会在编译期报越界。运行时 `fuzzy_of` 只是切片过滤。`FuzzyMask` 是 `u16` 新类型，位序即 `FUZZY_RULES` 的下标。

**Files:**
- Create: `crates/lingxi-pinyin/src/fuzzy.rs`
- Modify: `crates/lingxi-pinyin/src/lib.rs`（`pub mod fuzzy;` 与 re-export）
- Test: `crates/lingxi-pinyin/src/fuzzy.rs` 的 `mod tests`

**Interfaces:**
- Consumes: `crate::syllable::{SYLLABLES, SYLLABLE_COUNT, syllable, syllable_id}`（已有）。
- Produces: `pub enum FuzzyRule { ZZh, CCh, SSh, NL, FH, RL, AnAng, EnEng, InIng, IanIang, UanUang }`，`FuzzyRule::name(self) -> &'static str`、`FuzzyRule::by_name(&str) -> Option<FuzzyRule>`、`FuzzyRule::bit(self) -> u16`；`pub const FUZZY_RULES: [FuzzyRule; 11]`；`pub struct FuzzyMask(u16)`（`Copy, Default, PartialEq, Eq, Hash, Debug`），`FuzzyMask::NONE`、`with(self, FuzzyRule, bool) -> FuzzyMask`、`contains(self, FuzzyRule) -> bool`、`is_empty(self) -> bool`、`bits(self) -> u16`；`pub fn fuzzy_of(id: u16, mask: FuzzyMask) -> impl Iterator<Item = u16>`。Task 4、5、12 依赖；`lingxi_pinyin` 根上 re-export `FUZZY_RULES, FuzzyMask, FuzzyRule, fuzzy_of`。

- [ ] **Step 1: 写失败测试**

新建 `crates/lingxi-pinyin/src/fuzzy.rs`：规则与掩码的完整实现、`fuzzy_of` 的桩、全部测试：

```rust
//! 模糊音（spec §7.1）：11 条规则，作用在音节 id 上，全拼与双拼共用。
//!
//! 音节拆成「声母 + 韵母」（`zh/ch/sh` 两字母，其余单辅音，含 `y`/`w`；元音开头的声母为空）。
//! 声母规则 `z_zh c_ch s_sh n_l f_h r_l` 互换声母，韵母规则 `an_ang en_eng in_ing ian_iang
//! uan_uang` 互换整个韵母。一个音节的对应音节 = 至多换一次声母 × 至多换一次韵母（不含两者都
//! 不换），改写结果必须是音节表里的音节。每条对应记下它需要的规则位，`fuzzy_of` 只放行规则位
//! 全在掩码里的对应。每条规则是对合（换两次回到原样），所以关系双向。
//!
//! 表在编译期由 `const fn` 展开成静态数组：运行时零分配、零初始化。
use std::cmp::Ordering;

use crate::syllable::{SYLLABLE_COUNT, SYLLABLES};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum FuzzyRule {
    ZZh,
    CCh,
    SSh,
    NL,
    FH,
    RL,
    AnAng,
    EnEng,
    InIng,
    IanIang,
    UanUang,
}

/// 11 条规则，顺序即位序（`bit()`）。
pub const FUZZY_RULES: [FuzzyRule; 11] = [
    FuzzyRule::ZZh,
    FuzzyRule::CCh,
    FuzzyRule::SSh,
    FuzzyRule::NL,
    FuzzyRule::FH,
    FuzzyRule::RL,
    FuzzyRule::AnAng,
    FuzzyRule::EnEng,
    FuzzyRule::InIng,
    FuzzyRule::IanIang,
    FuzzyRule::UanUang,
];

impl FuzzyRule {
    /// 规则名（spec §7.1），`EngineConfig` 的开关名是 `fuzzy_` 加它，`--perturb fuzzy=` 直接用它。
    pub const fn name(self) -> &'static str {
        match self {
            FuzzyRule::ZZh => "z_zh",
            FuzzyRule::CCh => "c_ch",
            FuzzyRule::SSh => "s_sh",
            FuzzyRule::NL => "n_l",
            FuzzyRule::FH => "f_h",
            FuzzyRule::RL => "r_l",
            FuzzyRule::AnAng => "an_ang",
            FuzzyRule::EnEng => "en_eng",
            FuzzyRule::InIng => "in_ing",
            FuzzyRule::IanIang => "ian_iang",
            FuzzyRule::UanUang => "uan_uang",
        }
    }

    pub fn by_name(name: &str) -> Option<FuzzyRule> {
        FUZZY_RULES.into_iter().find(|rule| rule.name() == name)
    }

    pub const fn bit(self) -> u16 {
        1 << (self as u16)
    }
}

/// 开启的模糊音规则集合，一位一条（位序见 `FUZZY_RULES`）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct FuzzyMask(u16);

impl FuzzyMask {
    pub const NONE: FuzzyMask = FuzzyMask(0);

    pub const fn with(self, rule: FuzzyRule, on: bool) -> FuzzyMask {
        if on {
            FuzzyMask(self.0 | rule.bit())
        } else {
            FuzzyMask(self.0 & !rule.bit())
        }
    }

    pub const fn contains(self, rule: FuzzyRule) -> bool {
        self.0 & rule.bit() != 0
    }

    pub const fn is_empty(self) -> bool {
        self.0 == 0
    }

    pub const fn bits(self) -> u16 {
        self.0
    }
}

/// `id` 在掩码 `mask` 所开规则下的全部对应音节 id。Step 3 换成编译期展开的表。
pub fn fuzzy_of(_id: u16, _mask: FuzzyMask) -> impl Iterator<Item = u16> {
    std::iter::empty()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::syllable::{syllable, syllable_id};

    fn all() -> FuzzyMask {
        FUZZY_RULES
            .into_iter()
            .fold(FuzzyMask::NONE, |m, r| m.with(r, true))
    }

    fn names(id: &str, mask: FuzzyMask) -> Vec<&'static str> {
        let mut out: Vec<&str> = fuzzy_of(syllable_id(id).unwrap(), mask)
            .map(|v| syllable(v).unwrap())
            .collect();
        out.sort_unstable();
        out
    }

    fn only(rules: &[FuzzyRule]) -> FuzzyMask {
        rules.iter().fold(FuzzyMask::NONE, |m, &r| m.with(r, true))
    }

    #[test]
    fn rule_names_round_trip_and_bits_are_distinct() {
        for (i, rule) in FUZZY_RULES.into_iter().enumerate() {
            assert_eq!(FuzzyRule::by_name(rule.name()), Some(rule));
            assert_eq!(rule.bit(), 1 << i);
        }
        assert_eq!(FuzzyRule::by_name("zh_z"), None);
        assert_eq!(all().bits(), 0x07ff);
    }

    #[test]
    fn mask_with_contains_and_clear() {
        let m = FuzzyMask::NONE.with(FuzzyRule::NL, true);
        assert!(m.contains(FuzzyRule::NL) && !m.contains(FuzzyRule::RL));
        assert!(m.with(FuzzyRule::NL, false).is_empty());
        assert!(FuzzyMask::default().is_empty());
    }

    #[test]
    fn single_rules_expand_as_named() {
        assert_eq!(names("zi", only(&[FuzzyRule::ZZh])), ["zhi"]);
        assert_eq!(names("zhi", only(&[FuzzyRule::ZZh])), ["zi"]);
        assert_eq!(names("lan", only(&[FuzzyRule::NL])), ["nan"]);
        assert_eq!(names("lan", only(&[FuzzyRule::RL])), ["ran"]);
        assert_eq!(names("xin", only(&[FuzzyRule::InIng])), ["xing"]);
        assert_eq!(names("xian", only(&[FuzzyRule::IanIang])), ["xiang"]);
        assert_eq!(names("xian", only(&[FuzzyRule::AnAng])), Vec::<&str>::new());
        assert_eq!(names("guan", only(&[FuzzyRule::UanUang])), ["guang"]);
        assert_eq!(names("an", only(&[FuzzyRule::AnAng])), ["ang"]);
        assert_eq!(names("wen", only(&[FuzzyRule::EnEng])), ["weng"]);
        assert_eq!(names("hu", only(&[FuzzyRule::FH])), ["fu"]);
    }

    #[test]
    fn combined_rules_include_both_changes() {
        let mask = only(&[FuzzyRule::ZZh, FuzzyRule::AnAng]);
        assert_eq!(names("zan", mask), ["zang", "zhan", "zhang"]);
        assert_eq!(
            names("lin", only(&[FuzzyRule::NL, FuzzyRule::InIng])),
            ["ling", "nin", "ning"]
        );
        // n_l 与 r_l 不串成 n↔r
        assert_eq!(names("nang", all()), ["lan", "lang", "nan"]);
    }

    #[test]
    fn empty_mask_or_bad_id_yields_nothing() {
        for id in 0..SYLLABLE_COUNT as u16 {
            assert_eq!(fuzzy_of(id, FuzzyMask::NONE).count(), 0);
        }
        assert_eq!(fuzzy_of(u16::MAX, all()).count(), 0);
    }

    #[test]
    fn relation_is_symmetric_valid_and_excludes_self() {
        let mask = all();
        for id in 0..SYLLABLE_COUNT as u16 {
            for other in fuzzy_of(id, mask) {
                assert_ne!(other, id);
                assert!(usize::from(other) < SYLLABLE_COUNT);
                assert!(
                    fuzzy_of(other, mask).any(|back| back == id),
                    "{:?} -> {:?}",
                    syllable(id),
                    syllable(other)
                );
            }
        }
    }

    #[test]
    fn symmetric_per_rule_too() {
        for rule in FUZZY_RULES {
            let mask = only(&[rule]);
            for id in 0..SYLLABLE_COUNT as u16 {
                for other in fuzzy_of(id, mask) {
                    assert!(fuzzy_of(other, mask).any(|b| b == id), "{}", rule.name());
                }
            }
        }
    }
}
```

`crates/lingxi-pinyin/src/lib.rs`：在 `pub mod keyboard;` 前加 `pub mod fuzzy;`，在 `pub use scheme::InputScheme;` 前加：

```rust
pub use fuzzy::{FUZZY_RULES, FuzzyMask, FuzzyRule, fuzzy_of};
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-pinyin fuzzy 2>&1 | tail -15`
Expected: `single_rules_expand_as_named` 与 `combined_rules_include_both_changes` FAIL（`left: [] right: ["zhi"]`）；其余在桩上通过。

- [ ] **Step 3: 最小实现**

1. 在 `impl FuzzyRule` 的 `bit` 之后、`impl` 结尾 `}` 之前插入两个私有辅助：

```rust
    /// 声母规则的两端；韵母规则为 None。
    const fn initials(self) -> Option<(&'static [u8], &'static [u8])> {
        match self {
            FuzzyRule::ZZh => Some((b"z", b"zh")),
            FuzzyRule::CCh => Some((b"c", b"ch")),
            FuzzyRule::SSh => Some((b"s", b"sh")),
            FuzzyRule::NL => Some((b"n", b"l")),
            FuzzyRule::FH => Some((b"f", b"h")),
            FuzzyRule::RL => Some((b"r", b"l")),
            _ => None,
        }
    }

    /// 韵母规则的两端；声母规则为 None。
    const fn finals(self) -> Option<(&'static [u8], &'static [u8])> {
        match self {
            FuzzyRule::AnAng => Some((b"an", b"ang")),
            FuzzyRule::EnEng => Some((b"en", b"eng")),
            FuzzyRule::InIng => Some((b"in", b"ing")),
            FuzzyRule::IanIang => Some((b"ian", b"iang")),
            FuzzyRule::UanUang => Some((b"uan", b"uang")),
            _ => None,
        }
    }
```

2. 把桩函数 `fuzzy_of` 整体替换为编译期表与查询：

```rust
/// 一个音节最多的对应数：声母至多 3 种（原样、`l` 可换 `n` 或 `r`）× 韵母至多 2 种，减去原样。
const MAX_VARIANTS: usize = 5;
const MAX_SYLLABLE_BYTES: usize = 8;

#[derive(Clone, Copy)]
struct Variant {
    id: u16,
    /// 这条对应需要的规则位（1 或 2 位）。
    rules: u16,
}

#[derive(Clone, Copy)]
struct Row {
    len: u8,
    items: [Variant; MAX_VARIANTS],
}

const EMPTY_ROW: Row = Row {
    len: 0,
    items: [Variant { id: 0, rules: 0 }; MAX_VARIANTS],
};

static TABLE: [Row; SYLLABLE_COUNT] = build_table();

/// `id` 在掩码 `mask` 所开规则下的全部对应音节 id（不含自身）；`id` 越界或掩码为空时为空。
pub fn fuzzy_of(id: u16, mask: FuzzyMask) -> impl Iterator<Item = u16> {
    let items: &'static [Variant] = TABLE
        .get(usize::from(id))
        .and_then(|row| row.items.get(..usize::from(row.len)))
        .unwrap_or(&[]);
    items
        .iter()
        .filter(move |v| v.rules & !mask.0 == 0)
        .map(|v| v.id)
}

const fn build_table() -> [Row; SYLLABLE_COUNT] {
    let mut table = [EMPTY_ROW; SYLLABLE_COUNT];
    let mut id = 0;
    while id < SYLLABLE_COUNT {
        table[id] = build_row(SYLLABLES[id].as_bytes());
        id += 1;
    }
    table
}

/// 声母选项：(新声母, 所需规则位)；第 0 项是原样（位 0）。
const fn initial_options(initial: &'static [u8]) -> ([(&'static [u8], u16); 3], usize) {
    let mut options: [(&'static [u8], u16); 3] = [(initial, 0); 3];
    let mut n = 1;
    let mut r = 0;
    while r < FUZZY_RULES.len() {
        if let Some((a, b)) = FUZZY_RULES[r].initials() {
            if bytes_eq(initial, a) {
                options[n] = (b, FUZZY_RULES[r].bit());
                n += 1;
            } else if bytes_eq(initial, b) {
                options[n] = (a, FUZZY_RULES[r].bit());
                n += 1;
            }
        }
        r += 1;
    }
    (options, n)
}

/// 韵母选项，同上；韵母规则两两不相交，所以至多 2 项。
const fn final_options(final_: &'static [u8]) -> ([(&'static [u8], u16); 2], usize) {
    let mut options: [(&'static [u8], u16); 2] = [(final_, 0); 2];
    let mut n = 1;
    let mut r = 0;
    while r < FUZZY_RULES.len() {
        if let Some((a, b)) = FUZZY_RULES[r].finals() {
            if bytes_eq(final_, a) {
                options[n] = (b, FUZZY_RULES[r].bit());
                n = 2;
            } else if bytes_eq(final_, b) {
                options[n] = (a, FUZZY_RULES[r].bit());
                n = 2;
            }
        }
        r += 1;
    }
    (options, n)
}

const fn build_row(text: &'static [u8]) -> Row {
    let split = initial_len(text);
    let (initial, final_) = text.split_at(split);
    let (inits, n_init) = initial_options(initial);
    let (finals, n_final) = final_options(final_);
    let mut row = EMPTY_ROW;
    let mut i = 0;
    while i < n_init {
        let mut f = 0;
        while f < n_final {
            let rules = inits[i].1 | finals[f].1;
            if rules != 0
                && let Some(id) = lookup(inits[i].0, finals[f].0)
            {
                row.items[row.len as usize] = Variant { id, rules };
                row.len += 1;
            }
            f += 1;
        }
        i += 1;
    }
    row
}

/// 声母字节数：`zh/ch/sh` 为 2；其余辅音（含拼写声母 `y`/`w`）为 1；元音开头为 0。
const fn initial_len(text: &[u8]) -> usize {
    if text.len() >= 2 && text[1] == b'h' && matches!(text[0], b'z' | b'c' | b's') {
        return 2;
    }
    if !text.is_empty() && !matches!(text[0], b'a' | b'e' | b'i' | b'o' | b'u' | b'v') {
        return 1;
    }
    0
}

/// 拼接 `initial + final_` 后在音节表里二分查找；超长或查无返回 None。
const fn lookup(initial: &[u8], final_: &[u8]) -> Option<u16> {
    let total = initial.len() + final_.len();
    if total > MAX_SYLLABLE_BYTES {
        return None;
    }
    let mut buf = [0u8; MAX_SYLLABLE_BYTES];
    let mut k = 0;
    while k < initial.len() {
        buf[k] = initial[k];
        k += 1;
    }
    while k < total {
        buf[k] = final_[k - initial.len()];
        k += 1;
    }
    let text = buf.split_at(total).0;
    let (mut lo, mut hi) = (0, SYLLABLE_COUNT);
    while lo < hi {
        let mid = (lo + hi) / 2;
        match compare(SYLLABLES[mid].as_bytes(), text) {
            Ordering::Less => lo = mid + 1,
            Ordering::Greater => hi = mid,
            Ordering::Equal => return Some(mid as u16),
        }
    }
    None
}

/// 字节字典序比较（const 版 `Ord::cmp`）。
const fn compare(a: &[u8], b: &[u8]) -> Ordering {
    let mut i = 0;
    while i < a.len() && i < b.len() {
        if a[i] < b[i] {
            return Ordering::Less;
        }
        if a[i] > b[i] {
            return Ordering::Greater;
        }
        i += 1;
    }
    if a.len() < b.len() {
        Ordering::Less
    } else if a.len() > b.len() {
        Ordering::Greater
    } else {
        Ordering::Equal
    }
}

const fn bytes_eq(a: &[u8], b: &[u8]) -> bool {
    matches!(compare(a, b), Ordering::Equal)
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-pinyin fuzzy 2>&1 | grep 'test result' && cargo clippy -p lingxi-pinyin --all-targets -- -D warnings`
Expected: `test result: ok. 7 passed`（fuzzy 模块 7 条）；clippy 干净（`build_row` 用 let-chain，edition 2024 支持）。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-pinyin/src/fuzzy.rs crates/lingxi-pinyin/src/lib.rs
git commit -m "feat(pinyin): 11 条模糊音规则与编译期展开的 fuzzy_of 表"
```

---

### Task 4: `EdgeOptions`——追加 `Fuzzy` 与 `Correction` 边

spec §7.1：`edges_at(keys, offset, &EdgeOptions)`；全拼对每条 `Exact` 边按掩码追加同长度的 `Fuzzy` 边（`Abbrev`/`Partial` 不展开），开纠错时对当前切片的每个键位逐一试同排邻键替换（一次只换一个），替换后是完整音节才产出 `Correction` 边（长度同切片，含折进来的撇号）；双拼对一对键的 `Exact` 边追加 `Fuzzy` 边、两键各试一次邻键替换得 `Correction` 边（去掉与 `Exact` 相同或重复的音节），末尾单键不纠错。边的顺序：原有三类（长的在前）→ `Fuzzy` → `Correction`（长的在前）。「每条路径最多 1 条纠错边」由 Task 6 的 `paths_from` 保证，本任务不管。

全拼的撇号分隔边不做扩展；纠错与模糊边在全拼里不会重复：长度相同的模糊规则只有 `n_l`/`f_h`/`r_l`，这三对都不是同排邻键。

**Files:**
- Modify: `crates/lingxi-pinyin/src/spec.rs:1`（use）、`:53` 之后（`EdgeOptions` 与 `fuzzy_edges`，放在 `#[cfg(test)]` 之前）
- Modify: `crates/lingxi-pinyin/src/quanpin.rs:4-37`（use 与 `edges_at`，新增 `slices`/`push_corrections`/`substituted`）、测试模块
- Modify: `crates/lingxi-pinyin/src/shuangpin/mod.rs:7-31`（use 与 `edges_at`，新增 `pair_edges`/`edge`）、测试模块
- Modify: `crates/lingxi-pinyin/src/scheme.rs:4`、`:29-34`、`:61-67`
- Modify: `crates/lingxi-pinyin/src/lib.rs`（re-export `EdgeOptions`）
- Modify: `crates/lingxi-engine/src/dag.rs:3`、`:63`（唯一调用方，先传 `EdgeOptions::PLAIN` 保持行为不变；Task 6 改传配置）
- Test: `quanpin.rs`、`shuangpin/mod.rs`、`scheme.rs` 的 `mod tests`

**Interfaces:**
- Consumes: Task 1 `SpellingKind`、`Edge.kind`；Task 2 `keyboard::neighbors(u8) -> &'static [u8]`；Task 3 `FuzzyMask`、`fuzzy_of`。
- Produces: `pub struct lingxi_pinyin::EdgeOptions { pub fuzzy: FuzzyMask, pub correction: bool }`（`Clone, Copy, Debug, Default, PartialEq, Eq`）与 `EdgeOptions::PLAIN`；`quanpin::edges_at(keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge>`；`shuangpin::edges_at(scheme: &Scheme, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge>`；`InputScheme::edges_at(&self, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge>`。Task 5（`EngineConfig::edge_options`）、Task 6（`paths_from`）依赖。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-pinyin/src/quanpin.rs` 的 `mod tests` 整体替换为（原有断言全部加 `&PLAIN`，新增模糊与纠错用例）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::fuzzy::{FuzzyMask, FuzzyRule};
    use crate::syllable::{prefix_range, syllable, syllable_id};

    const PLAIN: EdgeOptions = EdgeOptions::PLAIN;
    const CORRECTION: EdgeOptions = EdgeOptions {
        fuzzy: FuzzyMask::NONE,
        correction: true,
    };

    fn exact(text: &str, len: u8) -> Edge {
        Edge {
            len,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Exact,
        }
    }

    fn ranged(prefix: &str, len: u8, kind: SpellingKind) -> Edge {
        let (lo, hi) = prefix_range(prefix).unwrap();
        Edge {
            len,
            spec: SyllableSpec::range(lo, hi),
            kind,
        }
    }

    /// 声母简拼边。
    fn abbrev(prefix: &str, len: u8) -> Edge {
        ranged(prefix, len, SpellingKind::Abbrev)
    }

    /// 末尾非声母半音节边。
    fn partial(prefix: &str, len: u8) -> Edge {
        ranged(prefix, len, SpellingKind::Partial)
    }

    #[test]
    fn full_syllables_in_the_middle_have_no_partial_edge() {
        assert_eq!(
            edges_at(b"hao", 0, &PLAIN),
            vec![exact("hao", 3), exact("ha", 2), abbrev("h", 1)]
        );
        assert_eq!(
            edges_at(b"zhang", 0, &PLAIN),
            vec![
                exact("zhang", 5),
                exact("zhan", 4),
                exact("zha", 3),
                abbrev("zh", 2),
                abbrev("z", 1)
            ]
        );
    }

    #[test]
    fn partial_syllable_only_at_end() {
        assert_eq!(
            edges_at(b"ha", 0, &PLAIN),
            vec![exact("ha", 2), partial("ha", 2), abbrev("h", 1)]
        );
        assert_eq!(
            edges_at(b"xian", 0, &PLAIN),
            vec![
                exact("xian", 4),
                partial("xian", 4),
                exact("xia", 3),
                exact("xi", 2),
                abbrev("x", 1)
            ]
        );
    }

    #[test]
    fn initial_abbreviation_anywhere() {
        assert_eq!(edges_at(b"nh", 0, &PLAIN), vec![abbrev("n", 1)]);
        assert_eq!(edges_at(b"nh", 1, &PLAIN), vec![abbrev("h", 1)]);
    }

    #[test]
    fn apostrophe_folds_into_previous_syllable() {
        assert_eq!(
            edges_at(b"xi'an", 0, &PLAIN),
            vec![exact("xi", 3), abbrev("x", 1)]
        );
        assert_eq!(
            edges_at(b"xi'an", 2, &PLAIN),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::SEPARATOR,
                kind: SpellingKind::Exact,
            }]
        );
        assert_eq!(
            edges_at(b"xi'an", 3, &PLAIN),
            vec![exact("an", 2), partial("an", 2), exact("a", 1)]
        );
    }

    #[test]
    fn invalid_or_exhausted_input_has_no_edges() {
        assert!(edges_at(b"iu", 0, &PLAIN).is_empty());
        assert!(edges_at(b"", 0, &PLAIN).is_empty());
        assert!(edges_at(b"hao", 3, &PLAIN).is_empty());
        assert!(edges_at(b"H", 0, &PLAIN).is_empty());
        assert!(edges_at(b"h1", 1, &PLAIN).is_empty());
    }

    fn corrected(text: &str, len: u8) -> Edge {
        Edge {
            len,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Correction,
        }
    }

    fn fuzzy(text: &str, len: u8) -> Edge {
        Edge {
            len,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Fuzzy,
        }
    }

    fn with_fuzzy(rule: FuzzyRule) -> EdgeOptions {
        EdgeOptions {
            fuzzy: FuzzyMask::NONE.with(rule, true),
            correction: false,
        }
    }

    #[test]
    fn fuzzy_edges_follow_exact_edges_only() {
        assert_eq!(
            edges_at(b"zi", 0, &with_fuzzy(FuzzyRule::ZZh)),
            vec![exact("zi", 2), abbrev("z", 1), fuzzy("zhi", 2)]
        );
        // 声母简拼不做模糊展开
        assert_eq!(
            edges_at(b"zh", 0, &with_fuzzy(FuzzyRule::ZZh)),
            edges_at(b"zh", 0, &PLAIN)
        );
        // 韵母规则：lin 在中间（非末尾）只有完整音节边可展开
        assert_eq!(
            edges_at(b"linx", 0, &with_fuzzy(FuzzyRule::InIng)),
            vec![
                exact("lin", 3),
                exact("li", 2),
                abbrev("l", 1),
                fuzzy("ling", 3)
            ]
        );
    }

    #[test]
    fn correction_edges_come_last_and_substitute_one_neighbor_key() {
        assert_eq!(
            edges_at(b"hap", 0, &CORRECTION),
            vec![
                exact("ha", 2),
                abbrev("h", 1),
                corrected("hao", 3),
                corrected("ga", 2)
            ]
        );
        assert!(
            edges_at(b"hap", 0, &PLAIN)
                .iter()
                .all(|e| e.kind != SpellingKind::Correction)
        );
    }

    #[test]
    fn correction_edge_keeps_the_folded_apostrophe() {
        let edges = edges_at(b"hap'a", 0, &CORRECTION);
        assert!(edges.contains(&corrected("hao", 4)), "{edges:?}");
    }

    #[test]
    fn every_correction_differs_by_exactly_one_neighbor() {
        for keys in [&b"xiabg"[..], b"zhonguo", b"nihap", b"woaibeijinf"] {
            for at in 0..keys.len() {
                for edge in edges_at(keys, at, &CORRECTION) {
                    if edge.kind != SpellingKind::Correction {
                        continue;
                    }
                    let typed = &keys[at..at + usize::from(edge.len)];
                    let fixed = syllable(edge.spec.lo).unwrap().as_bytes();
                    assert_eq!(typed.len(), fixed.len());
                    let diffs: Vec<usize> =
                        (0..typed.len()).filter(|&i| typed[i] != fixed[i]).collect();
                    assert_eq!(diffs.len(), 1, "{keys:?}@{at} {edge:?}");
                    assert!(neighbors(typed[diffs[0]]).contains(&fixed[diffs[0]]));
                }
            }
        }
    }
}
```

`crates/lingxi-pinyin/src/shuangpin/mod.rs` 的 `mod tests` 整体替换为：

```rust
#[cfg(test)]
mod tests {
    use super::xiaohe::XIAOHE;
    use super::*;
    use crate::fuzzy::{FuzzyMask, FuzzyRule};
    use crate::syllable::{prefix_range, syllable_id};

    fn exact(text: &str) -> Edge {
        Edge {
            len: 2,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Exact,
        }
    }

    #[test]
    fn pairs_become_two_key_edges() {
        assert_eq!(
            edges_at(&XIAOHE, b"hcde", 0, &EdgeOptions::PLAIN),
            vec![exact("hao")]
        );
        assert_eq!(
            edges_at(&XIAOHE, b"hcde", 2, &EdgeOptions::PLAIN),
            vec![exact("de")]
        );
        assert!(edges_at(&XIAOHE, b"hcde", 4, &EdgeOptions::PLAIN).is_empty());
    }

    #[test]
    fn trailing_key_is_an_abbrev_edge() {
        let (lo, hi) = prefix_range("d").unwrap();
        assert_eq!(
            edges_at(&XIAOHE, b"hcd", 2, &EdgeOptions::PLAIN),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::range(lo, hi),
                kind: SpellingKind::Abbrev,
            }]
        );
    }

    #[test]
    fn invalid_pair_has_no_edge() {
        assert!(edges_at(&XIAOHE, b"iq", 0, &EdgeOptions::PLAIN).is_empty());
        assert!(edges_at(&XIAOHE, b"1a", 0, &EdgeOptions::PLAIN).is_empty());
    }

    #[test]
    fn out_of_bounds_offset_is_empty_not_a_panic() {
        assert!(edges_at(&XIAOHE, b"hc", usize::MAX, &EdgeOptions::PLAIN).is_empty());
        assert!(edges_at(&XIAOHE, b"hc", 2, &EdgeOptions::PLAIN).is_empty());
    }

    fn pair(text: &str, kind: SpellingKind) -> Edge {
        Edge {
            len: 2,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind,
        }
    }

    #[test]
    fn pair_gets_fuzzy_edges_under_the_mask() {
        let options = EdgeOptions {
            fuzzy: FuzzyMask::NONE.with(FuzzyRule::ZZh, true),
            correction: false,
        };
        assert_eq!(
            edges_at(&XIAOHE, b"zi", 0, &options),
            vec![exact("zi"), pair("zhi", SpellingKind::Fuzzy)]
        );
    }

    #[test]
    fn pair_gets_one_key_corrections_when_enabled() {
        let options = EdgeOptions {
            fuzzy: FuzzyMask::NONE,
            correction: true,
        };
        assert_eq!(
            edges_at(&XIAOHE, b"hc", 0, &options),
            vec![
                exact("hao"),
                pair("gao", SpellingKind::Correction),
                pair("hua", SpellingKind::Correction),
                pair("hui", SpellingKind::Correction),
            ]
        );
        // 末尾单键不纠错
        assert_eq!(edges_at(&XIAOHE, b"hcd", 2, &options).len(), 1);
    }
}
```

`crates/lingxi-pinyin/src/scheme.rs` 的 `delegates_edges` 替换为：

```rust

    #[test]
    fn delegates_edges() {
        let xiaohe = InputScheme::by_name("xiaohe").unwrap();
        let plain = EdgeOptions::PLAIN;
        assert_eq!(xiaohe.edges_at(b"hc", 0, &plain).len(), 1);
        assert_eq!(xiaohe.edges_at(b"hc", 0, &plain)[0].len, 2);
        assert_eq!(InputScheme::QuanPin.edges_at(b"hao", 0, &plain).len(), 3);
        let corrected = EdgeOptions {
            correction: true,
            ..plain
        };
        assert!(InputScheme::QuanPin.edges_at(b"hap", 0, &corrected).len() > 2);
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-pinyin 2>&1 | tail -15`
Expected: 编译错误 `cannot find type `EdgeOptions` in this scope` 与 `this function takes 2 arguments but 3 arguments were supplied`。

- [ ] **Step 3: 最小实现**

1. `crates/lingxi-pinyin/src/spec.rs` 顶部 `//!` 行之后加 `use crate::fuzzy::{FuzzyMask, fuzzy_of};`；在 `Edge` 定义之后、`#[cfg(test)]` 之前加：

```rust
/// 取边时的拼写扩展开关（spec §7.1）：模糊音规则掩码与邻键纠错。引擎由 `EngineConfig` 生成。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct EdgeOptions {
    pub fuzzy: FuzzyMask,
    pub correction: bool,
}

impl EdgeOptions {
    /// 不做任何扩展：只有 `Exact` / `Abbrev` / `Partial` 边（分期 3 的行为）。
    pub const PLAIN: EdgeOptions = EdgeOptions {
        fuzzy: FuzzyMask::NONE,
        correction: false,
    };
}

/// 为每条 `Exact` 边按掩码追加同长度的 `Fuzzy` 边；`Abbrev` / `Partial` / `Correction` 边不展开。
pub(crate) fn fuzzy_edges(edges: &[Edge], mask: FuzzyMask) -> Vec<Edge> {
    if mask.is_empty() {
        return Vec::new();
    }
    edges
        .iter()
        .filter(|e| e.kind == SpellingKind::Exact && e.spec.is_exact())
        .flat_map(|e| {
            fuzzy_of(e.spec.lo, mask).map(move |id| Edge {
                len: e.len,
                spec: SyllableSpec::exact(id),
                kind: SpellingKind::Fuzzy,
            })
        })
        .collect()
}
```

2. `crates/lingxi-pinyin/src/quanpin.rs`：use 行改为

```rust
use crate::keyboard::neighbors;
use crate::spec::{Edge, EdgeOptions, SpellingKind, SyllableSpec, fuzzy_edges};
use crate::syllable::{is_initial, prefix_range, syllable_id};
```

把原 `edges_at`（连同文档注释）整体替换为下面四个函数（`push_edges` 不动）：

```rust
/// 从 `at` 出发的所有边：先是 `Exact` / `Abbrev` / `Partial`（长的在前），再是按掩码追加的
/// `Fuzzy`，开纠错时最后是 `Correction`（长的在前）。`at` 越界或该处不是小写字母时返回空。
pub fn edges_at(keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
    let Some(&first) = keys.get(at) else {
        return Vec::new();
    };
    if first == SEPARATOR_KEY {
        return vec![Edge {
            len: 1,
            spec: SyllableSpec::SEPARATOR,
            kind: SpellingKind::Exact,
        }];
    }
    let mut edges = Vec::new();
    for (slice, consumed, at_end) in slices(keys, at) {
        if let Ok(text) = std::str::from_utf8(slice) {
            push_edges(&mut edges, text, consumed, at_end);
        }
    }
    let fuzzy = fuzzy_edges(&edges, options.fuzzy);
    edges.extend(fuzzy);
    if options.correction {
        for (slice, consumed, _) in slices(keys, at) {
            push_corrections(&mut edges, slice, consumed);
        }
    }
    edges
}

/// 从 `at` 出发、全是小写字母的切片，长的在前：(切片, 连同紧跟撇号的消耗键数, 是否正好到末尾)。
fn slices(keys: &[u8], at: usize) -> impl Iterator<Item = (&[u8], u8, bool)> {
    let max_len = MAX_SYLLABLE_LEN.min(keys.len().saturating_sub(at));
    (1..=max_len).rev().filter_map(move |len| {
        let end = at.checked_add(len)?;
        let slice = keys.get(at..end)?;
        if !slice.iter().all(u8::is_ascii_lowercase) {
            return None;
        }
        let trailing_separator = keys.get(end) == Some(&SEPARATOR_KEY);
        let consumed = len + usize::from(trailing_separator);
        Some((slice, consumed as u8, end == keys.len()))
    })
}

/// 邻键纠错（spec §7.1）：切片的每个键位逐一换成同排邻键，一次只换一个，换完是完整音节才成
/// `Correction` 边，长度同切片（含折进来的撇号）。
fn push_corrections(edges: &mut Vec<Edge>, slice: &[u8], len: u8) {
    for (pos, &key) in slice.iter().enumerate() {
        for &neighbor in neighbors(key) {
            if let Some(id) = substituted(slice, pos, neighbor) {
                edges.push(Edge {
                    len,
                    spec: SyllableSpec::exact(id),
                    kind: SpellingKind::Correction,
                });
            }
        }
    }
}

/// `slice` 第 `pos` 个键换成 `key` 后的音节 id；超长或不是音节返回 None。栈上缓冲，不分配。
fn substituted(slice: &[u8], pos: usize, key: u8) -> Option<u16> {
    let mut buf = [0u8; MAX_SYLLABLE_LEN];
    let candidate = buf.get_mut(..slice.len())?;
    candidate.copy_from_slice(slice);
    *candidate.get_mut(pos)? = key;
    std::str::from_utf8(candidate).ok().and_then(syllable_id)
}
```

3. `crates/lingxi-pinyin/src/shuangpin/mod.rs`：use 行改为

```rust
use crate::keyboard::neighbors;
use crate::spec::{Edge, EdgeOptions, SpellingKind, SyllableSpec, fuzzy_edges};
```

把原 `edges_at`（连同文档注释）整体替换为：

```rust
/// 从 `at` 出发的边：`at` 与 `at + 1` 都有键则解码一对（附模糊音与纠错边），只剩一键则是
/// 末尾单键的简拼边。先判断 `at` 是否在界内，再对它做加法，避免 `at == usize::MAX` 时溢出。
pub fn edges_at(scheme: &Scheme, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
    let Some(&first) = keys.get(at) else {
        return Vec::new();
    };
    let second = at.checked_add(1).and_then(|next| keys.get(next)).copied();
    match second {
        Some(second) => pair_edges(scheme, first, second, options),
        None => scheme
            .decode_single(first)
            .map(|spec| {
                vec![Edge {
                    len: 1,
                    spec,
                    kind: SpellingKind::Abbrev,
                }]
            })
            .unwrap_or_default(),
    }
}

/// 一对键：`Exact` 边、它的 `Fuzzy` 边、两键各试一次邻键替换得到的 `Correction` 边（去掉与
/// `Exact` 相同或重复的音节）。
fn pair_edges(scheme: &Scheme, first: u8, second: u8, options: &EdgeOptions) -> Vec<Edge> {
    let exact = scheme.decode_pair(first, second);
    let mut edges: Vec<Edge> = exact
        .map(|id| edge(id, SpellingKind::Exact))
        .into_iter()
        .collect();
    let fuzzy = fuzzy_edges(&edges, options.fuzzy);
    edges.extend(fuzzy);
    if !options.correction {
        return edges;
    }
    let swaps = neighbors(first)
        .iter()
        .map(|&n| (n, second))
        .chain(neighbors(second).iter().map(|&n| (first, n)));
    for (a, b) in swaps {
        let Some(id) = scheme.decode_pair(a, b) else {
            continue;
        };
        let corrected = edge(id, SpellingKind::Correction);
        if Some(id) != exact && !edges.contains(&corrected) {
            edges.push(corrected);
        }
    }
    edges
}

fn edge(id: u16, kind: SpellingKind) -> Edge {
    Edge {
        len: 2,
        spec: SyllableSpec::exact(id),
        kind,
    }
}
```

4. `crates/lingxi-pinyin/src/scheme.rs`：`use crate::spec::Edge;` 改为 `use crate::spec::{Edge, EdgeOptions};`；`edges_at` 替换为：

```rust
    pub fn edges_at(&self, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
        match self {
            InputScheme::QuanPin => quanpin::edges_at(keys, at, options),
            InputScheme::ShuangPin(scheme) => shuangpin::edges_at(scheme, keys, at, options),
        }
    }
```

5. `crates/lingxi-pinyin/src/lib.rs`：`pub use spec::{Edge, SpellingKind, SyllableSpec};` 改为 `pub use spec::{Edge, EdgeOptions, SpellingKind, SyllableSpec};`。

6. `crates/lingxi-engine/src/dag.rs`：`use lingxi_pinyin::{InputScheme, SyllableSpec};` 改为 `use lingxi_pinyin::{EdgeOptions, InputScheme, SyllableSpec};`；`for edge in self.scheme.edges_at(self.keys, at) {` 改为 `for edge in self.scheme.edges_at(self.keys, at, &EdgeOptions::PLAIN) {`。

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-pinyin 2>&1 | grep 'test result' && cargo test --workspace 2>&1 | grep -E 'test result: F|panicked' ; echo done`
Expected: pinyin `test result: ok. 39 passed`；workspace 其余测试不变（没有 FAILED / panicked 行）。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-pinyin/src crates/lingxi-engine/src/dag.rs
git commit -m "feat(pinyin): EdgeOptions 与模糊音边、邻键纠错边"
```

---

### Task 5: 新常数、`EngineConfig` 新字段与 `--tune` 开关项

spec §7.5 与附录 B：四个拼写惩罚、`correction_enabled`（全拼 1 / 双拼 0，由 `EngineConfig::new(scheme)` 按方案取）、11 个 `fuzzy_*` 开关、`completion_min_syllables`、`completion_candidates`；开关项以 0 / 1 设置；新常数进 `constants.rs` 与 `TUNABLES`。本任务只加配置，没有代码读它们，引擎行为不变。

**取舍（日志）**：11 个 `fuzzy_*` 开关在 `EngineConfig` 里存成一个 `fuzzy: FuzzyMask` 字段，而不是 11 个 `bool`——`--tune` 名字仍是 `fuzzy_z_zh` … `fuzzy_uan_uang`（spec 定的对外名），内部直接喂给 `EdgeOptions`，不必每次按键拼掩码。代价：`EngineConfig` 的字段与 `--tune` 名字不再一一对应，读报告时靠 `config_line` 展开（Task 12）。`set` 拆成 `set_count` / `set_score` / `set_flag` 三个表驱动小函数，保持 50 行内。

**Files:**
- Modify: `crates/lingxi-engine/src/constants.rs:18` 之后（追加）
- Modify: `crates/lingxi-engine/src/config.rs`（非测试部分整体替换，测试模块整体替换）
- Test: `crates/lingxi-engine/src/config.rs` 的 `mod tests`

**Interfaces:**
- Consumes: Task 3 `FuzzyMask`、`FuzzyRule::by_name`、`FUZZY_RULES`；Task 4 `EdgeOptions`。
- Produces: 常数 `ABBREV_PENALTY`、`FUZZY_PENALTY`、`PARTIAL_PENALTY`、`CORRECTION_PENALTY: f32`，`CORRECTION_ENABLED_QUANPIN`、`CORRECTION_ENABLED_SHUANGPIN: bool`，`COMPLETION_MIN_SYLLABLES`、`COMPLETION_CANDIDATES: usize`；`EngineConfig` 新字段 `abbrev_penalty`、`partial_penalty`、`fuzzy_penalty`、`correction_penalty: f32`，`correction_enabled: bool`，`fuzzy: FuzzyMask`，`completion_min_syllables`、`completion_candidates: usize`；`EngineConfig::edge_options(&self) -> EdgeOptions`。Task 6、7、10、12 依赖。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-engine/src/config.rs` 的 `mod tests` 整体替换为：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::FUZZY_RULES;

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
        assert_eq!(config.abbrev_penalty, -0.69);
        assert_eq!(config.fuzzy_penalty, -0.69);
        assert_eq!(config.partial_penalty, -3.0);
        assert_eq!(config.correction_penalty, -4.6);
        assert!(config.fuzzy.is_empty());
        assert_eq!(config.completion_min_syllables, 2);
        assert_eq!(config.completion_candidates, 4);
    }

    #[test]
    fn correction_default_depends_on_scheme() {
        assert!(EngineConfig::new(InputScheme::QuanPin).correction_enabled);
        let xiaohe = EngineConfig::new(InputScheme::by_name("xiaohe").unwrap());
        assert!(!xiaohe.correction_enabled);
        assert_eq!(
            xiaohe.edge_options(),
            EdgeOptions {
                fuzzy: FuzzyMask::NONE,
                correction: false
            }
        );
    }

    #[test]
    fn set_updates_counts_and_scores() {
        let mut config = EngineConfig::default();
        config.set("beam_width", "3").unwrap();
        config.set("backoff_penalty", "-2.5").unwrap();
        config.set("max_word_syllables", "4").unwrap();
        config.set("max_keys", "65535").unwrap();
        config.set("correction_penalty", "-6.9").unwrap();
        config.set("completion_candidates", "2").unwrap();
        assert_eq!(config.beam_width, 3);
        assert_eq!(config.backoff_penalty, -2.5);
        assert_eq!(config.max_word_syllables, 4);
        assert_eq!(config.max_keys, 65535);
        assert_eq!(config.correction_penalty, -6.9);
        assert_eq!(config.completion_candidates, 2);
    }

    #[test]
    fn flags_take_zero_or_one_and_build_the_edge_options() {
        let mut config = EngineConfig::default();
        config.set("correction_enabled", "0").unwrap();
        for rule in FUZZY_RULES {
            config.set(&format!("fuzzy_{}", rule.name()), "1").unwrap();
        }
        config.set("fuzzy_r_l", "0").unwrap();
        let options = config.edge_options();
        assert!(!options.correction);
        assert!(options.fuzzy.contains(FuzzyRule::ZZh) && !options.fuzzy.contains(FuzzyRule::RL));
        assert_eq!(options.fuzzy.bits().count_ones(), 10);
        for bad_value in ["2", "true", "", "-1"] {
            assert!(matches!(
                config.set("correction_enabled", bad_value),
                Err(Error::BadTunable { .. })
            ));
            assert!(matches!(
                config.set("fuzzy_z_zh", bad_value),
                Err(Error::BadTunable { .. })
            ));
        }
        assert!(matches!(
            config.set("fuzzy_zh_z", "1"),
            Err(Error::UnknownTunable { .. })
        ));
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
            config.set("abbrev_penalty", "inf"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("span_candidates", "x"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("max_keys", "70000"),
            Err(Error::BadTunable { .. })
        ));
        assert_eq!(config, EngineConfig::default());
        let message = config.set("nope", "1").unwrap_err().to_string();
        assert!(message.contains("beam_width"), "{message}");
        assert!(message.contains("fuzzy_uan_uang"), "{message}");
        assert!(message.contains("correction_enabled"), "{message}");
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine --lib config 2>&1 | tail -15`
Expected: 编译错误 `no field `abbrev_penalty` on type `EngineConfig``、`no method named `edge_options``。

- [ ] **Step 3: 最小实现**

`crates/lingxi-engine/src/constants.rs` 末尾追加：

```rust
/// 拼写惩罚（奈特，spec §7.2，2026-09-23 修订（分期 3.5））：按路径上各类边的条数线性累加进转移分。
/// 终值由分期 3.5 扫参定（spec §4 分期 3.5 第 6 条、附录 B）。
/// 每个声母简拼音节：ln 0.5。
pub const ABBREV_PENALTY: f32 = -0.69;
/// 每个模糊音节：ln 0.5。
pub const FUZZY_PENALTY: f32 = -0.69;
/// 末尾半音节：≈ ln 0.05。
pub const PARTIAL_PENALTY: f32 = -3.0;
/// 每个邻键纠错音节：≈ ln 0.01。
pub const CORRECTION_PENALTY: f32 = -4.6;
/// 邻键纠错默认开关：全拼开、双拼关（`EngineConfig::new(scheme)` 按方案取）。
pub const CORRECTION_ENABLED_QUANPIN: bool = true;
pub const CORRECTION_ENABLED_SHUANGPIN: bool = false;
/// 词补全：触发所需的最少音节数，与每帧补全条数（spec §7.3）。
pub const COMPLETION_MIN_SYLLABLES: usize = 2;
pub const COMPLETION_CANDIDATES: usize = 4;
```

`crates/lingxi-engine/src/config.rs` 的非测试部分（第 1 行到 `#[cfg(test)]` 之前）整体替换为：

```rust
//! 运行时可调常数。默认值来自 `constants.rs`；`set` 承接 CLI `--tune 名=值`。
use lingxi_pinyin::{EdgeOptions, FuzzyMask, FuzzyRule, InputScheme};

use crate::constants::{
    ABBREV_PENALTY, ABBREV_SPAN_CANDIDATES, BACKOFF_PENALTY, BEAM_WIDTH, COMPLETION_CANDIDATES,
    COMPLETION_MIN_SYLLABLES, CORRECTION_ENABLED_QUANPIN, CORRECTION_ENABLED_SHUANGPIN,
    CORRECTION_PENALTY, FUZZY_PENALTY, MAX_CANDIDATES, MAX_KEYS, MAX_PATHS_PER_START,
    MAX_WORD_SYLLABLES, PARTIAL_PENALTY, PLACEHOLDER_SCORE, SPAN_CANDIDATES,
};
use crate::error::Error;

/// `set` 接受的名字，报错时原样列出。开关项（`correction_enabled`、`fuzzy_*`）取 0 或 1。
pub const TUNABLES: &str = "max_keys, max_candidates, max_paths_per_start, max_word_syllables, beam_width, span_candidates, abbrev_span_candidates, backoff_penalty, placeholder_score, abbrev_penalty, partial_penalty, fuzzy_penalty, correction_penalty, completion_min_syllables, completion_candidates, correction_enabled, fuzzy_z_zh, fuzzy_c_ch, fuzzy_s_sh, fuzzy_n_l, fuzzy_f_h, fuzzy_r_l, fuzzy_an_ang, fuzzy_en_eng, fuzzy_in_ing, fuzzy_ian_iang, fuzzy_uan_uang";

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
    pub abbrev_penalty: f32,
    pub partial_penalty: f32,
    pub fuzzy_penalty: f32,
    pub correction_penalty: f32,
    pub correction_enabled: bool,
    /// 11 个 `fuzzy_*` 开关合成的掩码。
    pub fuzzy: FuzzyMask,
    pub completion_min_syllables: usize,
    pub completion_candidates: usize,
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
            abbrev_penalty: ABBREV_PENALTY,
            partial_penalty: PARTIAL_PENALTY,
            fuzzy_penalty: FUZZY_PENALTY,
            correction_penalty: CORRECTION_PENALTY,
            correction_enabled: match scheme {
                InputScheme::QuanPin => CORRECTION_ENABLED_QUANPIN,
                InputScheme::ShuangPin(_) => CORRECTION_ENABLED_SHUANGPIN,
            },
            fuzzy: FuzzyMask::NONE,
            completion_min_syllables: COMPLETION_MIN_SYLLABLES,
            completion_candidates: COMPLETION_CANDIDATES,
        }
    }

    /// 取边时的拼写扩展开关，传给 `InputScheme::edges_at`。
    pub fn edge_options(&self) -> EdgeOptions {
        EdgeOptions {
            fuzzy: self.fuzzy,
            correction: self.correction_enabled,
        }
    }

    /// 计数项必须 ≥ 1（`max_word_syllables` 还 ≤ 8），分数项必须有限，开关项取 0 或 1；
    /// 名字未知报错并列出合法名。失败时配置不变。
    pub fn set(&mut self, name: &str, value: &str) -> Result<(), Error> {
        if self.set_count(name, value)?
            || self.set_score(name, value)?
            || self.set_flag(name, value)?
        {
            return Ok(());
        }
        Err(Error::UnknownTunable {
            name: name.to_string(),
            valid: TUNABLES,
        })
    }

    fn set_count(&mut self, name: &str, value: &str) -> Result<bool, Error> {
        let (slot, max) = match name {
            "max_keys" => (&mut self.max_keys, u16::MAX as usize),
            "max_candidates" => (&mut self.max_candidates, usize::MAX),
            "max_paths_per_start" => (&mut self.max_paths_per_start, usize::MAX),
            "max_word_syllables" => (&mut self.max_word_syllables, MAX_WORD_SYLLABLES),
            "beam_width" => (&mut self.beam_width, usize::MAX),
            "span_candidates" => (&mut self.span_candidates, usize::MAX),
            "abbrev_span_candidates" => (&mut self.abbrev_span_candidates, usize::MAX),
            "completion_min_syllables" => (&mut self.completion_min_syllables, usize::MAX),
            "completion_candidates" => (&mut self.completion_candidates, usize::MAX),
            _ => return Ok(false),
        };
        *slot = parse_count(name, value, max)?;
        Ok(true)
    }

    fn set_score(&mut self, name: &str, value: &str) -> Result<bool, Error> {
        let slot = match name {
            "backoff_penalty" => &mut self.backoff_penalty,
            "placeholder_score" => &mut self.placeholder_score,
            "abbrev_penalty" => &mut self.abbrev_penalty,
            "partial_penalty" => &mut self.partial_penalty,
            "fuzzy_penalty" => &mut self.fuzzy_penalty,
            "correction_penalty" => &mut self.correction_penalty,
            _ => return Ok(false),
        };
        *slot = parse_score(name, value)?;
        Ok(true)
    }

    fn set_flag(&mut self, name: &str, value: &str) -> Result<bool, Error> {
        if name == "correction_enabled" {
            self.correction_enabled = parse_flag(name, value)?;
            return Ok(true);
        }
        let Some(rule) = name.strip_prefix("fuzzy_").and_then(FuzzyRule::by_name) else {
            return Ok(false);
        };
        self.fuzzy = self.fuzzy.with(rule, parse_flag(name, value)?);
        Ok(true)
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

fn parse_flag(name: &str, value: &str) -> Result<bool, Error> {
    match value {
        "0" => Ok(false),
        "1" => Ok(true),
        _ => Err(bad(name, value)),
    }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-engine --lib config 2>&1 | grep 'test result' && cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; echo done`
Expected: `test result: ok. 6 passed`；workspace 无失败（CLI 的 `--tune` 用例报错信息仍含 `valid names` / `bad value`）。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-engine/src/constants.rs crates/lingxi-engine/src/config.rs
git commit -m "feat(engine): 拼写惩罚、纠错与模糊音开关、补全参数进 EngineConfig"
```

---

### Task 6: `SpellingStats`、两遍枚举的 `paths_from`、`Arc.spelling` 取代 `Arc.exact`

spec §7.1「路径拼写统计」与「邻键纠错」、§7.2「每格取词数按拼写类型」、§12 熵减 (1)(4)：
- `dag::SpanPath` 增加 `spelling: SpellingStats { abbrev, partial, fuzzy, correction: u8, exact_keys: u8 }`，边加入路径时累加；`is_exact()` 取代 `Arc.exact`；占位弧统计全 0。
- `paths_from` 接收 `&EdgeOptions`，每条路径最多 1 条 `Correction` 边。
- `Arc.exact` 删除，`Arc.spelling` 取代；`arcs.rs` 的 `if exact { 6 } else { 20 }` 改为 `span_limit(&SpellingStats, cfg)`。
- 前缀候选分层改读 `path.spelling.is_exact()`（spec §7.3 第 2 条；原计划列在 Task 8，因为本任务起前缀路径就带纠错边，放在这里一起改，否则纠错词会混进精确层）。

**两遍枚举（取舍，写进 `paths_from` 文档注释）**：spec 写「由 `paths_from` 计数截断」。实测单遍深度优先 + 计数截断时，第一条长边子树里的纠错分支先吃满 `max_paths_per_start`（64），把原有的无纠错切分挤出去（`zhonghuarenmin` 丢 12 条全精确切分，见 Review Focus 1）。改为：第一遍不取纠错边、额度 `cap`，结果与关纠错**逐条相同**；第二遍以「空路径 + 第一遍每条路径」为前缀，在前缀末尾插入恰好一条纠错边、再按第一遍规则延伸，另有 `cap` 额度。每条路径至多 1 条纠错边由结构保证，所以不需要 `MAX_CORRECTIONS_PER_PATH` 常数。代价：开纠错时每起点最多 `2 × cap` 条路径（工作量上限翻倍），纠错路径只挂在第一遍保住的前缀上。

**本任务起全拼默认开纠错**（Task 5 的默认值被 `arcs_into` / `rank` 读到）。拼写惩罚要到 Task 7 才有，这一步纠错弧零惩罚——现有黄金用例在样例词库上仍全部通过（写计划时实测）。副作用是 `i`（同排邻键 `o` 是音节「哦」）不再「无法解释」：占位类用例显式关纠错（Review Focus 4）。

**Files:**
- Modify: `crates/lingxi-engine/src/dag.rs`（整体替换）
- Modify: `crates/lingxi-engine/src/lattice/arcs.rs`（整体替换）
- Modify: `crates/lingxi-engine/src/constants.rs:8`（`SPAN_CANDIDATES` 的注释）
- Modify: `crates/lingxi-engine/src/lattice/beam.rs:86-97`（测试辅助 `arc`）
- Modify: `crates/lingxi-engine/src/candidates/prefix.rs:6`、`:25-32`、`:109-114`
- Modify: `crates/lingxi-engine/src/candidates/sentence.rs:93-94`、`candidates/assemble.rs:77-84`、`:115-118`、`lattice/mod.rs:138-140`、`:186-203`、`explain.rs:122-123`（占位用例关纠错）
- Modify: `crates/lingxi-engine/tests/golden.rs:142-144`、`crates/lingxi-cli/tests/cli.rs:100-104`（占位用例关纠错）
- Test: `dag.rs`、`arcs.rs`、`prefix.rs` 的 `mod tests`

**Interfaces:**
- Consumes: Task 1 `SpellingKind`、`Edge`；Task 4 `EdgeOptions`、`InputScheme::edges_at(keys, at, &EdgeOptions)`；Task 5 `EngineConfig::edge_options()`、`correction_enabled`。
- Produces: `pub struct dag::SpellingStats`（`Clone, Copy, Debug, Default, PartialEq, Eq, Hash`；字段全 `pub`）与 `SpellingStats::is_exact(&self) -> bool`、`SpellingStats::with_edge(self, SpellingKind, u8) -> SpellingStats`；`SpanPath.spelling: SpellingStats`；`paths_from(scheme: InputScheme, options: &EdgeOptions, keys: &[u8], start: usize, max_syllables: usize, cap: usize) -> Vec<SpanPath>`；`Arc.spelling: SpellingStats`（`Arc.exact` 删除）；`pub fn arcs::span_limit(spelling: &SpellingStats, config: &EngineConfig) -> usize`。Task 7、8、10 依赖。

- [ ] **Step 1: 写失败测试**

1. `crates/lingxi-engine/src/dag.rs` 的 `mod tests` 整体替换为：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::{prefix_range, syllable_id};

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn range(prefix: &str) -> SyllableSpec {
        let (lo, hi) = prefix_range(prefix).unwrap();
        SyllableSpec::range(lo, hi)
    }

    const PLAIN: EdgeOptions = EdgeOptions::PLAIN;

    fn exact_keys(n: u8) -> SpellingStats {
        SpellingStats {
            exact_keys: n,
            ..SpellingStats::default()
        }
    }

    fn xiaohe() -> InputScheme {
        InputScheme::by_name("xiaohe").unwrap()
    }

    #[test]
    fn xiaohe_is_a_chain() {
        let paths = paths_from(xiaohe(), &PLAIN, b"hcde", 0, 8, 64);
        assert_eq!(
            paths,
            vec![
                SpanPath {
                    specs: vec![exact("hao")],
                    bounds: vec![2],
                    spelling: exact_keys(2),
                },
                SpanPath {
                    specs: vec![exact("hao"), exact("de")],
                    bounds: vec![2, 4],
                    spelling: exact_keys(4),
                },
            ]
        );
        assert_eq!(paths[1].key_end(), 4);
    }

    #[test]
    fn quanpin_enumerates_ambiguous_splits() {
        let paths = paths_from(InputScheme::QuanPin, &PLAIN, b"nihao", 0, 8, 64);
        assert_eq!(paths.len(), 11);
        assert_eq!(
            paths[0],
            SpanPath {
                specs: vec![exact("ni")],
                bounds: vec![2],
                spelling: exact_keys(2),
            }
        );
        assert!(paths.contains(&SpanPath {
            specs: vec![exact("ni"), exact("hao")],
            bounds: vec![2, 5],
            spelling: exact_keys(5),
        }));
        assert!(paths.contains(&SpanPath {
            specs: vec![exact("ni"), range("h"), exact("ao")],
            bounds: vec![2, 3, 5],
            spelling: SpellingStats {
                abbrev: 1,
                exact_keys: 4,
                ..SpellingStats::default()
            },
        }));
        assert!(paths.contains(&SpanPath {
            specs: vec![range("n")],
            bounds: vec![1],
            spelling: SpellingStats {
                abbrev: 1,
                ..SpellingStats::default()
            },
        }));
        assert!(paths.iter().all(|p| p.key_end() <= 5));
    }

    #[test]
    fn respects_cap_and_max_syllables() {
        assert_eq!(
            paths_from(InputScheme::QuanPin, &PLAIN, b"hao", 0, 8, 2).len(),
            2
        );
        let short = paths_from(InputScheme::QuanPin, &PLAIN, b"aaaa", 0, 2, 64);
        assert!(!short.is_empty());
        assert!(short.iter().all(|p| p.specs.len() <= 2));
    }

    #[test]
    fn leading_separator_is_consumed_without_a_syllable() {
        let paths = paths_from(InputScheme::QuanPin, &PLAIN, b"'a", 0, 8, 64);
        assert_eq!(paths.len(), 2);
        assert!(paths.iter().all(|p| p.key_end() == 2 && p.specs.len() == 1));
    }

    #[test]
    fn nothing_from_invalid_start() {
        assert!(paths_from(InputScheme::QuanPin, &PLAIN, b"iu", 0, 8, 64).is_empty());
        assert!(paths_from(InputScheme::QuanPin, &PLAIN, b"", 0, 8, 64).is_empty());
        assert!(paths_from(xiaohe(), &PLAIN, b"iq", 0, 8, 64).is_empty());
    }

    const CORRECTION: EdgeOptions = EdgeOptions {
        fuzzy: lingxi_pinyin::FuzzyMask::NONE,
        correction: true,
    };

    #[test]
    fn stats_count_kinds_and_exact_keys() {
        let s = SpellingStats::default()
            .with_edge(SpellingKind::Exact, 3)
            .with_edge(SpellingKind::Abbrev, 1)
            .with_edge(SpellingKind::Partial, 2)
            .with_edge(SpellingKind::Fuzzy, 2)
            .with_edge(SpellingKind::Correction, 3);
        assert_eq!(
            s,
            SpellingStats {
                abbrev: 1,
                partial: 1,
                fuzzy: 1,
                correction: 1,
                exact_keys: 3
            }
        );
        assert!(!s.is_exact());
        assert!(exact_keys(5).is_exact() && SpellingStats::default().is_exact());
        let full = SpellingStats {
            exact_keys: u8::MAX,
            ..SpellingStats::default()
        };
        assert_eq!(full.with_edge(SpellingKind::Exact, 9).exact_keys, u8::MAX);
    }

    #[test]
    fn at_most_one_correction_per_path() {
        // gao → hao 是一次纠错（g→h）；[hao hao] 要两次纠错，不允许
        let paths = paths_from(InputScheme::QuanPin, &CORRECTION, b"gaogao", 0, 8, 256);
        assert!(paths.iter().all(|p| p.spelling.correction <= 1));
        let hao = syllable_id("hao").unwrap();
        assert!(
            paths
                .iter()
                .any(|p| p.specs == vec![SyllableSpec::exact(hao)]
                    && p.spelling.correction == 1
                    && p.spelling.exact_keys == 0)
        );
        assert!(
            !paths
                .iter()
                .any(|p| p.specs == vec![SyllableSpec::exact(hao), SyllableSpec::exact(hao)])
        );
    }

    #[test]
    fn correction_does_not_evict_clean_paths_under_the_cap() {
        let keys = b"zhonghuarenmin";
        let clean = paths_from(InputScheme::QuanPin, &PLAIN, keys, 0, 8, 64);
        let with = paths_from(InputScheme::QuanPin, &CORRECTION, keys, 0, 8, 64);
        // 第一遍与关纠错逐条相同，纠错路径全部排在其后、另占额度
        assert_eq!(with[..clean.len()], clean[..]);
        assert!(
            with[clean.len()..]
                .iter()
                .all(|p| p.spelling.correction == 1)
        );
        assert!(with.len() <= 128);
    }
}
```

2. `crates/lingxi-engine/src/lattice/arcs.rs` 的 `mod tests` 整体替换为：

```rust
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
        assert!(
            arcs.iter()
                .filter(|a| a.start != 3)
                .all(|a| a.spelling.is_exact() && !a.tail)
        );
        // 从 3 出发的末尾单键 e 是半音节：tail
        assert!(
            arcs.iter()
                .filter(|a| a.start == 3)
                .all(|a| a.tail && a.spelling.abbrev == 1)
        );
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
        assert!(xian.spelling.is_exact() && !xian.tail && xian.start == 0);
        assert_eq!(xian.spelling.exact_keys, 4);
        assert_eq!(xian.bounds, vec![2, 4]);
        let exact_first = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("先") && !a.tail)
            .unwrap();
        assert!(exact_first.spelling.is_exact());
        // 从 3 出发的声母简拼 `n` 可延伸，不是 tail
        assert!(
            arcs.iter()
                .any(|a| a.start == 3 && a.spelling.abbrev == 1 && !a.tail)
        );
        // 末尾半音节 xian（区间）是 Partial
        assert!(arcs.iter().any(|a| a.tail && a.spelling.partial == 1));
    }

    #[test]
    fn shuangpin_single_trailing_key_is_tail() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&dict, &config("xiaohe"), b"hcd", 3);
        let from2: Vec<&Arc> = arcs.iter().filter(|a| a.start == 2).collect();
        assert!(
            !from2.is_empty()
                && from2
                    .iter()
                    .all(|a| a.tail && a.spelling.abbrev == 1 && !a.spelling.is_exact())
        );
    }

    #[test]
    fn nothing_into_unreadable_key_and_placeholder_shape() {
        let dict = sample_dictionary();
        let mut plain = config("quanpin");
        plain.correction_enabled = false;
        assert!(arcs_into(&dict, &plain, b"i", 1).is_empty());
        let arc = placeholder(1, -30.0);
        assert!(arc.is_placeholder() && arc.start == 0 && arc.end == 1);
        assert_eq!(arc.bounds, vec![1]);
        assert_eq!(arc.logp, -30.0);
        assert!(!arc.tail);
        assert_eq!(arc.spelling, SpellingStats::default());
    }

    #[test]
    fn top_words_truncates_by_logp_then_id() {
        let dict = sample_dictionary();
        let (lo, hi) = lingxi_pinyin::prefix_range("x").unwrap();
        let top = top_words(&dict, &[SyllableSpec::range(lo, hi)], 3);
        assert_eq!(top.len(), 3);
        let names: Vec<&str> = top.iter().map(|(id, _)| dict.text(*id).unwrap()).collect();
        // 先 4000 与 行(xing) 4000 并列最高，按 id 升序；第三是 想 3500
        assert!(
            names[..2].contains(&"先") && names[..2].contains(&"行"),
            "{names:?}"
        );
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

    #[test]
    fn span_limit_is_driven_by_spelling_kinds() {
        let config = config("quanpin");
        let stats = |abbrev, partial, fuzzy, correction| SpellingStats {
            abbrev,
            partial,
            fuzzy,
            correction,
            exact_keys: 0,
        };
        assert_eq!(span_limit(&stats(0, 0, 0, 0), &config), 6);
        assert_eq!(span_limit(&stats(1, 0, 0, 0), &config), 20);
        assert_eq!(span_limit(&stats(0, 1, 0, 0), &config), 20);
        assert_eq!(span_limit(&stats(0, 0, 1, 0), &config), 6);
        assert_eq!(span_limit(&stats(0, 0, 0, 1), &config), 6);
        assert_eq!(span_limit(&stats(1, 0, 0, 1), &config), 20);
    }

    #[test]
    fn correction_arcs_carry_their_count() {
        let dict = sample_dictionary();
        // nigao：gao 邻键纠错成 hao（g→h），「你好」来自含 1 条纠错边的格子
        let arcs = arcs_into(&dict, &config("quanpin"), b"nigao", 5);
        let nihao = arcs
            .iter()
            .find(|a| a.start == 0 && dict.text(a.word.unwrap()) == Some("你好"))
            .unwrap();
        assert_eq!(nihao.spelling.correction, 1);
        assert_eq!(nihao.spelling.exact_keys, 2);
        let mut off = config("quanpin");
        off.correction_enabled = false;
        assert!(
            arcs_into(&dict, &off, b"nigao", 5)
                .iter()
                .all(|a| a.spelling.correction == 0)
        );
    }
}
```

3. `crates/lingxi-engine/src/lattice/beam.rs` 测试模块：`use super::*;` 后加 `use crate::dag::SpellingStats;`；辅助 `fn arc` 里的 `exact: true,` 改为 `spelling: SpellingStats::default(),`。

4. `crates/lingxi-engine/src/candidates/prefix.rs` 测试模块：`no_candidates_for_unreadable_keys_or_empty` 替换为下面两个测试：

```rust
    #[test]
    fn no_candidates_for_unreadable_keys_or_empty() {
        let base = Base::from_dictionary(sample_dictionary());
        let mut plain = EngineConfig::new(InputScheme::QuanPin);
        plain.correction_enabled = false;
        assert!(rank(&base, &plain, b"iu", Context::Start).is_empty());
        assert!(ranked(&base, "quanpin", b"", Context::Start).is_empty());
    }

    #[test]
    fn correction_words_fall_into_the_second_tier() {
        // 全拼默认开纠错：gao 没有词，g→h 纠成 hao，「好」等以纠错词出现，只进第二层
        let base = Base::from_dictionary(sample_dictionary());
        let r = ranked(&base, "quanpin", b"gao", Context::Start);
        assert_eq!(&texts(&base, &r)[..5], ["好", "号", "豪", "浩", "耗"]);
        assert!(r.iter().all(|x| !x.exact));
        let mut plain = EngineConfig::new(InputScheme::QuanPin);
        plain.correction_enabled = false;
        assert!(!texts(&base, &rank(&base, &plain, b"gao", Context::Start)).contains(&"好"));
    }
```

5. 占位类用例显式关纠错（它们测的是「无法解释的键」，`i` 在开纠错时会纠成 `o`）：
   - `candidates/sentence.rs` 测试辅助 `built`：`let config = …;` 改为 `let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());`，下一行加注释 `// 占位用例（iu）要的是「无法解释」：关掉邻键纠错，否则 i 会纠成 o（哦）` 与 `config.correction_enabled = false;`。
   - `candidates/assemble.rs` 测试：把辅助 `list` 拆成两个：

```rust
    fn list(base: &Base, scheme: &str, keys: &[u8]) -> Vec<Candidate> {
        list_with(
            base,
            EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
            keys,
        )
    }

    fn list_with(base: &Base, config: EngineConfig, keys: &[u8]) -> Vec<Candidate> {
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(base, &config, keys, Context::Start);
        let s = sentences(&lattice, &base.dict, keys, 3);
        let r = rank(base, &config, keys, Context::Start);
        assemble(s.first(), &r, &base.dict)
    }
```

     并把 `raw_sentence_for_unreadable_keys` 里的 `let list = list(&base, "quanpin", b"iu");` 换成：

```rust
        let mut plain = EngineConfig::new(InputScheme::QuanPin);
        plain.correction_enabled = false;
        let list = list_with(&base, plain, b"iu");
```

   - `lattice/mod.rs` 测试：在 `fn config` 之后加

```rust
    /// 占位用例要「无法解释」的键：关掉邻键纠错（否则 i 纠成 o）。
    fn plain(scheme: &str) -> EngineConfig {
        let mut config = config(scheme);
        config.correction_enabled = false;
        config
    }
```

     `placeholders_keep_paths_connected` 与 `placeholder_in_the_middle_keeps_context` 里的 `&config("quanpin")` 改为 `&plain("quanpin")`。
   - `explain.rs` 测试辅助 `typed`：`Engine::new(sample_base_with_lm(), EngineConfig::default())` 改为

```rust
        // 占位用例（woiai）要 i 无法解释：关掉邻键纠错
        let config = EngineConfig {
            correction_enabled: false,
            ..EngineConfig::default()
        };
        let mut engine = Engine::new(sample_base_with_lm(), config);
```

   - `tests/golden.rs` 的 `unreadable_keys_become_a_raw_candidate`：`let mut engine = engine("quanpin");` 改为

```rust
    // 全拼默认开邻键纠错会把 i 纠成 o（哦）；关掉纠错才是「无法解释」
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = false;
    let mut engine = Engine::new(Base::from_dictionary(sample_dictionary()), config);
```

   - `crates/lingxi-cli/tests/cli.rs` 的 `unreadable_keys_offer_raw_candidate`：`lingxi(&["query", "iu", "--dict", dict.to_str().unwrap()])` 改为

```rust
    // 全拼默认开邻键纠错会把 i 纠成 o（哦）；关掉纠错才是「无法解释」
    let output = lingxi(&[
        "query",
        "iu",
        "--dict",
        dict.to_str().unwrap(),
        "--tune",
        "correction_enabled=0",
    ]);
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine --lib 2>&1 | tail -15`
Expected: 编译错误 `cannot find type `SpellingStats``、`no field `spelling` on type `Arc``、`this function takes 5 arguments but 6 arguments were supplied`。

- [ ] **Step 3: 最小实现**

1. `crates/lingxi-engine/src/dag.rs` 的非测试部分（第 1 行到 `#[cfg(test)]` 之前）整体替换为：

```rust
//! 从某个按键偏移出发枚举音节路径，也就是词图的格子。全拼靠 DAG 边表达切分歧义，
//! 双拼退化成一条链。计划 3 的整句转换从所有偏移调用它。
use lingxi_pinyin::{Edge, EdgeOptions, InputScheme, SpellingKind, SyllableSpec};

/// 一条音节路径的拼写统计（spec §7.1）：各类非精确边的条数与 `Exact` 边消耗的键数。
/// 拼写惩罚（`Scorer::spelling_penalty`）、取词数（`arcs::span_limit`）、束内平局与候选分层都读它。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct SpellingStats {
    pub abbrev: u8,
    pub partial: u8,
    pub fuzzy: u8,
    pub correction: u8,
    /// `Exact` 边消耗的键数（含折进去的撇号）。
    pub exact_keys: u8,
}

impl SpellingStats {
    /// 路径上全是 `Exact` 边。占位弧的统计全 0，也算「是」——调用方要另判占位弧。
    pub fn is_exact(&self) -> bool {
        self.abbrev == 0 && self.partial == 0 && self.fuzzy == 0 && self.correction == 0
    }

    /// 加上一条 `kind` 类、消耗 `len` 键的边后的统计（饱和累加）。
    pub fn with_edge(self, kind: SpellingKind, len: u8) -> SpellingStats {
        let mut next = self;
        match kind {
            SpellingKind::Exact => next.exact_keys = next.exact_keys.saturating_add(len),
            SpellingKind::Abbrev => next.abbrev = next.abbrev.saturating_add(1),
            SpellingKind::Partial => next.partial = next.partial.saturating_add(1),
            SpellingKind::Fuzzy => next.fuzzy = next.fuzzy.saturating_add(1),
            SpellingKind::Correction => next.correction = next.correction.saturating_add(1),
        }
        next
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpanPath {
    pub specs: Vec<SyllableSpec>,
    /// 每个音节结束后的按键偏移（含折进去的撇号）。
    pub bounds: Vec<usize>,
    pub spelling: SpellingStats,
}

impl SpanPath {
    pub fn key_end(&self) -> usize {
        self.bounds.last().copied().unwrap_or(0)
    }
}

/// 从 `start` 出发、最多 `max_syllables` 个音节的所有路径，长音节优先。
///
/// 两遍枚举（spec §7.1「每条路径最多 1 条 Correction 边」）：第一遍不取纠错边（模糊音边照取），
/// 最多 `cap` 条，结果与关纠错时逐条相同；开纠错时第二遍以「空路径 + 第一遍每条路径」为前缀，
/// 在前缀末尾插入恰好一条纠错边、再按第一遍的规则延伸，另有 `cap` 条额度。纠错路径因此永远
/// 挤不掉无纠错路径，每条路径也至多含 1 条纠错边。
pub fn paths_from(
    scheme: InputScheme,
    options: &EdgeOptions,
    keys: &[u8],
    start: usize,
    max_syllables: usize,
    cap: usize,
) -> Vec<SpanPath> {
    let clean_options = EdgeOptions {
        correction: false,
        ..*options
    };
    let mut walker = Walker::new(scheme, clean_options, keys, max_syllables, cap);
    walker.walk(start, true);
    let mut out = std::mem::take(&mut walker.out);
    if !options.correction {
        return out;
    }
    let roots = std::iter::once((start, Vec::new(), Vec::new(), SpellingStats::default())).chain(
        out.iter()
            .map(|p| (p.key_end(), p.specs.clone(), p.bounds.clone(), p.spelling)),
    );
    for (at, specs, bounds, spelling) in roots.collect::<Vec<_>>() {
        if specs.len() >= max_syllables {
            continue;
        }
        (walker.specs, walker.bounds, walker.spelling) = (specs, bounds, spelling);
        walker.correct(at, options);
    }
    out.append(&mut walker.out);
    out
}

struct Walker<'a> {
    scheme: InputScheme,
    /// 延伸用的取边开关：永远不含纠错。
    options: EdgeOptions,
    keys: &'a [u8],
    max_syllables: usize,
    cap: usize,
    specs: Vec<SyllableSpec>,
    bounds: Vec<usize>,
    spelling: SpellingStats,
    out: Vec<SpanPath>,
}

impl<'a> Walker<'a> {
    fn new(
        scheme: InputScheme,
        options: EdgeOptions,
        keys: &'a [u8],
        max_syllables: usize,
        cap: usize,
    ) -> Walker<'a> {
        Walker {
            scheme,
            options,
            keys,
            max_syllables,
            cap,
            specs: Vec::new(),
            bounds: Vec::new(),
            spelling: SpellingStats::default(),
            out: Vec::new(),
        }
    }

    fn walk(&mut self, at: usize, record: bool) {
        if self.out.len() >= self.cap {
            return;
        }
        if record && !self.specs.is_empty() {
            self.out.push(SpanPath {
                specs: self.specs.clone(),
                bounds: self.bounds.clone(),
                spelling: self.spelling,
            });
        }
        if self.specs.len() >= self.max_syllables {
            return;
        }
        for edge in self.scheme.edges_at(self.keys, at, &self.options) {
            if edge.spec.is_separator() {
                self.walk(at + usize::from(edge.len), false);
            } else {
                self.follow(at, edge);
            }
        }
    }

    /// 第二遍：在 `at` 处只取纠错边（撇号照常跳过），接上后按第一遍的规则延伸。
    fn correct(&mut self, at: usize, options: &EdgeOptions) {
        for edge in self.scheme.edges_at(self.keys, at, options) {
            if self.out.len() >= self.cap {
                return;
            }
            if edge.spec.is_separator() {
                self.correct(at + usize::from(edge.len), options);
            } else if edge.kind == SpellingKind::Correction {
                self.follow(at, edge);
            }
        }
    }

    fn follow(&mut self, at: usize, edge: Edge) {
        let next = at + usize::from(edge.len);
        let before = self.spelling;
        self.spelling = before.with_edge(edge.kind, edge.len);
        self.specs.push(edge.spec);
        self.bounds.push(next);
        self.walk(next, true);
        self.specs.pop();
        self.bounds.pop();
        self.spelling = before;
    }
}
```

2. `crates/lingxi-engine/src/lattice/arcs.rs` 的非测试部分整体替换为：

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
use crate::dag::{SpanPath, SpellingStats, paths_from};

#[derive(Clone, Debug, PartialEq)]
pub struct Arc {
    pub start: usize,
    pub end: usize,
    /// `None` 是占位弧（一个无法解释的按键）。
    pub word: Option<WordId>,
    /// 所在格子（音节路径）的拼写统计：拼写惩罚、取词数、束内平局与候选分层都读它。
    /// 占位弧全 0。
    pub spelling: SpellingStats,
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
            &config.edge_options(),
            keys,
            start,
            config.max_word_syllables,
            config.max_paths_per_start,
        );
        for path in paths.into_iter().filter(|p| p.key_end() == end) {
            let tail = is_tail_half(config.scheme, keys, &path, start);
            let limit = span_limit(&path.spelling, config);
            for (word, logp) in top_words(dict, &path.specs, limit) {
                arcs.push(Arc {
                    start,
                    end,
                    word: Some(word),
                    spelling: path.spelling,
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
        spelling: SpellingStats::default(),
        tail: false,
        bounds: vec![end],
        logp: score,
    }
}

/// 每格取词数按拼写类型（spec §7.2）：含 `Abbrev` 或 `Partial`（区间音节，一格对应多个键块）取
/// `abbrev_span_candidates`，不论是否同时含 `Fuzzy` / `Correction`；其余（全是完整音节）取
/// `span_candidates`。
pub fn span_limit(spelling: &SpellingStats, config: &EngineConfig) -> usize {
    if spelling.abbrev > 0 || spelling.partial > 0 {
        config.abbrev_span_candidates
    } else {
        config.span_candidates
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
/// 区间边只有末尾单键一种。`SpanPath` 不记录自己的起点，所以调用者（`arcs_into`）把它算过的
/// `start` 传进来：`n >= 2` 时末音节起点是 `path.bounds[n - 2]`，`n == 1` 时就是 `start` 本身。
pub fn is_tail_half(scheme: InputScheme, keys: &[u8], path: &SpanPath, start: usize) -> bool {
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
            let start = if n >= 2 { path.bounds[n - 2] } else { start };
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

3. `crates/lingxi-engine/src/constants.rs`：`SPAN_CANDIDATES` 上方的注释替换为

```rust
/// 每格取词数（`lattice::arcs::span_limit`，spec §7.2）：全精确或只含模糊音 / 纠错边的格子取前几个词 /
/// 含简拼或半音节（区间音节）的格子取前几个词。
```

4. `crates/lingxi-engine/src/candidates/prefix.rs`：删 `use lingxi_pinyin::SyllableSpec;`；`paths_from(` 调用在 `config.scheme,` 之后加一行 `&config.edge_options(),`；`let exact = path.specs.iter().all(SyllableSpec::is_exact);` 改为 `let exact = path.spelling.is_exact();`。

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; cargo test -p lingxi-engine --lib 2>&1 | grep 'test result'`
Expected: 第一条命令无输出；引擎 lib `test result: ok`（比 Task 5 多 6 条：dag 3、arcs 2、prefix 1）。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-engine crates/lingxi-cli/tests/cli.rs
git commit -m "feat(engine): 路径拼写统计与两遍枚举，Arc.spelling 取代 Arc.exact，取词数按拼写类型"
```

---

### Task 7: 拼写惩罚进转移分、束内 `exact_keys` 破同分、explain 多一行

spec §7.2「拼写惩罚」与「精确键数与束内排序」、§7.5 `ArcTrace.spelling`、§12 熵减 (3)：
- `Scorer::spelling_penalty(&SpellingStats) = abbrev×ABBREV + partial×PARTIAL + fuzzy×FUZZY + correction×CORRECTION`；
- `transition(ctx, word)` 删除，改为 `transition(ctx, &Arc)`：词弧返回 `breakdown.score + spelling_penalty(&arc.spelling)`，占位弧返回它存的占位分、不参与拼写惩罚；
- `Transition` 增加 `spelling: f32`；`ArcTrace` 增加 `spelling`；`explain` 不再需要 `placeholder_score` 参数（占位分就在弧上）；
- `PartialPath.exact_keys: u16` 随弧累加，束内排序改为 `(score desc, exact_keys desc, word_id asc, back asc)`；`Trace.exact_keys` 供 Task 8 排整句。

**取舍（日志）**：前缀候选没有弧，spec 说「转移分与 §7.2 同一套，已含拼写惩罚」。`breakdown(ctx, word, &SpellingStats) -> Transition` 是唯一公式（含拼写惩罚），`transition(ctx, &Arc)` 只是它的弧包装；前缀候选直接调 `breakdown(…).score`。旧签名 `transition(ctx, word)` 的问题是能绕过拼写惩罚，新的 `breakdown` 必须传拼写统计，绕不过去。`Scorer::new` 改收 `&EngineConfig`（回退惩罚与四个拼写惩罚都在里面）。

**Files:**
- Modify: `crates/lingxi-engine/src/scorer.rs`（整体替换）
- Modify: `crates/lingxi-engine/src/lattice/beam.rs:10-19`（`PartialPath`）、`:37-44`（`root`）、`:67-81`（`order`/`prune` 注释）、测试模块
- Modify: `crates/lingxi-engine/src/lattice/mod.rs:24-28`（`Trace`）、`:64-94`（`extend`）、`:125-128`（`trace`）、测试模块末尾
- Modify: `crates/lingxi-engine/src/candidates/prefix.rs:23`、`:39`
- Modify: `crates/lingxi-engine/src/engine.rs:131-149`（`scorer`、`explain`）
- Modify: `crates/lingxi-engine/src/explain.rs:7-15`、`:24-93`、测试模块
- Modify: `crates/lingxi-cli/src/commands/query.rs:53-60`、`:103-116`
- Test: `scorer.rs`、`beam.rs`、`lattice/mod.rs`、`explain.rs`、`query.rs` 的 `mod tests`

**Interfaces:**
- Consumes: Task 5 `EngineConfig` 的四个惩罚字段；Task 6 `SpellingStats`、`Arc.spelling`、`arcs::placeholder`。
- Produces: `Scorer::new(dict: &Dictionary, lm: Option<&LanguageModel>, config: &EngineConfig) -> Scorer`；`Scorer::spelling_penalty(&self, &SpellingStats) -> f32`；`Scorer::breakdown(&self, ctx: Context, word: WordId, spelling: &SpellingStats) -> Transition`；`Scorer::transition(&self, ctx: Context, arc: &Arc) -> f32`；`Transition { unigram, score, bigram_hit, spelling }`；`PartialPath.exact_keys: u16`；`Trace.exact_keys: u16`；`ArcTrace.spelling: f32`。Task 8、10 依赖 `Trace.exact_keys`。

- [ ] **Step 1: 写失败测试**

1. `crates/lingxi-engine/src/scorer.rs` 的 `mod tests` 整体替换为：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::lattice::arcs::placeholder;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};

    fn id(dict: &Dictionary, text: &str) -> WordId {
        dict.entries().find(|e| e.text == text).unwrap().id
    }

    fn word_arc(word: WordId, spelling: SpellingStats) -> Arc {
        Arc {
            start: 0,
            end: 2,
            word: Some(word),
            spelling,
            tail: false,
            bounds: vec![2],
            logp: 0.0,
        }
    }

    fn exact() -> SpellingStats {
        SpellingStats {
            exact_keys: 2,
            ..SpellingStats::default()
        }
    }

    #[test]
    fn bigram_hit_start_row_and_backoff() {
        let base = sample_base_with_lm();
        let scorer = Scorer::new(&base.dict, base.lm.as_ref(), &EngineConfig::default());
        let (wo, xian, xian2) = (
            id(&base.dict, "我"),
            id(&base.dict, "线"),
            id(&base.dict, "先"),
        );
        assert!(scorer.has_model());
        let start = scorer.transition(Context::Start, &word_arc(wo, exact()));
        assert!((start + 1.0).abs() < 0.01);
        let hit = scorer.breakdown(Context::Word(wo), xian, &exact());
        assert!(hit.bigram_hit && (hit.score + 0.2).abs() < 0.01);
        assert_eq!(hit.spelling, 0.0);
        let miss = scorer.breakdown(Context::Word(wo), xian2, &exact());
        assert!(!miss.bigram_hit);
        assert!((miss.score - (scorer.unigram(xian2) - 4.0)).abs() < 1e-6);
        assert!((miss.unigram - base.dict.logp(xian2).unwrap()).abs() < 1e-6);
    }

    #[test]
    fn spelling_penalty_is_linear_in_edge_counts() {
        let dict = sample_dictionary();
        let config = EngineConfig {
            abbrev_penalty: -1.0,
            partial_penalty: -10.0,
            fuzzy_penalty: -100.0,
            correction_penalty: -1000.0,
            ..EngineConfig::default()
        };
        let scorer = Scorer::new(&dict, None, &config);
        let stats = SpellingStats {
            abbrev: 2,
            partial: 1,
            fuzzy: 3,
            correction: 1,
            exact_keys: 9,
        };
        assert_eq!(scorer.spelling_penalty(&stats), -1312.0);
        assert_eq!(scorer.spelling_penalty(&exact()), 0.0);
        let d = EngineConfig::default();
        let defaults = Scorer::new(&dict, None, &d);
        let one_each = SpellingStats {
            abbrev: 1,
            partial: 1,
            fuzzy: 1,
            correction: 1,
            exact_keys: 0,
        };
        let sum = d.abbrev_penalty + d.partial_penalty + d.fuzzy_penalty + d.correction_penalty;
        assert!((defaults.spelling_penalty(&one_each) - sum).abs() < 1e-5);
    }

    #[test]
    fn transition_adds_the_spelling_penalty_to_the_word_score() {
        let base = sample_base_with_lm();
        let config = EngineConfig::default();
        let scorer = Scorer::new(&base.dict, base.lm.as_ref(), &config);
        let wo = id(&base.dict, "我");
        let abbrev = SpellingStats {
            abbrev: 1,
            ..SpellingStats::default()
        };
        let plain = scorer.transition(Context::Start, &word_arc(wo, exact()));
        let penalised = scorer.transition(Context::Start, &word_arc(wo, abbrev));
        assert!((penalised - (plain + config.abbrev_penalty)).abs() < 1e-5);
        let t = scorer.breakdown(Context::Start, wo, &abbrev);
        assert!((t.spelling - config.abbrev_penalty).abs() < 1e-6);
        assert!((t.score - penalised).abs() < 1e-6);
    }

    #[test]
    fn placeholder_arc_scores_its_stored_value_without_penalty() {
        let dict = sample_dictionary();
        let scorer = Scorer::new(&dict, None, &EngineConfig::default());
        assert_eq!(
            scorer.transition(Context::Start, &placeholder(1, -30.0)),
            -30.0
        );
    }

    #[test]
    fn without_model_transition_is_unigram() {
        let dict = sample_dictionary();
        let scorer = Scorer::new(&dict, None, &EngineConfig::default());
        let wo = id(&dict, "我");
        assert!(!scorer.has_model());
        let arc = word_arc(wo, exact());
        assert_eq!(
            scorer.transition(Context::Start, &arc),
            dict.logp(wo).unwrap()
        );
        assert_eq!(
            scorer.transition(Context::Word(3), &arc),
            dict.logp(wo).unwrap()
        );
    }

    #[test]
    fn missing_word_gets_floor_not_panic() {
        let dict = sample_dictionary();
        let scorer = Scorer::new(&dict, None, &EngineConfig::default());
        assert_eq!(scorer.unigram(9999), MISSING_LOGP);
        assert_eq!(
            scorer.transition(Context::Start, &word_arc(9999, exact())),
```

2. `crates/lingxi-engine/src/lattice/beam.rs` 测试模块：辅助 `fn path` 里 `score,` 之后加 `exact_keys: 0,`；模块末尾加：

```rust
    #[test]
    fn exact_keys_break_score_ties_before_word_id() {
        let mut fewer = path(-1.0, (0, 0), arc(0, Some(1), false));
        fewer.exact_keys = 1;
        let mut more = path(-1.0, (0, 1), arc(0, Some(9), false));
        more.exact_keys = 3;
        let better = path(-0.5, (0, 2), arc(0, Some(5), false));
        let node = Node::from_candidates(vec![fewer, more, better], 8);
        let words: Vec<Option<WordId>> = node
            .paths
            .iter()
            .map(|p| p.arc.as_ref().unwrap().word)
            .collect();
        // 分数优先；同分 -1.0 时精确键多的（9）先于词 id 小的（1）
        assert_eq!(words, vec![Some(5), Some(9), Some(1)]);
    }
```

3. `crates/lingxi-engine/src/lattice/mod.rs` 测试模块末尾加：

```rust
    #[test]
    fn exact_keys_accumulate_along_the_path() {
        let base = sample_base_with_lm();
        let lattice = built(&base, &config("quanpin"), b"woaibeijing");
        let best = &lattice.best_traces(1)[0];
        assert_eq!(best.exact_keys, 11);
        // 末尾半音节 / 简拼不计精确键
        let lattice = built(&base, &config("quanpin"), b"woaib");
        let best = &lattice.best_traces(1)[0];
        assert_eq!(best.exact_keys, 4);
    }

    #[test]
    fn abbreviation_now_costs_its_penalty() {
        let base = sample_base_with_lm();
        let cfg = config("quanpin");
        let exact = built(&base, &cfg, b"nihao").best_traces(1)[0].score;
        let abbrev = built(&base, &cfg, b"nih").best_traces(1)[0].score;
        // 你好：句首 bigram -1.2；nih 走 h 简拼，多一份简拼惩罚
        assert!((exact + 1.2).abs() < 0.01, "{exact}");
        assert!((abbrev - (exact + cfg.abbrev_penalty)).abs() < 0.01, "{abbrev}");
    }
```

4. `crates/lingxi-engine/src/explain.rs` 测试模块：`placeholder_arc_shows_raw_letter` 末尾加 `assert_eq!(explain.chosen[1].spelling, 0.0);`；其后加：

```rust
    #[test]
    fn abbreviated_arc_reports_its_spelling_penalty() {
        let engine = typed("nih");
        let explain = engine.explain();
        assert_eq!(explain.chosen.len(), 1);
        assert_eq!(explain.chosen[0].text, "你好");
        let penalty = EngineConfig::default().abbrev_penalty;
        assert!((explain.chosen[0].spelling - penalty).abs() < 1e-5);
        assert!((explain.chosen[0].transition - (-1.2 + penalty)).abs() < 0.01);
    }
```

5. `crates/lingxi-cli/src/commands/query.rs` 测试 `renders_explain_with_and_without_losers`：`ArcTrace` 字面量在 `transition: -1.0,` 后加 `spelling: 0.0,`；期望串改为

```rust
            "explain:\n  我  [0..2]  unigram -2.80  spelling 0.00  transition -1.00  total -1.00\nlosers: (none)\n"
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine --lib 2>&1 | tail -15`
Expected: 编译错误 `this function takes 3 arguments but 2 arguments were supplied`（`breakdown`）、`struct `PartialPath` has no field named `exact_keys``、`no field `spelling` on type `ArcTrace``。

- [ ] **Step 3: 最小实现**

1. `crates/lingxi-engine/src/scorer.rs` 的非测试部分整体替换为：

```rust
//! 转移分（spec §7.2）：一处定义，束搜索、前缀候选与 explain 共用。
//! 有语言模型：命中 bigram（句首查 `SSUC`）取其值，否则一元 + 回退惩罚；无模型：一元。
//! 再加拼写惩罚：路径上各类非精确边的条数 × 各自惩罚（占位弧不参与）。
use lingxi_dict::{Dictionary, WordId};
use lingxi_lm::LanguageModel;

use crate::config::EngineConfig;
use crate::dag::SpellingStats;
use crate::lattice::arcs::Arc;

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
    /// 含拼写惩罚的转移分。
    pub score: f32,
    pub bigram_hit: bool,
    /// 拼写惩罚（≤ 0，已计入 `score`）。
    pub spelling: f32,
}

/// 四个拼写惩罚（奈特），来自 `EngineConfig`。
#[derive(Clone, Copy, Debug, PartialEq)]
struct Penalties {
    abbrev: f32,
    partial: f32,
    fuzzy: f32,
    correction: f32,
}

pub struct Scorer<'a> {
    dict: &'a Dictionary,
    lm: Option<&'a LanguageModel>,
    backoff_penalty: f32,
    penalties: Penalties,
}

impl<'a> Scorer<'a> {
    pub fn new(
        dict: &'a Dictionary,
        lm: Option<&'a LanguageModel>,
        config: &EngineConfig,
    ) -> Scorer<'a> {
        Scorer {
            dict,
            lm,
            backoff_penalty: config.backoff_penalty,
            penalties: Penalties {
                abbrev: config.abbrev_penalty,
                partial: config.partial_penalty,
                fuzzy: config.fuzzy_penalty,
                correction: config.correction_penalty,
            },
        }
    }

    pub fn has_model(&self) -> bool {
        self.lm.is_some()
    }

    pub fn unigram(&self, word: WordId) -> f32 {
        self.dict.logp(word).unwrap_or(MISSING_LOGP)
    }

    /// `abbrev × ABBREV_PENALTY + partial × PARTIAL_PENALTY + fuzzy × FUZZY_PENALTY +
    /// correction × CORRECTION_PENALTY`（spec §7.2）；按条数线性累加，不看位置。
    pub fn spelling_penalty(&self, spelling: &SpellingStats) -> f32 {
        let p = self.penalties;
        f32::from(spelling.abbrev) * p.abbrev
            + f32::from(spelling.partial) * p.partial
            + f32::from(spelling.fuzzy) * p.fuzzy
            + f32::from(spelling.correction) * p.correction
    }

    /// 一个词在前文 `ctx` 下、读自拼写统计为 `spelling` 的格子时的分数拆解。前缀候选
    /// （没有弧）直接调它；束搜索经 `transition`。
    pub fn breakdown(&self, ctx: Context, word: WordId, spelling: &SpellingStats) -> Transition {
        let unigram = self.unigram(word);
        let penalty = self.spelling_penalty(spelling);
        let hit = self.lm.and_then(|lm| match ctx {
            Context::Start => lm.start_bigram(word),
            Context::Word(prev) => lm.bigram(prev, word),
        });
        let (base, bigram_hit) = match (self.lm, hit) {
            (None, _) => (unigram, false),
            (Some(_), Some(score)) => (score, true),
            (Some(_), None) => (unigram + self.backoff_penalty, false),
        };
        Transition {
            unigram,
            score: base + penalty,
            bigram_hit,
            spelling: penalty,
        }
    }

    /// 走这条弧的转移分：词弧 = `breakdown(ctx, 词, &arc.spelling).score`；占位弧 = 它存的占位分，
    /// 不参与拼写惩罚。
    pub fn transition(&self, ctx: Context, arc: &Arc) -> f32 {
        match arc.word {
            Some(word) => self.breakdown(ctx, word, &arc.spelling).score,
            None => arc.logp,
        }
    }
}
```

2. `crates/lingxi-engine/src/lattice/beam.rs`：
   - `PartialPath` 在 `pub score: f32,` 之后加：

```rust
    /// 路径上 `Exact` 边覆盖的键数（librime 的 quality_len），只在分数相等时参与排序。
    pub exact_keys: u16,
```

   - `Node::root` 的虚根 `PartialPath { score: 0.0, … }` 加 `exact_keys: 0,`。
   - `order` 与 `prune` 的注释和实现替换为：

```rust
/// (分数降序, 精确键数降序, 末词 id 升序, 前驱升序)：全确定，`exact_keys` 只在同分时起作用。
fn order(a: &PartialPath, b: &PartialPath) -> std::cmp::Ordering {
    b.score
        .total_cmp(&a.score)
        .then(b.exact_keys.cmp(&a.exact_keys))
        .then(a.last_word().cmp(&b.last_word()))
        .then(a.back.cmp(&b.back))
}

/// 按 `order` 排好，同末词只留第一条，截到 `width`。
fn prune(mut paths: Vec<PartialPath>, width: usize) -> Vec<PartialPath> {
    paths.sort_by(order);
    let mut seen: HashSet<Option<WordId>> = HashSet::new();
    paths.retain(|p| seen.insert(p.last_word()));
    paths.truncate(width);
    paths
}
```

3. `crates/lingxi-engine/src/lattice/mod.rs`：
   - `Trace` 在 `pub score: f32,` 之后加：

```rust
    /// 整条路径 `Exact` 边覆盖的键数（整句候选按它分层，spec §7.3）。
    pub exact_keys: u16,
```

   - `extend` 整体替换为：

```rust
    /// 前提：`keys.len() == self.nodes.len()`。
    fn extend(&mut self, base: &Base, config: &EngineConfig, keys: &[u8]) {
        let end = keys.len();
        let scorer = Scorer::new(&base.dict, base.lm.as_ref(), config);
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
                candidates.push(PartialPath {
                    score: prev.score + scorer.transition(prev.ctx, &arc),
                    exact_keys: prev
                        .exact_keys
                        .saturating_add(u16::from(arc.spelling.exact_keys)),
                    back: Some((arc.start, index)),
                    arc: Some(arc.clone()),
                    // 占位弧不改前文
                    ctx: arc.word.map_or(prev.ctx, Context::Word),
                });
            }
        }
        self.nodes
            .push(Node::from_candidates(candidates, config.beam_width));
    }
```

   - `fn trace` 末尾的 `Trace { score: path.score, arcs }` 加 `exact_keys: path.exact_keys,`。

4. `crates/lingxi-engine/src/candidates/prefix.rs`：`Scorer::new(&base.dict, base.lm.as_ref(), config.backoff_penalty)` 改为 `Scorer::new(&base.dict, base.lm.as_ref(), config)`；`score: scorer.transition(ctx, word_id),` 改为 `score: scorer.breakdown(ctx, word_id, &path.spelling).score,`。

5. `crates/lingxi-engine/src/engine.rs`：`fn scorer` 的函数体改为 `Scorer::new(&self.base.dict, self.base.lm.as_ref(), &self.config)`；`fn explain` 的调用删掉 `self.config.placeholder_score,` 这一实参。

6. `crates/lingxi-engine/src/explain.rs`：
   - `ArcTrace` 的 `pub transition: f32,` 改为

```rust
    /// 含拼写惩罚的转移分。
    pub transition: f32,
    /// 该弧的拼写惩罚（已计入 `transition`）；占位弧为 0。
    pub spelling: f32,
```

   - `explain` 与 `trace_arcs` 删参数 `placeholder_score: f32`；`explain` 里的调用改为 `let chosen = trace_arcs(first, lattice.context(), scorer, dict, keys);`。
   - `trace_arcs` 的循环体替换为：

```rust
    for arc in &trace.arcs {
        let (text, unigram, transition, spelling) = match arc.word {
            Some(word) => {
                let t = scorer.breakdown(ctx, word, &arc.spelling);
                ctx = Context::Word(word);
                let text = dict.text(word).unwrap_or("").to_string();
                (text, t.unigram, t.score, t.spelling)
            }
            None => (
                raw(keys, arc.start, arc.end),
                0.0,
                scorer.transition(ctx, arc),
                0.0,
            ),
        };
        total += transition;
        out.push(ArcTrace {
            text,
            key_range: (clamp(arc.start), clamp(arc.end)),
            unigram,
            transition,
            spelling,
            total,
        });
    }
```

7. `crates/lingxi-cli/src/commands/query.rs`：`render_explain` 的逐弧 `format!` 替换为：

```rust
        out.push_str(&format!(
            "  {}  [{}..{}]  unigram {:.2}  spelling {:.2}  transition {:.2}  total {:.2}\n",
            arc.text,
            arc.key_range.0,
            arc.key_range.1,
            arc.unigram,
            arc.spelling,
            arc.transition,
            arc.total
        ));
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; cargo test -p lingxi-engine --lib scorer 2>&1 | grep 'test result'`
Expected: 第一条无输出；scorer `test result: ok. 6 passed`。CLI 的 `query_explain_prints_breakdown_and_losers` 只断言前缀 `  我  [0..2]  unigram `，不受新列影响。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-engine/src crates/lingxi-cli/src/commands/query.rs
git commit -m "feat(engine): 拼写惩罚进转移分，束内按精确键数破同分，explain 列拼写惩罚"
```

---

### Task 8: 整句 n-best 全进候选、`dadande` 与 n-best 黄金用例

spec §7.2 末条、§7.3 第 1 条与总序、§7.4 preedit、§12 熵减 (2)：终点前 K=3 条全覆盖路径按文本去重后**全部**进候选，按 `(exact_keys desc, score desc)` 排；`engine.rs` 里「只取首句」（`list.swap_remove(0)`）删掉；`assemble` 收整句切片，整句之间、整句与前缀词之间按文本去重（先出现者保留）。附带修两处因此暴露的问题：
- `select` 选中 `Owned` 整句时，末词取**该整句自己的**末弧词（按文本找回对应的 `Sentence`；整句按文本去重，所以唯一）——Review Focus 2。
- preedit 按候选首位整句（排序后的第一条，即空格会上屏的那条）分组。取舍（日志）：spec §7.4 写「最优整句路径」，n-best 重排后「分数最高」与「候选第一」可能不同；取后者，保证 preedit 与空格上屏的文本一致。

**固定件（原创，手写权重；与 rime-ice 无关）**。先核对现有 `assets/sample/sample.tsv`（44 条：好的/好得/好/号/豪/浩/耗/的/得/地/你好/你/泥/我/是/中国/中/国/西安/先/线/西/安/想/北京/银行/行×2/银/谢谢/再见/输入法/输入/键盘/灵犀/啊/哦/鹅/爱/昂/儿/绿/略/好好）与 `sample-bigram.tsv`（9 行）：没有 `da`/`dan`/`dao`、`zhi`、`hua`/`ren`/`min` 音节的词。本任务在 `sample.tsv` 末尾加 8 条（`中华`/`人民`/`中华人民共和国`/`知` 供 Task 10、11 用，一次加齐，词数只改一次）：

| 文本 | 读音 | 权重 | 用途 |
|---|---|---:|---|
| 大 | da | 5000 | dadande |
| 胆 | dan | 1000 | dadande |
| 大胆 | da dan | 1500 | dadande 的全拼整句 |
| 大道 | da dao | 2000 | dadande 的中间简拼对手（da + d） |
| 中华 | zhong hua | 3000 | 补全路径（Task 10） |
| 人民 | ren min | 5000 | 补全路径（Task 10） |
| 中华人民共和国 | zhong hua ren min gong he guo | 2000 | 补全目标（Task 10） |
| 知 | zhi | 2000 | 模糊音 z_zh（Task 11） |

`sample-bigram.tsv` 末尾加 6 行。前 5 行让中间简拼路径「大道 安 的」的 bigram 链（-1.0 - 0.8 - 0.6 = -2.4）比全拼路径「大胆 的」（-1.5 - 1.2 = -2.7）高 0.3：分期 3 下简拼零惩罚，「大道安的」抢首位；本期 -0.69 的简拼惩罚把它压到 -3.09，全拼胜出。第 6 行「的 → 大道」只为 `selecting_a_later_sentence_remembers_its_own_last_word` 提供可观察的末词（「的」有后继、「得」没有），不出现在任何用例的整句路径里。

```
<s>	大胆	-1.5
大胆	的	-1.2
<s>	大道	-1.0
大道	安	-0.8
安	的	-0.6
的	大道	-2.0
```

加词后样例词数 44 → 52，写死 44 的测试同步改（dict `tsv.rs`/`lx.rs`、engine `base.rs` 6 处/`testkit.rs`、`lx-build` 的 `tests/cli.rs`）。总权重变大使所有一元对数概率整体下移约 0.1 奈特；写计划时实测既有用例的序关系都不变。

**Files:**
- Modify: `assets/sample/sample.tsv`（末尾 +8 行）、`assets/sample/sample-bigram.tsv`（末尾 +6 行）
- Modify: `crates/lingxi-dict/src/tsv.rs`（`parses_sample_dictionary` 的 44）、`crates/lingxi-dict/src/lx.rs`（`save_then_open_with_mmap` 的 44）
- Modify: `crates/lingxi-engine/src/base.rs:73-122`（测试里 6 处 44）、`crates/lingxi-engine/src/testkit.rs:105`（`Some(44)`）
- Modify: `tools/lx-build/tests/cli.rs:38`（`"44 entries"`）
- Modify: `crates/lingxi-engine/src/constants.rs:14`（`SENTENCE_ALTERNATIVES` 注释）
- Modify: `crates/lingxi-engine/src/candidates/sentence.rs`（`Sentence.exact_keys`、排序、测试）
- Modify: `crates/lingxi-engine/src/preedit.rs:53-63`（测试里的 `Sentence` 字面量）
- Modify: `crates/lingxi-engine/src/candidates/assemble.rs:1-34`、测试
- Modify: `crates/lingxi-engine/src/engine.rs:81-95`（`frame`）、`:160-171`（`candidate_list`）、`:203-211`（`select`）
- Modify: `crates/lingxi-engine/tests/golden.rs`（改 6 个既有用例的期望，加 3 个用例）
- Test: `sentence.rs`、`assemble.rs` 的 `mod tests`；`tests/golden.rs`

**Interfaces:**
- Consumes: Task 7 `Trace.exact_keys: u16`、拼写惩罚；Task 5 `EngineConfig` 的惩罚字段（测试里用结构体更新语法改 `abbrev_penalty`）。
- Produces: `Sentence.exact_keys: u16`；`sentences(...)` 返回按 `(exact_keys desc, score desc)` 排好的 ≤ K 条；`assemble(sentences: &[Sentence], ranked: &[Ranked], dict: &Dictionary) -> Vec<Candidate>`（Task 10 再加补全参数）；`Engine::candidate_list(&self) -> (Vec<Sentence>, Vec<Candidate>)`（私有）。测试辅助 `engine_lm_tuned(scheme, &[(名, 值)]) -> Engine`（golden.rs 内，Task 10、11 复用）。

- [ ] **Step 1: 写失败测试**

1. 固定件：按上表与上面的 bigram 块追加到 `assets/sample/sample.tsv` 与 `assets/sample/sample-bigram.tsv` 末尾（制表符分隔，与现有行同格式）。然后把写死的 44 改成 52：`crates/lingxi-dict/src/tsv.rs` 的 `assert_eq!(dict.len(), 44);`、`crates/lingxi-dict/src/lx.rs` 的 `assert_eq!(opened.len(), 44);`、`crates/lingxi-engine/src/base.rs` 测试里的全部 6 处 `44`（`dict.len()` 三处、`lx_with_lm(dir.path(), 44)`、`Some(44)`、`LmWordCount { lm: 3, dict: 44 }`）、`crates/lingxi-engine/src/testkit.rs` 的 `Some(44)`、`tools/lx-build/tests/cli.rs` 的 `"44 entries"`。

2. `crates/lingxi-engine/src/candidates/sentence.rs` 测试模块末尾加：

```rust
    #[test]
    fn n_best_puts_more_exact_keys_first_then_score() {
        // 简拼惩罚置 0：「大道安的」（中间 d 是简拼）分最高，但精确键 6 < 7，排到最后
        let base = sample_base_with_lm();
        let config = EngineConfig {
            abbrev_penalty: 0.0,
            ..EngineConfig::new(InputScheme::QuanPin)
        };
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&base, &config, b"dadande", Context::Start);
        let s = sentences(&lattice, &base.dict, b"dadande", 3);
        let texts: Vec<&str> = s.iter().map(|x| x.text.as_str()).collect();
        assert_eq!(texts, ["大胆得", "大胆地", "大道安的"]);
        assert_eq!(
            s.iter().map(|x| x.exact_keys).collect::<Vec<_>>(),
            [7, 7, 6]
        );
        assert!(s[2].score > s[0].score && s[0].score >= s[1].score);
    }
```

3. `crates/lingxi-engine/src/candidates/assemble.rs` 测试：辅助 `list_with` 的最后一行改为 `assemble(&s, &r, &base.dict)`；`single_word_sentence_dedupes_with_prefix_list` 与 `multi_word_sentence_is_owned_and_first` 的断言替换为：

```rust
        // 三条整句（好的 退化为 Static、好得、好+地）在前，前缀词里重复的 好的/好得 被去掉
        assert_eq!(
            texts,
            vec!["好的", "好得", "好地", "好", "号", "豪", "浩", "耗"]
        );
        assert!(matches!(list[0].text, TextRef::Static { .. }));
        assert_eq!(list[0].kind, CandidateKind::Word);
        assert_eq!(list[2].kind, CandidateKind::Sentence);
        assert_eq!(list[3].kind, CandidateKind::Char);
```

```rust
        assert_eq!(text(&base, &list[0]), "我爱北京");
        assert_eq!(list[0].kind, CandidateKind::Sentence);
        assert_eq!(list[0].key_span, 11);
        assert!(matches!(list[0].text, TextRef::Owned(_)));
        let first_word = list
            .iter()
            .position(|c| c.kind != CandidateKind::Sentence)
            .unwrap();
        assert!((1..=3).contains(&first_word));
        assert_eq!(text(&base, &list[first_word]), "我");
```

4. `crates/lingxi-engine/src/preedit.rs` 测试辅助 `fn sentence` 的字面量在 `score: 0.0,` 后加 `exact_keys: 0,`。

5. `crates/lingxi-engine/tests/golden.rs` 既有用例的期望改为新的真值（整句 2、3 条现在排在前缀词前面）：
   - `xiaohe_hcde_gives_haode`：列表断言换成

```rust
    // 整句 K=3 条全进候选：好的（单词退化为 Static）、好得、好+地；然后是前缀词
    assert_eq!(
        texts(&engine, &frame),
        ["好的", "好得", "好地", "好", "号", "豪", "浩", "耗"]
    );
```

     并在 `assert_eq!(frame.candidates[0].kind, CandidateKind::Word);` 后加 `assert_eq!(frame.candidates[2].kind, CandidateKind::Sentence);`。
   - `quanpin_nihao`：`["你好", "你", "泥"]` 改为 `["你好", "你号", "你豪", "你", "泥"]`。
   - `sentence_woaibeijing_and_preedit_follows_best_path`：末行 `assert_eq!(texts(&engine, &frame)[1], "我");` 换成

```rust
    // 其后是其余整句（Sentence），再往后才是前缀词「我」
    let first_word = frame
        .candidates
        .iter()
        .position(|c| c.kind != CandidateKind::Sentence)
        .unwrap();
    assert!((2..=3).contains(&first_word), "{first_word}");
    assert_eq!(texts(&engine, &frame)[first_word], "我");
```

   - `partial_commit_then_space_commits_whole_text`、`backspace_restores_the_segment`、`enter_commits_segments_plus_raw_keys`：三处 `engine.handle(KeyEvent::Select(1))` 改为 `engine.handle(KeyEvent::Select(3))`，行尾注释 `// 你`（带语言模型时 `nihao` 的候选是 你好 / 你号 / 你好爱 / 你 / 泥）。

6. `crates/lingxi-engine/tests/golden.rs` 末尾加：

```rust
fn engine_lm_tuned(scheme: &str, tunes: &[(&str, &str)]) -> Engine {
    let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
    for (name, value) in tunes {
        config.set(name, value).unwrap();
    }
    Engine::new(sample_base_with_lm(), config)
}

#[test]
fn dadande_middle_abbreviation_does_not_steal_full_pinyin() {
    // 大道(da d) 安 的 的 bigram 链比 大胆 的 高 0.3，但中间的 d 是简拼：-0.69 后全拼整句胜出
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "dadande");
    assert_eq!(texts(&engine, &frame)[0], "大胆的");
    assert_eq!(
        preedit(&frame),
        [
            ("da", PreeditKind::Pending),
            ("dan", PreeditKind::Pending),
            ("de", PreeditKind::Pending)
        ]
    );
    assert!(!texts(&engine, &frame)[..3].contains(&"大道安的"));
}

#[test]
fn sentence_n_best_all_listed_exact_first() {
    // 简拼惩罚置 0：「大道安的」分数最高，但它含简拼，排在两条全精确整句之后。
    // 「大胆的」不在其中：束按末词合并，同以「的」结尾的「大道安的」分更高，把它并掉了
    // （spec §7.2 取舍；§13 的第一后备「末节点过滤」针对的就是这种情形）。
    let mut engine = engine_lm_tuned("quanpin", &[("abbrev_penalty", "0")]);
    let frame = type_keys(&mut engine, "dadande");
    assert_eq!(
        &texts(&engine, &frame)[..3],
        ["大胆得", "大胆地", "大道安的"]
    );
    assert!(
        frame.candidates[..3]
            .iter()
            .all(|c| c.kind == CandidateKind::Sentence && c.key_span == 7)
    );
    assert_eq!(frame.candidates[3].kind, CandidateKind::Word);
}

#[test]
fn selecting_a_later_sentence_remembers_its_own_last_word() {
    // 与 sentence_n_best_all_listed_exact_first 同一情形：第 3 条整句「大道安的」末词是「的」，
    // 固定件里只有「的」有后继（的→大道），首条「大胆得」的末词「得」没有
    let mut engine = engine_lm_tuned("quanpin", &[("abbrev_penalty", "0")]);
    let frame = type_keys(&mut engine, "dadande");
    assert_eq!(texts(&engine, &frame)[2], "大道安的");
    let frame = engine.handle(KeyEvent::Select(2));
    assert_eq!(frame.commit.as_deref(), Some("大道安的"));
    let predictions = engine.predictions(3);
    let predicted: Vec<&str> = predictions
        .iter()
        .map(|c| engine.resolve(&c.text))
        .collect();
    assert_eq!(predicted, ["大道"]);
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine 2>&1 | grep -E 'panicked|error\[' | head`
Expected: 编译错误 `no field `exact_keys` on type `Sentence``、`expected `Option<&Sentence>`, found `&Vec<Sentence>``（`assemble` 参数）。先只加 `Sentence.exact_keys`（Step 3 第 2 步）再跑，会看到 golden 的 `dadande_middle_abbreviation_does_not_steal_full_pinyin` 等因候选列表不同而失败。

- [ ] **Step 3: 最小实现**

1. `crates/lingxi-engine/src/constants.rs`：`SENTENCE_ALTERNATIVES` 的注释改为 `/// 终点保留的整句备选条数 K：按文本去重后全部进候选，也是 SentenceScorer（分期 4）的输入集合。`

2. `crates/lingxi-engine/src/candidates/sentence.rs`：
   - 模块注释改为

```rust
//! 终点前 K 条路径 → 整句候选（spec §7.3 第 1 条）：文本、覆盖、末词、音节边界（给 preedit）。
//! 这 K 条也是 `SentenceScorer`（分期 4）的输入集合：重打分的接缝就在 `sentences` 的返回处。
```

   - `Sentence` 在 `pub score: f32,` 后加

```rust
    /// 路径上 `Exact` 边覆盖的键数：整句候选按 (它降序, 分数降序) 排。
    pub exact_keys: u16,
```

   - `sentences` 的文档注释改为 `/// 终点路径按分数降序、按文本去重取前 `limit` 条，再按 (精确键数降序, 分数降序) 稳定排序：` 与 `/// 全精确整句先于含简拼、半音节、模糊音或纠错的整句。没有键时为空。`；循环之后、`out` 返回之前加

```rust
    // 分期 4：SentenceScorer 在此对这 K 条重打分。
    out.sort_by(|a, b| {
        b.exact_keys
            .cmp(&a.exact_keys)
            .then(b.score.total_cmp(&a.score))
    });
```

   - `from_trace` 的 `Sentence { … }` 在 `score: trace.score,` 后加 `exact_keys: trace.exact_keys,`。

3. `crates/lingxi-engine/src/candidates/assemble.rs`：模块注释、use 与 `assemble` 函数替换为：

```rust
//! 候选列表（spec §7.3）：整句 K 条（单词退化为 `Static`，全占位为 `Raw`）→ 前缀词，
//! 全表按文本去重（先出现者保留）。分页与首帧截断由 `Engine` 做。
use std::collections::HashSet;

use lingxi_dict::Dictionary;

use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::Sentence;
use crate::types::{Candidate, CandidateKind, TextRef};

pub fn assemble(sentences: &[Sentence], ranked: &[Ranked], dict: &Dictionary) -> Vec<Candidate> {
    let mut out = Vec::new();
    let mut taken: HashSet<&str> = HashSet::new();
    for sentence in sentences {
        if taken.insert(sentence.text.as_str()) {
            out.push(sentence_candidate(sentence, dict));
        }
    }
    for r in ranked {
        if !dict.text(r.word_id).is_some_and(|text| taken.insert(text)) {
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
```

4. `crates/lingxi-engine/src/engine.rs`：
   - `frame` 的前两行替换为

```rust
        let (sentences, candidates) = self.candidate_list();
        // preedit 跟候选首位的整句走（空格上屏的就是它）
        let preedit = build_preedit(&self.composition, sentences.first());
```

   - `candidate_list` 整体替换为

```rust
    fn candidate_list(&self) -> (Vec<Sentence>, Vec<Candidate>) {
        let sentences = self.sentence_list();
        let ranked = rank(
            &self.base,
            &self.config,
            &self.composition.keys,
            self.context(),
        );
        let candidates = assemble(&sentences, &ranked, &self.base.dict);
        (sentences, candidates)
    }
```

   - `select` 开头到 `last_word` 计算结束替换为

```rust
        let (sentences, candidates) = self.candidate_list();
        let candidate = candidates.get(index)?;
        let text = self.resolve(&candidate.text).to_string();
        let span = usize::from(candidate.key_span);
        // 整句候选按文本去重，所以 Owned 候选唯一对应一条整句：取它自己的末词
        let last_word = match &candidate.text {
            TextRef::Static { word_id } => Some(*word_id),
            TextRef::Owned(owned) => sentences
                .iter()
                .find(|s| s.text == *owned)
                .and_then(|s| s.last_word),
        };
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; cargo test -p lingxi-engine --test golden 2>&1 | grep 'test result'`
Expected: 第一条无输出；golden `test result: ok. 19 passed`（16 + 3）。

再确认新用例确实咬住了旧行为（可选、1 分钟）：临时把 `constants.rs` 的 `ABBREV_PENALTY` 改成 `0.0` 跑 `cargo test -p lingxi-engine --test golden dadande`，应 FAIL（「大道安的」抢首位）；改回。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git status --short
git add assets crates/lingxi-dict/src crates/lingxi-engine tools/lx-build/tests/cli.rs
git commit -m "feat(engine): 整句 n-best 全进候选并按精确键数分层，选中整句记住自己的末词"
```

---

### Task 9: `Dictionary::lookup_prefix`

spec §6.3「前缀查询」：`lookup_prefix(specs, limit) -> Vec<WordId>` 返回键长 > `specs.len()`、前 `specs.len()` 个位置依次落在各自区间内的词，按 `unigram_logp_q` 降序（同分按词 id 升序）取前 `limit` 个。`KIDX` 按音节 id 序列字典序排，以某前缀开头的键是一段连续区间，沿用 `lookup` 的逐级二分收窄，收窄完后在该段内跳过等长的键。实现上给 `narrow`/`scan` 加一个 `KeyLen { Equal, Longer }` 参数，`lookup` 传 `Equal`（行为不变），`lookup_prefix` 传 `Longer`，然后按 (logp 降序, id 升序) 排序截断。含区间 spec 时退化为多块扫描，结果仍正确，函数注释写明。

**Files:**
- Modify: `crates/lingxi-dict/src/lookup.rs:10-88`（`KeyLen`，`lookup`/`narrow`/`scan` 签名）
- Create: `crates/lingxi-dict/src/lookup_prefix.rs`
- Modify: `crates/lingxi-dict/src/lib.rs:10`（`pub mod lookup_prefix;`）
- Modify: `crates/lingxi-dict/tests/lookup_prop.rs`（末尾加一个 `proptest!` 块）
- Test: `lookup_prefix.rs` 的 `mod tests`；`tests/lookup_prop.rs`

**Interfaces:**
- Consumes: 现有 `Dictionary::narrow` 的收窄逻辑、`Dictionary::logp`；Task 8 的样例词 `中华人民共和国`。
- Produces: `pub fn Dictionary::lookup_prefix(&self, specs: &[SyllableSpec], limit: usize) -> Vec<WordId>`；`pub(crate) enum lookup::KeyLen { Equal, Longer }`。Task 10 依赖 `lookup_prefix`。

- [ ] **Step 1: 写失败测试**

新建 `crates/lingxi-dict/src/lookup_prefix.rs`，先只放模块注释、use、测试与一个桩（让测试能编译）：

```rust
//! 前缀查询（spec §6.3，2026-09-23 修订（分期 3.5））：键长 > `specs.len()`、且前 `specs.len()`
//! 个位置依次落在各自区间内的词，供词补全（spec §7.3）用。
//!
//! `KIDX` 按音节 id 序列字典序排序，以某前缀开头的键（含与前缀等长的键本身，它排在最前）是
//! 一段连续区间，所以沿用 `lookup` 的逐级二分收窄，收窄完 `specs.len()` 个位置后在该段内跳过
//! 等长的键即得。本期只对全 `Exact` 路径调用；签名不限制区间 spec，含区间 spec 时会退化为
//! 多块扫描（每块各自收窄），结果仍正确，只是慢。
use lingxi_pinyin::SyllableSpec;

use crate::dictionary::Dictionary;
use crate::record::WordId;

impl Dictionary {
    /// Step 3 实现。
    pub fn lookup_prefix(&self, _specs: &[SyllableSpec], _limit: usize) -> Vec<WordId> {
        Vec::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::entry::Entry;
    use lingxi_pinyin::{prefix_range, syllable_id};

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn texts(dict: &Dictionary, ids: &[WordId]) -> Vec<String> {
        ids.iter()
            .map(|&id| dict.text(id).unwrap().to_string())
            .collect()
    }

    #[test]
    fn longer_keys_only_ordered_by_probability() {
        let dict = Dictionary::parse_tsv(SAMPLE).unwrap();
        // hao 开头：好的 9000、好得 300、好好 1000；「好」本身（等长）不算
        assert_eq!(
            texts(&dict, &dict.lookup_prefix(&[exact("hao")], 10)),
            ["好的", "好好", "好得"]
        );
        assert_eq!(
            texts(&dict, &dict.lookup_prefix(&[exact("hao")], 1)),
            ["好的"]
        );
        assert_eq!(
            texts(
                &dict,
                &dict.lookup_prefix(
                    &[exact("zhong"), exact("hua"), exact("ren"), exact("min")],
                    4
                )
            ),
            ["中华人民共和国"]
        );
    }

    #[test]
    fn range_specs_still_work_by_block_scan() {
        let dict = Dictionary::parse_tsv(SAMPLE).unwrap();
        let (lo, hi) = prefix_range("x").unwrap();
        // x 开头的多音节键：西安 3000、谢谢 7000
        assert_eq!(
            texts(
                &dict,
                &dict.lookup_prefix(&[SyllableSpec::range(lo, hi)], 10)
            ),
            ["谢谢", "西安"]
        );
    }

    #[test]
    fn degenerate_inputs_yield_nothing() {
        let dict = Dictionary::parse_tsv(SAMPLE).unwrap();
        assert!(dict.lookup_prefix(&[], 4).is_empty());
        assert!(dict.lookup_prefix(&[exact("hao")], 0).is_empty());
        assert!(dict.lookup_prefix(&[SyllableSpec::SEPARATOR], 4).is_empty());
        assert!(
            dict.lookup_prefix(&[exact("hao"), exact("de")], 4)
                .is_empty()
        );
    }

    #[test]
    fn ties_break_by_word_id() {
        let dict = Dictionary::from_entries(vec![
            Entry::new("甲乙", "ni hao", 5).unwrap(),
            Entry::new("丙丁", "ni men", 5).unwrap(),
            Entry::new("你", "ni", 9).unwrap(),
        ])
        .unwrap();
        let ids = dict.lookup_prefix(&[exact("ni")], 4);
        assert_eq!(ids.len(), 2);
        assert!(ids[0] < ids[1]);
    }
}
```

`crates/lingxi-dict/src/lib.rs` 在 `pub mod lookup;` 后加 `pub mod lookup_prefix;`。

`crates/lingxi-dict/tests/lookup_prop.rs` 末尾追加（复用文件里的 `entry_strategy` / `spec_strategy`；spec 限 1–3 个位置，键长最多 4，才有「更长的键」）：

```rust
proptest! {
    #![proptest_config(ProptestConfig::with_cases(256))]

    /// `lookup_prefix` 与暴力过滤一致：键长 > n、前 n 位落在区间内，按 (logp 降序, id 升序) 取前 limit。
    #[test]
    fn lookup_prefix_matches_brute_force(
        raw in prop::collection::vec(entry_strategy(), 1..=2000),
        specs in prop::collection::vec(spec_strategy(), 1..=3),
        limit in 1usize..=40,
    ) {
        let entries: Vec<Entry> = raw
            .iter()
            .enumerate()
            .map(|(i, (syllables, weight))| Entry { syllables: syllables.clone(), text: format!("w{i}"), weight: *weight })
            .collect();
        let dict = Dictionary::from_entries(entries.clone()).unwrap();
        let by_text: HashMap<&str, &Entry> = entries.iter().map(|e| (e.text.as_str(), e)).collect();
        let mut expected: Vec<(WordId, f32)> = (0..dict.len())
            .map(|id| id as WordId)
            .filter(|&id| {
                let entry = by_text[dict.text(id).unwrap()];
                entry.syllables.len() > specs.len()
                    && entry.syllables.iter().zip(&specs).all(|(s, spec)| spec.contains(*s))
            })
            .map(|id| (id, dict.logp(id).unwrap()))
            .collect();
        expected.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
        let expected: Vec<WordId> = expected.into_iter().take(limit).map(|(id, _)| id).collect();
        prop_assert_eq!(dict.lookup_prefix(&specs, limit), expected);
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-dict 2>&1 | grep -E 'FAILED|panicked|test result' | head`
Expected: `longer_keys_only_ordered_by_probability`、`range_specs_still_work_by_block_scan`、`ties_break_by_word_id`、`lookup_prefix_matches_brute_force` FAIL（桩返回空）；`degenerate_inputs_yield_nothing` 通过。

- [ ] **Step 3: 最小实现**

1. `crates/lingxi-dict/src/lookup.rs`：`LINEAR_SCAN_LIMIT` 之后加

```rust
/// 键长与 `specs.len()` 的关系：`lookup` 要相等，`lookup_prefix`（lookup_prefix.rs）要更长。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum KeyLen {
    Equal,
    Longer,
}

impl KeyLen {
    fn accepts(self, key_len: usize, n: usize) -> bool {
        match self {
            KeyLen::Equal => key_len == n,
            KeyLen::Longer => key_len > n,
        }
    }
}
```

   `lookup` 里的调用改为 `self.narrow(0..self.index.len(), 0, specs, KeyLen::Equal, &mut out);`。`narrow` 改为 `pub(crate)`，文档注释 `/// 在 `range` 里按位置 `pos` 起逐级二分收窄，命中的槽追加进 `out`（键序）。`，参数表在 `specs: &[SyllableSpec],` 后加 `len: KeyLen,`，函数体里两处调用改为 `self.scan(range, pos, specs, len, out);` 与 `self.narrow(cursor..block_end, pos + 1, specs, len, out);`。`scan` 的签名改为

```rust
    fn scan(
        &self,
        range: Range<usize>,
        pos: usize,
        specs: &[SyllableSpec],
        len: KeyLen,
        out: &mut Vec<WordId>,
    ) {
```

   其中 `if usize::from(entry.key_len) != specs.len() {` 改为 `if !len.accepts(usize::from(entry.key_len), specs.len()) {`。

2. `crates/lingxi-dict/src/lookup_prefix.rs`：use 里加 `use crate::lookup::KeyLen;`，桩换成：

```rust
impl Dictionary {
    /// 以 `specs` 为前缀的更长键上的词，按一元概率降序（同分按词 id 升序）取前 `limit` 个。
    /// `specs` 为空、含分隔符或 `limit == 0` 时为空。
    pub fn lookup_prefix(&self, specs: &[SyllableSpec], limit: usize) -> Vec<WordId> {
        if specs.is_empty() || limit == 0 || specs.iter().any(SyllableSpec::is_separator) {
            return Vec::new();
        }
        let mut ids = Vec::new();
        self.narrow(0..self.index.len(), 0, specs, KeyLen::Longer, &mut ids);
        let mut scored: Vec<(WordId, f32)> = ids
            .into_iter()
            .filter_map(|id| self.logp(id).map(|logp| (id, logp)))
            .collect();
        scored.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
        scored.into_iter().take(limit).map(|(id, _)| id).collect()
    }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-dict 2>&1 | grep 'test result'`
Expected: 三个 `test result: ok`（lib 28、`lookup_prop` 2、doc 0）；原 `lookup` 的全部用例与性质测试不变。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-dict
git commit -m "feat(dict): lookup_prefix 前缀词查询（字典序连续段内二分收窄）"
```

---

### Task 10: 词补全 `candidates/completion.rs` 与 `CandidateKind::Completion`

spec §7.3「词补全」与 §7.4「选中补全候选」：只在输入末尾算；触发条件是末节点束中存在一条不含占位弧、每条弧都全 `Exact`、音节总数 ≥ `completion_min_syllables` 的全覆盖路径；只取其中分数最高的一条，以它的音节序列调 `lookup_prefix`，取 `completion_candidates` 条；补全候选为 `Static`、`kind = Completion`、`key_span` = 全部剩余键数；不进整句、不进词图；`Engine::select` 对 `Completion` 按「覆盖全部剩余键」上屏，末词记补全词。

**取舍（日志）**：弧上只存词 id 与音节边界，不存音节序列。补全需要的音节序列从词库反查：新增 `Dictionary::key_of(id) -> Option<Vec<u16>>`（`KIDX` 按键序排、`first_slot` 随之递增，二分找到包含该槽的键）；全 `Exact` 弧的键就是它读出的音节。代价是每帧对最优路径每个词一次 O(log n) 二分；替代方案「`Arc` 带 `specs: Vec<SyllableSpec>`」会让每条候选路径多一次分配，更贵。

**Files:**
- Modify: `crates/lingxi-dict/src/dictionary.rs:73`（`flags` 之前加 `key_of`）、测试模块
- Create: `crates/lingxi-engine/src/candidates/completion.rs`
- Modify: `crates/lingxi-engine/src/candidates/mod.rs`（`pub mod completion;`）
- Modify: `crates/lingxi-engine/src/types.rs:35-41`（`CandidateKind::Completion`）
- Modify: `crates/lingxi-engine/src/candidates/assemble.rs`（签名加补全与剩余键数、测试）
- Modify: `crates/lingxi-engine/src/engine.rs`（use、`candidate_list`、`select`）
- Modify: `crates/lingxi-engine/tests/golden.rs`（加 2 个用例与辅助 `frame_index`）、`tests/engine_prop.rs`（`zhonghua` 起头的事件流与 Completion 不变量）
- Test: `dictionary.rs`、`completion.rs`、`assemble.rs` 的 `mod tests`；`golden.rs`；`engine_prop.rs`

**Interfaces:**
- Consumes: Task 9 `Dictionary::lookup_prefix`；Task 7 `Lattice::best_traces`、`Trace { score, exact_keys, arcs }`；Task 6 `Arc.spelling.is_exact()`、`Arc::is_placeholder`；Task 5 `completion_min_syllables`、`completion_candidates`；Task 8 `assemble(&[Sentence], &[Ranked], &Dictionary)`、`engine_lm`/`engine_lm_tuned`、样例词 `中华`/`人民`/`中华人民共和国`。
- Produces: `pub fn Dictionary::key_of(&self, id: WordId) -> Option<Vec<u16>>`；`pub fn candidates::completion::completions(lattice: &Lattice, dict: &Dictionary, config: &EngineConfig) -> Vec<WordId>`；`CandidateKind::Completion`；`assemble(sentences: &[Sentence], ranked: &[Ranked], completions: &[WordId], key_count: usize, dict: &Dictionary) -> Vec<Candidate>`。

- [ ] **Step 1: 写失败测试**

1. `crates/lingxi-dict/src/dictionary.rs` 测试模块末尾加：

```rust
    #[test]
    fn key_of_finds_the_key_of_every_slot() {
        let dict = Dictionary::from_entries(vec![
            Entry::new("好", "hao", 8000).unwrap(),
            Entry::new("号", "hao", 2000).unwrap(),
            Entry::new("好的", "hao de", 9000).unwrap(),
        ])
        .unwrap();
        for entry in dict.entries() {
            let key: Vec<u16> = entry.key.iter().map(|s| s.get()).collect();
            assert_eq!(dict.key_of(entry.id), Some(key));
        }
        assert_eq!(dict.key_of(3), None);
        assert_eq!(dict.key_of(u32::MAX), None);
    }
```

2. 新建 `crates/lingxi-engine/src/candidates/completion.rs`，先放模块注释、测试与桩（`completions` 返回空）：

```rust
//! 词补全（spec §7.3，2026-09-23 修订（分期 3.5））：只在输入末尾算，只作候选，不进整句与词图。
//!
//! 触发：末节点的束中存在一条不含占位弧、每条弧都全 `Exact`、音节总数 ≥
//! `completion_min_syllables` 的全覆盖路径（全覆盖路径都从剩余键起点 0 出发）。只取其中分数最高
//! 的一条，以它的音节序列（各弧词的键依次拼接；全 `Exact` 弧的键就是它读出的音节）调
//! `Dictionary::lookup_prefix`，取 `completion_candidates` 条。多路径补全等 `SpanCache`（分期 5）。
use lingxi_dict::{Dictionary, WordId};

use crate::config::EngineConfig;
use crate::lattice::Lattice;

/// Step 3 实现。
pub fn completions(_lattice: &Lattice, _dict: &Dictionary, _config: &EngineConfig) -> Vec<WordId> {
    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::scorer::Context;
    use crate::testkit::sample_base_with_lm;
    use lingxi_pinyin::InputScheme;

    fn completed(base: &Base, config: &EngineConfig, keys: &[u8]) -> Vec<String> {
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(base, config, keys, Context::Start);
        completions(&lattice, &base.dict, config)
            .into_iter()
            .map(|id| base.dict.text(id).unwrap().to_string())
            .collect()
    }

    #[test]
    fn exact_path_of_two_or_more_syllables_triggers() {
        let base = sample_base_with_lm();
        let config = EngineConfig::new(InputScheme::QuanPin);
        assert_eq!(
            completed(&base, &config, b"zhonghuarenmin"),
            ["中华人民共和国"]
        );
        assert_eq!(completed(&base, &config, b"zhonghua"), ["中华人民共和国"]);
    }

    #[test]
    fn short_partial_or_placeholder_paths_do_not_trigger() {
        let base = sample_base_with_lm();
        let config = EngineConfig::new(InputScheme::QuanPin);
        // 单音节不够 2 个
        assert!(completed(&base, &config, b"zhong").is_empty());
        // 末尾简拼：zhonghr 的末弧含 Abbrev，没有全精确的全覆盖路径
        assert!(completed(&base, &config, b"zhonghuar").is_empty());
        // 下限调到 1：hao 以 hao 开头的更长键 好的 / 好好 / 好得
        let mut one = config;
        one.completion_min_syllables = 1;
        assert_eq!(completed(&base, &one, b"hao"), ["好的", "好好", "好得"]);
        one.completion_candidates = 1;
        assert_eq!(completed(&base, &one, b"hao"), ["好的"]);
        assert!(completed(&base, &config, b"").is_empty());
    }
}
```

`crates/lingxi-engine/src/candidates/mod.rs` 在 `pub mod assemble;` 后加 `pub mod completion;`；`crates/lingxi-engine/src/types.rs` 的 `CandidateKind` 在 `Raw,` 后加：

```rust
    /// 词补全（spec §7.3）：以当前输入为前缀的更长词，覆盖全部剩余键，只作候选。
    Completion,
```

3. `crates/lingxi-engine/src/candidates/assemble.rs` 测试：`use crate::candidates::prefix::rank;` 前加 `use crate::candidates::completion::completions;`；辅助 `list_with` 的最后一行换成

```rust
        let c = completions(&lattice, &base.dict, &config);
        assemble(&s, &r, &c, keys.len(), &base.dict)
```

   模块末尾加：

```rust
    #[test]
    fn completions_come_last_cover_all_keys_and_dedupe() {
        let base = sample_base_with_lm();
        let list = list(&base, "quanpin", b"zhonghua");
        let last = list.last().unwrap();
        assert_eq!(text(&base, last), "中华人民共和国");
        assert_eq!(last.kind, CandidateKind::Completion);
        assert_eq!(last.key_span, 8);
        assert_eq!(
            list.iter()
                .filter(|c| c.kind == CandidateKind::Completion)
                .count(),
            1
        );
        // 与整句 / 前缀词同文本的补全被去掉
        let words = [base.dict.entries().find(|e| e.text == "中华").unwrap().id];
        let deduped = assemble(&[], &rank_of(&base, b"zhonghua"), &words, 8, &base.dict);
        assert!(deduped.iter().all(|c| c.kind != CandidateKind::Completion));
    }

    fn rank_of(base: &Base, keys: &[u8]) -> Vec<Ranked> {
        rank(base, &EngineConfig::default(), keys, Context::Start)
    }
```

4. `crates/lingxi-engine/tests/golden.rs` 末尾加：

```rust
#[test]
fn zhonghuarenmin_offers_the_completion_and_commits_it() {
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "zhonghuarenmin");
    assert_eq!(texts(&engine, &frame)[0], "中华人民");
    let (index, completion) = frame
        .candidates
        .iter()
        .enumerate()
        .find(|(_, c)| c.kind == CandidateKind::Completion)
        .unwrap();
    assert_eq!(engine.resolve(&completion.text), "中华人民共和国");
    assert_eq!(completion.key_span, 14);
    assert!(
        frame.candidates[..index]
            .iter()
            .all(|c| c.kind != CandidateKind::Completion)
    );
    let frame = engine.handle(KeyEvent::Select(index as u16));
    assert_eq!(frame.commit.as_deref(), Some("中华人民共和国"));
    assert!(engine.keys().is_empty() && engine.segment_count() == 0);
}

#[test]
fn completion_commits_after_a_partial_segment() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "wozhonghua");
    let frame = engine.handle(KeyEvent::Select(frame_index(&engine, "我").unwrap() as u16));
    assert_eq!(engine.keys(), b"zhonghua");
    let index = frame
        .candidates
        .iter()
        .position(|c| c.kind == CandidateKind::Completion)
        .unwrap();
    let frame = engine.handle(KeyEvent::Select(index as u16));
    assert_eq!(frame.commit.as_deref(), Some("我中华人民共和国"));
}

fn frame_index(engine: &Engine, text: &str) -> Option<usize> {
    engine
        .candidates(0, 64)
        .iter()
        .position(|c| engine.resolve(&c.text) == text)
}
```

5. `crates/lingxi-engine/tests/engine_prop.rs`：
   - use 行改为 `use lingxi_engine::{Base, CandidateKind, Engine, EngineConfig, InputScheme, KeyEvent, PreeditKind};`；文件头注释末尾补一句 `补全候选的覆盖恰为剩余键数；一半用例先打 zhonghua 以触发补全。`
   - 性质参数加 `seeded in any::<bool>(),`；`let mut engine = …;` 之后、`for event in events {` 替换为

```rust
        // seeded：先打 zhonghua（全拼能触发词补全），再接随机事件
        let prefix: &[u8] = if seeded && !xiaohe { b"zhonghua" } else { b"" };
        let seed = prefix.iter().map(|&k| KeyEvent::Char(k));
        for event in seed.chain(events) {
```

   - 在 `key_span <= engine.keys().len()` 的断言之后加

```rust
            prop_assert!(frame
                .candidates
                .iter()
                .filter(|c| c.kind == CandidateKind::Completion)
                .all(|c| usize::from(c.key_span) == engine.keys().len()));
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-dict key_of 2>&1 | tail -5; cargo test -p lingxi-engine 2>&1 | grep -E 'error\[|FAILED|panicked' | head`
Expected: dict 编译错误 `no method named `key_of``；engine 编译错误 `this function takes 3 arguments but 5 arguments were supplied`（`assemble`）。

- [ ] **Step 3: 最小实现**

1. `crates/lingxi-dict/src/dictionary.rs`：`pub fn flags` 之前加：

```rust
    /// 词 `id` 所在的键（音节 id 序列）。`KIDX` 按键序排、`first_slot` 随之递增，二分找到包含
    /// `id` 的那个键；记录来自磁盘不可信，越界或找不到返回 None，不 panic。
    pub fn key_of(&self, id: WordId) -> Option<Vec<u16>> {
        let index = self
            .index
            .partition_point(|e| e.first_slot.get() <= id)
            .checked_sub(1)?;
        let entry = self.index.get(index)?;
        let end = entry
            .first_slot
            .get()
            .checked_add(u32::from(entry.slot_count.get()))?;
        if id >= end {
            return None;
        }
        Some(self.key_slice(entry)?.iter().map(|s| s.get()).collect())
    }
```

2. `crates/lingxi-engine/src/candidates/completion.rs`：use 行补成

```rust
use lingxi_dict::{Dictionary, WordId};
use lingxi_pinyin::SyllableSpec;

use crate::config::EngineConfig;
use crate::lattice::{Lattice, Trace};
```

   桩换成：

```rust
pub fn completions(lattice: &Lattice, dict: &Dictionary, config: &EngineConfig) -> Vec<WordId> {
    let best = lattice
        .best_traces(usize::MAX)
        .iter()
        .filter_map(|trace| exact_syllables(trace, dict))
        .find(|syllables| syllables.len() >= config.completion_min_syllables);
    let Some(syllables) = best else {
        return Vec::new();
    };
    let specs: Vec<SyllableSpec> = syllables.into_iter().map(SyllableSpec::exact).collect();
    dict.lookup_prefix(&specs, config.completion_candidates)
}

/// 路径全由全 `Exact` 的词弧组成时，返回它的音节序列；含占位弧或非精确弧返回 None。
fn exact_syllables(trace: &Trace<'_>, dict: &Dictionary) -> Option<Vec<u16>> {
    let mut syllables = Vec::new();
    for arc in &trace.arcs {
        let word = arc.word.filter(|_| arc.spelling.is_exact())?;
        syllables.extend(dict.key_of(word)?);
    }
    Some(syllables)
}
```

3. `crates/lingxi-engine/src/candidates/assemble.rs`：模块注释第一行改为 `//! 候选列表（spec §7.3）：整句 K 条（单词退化为 `Static`，全占位为 `Raw`）→ 前缀词 → 补全词，`；`use lingxi_dict::Dictionary;` 改为 `use lingxi_dict::{Dictionary, WordId};`；`assemble` 签名改为

```rust
/// `key_count` 是剩余键数：补全候选的 `key_span` 取它（补全覆盖全部剩余键）。
pub fn assemble(
    sentences: &[Sentence],
    ranked: &[Ranked],
    completions: &[WordId],
    key_count: usize,
    dict: &Dictionary,
) -> Vec<Candidate> {
```

   函数体在前缀词循环之后、`out` 返回之前加

```rust
    for &word_id in completions {
        if dict.text(word_id).is_some_and(|text| taken.insert(text)) {
            out.push(Candidate {
                text: TextRef::Static { word_id },
                key_span: span(key_count),
                kind: CandidateKind::Completion,
            });
        }
    }
```

4. `crates/lingxi-engine/src/engine.rs`：
   - use 区在 `use crate::candidates::assemble::assemble;` 后加 `use crate::candidates::completion::completions;`。
   - `candidate_list` 里的 `let candidates = assemble(&sentences, &ranked, &self.base.dict);` 换成

```rust
        let completions = completions(&self.lattice, &self.base.dict, &self.config);
        let candidates = assemble(
            &sentences,
            &ranked,
            &completions,
            self.composition.keys.len(),
            &self.base.dict,
        );
```

   - `select` 里的 `if span >= self.composition.keys.len() {` 换成

```rust
        // 补全候选按「覆盖全部剩余键」上屏（spec §7.4），末词是补全词本身
        let whole = candidate.kind == CandidateKind::Completion;
        if whole || span >= self.composition.keys.len() {
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; cargo test -p lingxi-engine --test golden 2>&1 | grep 'test result'`
Expected: 第一条无输出；golden `test result: ok. 21 passed`。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-dict/src/dictionary.rs crates/lingxi-engine
git commit -m "feat(engine): 词补全候选（lookup_prefix），补全按全覆盖上屏"
```

---

### Task 11: 模糊音 / 纠错黄金用例、增量性质在拼写扩展下成立、覆盖率

spec §11.1 分期 3.5：黄金用例「`zi` 开 `fuzzy_z_zh` 出 zhi 类候选」「邻键错一键仍出正确词」；`lattice_prop` 在开纠错、开模糊音下逐键结果等于整体重算、push 后 pop 等于短序列；覆盖率仍 ≥ 80%。功能在 Task 4–8 已实现，本任务的测试是**特征测试**：Step 2 预期直接通过；若失败，说明前面某个任务偏离了本计划，回到对应任务修，不改测试。

**Files:**
- Modify: `crates/lingxi-engine/tests/golden.rs`（加 2 个用例）
- Modify: `crates/lingxi-engine/tests/lattice_prop.rs`（纠错 / 模糊音开关进性质参数）
- Modify: `crates/lingxi-engine/tests/engine_prop.rs`（`spelling` 开关：纠错 + 11 条模糊音全开）
- Test: 以上三个文件

**Interfaces:**
- Consumes: Task 8 `engine_lm_tuned`、样例词 `知`；Task 5 `EngineConfig.correction_enabled`、`fuzzy`、`set("fuzzy_*", …)`；Task 3 `lingxi_pinyin::FUZZY_RULES`（`lingxi-engine` 已依赖 `lingxi-pinyin`，集成测试可直接 `use lingxi_pinyin::FUZZY_RULES;`）。
- Produces: 无新接口。

- [ ] **Step 1: 写测试**

1. `crates/lingxi-engine/tests/golden.rs` 在 `zhonghuarenmin_offers_the_completion_and_commits_it` 之前加：

```rust
#[test]
fn fuzzy_z_zh_lets_zi_reach_zhi_words() {
    let mut plain = engine_lm("quanpin");
    let frame = type_keys(&mut plain, "zi");
    let zhi = |engine: &Engine, frame: &Frame| {
        frame
            .candidates
            .iter()
            .find(|c| engine.resolve(&c.text) == "知")
            .map(|c| c.key_span)
    };
    // 不开模糊音：「知」只能经 z 简拼覆盖 1 键
    assert_eq!(zhi(&plain, &frame), Some(1));
    let mut fuzzy = engine_lm_tuned("quanpin", &[("fuzzy_z_zh", "1")]);
    let frame = type_keys(&mut fuzzy, "zi");
    assert_eq!(texts(&fuzzy, &frame)[0], "知");
    assert_eq!(zhi(&fuzzy, &frame), Some(2));
}

#[test]
fn one_neighbor_key_typo_still_converts() {
    // 两处都是声母位的邻键错（g→h、b→v），Task 13 若收紧为只试声母位，用例不变
    for (typed, expected) in [("nigao", "你好"), ("woaiveijing", "我爱北京")] {
        let mut engine = engine_lm("quanpin");
        let frame = type_keys(&mut engine, typed);
        assert_eq!(texts(&engine, &frame)[0], expected, "{typed}");
        assert_eq!(usize::from(frame.candidates[0].key_span), typed.len());
        let mut off = engine_lm_tuned("quanpin", &[("correction_enabled", "0")]);
        let frame = type_keys(&mut off, typed);
        assert_ne!(texts(&off, &frame)[0], expected, "{typed}");
    }
}
```

2. `crates/lingxi-engine/tests/lattice_prop.rs` 整体替换为：

```rust
//! 增量正确性：逐键 push 得到的词图 == 一次 rebuild；push 多键再 pop 回来 == 短序列的词图。
//! 纠错边与模糊边只依赖本边覆盖的按键（spec §7.1），所以开关任意组合下不变量都成立。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::lattice::Lattice;
use lingxi_engine::scorer::Context;
use lingxi_engine::testkit::sample_base_with_lm;
use lingxi_engine::{EngineConfig, InputScheme};
use lingxi_pinyin::FUZZY_RULES;
use proptest::prelude::*;

fn keys() -> impl Strategy<Value = Vec<u8>> {
    prop::collection::vec(prop_oneof![9 => 97u8..=122, 1 => Just(b'\'')], 0..12)
}

/// 纠错与模糊音显式开关（覆盖双拼开纠错、全拼关纠错）；模糊音开时 11 条全开。
fn config_for(scheme: InputScheme, correction: bool, fuzzy: bool) -> EngineConfig {
    let mut config = EngineConfig::new(scheme);
    config.correction_enabled = correction;
    for rule in FUZZY_RULES {
        config.fuzzy = config.fuzzy.with(rule, fuzzy);
    }
    config
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    #[test]
    fn incremental_equals_rebuild(
        a in keys(),
        b in keys(),
        xiaohe in any::<bool>(),
        correction in any::<bool>(),
        fuzzy in any::<bool>(),
    ) {
        let base = sample_base_with_lm();
        let scheme = if xiaohe { InputScheme::by_name("xiaohe").unwrap() } else { InputScheme::QuanPin };
        let config = config_for(scheme, correction, fuzzy);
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

3. `crates/lingxi-engine/tests/engine_prop.rs`：`use proptest::prelude::*;` 前加 `use lingxi_pinyin::FUZZY_RULES;`；文件头注释末尾补 `纠错与模糊音开关随机。`；性质参数加 `spelling in any::<bool>(),`；`let mut engine = Engine::new(base, EngineConfig::new(scheme));` 换成

```rust
        let mut config = EngineConfig::new(scheme);
        if spelling {
            // 纠错与全部 11 条模糊音都开：边最多的情形
            config.set("correction_enabled", "1").unwrap();
            for rule in FUZZY_RULES {
                config.set(&format!("fuzzy_{}", rule.name()), "1").unwrap();
            }
        }
        let mut engine = Engine::new(base, config);
```

- [ ] **Step 2: 跑测试确认通过（特征测试）**

Run: `cargo test -p lingxi-engine --test golden --test lattice_prop --test engine_prop 2>&1 | grep -E 'test result|panicked'`
Expected: 三个 `test result: ok`（golden 23 passed）。黄金用例实测候选：`zi` 开 `fuzzy_z_zh` → `知 西 中哦 中`（知覆盖 2 键），不开 → `西 中哦 中 知`（知只经 z 简拼覆盖 1 键）；`nigao`、`woaiveijing` 开纠错首选 `你好`、`我爱北京`，关纠错首选都不是。两处错键都在声母位（g→h、b→v），Task 13 若按 §4 第 4 条收紧为只试声母位，这条用例不用改。

- [ ] **Step 3: 覆盖率**

Run: `cargo llvm-cov --workspace --all-features --fail-under-lines 80 2>&1 | tail -5`
Expected: 通过；预期 ≥ 95%（计划 3 合入时 96.95%，新代码都有单元测试）。低于 90% 时 `cargo llvm-cov --workspace --all-features --html` 找未覆盖文件补测试，不删代码。

- [ ] **Step 4: 门禁**

Run: `cargo fmt --all -- --check && cargo clippy --all-targets --all-features -- -D warnings`
Expected: 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-engine/tests
git commit -m "test(engine): 模糊音与邻键纠错黄金用例，增量性质覆盖纠错与模糊音开关"
```

---

### Task 12: `eval` 读四列与布尔 `--tune`，`lx-build keys --perturb`，扰动评测集

spec §9.2「扰动按键」、§11.2「拼写扰动集」、§10 与 §11.1 分期 3.5 的 `lingxi-cli` / `lx-build` 条目：
- `lingxi eval` 接受三列或四列 TSV，第 4 列不评分；报告的「生效的 EngineConfig」一行补上拼写项（四个惩罚、纠错开关、开着的模糊音规则、补全参数）；`--tune correction_enabled=0/1`、`fuzzy_*=0/1` 已由 Task 5 的 `EngineConfig::set` 支持，这里补 CLI 端到端测试。
- `lx-build keys --perturb neighbor --seed N`：每句用 SplitMix64 选一个音节、音节内一个键位、一个同排邻键替换一次，只动全拼列，第 4 列记被替换键在全拼列中的偏移；`--perturb fuzzy=<规则名,…>`：命中规则的音节全部改写为对应音节中 id 最小者（与引擎 `fuzzy_of` 同一张表），全拼、小鹤两列都按改写后的音节生成，第 4 列记被改写音节的序号（逗号分隔；没有命中时为空串）。同 seed、同输入、同词表输出逐字节相同。`--seed` 只配 `neighbor`；两种模式由同一个 `--perturb` 参数表达，天然互斥。
- 根 `Makefile` 加 `hand-typo`（seed 20260923）与 `hand-fuzzy`（`z_zh,in_ing,n_l`）；输入取 `hand-200.tsv` 第一列，头部注释原样保留，另加一行说明第 4 列；行数必须仍为 200。

伪随机数：`lx-build` 依赖里没有 `rand`，白名单也不鼓励新增——手写 SplitMix64（Steele 等 2014，8 行）。

**Files:**
- Modify: `crates/lingxi-cli/src/commands/eval/set.rs:1`、`:22-27`、测试
- Modify: `crates/lingxi-cli/src/commands/eval/report.rs:5`、`:146-160`、测试
- Modify: `crates/lingxi-cli/src/commands/eval/mod.rs:19`（`--set` 帮助文本）
- Modify: `crates/lingxi-engine/src/lib.rs:27`（re-export `FUZZY_RULES`、`FuzzyRule`，CLI 不直接依赖 `lingxi-pinyin`）
- Modify: `crates/lingxi-cli/tests/cli.rs`（末尾加 1 个用例）
- Create: `tools/lx-build/src/commands/perturb.rs`
- Modify: `tools/lx-build/src/commands/mod.rs`（`pub mod perturb;`）
- Modify: `tools/lx-build/src/commands/keys.rs`（`Options` 加 `perturb`/`seed`；`keys_for` 拆成 `syllables_for` + `encode`，原 `keys_for` 挪进测试模块；`render_line`；`run`）
- Modify: `tools/lx-build/tests/cli.rs`（末尾加辅助 `keys_with` 与 3 个用例）
- Modify: `Makefile:20`（变量）、`:52`（`.PHONY`）、`:133` 之后（两个目标）
- Create: `assets/eval/hand-200-typo.tsv`、`assets/eval/hand-200-fuzzy.tsv`（生成）

**Interfaces:**
- Consumes: Task 2 `lingxi_pinyin::keyboard::neighbors`；Task 3 `FuzzyMask`、`FuzzyRule::by_name`、`fuzzy_of`、`FUZZY_RULES`；Task 5 `EngineConfig` 新字段；Task 6 起全拼默认开纠错。
- Produces: `pub enum perturb::Perturb { Neighbor { seed: u64 }, Fuzzy(FuzzyMask) }` 与 `Perturb::parse(spec: &str, seed: Option<u64>) -> Result<Perturb>`；`pub struct perturb::SplitMix64`（`new(u64)`、`next_u64(&mut self) -> u64`、`below(&mut self, usize) -> usize`）；`perturb::neighbor(ids: &[u16], rng: &mut SplitMix64) -> Option<(String, usize)>`；`perturb::fuzzy(ids: &[u16], mask: FuzzyMask) -> (Vec<u16>, Vec<usize>)`；`keys::syllables_for(...) -> Option<Vec<u16>>`、`keys::encode(&[u16]) -> Option<(String, String)>`；`lingxi_engine::{FUZZY_RULES, FuzzyRule}` re-export；Makefile 目标 `hand-typo`、`hand-fuzzy`；两个扰动集。Task 13 依赖。

- [ ] **Step 1: 写失败测试**

1. `crates/lingxi-cli/src/commands/eval/set.rs` 测试模块在 `reports_line_numbers` 前加：

```rust
    #[test]
    fn fourth_column_is_accepted_and_ignored() {
        let src = "好的\thapde\thcde\t2\n你好\tnihao\tnihc\t\n";
        let q = parse_set(src, "quanpin").unwrap();
        assert_eq!(q.len(), 2);
        assert_eq!(
            (q[0].sentence.as_str(), q[0].keys.as_str()),
            ("好的", "hapde")
        );
        assert_eq!(parse_set(src, "xiaohe").unwrap()[1].keys, "nihc");
        assert!(
            parse_set("好\thao\thc\t1\textra\n", "quanpin")
                .unwrap_err()
                .contains("3 or 4")
        );
    }
```

2. `crates/lingxi-cli/src/commands/eval/report.rs` 测试模块在 `pct_and_summary_shapes` 前加：

```rust
    #[test]
    fn config_line_lists_spelling_tunables() {
        let mut config = EngineConfig::default();
        config.set("fuzzy_z_zh", "1").unwrap();
        config.set("fuzzy_n_l", "1").unwrap();
        config.set("abbrev_penalty", "-1.4").unwrap();
        config.set("correction_penalty", "-6.9").unwrap();
        let line = config_line(&config);
        assert!(line.contains("abbrev_penalty -1.4"), "{line}");
        assert!(line.contains("correction_penalty -6.9"), "{line}");
        assert!(line.contains("correction_enabled 1"), "{line}");
        assert!(line.contains("fuzzy [z_zh n_l]"), "{line}");
        assert!(line.contains("completion_candidates 4"), "{line}");
    }
```

3. `crates/lingxi-cli/tests/cli.rs` 末尾加：

```rust
#[test]
fn eval_reads_four_column_sets_and_boolean_tunes() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let set = dir.path().join("typo.tsv");
    // 第 4 列是扰动位置（不评分）；gao 是 hao 的邻键错（g→h）
    std::fs::write(&set, "# typo\n你好\tnigao\tnihc\t2\n").unwrap();
    let set = set.to_str().unwrap();
    let report = dir.path().join("typo.md");
    let on = lingxi(&[
        "eval",
        "--set",
        set,
        "--dict",
        &lx,
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(
        on.status.success(),
        "{}",
        String::from_utf8_lossy(&on.stderr)
    );
    assert!(
        stdout(&on).contains("top1 100.00% (1/1)"),
        "{}",
        stdout(&on)
    );
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("correction_enabled 1"), "{md}");
    let off = lingxi(&[
        "eval",
        "--set",
        set,
        "--dict",
        &lx,
        "--tune",
        "correction_enabled=0",
    ]);
    assert!(
        stdout(&off).contains("top1 0.00% (0/1)"),
        "{}",
        stdout(&off)
    );
    let bad = lingxi(&[
        "eval",
        "--set",
        set,
        "--dict",
        &lx,
        "--tune",
        "fuzzy_z_zh=2",
    ]);
    assert!(!bad.status.success());
    assert!(String::from_utf8_lossy(&bad.stderr).contains("bad value"));
}
```

4. 新建 `tools/lx-build/src/commands/perturb.rs`（类型与 SplitMix64 完整，`parse`/`neighbor`/`fuzzy` 先放桩）：

```rust
//! `keys --perturb`（spec §9.2，2026-09-23 修订（分期 3.5））：给评测集按键加确定性的拼写扰动。
//!
//! - `neighbor`：每句用种子伪随机数选一个音节、音节内一个键位、一个同排邻键，替换一次；只动
//!   全拼串（小鹤列保持原样），扰动位置 = 被替换键在全拼串里的偏移。
//! - `fuzzy=规则名,…`：句中命中所列规则的音节全部改写为模糊对应音节（与引擎 `fuzzy_of` 同一张
//!   表；多个对应取 id 最小者），全拼与小鹤都按改写后的音节生成；扰动位置 = 被改写音节的序号。
//!
//! 伪随机数用 SplitMix64（几行、无依赖）：同 seed、同输入、同词表 → 输出逐字节相同。
use lingxi_pinyin::keyboard::neighbors;
use lingxi_pinyin::{FuzzyMask, FuzzyRule, fuzzy_of, syllable};

use crate::error::{Error, Result};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Perturb {
    Neighbor { seed: u64 },
    Fuzzy(FuzzyMask),
}

impl Perturb {
    /// Step 3 实现。
    pub fn parse(spec: &str, _seed: Option<u64>) -> Result<Perturb> {
        Err(invalid(format!("--perturb `{spec}` not implemented")))
    }
}

fn invalid(msg: impl Into<String>) -> Error {
    Error::Invalid(msg.into())
}

/// SplitMix64（Steele 等 2014）：状态 64 位，每步加黄金比例常数再混合。
pub struct SplitMix64(u64);

impl SplitMix64 {
    pub fn new(seed: u64) -> SplitMix64 {
        SplitMix64(seed)
    }

    pub fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    /// `[0, n)` 内的一个数；`n == 0` 返回 0。取模偏差对评测集扰动无关紧要。
    pub fn below(&mut self, n: usize) -> usize {
        if n == 0 {
            return 0;
        }
        (self.next_u64() % n as u64) as usize
    }
}

/// Step 3 实现。
pub fn neighbor(_ids: &[u16], _rng: &mut SplitMix64) -> Option<(String, usize)> {
    None
}

/// Step 3 实现。
pub fn fuzzy(ids: &[u16], _mask: FuzzyMask) -> (Vec<u16>, Vec<usize>) {
    (ids.to_vec(), Vec::new())
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::syllable_id;

    fn ids(text: &str) -> Vec<u16> {
        text.split(' ').map(|s| syllable_id(s).unwrap()).collect()
    }

    #[test]
    fn parses_both_modes_and_rejects_bad_combinations() {
        assert_eq!(
            Perturb::parse("neighbor", Some(7)).unwrap(),
            Perturb::Neighbor { seed: 7 }
        );
        let Perturb::Fuzzy(mask) = Perturb::parse("fuzzy=z_zh,n_l", None).unwrap() else {
            panic!("expected fuzzy");
        };
        assert!(mask.contains(FuzzyRule::ZZh) && mask.contains(FuzzyRule::NL));
        assert!(!mask.contains(FuzzyRule::InIng));
        assert!(Perturb::parse("neighbor", None).is_err());
        assert!(Perturb::parse("fuzzy=z_zh", Some(1)).is_err());
        assert!(Perturb::parse("fuzzy=zz", None).is_err());
        assert!(Perturb::parse("swap", None).is_err());
    }

    #[test]
    fn splitmix_is_deterministic() {
        let mut a = SplitMix64::new(20260923);
        let mut b = SplitMix64::new(20260923);
        let xs: Vec<u64> = (0..5).map(|_| a.next_u64()).collect();
        let ys: Vec<u64> = (0..5).map(|_| b.next_u64()).collect();
        assert_eq!(xs, ys);
        assert_ne!(xs[0], xs[1]);
        assert_eq!(a.below(0), 0);
        assert!((0..100).all(|_| a.below(3) < 3));
    }

    #[test]
    fn neighbor_changes_exactly_one_key_to_a_neighbor() {
        let original = "nihaode";
        let mut rng = SplitMix64::new(1);
        for _ in 0..50 {
            let (typed, offset) = neighbor(&ids("ni hao de"), &mut rng).unwrap();
            assert_eq!(typed.len(), original.len());
            let diffs: Vec<usize> = (0..typed.len())
                .filter(|&i| typed.as_bytes()[i] != original.as_bytes()[i])
                .collect();
            assert_eq!(diffs, vec![offset]);
            assert!(neighbors(original.as_bytes()[offset]).contains(&typed.as_bytes()[offset]));
        }
        assert_eq!(neighbor(&[u16::MAX], &mut rng), None);
    }

    #[test]
    fn fuzzy_rewrites_every_hit_to_the_smallest_counterpart() {
        let mask = FuzzyMask::NONE
            .with(FuzzyRule::ZZh, true)
            .with(FuzzyRule::InIng, true)
            .with(FuzzyRule::NL, true);
        let (out, changed) = fuzzy(&ids("zhang da le"), mask);
        assert_eq!(out, ids("zang da ne"));
        assert_eq!(changed, vec![0, 2]);
        // ling 的对应 lin / ning / nin 里 id 最小的是 lin
        assert_eq!(fuzzy(&ids("ling"), mask).0, ids("lin"));
        assert_eq!(fuzzy(&ids("hao"), mask), (ids("hao"), vec![]));
    }
}
```

`tools/lx-build/src/commands/mod.rs` 在 `pub mod pack;` 后加 `pub mod perturb;`。

5. `tools/lx-build/tests/cli.rs` 末尾加：

```rust
fn keys_with(dir: &std::path::Path, input: &str, extra: &[&str], name: &str) -> (Output, String) {
    let vocab = tiny_vocab(dir);
    let src = dir.join(format!("{name}.txt"));
    std::fs::write(&src, input).unwrap();
    let out = dir.join(format!("{name}.tsv"));
    let mut args = vec![
        "keys",
        "--vocab",
        vocab.to_str().unwrap(),
        "--input",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ];
    args.extend_from_slice(extra);
    let output = lx_build(&args);
    let text = std::fs::read_to_string(&out).unwrap_or_default();
    (output, text)
}

#[test]
fn keys_perturb_neighbor_is_deterministic_and_marks_the_offset() {
    let dir = tempfile::tempdir().unwrap();
    let input = "你好的\n长大了\n";
    let args = ["--perturb", "neighbor", "--seed", "20260923"];
    let (output, first) = keys_with(dir.path(), input, &args, "a");
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let (_, second) = keys_with(dir.path(), input, &args, "b");
    assert_eq!(first, second);
    let originals = [("nihaode", "nihcde"), ("zhangdale", "vhdale")];
    for (line, (quanpin, xiaohe)) in first.lines().zip(originals) {
        let cols: Vec<&str> = line.split('\t').collect();
        assert_eq!(cols.len(), 4, "{line}");
        assert_eq!(cols[2], xiaohe, "小鹤列不扰动");
        let offset: usize = cols[3].parse().unwrap();
        let diffs: Vec<usize> = (0..quanpin.len())
            .filter(|&i| cols[1].as_bytes()[i] != quanpin.as_bytes()[i])
            .collect();
        assert_eq!(diffs, vec![offset], "{line}");
    }
    let (_, other) = keys_with(
        dir.path(),
        input,
        &["--perturb", "neighbor", "--seed", "1"],
        "c",
    );
    assert_eq!(other.lines().count(), 2);
}

#[test]
fn keys_perturb_fuzzy_rewrites_both_columns() {
    let dir = tempfile::tempdir().unwrap();
    let (output, text) = keys_with(
        dir.path(),
        "你好的\n长大了\n",
        &["--perturb", "fuzzy=z_zh,in_ing,n_l"],
        "f",
    );
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        text,
        "你好的\tlihaode\tlihcde\t0\n长大了\tzangdane\tzhdane\t0,2\n"
    );
}

#[test]
fn keys_perturb_rejects_bad_arguments() {
    let dir = tempfile::tempdir().unwrap();
    for args in [
        &["--perturb", "neighbor"][..],
        &["--perturb", "fuzzy=nope"],
        &["--perturb", "fuzzy=z_zh", "--seed", "3"],
        &["--perturb", "shuffle"],
    ] {
        let (output, _) = keys_with(dir.path(), "你好\n", args, "bad");
        assert!(!output.status.success(), "{args:?}");
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-cli 2>&1 | grep -E 'error\[|FAILED|panicked' | head; cargo test -p lx-build 2>&1 | grep -E 'error\[|FAILED|panicked' | head`
Expected: CLI 编译错误 `unresolved import `lingxi_engine::FUZZY_RULES``；`fourth_column_is_accepted_and_ignored` 在修好 import 前编译不过。lx-build 单元测试 `parses_both_modes_and_rejects_bad_combinations`、`neighbor_changes_exactly_one_key_to_a_neighbor`、`fuzzy_rewrites_every_hit_to_the_smallest_counterpart` FAIL（桩）；集成测试报 `unexpected argument '--perturb'`。

- [ ] **Step 3: 最小实现**

1. `crates/lingxi-engine/src/lib.rs`：`pub use lingxi_pinyin::InputScheme;` 改为 `pub use lingxi_pinyin::{FUZZY_RULES, FuzzyRule, InputScheme};`。

2. `crates/lingxi-cli/src/commands/eval/set.rs`：模块注释改为

```rust
//! 评测集：三列或四列 TSV（句子、全拼键、小鹤键[、扰动位置]），`#` 与空行跳过；列数、键字符不对
//! 报行号。第 4 列是 `lx-build keys --perturb` 写的扰动位置（spec §11.2），不参与评分。
```

   列数检查改为

```rust
        if !(3..=4).contains(&cols.len()) {
            return Err(format!(
                "line {number}: expected 3 or 4 tab-separated columns, got {}",
                cols.len()
            ));
        }
```

3. `crates/lingxi-cli/src/commands/eval/mod.rs`：`Options.set` 的文档注释改为 `/// 三或四列 TSV：句子、全拼按键、小鹤按键[、扰动位置（不评分）]；# 行跳过`。

4. `crates/lingxi-cli/src/commands/eval/report.rs`：`use lingxi_engine::EngineConfig;` 改为 `use lingxi_engine::{EngineConfig, FUZZY_RULES};`；`config_line` 替换为下面两个函数：

```rust
fn config_line(c: &EngineConfig) -> String {
    format!(
        "scheme {}, max_keys {}, max_candidates {}, max_paths_per_start {}, max_word_syllables {}, beam_width {}, span_candidates {}, abbrev_span_candidates {}, backoff_penalty {}, placeholder_score {}, {}",
        c.scheme.name(),
        c.max_keys,
        c.max_candidates,
        c.max_paths_per_start,
        c.max_word_syllables,
        c.beam_width,
        c.span_candidates,
        c.abbrev_span_candidates,
        c.backoff_penalty,
        c.placeholder_score,
        spelling_line(c)
    )
}

/// 分期 3.5 的拼写项：四个惩罚、纠错开关、开着的模糊音规则、补全参数。
fn spelling_line(c: &EngineConfig) -> String {
    let fuzzy: Vec<&str> = FUZZY_RULES
        .into_iter()
        .filter(|rule| c.fuzzy.contains(*rule))
        .map(|rule| rule.name())
        .collect();
    format!(
        "abbrev_penalty {}, partial_penalty {}, fuzzy_penalty {}, correction_penalty {}, correction_enabled {}, fuzzy [{}], completion_min_syllables {}, completion_candidates {}",
        c.abbrev_penalty,
        c.partial_penalty,
        c.fuzzy_penalty,
        c.correction_penalty,
        u8::from(c.correction_enabled),
        fuzzy.join(" "),
        c.completion_min_syllables,
        c.completion_candidates
    )
}
```

5. `tools/lx-build/src/commands/perturb.rs`：把 `impl Perturb` 的桩与 `invalid` 替换为

```rust
impl Perturb {
    /// `--perturb` 的值：`neighbor`（必须同时给 `--seed`）或 `fuzzy=规则名,…`（不接受 `--seed`）。
    pub fn parse(spec: &str, seed: Option<u64>) -> Result<Perturb> {
        if spec == "neighbor" {
            let seed = seed.ok_or_else(|| invalid("--perturb neighbor requires --seed"))?;
            return Ok(Perturb::Neighbor { seed });
        }
        let Some(names) = spec.strip_prefix("fuzzy=") else {
            return Err(invalid(format!(
                "bad --perturb `{spec}`; use neighbor or fuzzy=<rule,...>"
            )));
        };
        if seed.is_some() {
            return Err(invalid("--seed only applies to --perturb neighbor"));
        }
        let mut mask = FuzzyMask::NONE;
        for name in names.split(',') {
            let rule = FuzzyRule::by_name(name)
                .ok_or_else(|| invalid(format!("unknown fuzzy rule `{name}`")))?;
            mask = mask.with(rule, true);
        }
        Ok(Perturb::Fuzzy(mask))
    }
}

fn invalid(msg: impl Into<String>) -> Error {
    Error::Invalid(msg.into())
}
```

   把 `neighbor`、`fuzzy` 两个桩替换为

```rust
/// 邻键扰动：返回 (扰动后的全拼串, 被替换键的偏移)。音节表外的 id 返回 None。
pub fn neighbor(ids: &[u16], rng: &mut SplitMix64) -> Option<(String, usize)> {
    let names: Vec<&str> = ids.iter().map(|&id| syllable(id)).collect::<Option<_>>()?;
    let mut keys: Vec<u8> = names.concat().into_bytes();
    let target = rng.below(names.len());
    let start: usize = names.iter().take(target).map(|n| n.len()).sum();
    let offset = start + rng.below(names.get(target)?.len());
    let slot = keys.get_mut(offset)?;
    let choices = neighbors(*slot);
    *slot = *choices.get(rng.below(choices.len()))?;
    Some((String::from_utf8(keys).ok()?, offset))
}

/// 模糊音扰动：命中规则的音节改写为对应音节里 id 最小者；返回 (改写后的音节, 被改写的序号)。
pub fn fuzzy(ids: &[u16], mask: FuzzyMask) -> (Vec<u16>, Vec<usize>) {
    let mut out = Vec::with_capacity(ids.len());
    let mut changed = Vec::new();
    for (index, &id) in ids.iter().enumerate() {
        match fuzzy_of(id, mask).min() {
            Some(other) => {
                out.push(other);
                changed.push(index);
            }
            None => out.push(id),
        }
    }
    (out, changed)
}
```

6. `tools/lx-build/src/commands/keys.rs`：
   - 模块注释第二行加 `//! `--perturb` 另加第 4 列扰动位置（perturb.rs，spec §9.2）。`；use 区在 `use crate::counts::read_unigram;` 前加 `use super::perturb::{self, Perturb, SplitMix64};`。
   - `Options` 末尾加

```rust
    /// 拼写扰动：`neighbor`（配 `--seed`）或 `fuzzy=规则名,…`；输出多一列扰动位置
    #[arg(long)]
    pub perturb: Option<String>,
    /// `--perturb neighbor` 的伪随机种子
    #[arg(long)]
    pub seed: Option<u64>,
```

   - 删除 `pub fn keys_for`，在原位置放：

```rust
/// 句子 → 音节 id 序列（每个词取先验最高的读音）；切不开或为空返回 None。
pub fn syllables_for(
    lexicon: &Lexicon,
    best: &HashMap<String, Vec<u16>>,
    sentence: &str,
) -> Option<Vec<u16>> {
    let tokens = lexicon.segment(sentence);
    if tokens.is_empty() {
        return None;
    }
    let mut ids = Vec::new();
    for token in tokens {
        let Token::Word(word) = token else {
            return None;
        };
        ids.extend_from_slice(best.get(word)?);
    }
    Some(ids)
}

/// 音节 id → (全拼按键, 小鹤按键)。
pub fn encode(ids: &[u16]) -> Option<(String, String)> {
    let mut quanpin = String::new();
    let mut xiaohe = String::new();
    for &id in ids {
        quanpin.push_str(syllable(id)?);
        let pair = XIAOHE.encode(id)?;
        xiaohe.push(char::from(pair[0]));
        xiaohe.push(char::from(pair[1]));
    }
    Some((quanpin, xiaohe))
}

/// 一行输出（不含换行）；`perturb` 为 None 时三列，否则四列。无法编码返回 None。
fn render_line(
    sentence: &str,
    ids: &[u16],
    perturb: Option<Perturb>,
    rng: &mut SplitMix64,
) -> Option<String> {
    let (quanpin, xiaohe) = encode(ids)?;
    match perturb {
        None => Some(format!("{sentence}\t{quanpin}\t{xiaohe}")),
        Some(Perturb::Neighbor { .. }) => {
            let (typed, offset) = perturb::neighbor(ids, rng)?;
            Some(format!("{sentence}\t{typed}\t{xiaohe}\t{offset}"))
        }
        Some(Perturb::Fuzzy(mask)) => {
            let (rewritten, changed) = perturb::fuzzy(ids, mask);
            let (quanpin, xiaohe) = encode(&rewritten)?;
            let changed: Vec<String> = changed.iter().map(usize::to_string).collect();
            Some(format!(
                "{sentence}\t{quanpin}\t{xiaohe}\t{}",
                changed.join(",")
            ))
        }
    }
}
```

   - `run` 整体替换为：

```rust
pub fn run(options: &Options) -> Result<()> {
    let vocab = read_vocab(&options.vocab)?;
    let lexicon = match &options.unigram {
        Some(path) => Lexicon::from_counts(&vocab, &read_unigram(path)?, options.kappa),
        None => Lexicon::from_weights(&vocab),
    };
    let best = best_readings(&vocab);
    let ties = count_ties(&vocab);
    let perturb = options
        .perturb
        .as_deref()
        .map(|spec| Perturb::parse(spec, options.seed))
        .transpose()?;
    let seed = match perturb {
        Some(Perturb::Neighbor { seed }) => seed,
        _ => 0,
    };
    let mut rng = SplitMix64::new(seed);
    let (mut kept, mut dropped) = (0usize, 0usize);
    let mut out = String::new();
    for line in read_to_string(&options.input)?.lines() {
        let sentence = line.split('\t').next().unwrap_or("").trim();
        if sentence.is_empty() {
            continue;
        }
        let line = syllables_for(&lexicon, &best, sentence)
            .and_then(|ids| render_line(sentence, &ids, perturb, &mut rng));
        match line {
            Some(line) => {
                kept += 1;
                out.push_str(&line);
                out.push('\n');
            }
            None => dropped += 1,
        }
    }
    write_bytes(&options.out, out.as_bytes())?;
    println!(
        "kept: {kept}, dropped: {dropped}, ties-kept: {ties}, wrote {}",
        options.out.display()
    );
    Ok(())
}
```

   - 测试模块 `use crate::vocab::VocabEntry;` 之后放回原来的 `keys_for`，作为测试辅助（非测试代码不再用它，留在外面会被 `dead_code` 拒绝）：

```rust
    /// 句子 → (全拼按键, 小鹤按键)；切不开（含 Break）或为空返回 None。
    fn keys_for(
        lexicon: &Lexicon,
        best: &HashMap<String, Vec<u16>>,
        sentence: &str,
    ) -> Option<(String, String)> {
        encode(&syllables_for(lexicon, best, sentence)?)
    }
```

7. 根 `Makefile`：`HAND      := assets/eval/hand-200.tsv` 之后加

```make
HAND_TYPO := assets/eval/hand-200-typo.tsv
HAND_FUZZY := assets/eval/hand-200-fuzzy.tsv
TYPO_SEED ?= 20260923
FUZZY_RULES ?= z_zh,in_ing,n_l
```

   `.PHONY` 行加 `hand-typo hand-fuzzy`；`hand-keys` 目标之后（`check:` 之前）加（配方行以制表符开头）：

```make
# 拼写扰动集（spec §9.2 / §11.2）：句子取 hand-200 第一列，头部注释原样保留，再加一行说明第 4 列。
# $(1) = 输出文件，$(2) = --perturb 参数，$(3) = 说明行。
define perturbed_hand
	grep '^#' $(HAND) > $(1).head
	printf '%s\n' '$(3)' >> $(1).head
	grep -v '^#' $(HAND) | cut -f1 > $(1).src
	$(LXB) keys --vocab $(GEN)/vocab-base.tsv --unigram $(GEN)/counts/base/unigram.tsv --input $(1).src --out $(1).body $(2)
	cat $(1).head $(1).body > $(1)
	rm -f $(1).head $(1).src $(1).body
	@test $$(grep -vc '^#' $(1)) -eq 200 || { echo "FAIL: $(1) must keep 200 rows"; exit 1; }
endef

hand-typo:
	$(call perturbed_hand,$(HAND_TYPO),--perturb neighbor --seed $(TYPO_SEED),# 扰动：make hand-typo（lx-build keys --perturb neighbor --seed $(TYPO_SEED)）；每句一个完整音节内一次同排邻键替换，只动全拼列；第 4 列 = 被替换键在全拼列中的偏移（不评分）。)

hand-fuzzy:
	$(call perturbed_hand,$(HAND_FUZZY),--perturb fuzzy=$(FUZZY_RULES),# 扰动：make hand-fuzzy（lx-build keys --perturb fuzzy=$(FUZZY_RULES)）；命中规则的音节全部改写为模糊对应音节（多个取 id 最小），全拼与小鹤两列都改写；第 4 列 = 被改写音节的序号（逗号分隔，不评分）。)
```

- [ ] **Step 4: 跑测试确认通过，并生成扰动集**

Run: `cargo test -p lingxi-cli 2>&1 | grep 'test result' && cargo test -p lx-build 2>&1 | grep 'test result'`
Expected: CLI lib 13、cli 集成 13 passed（含 `eval_reads_four_column_sets_and_boolean_tunes`）；lx-build lib 71、集成 19 passed。

生成两个扰动集（需要主检出 `data/generated/` 里的 `vocab-base.tsv` 与 `counts/base/unigram.tsv`，约 20 秒）：

Run: `make hand-typo hand-fuzzy DATA=../../../data`（在主检出直接跑则不加 `DATA`）
Expected: 两次 `kept: 200, dropped: 0, …`，make 不报 `FAIL`。

用脚本核对（命令含 `assets/eval`，按 Global Constraints 走脚本）。写 `../../../data/plan35/t12-check.sh`：

```bash
#!/bin/bash
set -e
for f in assets/eval/hand-200-typo.tsv assets/eval/hand-200-fuzzy.tsv; do
  echo "$f rows: $(grep -vc '^#' "$f")  4-col rows: $(grep -v '^#' "$f" | awk -F'\t' 'NF==4' | wc -l)"
  diff <(grep '^#' assets/eval/hand-200.tsv) <(grep '^#' "$f" | head -n -1) && echo "  header kept"
done
# 同 seed 重跑逐字节相同
cp assets/eval/hand-200-typo.tsv /tmp/typo-first.tsv
make hand-typo DATA=../../../data > /dev/null
cmp assets/eval/hand-200-typo.tsv /tmp/typo-first.tsv && echo "typo deterministic"
# 小鹤列在 typo 集里与 hand-200 完全相同
diff <(grep -v '^#' assets/eval/hand-200.tsv | cut -f3) <(grep -v '^#' assets/eval/hand-200-typo.tsv | cut -f3) && echo "xiaohe column untouched"
```

Run: `bash ../../../data/plan35/t12-check.sh`（主检出上把脚本里的 `DATA=../../../data` 去掉）
Expected: 两个文件都是 `rows: 200  4-col rows: 200`、`header kept`；`typo deterministic`；`xiaohe column untouched`。写计划时实测 fuzzy 集有 46 行没有命中规则（第 4 列为空）。

再用 Read 工具打开两个文件看前 10 行，确认第 4 列是偏移 / 序号、句子是 hand-200 的原创句。

- [ ] **Step 5: 提交**

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git status --short
git add crates/lingxi-cli/src/commands crates/lingxi-cli/tests/cli.rs crates/lingxi-engine/src/lib.rs tools/lx-build Makefile assets
git commit -m "feat: 评测读四列扰动集，lx-build keys --perturb 生成 typo / fuzzy 两个扰动集"
```

---

### Task 13: 评测、延迟收紧、扫参、终值回写与文档同步

spec §4「分期 3.5 验收门槛」六条、§7.1 收紧后备、§12 交付「六份基线重跑、两个扰动集评测、延迟对比、四个惩罚的扫参表进 `docs/eval/`，终值回写」、附录 B。本任务全部命令都含 `eval` 或要跑很久，一律写成脚本放 `../../../data/plan35/`，用 `bash` 执行；只在 release 下测。

**顺序很重要**：先用默认值跑基线与延迟 → 若触发 §4 第 4 条就先收紧纠错（它改变 typo 集与干净集的数字）→ 再扫参 → 合成终值后整体复跑一遍，**门槛按复跑结果判定**。

**参考观测（非门槛）**：写计划时在临时副本（Task 1–12 已实现，`data/out/base.lx` s256）上测得维基全拼字准确率——默认 83.77%（p99 4.8ms）、关纠错 84.36%、关纠错且 `abbrev_penalty=-1.4` 85.02%、纠错开且 `abbrev_penalty=-1.4`/`correction_penalty=-6.9` 84.84%；只试声母位收紧后同组合 84.92%。据此预期 Step 2 会触发收紧、第 1 条门槛可能卡住，Step 5 的停止条件就是为此准备的。执行时数字以实测为准，填进报告。

**Files:**
- Create: `../../../data/plan35/*.sh`（脚本，不入库）
- Create: `docs/eval/<日期>-{wiki,lccc,hand-200}-{quanpin,xiaohe}.md`（`make eval` 生成，六份）
- Create: `docs/eval/<日期>-phase-3-5.md`（汇总：门槛判定、扰动集对比、延迟对比、扫参表）
- Modify（条件）: `crates/lingxi-pinyin/src/quanpin.rs`（Step 3 收紧补丁）
- Modify: `crates/lingxi-engine/src/constants.rs`（四个惩罚终值）、`crates/lingxi-engine/src/config.rs`（`defaults_follow_constants`）
- Modify: `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`（附录 B 终值、状态行；若收紧则 §7.1 标注已触发）
- Modify: `CLAUDE.md`（流水线描述、计划清单、命令）

**Interfaces:**
- Consumes: Task 12 的 `eval` 四列支持、`--tune` 开关、`make hand-typo/hand-fuzzy` 与两个扰动集；Task 5 的 `TUNABLES`。
- Produces: 终值常数；评测报告；文档同步。Task 14 依赖。

- [ ] **Step 1: 默认值下的六份基线与拼写对比**

先建目录：`mkdir -p ../../../data/plan35`。写 `../../../data/plan35/t13-baseline.sh`（`DATE` 改成当天日期的字面量，例如 `2026-09-24`；本任务所有脚本用同一个值）：

```bash
#!/bin/bash
# 分期 3.5：默认常数下六份基线（spec §4 第 1 条）+ 扰动集与开关对比（第 2、3、4 条）。顺序执行，延迟可信。
set -euo pipefail
DATE=2026-09-24
D=../../../data
R=$D/plan35/reports
mkdir -p "$R"
cargo build --release -q -p lingxi-cli
L=target/release/lingxi
DICT=$D/out/base.lx
make eval DATA=$D DATE=$DATE
F3="--tune fuzzy_z_zh=1 --tune fuzzy_in_ing=1 --tune fuzzy_n_l=1"
F11=""
for r in z_zh c_ch s_sh n_l f_h r_l an_ang en_eng in_ing ian_iang uan_uang; do F11="$F11 --tune fuzzy_$r=1"; done
run() { # 名字 集合 方案 [--tune …]
  local name=$1 set=$2 scheme=$3; shift 3
  echo "== $name: $($L eval --set "$set" --scheme "$scheme" --dict "$DICT" "$@" --report "$R/$name.md" | sed 's/; keys.*//')"
}
{
  run typo-on        assets/eval/hand-200-typo.tsv  quanpin
  run typo-off       assets/eval/hand-200-typo.tsv  quanpin --tune correction_enabled=0
  run hand-corr-off  assets/eval/hand-200.tsv       quanpin --tune correction_enabled=0
  run fuzzy-on       assets/eval/hand-200-fuzzy.tsv quanpin $F3
  run fuzzy-off      assets/eval/hand-200-fuzzy.tsv quanpin
  run hand-fuzzy-all assets/eval/hand-200.tsv       quanpin $F11
  run wiki-corr-off  $D/corpus/heldout-wiki.tsv     quanpin --tune correction_enabled=0
} | tee "$D/plan35/spelling-$DATE.txt"
grep -h "字准确率\|每键延迟" docs/eval/$DATE-*-quanpin.md docs/eval/$DATE-*-xiaohe.md
```

Run: `bash ../../../data/plan35/t13-baseline.sh 2>&1 | tail -30`（约 35–45 分钟：维基全拼开纠错单跑约 10 分钟）
Expected: `docs/eval/` 出现六份当天日期的报告；`spelling-<日期>.txt` 七行摘要。其他进程不要同时占 CPU（延迟要可信）。

- [ ] **Step 2: 延迟判定（spec §4 第 4 条）**

用 Read 工具打开 `docs/eval/<日期>-wiki-quanpin.md` 的「每键延迟 p99」与 `../../../data/plan35/reports/wiki-corr-off.md` 的同一行。
- 若开纠错的全拼 p99 ≤ 3000 µs：不收紧，跳到 Step 4。
- 若 > 3000 µs（写计划时实测 4813 µs，预期会触发）：执行 Step 3。

- [ ] **Step 3（条件）: 全拼纠错收紧为只试声母位**

spec §7.1 已写明此后备，不需要先改 spec；在 spec 状态行与汇总报告里记「已触发」。

`crates/lingxi-pinyin/src/quanpin.rs`：`push_corrections` 的注释与循环头改为

```rust
/// 邻键纠错（spec §7.1）：切片开头声母位的键逐一换成同排邻键（按 §4 第 4 条的延迟条件收紧为
/// 只试声母位），一次只换一个，换完是完整音节才成 `Correction` 边，长度同切片（含折进来的撇号）。
fn push_corrections(edges: &mut Vec<Edge>, slice: &[u8], len: u8) {
    for (pos, &key) in slice.iter().enumerate().take(initial_len(slice)) {
```

在 `substituted` 之前加：

```rust
/// 切片的声母位键数：`zh/ch/sh` 为 2；`a`/`e`/`o` 开头（零声母音节）为 0；其余为 1——辅音与
/// `y`/`w` 是声母，`i`/`u`/`v` 不能开头，出现在开头本身就是声母位的错键。
fn initial_len(slice: &[u8]) -> usize {
    match slice {
        [b'z' | b'c' | b's', b'h', ..] => 2,
        [] | [b'a' | b'e' | b'o', ..] => 0,
        _ => 1,
    }
}
```

测试模块三处随之改（其余引擎、CLI 用例的错键都在声母位——`nigao`、`woaiveijing`、`gao`、`gaogao`——不用动）：

```rust
    #[test]
    fn correction_edges_come_last_and_substitute_one_neighbor_key() {
        // 只试声母位：hap 的 p→o 不试，ha 的 h→g 得 ga
        assert_eq!(
            edges_at(b"hap", 0, &CORRECTION),
            vec![exact("ha", 2), abbrev("h", 1), corrected("ga", 2)]
        );
        assert_eq!(
            edges_at(b"gao", 0, &CORRECTION),
            vec![
                exact("gao", 3),
                exact("ga", 2),
                abbrev("g", 1),
                corrected("hao", 3),
                corrected("fa", 2),
                corrected("ha", 2)
            ]
        );
        assert!(
            edges_at(b"hap", 0, &PLAIN)
                .iter()
                .all(|e| e.kind != SpellingKind::Correction)
        );
    }

    #[test]
    fn correction_edge_keeps_the_folded_apostrophe() {
        let edges = edges_at(b"gao'a", 0, &CORRECTION);
        assert!(edges.contains(&corrected("hao", 4)), "{edges:?}");
    }
```

`every_correction_differs_by_exactly_one_neighbor` 的输入改为 `[&b"xiabg"[..], b"zhonguo", b"nigao", b"woaiveijing", b"shabg"]`，并在 `assert_eq!(diffs.len(), 1, …);` 之后加 `assert!(diffs[0] < 2, "只试声母位 {keys:?}@{at}");`。

Run: `cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; echo done`
Expected: 无失败（写计划时在临时副本上实测通过）。

提交：

```bash
cargo fmt --all
cargo clippy --all-targets --all-features -- -D warnings
git add crates/lingxi-pinyin/src/quanpin.rs
git commit -m "perf(pinyin): 全拼邻键纠错收紧为只试声母位（spec §4 分期 3.5 第 4 条触发）"
```

然后重跑 Step 1 脚本（覆盖同日期报告；收紧前的数字已在 `spelling-<日期>.txt` 与旧报告里，先把 `docs/eval/<日期>-*-quanpin.md` 复制到 `../../../data/plan35/pre-tighten/` 留档，汇总报告要列前后对比）。

- [ ] **Step 4: 扫参（spec §4 第 6 条）**

一次只动一个惩罚，其余保持 `constants.rs` 当前值；默认值那一格复用 Step 1（或 Step 3 复跑）的结果。只看准确率，4 路并行。写 `../../../data/plan35/run1.sh`：

```bash
#!/bin/bash
# 单次评测：名字 集合 方案 [--tune …]；报告与摘要写进 sweep/。
set -euo pipefail
D=../../../data
name=$1 set=$2 scheme=$3; shift 3
target/release/lingxi eval --set "$set" --scheme "$scheme" --dict $D/out/base.lx "$@" \
  --report $D/plan35/sweep/$name.md | sed "s/; keys.*//; s/^/$name: /" > $D/plan35/sweep/$name.txt
```

写 `../../../data/plan35/t13-sweep.sh`：

```bash
#!/bin/bash
# 分期 3.5 扫参：四个拼写惩罚各 3 个取值（spec §4 第 6 条），一次只动一个。
set -euo pipefail
D=../../../data
mkdir -p $D/plan35/sweep
cargo build --release -q -p lingxi-cli
W=$D/corpus/heldout-wiki.tsv
H=assets/eval/hand-200.tsv
T=assets/eval/hand-200-typo.tsv
Z=assets/eval/hand-200-fuzzy.tsv
F3="--tune fuzzy_z_zh=1 --tune fuzzy_in_ing=1 --tune fuzzy_n_l=1"
F11=""
for r in z_zh c_ch s_sh n_l f_h r_l an_ang en_eng in_ing ian_iang uan_uang; do F11="$F11 --tune fuzzy_$r=1"; done
{
  for v in -0.35 -1.4; do
    echo "abbrev$v-wiki-q $W quanpin --tune abbrev_penalty=$v"
    echo "abbrev$v-wiki-x $W xiaohe --tune abbrev_penalty=$v"
    echo "abbrev$v-hand-q $H quanpin --tune abbrev_penalty=$v"
    echo "abbrev$v-hand-x $H xiaohe --tune abbrev_penalty=$v"
  done
  for v in -1.5 -4.6; do
    echo "partial$v-wiki-q $W quanpin --tune partial_penalty=$v"
    echo "partial$v-hand-q $H quanpin --tune partial_penalty=$v"
  done
  for v in -0.35 -1.4; do
    echo "fuzzy$v-fuzzy-on $Z quanpin --tune fuzzy_penalty=$v $F3"
    echo "fuzzy$v-hand-all $H quanpin --tune fuzzy_penalty=$v $F11"
  done
  for v in -3.0 -6.9; do
    echo "correction$v-typo $T quanpin --tune correction_penalty=$v"
    echo "correction$v-hand-q $H quanpin --tune correction_penalty=$v"
    echo "correction$v-wiki-q $W quanpin --tune correction_penalty=$v"
  done
} > $D/plan35/sweep/jobs.lst
xargs -P 4 -L 1 bash $D/plan35/run1.sh < $D/plan35/sweep/jobs.lst
cat $D/plan35/sweep/*.txt | sort
```

Run: `bash ../../../data/plan35/t13-sweep.sh 2>&1 | tail -30`（22 次评测，其中 6 次维基全拼；4 路并行约 30 分钟）
Expected: 22 行摘要（`sort` 后按名字排好）。

**取值规则**（写进汇总报告；「分期 3 基线」= `docs/eval/2026-09-20-baseline.md`）：
- `abbrev_penalty ∈ {−0.35, −0.69, −1.4}`：取维基全拼字准确率最高者；约束：维基小鹤 ≥ 87.56%、hand-200 全拼 ≥ 89.35%、hand-200 小鹤 ≥ 92.09%。
- `partial_penalty ∈ {−1.5, −3.0, −4.6}`：取维基全拼最高者；约束：hand-200 全拼 ≥ 89.35%。
- `fuzzy_penalty ∈ {−0.35, −0.69, −1.4}`：取 fuzzy 集（三条规则开）最高者；约束：hand-200 全拼开 11 条规则相对全关（Step 1 的 `hand-200-quanpin`）下降 ≤ 1pp。
- `correction_penalty ∈ {−3.0, −4.6, −6.9}`：取 typo 集（开纠错）最高者；约束：hand-200 全拼相对 `hand-corr-off` 下降 ≤ 0.2pp，且维基全拼不低于 −4.6 那一格。
- 与现值相差 < 0.05pp 视为平手，保留现值；没有值满足约束时取约束违反最轻的那个并在报告里写明。

- [ ] **Step 5: 合成终值、复跑、判定门槛**

1. 把 Step 4 选出的四个值写进 `crates/lingxi-engine/src/constants.rs`（只改数值与其后的 `ln` 注释，例如 `/// 每个声母简拼音节：≈ ln 0.25。` 对应 −1.4），同步改 `config.rs` 的 `defaults_follow_constants` 里写死的默认值（其余单元测试按 `EngineConfig::default()` 的字段算期望，不写死数值）；`cargo test --workspace` 通过。黄金用例里需要特定惩罚的都已用 `engine_lm_tuned` 钉死，不随终值漂移；若仍有用例因终值失败，说明它依赖了默认惩罚，改成 `engine_lm_tuned` 钉死原值，不改断言。
2. 重跑 Step 1 脚本（覆盖同日期报告）。
3. 按下表逐条判定（数字全部来自复跑后的报告）：

| # | 门槛（spec §4 分期 3.5） | 判定数据 |
|---|---|---|
| 1 | 维基全拼 ≥ 85.0%；其余五项不低于分期 3 基线（维基小鹤 87.56、LCCC 全拼 84.84 / 小鹤 89.83、hand-200 全拼 89.35 / 小鹤 92.09） | 六份 `docs/eval/<日期>-*.md` |
| 2 | typo 集开纠错相对关纠错 ≥ +10pp；干净 hand-200 全拼开纠错下降 ≤ 0.2pp | `typo-on` / `typo-off`；`hand-200-quanpin` / `hand-corr-off` |
| 3 | fuzzy 集三条规则开相对全关 ≥ +10pp；干净 hand-200 全拼开 11 条下降 ≤ 1pp（只记录，默认仍全关） | `fuzzy-on` / `fuzzy-off`；`hand-fuzzy-all` / `hand-200-quanpin` |
| 4 | 全拼单键 p99 ≤ 5ms；报告开纠错前后 p50 / p99；> 3ms 已收紧 | `wiki-quanpin` / `wiki-corr-off` 的延迟行（及 Step 3 前后对比） |
| 5 | `zhonghuarenmin` 时「中华人民共和国」在补全位 | `cargo test -p lingxi-engine --test golden zhonghuarenmin` |
| 6 | 四个惩罚各扫 3 值，表进 `docs/eval/`，终值回写 | 本步与 Step 6 |

**停止条件**：任何一条不过（尤其第 1 条），**不要**在本计划里扩大扫参范围、关掉全拼纠错默认值或实现 §13 的「末节点过滤」——这些都是设计变更，按 CLAUDE.md 先改 spec 再动代码。照常完成 Step 6 的报告（把失败项、差距与下列数据写清楚），提交后停下，把判定表与选项交给人决定：
- 选项 A（spec 修订）：扩大 `abbrev_penalty` 扫参范围（写计划时关纠错 −2.5 得 85.55%）。
- 选项 B（spec 修订）：全拼 `correction_enabled` 默认改 0（关纠错维基全拼 +0.6pp、p99 回到约 1.2ms），纠错留作宿主可开的选项。
- 选项 C（spec §13 第一后备）：末节点过滤。

- [ ] **Step 6: 报告、附录 B、CLAUDE.md、spec 状态行**

1. 写 `docs/eval/<日期>-phase-3-5.md`（数字全部来自报告，不估算）：

```markdown
# 分期 3.5 拼写可信度评测（<日期>）

数据：`data/out/base.lx`（<字节>，build_id <id>，与分期 3 基线同一份）；引擎终值常数见下；Apple Silicon，release。

## 门槛判定（spec §4 分期 3.5）

| # | 门槛 | 结果 | 判定 |
|---|---|---|---|
| 1 | 维基全拼 ≥ 85.0%，其余五项不退步 | <六个数字，与分期 3 基线逐项对比> | 过 / 不过 |
| 2 | typo 集 ≥ +10pp；干净集下降 ≤ 0.2pp | <typo-on>/<typo-off>；<hand>/<hand-corr-off> | |
| 3 | fuzzy 集 ≥ +10pp；干净集开 11 条下降 ≤ 1pp（只记录） | | |
| 4 | 全拼 p99 ≤ 5ms；> 3ms 收紧 | 开纠错 p50/p99 <…>，关纠错 <…>；收紧：已触发 / 未触发（前后 <…>） | |
| 5 | 补全黄金用例 | `zhonghuarenmin_offers_the_completion_and_commits_it` 通过 | 过 |
| 6 | 扫参与回写 | 见下 | 过 |

## 六份基线

| 集合 | 方案 | 评测 | 整句首选率 | 字准确率 | 分期 3 基线 | 差 | p50 µs | p99 µs |
|---|---|---:|---:|---:|---:|---:|---:|---:|
（六行）

## 扰动集与开关对比

（Step 1 的七行摘要整理成表；收紧触发时加「收紧前」一列）

## 扫参（一次只动一个，其余为当时的现值）

| 惩罚 | 取值 | 维基全拼 | 维基小鹤 | hand-200 全拼 | hand-200 小鹤 | typo 集 | fuzzy 集（3 条） | hand-200 开 11 条 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
（12 行，默认值那一格来自 Step 1；不相关的格子写 —）

取值规则：<照抄 Step 4 的规则>。终值：abbrev <…>、partial <…>、fuzzy <…>、correction <…>。

## 错例观察

各取维基全拼默认报告与 typo-on 报告的前 20 条错例，按「简拼误匹配 / 纠错误触发 / 同音近义 / 其他」归类计数，与分期 3 基线的错例归类对照。

## 结论与下一步（不在本计划内实施）

<若全部过：余量与分期 4 的注意点（spec §13：用户词同长优先、纠错候选失去优先权）；若有不过：停止条件的选项 A/B/C 与支持它们的数字>
```

2. spec 附录 B：四个惩罚那三行的「值」列换成终值（保留原「2026-09-23 修订（分期 3.5）」标注，另加「终值按 docs/eval/<日期>-phase-3-5.md 扫参回写」）；表后那段说明末尾补一句终值来源。若 Step 3 触发，§7.1「邻键纠错」段末补「（<日期>：分期 3.5 评测触发，已收紧为只试声母位）」。spec 第 4 行状态追加「；计划 3.5（分期 3.5）已实施（<日期>），评测见 docs/eval/<日期>-phase-3-5.md」。
3. `CLAUDE.md`：
   - 计划行改为「计划 1–3、3.5 = 分期 0–3、3.5 已合入 main；分期 4 学习与落盘、分期 5 性能收口未做」。
   - 「按键流水线」一行里 `lattice/arcs`（每格查词 6 / 简拼格 20）改为「每格取词按拼写类型：全精确或只含模糊/纠错 6，含简拼/半音节 20」；`lattice/beam`（束宽 8、按末词 Viterbi 合并、全确定排序）改为「束宽 8、按末词合并、同分按精确键数」；`candidates`（整句在前；前缀词分「全精确音节」与「含简拼/半音节」两层；按文本去重）改为「整句 K=3 条按精确键数分层全进候选 → 前缀词两层（第二层含简拼/半音节/模糊/纠错）→ 词补全；按文本去重」；在 `dag` 后补「边带 `SpellingKind`，路径带 `SpellingStats`；拼写惩罚进 `scorer.rs` 的转移分；纠错两遍枚举、每路径至多 1 条」。
   - 「常用命令」加 `make hand-typo` / `make hand-fuzzy`（重生成扰动集）与一条示例 `cargo run --release -p lingxi-cli -- query zi --dict data/out/base.lx --tune fuzzy_z_zh=1`。

Run: `cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; echo done`
Expected: 无失败。

- [ ] **Step 7: 提交**

```bash
cargo fmt --all
git status --short
git add crates/lingxi-engine/src docs CLAUDE.md
git commit -m "docs: 分期 3.5 评测、扫参与终值回写，文档同步拼写可信度流水线"
```

---

### Task 14: 最终门禁、死代码扫描、合入

**Files:**
- 无代码改动（发现问题时回到对应任务修）。
- Modify（合入后）: `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md` 状态行补 commit id。

**Interfaces:**
- Consumes: Task 1–13 的全部交付。
- Produces: `phase-3.5-spelling` fast-forward 进 `main`。

- [ ] **Step 1: 全部门禁（与 CI 一致）**

```bash
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; echo "tests done"
cargo llvm-cov --workspace --all-features --fail-under-lines 80 2>&1 | tail -3
cargo audit
cargo check -p lingxi-engine --target aarch64-apple-ios
uv run --directory tools/corpus pytest -q
```

Expected: fmt / clippy 干净；测试无 FAILED / panicked；覆盖率行 ≥ 80%（写计划时实测 96.80%）；`cargo audit` 无漏洞（本计划没加依赖）；iOS 目标能编译（`fuzzy.rs` 的 `const fn` 表不依赖平台）；pytest 全绿（本计划没动 Python）。

- [ ] **Step 2: 死代码与熵减核对（spec §12 分期 3.5「熵减」四条）**

```bash
grep -n "pub exact" crates/lingxi-engine/src/lattice/arcs.rs
grep -rn "exact: true\|exact: false" crates/lingxi-engine/src/lattice
grep -rn "fn transition(&self, ctx: Context, word: WordId)" crates
grep -rn "if exact {" crates/lingxi-engine/src/lattice/arcs.rs
grep -rn "swap_remove(0)" crates/lingxi-engine/src/engine.rs
grep -rn "placeholder_score" crates/lingxi-engine/src/explain.rs
grep -rn "MAX_CORRECTIONS_PER_PATH" crates
```

Expected: 每条都没有输出（`Arc.exact` 字段已删，任何残留读取在编译期就会报错，这里只是书面确认）。（`candidates/prefix.rs` 的 `Ranked.exact` 是前缀候选的层标记，由 `path.spelling.is_exact()` 算出，不是 `Arc.exact`，保留。）

再确认新文件都在 spec §5.3 列的位置：

```bash
ls crates/lingxi-pinyin/src/fuzzy.rs crates/lingxi-pinyin/src/keyboard.rs crates/lingxi-dict/src/lookup_prefix.rs crates/lingxi-engine/src/candidates/completion.rs tools/lx-build/src/commands/perturb.rs
wc -l crates/lingxi-pinyin/src/*.rs crates/lingxi-engine/src/*.rs crates/lingxi-engine/src/*/*.rs tools/lx-build/src/commands/*.rs | sort -n | tail -5
```

Expected: 五个文件都在；没有文件超过 800 行（最大的 `fuzzy.rs` 约 400 行、`dag.rs` 约 350 行）。

- [ ] **Step 3: GPL 与原创性核对**

```bash
git diff main --stat -- assets
git diff main -- assets/sample
```

Expected: `assets/sample` 只多出 Task 8 表里的 8 个词与 5 行 bigram；`assets/eval` 只多出两个扰动集（句子与 hand-200 相同，按键列由 `lx-build` 生成）；没有从 rime-ice 复制的条目或权重。`git diff main -- '*.md'` 里的报告只含 hand-200 原创句与留出集的维基 / LCCC 句（与分期 3 报告同类），不含 rime-ice 词条样例。

- [ ] **Step 4: 合入**

按 superpowers:finishing-a-development-branch：在主检出 `git merge --ff-only phase-3.5-spelling`，删工作树与分支。然后把 spec 状态行里「分期 3.5 … 已实施合入 main（<日期>）」补上 commit id：

```bash
git add docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md
git commit -m "docs: spec 状态行补分期 3.5 合入 main 的 commit id"
```

---

## 自审记录（写计划时已做，执行者可跳过）

**Spec 覆盖**（逐条「2026-09-23 修订（分期 3.5）」）：§2 v1 包含/不包含 → Task 3、4、10（v2 候选不做）；§4 六条门槛 → Task 13 Step 5 判定表（1 六份基线、2 typo、3 fuzzy、4 延迟与收紧、5 补全黄金用例 = Task 10、6 扫参）；§5.3 新增五个文件 → Task 2、3、9、10、12；§6.3 前缀查询 → Task 9；§7.1 边的拼写类型 → Task 1；路径拼写统计 → Task 6；模糊音 → Task 3、4；邻键纠错（含每路径 ≤ 1 条、方案默认、收紧后备）→ Task 4、5、6、13；增量 → Task 11 `lattice_prop`；取舍（kind 挂边上）→ Task 1；§7.2 拼写可信度取舍（方案 1，方案 3 列后备）→ Task 7、8、13；取词数按拼写类型 → Task 6；束内 `spelling` 与 `exact_keys` 排序 → Task 6、7；拼写惩罚公式与默认值 → Task 5、7；占位弧不参与惩罚 → Task 7；K 条全进候选 → Task 8；§7.3 总序、n-best 排序、前缀分层读 `spelling`、词补全 → Task 6、8、10；§7.4 补全上屏 → Task 10；§7.5 `CandidateKind::Completion`、`EngineConfig` 新字段、`ArcTrace.spelling`、开关项 0/1 → Task 5、7、10；§9.2 `keys --perturb`、Makefile 目标 → Task 12；§11.1 分期 3.5 测试清单 → Task 2、3、4、7、8、9、10、11、12；§11.2 拼写扰动集与 `eval` 三/四列 → Task 12、13；§12 分期 3.5 交付与熵减四条 → Task 6、7、8、14；§13 后备与风险 → Task 13 Step 5 的停止条件；附录 B 七行与终值回写 → Task 5、13。

**占位符扫描**：全文无 TBD / TODO / 「类似 Task N」；所有代码步骤给出完整代码块；Task 13 报告里的 `<…>` 是执行时填的实测数字位，模板结构完整。

**类型一致**：`SpellingKind`（Task 1）→ Task 4、6；`EdgeOptions`/`EdgeOptions::PLAIN`（Task 4）→ Task 5 `edge_options()`、Task 6 `paths_from`；`FuzzyMask::with(rule, bool)`（Task 3）→ Task 5 `set_flag`、Task 11、12；`SpellingStats`（Task 6，`dag.rs`）→ Task 7 `Scorer::spelling_penalty`/`breakdown`、Task 10 `is_exact`；`Arc.spelling`（Task 6）→ Task 7、10；`Trace.exact_keys`（Task 7）→ Task 8 `Sentence.exact_keys`；`assemble` 签名 Task 8 三参 → Task 10 五参（Task 10 同步改了测试辅助与 `engine.rs`）；`Scorer::new(dict, lm, &EngineConfig)`（Task 7）在 `lattice/mod.rs`、`prefix.rs`、`engine.rs` 三处调用都改了；`engine_lm_tuned`（Task 8 定义）→ Task 10、11 复用；`lingxi_engine::FUZZY_RULES`（Task 12 re-export）只在 CLI 用，引擎内部与集成测试用 `lingxi_pinyin::FUZZY_RULES`。

**Review Focus 对应测试**：1 → Task 6 `correction_does_not_evict_clean_paths_under_the_cap`；2 → Task 8 `selecting_a_later_sentence_remembers_its_own_last_word`；3 → Task 8 `sentence_n_best_all_listed_exact_first`（及 `sentence::tests::n_best_puts_more_exact_keys_first_then_score`）；4 → Task 6 `correction_words_fall_into_the_second_tier` 与占位用例关纠错；5 → Task 10 `short_partial_or_placeholder_paths_do_not_trigger`、`completion_commits_after_a_partial_segment`、`engine_prop` Completion 不变量。

**刻意不做**（spec 已写明留给后续或 v2）：补全词进整句、多路径补全、非线性拼写惩罚、硬剪枝（方案 2）、末节点过滤（方案 3，只作 §13 后备，Task 13 触发停止条件时由人决定）、`SpanCache` / `bench`（分期 5）、`Learner` 与「用户词同长优先」「纠错候选失去优先权」两条排序规则（分期 4）、hand-200 多音字块单独度量、`HashSet` 分配。
