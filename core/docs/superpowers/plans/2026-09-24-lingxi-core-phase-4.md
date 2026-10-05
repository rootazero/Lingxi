# 分期 4 学习与落盘 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让引擎经 `Learner` 接缝接入用户词、选择热度与个人 n-gram（`lingxi-learning` 的 `FileLearner`，TSV 加载与宿主驱动的原子落盘），同时落实排序裁决 R1–R3，并用 `eval --learn` / `--learner` / `synth-learning` 验收分期 4 的六条门槛。

**Architecture:** 双线并行。线 1（引擎与 CLI）先交付 `Learner` trait 与上屏记录类型（唯一合并点的起点），再做 `Lexicon`（base + user 两本词典）替换全部单词典位置、R1 整句分层、`Scorer` 个人插值与用户词一元分、R2/R3 统一归并、上屏记录构造与引擎学习接线（`with_learner`、`persist`、`persist_hint`、epoch 重解析）。线 2（`crates/lingxi-learning`）从线 1 第一个任务的提交分支，独立实现驻留表、热度表、用户词表、个人 n-gram、TSV 读写与 `FileLearner`。线 2 完成后合回线 1，线 1 再接 CLI 的 `--learner`、`--learn`、`synth-learning`，最后扫参、评测、门禁。

**Tech Stack:** Rust workspace（stable 1.96.0，edition 2024；学习 crate 只加白名单内的 `foldhash`，引擎零新依赖）、proptest、tempfile、cargo llvm-cov、clap（只在 lingxi-cli）、Makefile。

**Spec:** docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md（带「2026-09-24 修订（分期 4）」标签的各节：§2、§3、§4 分期 4 门槛、§5.2、§5.3、§6.1、§6.3、§7.2–§7.5、§8 全节、§10、§11、§12 分期 4 交付清单、§13、附录 B）

## Global Constraints

以下各条抄自 spec §5.2、§5.3 与仓库 `CLAUDE.md`「硬约束」「提交」两节（原句），每个任务都隐含遵守：

- 引擎及其依赖不调用任何系统 API、不联网；文件 I/O 只出现在明确的加载与落盘入口。判定标准：宿主从 iOS 键盘扩展换成 macOS IMK 或 CLI，引擎一行不改（2026-09-23 修订（方向）：范围扩到全部库 crate，含规划中的 lingxi-ai 与 lingxi-ffi；lingxi-cli 与 tools/ 是离线开发工具，文件 I/O 不受此限）。
- 库 crate（lingxi-format / pinyin / dict / lm / engine / learning，以及规划中的 lingxi-ai / lingxi-ffi）不调用系统 API、不联网；文件 I/O 只在加载与落盘入口。lingxi-cli 与 tools/ 是离线开发工具：同样不联网、不调系统 API，文件 I/O 不受此限。
- `lingxi-learning`：文件 I/O 只在 `FileLearner::open(dir, config)` 与 `persist()`（spec §5.3）。
- 热路径依赖白名单：`memmap2`、`zerocopy`、`thiserror`、`foldhash`、`log`（门面）。`serde` 只准出现在 `tools/` 与 `lingxi-cli`；`tokio` 不进任何 crate（2026-09-23 修订（方向））。`rayon` 只准在 `tools/`。
- `unsafe` 只允许出现在 `lingxi-format` 的视图代码与规划中的 `lingxi-ffi`（2026-09-23 修订（方向）），每处注明不变量；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 `unwrap`/`expect`（clippy `unwrap_used`、`expect_used` 拒绝）。测试模块用 `#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]`，集成测试文件与 `testkit.rs` 顶部 `#![allow(...)]`。
- 每个源文件 200–400 行，上限 800；函数 50 行内；嵌套不超过 4 层。
- 引擎对外接口按值返回新对象，不暴露内部可变引用。按键处理永不 panic、永不返回错误（切片一律 `get(..)`，来自磁盘或计算的索引不信任）。
- Rust 层不读时钟、不起线程；时间一律由宿主注入，v1 是逻辑 tick（每次正向上屏加一，§8.3）；lingxi-ai 需要毫秒时再给事件加 `now_ms`（2026-09-24 修订（分期 4））。落盘由宿主看 `Frame.persist_hint`（reset 后查 `Engine::persist_hint()`）调 `Engine::persist()` 驱动。
- 覆盖率 ≥ 80%（计划 3 合入时 96.95%）。
- 不引入 GPL 代码。rime-ice（GPL）数据只经 `lx-build import-rime` 运行时读取进可下载的 base.lx；测试固定件、样例、注释、`--report` 输出不得含 rime-ice 词条；`assets/eval/hand-200.tsv` 的句子必须原创。本计划新增的固定件词条（「豪的」「好哒」等）全部手写，权重自拟。
- `data/` 与 `*.lx` 不入库（`assets/**/*.lx` 例外，目前为空）；不提交二进制 `.lx` 固定件，整句用例用 `assets/sample/sample-bigram.tsv`。
- 每个 crate 的可调常数集中在该 crate 的 `constants.rs`（spec 附录 B），魔数不散落别处；`--tune` 只覆盖引擎常数（附录 B 位置为 engine 的行），由 `EngineConfig::set(名, 值)` 承接；学习常数经 `LearnerConfig` 在 `FileLearner::open(dir, config)` 注入，v1 不接 `--tune`。
- 提交格式 `<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci。不加署名行。交流、注释用中文，标识符用英文。设计变更先改 spec 并标「YYYY-MM-DD 修订」，再改代码——本计划执行中若发现 spec 需要改，停下交给人，不在任务里先斩后奏。
- 每个任务提交前 `cargo fmt --all` 与 `cargo clippy --all-targets --all-features -- -D warnings` 必须干净。
- **每次运行任何 `cargo` 命令之前**先执行内存检查，输出低于 4（GB）则等待 60 秒再查，不开工：

  ```bash
  vm_stat | awk '/page size of/ {gsub("[^0-9]","",$8); ps=$8} /Pages free/ {f=$3} /Pages inactive/ {i=$3} /Pages speculative/ {s=$3} END {gsub("\\.","",f); gsub("\\.","",i); gsub("\\.","",s); printf "%.1f\n", (f+i+s)*ps/1024/1024/1024}'
  ```

- 工作树：线 1 在 `.claude/worktrees/phase-4-learning/`（分支 `phase-4-learning`），线 2 在 `.claude/worktrees/phase-4-learning-l2/`（分支 `phase-4-learning-l2`），都用 superpowers:using-git-worktrees 建。工作树里没有 `data/`：`make` 一律加 `DATA=../../../data`（相对路径；绝对路径会让 Python 步骤出错）；直接调 CLI 时数据路径写 `../../../data/out/base.lx`、`../../../data/corpus/heldout-*.tsv`。
- 工作树会话里 Bash 拒绝 `git -C`、`$(...)`、`cd` 串 git，以及**含 `eval` 子串**的命令。约定：
  - 真实命令含这些时，写进脚本 `../../../data/plan4/<名字>.sh`（目录名与脚本名不含 `eval`），再 `bash ../../../data/plan4/<名字>.sh`；脚本内部随意。
  - `git add` 涉及 `commands/eval/`、`docs/eval/`、`assets/eval/` 时改为 add 其不含 `eval` 的父目录（`git add crates/lingxi-cli/src/commands`、`git add docs`），先 `git status --short` 确认只有预期文件。
  - 按名字过滤测试时选不含 `eval` 的子串；提交信息里用「评测」不用 `eval`。
  - 读 `eval` 路径下的文件用 Read 工具，不用 `cat`。

## 并行线与依赖

两条线：**线 1** = `lingxi-engine`、`lingxi-cli`，以及本期要动的其余既有文件（format / dict / lm 的熵减、spec、CLAUDE.md、`docs/eval/`）；**线 2** = `crates/lingxi-learning/**` 与只属于它的 `Cargo.lock` 条目。

规则：
1. 两条线不得修改同一文件。`Cargo.toml`（workspace 根）只在合并后的 Task 21 改（加 `lingxi-learning` workspace 依赖项，供 CLI 引用；学习 crate 自身靠 `members = ["crates/*"]` 自动纳入，不需要它）；`Cargo.lock` 在合并前只由线 2 的 Task 11 改（线 1 合并前不加任何依赖），合并后只由线 1 的 Task 21 改。
2. **分叉点**：线 2 依赖的引擎接口（`Learner` trait、`Commit` / `CommittedSegment` / `SegmentSource` / `JoinedWord`、`LearnError`、`NoLearner`，以及 `Dictionary` / `Entry` / `WordId` / `MAX_SYLLABLES` / `MAX_TEXT_BYTES` / `syllable` / `syllable_id` 的再导出）全部由 Task 1 单独交付并提交（Task 1 不动根 `Cargo.toml`）。线 2 从 Task 1 的提交建分支：在主检出执行 `git worktree add .claude/worktrees/phase-4-learning-l2 -b phase-4-learning-l2 phase-4-learning`（此时 `phase-4-learning` 恰好停在 Task 1 的提交上；若线 1 已往前走，改用 Task 1 提交的哈希）。`LearnerConfig` 按 spec §7.5 属于 `lingxi-learning`，由线 2 的 Task 11 交付，不在分叉点里。
3. **合并点（唯一）**：线 1 的 Task 21 第一步把 `phase-4-learning-l2` 合进 `phase-4-learning`（`git merge --no-ff`）。前提是线 2 的 Task 20 已提交。线 1 各任务对线 2 的需要：Task 21 用 Task 19 的 `FileLearner`、`TableSizes`、`LoadReport`、`testkit::write_sample_tables`（feature `testkit`）；Task 22 用 Task 19 的 `FileLearner::open` / `persist` / `table_sizes`；Task 23 用 Task 16 的 `tsv::write::{word_line, count_line, ngram_line}` 与 `tsv::{header, WORDS_FILE, COUNTS_FILE, NGRAM_FILE}`；Task 24–26 需要全部。线 1 的 Task 2–10 与线 2 的 Task 11–20 完全并行。
4. 全部完成后 `phase-4-learning` 以 `--ff-only` 合回 `main`（Task 26）。

| 任务 | 线 | 依赖任务 | 拥有的文件（新建标 +） |
|---|---|---|---|
| 1 `Learner` 接缝与上屏记录类型 | 1 | — | `crates/lingxi-engine/src/{learner.rs+, lib.rs, error.rs}` |
| 2 删除 `Kind::Learning` | 1 | 1 | `crates/lingxi-format/src/layout/{kind.rs, header.rs}`、`crates/lingxi-format/src/writer.rs`、`crates/lingxi-dict/src/{lx.rs, error.rs}`、`crates/lingxi-lm/src/{model.rs, error.rs}` |
| 3 `Lexicon` 与单词典位置替换 | 1 | 1 | `crates/lingxi-engine/src/{lexicon.rs+, lib.rs, scorer.rs, lattice/mod.rs, lattice/arcs.rs, candidates/prefix.rs, candidates/completion.rs, candidates/sentence.rs, candidates/assemble.rs, explain.rs, engine.rs}`、`crates/lingxi-engine/tests/lattice_prop.rs` |
| 4 R1 整句分层 | 1 | 3 | `crates/lingxi-engine/src/{lattice/mod.rs, candidates/sentence.rs, preedit.rs}`、`crates/lingxi-engine/tests/golden.rs`、`crates/lingxi-cli/tests/cli.rs` |
| 5 `Scorer` 个人插值与用户词一元分 | 1 | 3 | `crates/lingxi-engine/src/{scorer.rs, constants.rs, config.rs, testkit.rs, candidates/prefix.rs}`、`crates/lingxi-engine/tests/scorer_personal.rs+` |
| 6 R2/R3 统一归并 | 1 | 4、5 | `crates/lingxi-engine/src/{candidates/prefix.rs, candidates/completion.rs, candidates/assemble.rs, engine.rs}`、`crates/lingxi-engine/tests/golden.rs` |
| 7 上屏记录构造 | 1 | 6 | `crates/lingxi-engine/src/{commit.rs+, candidates/sentence.rs, preedit.rs, constants.rs, lib.rs}` |
| 8 引擎学习接线 I（回调） | 1 | 7 | `crates/lingxi-engine/src/{engine.rs, engine/learning.rs+, composition.rs, preedit.rs}`、`crates/lingxi-engine/tests/learning.rs+` |
| 9 引擎学习接线 II（落盘、epoch） | 1 | 8 | `crates/lingxi-engine/src/{engine.rs, engine/learning.rs, types.rs}`、`crates/lingxi-engine/tests/{learning.rs, engine_prop.rs}` |
| 10 评测上屏键计时 | 1 | 5 | `crates/lingxi-cli/src/commands/eval/{mod.rs, metrics.rs, report.rs}`、`crates/lingxi-cli/tests/cli.rs` |
| 11 学习 crate 骨架、常数、`LearnerConfig` | 2 | 1 | `crates/lingxi-learning/{Cargo.toml+, src/lib.rs+, src/constants.rs+, src/config.rs+}`、`Cargo.lock` |
| 12 字符串驻留 | 2 | 11 | `crates/lingxi-learning/src/{intern.rs+, lib.rs}` |
| 13 计数表 | 2 | 11 | `crates/lingxi-learning/src/{counts.rs+, lib.rs}` |
| 14 用户词表 | 2 | 12、13 | `crates/lingxi-learning/src/{words.rs+, lib.rs}` |
| 15 个人 n-gram | 2 | 11 | `crates/lingxi-learning/src/{ngram.rs+, lib.rs}` |
| 16 TSV 写出 | 2 | 11 | `crates/lingxi-learning/src/{tsv/mod.rs+, tsv/write.rs+, lib.rs}` |
| 17 TSV 加载 | 2 | 16 | `crates/lingxi-learning/src/{tsv/read.rs+, tsv/mod.rs}` |
| 18 内存表总成（`on_commit` 逻辑） | 2 | 12–17 | `crates/lingxi-learning/src/{tables/mod.rs+, tables/tests.rs+, lib.rs}` |
| 19 `FileLearner` 与 testkit | 2 | 18 | `crates/lingxi-learning/src/{learner.rs+, testkit.rs+, lib.rs}` |
| 20 属性测试 | 2 | 19 | `crates/lingxi-learning/tests/properties.rs+` |
| 21 合入线 2；`eval --learner` | 1 | 9、10、**20（合并点）** | `Cargo.toml`（根）；`crates/lingxi-cli/{Cargo.toml, src/commands/eval/mod.rs, src/commands/eval/learn.rs+, src/commands/eval/report.rs}`、`crates/lingxi-cli/tests/learning.rs+`、`Cargo.lock` |
| 22 `eval --learn` | 1 | 21 | `crates/lingxi-cli/src/commands/eval/{mod.rs, learn.rs, report.rs}`、`crates/lingxi-cli/tests/learning.rs` |
| 23 `lingxi synth-learning` | 1 | 21 | `crates/lingxi-cli/src/{main.rs, commands/mod.rs, commands/synth.rs+}`、`crates/lingxi-cli/tests/learning.rs` |
| 24 R1 下重扫模糊音 / 纠错惩罚 | 1 | 22 | `crates/lingxi-engine/src/{constants.rs, config.rs}`、spec 附录 B、`docs/eval/2026-09-24-phase-4.md+`、`../../../data/plan4/*.sh`（不入库） |
| 25 六份基线、门槛验证与报告 | 1 | 23、24 | `docs/eval/2026-09-24-*.md+`、`docs/eval/2026-09-24-phase-4.md`、`CLAUDE.md` |
| 26 合入前门禁、spec 盖章、合入 | 1 | 25 | spec 第 4 行 |

## Review Focus

spec 暗示但各任务的主测试没专门覆盖、最可能咬到用户的五类输入 / 失效模式（最可能的在前）。每条的测试已补进拥有该代码的任务：

1. **用户词典重建时混进一条不合法条目**（拼接音节 > 8、某段音节为空、空文本）→ `Dictionary::from_entries` 对整批返回错误，全部用户词一起消失。期望：不合法条目在建词前被过滤，其余照常可查（引擎按 spec 总是填 `joined`，过滤只在学习层）。→ Task 14 `words::tests::invalid_entries_are_filtered_before_building_the_book`；Task 7 `commit::tests::joined_respects_the_char_limit_and_otherwise_always_fills`（钉住引擎照填）。
2. **学习层给出零概率（`ln 0 = −∞`）、NaN 或越界的 μ** → 转移分变 NaN，束与候选排序失序。期望：插值结果有限，零概率只贡献 `ln(1 − μ)`，NaN 当作没有个人分。→ Task 5 `tests/scorer_personal.rs::mix_handles_zero_probability_nan_and_out_of_range_mu`。
3. **学习文件存在但读不出**（非 UTF-8、首行坏、空文件、权限）→ 空表启动后下一次 `persist` 用空表覆盖用户文件。期望：原文件改名 `*.corrupt` 保留原字节，文件名进 `corrupt_files`，引擎照常启动。→ Task 17 `tsv::read::tests::unreadable_or_non_utf8_file_is_quarantined_not_overwritten`。
4. **文本含空格、制表符或换行**（Raw 段、异常词库文本）→ n-gram 前文以空格连，读回时二元被当成三元；制表符打乱列。期望：含制表符 / 换行的文本不进任何表，含空格的文本照常计数但不进 n-gram 链；写出时仍逐条校验并计入 `dropped_entries`。→ Task 18 `tables::tests::texts_with_separators_never_enter_the_tables`；Task 16 `tsv::write::tests::invalid_fields_are_rejected`。
5. **宿主进程长时间不退出**：被淘汰的文本仍占着驻留 id，内存随上屏数线性增长，突破 spec §8.2 的 10MB 上限。期望：落盘成功后若驻留表的空闲条目（驻留条数 − 活跃文本数）超过 max(活跃 / 4, 1024) 就压缩，表内容、用户词典与 epoch 都不变。→ Task 18 `tables::tests::compaction_keeps_tables_and_user_book_intact`。

---

## 文件结构

```
lingxi-core/
├── Cargo.toml                                        workspace 依赖加 lingxi-learning（Task 21，合并后）
├── CLAUDE.md                                         流水线、命令、计划清单（Task 25）
├── crates/lingxi-format/src/…                        删 Kind::Learning（Task 2）
├── crates/lingxi-dict/src/{lx.rs,error.rs}           删 WrongKind（Task 2）
├── crates/lingxi-lm/src/{model.rs,error.rs}          删 WrongKind（Task 2）
├── crates/lingxi-engine/
│   ├── src/learner.rs                                新：Learner、Commit、CommittedSegment、SegmentSource、JoinedWord、LearnError、NoLearner（Task 1）
│   ├── src/lexicon.rs                                新：USER_WORD_TAG、is_user/user_index/user_id、Lexicon（Task 3）
│   ├── src/commit.rs                                 新：LastWord、candidate_segments、joined_word（Task 7）
│   ├── src/engine.rs                                 学习字段、上屏流程（Task 3、6、8、9）
│   ├── src/engine/learning.rs                        新：with_learner、set_learning、persist、persist_hint、finish_commit、settle（Task 8、9）
│   ├── src/scorer.rs                                 Lexicon + learner、用户词一元、个人插值、prefix_score（Task 3、5）
│   ├── src/lattice/{mod.rs,arcs.rs}                  吃 &Scorer；Trace.abbrev/partial（Task 3、4）
│   ├── src/candidates/{sentence,prefix,completion,assemble}.rs   R1、R2、R3、Sentence.parts（Task 3、4、6、7）
│   ├── src/{composition,preedit,explain,types,constants,config,testkit,error,lib}.rs
│   └── tests/{golden.rs,learning.rs(新),engine_prop.rs,lattice_prop.rs}
├── crates/lingxi-learning/                           新 crate（线 2，Task 11–20）
│   ├── Cargo.toml                                    依赖 lingxi-engine、foldhash
│   ├── src/lib.rs、constants.rs、config.rs           常数与 LearnerConfig（Task 11）
│   ├── src/intern.rs                                 字符串驻留（Task 12）
│   ├── src/counts.rs                                 热度表（Task 13）
│   ├── src/words.rs                                  用户词表与用户词典（Task 14）
│   ├── src/ngram.rs                                  个人二元 / 三元（Task 15）
│   ├── src/tsv/{mod.rs,write.rs,read.rs}             TSV 行、原子写、加载（Task 16、17）
│   ├── src/tables/{mod.rs,tests.rs}                  内存表总成、on_commit 逻辑、压缩（Task 18）
│   ├── src/learner.rs、testkit.rs                    FileLearner、CLI 测试固定件（Task 19）
│   └── tests/properties.rs                           proptest 往返与属性（Task 20）
├── crates/lingxi-cli/
│   ├── Cargo.toml                                    依赖 lingxi-learning（Task 21）
│   ├── src/main.rs、src/commands/{mod.rs,synth.rs(新)}          synth-learning（Task 23）
│   ├── src/commands/eval/{mod.rs,learn.rs(新),metrics.rs,report.rs}   上屏键计时、--learner、--learn（Task 10、21、22）
│   └── tests/{cli.rs,learning.rs(新)}
└── docs/
    ├── eval/2026-09-24-*.md                          六份基线与分期 4 汇总（Task 24、25）
    └── superpowers/specs/…engine-design.md           附录 B 终值、状态行（Task 24、26）
```

行数估算（新文件，含测试）：`learner.rs` ≈ 130、`lexicon.rs` ≈ 210、`commit.rs` ≈ 290、`engine/learning.rs` ≈ 110、`tests/learning.rs`（引擎）≈ 390；学习 crate：`constants.rs` ≈ 45、`config.rs` ≈ 75、`intern.rs` ≈ 110、`counts.rs` ≈ 190、`words.rs` ≈ 280、`ngram.rs` ≈ 230、`tsv/mod.rs` ≈ 60、`tsv/write.rs` ≈ 230、`tsv/read.rs` ≈ 250、`tables/mod.rs` ≈ 270、`tables/tests.rs` ≈ 260、`learner.rs` ≈ 230、`testkit.rs` ≈ 60、`tests/properties.rs` ≈ 190；CLI：`eval/learn.rs` ≈ 190、`synth.rs` ≈ 210、`tests/learning.rs` ≈ 230。改动后的既有文件：`engine.rs` ≈ 350、`scorer.rs` ≈ 390、`testkit.rs` ≈ 230、`eval/mod.rs` ≈ 190、`eval/report.rs` ≈ 280。`golden.rs` 已是 486 行，本期只在 Task 6 增约 9 行（补全位置断言），新的学习黄金用例放 `tests/learning.rs`。学习 crate 的内存表测试单独成 `tables/tests.rs`，避免 `tables` 超 400 行。

**核心数据流（本期之后）**：`Engine::handle(Char)` → `Lattice::push_key(&Scorer, …)` → `arcs_into(&Lexicon, …)`（base 取前 6 / 20，user 全部追加）→ `Scorer::transition` = 静态 bigram 或一元 + 回退（用户词一元 = `user_unigram_floor + weight`）→ 前词已知时与 `Learner::personal_log_prob` 概率域插值 → + 拼写惩罚。`Engine::frame()`：`sentences` 按 R1（无简拼 / 半音节为第一层）排 → `rank`（前缀，`prefix_score` = 转移分 + base 词 weight）与 `completions` 合池 → `merge`（R2/R3 统一归并键）→ `assemble`。全覆盖上屏：`candidate_segments` → `Commit { segments, context, joined }` → `Learner::on_commit`（学习开启时）→ `settle`：`rebuild_if_pending`、epoch 变了就 `Lexicon::find` 重解析末词 → 重放空词图。宿主看 `Frame.persist_hint` 调 `Engine::persist()` → `FileLearner::persist` 原子写三个 TSV。

---

# 线 1（上）：引擎

### Task 1: `Learner` 接缝与上屏记录类型（分叉点）

spec §8.1 的 trait 与类型定义在 `lingxi-engine`（`lingxi-learning` 依赖 engine）；§10 的 `Error::Learning`。本任务只交付接口，不接线。为让线 2 只依赖 engine + foldhash，engine 顺带再导出 `Dictionary`、`Entry`、`WordId`、`MAX_SYLLABLES`、`MAX_TEXT_BYTES`（lingxi-dict）与 `syllable`、`syllable_id`（lingxi-pinyin）。`NoLearner` 是什么都不学的空实现。本任务提交后线 2 立即从这个提交分支（见「并行线与依赖」第 2 条）。

**Files:**
- Create: `crates/lingxi-engine/src/learner.rs`
- Modify: `crates/lingxi-engine/src/lib.rs:5-28`（模块表与再导出）
- Modify: `crates/lingxi-engine/src/error.rs:1-15`（加 `Learning` 变体）
- Test: `crates/lingxi-engine/src/learner.rs` 的 `mod tests`

**Interfaces:**
- Consumes: 无。
- Produces（线 2 全部依赖这些，名字与签名不得再改）：
  - `pub trait lingxi_engine::Learner { fn user_words(&self) -> Option<&Dictionary>; fn user_words_epoch(&self) -> u32; fn weight(&self, text: &str) -> f32; fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)>; fn on_commit(&mut self, commit: &Commit); fn persist_hint(&self) -> bool; fn persist(&mut self) -> Result<(), LearnError> { Ok(()) } fn rebuild_if_pending(&mut self) {} }`
  - `pub struct Commit { pub segments: Vec<CommittedSegment>, pub context: Option<String>, pub joined: Option<JoinedWord> }`（`Clone, Debug, PartialEq, Eq`）
  - `pub struct JoinedWord { pub text: String, pub syllables: Vec<u16>, pub exists: bool }`（`Clone, Debug, PartialEq, Eq`）
  - `pub struct CommittedSegment { pub text: String, pub syllables: Vec<u16>, pub source: SegmentSource, pub selected: bool }`（`Clone, Debug, PartialEq, Eq`）
  - `pub enum SegmentSource { Static(WordId), User(WordId), Sentence, Completion, Raw }`（`Clone, Copy, Debug, PartialEq, Eq`）
  - `pub enum LearnError { Io(std::io::Error), Persist { file: String, source: std::io::Error } }`（thiserror）
  - `pub struct NoLearner;`（`Clone, Copy, Debug, Default, PartialEq, Eq`），`impl Learner for NoLearner`
  - `lingxi_engine::Error::Learning(LearnError)`（`#[from]`）
  - 再导出：`lingxi_engine::{Dictionary, Entry, WordId, MAX_SYLLABLES, MAX_TEXT_BYTES, syllable, syllable_id}`

- [ ] **Step 1: 写失败测试**

新建 `crates/lingxi-engine/src/learner.rs`，先只写测试模块（类型尚不存在，编译失败即 RED）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::Error;

    fn commit() -> Commit {
        Commit {
            segments: vec![CommittedSegment {
                text: "我".into(),
                syllables: vec![1],
                source: SegmentSource::Static(7),
                selected: true,
            }],
            context: None,
            joined: None,
        }
    }

    #[test]
    fn no_learner_is_inert() {
        let mut learner = NoLearner;
        assert!(learner.user_words().is_none());
        assert_eq!(learner.user_words_epoch(), 0);
        assert_eq!(learner.weight("我"), 0.0);
        assert_eq!(learner.personal_log_prob(&["我"], "爱"), None);
        learner.on_commit(&commit());
        assert!(!learner.persist_hint());
        assert!(learner.persist().is_ok());
        learner.rebuild_if_pending();
    }

    #[test]
    fn learner_is_object_safe_and_boxable() {
        let mut boxed: Box<dyn Learner> = Box::new(NoLearner);
        boxed.on_commit(&commit());
        assert!(boxed.user_words().is_none());
    }

    #[test]
    fn persist_errors_name_the_file_and_wrap_into_engine_errors() {
        let err = LearnError::Persist {
            file: "counts.tsv".into(),
            source: std::io::Error::other("disk full"),
        };
        let message = err.to_string();
        assert!(message.contains("counts.tsv") && message.contains("disk full"), "{message}");
        let engine: Error = err.into();
        assert!(matches!(engine, Error::Learning(LearnError::Persist { .. })));
        let io: LearnError = std::io::Error::other("x").into();
        assert!(matches!(io, LearnError::Io(_)));
    }

    #[test]
    fn records_compare_by_value() {
        let joined = JoinedWord {
            text: "豪的".into(),
            syllables: vec![1, 2],
            exists: false,
        };
        let with_joined = Commit {
            joined: Some(joined.clone()),
            ..commit()
        };
        assert_eq!(with_joined.clone(), with_joined);
        assert_ne!(with_joined, commit());
        assert_ne!(SegmentSource::Static(1), SegmentSource::User(1));
    }
}
```

在 `crates/lingxi-engine/src/lib.rs` 的模块表里（`pub mod lattice;` 之后）加一行 `pub mod learner;`，让测试被编译。

- [ ] **Step 2: 跑测试确认失败**

先跑 Global Constraints 里的内存检查命令，≥ 4 再继续。

Run: `cargo test -p lingxi-engine learner::`
Expected: 编译失败，`cannot find type Commit` / `cannot find trait Learner` 等。

- [ ] **Step 3: 写实现**

在 `learner.rs` 测试模块之前写入：

```rust
//! 学习接缝（spec §8.1，2026-09-24 修订（分期 4））：`Learner` trait 与上屏记录。
//! 定义在引擎里，由 `lingxi-learning` 的 `FileLearner` 实现（它依赖引擎）。引擎自身永不做文件
//! I/O：落盘经 `Learner::persist` 委托。`NoLearner` 是什么都不学的空实现。
use lingxi_dict::{Dictionary, WordId};

/// 学习层。引擎单线程调用；是否要求 `Send` 交 lingxi-ffi spec 裁决（spec §13）。
pub trait Learner {
    /// 用户词典视图；没有可见用户词时 `None`。引擎经 `Lexicon` 与 base 一起查。
    fn user_words(&self) -> Option<&Dictionary>;
    /// 用户词典每重建一次加一；引擎据此判断用户词 id 是否失效。
    fn user_words_epoch(&self) -> u32;
    /// 个人权重 `min(ln(1 + heat_now), WEIGHT_CAP)`；没见过的文本为 0。
    fn weight(&self, text: &str) -> f32;
    /// 个人 n-gram 的 (对数概率, 插值系数 μ)；前词从未见过为 `None`。v1 引擎只传一个前词。
    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)>;
    /// 一次正向上屏；只在学习开启时由引擎调用，逻辑 tick 在实现里加一。
    fn on_commit(&mut self, commit: &Commit);
    /// 自上次 `persist` 起累计上屏数达到阈值。
    fn persist_hint(&self) -> bool;
    /// 唯一落盘入口的委托；只标记待重建，不重建用户词典。
    fn persist(&mut self) -> Result<(), LearnError> {
        Ok(())
    }
    /// 合成为空时由引擎调用，执行 `persist` 推迟的用户词典重建。
    fn rebuild_if_pending(&mut self) {}
}

/// 一次全覆盖上屏的记录（spec §7.4、§8.1）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Commit {
    /// 已上屏段依次加本次候选段（整句展开成逐词段）。
    pub segments: Vec<CommittedSegment>,
    /// 上次上屏末词的文本：个人 n-gram 的前文。
    pub context: Option<String>,
    /// 拼接词：建词规则合规时引擎总是填充，不合规为 `None`。
    pub joined: Option<JoinedWord>,
}

/// 各段文本与规范音节依次拼接；`exists` 由 `Lexicon::find` 判定（base 或用户词典已有同音同字词）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct JoinedWord {
    pub text: String,
    pub syllables: Vec<u16>,
    pub exists: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CommittedSegment {
    pub text: String,
    /// 规范音节（`Lexicon::key_of`），不取输入路径；`Raw` 段为空。
    pub syllables: Vec<u16>,
    pub source: SegmentSource,
    /// 显式点选（词、字、补全，含 `Space` 选中第 0 位）为真；整句顺带的词段为假。
    pub selected: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SegmentSource {
    Static(WordId),
    User(WordId),
    Sentence,
    Completion,
    Raw,
}

/// 学习层落盘失败；`Engine::persist` 把它包成 `Error::Learning`（spec §10）。
#[derive(Debug, thiserror::Error)]
pub enum LearnError {
    #[error("learning io: {0}")]
    Io(#[from] std::io::Error),
    #[error("persist `{file}`: {source}")]
    Persist {
        file: String,
        source: std::io::Error,
    },
}

/// 什么都不学的学习层：挂上它时引擎行为与不挂相同。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct NoLearner;

impl Learner for NoLearner {
    fn user_words(&self) -> Option<&Dictionary> {
        None
    }

    fn user_words_epoch(&self) -> u32 {
        0
    }

    fn weight(&self, _text: &str) -> f32 {
        0.0
    }

    fn personal_log_prob(&self, _context: &[&str], _word: &str) -> Option<(f32, f32)> {
        None
    }

    fn on_commit(&mut self, _commit: &Commit) {}

    fn persist_hint(&self) -> bool {
        false
    }
}
```

`crates/lingxi-engine/src/error.rs` 在 `BadTunable` 变体之后加：

```rust
    /// `Engine::persist` 的落盘失败；内存表照旧、脏标记保留（spec §8.3、§10）。
    #[error(transparent)]
    Learning(#[from] crate::learner::LearnError),
```

`crates/lingxi-engine/src/lib.rs` 第 1 行模块注释改为「引擎门面：按键 → Frame。平台无关；整句转换、上屏与联想在此 crate，学习数据的内存表与落盘在 lingxi-learning（经 `Learner` 接缝）。」；在已有 `pub use` 之后追加：

```rust
pub use learner::{
    Commit, CommittedSegment, JoinedWord, LearnError, Learner, NoLearner, SegmentSource,
};
// 学习层（lingxi-learning）只依赖引擎：词典与音节表的类型、函数从这里再导出。
pub use lingxi_dict::{Dictionary, Entry, MAX_SYLLABLES, MAX_TEXT_BYTES, WordId};
pub use lingxi_pinyin::{syllable, syllable_id};
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-engine learner::`
Expected: 4 passed。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-engine/src/learner.rs crates/lingxi-engine/src/lib.rs crates/lingxi-engine/src/error.rs
git commit -m "feat: 引擎定义 Learner 接缝与上屏记录类型（分期 4 线 1 起点）"
```

提交后在主检出建线 2 工作树（见「并行线与依赖」第 2 条），线 2 从 Task 11 开始。

---

### Task 2: 删除预留未用的 `Kind::Learning`

spec §6.1、§8.3「熵减」：学习数据只有 TSV 一种落盘形式。删掉之后 `Header::parse` 已经拒绝一切非 `Base` 的种类，`lingxi-dict` 与 `lingxi-lm` 里的 `WrongKind` 检查成了不可达分支，一并删除（spec 未写，属同一熵减；Error 变体只在这两处与其测试里用到）。

**Files:**
- Modify: `crates/lingxi-format/src/layout/kind.rs:1-39`
- Modify: `crates/lingxi-format/src/layout/header.rs:105-113`（`rejects_unknown_kind` 多断言种类 2）
- Modify: `crates/lingxi-format/src/writer.rs:140-145`（`empty_writer_is_a_valid_file`）
- Modify: `crates/lingxi-dict/src/lx.rs:37-40`（删种类检查）、`:136-143`（删 `rejects_non_base_kind`）
- Modify: `crates/lingxi-dict/src/error.rs:15-16`（删 `WrongKind`）
- Modify: `crates/lingxi-lm/src/model.rs:6`（`use`）、`:29-33`（删种类检查）、`:174-179`（删 `Kind::Learning` 断言）
- Modify: `crates/lingxi-lm/src/error.rs:5-6`（删 `WrongKind`）

**Interfaces:**
- Consumes: 无。
- Produces: `lingxi_format::Kind` 只剩 `Base`；`Kind::from_u16(2) == None`；`lingxi_dict::Error` 与 `lingxi_lm::Error` 不再有 `WrongKind`。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-format/src/layout/kind.rs` 的测试改为（删掉 `Learning` 的往返，改断言 2 不再合法）：

```rust
#[cfg(test)]
mod tests {
    use super::Kind;

    #[test]
    fn only_base_is_a_known_kind() {
        assert_eq!(Kind::from_u16(Kind::Base.as_u16()), Some(Kind::Base));
        // 2 曾预留给学习数据的二进制形式；学习数据只落 TSV（spec §8.3），种类表不再认它
        assert_eq!(Kind::from_u16(2), None);
        assert_eq!(Kind::from_u16(0), None);
        assert_eq!(Kind::from_u16(9), None);
    }
}
```

`crates/lingxi-format/src/layout/header.rs` 的 `rejects_unknown_kind` 在原断言之后追加：

```rust
        header.kind = U16::new(2);
        assert!(matches!(
            Header::parse(header.as_bytes()),
            Err(Error::UnknownKind(2))
        ));
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-format layout::`
Expected: `only_base_is_a_known_kind` 与 `rejects_unknown_kind` FAIL（2 仍被认作 `Learning`）。

- [ ] **Step 3: 写实现**

`kind.rs` 非测试部分改为：

```rust
/// 容器种类，写在 Header 里。学习数据只落 TSV（spec §8.3），不占种类。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u16)]
pub enum Kind {
    /// 基础数据：词库 + 语言模型（seed.lx / base.lx）。
    Base = 1,
}

impl Kind {
    pub fn from_u16(value: u16) -> Option<Kind> {
        match value {
            1 => Some(Kind::Base),
            _ => None,
        }
    }

    pub fn as_u16(self) -> u16 {
        self as u16
    }
}
```

`crates/lingxi-format/src/writer.rs` 的 `empty_writer_is_a_valid_file` 两处 `Kind::Learning` 改为 `Kind::Base`。

`crates/lingxi-dict/src/lx.rs`：删除第 37–40 行

```rust
        let kind = container.header().kind();
        if kind != Kind::Base {
            return Err(Error::WrongKind(kind.as_u16()));
        }
```

并删除测试 `rejects_non_base_kind`（第 136–143 行；种类 2 现在在 `Container::from_vec` 解析头时就被 `UnknownKind` 拒绝，已由 lingxi-format 的 `rejects_unknown_kind` 覆盖）。`lx.rs` 顶部 `use lingxi_format::{Container, Kind, Table, Text, Writer};` 保留（`to_lx_bytes` / `save` 仍用 `Kind::Base`）。

`crates/lingxi-dict/src/error.rs` 删除：

```rust
    #[error("expected a Kind::Base (词库) container, found kind {0}")]
    WrongKind(u16),
```

`crates/lingxi-lm/src/model.rs`：第 6 行 `use lingxi_format::{Container, Kind, Table};` 改为 `use lingxi_format::{Container, Table};`；`from_container` 的文档注释「校验种类、三节存在、…」改为「校验三节存在、…」，并删除

```rust
        let kind = container.header().kind();
        if kind != Kind::Base {
            return Err(Error::WrongKind(kind.as_u16()));
        }
```

测试 `rejects_wrong_kind_and_bad_offsets` 删掉开头的

```rust
        assert!(matches!(
            LanguageModel::from_container(container(Kind::Learning, &tables())),
            Err(Error::WrongKind(2))
        ));
```

并把函数名改为 `rejects_bad_offsets`（测试模块自己的 `use lingxi_format::{Container, Kind, Writer};` 保留，`container(Kind::Base, …)` 仍在用）。

`crates/lingxi-lm/src/error.rs` 删除：

```rust
    #[error("expected a Kind::Base container, found kind {0}")]
    WrongKind(u16),
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-format -p lingxi-dict -p lingxi-lm`
Expected: 全部通过。
Run: `grep -rn "Learning\b\|WrongKind" crates/lingxi-format crates/lingxi-dict crates/lingxi-lm tools`
Expected: 无输出。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-format/src/layout/kind.rs crates/lingxi-format/src/layout/header.rs crates/lingxi-format/src/writer.rs crates/lingxi-dict/src/lx.rs crates/lingxi-dict/src/error.rs crates/lingxi-lm/src/model.rs crates/lingxi-lm/src/error.rs
git commit -m "refactor: 删除预留未用的 Kind::Learning 与随之不可达的 WrongKind 检查"
```

---

### Task 3: `Lexicon` 与单词典位置替换

spec §7.5「用户词 id 与两本词典」：`WordId` 仍是 `u32` 别名；`lexicon` 模块给 `USER_WORD_TAG` 与三个自由函数，`Lexicon { base, user }` 统一查两本词典。替换位置：`lattice/arcs.rs`、`candidates/prefix.rs`、`candidates/completion.rs`、`engine.rs`（`resolve`、`predictions` 的 `kind_of` 等）、`scorer.rs`（`Scorer` 持 `Lexicon` 而非 `&Dictionary`）、`candidates/assemble.rs`、`explain.rs`，以及 `candidates/sentence.rs`（整句文本）。本任务是纯重构：引擎暂以 `user = None` 构造 `Lexicon`（Task 5、8 接上 learner），所有既有测试断言不变。为了让词图在 Task 5 能拿到 learner，`Lattice::rebuild` / `push_key` 改为吃 `&Scorer`，词图不再自己造计分器。

**Files:**
- Create: `crates/lingxi-engine/src/lexicon.rs`
- Modify: `crates/lingxi-engine/src/lib.rs`（模块表加 `pub mod lexicon;`，再导出 `Lexicon`）
- Modify: `crates/lingxi-engine/src/scorer.rs:1-260`（整文件替换）
- Modify: `crates/lingxi-engine/src/lattice/mod.rs:11`（use）、`:49-93`（`rebuild` / `push_key` / `extend`）、`:132-157`（测试辅助）、`:205-226`（两个测试）
- Modify: `crates/lingxi-engine/src/lattice/arcs.rs:6-11`（use）、`:26-27`（`logp` 注释）、`:36-73`（`arcs_into`）、`:99-109`（删 `top_words`）、`:138-309`（测试）
- Modify: `crates/lingxi-engine/src/candidates/prefix.rs:1-59`（非测试部分整体替换）、`:67-70`、`:116-123`（测试）
- Modify: `crates/lingxi-engine/src/candidates/completion.rs:1-51`
- Modify: `crates/lingxi-engine/src/candidates/sentence.rs:1-5`、`:31-33`、`:54-62`、`:95-176`（测试）
- Modify: `crates/lingxi-engine/src/candidates/assemble.rs:1-74`、`:81-181`（测试）
- Modify: `crates/lingxi-engine/src/explain.rs:1-119`
- Modify: `crates/lingxi-engine/src/engine.rs:1-16`（use）、`:109-189`、`:191-196`、`:252-258`
- Modify: `crates/lingxi-engine/tests/lattice_prop.rs:4-7`、`:39-51`
- Test: `crates/lingxi-engine/src/lexicon.rs` 的 `mod tests`；`arcs.rs` 新测试；其余既有测试全部原断言通过

**Interfaces:**
- Consumes: Task 1 无直接依赖（同一条线，按序执行）。
- Produces:
  - `pub const lingxi_engine::lexicon::USER_WORD_TAG: u32 = 0x8000_0000;`、`pub fn is_user(id: WordId) -> bool`、`pub fn user_index(id: WordId) -> u32`、`pub fn user_id(index: u32) -> WordId`
  - `#[derive(Clone, Copy)] pub struct Lexicon<'a> { pub base: &'a Dictionary, pub user: Option<&'a Dictionary> }`，方法：`new(base, user) -> Lexicon<'a>`；`lookup(&self, specs: &[SyllableSpec], base_limit: usize) -> Vec<WordId>`（base 按 (一元降序, id 升序) 取前 `base_limit`，user 全部追加为用户词 id）；`lookup_prefix(&self, specs, limit) -> Vec<WordId>`（只查 base）；`text(&self, id) -> Option<&'a str>`；`key_of(&self, id) -> Option<Vec<u16>>`；`find(&self, syllables: &[u16], text: &str) -> Option<WordId>`
  - `Scorer::new(lexicon: Lexicon<'a>, lm: Option<&'a LanguageModel>, config: &EngineConfig)`（Task 5 加 learner 参数）、`Scorer::for_base(base: &'a Base, config: &EngineConfig)`、`Scorer::lexicon(&self) -> Lexicon<'a>`
  - `Lattice::rebuild(&mut self, scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8], ctx: Context)`、`Lattice::push_key(&mut self, scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8])`
  - `arcs_into(lexicon: &Lexicon<'_>, config, keys, end) -> Vec<Arc>`（`top_words` 删除）
  - `rank(scorer: &Scorer<'_>, config, keys, ctx) -> Vec<Ranked>`
  - `completions(lattice: &Lattice, lexicon: &Lexicon<'_>, config) -> Vec<WordId>`（Task 6 再改）
  - `sentences(lattice: &Lattice, lexicon: &Lexicon<'_>, keys, limit) -> Vec<Sentence>`
  - `assemble(sentences, ranked, completions: &[WordId], key_count, lexicon: &Lexicon<'_>) -> Vec<Candidate>`（Task 6 再改）
  - `explain(lattice, scorer, keys, sentence_limit, max_losers) -> Explain`（去掉 `dict` 参数）
  - `Engine::lexicon(&self) -> Lexicon<'_>`、`Engine::scorer(&self) -> Scorer<'_>`（`pub(crate)`）

- [ ] **Step 1: 写失败测试**

新建 `crates/lingxi-engine/src/lexicon.rs`，先只放测试模块：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::sample_dictionary;
    use lingxi_dict::Entry;
    use lingxi_pinyin::{prefix_range, syllable_id};

    fn book(rows: &[(&str, &str)]) -> Dictionary {
        Dictionary::from_entries(
            rows.iter()
                .map(|(text, pinyin)| Entry::new(text, pinyin, 1).unwrap())
                .collect(),
        )
        .unwrap()
    }

    fn syl(names: &str) -> Vec<u16> {
        names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
    }

    fn exact(names: &str) -> Vec<SyllableSpec> {
        syl(names).into_iter().map(SyllableSpec::exact).collect()
    }

    #[test]
    fn user_ids_carry_the_high_bit() {
        assert!(is_user(user_id(3)) && !is_user(3));
        assert_eq!(user_index(user_id(3)), 3);
        assert_eq!(user_id(0), 0x8000_0000);
    }

    #[test]
    fn lookup_truncates_base_and_appends_every_user_word() {
        let base = sample_dictionary();
        let user = book(&[("昊", "hao"), ("蒿", "hao"), ("豪的", "hao de")]);
        let lexicon = Lexicon::new(&base, Some(&user));
        let ids = lexicon.lookup(&exact("hao"), 2);
        let texts: Vec<&str> = ids.iter().map(|&id| lexicon.text(id).unwrap()).collect();
        // base 一元最高的两个：好 8000、号 2000；用户词全部追加、不截断
        assert_eq!(&texts[..2], ["好", "号"]);
        assert_eq!(texts.len(), 4);
        assert!(ids[..2].iter().all(|&id| !is_user(id)));
        assert!(ids[2..].iter().all(|&id| is_user(id)));
        // 没有用户词典时就是 base
        let plain = Lexicon::new(&base, None);
        assert_eq!(plain.lookup(&exact("hao"), 2), ids[..2]);
    }

    #[test]
    fn lookup_orders_base_by_logp_then_id() {
        let base = sample_dictionary();
        let (lo, hi) = prefix_range("x").unwrap();
        let ids = Lexicon::new(&base, None).lookup(&[SyllableSpec::range(lo, hi)], 3);
        let names: Vec<&str> = ids.iter().map(|&id| base.text(id).unwrap()).collect();
        // 先 4000 与 行(xing) 4000 并列最高，按 id 升序；第三是 想 3500
        assert!(names[..2].contains(&"先") && names[..2].contains(&"行"), "{names:?}");
        assert_eq!(names[2], "想");
    }

    #[test]
    fn lookup_prefix_only_queries_base() {
        let base = sample_dictionary();
        let user = book(&[("中华小吃", "zhong hua xiao chi")]);
        let lexicon = Lexicon::new(&base, Some(&user));
        let ids = lexicon.lookup_prefix(&exact("zhong hua"), 4);
        let texts: Vec<&str> = ids.iter().map(|&id| lexicon.text(id).unwrap()).collect();
        assert_eq!(texts, ["中华人民共和国"]);
    }

    #[test]
    fn text_and_key_dispatch_on_the_tag() {
        let base = sample_dictionary();
        let user = book(&[("豪的", "hao de")]);
        let lexicon = Lexicon::new(&base, Some(&user));
        assert_eq!(lexicon.text(0), Some("啊"));
        assert_eq!(lexicon.text(user_id(0)), Some("豪的"));
        assert_eq!(lexicon.key_of(user_id(0)), Some(syl("hao de")));
        assert_eq!(lexicon.text(user_id(9)), None);
        assert_eq!(Lexicon::new(&base, None).text(user_id(0)), None);
        assert_eq!(Lexicon::new(&base, None).key_of(user_id(0)), None);
    }

    #[test]
    fn find_matches_syllables_and_text_in_either_book() {
        let base = sample_dictionary();
        let user = book(&[("豪的", "hao de")]);
        let lexicon = Lexicon::new(&base, Some(&user));
        let haode = base.entries().find(|e| e.text == "好的").unwrap().id;
        assert_eq!(lexicon.find(&syl("hao de"), "好的"), Some(haode));
        assert_eq!(lexicon.find(&syl("hao de"), "豪的"), Some(user_id(0)));
        // 同字不同音、同音不同字、空键、超长键都找不到
        assert_eq!(lexicon.find(&syl("hao di"), "好的"), None);
        assert_eq!(lexicon.find(&syl("hao de"), "号的"), None);
        assert_eq!(lexicon.find(&[], "好的"), None);
        assert_eq!(lexicon.find(&[1; 9], "好的"), None);
    }
}
```

在 `crates/lingxi-engine/src/lib.rs` 模块表加 `pub mod lexicon;`（`pub mod learner;` 之后），再导出区加 `pub use lexicon::Lexicon;`。

`crates/lingxi-engine/src/lattice/arcs.rs` 测试模块加一个新测试（`is_user`、`Lexicon` 的 use 放进测试模块头部：`use crate::lexicon::{Lexicon, is_user};`、`use lingxi_dict::Entry;`）：

```rust
    #[test]
    fn user_words_join_every_cell_beyond_the_base_limit() {
        let dict = sample_dictionary();
        let user = Dictionary::from_entries(vec![
            Entry::new("昊", "hao", 1).unwrap(),
            Entry::new("蒿", "hao", 1).unwrap(),
        ])
        .unwrap();
        let mut config = config("quanpin");
        config.span_candidates = 1;
        let arcs = arcs_into(&Lexicon::new(&dict, Some(&user)), &config, b"hao", 3);
        let exact: Vec<&Arc> = arcs
            .iter()
            .filter(|a| a.start == 0 && a.spelling.is_exact())
            .collect();
        // base 截到 1 个（好），两个用户词不参与截断
        assert_eq!(exact.len(), 3);
        assert_eq!(exact.iter().filter(|a| is_user(a.word.unwrap())).count(), 2);
        assert!(exact.iter().filter(|a| is_user(a.word.unwrap())).all(|a| a.logp == 0.0));
    }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine lexicon::`
Expected: 编译失败（`Lexicon`、`is_user` 等未定义）。

- [ ] **Step 3: 写 `lexicon.rs` 实现**

测试模块之前写入：

```rust
//! 两本词典的统一视图（spec §7.5，2026-09-24 修订（分期 4））：base（mmap 基座）与 user（学习层
//! 的用户词典）。用户词 id = `USER_WORD_TAG | 用户词典下标`，只在两次用户词典重建之间有效；重建只在
//! 合成为空时发生（spec §8.1）。lingxi-lm 查不到用户词 id，自然回退为一元 + 回退惩罚。
use lingxi_dict::{Dictionary, MAX_SYLLABLES, WordId};
use lingxi_pinyin::SyllableSpec;

/// 用户词 id 的高位标记。
pub const USER_WORD_TAG: u32 = 0x8000_0000;

pub fn is_user(id: WordId) -> bool {
    id & USER_WORD_TAG != 0
}

/// 用户词 id 在用户词典里的下标。
pub fn user_index(id: WordId) -> u32 {
    id & !USER_WORD_TAG
}

/// 用户词典下标 → 用户词 id。
pub fn user_id(index: u32) -> WordId {
    USER_WORD_TAG | index
}

/// 只有 base 与 user 两槽（第三本词典不做，spec §13）。
#[derive(Clone, Copy)]
pub struct Lexicon<'a> {
    pub base: &'a Dictionary,
    pub user: Option<&'a Dictionary>,
}

impl<'a> Lexicon<'a> {
    pub fn new(base: &'a Dictionary, user: Option<&'a Dictionary>) -> Lexicon<'a> {
        Lexicon { base, user }
    }

    /// base 部分按 (一元降序, id 升序) 取前 `base_limit`（每格取词数，spec §7.2），user 部分全部
    /// 追加、不参与截断。前缀候选传 `usize::MAX`。
    pub fn lookup(&self, specs: &[SyllableSpec], base_limit: usize) -> Vec<WordId> {
        let mut base: Vec<(WordId, f32)> = self
            .base
            .lookup(specs)
            .into_iter()
            .filter_map(|id| self.base.logp(id).map(|logp| (id, logp)))
            .collect();
        base.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
        base.truncate(base_limit);
        let mut out: Vec<WordId> = base.into_iter().map(|(id, _)| id).collect();
        if let Some(user) = self.user {
            out.extend(
                user.lookup(specs)
                    .into_iter()
                    .filter(|&index| index < USER_WORD_TAG)
                    .map(user_id),
            );
        }
        out
    }

    /// 词补全只查 base（v1，spec §7.3）。
    pub fn lookup_prefix(&self, specs: &[SyllableSpec], limit: usize) -> Vec<WordId> {
        self.base.lookup_prefix(specs, limit)
    }

    pub fn text(&self, id: WordId) -> Option<&'a str> {
        if is_user(id) {
            self.user?.text(user_index(id))
        } else {
            self.base.text(id)
        }
    }

    /// 规范音节键（按 id 高位分派到对应词典的 `key_of`）。
    pub fn key_of(&self, id: WordId) -> Option<Vec<u16>> {
        if is_user(id) {
            self.user?.key_of(user_index(id))
        } else {
            self.base.key_of(id)
        }
    }

    /// 按规范音节键与文本在两本词典里找同音同字词（先 base 后 user）：建词护栏与末词 id 重解析用。
    pub fn find(&self, syllables: &[u16], text: &str) -> Option<WordId> {
        if syllables.is_empty() || syllables.len() > MAX_SYLLABLES {
            return None;
        }
        let specs: Vec<SyllableSpec> = syllables.iter().map(|&s| SyllableSpec::exact(s)).collect();
        let in_base = self
            .base
            .lookup(&specs)
            .into_iter()
            .find(|&id| self.base.text(id) == Some(text));
        in_base.or_else(|| {
            let user = self.user?;
            user.lookup(&specs)
                .into_iter()
                .find(|&index| user.text(index) == Some(text))
                .map(user_id)
        })
    }
}
```

- [ ] **Step 4: `scorer.rs` 改持 `Lexicon`（整文件替换）**

`crates/lingxi-engine/src/scorer.rs` 全部替换为：

```rust
//! 转移分（spec §7.2）：一处定义，束搜索、前缀候选与 explain 共用。
//! 有语言模型：命中 bigram（句首查 `SSUC`）取其值，否则一元 + 回退惩罚；无模型：一元。
//! 再加拼写惩罚：路径上各类非精确边的条数 × 各自惩罚（占位弧不参与）。
use lingxi_dict::WordId;
use lingxi_lm::LanguageModel;

use crate::base::Base;
use crate::config::EngineConfig;
use crate::dag::SpellingStats;
use crate::lattice::arcs::Arc;
use crate::lexicon::Lexicon;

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
    lexicon: Lexicon<'a>,
    lm: Option<&'a LanguageModel>,
    backoff_penalty: f32,
    penalties: Penalties,
}

impl<'a> Scorer<'a> {
    pub fn new(
        lexicon: Lexicon<'a>,
        lm: Option<&'a LanguageModel>,
        config: &EngineConfig,
    ) -> Scorer<'a> {
        Scorer {
            lexicon,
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

    /// 只有基座、没有用户词典的计分器。
    pub fn for_base(base: &'a Base, config: &EngineConfig) -> Scorer<'a> {
        Scorer::new(Lexicon::new(&base.dict, None), base.lm.as_ref(), config)
    }

    /// 打分所查的两本词典；词图取词、整句文本与前缀候选都经它。
    pub fn lexicon(&self) -> Lexicon<'a> {
        self.lexicon
    }

    pub fn has_model(&self) -> bool {
        self.lm.is_some()
    }

    pub fn unigram(&self, word: WordId) -> f32 {
        self.lexicon.base.logp(word).unwrap_or(MISSING_LOGP)
    }

    /// `abbrev × ABBREV_PENALTY + partial × PARTIAL_PENALTY + fuzzy × FUZZY_PENALTY +
    /// correction × CORRECTION_PENALTY`（spec §7.2）；按条数线性累加，不看位置。
    /// 全精确时直接返回 +0.0：`0 × 负惩罚` 得 −0.0，explain 会打印「-0.00」。
    pub fn spelling_penalty(&self, spelling: &SpellingStats) -> f32 {
        if spelling.is_exact() {
            return 0.0;
        }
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lattice::arcs::placeholder;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};

    fn id(base: &Base, text: &str) -> WordId {
        base.dict.entries().find(|e| e.text == text).unwrap().id
    }

    fn plain() -> Base {
        Base::from_dictionary(sample_dictionary())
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
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        let (wo, xian, xian2) = (id(&base, "我"), id(&base, "线"), id(&base, "先"));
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
        let base = plain();
        let config = EngineConfig {
            abbrev_penalty: -1.0,
            partial_penalty: -10.0,
            fuzzy_penalty: -100.0,
            correction_penalty: -1000.0,
            ..EngineConfig::default()
        };
        let scorer = Scorer::for_base(&base, &config);
        let stats = SpellingStats {
            abbrev: 2,
            partial: 1,
            fuzzy: 3,
            correction: 1,
            exact_keys: 9,
        };
        assert_eq!(scorer.spelling_penalty(&stats), -1312.0);
        assert_eq!(scorer.spelling_penalty(&exact()), 0.0);
        // 是 +0.0 而不是 0 × 负惩罚得到的 −0.0：explain 不打印「-0.00」，`total_cmp` 也不区分
        assert!(scorer.spelling_penalty(&exact()).is_sign_positive());
        let d = EngineConfig::default();
        let defaults = Scorer::for_base(&base, &d);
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
        let scorer = Scorer::for_base(&base, &config);
        let wo = id(&base, "我");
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
        let base = plain();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        assert_eq!(
            scorer.transition(Context::Start, &placeholder(1, -30.0)),
            -30.0
        );
    }

    #[test]
    fn without_model_transition_is_unigram() {
        let base = plain();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        let wo = id(&base, "我");
        assert!(!scorer.has_model());
        let arc = word_arc(wo, exact());
        assert_eq!(
            scorer.transition(Context::Start, &arc),
            base.dict.logp(wo).unwrap()
        );
        assert_eq!(
            scorer.transition(Context::Word(3), &arc),
            base.dict.logp(wo).unwrap()
        );
    }

    #[test]
    fn missing_word_gets_floor_not_panic() {
        let base = plain();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        assert_eq!(scorer.unigram(9999), MISSING_LOGP);
        assert_eq!(
            scorer.transition(Context::Start, &word_arc(9999, exact())),
            MISSING_LOGP
        );
    }

    #[test]
    fn exposes_the_lexicon_it_scores_with() {
        let base = plain();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        assert_eq!(scorer.lexicon().text(0), Some("啊"));
        assert!(scorer.lexicon().user.is_none());
    }
}
```

- [ ] **Step 5: 词图吃 `&Scorer`（`lattice/mod.rs`）**

删第 11 行 `use crate::base::Base;`。第 49–93 行（`rebuild`、`push_key`、`extend`）替换为：

```rust
    pub fn rebuild(&mut self, scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8], ctx: Context) {
        *self = Lattice::new(ctx);
        for end in 1..=keys.len() {
            self.extend(scorer, config, &keys[..end]);
        }
    }

    /// `keys` 是加上新键后的全部剩余键。长度与节点数不符（调用方失配）时整体重放，不 panic。
    pub fn push_key(&mut self, scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8]) {
        if keys.len() != self.nodes.len() {
            let ctx = self.ctx;
            return self.rebuild(scorer, config, keys, ctx);
        }
        self.extend(scorer, config, keys);
    }

    /// 前提：`keys.len() == self.nodes.len()`。取词经 `scorer` 的 `Lexicon`（base 与用户两本）。
    fn extend(&mut self, scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8]) {
        let end = keys.len();
        let mut arcs = arcs_into(&scorer.lexicon(), config, keys, end);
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

测试模块：头部加 `use crate::base::Base;`；`built` 辅助改为

```rust
    fn built(base: &Base, config: &EngineConfig, keys: &[u8]) -> Lattice {
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&Scorer::for_base(base, config), config, keys, Context::Start);
        lattice
    }
```

`pop_key_restores_previous_state` 里 `lattice.push_key(&base, &cfg, b"woaib");` 改为 `lattice.push_key(&Scorer::for_base(&base, &cfg), &cfg, b"woaib");`；`mismatched_push_falls_back_to_rebuild` 里 `lattice.push_key(&base, &cfg, b"woai");` 改为 `lattice.push_key(&Scorer::for_base(&base, &cfg), &cfg, b"woai");`。

- [ ] **Step 6: 弧查 `Lexicon`（`lattice/arcs.rs`）**

第 6 行 `use lingxi_dict::{Dictionary, WordId};` 改为 `use lingxi_dict::WordId;`；第 8 行 `use lingxi_pinyin::{InputScheme, SyllableSpec, is_initial};` 改为 `use lingxi_pinyin::{InputScheme, is_initial};`；在 `use crate::dag::…` 之后加 `use crate::lexicon::Lexicon;`。第 26–27 行 `logp` 字段注释改为：

```rust
    /// 词弧：base 词的一元对数概率（只供展示，打分走 `Scorer`），用户词为 0；占位弧存占位分。
    pub logp: f32,
```

第 36–73 行 `arcs_into` 替换为：

```rust
/// 终点恰为 `end` 的全部真实弧。`keys` 必须正好是前缀 `keys[..end]`——节点只看前缀，这是
/// 增量正确性的前提；长度不符时按 `keys` 的实际长度算，不 panic。每格 base 取前
/// `span_limit` 个、用户词全部追加（spec §7.2）。
pub fn arcs_into(lexicon: &Lexicon<'_>, config: &EngineConfig, keys: &[u8], end: usize) -> Vec<Arc> {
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
            for word in lexicon.lookup(&path.specs, limit) {
                arcs.push(Arc {
                    start,
                    end,
                    word: Some(word),
                    spelling: path.spelling,
                    tail,
                    bounds: path.bounds.clone(),
                    logp: lexicon.base.logp(word).unwrap_or(0.0),
                });
            }
        }
    }
    arcs
}
```

删除第 99–109 行的 `top_words`（它的截断语义由 `Lexicon::lookup` 承接，测试已移到 `lexicon::tests::lookup_orders_base_by_logp_then_id`）。

测试模块：头部 `use super::*;` 之后加 `use crate::lexicon::{Lexicon, is_user};`、`use lingxi_dict::{Dictionary, Entry};` 与辅助

```rust
    fn lex(dict: &Dictionary) -> Lexicon<'_> {
        Lexicon::new(dict, None)
    }
```

把 `arcs_into(&dict, ` 全部改为 `arcs_into(&lex(&dict), `（`xiaohe_hcde_has_word_and_char_arcs_into_four`、`quanpin_xian_marks_tail_half_and_exact_split`、`shuangpin_single_trailing_key_is_tail`、`nothing_into_unreadable_key_and_placeholder_shape`、`abbrev_cells_get_the_larger_limit` 两处、`arcs_never_start_on_a_separator`、`correction_arcs_carry_their_count` 两处，共 9 处，`replace_all` 即可）；删除测试 `top_words_truncates_by_logp_then_id`（第 231–245 行）。Step 1 的新测试放在模块末尾。

- [ ] **Step 7: 前缀候选、补全、整句、组装、explain 改查 `Lexicon`**

`crates/lingxi-engine/src/candidates/prefix.rs` 第 1–59 行替换为：

```rust
//! 前缀候选（spec §7.3 第 2 条）：从剩余键起点出发的每条音节路径查 base 与用户两本词典，按
//! (覆盖长, 每条边都是 Exact 的词在前, 转移分, id) 排序，按文本去重。转移分与 §7.2 同一套（`Scorer`）。
use std::collections::HashSet;

use lingxi_dict::WordId;

use crate::config::EngineConfig;
use crate::dag::paths_from;
use crate::lexicon::Lexicon;
use crate::scorer::{Context, Scorer};

#[derive(Clone, Debug, PartialEq)]
pub struct Ranked {
    pub word_id: WordId,
    pub key_span: usize,
    pub syllables: usize,
    pub exact: bool,
    pub score: f32,
}

pub fn rank(scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8], ctx: Context) -> Vec<Ranked> {
    let lexicon = scorer.lexicon();
    let mut ranked = Vec::new();
    for path in paths_from(
        config.scheme,
        &config.edge_options(),
        keys,
        0,
        config.max_word_syllables,
        config.max_paths_per_start,
    ) {
        let exact = path.spelling.is_exact();
        for word_id in lexicon.lookup(&path.specs, usize::MAX) {
            ranked.push(Ranked {
                word_id,
                key_span: path.key_end(),
                syllables: path.specs.len(),
                exact,
                score: scorer.breakdown(ctx, word_id, &path.spelling).score,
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
    dedupe_by_text(&lexicon, ranked)
}

fn dedupe_by_text(lexicon: &Lexicon<'_>, ranked: Vec<Ranked>) -> Vec<Ranked> {
    let mut seen: HashSet<&str> = HashSet::new();
    ranked
        .into_iter()
        .filter(|r| lexicon.text(r.word_id).is_some_and(|text| seen.insert(text)))
        .collect()
}
```

测试模块：头部加 `use crate::base::Base;`；`ranked` 辅助改为

```rust
    fn ranked(base: &Base, scheme: &str, keys: &[u8], ctx: Context) -> Vec<Ranked> {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        rank(&Scorer::for_base(base, &config), &config, keys, ctx)
    }
```

`correction_words_fall_into_the_second_tier` 里 `let r = rank(&base, &corrected, b"gao", Context::Start);` 改为 `let r = rank(&Scorer::for_base(&base, &corrected), &corrected, b"gao", Context::Start);`。

`crates/lingxi-engine/src/candidates/completion.rs` 第 1–51 行（到测试辅助 `completed` 为止）替换为：

```rust
//! 词补全（spec §7.3，2026-09-23 修订（分期 3.5））：只在输入末尾算，只作候选，不进整句与词图。
//!
//! 触发：末节点的束中存在一条不含占位弧、每条弧都全 `Exact`、音节总数 ≥
//! `completion_min_syllables` 的全覆盖路径（全覆盖路径都从剩余键起点 0 出发）。只取其中分数最高
//! 的一条，以它的音节序列（各弧词的规范键依次拼接）调 `Lexicon::lookup_prefix`（只查 base），取
//! `completion_candidates` 条。多路径补全等 `SpanCache`（分期 5）。
use lingxi_dict::WordId;
use lingxi_pinyin::SyllableSpec;

use crate::config::EngineConfig;
use crate::lattice::{Lattice, Trace};
use crate::lexicon::Lexicon;

pub fn completions(lattice: &Lattice, lexicon: &Lexicon<'_>, config: &EngineConfig) -> Vec<WordId> {
    let best = lattice
        .best_traces(usize::MAX)
        .iter()
        .filter_map(|trace| exact_syllables(trace, lexicon))
        .find(|syllables| syllables.len() >= config.completion_min_syllables);
    let Some(syllables) = best else {
        return Vec::new();
    };
    let specs: Vec<SyllableSpec> = syllables.into_iter().map(SyllableSpec::exact).collect();
    lexicon.lookup_prefix(&specs, config.completion_candidates)
}

/// 路径全由全 `Exact` 的词弧组成时，返回它的音节序列；含占位弧或非精确弧返回 None。
fn exact_syllables(trace: &Trace<'_>, lexicon: &Lexicon<'_>) -> Option<Vec<u16>> {
    let mut syllables = Vec::new();
    for arc in &trace.arcs {
        let word = arc.word.filter(|_| arc.spelling.is_exact())?;
        syllables.extend(lexicon.key_of(word)?);
    }
    Some(syllables)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::scorer::{Context, Scorer};
    use crate::testkit::sample_base_with_lm;
    use lingxi_pinyin::InputScheme;

    fn completed(base: &Base, config: &EngineConfig, keys: &[u8]) -> Vec<String> {
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&Scorer::for_base(base, config), config, keys, Context::Start);
        completions(&lattice, &Lexicon::new(&base.dict, None), config)
            .into_iter()
            .map(|id| base.dict.text(id).unwrap().to_string())
            .collect()
    }
```

（其后两个测试不变。）

`crates/lingxi-engine/src/candidates/sentence.rs`：第 3 行 `use lingxi_dict::{Dictionary, WordId};` 改为 `use lingxi_dict::WordId;`，第 5 行后加 `use crate::lexicon::Lexicon;`；`sentences` 签名改为 `pub fn sentences(lattice: &Lattice, lexicon: &Lexicon<'_>, keys: &[u8], limit: usize) -> Vec<Sentence>`，函数体里 `from_trace(&trace, dict, keys)` 改为 `from_trace(&trace, lexicon, keys)`；`from_trace` 签名改为 `fn from_trace(trace: &Trace<'_>, lexicon: &Lexicon<'_>, keys: &[u8]) -> Sentence`，其中 `dict.text(word)` 改为 `lexicon.text(word)`。测试模块：头部加 `use crate::scorer::Scorer;`；`built` 辅助里 `lattice.rebuild(base, &config, keys, Context::Start);` 改为 `lattice.rebuild(&Scorer::for_base(base, &config), &config, keys, Context::Start);`；加辅助

```rust
    fn lex(base: &Base) -> Lexicon<'_> {
        Lexicon::new(&base.dict, None)
    }
```

并把 5 处 `sentences(&lattice, &base.dict, ` 改为 `sentences(&lattice, &lex(&base), `；`n_best_puts_more_exact_keys_first_then_score` 里的 `lattice.rebuild(&base, &config, b"dadande", Context::Start);` 改为 `lattice.rebuild(&Scorer::for_base(&base, &config), &config, b"dadande", Context::Start);`。

`crates/lingxi-engine/src/candidates/assemble.rs`：第 5 行 `use lingxi_dict::{Dictionary, WordId};` 改为 `use lingxi_dict::WordId;`，并加 `use crate::lexicon::Lexicon;`；`assemble` 的最后一个参数改为 `lexicon: &Lexicon<'_>`，函数体里 `dict.text(` 全改为 `lexicon.text(`，`sentence_candidate(sentence, dict)` 改为 `sentence_candidate(sentence, lexicon)`；`sentence_candidate` 签名改为 `fn sentence_candidate(sentence: &Sentence, lexicon: &Lexicon<'_>) -> Candidate`，其中 `dict.text(word_id)` 改为 `lexicon.text(word_id)`。测试模块：头部加 `use crate::scorer::Scorer;`；`list` 辅助改为

```rust
    fn list(base: &Base, scheme: &str, keys: &[u8]) -> Vec<Candidate> {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let scorer = Scorer::for_base(base, &config);
        let lexicon = scorer.lexicon();
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        let s = sentences(&lattice, &lexicon, keys, 3);
        let r = rank(&scorer, &config, keys, Context::Start);
        let c = completions(&lattice, &lexicon, &config);
        assemble(&s, &r, &c, keys.len(), &lexicon)
    }
```

`completions_come_last_cover_all_keys_and_dedupe` 里 `assemble(&[], &rank_of(&base, b"zhonghua"), &words, 8, &base.dict)` 改为 `assemble(&[], &rank_of(&base, b"zhonghua"), &words, 8, &Lexicon::new(&base.dict, None))`；`rank_of` 改为

```rust
    fn rank_of(base: &Base, keys: &[u8]) -> Vec<Ranked> {
        let config = EngineConfig::default();
        rank(&Scorer::for_base(base, &config), &config, keys, Context::Start)
    }
```

`crates/lingxi-engine/src/explain.rs` 第 3 行 `use lingxi_dict::Dictionary;` 改为 `use crate::lexicon::Lexicon;`；第 29–119 行（`explain`、`trace_arcs`、`trace_text`、`raw`）替换为：

```rust
pub(crate) fn explain(
    lattice: &Lattice,
    scorer: &Scorer<'_>,
    keys: &[u8],
    sentence_limit: usize,
    max_losers: usize,
) -> Explain {
    let lexicon = scorer.lexicon();
    // 与候选列表同一选法：`sentences` 按文本去重取前 K 条再分层排序，首条即中选
    let Some(chosen_text) = sentences(lattice, &lexicon, keys, sentence_limit)
        .into_iter()
        .next()
        .map(|s| s.text)
    else {
        return Explain::default();
    };
    let traces = lattice.best_traces(usize::MAX);
    // `sentences` 按文本去重时保留分数最高的那条 trace，这里同样取同文本的第一条
    let Some(chosen_trace) = traces
        .iter()
        .find(|t| trace_text(t, &lexicon, keys) == chosen_text)
    else {
        return Explain::default();
    };
    let chosen = trace_arcs(chosen_trace, lattice.context(), scorer, &lexicon, keys);
    let mut losers: Vec<(String, f32)> = Vec::new();
    for trace in &traces {
        let text = trace_text(trace, &lexicon, keys);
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
    lexicon: &Lexicon<'_>,
    keys: &[u8],
) -> Vec<ArcTrace> {
    let mut ctx = initial;
    let mut total = 0.0;
    let mut out = Vec::with_capacity(trace.arcs.len());
    for arc in &trace.arcs {
        let (text, unigram, transition, spelling) = match arc.word {
            Some(word) => {
                let t = scorer.breakdown(ctx, word, &arc.spelling);
                ctx = Context::Word(word);
                let text = lexicon.text(word).unwrap_or("").to_string();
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
    out
}

fn trace_text(trace: &Trace<'_>, lexicon: &Lexicon<'_>, keys: &[u8]) -> String {
    trace
        .arcs
        .iter()
        .map(|arc| match arc.word {
            Some(word) => lexicon.text(word).unwrap_or("").to_string(),
            None => raw(keys, arc.start, arc.end),
        })
        .collect()
}

fn raw(keys: &[u8], start: usize, end: usize) -> String {
    String::from_utf8_lossy(keys.get(start..end).unwrap_or(&[])).into_owned()
}
```

- [ ] **Step 8: 引擎经 `Lexicon` / `Scorer` 取词与打分（`engine.rs`）**

第 1–16 行的 use 区：删 `use crate::constants::SENTENCE_ALTERNATIVES;`，改为 `use crate::constants::{EXPLAIN_LOSERS, SENTENCE_ALTERNATIVES};`，并加 `use crate::lexicon::Lexicon;`。第 109–175 行（`predictions` 到 `candidate_list`）替换为：

```rust
    /// 当前上下文词的 bigram 后继；无语言模型或无上下文词为空。何时展示由宿主决定。
    pub fn predictions(&self, limit: usize) -> Vec<Candidate> {
        let (Some(lm), Some(word)) = (self.base.lm.as_ref(), self.context_word()) else {
            return Vec::new();
        };
        let lexicon = self.lexicon();
        lm.successors(Some(word), limit)
            .into_iter()
            .filter(|(word_id, _)| (*word_id as usize) < self.base.dict.len())
            .map(|(word_id, _)| Candidate {
                text: TextRef::Static { word_id },
                key_span: 0,
                kind: kind_of(&lexicon, word_id),
            })
            .collect()
    }

    pub fn resolve<'a>(&'a self, text: &'a TextRef) -> &'a str {
        match text {
            TextRef::Static { word_id } => self.lexicon().text(*word_id).unwrap_or(""),
            TextRef::Owned(owned) => owned,
        }
    }

    /// base 与用户两本词典的统一视图（Task 8 起带上 learner 的用户词典）。
    pub(crate) fn lexicon(&self) -> Lexicon<'_> {
        Lexicon::new(&self.base.dict, None)
    }

    /// 计分器：词图、前缀候选、补全与 explain 共用。
    pub(crate) fn scorer(&self) -> Scorer<'_> {
        Scorer::for_base(&self.base, &self.config)
    }

    /// 中选路径的逐弧分数拆解与落选整句；没有键时为空。
    pub fn explain(&self) -> crate::explain::Explain {
        crate::explain::explain(
            &self.lattice,
            &self.scorer(),
            &self.composition.keys,
            SENTENCE_ALTERNATIVES,
            EXPLAIN_LOSERS,
        )
    }

    fn candidate_list(&self) -> (Vec<Sentence>, Vec<Candidate>) {
        let scorer = self.scorer();
        let lexicon = scorer.lexicon();
        let keys = &self.composition.keys;
        let sentences = sentences(&self.lattice, &lexicon, keys, SENTENCE_ALTERNATIVES);
        let ranked = rank(&scorer, &self.config, keys, self.context());
        let completions = completions(&self.lattice, &lexicon, &self.config);
        let candidates = assemble(&sentences, &ranked, &completions, keys.len(), &lexicon);
        (sentences, candidates)
    }
```

（`sentence_list` 随之删除。）第 185–196 行 `relattice` 与 `push_key` 替换为：

```rust
    fn relattice(&mut self) {
        let ctx = self.context();
        let scorer = Scorer::for_base(&self.base, &self.config);
        self.lattice
            .rebuild(&scorer, &self.config, &self.composition.keys, ctx);
    }

    fn push_key(&mut self, key: u8) {
        if self.composition.push_key(key, self.config.max_keys) == Push::Pushed {
            let scorer = Scorer::for_base(&self.base, &self.config);
            self.lattice
                .push_key(&scorer, &self.config, &self.composition.keys);
        }
    }
```

第 252–258 行 `kind_of` 替换为：

```rust
fn kind_of(lexicon: &Lexicon<'_>, word_id: WordId) -> CandidateKind {
    if lexicon.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
        CandidateKind::Char
    } else {
        CandidateKind::Word
    }
}
```

`engine.rs` 测试 `resolves_owned_and_static_text` 末尾追加一行（用户词 id 在没有用户词典时解析为空串，不 panic）：

```rust
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 0x8000_0000 }), "");
```

- [ ] **Step 9: `lattice_prop.rs` 改用 `&Scorer`**

第 4–7 行 use 区加 `use lingxi_engine::scorer::Scorer;`。第 39–51 行里：在 `let config = config_for(...);` 之后加 `let scorer = Scorer::for_base(&base, &config);`；`incremental.push_key(&base, &config, &full[..end]);` 改为 `incremental.push_key(&scorer, &config, &full[..end]);`；`rebuilt.rebuild(&base, &config, &full, Context::Start);` 改为 `rebuilt.rebuild(&scorer, &config, &full, Context::Start);`；`short.rebuild(&base, &config, &a, Context::Start);` 改为 `short.rebuild(&scorer, &config, &a, Context::Start);`。

- [ ] **Step 10: 跑测试确认通过**

Run: `cargo test -p lingxi-engine`
Expected: 全部通过（新增 `lexicon::tests` 6 条、`arcs::tests::user_words_join_every_cell_beyond_the_base_limit`；既有断言一条未改）。
Run: `cargo test --workspace && cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 全绿、干净。
Run: `grep -n "self.base.dict.text\|fn arcs_into(dict\|fn completions(lattice: &Lattice, dict\|fn sentences(lattice: &Lattice, dict" crates/lingxi-engine/src/engine.rs crates/lingxi-engine/src/lattice/arcs.rs crates/lingxi-engine/src/candidates/*.rs`
Expected: 无输出（非测试代码里的单词典入口全部换成 `Lexicon`；测试里对 base 词的 `base.dict.text` 保留）。

- [ ] **Step 11: 提交**

```bash
git add crates/lingxi-engine/src/lexicon.rs crates/lingxi-engine/src/lib.rs crates/lingxi-engine/src/scorer.rs crates/lingxi-engine/src/lattice/mod.rs crates/lingxi-engine/src/lattice/arcs.rs crates/lingxi-engine/src/candidates/prefix.rs crates/lingxi-engine/src/candidates/completion.rs crates/lingxi-engine/src/candidates/sentence.rs crates/lingxi-engine/src/candidates/assemble.rs crates/lingxi-engine/src/explain.rs crates/lingxi-engine/src/engine.rs crates/lingxi-engine/tests/lattice_prop.rs
git commit -m "refactor: Lexicon 统一 base 与用户两本词典，替换全部单词典查词位置"
```

---

### Task 4: R1——整句只按「含简拼 / 半音节」分层

spec §7.3 第 1 条（裁决 R1）：整句 K 条先按 `abbrev + partial == 0` 分层（第一层在前），层内按分数降序；模糊音与纠错句与全精确句同在第一层，只靠拼写惩罚比分。实现：`lattice::Trace` 与 `Sentence` 增加 abbrev、partial 条数的累加字段，排序键换成分层字段；两条 tier 黄金用例翻转。`Trace.exact_keys` 保留（束内平局仍用它），`Sentence.exact_keys` 删除（不再有读者）。默认配置下（模糊音、纠错全关）整句只可能因简拼 / 半音节分层，结果预期不变，差异由 Task 25 Step 1 判定。

**Files:**
- Modify: `crates/lingxi-engine/src/lattice/mod.rs:23-30`（`Trace`）、`:112-129`（`trace`）、测试模块末尾
- Modify: `crates/lingxi-engine/src/candidates/sentence.rs:14-52`（`Sentence`、排序）、`:82-92`（`from_trace` 的结构体字面量）、`:164-182`（测试）
- Modify: `crates/lingxi-engine/src/preedit.rs:53-65`（测试辅助 `sentence`）
- Modify: `crates/lingxi-engine/tests/golden.rs:383-429`（两条用例翻转）
- Modify: `crates/lingxi-cli/tests/cli.rs:298-300`（过时注释）
- Test: 上述文件

**Interfaces:**
- Consumes: Task 3 的 `Lattice::rebuild(&Scorer, …)`、`sentences(lattice, &Lexicon, keys, limit)`。
- Produces: `Trace { score, exact_keys, abbrev: u16, partial: u16, arcs }`；`Sentence { text, score, abbrev: u16, partial: u16, key_span, single_word, all_raw, last_word, word_count, bounds }` 与 `Sentence::loose(&self) -> bool`（`abbrev > 0 || partial > 0`）。Task 7 在 `Sentence` 上再加 `parts`。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-engine/src/lattice/mod.rs` 测试模块末尾加：

```rust
    #[test]
    fn abbrev_and_partial_counts_accumulate_along_the_path() {
        let cfg = config("quanpin");
        let with_lm = sample_base_with_lm();
        // nih：你好 走 [ni, h]，h 是声母简拼
        let best = &built(&with_lm, &cfg, b"nih").best_traces(1)[0];
        assert_eq!((best.abbrev, best.partial), (1, 0));
        // xia（无语言模型）：末尾半音节 xia → 先
        let plain = Base::from_dictionary(sample_dictionary());
        let best = &built(&plain, &cfg, b"xia").best_traces(1)[0];
        assert_eq!((best.abbrev, best.partial), (0, 1));
        let best = &built(&with_lm, &cfg, b"woaibeijing").best_traces(1)[0];
        assert_eq!((best.abbrev, best.partial), (0, 0));
    }
```

`crates/lingxi-engine/src/candidates/sentence.rs` 测试模块：把 `n_best_puts_more_exact_keys_first_then_score` 整条替换为下面两条：

```rust
    #[test]
    fn n_best_puts_abbrev_free_sentences_first_then_score() {
        // 简拼惩罚置 0：「大道安的」（中间 d 是简拼）分最高，但含简拼，排到第二层
        let base = sample_base_with_lm();
        let config = EngineConfig {
            abbrev_penalty: 0.0,
            ..EngineConfig::new(InputScheme::QuanPin)
        };
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&Scorer::for_base(&base, &config), &config, b"dadande", Context::Start);
        let s = sentences(&lattice, &lex(&base), b"dadande", 3);
        let texts: Vec<&str> = s.iter().map(|x| x.text.as_str()).collect();
        assert_eq!(texts, ["大胆得", "大胆地", "大道安的"]);
        assert_eq!(s.iter().map(|x| x.abbrev).collect::<Vec<_>>(), [0, 0, 1]);
        assert_eq!(s.iter().map(|x| x.loose()).collect::<Vec<_>>(), [false, false, true]);
        assert!(s[2].score > s[0].score && s[0].score >= s[1].score);
    }

    #[test]
    fn fuzzy_sentences_share_the_first_tier_and_compete_on_score() {
        // R1：模糊音句不因 exact_keys 少而掉层；「中国」（z→zh）分数高于全精确的「总国」
        let base = sample_base_with_lm();
        let mut config = EngineConfig::new(InputScheme::QuanPin);
        config.set("fuzzy_z_zh", "1").unwrap();
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&Scorer::for_base(&base, &config), &config, b"zongguo", Context::Start);
        let s = sentences(&lattice, &lex(&base), b"zongguo", 3);
        assert_eq!(s[0].text, "中国");
        assert!(!s[0].loose());
    }
```

`crates/lingxi-engine/tests/golden.rs`：第 383–398 行 `fuzzy_z_zh_sentence_stays_in_tier_behind_an_exact_rival` 整条替换为：

```rust
#[test]
fn fuzzy_z_zh_sentence_ranks_by_score_against_an_exact_rival() {
    // 固定件有「总 zong」：zongguo 既能全精确读成「总国」，也能经 z→zh 模糊读成「中国」。
    // 不开模糊音时「中国」不在整句层
    let mut plain = engine_lm("quanpin");
    let frame = type_keys(&mut plain, "zongguo");
    assert!(!sentence_tier(&plain, &frame).contains(&"中国"));
    let mut fuzzy = engine_lm_tuned("quanpin", &[("fuzzy_z_zh", "1")]);
    let frame = type_keys(&mut fuzzy, "zongguo");
    let tier = sentence_tier(&fuzzy, &frame);
    // R1（spec §7.3 第 1 条，2026-09-24 修订（分期 4））：整句只按「含简拼 / 半音节」分层，模糊音句与
    // 全精确句同在第一层按分数比：「中国」（一个词，扣一份模糊音惩罚）高于「总国」（两次回退）
    assert_eq!(tier[0], "中国", "{tier:?}");
}
```

第 413–429 行 `one_neighbor_key_typo_sentence_stays_in_tier_behind_an_exact_rival` 整条替换为：

```rust
#[test]
fn one_neighbor_key_typo_sentence_ranks_by_score_against_an_exact_rival() {
    // 固定件有「高 gao」：nigao 既能全精确读成「你高」，也能经 g→h 纠错读成「你好」
    let mut off = engine_lm("quanpin");
    let frame = type_keys(&mut off, "nigao");
    assert_ne!(texts(&off, &frame)[0], "你好");
    assert!(!sentence_tier(&off, &frame).contains(&"你好"));
    let mut engine = engine_lm_tuned("quanpin", &[("correction_enabled", "1")]);
    let frame = type_keys(&mut engine, "nigao");
    let tier = sentence_tier(&engine, &frame);
    // R1：纠错句与全精确句同层按分数比；「你好」（句首 bigram 加一份纠错惩罚）高于「你高」
    assert_eq!(tier[0], "你好", "{tier:?}");
    assert!(tier.contains(&"你高"), "{tier:?}");
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine --test golden -- ranks_by_score`
Expected: 2 条 FAIL（现行按 `exact_keys` 分层，`总国` / `你高` 在前）。
Run: `cargo test -p lingxi-engine lattice::tests::abbrev_and_partial`
Expected: 编译失败（`Trace` 没有 `abbrev` 字段）。

- [ ] **Step 3: 写实现**

`lattice/mod.rs` 第 23–30 行 `Trace` 替换为：

```rust
/// 从终点回溯出的一条全覆盖路径，弧按从前到后排列。
#[derive(Clone, Debug, PartialEq)]
pub struct Trace<'a> {
    pub score: f32,
    /// 整条路径 `Exact` 边覆盖的键数（束内同分时的次序键）。
    pub exact_keys: u16,
    /// 整条路径上简拼格子与末尾半音节格子的条数：整句候选按「二者之和是否为 0」分层（spec §7.3 R1）。
    pub abbrev: u16,
    pub partial: u16,
    pub arcs: Vec<&'a Arc>,
}
```

`trace` 函数末尾（第 123–128 行 `arcs.reverse();` 与构造 `Trace` 处）改为：

```rust
        arcs.reverse();
        let (abbrev, partial) = arcs.iter().fold((0u16, 0u16), |(a, p), arc| {
            (
                a.saturating_add(u16::from(arc.spelling.abbrev)),
                p.saturating_add(u16::from(arc.spelling.partial)),
            )
        });
        Trace {
            score: path.score,
            exact_keys: path.exact_keys,
            abbrev,
            partial,
            arcs,
        }
```

`candidates/sentence.rs` 第 14–29 行 `Sentence` 里的

```rust
    /// 路径上 `Exact` 边覆盖的键数：整句候选按 (它降序, 分数降序) 排。
    pub exact_keys: u16,
```

替换为

```rust
    /// 路径上简拼与末尾半音节格子的条数：整句候选先按「二者之和为 0」分层（R1），层内按分数降序。
    pub abbrev: u16,
    pub partial: u16,
```

并在 `pub struct Sentence { … }` 之后加：

```rust
impl Sentence {
    /// 含简拼或末尾半音节：R1 的第二层。模糊音与纠错不算（spec §7.3 第 1 条）。
    pub fn loose(&self) -> bool {
        self.abbrev > 0 || self.partial > 0
    }
}
```

第 31–52 行 `sentences` 的文档注释与排序改为：

```rust
/// 终点路径按分数降序、按文本去重取前 `limit` 条，再按 (是否含简拼 / 半音节, 分数降序) 稳定排序
/// （spec §7.3 R1）：模糊音与纠错句与全精确句同层，只靠拼写惩罚比分。没有键时为空。
pub fn sentences(lattice: &Lattice, lexicon: &Lexicon<'_>, keys: &[u8], limit: usize) -> Vec<Sentence> {
    let mut out: Vec<Sentence> = Vec::new();
    for trace in lattice.best_traces(usize::MAX) {
        let sentence = from_trace(&trace, lexicon, keys);
        if out.iter().any(|s| s.text == sentence.text) {
            continue;
        }
        out.push(sentence);
        if out.len() >= limit {
            break;
        }
    }
    // 这 K 条也是（lingxi-ai 的）SentenceScorer 的输入集合：重打分的接缝在此。
    out.sort_by(|a, b| {
        a.loose()
            .cmp(&b.loose())
            .then(b.score.total_cmp(&a.score))
    });
    out
}
```

`from_trace` 结构体字面量里的 `exact_keys: trace.exact_keys,` 替换为 `abbrev: trace.abbrev,` 与 `partial: trace.partial,` 两行。

`crates/lingxi-engine/src/preedit.rs` 测试辅助 `sentence` 里的 `exact_keys: 0,` 替换为 `abbrev: 0,` 与 `partial: 0,` 两行。

`crates/lingxi-cli/tests/cli.rs` 第 298–300 行注释

```rust
    // 第 4 列是扰动位置（不评分）；vei 是 bei 的邻键错（b→v）。不用 nigao：固定件有「高 gao」，
    // 现行整句分层让全精确的「你高」先于纠错句「你好」（spec §13 整句分层待定）
```

改为

```rust
    // 第 4 列是扰动位置（不评分）；vei 是 bei 的邻键错（b→v），没有全精确的竞争句
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-engine && cargo test -p lingxi-cli --test cli`
Expected: 全部通过，含两条翻转后的黄金用例、`abbrev_and_partial_counts_accumulate_along_the_path`、两条新 sentence 测试；其余黄金用例不变（默认配置下没有模糊音 / 纠错句）。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-engine/src/lattice/mod.rs crates/lingxi-engine/src/candidates/sentence.rs crates/lingxi-engine/src/preedit.rs crates/lingxi-engine/tests/golden.rs crates/lingxi-cli/tests/cli.rs
git commit -m "feat: R1 整句只按简拼与半音节分层，模糊音与纠错句同层比分"
```

---

### Task 5: `Scorer` 接 learner——用户词一元分、个人插值、前缀权重

spec §7.2、§8.2「打分接线」：`Scorer` 持 `Lexicon` 与 `Option<&dyn Learner>`，`breakdown` 是唯一组合点。用户词一元 = `USER_UNIGRAM_FLOOR + weight(text)`（lingxi-lm 查不到用户词 id，自然回退为一元 + 回退惩罚）；前词已知且 learner 给出 `(logp, μ)` 时 `score = ln((1−μ)·e^base + μ·e^logp) + 拼写惩罚`；整句 Viterbi 里 base 词不加 weight。§7.3 第 2 条 / §8.2 用途 (b)：前缀候选里 base 词的分另加 `weight(text)`，用户词不再加——这由新的 `Scorer::prefix_score` 承担（转移分仍只在 `scorer.rs` 定义）。`user_unigram_floor` 进 `constants.rs`、`EngineConfig` 与 `TUNABLES`。`testkit` 加内存假学习层 `FakeLearner` 供之后的引擎测试使用。learner 相关的计分器测试放新集成测试文件，避免 `scorer.rs` 超 400 行。

**Files:**
- Modify: `crates/lingxi-engine/src/scorer.rs`（Task 3 替换后的非测试部分整体替换；测试模块不动）
- Modify: `crates/lingxi-engine/src/constants.rs:35` 之后（加 `USER_UNIGRAM_FLOOR`）
- Modify: `crates/lingxi-engine/src/config.rs:4-9`（use）、`:13`（`TUNABLES`）、`:16-36`（字段）、`:39-60`（`new`）、`:102-114`（`set_score`）、`:171-217`（测试）
- Modify: `crates/lingxi-engine/src/testkit.rs:1-15`（use）、`:74` 之后（`user_dictionary`、`LearnLog`、`FakeLearner`）
- Modify: `crates/lingxi-engine/src/candidates/prefix.rs`（`rank` 里的 `score:` 一行）
- Create: `crates/lingxi-engine/tests/scorer_personal.rs`

**Interfaces:**
- Consumes: Task 1 的 `Learner`、`Commit`、`LearnError`；Task 3 的 `Lexicon`、`is_user`、`user_id`。
- Produces:
  - `Scorer::new(lexicon: Lexicon<'a>, lm: Option<&'a LanguageModel>, learner: Option<&'a dyn Learner>, config: &EngineConfig) -> Scorer<'a>`
  - `Scorer::for_base(base: &'a Base, config) -> Scorer<'a>`（不变，无 learner）
  - `Scorer::for_engine(base: &'a Base, learner: Option<&'a dyn Learner>, config) -> Scorer<'a>`（用户词典取 `learner.user_words()`）
  - `Scorer::prefix_score(&self, ctx: Context, word: WordId, spelling: &SpellingStats) -> f32`
  - `pub fn lingxi_engine::scorer::mix(base: f32, logp: f32, mu: f32) -> f32`
  - `pub const USER_UNIGRAM_FLOOR: f32 = -8.0;`，`EngineConfig.user_unigram_floor: f32`，`--tune user_unigram_floor=<f32>`
  - testkit：`pub fn user_dictionary(rows: &[(&str, &str)]) -> Dictionary`；`#[derive(Clone, Default)] pub struct LearnLog` 与 `commits() -> Vec<Commit>`、`persists() -> u32`、`rebuilds() -> u32`；`#[derive(Default)] pub struct FakeLearner { pub user: Option<Dictionary>, pub epoch: u32, pub weights: HashMap<String, f32>, pub bigrams: HashMap<(String, String), (f32, f32)>, pub hint: bool, pub fail_persist: bool, pub on_commit_swap: Option<Dictionary>, pub staged: Option<Dictionary>, pub log: LearnLog, pub pending: bool }`（字段全部公开；`pending` 由 `persist` / `rebuild_if_pending` 驱动，测试不直接设）`，`impl Learner for FakeLearner`

- [ ] **Step 1: 写失败测试**

新建 `crates/lingxi-engine/tests/scorer_personal.rs`：

```rust
//! 计分器接学习层（spec §7.2、§8.2，分期 4）：用户词一元分、个人 n-gram 概率域插值、前缀候选的
//! 个人权重，以及学习层给出坏数时的稳健性（Review Focus 2）。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::collections::HashMap;

use lingxi_engine::dag::SpellingStats;
use lingxi_engine::lexicon::user_id;
use lingxi_engine::scorer::{Context, MISSING_LOGP, Scorer, mix};
use lingxi_engine::testkit::{FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary};
use lingxi_engine::{Base, EngineConfig, Learner, WordId};

fn id(base: &Base, text: &str) -> WordId {
    base.dict.entries().find(|e| e.text == text).unwrap().id
}

fn exact() -> SpellingStats {
    SpellingStats {
        exact_keys: 2,
        ..SpellingStats::default()
    }
}

fn scorer<'a>(base: &'a Base, learner: &'a FakeLearner, config: &EngineConfig) -> Scorer<'a> {
    let learner: &dyn Learner = learner;
    Scorer::for_engine(base, Some(learner), config)
}

fn haoda(weight: f32) -> FakeLearner {
    FakeLearner {
        user: Some(user_dictionary(&[("好哒", "hao da")])),
        weights: HashMap::from([("好哒".to_string(), weight)]),
        ..FakeLearner::default()
    }
}

#[test]
fn user_word_unigram_is_floor_plus_weight() {
    let base = Base::from_dictionary(sample_dictionary());
    let learner = haoda(1.5);
    let config = EngineConfig::default();
    let s = scorer(&base, &learner, &config);
    assert_eq!(s.lexicon().text(user_id(0)), Some("好哒"));
    assert!((s.unigram(user_id(0)) - (config.user_unigram_floor + 1.5)).abs() < 1e-6);
    // 用户词典里没有这个下标：下限，不 panic
    assert_eq!(s.unigram(user_id(5)), MISSING_LOGP);
    let mut tuned = EngineConfig::default();
    tuned.set("user_unigram_floor", "-6").unwrap();
    let s = scorer(&base, &learner, &tuned);
    assert!((s.unigram(user_id(0)) - (-6.0 + 1.5)).abs() < 1e-6);
}

#[test]
fn user_words_back_off_under_a_language_model() {
    let base = sample_base_with_lm();
    let learner = haoda(0.0);
    let config = EngineConfig::default();
    let t = scorer(&base, &learner, &config).breakdown(Context::Start, user_id(0), &exact());
    assert!(!t.bigram_hit);
    assert!((t.score - (config.user_unigram_floor + config.backoff_penalty)).abs() < 1e-5);
}

#[test]
fn personal_bigram_interpolates_in_probability_space() {
    let base = sample_base_with_lm();
    let learner = FakeLearner {
        bigrams: HashMap::from([(("我".to_string(), "先".to_string()), (-0.5, 0.4))]),
        ..FakeLearner::default()
    };
    let config = EngineConfig::default();
    let personal = scorer(&base, &learner, &config);
    let plain = Scorer::for_base(&base, &config);
    let (wo, xian, xian_line) = (id(&base, "我"), id(&base, "先"), id(&base, "线"));
    let static_score = plain.breakdown(Context::Word(wo), xian, &exact()).score;
    let expected = (0.6 * static_score.exp() + 0.4 * (-0.5f32).exp()).ln();
    let got = personal.breakdown(Context::Word(wo), xian, &exact()).score;
    assert!((got - expected).abs() < 1e-5, "{got} vs {expected}");
    // 句首不插值；learner 对这一对不给分（前词没见过）也不插值
    assert_eq!(
        personal.breakdown(Context::Start, xian, &exact()),
        plain.breakdown(Context::Start, xian, &exact())
    );
    assert_eq!(
        personal.breakdown(Context::Word(wo), xian_line, &exact()),
        plain.breakdown(Context::Word(wo), xian_line, &exact())
    );
}

#[test]
fn mix_handles_zero_probability_nan_and_out_of_range_mu() {
    // 个人概率为 0（ln 0 = −∞）：只贡献 ln(1 − μ)
    assert!((mix(-3.0, f32::NEG_INFINITY, 0.5) - (-3.0 + 0.5f32.ln())).abs() < 1e-6);
    // NaN 与非正 μ：当作没有个人分
    assert_eq!(mix(-3.0, f32::NAN, 0.5), -3.0);
    assert_eq!(mix(-3.0, -1.0, f32::NAN), -3.0);
    assert_eq!(mix(-3.0, -1.0, 0.0), -3.0);
    assert_eq!(mix(-3.0, -1.0, -0.2), -3.0);
    // μ 截到 1、个人概率截到 1
    assert!((mix(-3.0, -1.0, 7.0) - (-1.0)).abs() < 1e-6);
    assert!((mix(-3.0, 2.0, 0.5) - (0.5 * (-3.0f32).exp() + 0.5).ln()).abs() < 1e-6);
    // μ = 1 且个人概率为 0：结果会是 −∞，退回静态分
    assert_eq!(mix(-3.0, f32::NEG_INFINITY, 1.0), -3.0);
    assert!(mix(-40.0, -30.0, 0.5).is_finite());
}

#[test]
fn prefix_score_adds_weight_to_base_words_only() {
    let base = Base::from_dictionary(sample_dictionary());
    let mut learner = haoda(1.0);
    learner.weights.insert("好".to_string(), 2.0);
    let config = EngineConfig::default();
    let s = scorer(&base, &learner, &config);
    let hao = id(&base, "好");
    let transition = s.breakdown(Context::Start, hao, &exact()).score;
    assert!((s.prefix_score(Context::Start, hao, &exact()) - (transition + 2.0)).abs() < 1e-6);
    // 用户词的一元已含 weight，不再加
    let user = s.breakdown(Context::Start, user_id(0), &exact()).score;
    assert_eq!(s.prefix_score(Context::Start, user_id(0), &exact()), user);
    let plain = Scorer::for_base(&base, &config);
    assert_eq!(
        plain.prefix_score(Context::Start, hao, &exact()),
        plain.breakdown(Context::Start, hao, &exact()).score
    );
}

#[test]
fn fake_learner_swaps_and_stages_user_books() {
    let mut learner = FakeLearner {
        staged: Some(user_dictionary(&[("好哒", "hao da")])),
        ..FakeLearner::default()
    };
    let log = learner.log.clone();
    assert!(learner.user_words().is_none());
    learner.persist().unwrap();
    assert!(learner.user_words().is_none());
    learner.rebuild_if_pending();
    assert!(learner.user_words().is_some());
    assert_eq!(learner.user_words_epoch(), 1);
    assert_eq!((log.persists(), log.rebuilds()), (1, 1));
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine --test scorer_personal`
Expected: 编译失败（`FakeLearner`、`user_dictionary`、`mix`、`for_engine`、`prefix_score`、`user_unigram_floor` 未定义）。

- [ ] **Step 3: 常数与配置**

`crates/lingxi-engine/src/constants.rs` 末尾加：

```rust
/// 用户词的一元分下限（奈特，spec §7.2、§8.2，2026-09-24 修订（分期 4））：用户词一元 = 它 + 个人
/// 权重 `weight(text)`。brainstorm 值，未扫参（spec §13）；可 `--tune user_unigram_floor`。
pub const USER_UNIGRAM_FLOOR: f32 = -8.0;
```

`crates/lingxi-engine/src/config.rs`：
- use 区常数表加 `USER_UNIGRAM_FLOOR`。
- `TUNABLES` 里 `placeholder_score, ` 之后插入 `user_unigram_floor, `（即 `"…, backoff_penalty, placeholder_score, user_unigram_floor, abbrev_penalty, …"`）。
- 结构体在 `pub placeholder_score: f32,` 后加：

```rust
    /// 用户词一元分下限（spec §8.2）。
    pub user_unigram_floor: f32,
```

- `new` 里 `placeholder_score: PLACEHOLDER_SCORE,` 后加 `user_unigram_floor: USER_UNIGRAM_FLOOR,`。
- `set_score` 的匹配里 `"placeholder_score" => &mut self.placeholder_score,` 后加 `"user_unigram_floor" => &mut self.user_unigram_floor,`。
- 测试 `defaults_follow_constants` 加 `assert_eq!(config.user_unigram_floor, -8.0);`；`set_updates_counts_and_scores` 加 `config.set("user_unigram_floor", "-6.5").unwrap();` 与 `assert_eq!(config.user_unigram_floor, -6.5);`；`set_rejects_unknown_zero_overflow_and_nan` 在错误信息断言里加 `assert!(message.contains("user_unigram_floor"), "{message}");`。

- [ ] **Step 4: `scorer.rs` 接 learner**

把 Task 3 写的 `scorer.rs` 非测试部分（从文件开头到 `#[cfg(test)]` 之前）整体替换为：

```rust
//! 转移分（spec §7.2）：一处定义，束搜索、前缀候选、补全与 explain 共用。
//! 有语言模型：命中 bigram（句首查 `SSUC`）取其值，否则一元 + 回退惩罚；无模型：一元。用户词的
//! 一元是 `user_unigram_floor + weight(text)`（lingxi-lm 查不到用户词 id，自然走回退）。挂了 learner
//! 且前词已知时，再与个人 n-gram 在概率域插值（spec §8.2）。最后加拼写惩罚：路径上各类非精确边的
//! 条数 × 各自惩罚（占位弧不参与）。
use lingxi_dict::WordId;
use lingxi_lm::LanguageModel;

use crate::base::Base;
use crate::config::EngineConfig;
use crate::dag::SpellingStats;
use crate::lattice::arcs::Arc;
use crate::learner::Learner;
use crate::lexicon::{Lexicon, is_user};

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
    /// 含个人插值与拼写惩罚的转移分。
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
    lexicon: Lexicon<'a>,
    lm: Option<&'a LanguageModel>,
    learner: Option<&'a dyn Learner>,
    backoff_penalty: f32,
    user_unigram_floor: f32,
    penalties: Penalties,
}

impl<'a> Scorer<'a> {
    pub fn new(
        lexicon: Lexicon<'a>,
        lm: Option<&'a LanguageModel>,
        learner: Option<&'a dyn Learner>,
        config: &EngineConfig,
    ) -> Scorer<'a> {
        Scorer {
            lexicon,
            lm,
            learner,
            backoff_penalty: config.backoff_penalty,
            user_unigram_floor: config.user_unigram_floor,
            penalties: Penalties {
                abbrev: config.abbrev_penalty,
                partial: config.partial_penalty,
                fuzzy: config.fuzzy_penalty,
                correction: config.correction_penalty,
            },
        }
    }

    /// 只有基座、没有学习层的计分器。
    pub fn for_base(base: &'a Base, config: &EngineConfig) -> Scorer<'a> {
        Scorer::for_engine(base, None, config)
    }

    /// 引擎用：用户词典取自 learner（没有可见用户词时 `None`）。
    pub fn for_engine(
        base: &'a Base,
        learner: Option<&'a dyn Learner>,
        config: &EngineConfig,
    ) -> Scorer<'a> {
        let user = learner.and_then(|l| l.user_words());
        Scorer::new(Lexicon::new(&base.dict, user), base.lm.as_ref(), learner, config)
    }

    /// 打分所查的两本词典；词图取词、整句文本与前缀候选都经它。
    pub fn lexicon(&self) -> Lexicon<'a> {
        self.lexicon
    }

    pub fn has_model(&self) -> bool {
        self.lm.is_some()
    }

    /// base 词：词库一元；用户词：`user_unigram_floor + weight(text)`；查不到：`MISSING_LOGP`。
    pub fn unigram(&self, word: WordId) -> f32 {
        if !is_user(word) {
            return self.lexicon.base.logp(word).unwrap_or(MISSING_LOGP);
        }
        match self.lexicon.text(word) {
            Some(text) => self.user_unigram_floor + self.weight(text),
            None => MISSING_LOGP,
        }
    }

    /// `abbrev × ABBREV_PENALTY + partial × PARTIAL_PENALTY + fuzzy × FUZZY_PENALTY +
    /// correction × CORRECTION_PENALTY`（spec §7.2）；按条数线性累加，不看位置。
    /// 全精确时直接返回 +0.0：`0 × 负惩罚` 得 −0.0，explain 会打印「-0.00」。
    pub fn spelling_penalty(&self, spelling: &SpellingStats) -> f32 {
        if spelling.is_exact() {
            return 0.0;
        }
        let p = self.penalties;
        f32::from(spelling.abbrev) * p.abbrev
            + f32::from(spelling.partial) * p.partial
            + f32::from(spelling.fuzzy) * p.fuzzy
            + f32::from(spelling.correction) * p.correction
    }

    /// 一个词在前文 `ctx` 下、读自拼写统计为 `spelling` 的格子时的分数拆解（spec §7.2、§8.2）。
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
            score: self.personal(ctx, word, base) + penalty,
            bigram_hit,
            spelling: penalty,
        }
    }

    /// 前缀候选与补全的排序分（spec §7.3、§8.2 用途 (b)）：转移分，base 词另加 `weight(text)`；
    /// 用户词的一元已含 weight，不再加。
    pub fn prefix_score(&self, ctx: Context, word: WordId, spelling: &SpellingStats) -> f32 {
        let score = self.breakdown(ctx, word, spelling).score;
        if is_user(word) {
            return score;
        }
        score + self.lexicon.text(word).map_or(0.0, |text| self.weight(text))
    }

    /// 走这条弧的转移分：词弧 = `breakdown(ctx, 词, &arc.spelling).score`；占位弧 = 它存的占位分，
    /// 不参与拼写惩罚。
    pub fn transition(&self, ctx: Context, arc: &Arc) -> f32 {
        match arc.word {
            Some(word) => self.breakdown(ctx, word, &arc.spelling).score,
            None => arc.logp,
        }
    }

    fn weight(&self, text: &str) -> f32 {
        self.learner.map_or(0.0, |learner| learner.weight(text))
    }

    /// 个人 n-gram 插值：前词已知且 learner 给出 (logp, μ) 时 `ln((1−μ)·e^base + μ·e^logp)`，否则原样。
    /// v1 只传一个前词（`Context` 只有一个前词，三元停放分期 5，spec §13）。
    fn personal(&self, ctx: Context, word: WordId, base: f32) -> f32 {
        let (Some(learner), Context::Word(prev)) = (self.learner, ctx) else {
            return base;
        };
        let (Some(prev_text), Some(text)) = (self.lexicon.text(prev), self.lexicon.text(word))
        else {
            return base;
        };
        match learner.personal_log_prob(&[prev_text], text) {
            Some((logp, mu)) => mix(base, logp, mu),
            None => base,
        }
    }
}

/// 概率域插值 `ln((1−μ)·e^base + μ·e^logp)`，数值稳定写法。学习层给出的坏数一律退回静态分：
/// NaN 或 μ ≤ 0 不插值；μ 截到 1、个人概率截到 1；结果非有限（μ = 1 且个人概率为 0）时返回 `base`。
pub fn mix(base: f32, logp: f32, mu: f32) -> f32 {
    if mu.is_nan() || logp.is_nan() || mu <= 0.0 {
        return base;
    }
    let mu = mu.min(1.0);
    let logp = logp.min(0.0);
    let top = base.max(logp);
    let mixed = top + ((1.0 - mu) * (base - top).exp() + mu * (logp - top).exp()).ln();
    if mixed.is_finite() { mixed } else { base }
}
```

`crates/lingxi-engine/src/candidates/prefix.rs` 的 `rank` 里 `score: scorer.breakdown(ctx, word_id, &path.spelling).score,` 改为 `score: scorer.prefix_score(ctx, word_id, &path.spelling),`，并把模块注释末句改为「分数是 `Scorer::prefix_score`：转移分（§7.2 同一套），base 词另加个人权重。」。

- [ ] **Step 5: testkit 加 `FakeLearner`**

`crates/lingxi-engine/src/testkit.rs` use 区改为：

```rust
use std::cell::RefCell;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;

use lingxi_dict::{Dictionary, Entry};
use lingxi_format::{Kind, Writer};
use lingxi_lm::{LanguageModel, LmTables};
use lingxi_pinyin::TABLE_HASH;

use crate::base::Base;
use crate::learner::{Commit, LearnError, Learner};
```

在 `write_sample_lx` 之后（测试模块之前）加：

```rust
/// 手写用户词典：`(文本, 空格分隔的音节)`，权重一律 1。
pub fn user_dictionary(rows: &[(&str, &str)]) -> Dictionary {
    let entries = rows
        .iter()
        .map(|(text, pinyin)| Entry::new(text, pinyin, 1).expect("fixture pinyin parses"))
        .collect();
    Dictionary::from_entries(entries).expect("fixture user dictionary builds")
}

#[derive(Default)]
struct Log {
    commits: Vec<Commit>,
    persists: u32,
    rebuilds: u32,
}

/// `FakeLearner` 的回调记录；克隆后共享，learner 装箱进引擎后测试仍能读。
#[derive(Clone, Default)]
pub struct LearnLog(Rc<RefCell<Log>>);

impl LearnLog {
    pub fn commits(&self) -> Vec<Commit> {
        self.0.borrow().commits.clone()
    }

    pub fn persists(&self) -> u32 {
        self.0.borrow().persists
    }

    /// `rebuild_if_pending` 被调用的次数（不论是否真的重建）。
    pub fn rebuilds(&self) -> u32 {
        self.0.borrow().rebuilds
    }
}

/// 内存假学习层：用户词典、权重、个人二元都由测试直接给定，并记录引擎的回调。
/// `on_commit_swap` 模拟上屏内重建（换词典、epoch + 1）；`staged` 模拟 `persist` 推迟、
/// `rebuild_if_pending` 执行的重建。
#[derive(Default)]
pub struct FakeLearner {
    pub user: Option<Dictionary>,
    pub epoch: u32,
    pub weights: HashMap<String, f32>,
    /// (前词, 词) → (logp, μ)。
    pub bigrams: HashMap<(String, String), (f32, f32)>,
    pub hint: bool,
    pub fail_persist: bool,
    pub on_commit_swap: Option<Dictionary>,
    pub staged: Option<Dictionary>,
    pub log: LearnLog,
    /// 由 `persist`（有 `staged` 时置真）与 `rebuild_if_pending`（清零）驱动；测试不直接设它。
    /// 公开只是为了让下游测试能用 `..FakeLearner::default()` 构造（私有字段会让结构体更新语法报 E0451）。
    pub pending: bool,
}

impl FakeLearner {
    fn swap_in(&mut self, dict: Dictionary) {
        self.user = Some(dict);
        self.epoch += 1;
    }
}

impl Learner for FakeLearner {
    fn user_words(&self) -> Option<&Dictionary> {
        self.user.as_ref()
    }

    fn user_words_epoch(&self) -> u32 {
        self.epoch
    }

    fn weight(&self, text: &str) -> f32 {
        self.weights.get(text).copied().unwrap_or(0.0)
    }

    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)> {
        let prev = context.last()?;
        self.bigrams
            .get(&(prev.to_string(), word.to_string()))
            .copied()
    }

    fn on_commit(&mut self, commit: &Commit) {
        self.log.0.borrow_mut().commits.push(commit.clone());
        if let Some(dict) = self.on_commit_swap.take() {
            self.swap_in(dict);
        }
    }

    fn persist_hint(&self) -> bool {
        self.hint
    }

    fn persist(&mut self) -> Result<(), LearnError> {
        self.log.0.borrow_mut().persists += 1;
        self.pending = self.staged.is_some();
        if self.fail_persist {
            return Err(LearnError::Persist {
                file: "fake.tsv".into(),
                source: std::io::Error::other("disk full"),
            });
        }
        Ok(())
    }

    fn rebuild_if_pending(&mut self) {
        self.log.0.borrow_mut().rebuilds += 1;
        if !std::mem::take(&mut self.pending) {
            return;
        }
        if let Some(dict) = self.staged.take() {
            self.swap_in(dict);
        }
    }
}
```

- [ ] **Step 6: 跑测试确认通过**

Run: `cargo test -p lingxi-engine`
Expected: 全部通过（`scorer_personal` 6 条；Task 3 的 `scorer::tests` 仍过——它们只用 `for_base`）。
Run: `cargo test --workspace && cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 全绿、干净（CLI 的 `config_line` 不列新字段，Task 10 再补）。

- [ ] **Step 7: 提交**

```bash
git add crates/lingxi-engine/src/scorer.rs crates/lingxi-engine/src/constants.rs crates/lingxi-engine/src/config.rs crates/lingxi-engine/src/testkit.rs crates/lingxi-engine/src/candidates/prefix.rs crates/lingxi-engine/tests/scorer_personal.rs
git commit -m "feat: 计分器接学习层：用户词一元分、个人 n-gram 概率域插值、前缀个人权重"
```

---

### Task 6: R2/R3——前缀与补全统一归并、用户词优先

spec §7.3 总序与「统一归并键」（裁决 R2、R3）：前缀候选与补全候选按 `(覆盖键数 desc, 完整匹配 desc, 全 Exact desc, 用户词 desc, 转移分 desc, 词 id asc)` 一次排序，再按文本去重；「完整匹配」前缀词为是、补全词为否；「用户词」= `is_user(id) && all_exact`。补全的覆盖键数是全部剩余键数，于是补全紧跟同覆盖键数的完整词之后。补全的「转移分」与前缀词同一套：`Scorer::prefix_score`，前词取首词上下文（= 词图的上下文），拼写统计取触发补全那条全 Exact 路径（拼写惩罚为 0）。补全仍只查 base。

**Files:**
- Modify: `crates/lingxi-engine/src/candidates/prefix.rs`（非测试部分整体替换；测试模块加两条）
- Modify: `crates/lingxi-engine/src/candidates/completion.rs`（非测试部分与测试辅助）
- Modify: `crates/lingxi-engine/src/candidates/assemble.rs`（非测试部分；测试辅助与补全用例）
- Modify: `crates/lingxi-engine/src/engine.rs`（use 区的 `prefix::rank` 一行；`candidate_list`）
- Modify: `crates/lingxi-engine/tests/golden.rs:443-464`（`zhonghuarenmin_offers_the_completion_and_commits_it`）
- Test: 上述文件

**Interfaces:**
- Consumes: Task 3 的 `Lexicon`；Task 4 的 `sentences`；Task 5 的 `Scorer::prefix_score`、testkit `FakeLearner`、`user_dictionary`。
- Produces:
  - `Ranked { word_id, key_span, syllables, exact: bool, complete: bool, score: f32 }` 与 `Ranked::user_first(&self) -> bool`
  - `pub fn merge(ranked: Vec<Ranked>, lexicon: &Lexicon<'_>) -> Vec<Ranked>`（统一归并键排序 + 按文本去重）
  - `rank(scorer, config, keys, ctx) -> Vec<Ranked>`（已按 `merge` 排好）
  - `completions(lattice: &Lattice, scorer: &Scorer<'_>, config: &EngineConfig) -> Vec<Ranked>`（`complete = false`，`key_span` = 剩余键数）
  - `assemble(sentences: &[Sentence], ranked: &[Ranked], lexicon: &Lexicon<'_>) -> Vec<Candidate>`（`complete == false` 的出 `CandidateKind::Completion`）

- [ ] **Step 1: 写失败测试**

`crates/lingxi-engine/src/candidates/prefix.rs` 测试模块头部加 `use crate::learner::Learner;`、`use crate::testkit::{FakeLearner, user_dictionary};`（`Lexicon` 经 `use super::*;` 可见），末尾加：

```rust
    fn with_user<'a>(base: &'a Base, learner: &'a FakeLearner, config: &EngineConfig) -> Scorer<'a> {
        let learner: &dyn Learner = learner;
        Scorer::for_engine(base, Some(learner), config)
    }

    #[test]
    fn exact_user_words_lead_their_span_but_not_via_correction() {
        let base = Base::from_dictionary(sample_dictionary());
        let learner = FakeLearner {
            user: Some(user_dictionary(&[("豪的", "hao de")])),
            ..FakeLearner::default()
        };
        let config = EngineConfig::new(InputScheme::QuanPin);
        let scorer = with_user(&base, &learner, &config);
        let r = rank(&scorer, &config, b"haode", Context::Start);
        let lexicon = scorer.lexicon();
        let texts: Vec<&str> = r.iter().map(|x| lexicon.text(x.word_id).unwrap()).collect();
        // R3：同覆盖键数的第一层里用户词先于非用户词，哪怕它的分最低
        assert_eq!(&texts[..3], ["豪的", "好的", "好得"]);
        assert!(r[0].user_first() && !r[1].user_first());
        // 「纠错候选失去优先权」：经 g→h 纠错到达的用户词在第二层、按分数排
        let mut corrected = config;
        corrected.correction_enabled = true;
        let scorer = with_user(&base, &learner, &corrected);
        let r = rank(&scorer, &corrected, b"gaode", Context::Start);
        let lexicon = scorer.lexicon();
        let pos = |t: &str| r.iter().position(|x| lexicon.text(x.word_id) == Some(t)).unwrap();
        assert!(pos("好的") < pos("豪的"));
        assert!(!r[pos("豪的")].user_first());
    }

    #[test]
    fn merge_puts_completions_right_after_complete_words_of_the_same_span() {
        let base = Base::from_dictionary(sample_dictionary());
        let lexicon = Lexicon::new(&base.dict, None);
        let id = |t: &str| base.dict.entries().find(|e| e.text == t).unwrap().id;
        let item = |t: &str, key_span, complete, score| Ranked {
            word_id: id(t),
            key_span,
            syllables: 2,
            exact: true,
            complete,
            score,
        };
        let merged = merge(
            vec![
                item("中", 5, true, -1.0),
                item("中华人民共和国", 8, false, 0.0),
                item("中华", 8, true, -9.0),
                // 与前缀词同文本的补全被去掉（完整匹配先出现）
                item("中华", 8, false, 5.0),
            ],
            &lexicon,
        );
        let texts: Vec<&str> = merged.iter().map(|r| lexicon.text(r.word_id).unwrap()).collect();
        assert_eq!(texts, ["中华", "中华人民共和国", "中"]);
        assert!(merged[0].complete && !merged[1].complete);
    }
```

`crates/lingxi-engine/src/candidates/assemble.rs` 测试模块：`list` 辅助改为

```rust
    fn list(base: &Base, scheme: &str, keys: &[u8]) -> Vec<Candidate> {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let scorer = Scorer::for_base(base, &config);
        let lexicon = scorer.lexicon();
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        let s = sentences(&lattice, &lexicon, keys, 3);
        let mut pool = rank(&scorer, &config, keys, Context::Start);
        pool.extend(completions(&lattice, &scorer, &config));
        assemble(&s, &merge(pool, &lexicon), &lexicon)
    }
```

头部 `use crate::candidates::prefix::rank;` 改为 `use crate::candidates::prefix::{merge, rank};`；把 `completions_come_last_cover_all_keys_and_dedupe` 与 `rank_of` 整体替换为：

```rust
    #[test]
    fn completions_follow_same_span_words_and_precede_shorter_ones() {
        let base = sample_base_with_lm();
        let list = list(&base, "quanpin", b"zhonghua");
        let index = list
            .iter()
            .position(|c| c.kind == CandidateKind::Completion)
            .unwrap();
        assert_eq!(text(&base, &list[index]), "中华人民共和国");
        assert_eq!(list[index].key_span, 8);
        // R2：紧跟同覆盖键数（8）的完整候选之后，先于覆盖更短的词
        let same_span = list
            .iter()
            .take_while(|c| c.key_span == 8 && c.kind != CandidateKind::Completion)
            .count();
        assert_eq!(index, same_span);
        assert!(list[index + 1..].iter().all(|c| c.key_span < 8));
        assert_eq!(
            list.iter()
                .filter(|c| c.kind == CandidateKind::Completion)
                .count(),
            1
        );
    }
```

`crates/lingxi-engine/src/candidates/completion.rs` 测试模块末尾加（`SpellingStats` 在 Step 3 之后由非测试部分引入，经 `use super::*;` 可见）：

```rust
    #[test]
    fn completions_carry_the_full_span_and_the_prefix_score() {
        let base = sample_base_with_lm();
        let config = EngineConfig::new(InputScheme::QuanPin);
        let scorer = Scorer::for_base(&base, &config);
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, b"zhonghua", Context::Start);
        let c = completions(&lattice, &scorer, &config);
        assert_eq!(c.len(), 1);
        assert_eq!((c[0].key_span, c[0].complete, c[0].exact), (8, false, true));
        let zero = SpellingStats {
            exact_keys: 8,
            ..SpellingStats::default()
        };
        assert_eq!(
            c[0].score,
            scorer.prefix_score(Context::Start, c[0].word_id, &zero)
        );
    }
```

`crates/lingxi-engine/tests/golden.rs` 的 `zhonghuarenmin_offers_the_completion_and_commits_it`，在 `assert_eq!(completion.key_span, 14);` 之后加：

```rust
    // R2（spec §7.3，2026-09-24 修订（分期 4））：补全并入前缀归并，紧跟同覆盖键数的完整候选
    // （这里是整句）之后，进首页
    let same_span = frame
        .candidates
        .iter()
        .take_while(|c| usize::from(c.key_span) == 14 && c.kind != CandidateKind::Completion)
        .count();
    assert_eq!(index, same_span);
    assert!(index < 64);
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine --test golden -- zhonghuarenmin`
Expected: FAIL（补全现在排在全部前缀词之后，`index` 大于 `same_span`）。
Run: `cargo test -p lingxi-engine candidates::`
Expected: 编译失败（`merge`、`complete`、`user_first` 未定义，`completions` 签名不符）。

- [ ] **Step 3: 写实现**

`crates/lingxi-engine/src/candidates/prefix.rs` 非测试部分整体替换为：

```rust
//! 前缀候选（spec §7.3 第 2 条）与统一归并（R2、R3）：从剩余键起点出发的每条音节路径查 base 与
//! 用户两本词典，与补全候选合池后按 (覆盖键数, 完整匹配, 全 Exact, 用户词, 分数, id) 排序、按文本
//! 去重。分数是 `Scorer::prefix_score`：转移分（§7.2 同一套），base 词另加个人权重。
use std::collections::HashSet;

use lingxi_dict::WordId;

use crate::config::EngineConfig;
use crate::dag::paths_from;
use crate::lexicon::{Lexicon, is_user};
use crate::scorer::{Context, Scorer};

#[derive(Clone, Debug, PartialEq)]
pub struct Ranked {
    pub word_id: WordId,
    pub key_span: usize,
    pub syllables: usize,
    /// 路径上每条边都是 `Exact`（第一层）。
    pub exact: bool,
    /// 完整匹配：前缀词为真；补全词为假（它的键长于已输入部分，spec §7.3 R2）。
    pub complete: bool,
    pub score: f32,
}

impl Ranked {
    /// 「用户词」排序项 = `is_user && all_exact`（R3）：经模糊音 / 纠错到达的用户词不享有优先。
    pub fn user_first(&self) -> bool {
        is_user(self.word_id) && self.exact
    }
}

/// 前缀候选，已按统一归并键排好并去重（单独用时即前缀层的次序）。
pub fn rank(scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8], ctx: Context) -> Vec<Ranked> {
    let lexicon = scorer.lexicon();
    let mut ranked = Vec::new();
    for path in paths_from(
        config.scheme,
        &config.edge_options(),
        keys,
        0,
        config.max_word_syllables,
        config.max_paths_per_start,
    ) {
        let exact = path.spelling.is_exact();
        for word_id in lexicon.lookup(&path.specs, usize::MAX) {
            ranked.push(Ranked {
                word_id,
                key_span: path.key_end(),
                syllables: path.specs.len(),
                exact,
                complete: true,
                score: scorer.prefix_score(ctx, word_id, &path.spelling),
            });
        }
    }
    merge(ranked, &lexicon)
}

/// 统一归并键（spec §7.3，裁决 R2、R3）：`(覆盖键数 desc, 完整匹配 desc, 全 Exact desc,
/// 用户词 desc, 分数 desc, 词 id asc)`，再按文本去重（先出现者保留）。
pub fn merge(mut ranked: Vec<Ranked>, lexicon: &Lexicon<'_>) -> Vec<Ranked> {
    ranked.sort_by(|a, b| {
        b.key_span
            .cmp(&a.key_span)
            .then(b.complete.cmp(&a.complete))
            .then(b.exact.cmp(&a.exact))
            .then(b.user_first().cmp(&a.user_first()))
            .then(b.score.total_cmp(&a.score))
            .then(a.word_id.cmp(&b.word_id))
    });
    dedupe_by_text(lexicon, ranked)
}

fn dedupe_by_text(lexicon: &Lexicon<'_>, ranked: Vec<Ranked>) -> Vec<Ranked> {
    let mut seen: HashSet<&str> = HashSet::new();
    ranked
        .into_iter()
        .filter(|r| lexicon.text(r.word_id).is_some_and(|text| seen.insert(text)))
        .collect()
}
```

`crates/lingxi-engine/src/candidates/completion.rs` 非测试部分整体替换为：

```rust
//! 词补全（spec §7.3，2026-09-23 修订（分期 3.5）；2026-09-24 修订（分期 4）R2）：只在输入末尾算，
//! 只作候选，不进整句与词图；以「完整匹配 = 否」并入前缀候选的统一归并。
//!
//! 触发：末节点的束中存在一条不含占位弧、每条弧都全 `Exact`、音节总数 ≥
//! `completion_min_syllables` 的全覆盖路径（全覆盖路径都从剩余键起点 0 出发）。只取其中分数最高
//! 的一条，以它的音节序列（各弧词的规范键依次拼接）调 `Lexicon::lookup_prefix`（只查 base），取
//! `completion_candidates` 条；分数用 `Scorer::prefix_score`（前词 = 词图上下文，拼写惩罚为 0）。
//! 多路径补全等 `SpanCache`（分期 5）。
use lingxi_pinyin::SyllableSpec;

use crate::candidates::prefix::Ranked;
use crate::config::EngineConfig;
use crate::dag::SpellingStats;
use crate::lattice::{Lattice, Trace};
use crate::lexicon::Lexicon;
use crate::scorer::Scorer;

pub fn completions(lattice: &Lattice, scorer: &Scorer<'_>, config: &EngineConfig) -> Vec<Ranked> {
    let lexicon = scorer.lexicon();
    let best = lattice
        .best_traces(usize::MAX)
        .iter()
        .filter_map(|trace| exact_syllables(trace, &lexicon))
        .find(|syllables| syllables.len() >= config.completion_min_syllables);
    let Some(syllables) = best else {
        return Vec::new();
    };
    let key_span = lattice.key_count();
    // 触发补全的路径全 Exact：拼写惩罚为 0
    let spelling = SpellingStats {
        exact_keys: u8::try_from(key_span).unwrap_or(u8::MAX),
        ..SpellingStats::default()
    };
    let specs: Vec<SyllableSpec> = syllables.into_iter().map(SyllableSpec::exact).collect();
    lexicon
        .lookup_prefix(&specs, config.completion_candidates)
        .into_iter()
        .map(|word_id| Ranked {
            word_id,
            key_span,
            syllables: lexicon.key_of(word_id).map_or(0, |key| key.len()),
            exact: true,
            complete: false,
            score: scorer.prefix_score(lattice.context(), word_id, &spelling),
        })
        .collect()
}

/// 路径全由全 `Exact` 的词弧组成时，返回它的音节序列；含占位弧或非精确弧返回 None。
fn exact_syllables(trace: &Trace<'_>, lexicon: &Lexicon<'_>) -> Option<Vec<u16>> {
    let mut syllables = Vec::new();
    for arc in &trace.arcs {
        let word = arc.word.filter(|_| arc.spelling.is_exact())?;
        syllables.extend(lexicon.key_of(word)?);
    }
    Some(syllables)
}
```

测试模块的 `completed` 辅助改为：

```rust
    fn completed(base: &Base, config: &EngineConfig, keys: &[u8]) -> Vec<String> {
        let scorer = Scorer::for_base(base, config);
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, config, keys, Context::Start);
        completions(&lattice, &scorer, config)
            .into_iter()
            .map(|r| base.dict.text(r.word_id).unwrap().to_string())
            .collect()
    }
```

（测试模块头部的 `use crate::scorer::{Context, Scorer};` 已在 Task 3 加上；`Lexicon` 不再需要，删掉该 use 若 clippy 报未用。）

`crates/lingxi-engine/src/candidates/assemble.rs` 非测试部分整体替换为：

```rust
//! 候选列表（spec §7.3）：整句 K 条（单词退化为 `Static`，全占位为 `Raw`）→ 前缀与补全的统一归并
//! 结果（`merge` 已排好），全表按文本去重（先出现者保留）。分页与首帧截断由 `Engine` 做。
use std::collections::HashSet;

use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::Sentence;
use crate::lexicon::Lexicon;
use crate::types::{Candidate, CandidateKind, TextRef};

pub fn assemble(sentences: &[Sentence], ranked: &[Ranked], lexicon: &Lexicon<'_>) -> Vec<Candidate> {
    let mut out = Vec::new();
    let mut taken: HashSet<&str> = HashSet::new();
    for sentence in sentences {
        if taken.insert(sentence.text.as_str()) {
            out.push(sentence_candidate(sentence, lexicon));
        }
    }
    for r in ranked {
        if !lexicon.text(r.word_id).is_some_and(|text| taken.insert(text)) {
            continue;
        }
        out.push(Candidate {
            text: TextRef::Static { word_id: r.word_id },
            key_span: span(r.key_span),
            kind: ranked_kind(r),
        });
    }
    out
}

/// 补全（非完整匹配）→ `Completion`；单音节 → `Char`；其余 → `Word`。
fn ranked_kind(r: &Ranked) -> CandidateKind {
    if !r.complete {
        CandidateKind::Completion
    } else if r.syllables == 1 {
        CandidateKind::Char
    } else {
        CandidateKind::Word
    }
}

fn sentence_candidate(sentence: &Sentence, lexicon: &Lexicon<'_>) -> Candidate {
    let key_span = span(sentence.key_span);
    match sentence.single_word {
        Some(word_id) => Candidate {
            text: TextRef::Static { word_id },
            key_span,
            kind: if lexicon.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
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
```

`crates/lingxi-engine/src/engine.rs`：use 区 `use crate::candidates::prefix::rank;` 改为 `use crate::candidates::prefix::{merge, rank};`；`candidate_list` 替换为：

```rust
    fn candidate_list(&self) -> (Vec<Sentence>, Vec<Candidate>) {
        let scorer = self.scorer();
        let lexicon = scorer.lexicon();
        let keys = &self.composition.keys;
        let sentences = sentences(&self.lattice, &lexicon, keys, SENTENCE_ALTERNATIVES);
        // R2：前缀词与补全合池，按统一归并键一次排序
        let mut pool = rank(&scorer, &self.config, keys, self.context());
        pool.extend(completions(&self.lattice, &scorer, &self.config));
        let candidates = assemble(&sentences, &merge(pool, &lexicon), &lexicon);
        (sentences, candidates)
    }
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-engine`
Expected: 全部通过；`golden` 里除 `zhonghuarenmin_…` 外的候选列表断言不变（样例里其余用例没有补全，或补全本就在同覆盖层末尾）。若 `completion_commits_after_a_partial_segment` 或其他用例因补全位置前移而改变断言，说明它依赖了旧的「补全垫底」次序：只改它取补全下标的方式（按 `kind == Completion` 找），不改期望文本。
Run: `cargo test --workspace && cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 全绿、干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-engine/src/candidates/prefix.rs crates/lingxi-engine/src/candidates/completion.rs crates/lingxi-engine/src/candidates/assemble.rs crates/lingxi-engine/src/engine.rs crates/lingxi-engine/tests/golden.rs
git commit -m "feat: R2/R3 前缀与补全统一归并，第一层用户词优先"
```

---

### Task 7: 上屏记录的构造（`commit.rs`）

spec §7.4「上屏回调」与 §8.1「`Commit` 的构造」「建词」：候选按来源展开成上屏段——`Word` / `Char` / `Completion` 与退化成单词的整句是一段、`selected = true`；`Sentence` 展开成逐词段、`selected = false`、`source = Sentence`；占位弧段为 `Raw`（音节为空）；每段 `syllables` 一律取 `Lexicon::key_of` 的规范键。建词规则由引擎判定：全部段 `selected`、段数 ≥ 2、无 `Raw`、总字数 ≤ `USER_WORD_MAX_CHARS`（8）时填 `JoinedWord`，`exists` 由 `Lexicon::find` 判定。本任务只写纯函数与数据，不接线（Task 8 接）。`USER_WORD_MAX_CHARS` 放引擎的 `constants.rs`、不可 `--tune`（spec 附录 B 已修订）。按 spec「合规时总是填充」，引擎不另加音节数护栏；拼接音节超过 `MAX_SYLLABLES` 或含空音节段的拼接词由学习层建词前的 `valid_word` 过滤（Task 14、18，Review Focus 1）。`Sentence` 增加 `parts`（逐弧的词 id 或原始字母），供展开。

**Files:**
- Create: `crates/lingxi-engine/src/commit.rs`
- Modify: `crates/lingxi-engine/src/candidates/sentence.rs`（`Bound` 之后加 `Part`；`Sentence` 加 `parts`；`from_trace` 整体替换）
- Modify: `crates/lingxi-engine/src/preedit.rs`（测试辅助 `sentence` 加 `parts: Vec::new(),`）
- Modify: `crates/lingxi-engine/src/constants.rs`（末尾加 `USER_WORD_MAX_CHARS`）
- Modify: `crates/lingxi-engine/src/lib.rs`（`pub mod commit;`，再导出 `LastWord`、`joined_word`）
- Test: `crates/lingxi-engine/src/commit.rs` 的 `mod tests`

**Interfaces:**
- Consumes: Task 1 的 `CommittedSegment`、`SegmentSource`、`JoinedWord`；Task 3 的 `Lexicon`、`is_user`；Task 4 的 `Sentence`；Task 5 的 `user_dictionary`（测试）。
- Produces:
  - `pub enum candidates::sentence::Part { Word(WordId), Raw(String) }`（`Clone, Debug, PartialEq, Eq`）；`Sentence.parts: Vec<Part>`
  - `pub const USER_WORD_MAX_CHARS: usize = 8;`
  - `#[derive(Clone, Debug, PartialEq, Eq)] pub struct LastWord { pub id: WordId, pub text: String, pub syllables: Vec<u16> }` 与 `LastWord::of(id, &Lexicon) -> Option<LastWord>`
  - `pub fn candidate_segments(candidate: &Candidate, sentences: &[Sentence], lexicon: &Lexicon<'_>) -> (Vec<CommittedSegment>, Option<LastWord>)`
  - `pub fn joined_word(segments: &[CommittedSegment], lexicon: &Lexicon<'_>) -> Option<JoinedWord>`（CLI 的 `eval --learn` 也用）
  - 再导出：`lingxi_engine::{LastWord, joined_word}`

- [ ] **Step 1: 写失败测试**

新建 `crates/lingxi-engine/src/commit.rs`，先只放测试模块：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::candidates::sentence::sentences;
    use crate::config::EngineConfig;
    use crate::lattice::Lattice;
    use crate::lexicon::user_id;
    use crate::scorer::{Context, Scorer};
    use crate::testkit::{sample_base_with_lm, user_dictionary};
    use lingxi_pinyin::syllable_id;

    fn syl(names: &str) -> Vec<u16> {
        names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
    }

    fn id(base: &Base, text: &str) -> WordId {
        base.dict.entries().find(|e| e.text == text).unwrap().id
    }

    fn word(word_id: WordId, kind: CandidateKind) -> Candidate {
        Candidate {
            text: TextRef::Static { word_id },
            key_span: 0,
            kind,
        }
    }

    fn owned(text: &str) -> Candidate {
        Candidate {
            text: TextRef::Owned(text.into()),
            key_span: 0,
            kind: CandidateKind::Sentence,
        }
    }

    fn sentences_of(base: &Base, keys: &[u8]) -> Vec<Sentence> {
        let config = EngineConfig::default();
        let scorer = Scorer::for_base(base, &config);
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        sentences(&lattice, &scorer.lexicon(), keys, 3)
    }

    fn shape(segments: &[CommittedSegment]) -> Vec<(&str, SegmentSource, bool)> {
        segments
            .iter()
            .map(|s| (s.text.as_str(), s.source, s.selected))
            .collect()
    }

    fn sel(text: &str, names: &str) -> CommittedSegment {
        CommittedSegment {
            text: text.into(),
            syllables: syl(names),
            source: SegmentSource::Static(0),
            selected: true,
        }
    }

    #[test]
    fn static_word_is_one_selected_segment_with_its_canonical_key() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let xian = id(&base, "西安");
        let (segments, last) = candidate_segments(&word(xian, CandidateKind::Word), &[], &lexicon);
        assert_eq!(
            segments,
            [CommittedSegment {
                text: "西安".into(),
                syllables: syl("xi an"),
                source: SegmentSource::Static(xian),
                selected: true,
            }]
        );
        assert_eq!(
            last,
            Some(LastWord {
                id: xian,
                text: "西安".into(),
                syllables: syl("xi an"),
            })
        );
    }

    #[test]
    fn completion_and_user_candidates_carry_their_source() {
        let base = sample_base_with_lm();
        let user = user_dictionary(&[("豪的", "hao de")]);
        let lexicon = Lexicon::new(&base.dict, Some(&user));
        let full = id(&base, "中华人民共和国");
        let (segments, _) =
            candidate_segments(&word(full, CandidateKind::Completion), &[], &lexicon);
        assert_eq!(shape(&segments), [("中华人民共和国", SegmentSource::Completion, true)]);
        let (segments, last) =
            candidate_segments(&word(user_id(0), CandidateKind::Word), &[], &lexicon);
        assert_eq!(shape(&segments), [("豪的", SegmentSource::User(user_id(0)), true)]);
        assert_eq!(segments[0].syllables, syl("hao de"));
        assert_eq!(last.map(|w| w.id), Some(user_id(0)));
    }

    #[test]
    fn owned_sentence_expands_into_unselected_segments_with_canonical_keys() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        // woaibj：北京 走 [b, j] 两个简拼，段里仍记规范键 bei jing
        let s = sentences_of(&base, b"woaibj");
        let (segments, last) = candidate_segments(&owned("我爱北京"), &s, &lexicon);
        let sentence = SegmentSource::Sentence;
        assert_eq!(
            shape(&segments),
            [("我", sentence, false), ("爱", sentence, false), ("北京", sentence, false)]
        );
        assert_eq!(segments[2].syllables, syl("bei jing"));
        assert_eq!(last.map(|w| w.text), Some("北京".to_string()));
    }

    #[test]
    fn placeholder_arcs_become_raw_segments() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let s = sentences_of(&base, b"woiai");
        let (segments, last) = candidate_segments(&owned("我i爱"), &s, &lexicon);
        assert_eq!(
            shape(&segments),
            [
                ("我", SegmentSource::Sentence, false),
                ("i", SegmentSource::Raw, false),
                ("爱", SegmentSource::Sentence, false)
            ]
        );
        assert!(segments[1].syllables.is_empty());
        assert_eq!(last.map(|w| w.text), Some("爱".to_string()));
        let s = sentences_of(&base, b"iu");
        let (segments, last) = candidate_segments(&owned("iu"), &s, &lexicon);
        assert_eq!(
            shape(&segments),
            [("i", SegmentSource::Raw, false), ("u", SegmentSource::Raw, false)]
        );
        assert_eq!(last, None);
    }

    #[test]
    fn unknown_owned_text_falls_back_to_one_raw_segment() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let (segments, last) = candidate_segments(&owned("??"), &[], &lexicon);
        assert_eq!(shape(&segments), [("??", SegmentSource::Raw, false)]);
        assert_eq!(last, None);
    }

    #[test]
    fn joined_requires_two_selected_segments_without_raw() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        assert_eq!(
            joined_word(&[sel("豪", "hao"), sel("的", "de")], &lexicon),
            Some(JoinedWord {
                text: "豪的".into(),
                syllables: syl("hao de"),
                exists: false,
            })
        );
        assert_eq!(joined_word(&[sel("豪", "hao")], &lexicon), None);
        let mut incidental = sel("的", "de");
        incidental.selected = false;
        assert_eq!(joined_word(&[sel("豪", "hao"), incidental], &lexicon), None);
        let raw = CommittedSegment {
            text: "i".into(),
            syllables: Vec::new(),
            source: SegmentSource::Raw,
            selected: true,
        };
        assert_eq!(joined_word(&[sel("豪", "hao"), raw], &lexicon), None);
    }

    #[test]
    fn joined_marks_words_already_in_either_book() {
        let base = sample_base_with_lm();
        let plain = Lexicon::new(&base.dict, None);
        // base 有「好的 hao de」：已存在只计数
        assert!(joined_word(&[sel("好", "hao"), sel("的", "de")], &plain).unwrap().exists);
        // 同字不同音不算已有
        assert!(!joined_word(&[sel("好", "hao"), sel("的", "di")], &plain).unwrap().exists);
        let user = user_dictionary(&[("豪的", "hao de")]);
        let with_user = Lexicon::new(&base.dict, Some(&user));
        assert!(joined_word(&[sel("豪", "hao"), sel("的", "de")], &with_user).unwrap().exists);
    }

    #[test]
    fn joined_respects_the_char_limit_and_otherwise_always_fills() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let eight: Vec<CommittedSegment> = (0..8).map(|_| sel("好", "hao")).collect();
        assert!(joined_word(&eight, &lexicon).is_some());
        let nine: Vec<CommittedSegment> = (0..9).map(|_| sel("好", "hao")).collect();
        assert_eq!(joined_word(&nine, &lexicon), None);
        // 8 字 12 个音节：引擎照填（spec「合规时总是填充」），存不存得下由学习层 valid_word 判定
        let wide: Vec<CommittedSegment> = (0..4).map(|_| sel("好的", "hao de hao")).collect();
        let joined = joined_word(&wide, &lexicon).unwrap();
        assert_eq!((joined.syllables.len(), joined.exists), (12, false));
    }
}
```

在 `crates/lingxi-engine/src/lib.rs` 模块表加 `pub mod commit;`（`pub mod candidates;` 之后）。

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine commit::`
Expected: 编译失败（`candidate_segments`、`LastWord`、`Part`、`USER_WORD_MAX_CHARS` 未定义）。

- [ ] **Step 3: 写实现**

`crates/lingxi-engine/src/constants.rs` 末尾加：

```rust
/// 建词护栏（spec §8.1，裁决 R6；附录 B 位置为 engine）：拼接词最多几个字。由引擎在上屏时判定，
/// 不进 `TUNABLES`。
pub const USER_WORD_MAX_CHARS: usize = 8;
```

`crates/lingxi-engine/src/candidates/sentence.rs`：`Bound` 结构体之后加

```rust
/// 整句的一条弧：词库词（base 或用户词 id）或占位弧的原始字母。上屏时逐段展开（spec §8.1）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Part {
    Word(WordId),
    Raw(String),
}
```

`Sentence` 结构体在 `pub bounds: Vec<Bound>,` 之后加

```rust
    /// 逐弧的词或原始字母，按从前到后。
    pub parts: Vec<Part>,
```

`from_trace` 整体替换为：

```rust
fn from_trace(trace: &Trace<'_>, lexicon: &Lexicon<'_>, keys: &[u8]) -> Sentence {
    let mut text = String::new();
    let mut bounds = Vec::new();
    let mut parts = Vec::new();
    let mut word_count = 0;
    let mut last_word = None;
    for arc in &trace.arcs {
        match arc.word {
            Some(word) => {
                text.push_str(lexicon.text(word).unwrap_or(""));
                word_count += 1;
                last_word = Some(word);
                parts.push(Part::Word(word));
                bounds.extend(arc.bounds.iter().map(|&end| Bound { end, raw: false }));
            }
            None => {
                let raw = String::from_utf8_lossy(keys.get(arc.start..arc.end).unwrap_or(&[]));
                text.push_str(&raw);
                last_word = None;
                parts.push(Part::Raw(raw.into_owned()));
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
        abbrev: trace.abbrev,
        partial: trace.partial,
        key_span: trace.arcs.last().map_or(0, |a| a.end),
        single_word,
        all_raw: trace.arcs.iter().all(|a| a.is_placeholder()),
        last_word,
        word_count,
        bounds,
        parts,
    }
}
```

`crates/lingxi-engine/src/preedit.rs` 测试辅助 `sentence` 的结构体字面量在 `bounds,` 之后加 `parts: Vec::new(),`。

`crates/lingxi-engine/src/commit.rs` 测试模块之前写入：

```rust
//! 上屏记录的构造（spec §7.4、§8.1，2026-09-24 修订（分期 4））：候选 → 上屏段与末词；
//! 建词规则 → 拼接词。纯函数，引擎（Task 8）与 CLI 的 `eval --learn` 共用。
use lingxi_dict::WordId;

use crate::candidates::sentence::{Part, Sentence};
use crate::constants::USER_WORD_MAX_CHARS;
use crate::learner::{CommittedSegment, JoinedWord, SegmentSource};
use crate::lexicon::{Lexicon, is_user};
use crate::types::{Candidate, CandidateKind, TextRef};

/// 上次上屏的末词：id 只在两次用户词典重建之间有效，文本与规范音节用于重解析（spec §8.1）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LastWord {
    pub id: WordId,
    pub text: String,
    pub syllables: Vec<u16>,
}

impl LastWord {
    /// 查不到文本（id 越界）时为 None。
    pub fn of(id: WordId, lexicon: &Lexicon<'_>) -> Option<LastWord> {
        Some(LastWord {
            id,
            text: lexicon.text(id)?.to_string(),
            syllables: lexicon.key_of(id).unwrap_or_default(),
        })
    }
}

/// 一个候选展开成的上屏段与它的末词（spec §7.4、§8.1）。`Static` 候选（词、字、补全、退化成单词
/// 的整句）是一段、显式点选；`Owned` 整句（含全占位的 `Raw` 候选）按弧展开成逐词段，词段来源为
/// `Sentence`、非点选，占位弧段为 `Raw`；找不到对应整句（不应发生）时退化为一段 `Raw`。
pub fn candidate_segments(
    candidate: &Candidate,
    sentences: &[Sentence],
    lexicon: &Lexicon<'_>,
) -> (Vec<CommittedSegment>, Option<LastWord>) {
    match &candidate.text {
        TextRef::Static { word_id } => {
            let id = *word_id;
            let source = if candidate.kind == CandidateKind::Completion {
                SegmentSource::Completion
            } else if is_user(id) {
                SegmentSource::User(id)
            } else {
                SegmentSource::Static(id)
            };
            (
                vec![word_segment(id, source, true, lexicon)],
                LastWord::of(id, lexicon),
            )
        }
        TextRef::Owned(text) => match sentences.iter().find(|s| s.text == *text) {
            Some(sentence) => sentence_segments(sentence, lexicon),
            None => (vec![raw_segment(text)], None),
        },
    }
}

fn sentence_segments(
    sentence: &Sentence,
    lexicon: &Lexicon<'_>,
) -> (Vec<CommittedSegment>, Option<LastWord>) {
    let segments = sentence
        .parts
        .iter()
        .map(|part| match part {
            Part::Word(id) => word_segment(*id, SegmentSource::Sentence, false, lexicon),
            Part::Raw(raw) => raw_segment(raw),
        })
        .collect();
    let last = match sentence.parts.last() {
        Some(Part::Word(id)) => LastWord::of(*id, lexicon),
        _ => None,
    };
    (segments, last)
}

fn word_segment(
    id: WordId,
    source: SegmentSource,
    selected: bool,
    lexicon: &Lexicon<'_>,
) -> CommittedSegment {
    CommittedSegment {
        text: lexicon.text(id).unwrap_or("").to_string(),
        syllables: lexicon.key_of(id).unwrap_or_default(),
        source,
        selected,
    }
}

fn raw_segment(text: &str) -> CommittedSegment {
    CommittedSegment {
        text: text.to_string(),
        syllables: Vec::new(),
        source: SegmentSource::Raw,
        selected: false,
    }
}

/// 建词规则（spec §8.1，裁决 R6）：全部段显式点选、段数 ≥ 2、无 `Raw` 段、总字数 ≤
/// `USER_WORD_MAX_CHARS` 时总是返回拼接词，`exists` 由 `Lexicon::find` 判定；不合规为 None。
/// 存不进用户词典的拼接词（音节超过 `MAX_SYLLABLES`、含空音节段）由学习层的 `valid_word` 过滤。
pub fn joined_word(segments: &[CommittedSegment], lexicon: &Lexicon<'_>) -> Option<JoinedWord> {
    let eligible = segments.len() >= 2
        && segments
            .iter()
            .all(|s| s.selected && s.source != SegmentSource::Raw);
    if !eligible {
        return None;
    }
    let text: String = segments.iter().map(|s| s.text.as_str()).collect();
    if text.chars().count() > USER_WORD_MAX_CHARS {
        return None;
    }
    let syllables: Vec<u16> = segments
        .iter()
        .flat_map(|s| s.syllables.iter().copied())
        .collect();
    let exists = lexicon.find(&syllables, &text).is_some();
    Some(JoinedWord {
        text,
        syllables,
        exists,
    })
}
```

`crates/lingxi-engine/src/lib.rs` 再导出区加 `pub use commit::{LastWord, joined_word};`。

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-engine`
Expected: 全部通过（`commit::tests` 8 条；其余不变）。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-engine/src/commit.rs crates/lingxi-engine/src/candidates/sentence.rs crates/lingxi-engine/src/preedit.rs crates/lingxi-engine/src/constants.rs crates/lingxi-engine/src/lib.rs
git commit -m "feat: 上屏记录构造：候选展开成上屏段、规范音节、建词护栏与已存在判定"
```

---

### Task 8: 引擎学习接线 I——挂 learner、学习开关、上屏回调

spec §7.4、§7.5、§8.1：`Engine::with_learner(Box<dyn Learner>)`、`set_learning(bool)`（默认开）；全覆盖上屏时（学习开启且挂了 learner）以 `Commit { segments, context, joined }` 调 `on_commit`——`segments` 是已上屏段依次加本次候选段，`context` 是 `last_commit` 的文本，`joined` 由引擎按建词规则填；`Enter` 不调、学习关不调。末词记为 `last_commit: Option<LastWord>`（原 `last_commit_word`）。`composition::Segment` 补 `syllables` 与 `source`。引擎的 `lexicon()` / `scorer()` 从本任务起带上 learner 的用户词典与个人分，所以用户词进候选、个人 bigram 参与整句。无 learner 时行为与分期 3.5 逐字节相同。落盘、`persist_hint`、epoch 重解析在 Task 9。学习接线放子模块 `engine/learning.rs`（`engine.rs` 本身声明 `mod learning;`），以免 `engine.rs` 超 400 行。

**Files:**
- Modify: `crates/lingxi-engine/src/composition.rs:1-156`（整文件替换）
- Modify: `crates/lingxi-engine/src/engine.rs`（非测试部分整体替换；测试模块不动）
- Create: `crates/lingxi-engine/src/engine/learning.rs`
- Modify: `crates/lingxi-engine/src/preedit.rs`（测试 `placeholder_bounds_are_raw_and_committed_segments_lead` 里的 `Segment` 字面量与 use）
- Create: `crates/lingxi-engine/tests/learning.rs`

**Interfaces:**
- Consumes: Task 1 的 `Learner`、`Commit`、`CommittedSegment`、`SegmentSource`；Task 3 的 `Lexicon`；Task 5 的 `Scorer::for_engine`、testkit `FakeLearner`、`LearnLog`、`user_dictionary`；Task 6 的 `merge`；Task 7 的 `candidate_segments`、`joined_word`、`LastWord`。
- Produces:
  - `pub fn Engine::with_learner(self, learner: Box<dyn Learner>) -> Engine`
  - `pub fn Engine::set_learning(&mut self, enabled: bool)`
  - `pub fn Engine::last_commit(&self) -> Option<&LastWord>`（宿主与测试可读；spec 未列，属只读访问器）
  - `pub(super) fn Engine::finish_commit(&mut self, segments: Vec<CommittedSegment>, last: Option<LastWord>)`、`pub(super) fn Engine::settle(&mut self)`（Task 9 扩展 `settle`）
  - `composition::Segment { text, last_word, keys, syllables: Vec<u16>, source: SegmentSource }`；`Composition::commit_partial(&mut self, segment: CommittedSegment, last_word: Option<WordId>, span: usize)`；`Composition::committed_segments(&self) -> Vec<CommittedSegment>`；`Composition::last_segment(&self) -> Option<&Segment>`

- [ ] **Step 1: 写失败测试**

新建 `crates/lingxi-engine/tests/learning.rs`：

```rust
//! 学习接线的端到端用例（spec §7.4、§7.5、§8.1、§8.3，分期 4）：用 testkit 的 FakeLearner 观察
//! 引擎给学习层的回调、落盘提示与 epoch 重解析，以及用户词与个人 bigram 的排序黄金用例。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::lexicon::user_id;
use lingxi_engine::testkit::{FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary};
use lingxi_engine::{
    Base, Commit, Engine, EngineConfig, Frame, InputScheme, JoinedWord, KeyEvent, NoLearner,
    SegmentSource, syllable_id,
};

fn quanpin() -> EngineConfig {
    EngineConfig::new(InputScheme::QuanPin)
}

fn engine_with(learner: FakeLearner, lm: bool) -> Engine {
    let base = if lm {
        sample_base_with_lm()
    } else {
        Base::from_dictionary(sample_dictionary())
    };
    Engine::new(base, quanpin()).with_learner(Box::new(learner))
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    frame
}

fn select_text(engine: &mut Engine, text: &str) -> Frame {
    let frame = engine.frame();
    let index = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == text)
        .unwrap_or_else(|| panic!("`{text}` not among candidates"));
    engine.handle(KeyEvent::Select(index as u16))
}

fn syl(names: &str) -> Vec<u16> {
    names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
}

/// (文本, 规范音节, 是否显式点选)
fn shape(commit: &Commit) -> Vec<(String, Vec<u16>, bool)> {
    commit
        .segments
        .iter()
        .map(|s| (s.text.clone(), s.syllables.clone(), s.selected))
        .collect()
}

fn with_user(rows: &[(&str, &str)]) -> FakeLearner {
    FakeLearner {
        user: Some(user_dictionary(rows)),
        ..FakeLearner::default()
    }
}

#[test]
fn partial_then_full_commit_reports_segments_context_and_joined_word() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    type_keys(&mut engine, "nihao");
    select_text(&mut engine, "你");
    let frame = select_text(&mut engine, "好");
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    let commits = log.commits();
    assert_eq!(commits.len(), 2);
    assert_eq!(shape(&commits[0]), [("我".to_string(), syl("wo"), true)]);
    assert_eq!((commits[0].context.as_deref(), &commits[0].joined), (None, &None));
    assert_eq!(
        shape(&commits[1]),
        [
            ("你".to_string(), syl("ni"), true),
            ("好".to_string(), syl("hao"), true)
        ]
    );
    assert!(matches!(commits[1].segments[0].source, SegmentSource::Static(_)));
    assert_eq!(commits[1].context.as_deref(), Some("我"));
    // 「你好」在 base 里：已存在只计数
    assert_eq!(
        commits[1].joined,
        Some(JoinedWord {
            text: "你好".into(),
            syllables: syl("ni hao"),
            exists: true,
        })
    );
    assert_eq!(engine.last_commit().map(|w| w.text.as_str()), Some("好"));
}

#[test]
fn sentence_commit_expands_into_unselected_segments_without_joined_word() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "woaibeijing");
    engine.handle(KeyEvent::Space);
    let commit = &log.commits()[0];
    assert_eq!(
        shape(commit),
        [
            ("我".to_string(), syl("wo"), false),
            ("爱".to_string(), syl("ai"), false),
            ("北京".to_string(), syl("bei jing"), false)
        ]
    );
    assert!(commit.segments.iter().all(|s| s.source == SegmentSource::Sentence));
    assert_eq!(commit.joined, None);
}

#[test]
fn a_new_word_is_offered_when_absent_from_both_books() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "haode");
    select_text(&mut engine, "豪");
    select_text(&mut engine, "的");
    assert_eq!(
        log.commits()[0].joined,
        Some(JoinedWord {
            text: "豪的".into(),
            syllables: syl("hao de"),
            exists: false,
        })
    );
}

#[test]
fn learning_off_skips_on_commit_and_enter_never_learns() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    engine.set_learning(false);
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    assert!(log.commits().is_empty());
    engine.set_learning(true);
    type_keys(&mut engine, "nihao");
    select_text(&mut engine, "你");
    for _ in 0..3 {
        engine.handle(KeyEvent::Backspace);
    }
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("你"));
    assert!(log.commits().is_empty());
    // Enter 上屏的末段仍记为上次上屏末词（上下文延续，但不学习）
    assert_eq!(engine.last_commit().map(|w| w.text.as_str()), Some("你"));
}

#[test]
fn user_words_are_candidates_and_commit_as_user_segments() {
    let learner = with_user(&[("豪的", "hao de")]);
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    let frame = type_keys(&mut engine, "haode");
    assert!(frame.candidates.iter().any(|c| engine.resolve(&c.text) == "豪的"));
    select_text(&mut engine, "豪的");
    let commit = &log.commits()[0];
    assert_eq!(commit.segments[0].source, SegmentSource::User(user_id(0)));
    assert!(commit.segments[0].selected);
    assert_eq!(engine.last_commit().map(|w| w.id), Some(user_id(0)));
}

#[test]
fn no_op_learner_changes_nothing() {
    let script: &[&str] = &["nihao", "#3", " ", "woxian", " ", "zhonghua", "#0", "iu", "\n"];
    let mut plain = Engine::new(sample_base_with_lm(), quanpin());
    let mut hosted =
        Engine::new(sample_base_with_lm(), quanpin()).with_learner(Box::new(NoLearner));
    for step in script {
        let (a, b) = match *step {
            " " => (plain.handle(KeyEvent::Space), hosted.handle(KeyEvent::Space)),
            "\n" => (plain.handle(KeyEvent::Enter), hosted.handle(KeyEvent::Enter)),
            s if s.starts_with('#') => {
                let i: u16 = s[1..].parse().unwrap();
                (plain.handle(KeyEvent::Select(i)), hosted.handle(KeyEvent::Select(i)))
            }
            keys => (type_keys(&mut plain, keys), type_keys(&mut hosted, keys)),
        };
        assert_eq!(a, b, "diverged at {step:?}");
        assert_eq!(plain.predictions(5), hosted.predictions(5));
    }
}

```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine --test learning`
Expected: 编译失败（`with_learner`、`set_learning`、`last_commit` 未定义）。

- [ ] **Step 3: `composition.rs` 整文件替换**

```rust
//! 一次合成的纯数据：已上屏段与剩余键。不查词、不打分；引擎据此决定词图是追加还是重放。
use lingxi_dict::WordId;
use lingxi_pinyin::quanpin::SEPARATOR_KEY;

use crate::learner::{CommittedSegment, SegmentSource};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Segment {
    pub text: String,
    /// 段末词（供下一段的首词上下文）；`Raw` 上屏没有。
    pub last_word: Option<WordId>,
    /// 这一段消耗的键，退格恢复时放回剩余键。
    pub keys: Vec<u8>,
    /// 规范音节（`Lexicon::key_of`），供上屏记录（spec §7.4、§8.1）。
    pub syllables: Vec<u16>,
    pub source: SegmentSource,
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

    pub fn last_segment(&self) -> Option<&Segment> {
        self.segments.last()
    }

    /// 已上屏段按上屏记录的形状给出；部分上屏只来自显式点选（spec §8.1）。
    pub fn committed_segments(&self) -> Vec<CommittedSegment> {
        self.segments
            .iter()
            .map(|s| CommittedSegment {
                text: s.text.clone(),
                syllables: s.syllables.clone(),
                source: s.source,
                selected: true,
            })
            .collect()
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

    /// 把剩余键的前 `span` 个连同这一段存起来；`span` 超出剩余键数按全部算。
    pub fn commit_partial(
        &mut self,
        segment: CommittedSegment,
        last_word: Option<WordId>,
        span: usize,
    ) {
        let span = span.min(self.keys.len());
        let rest = self.keys.split_off(span);
        let keys = std::mem::replace(&mut self.keys, rest);
        self.segments.push(Segment {
            text: segment.text,
            last_word,
            keys,
            syllables: segment.syllables,
            source: segment.source,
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

    fn seg(text: &str, syllables: &[u16]) -> CommittedSegment {
        CommittedSegment {
            text: text.into(),
            syllables: syllables.to_vec(),
            source: SegmentSource::Static(3),
            selected: true,
        }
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
        c.commit_partial(seg("你", &[221]), Some(3), 2);
        assert_eq!(c.keys, b"hao");
        assert_eq!(c.segments[0].keys, b"ni");
        assert_eq!(c.segments[0].syllables, [221]);
        assert_eq!(c.committed_text(), "你");
        assert_eq!(c.last_word(), Some(3));
        assert_eq!(c.total_keys(), 5);
        c.commit_partial(seg("好", &[119]), None, 99);
        assert!(c.keys.is_empty() && c.segments.len() == 2 && c.last_word().is_none());
        assert_eq!(c.last_segment().map(|s| s.text.as_str()), Some("好"));
    }

    #[test]
    fn committed_segments_are_all_explicit_selections() {
        let mut c = typed(b"nihao");
        c.commit_partial(seg("你", &[221]), Some(3), 2);
        c.commit_partial(seg("好", &[119]), Some(4), 3);
        let segments = c.committed_segments();
        assert_eq!(segments, [seg("你", &[221]), seg("好", &[119])]);
        assert!(segments.iter().all(|s| s.selected));
    }

    #[test]
    fn restore_only_when_no_keys_remain() {
        let mut c = typed(b"nihao");
        c.commit_partial(seg("你", &[221]), Some(3), 2);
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
        c.commit_partial(seg("x", &[]), None, 2);
        assert_eq!(c.push_key(b'c', 2), Push::Truncated);
        c.clear();
        assert!(c.is_empty() && !c.truncated);
    }
}
```

`crates/lingxi-engine/src/preedit.rs` 测试模块：use 区加 `use crate::learner::SegmentSource;`；`placeholder_bounds_are_raw_and_committed_segments_lead` 里的 `Segment { text: "我".into(), last_word: Some(1), keys: b"wo".to_vec() }` 改为：

```rust
        c.segments.push(Segment {
            text: "我".into(),
            last_word: Some(1),
            keys: b"wo".to_vec(),
            syllables: Vec::new(),
            source: SegmentSource::Static(1),
        });
```

- [ ] **Step 4: `engine.rs` 非测试部分整体替换**

```rust
//! 引擎门面：事件 → 合成状态 → 词图 → 候选/preedit → `Frame`。按键路径永不 panic、永不
//! 返回错误：非法键忽略，越界选择回显，上下文变化整体重放。学习接线（挂 learner、上屏回调、
//! 落盘委托）在 `engine/learning.rs`。
mod learning;

use lingxi_dict::WordId;

use crate::base::Base;
use crate::candidates::assemble::assemble;
use crate::candidates::completion::completions;
use crate::candidates::prefix::{merge, rank};
use crate::candidates::sentence::{Sentence, sentences};
use crate::commit::{LastWord, candidate_segments};
use crate::composition::{Composition, Push, Segment};
use crate::config::EngineConfig;
use crate::constants::{EXPLAIN_LOSERS, SENTENCE_ALTERNATIVES};
use crate::lattice::Lattice;
use crate::learner::{CommittedSegment, Learner, SegmentSource};
use crate::lexicon::Lexicon;
use crate::preedit::build_preedit;
use crate::scorer::{Context, Scorer};
use crate::types::{Candidate, CandidateKind, Frame, KeyEvent, TextRef};

pub struct Engine {
    base: Base,
    config: EngineConfig,
    composition: Composition,
    lattice: Lattice,
    /// 上一次上屏的末词：下一次合成的首词上下文与个人 n-gram 前文；`reset()` 清空。
    last_commit: Option<LastWord>,
    learner: Option<Box<dyn Learner>>,
    /// 学习开关（默认开）：关时不调 `on_commit`，用户词与个人分照常参与打分。
    learning: bool,
}

impl Engine {
    pub fn new(base: Base, config: EngineConfig) -> Engine {
        Engine {
            base,
            config,
            composition: Composition::default(),
            lattice: Lattice::new(Context::Start),
            last_commit: None,
            learner: None,
            learning: true,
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

    /// 上次上屏的末词（id、文本、规范音节）；`reset()` 后与以占位弧结尾的上屏后为 None。
    pub fn last_commit(&self) -> Option<&LastWord> {
        self.last_commit.as_ref()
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
                self.settle();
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
        self.last_commit = None;
        self.settle();
    }

    pub fn frame(&self) -> Frame {
        let (sentences, candidates) = self.candidate_list();
        // preedit 跟候选首位的整句走（空格上屏的就是它）
        let preedit = build_preedit(&self.composition, sentences.first());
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

    /// 当前上下文词的 bigram 后继；无语言模型或无上下文词为空。只用静态 bigram，不混个人
    /// bigram（spec §13）；上下文是用户词时 lingxi-lm 查不到它，为空。
    pub fn predictions(&self, limit: usize) -> Vec<Candidate> {
        let (Some(lm), Some(word)) = (self.base.lm.as_ref(), self.context_word()) else {
            return Vec::new();
        };
        let lexicon = self.lexicon();
        lm.successors(Some(word), limit)
            .into_iter()
            .filter(|(word_id, _)| (*word_id as usize) < self.base.dict.len())
            .map(|(word_id, _)| Candidate {
                text: TextRef::Static { word_id },
                key_span: 0,
                kind: kind_of(&lexicon, word_id),
            })
            .collect()
    }

    pub fn resolve<'a>(&'a self, text: &'a TextRef) -> &'a str {
        match text {
            TextRef::Static { word_id } => self.lexicon().text(*word_id).unwrap_or(""),
            TextRef::Owned(owned) => owned,
        }
    }

    /// base 与 learner 用户词典的统一视图。
    pub(crate) fn lexicon(&self) -> Lexicon<'_> {
        let user = self.learner.as_deref().and_then(|l| l.user_words());
        Lexicon::new(&self.base.dict, user)
    }

    /// 计分器：词图、前缀候选、补全与 explain 共用；带 learner 的用户词与个人分。
    pub(crate) fn scorer(&self) -> Scorer<'_> {
        Scorer::for_engine(&self.base, self.learner.as_deref(), &self.config)
    }

    /// 中选路径的逐弧分数拆解与落选整句；没有键时为空。
    pub fn explain(&self) -> crate::explain::Explain {
        crate::explain::explain(
            &self.lattice,
            &self.scorer(),
            &self.composition.keys,
            SENTENCE_ALTERNATIVES,
            EXPLAIN_LOSERS,
        )
    }

    fn candidate_list(&self) -> (Vec<Sentence>, Vec<Candidate>) {
        let scorer = self.scorer();
        let lexicon = scorer.lexicon();
        let keys = &self.composition.keys;
        let sentences = sentences(&self.lattice, &lexicon, keys, SENTENCE_ALTERNATIVES);
        // R2：前缀词与补全合池，按统一归并键一次排序
        let mut pool = rank(&scorer, &self.config, keys, self.context());
        pool.extend(completions(&self.lattice, &scorer, &self.config));
        let candidates = assemble(&sentences, &merge(pool, &lexicon), &lexicon);
        (sentences, candidates)
    }

    fn context_word(&self) -> Option<WordId> {
        self.composition
            .last_word()
            .or(self.last_commit.as_ref().map(|w| w.id))
    }

    fn context(&self) -> Context {
        self.context_word().map_or(Context::Start, Context::Word)
    }

    fn relattice(&mut self) {
        let ctx = self.context();
        let scorer = Scorer::for_engine(&self.base, self.learner.as_deref(), &self.config);
        self.lattice
            .rebuild(&scorer, &self.config, &self.composition.keys, ctx);
    }

    fn push_key(&mut self, key: u8) {
        if self.composition.push_key(key, self.config.max_keys) == Push::Pushed {
            let scorer = Scorer::for_engine(&self.base, self.learner.as_deref(), &self.config);
            self.lattice
                .push_key(&scorer, &self.config, &self.composition.keys);
        }
    }

    fn backspace(&mut self) {
        if self.composition.pop_key() {
            self.lattice.pop_key();
        } else if self.composition.restore_segment() {
            self.relattice();
        }
    }

    /// 越界回显；全覆盖候选上屏（补全按「覆盖全部剩余键」处理，spec §7.4）；部分候选追加成段并以
    /// 其为上下文重放。部分候选只会是前缀词（整句总是全覆盖），展开后恰为一段。
    fn select(&mut self, index: usize) -> Option<String> {
        let (sentences, candidates) = self.candidate_list();
        let candidate = candidates.get(index)?.clone();
        let text = self.resolve(&candidate.text).to_string();
        let (segments, last) = candidate_segments(&candidate, &sentences, &self.lexicon());
        let span = usize::from(candidate.key_span);
        if span < self.composition.keys.len() {
            let last_word = last.map(|w| w.id);
            let segment = segments
                .into_iter()
                .next()
                .unwrap_or_else(|| raw_segment(text));
            self.composition.commit_partial(segment, last_word, span);
            self.relattice();
            return None;
        }
        let commit = self.composition.committed_text() + &text;
        let mut all = self.composition.committed_segments();
        all.extend(segments);
        self.finish_commit(all, last);
        Some(commit)
    }

    /// 已上屏段文本 + 剩余原始字母；合成为空回显。不调 `on_commit`（spec §7.4）。
    fn enter(&mut self) -> Option<String> {
        if self.composition.is_empty() {
            return None;
        }
        let raw = String::from_utf8_lossy(&self.composition.keys).into_owned();
        let commit = self.composition.committed_text() + &raw;
        self.last_commit = if self.composition.keys.is_empty() {
            self.composition.last_segment().and_then(segment_last_word)
        } else {
            None
        };
        self.composition.clear();
        self.settle();
        Some(commit)
    }
}

fn segment_last_word(segment: &Segment) -> Option<LastWord> {
    Some(LastWord {
        id: segment.last_word?,
        text: segment.text.clone(),
        syllables: segment.syllables.clone(),
    })
}

fn raw_segment(text: String) -> CommittedSegment {
    CommittedSegment {
        text,
        syllables: Vec::new(),
        source: SegmentSource::Raw,
        selected: true,
    }
}

fn kind_of(lexicon: &Lexicon<'_>, word_id: WordId) -> CandidateKind {
    if lexicon.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
        CandidateKind::Char
    } else {
        CandidateKind::Word
    }
}
```

新建 `crates/lingxi-engine/src/engine/learning.rs`：

```rust
//! 学习接线（spec §7.4、§7.5、§8.1）：挂 learner、学习开关、全覆盖上屏的回调与合成清空后的收尾。
use super::Engine;
use crate::commit::{LastWord, joined_word};
use crate::learner::{Commit, CommittedSegment, Learner};

impl Engine {
    /// 挂上学习层（spec §7.5）。不挂时引擎行为与分期 3.5 逐字节相同。
    pub fn with_learner(mut self, learner: Box<dyn Learner>) -> Engine {
        self.learner = Some(learner);
        self.relattice();
        self
    }

    /// 学习开关（默认开）。关时不调 `on_commit`、不推进 tick，用户词仍可查；宿主在密码框与安全
    /// 输入场景关闭，离开后恢复（spec §7.5 宿主契约）。
    pub fn set_learning(&mut self, enabled: bool) {
        self.learning = enabled;
    }

    /// 全覆盖上屏的收尾：清空合成、记住末词，学习开启且挂了 learner 时以 `Commit` 回调
    /// （`context` 是本次之前的末词文本，`joined` 由引擎按建词规则填），再收尾。
    pub(super) fn finish_commit(&mut self, segments: Vec<CommittedSegment>, last: Option<LastWord>) {
        let context = self.last_commit.as_ref().map(|w| w.text.clone());
        self.composition.clear();
        self.last_commit = last;
        if self.learning && self.learner.is_some() {
            let joined = joined_word(&segments, &self.lexicon());
            let commit = Commit {
                segments,
                context,
                joined,
            };
            if let Some(learner) = self.learner.as_mut() {
                learner.on_commit(&commit);
            }
        }
        self.settle();
    }

    /// 合成刚清空后的收尾：重放空词图（Task 9 在此前加上推迟的重建与末词重解析）。
    pub(super) fn settle(&mut self) {
        self.relattice();
    }
}
```

- [ ] **Step 5: 跑测试确认通过**

Run: `cargo test -p lingxi-engine`
Expected: 全部通过（`tests/learning.rs` 6 条；`golden`、`engine_prop`、单元测试不变）。
Run: `cargo test --workspace && cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 全绿、干净；`wc -l crates/lingxi-engine/src/engine.rs` ≤ 400。

- [ ] **Step 6: 提交**

```bash
git add crates/lingxi-engine/src/composition.rs crates/lingxi-engine/src/engine.rs crates/lingxi-engine/src/engine/learning.rs crates/lingxi-engine/src/preedit.rs crates/lingxi-engine/tests/learning.rs
git commit -m "feat: 引擎挂学习层：学习开关、全覆盖上屏回调 on_commit、Enter 不学习"
```

---

### Task 9: 引擎学习接线 II——落盘委托、落盘提示、推迟重建与末词重解析

spec §7.5、§8.1「id 稳定性」、§8.3：`Engine::persist()` 是唯一落盘入口，委托 `Learner::persist`，无 learner 时 `Ok(())`，失败包成 `Error::Learning`；脏标记归引擎——`dirty`（调过 `on_commit` 且此后无成功 `persist`）与 `reset_pending`（`reset()` 时 `dirty` 为真则置真）；`persist_hint() = learner.persist_hint() || reset_pending`，`Frame.persist_hint` 取同值；任一次 `persist` 调用后 `reset_pending` 清零，成功才清 `dirty`。合成中不重建：`persist()` 返回时合成为空才立即调 `rebuild_if_pending()`，否则在下一次合成清空时调；每次可能重建之后读 `user_words_epoch()`，变了就用 `Lexicon::find(syllables, text)` 重解析末词 id（base 词 id 稳定，不必重解析），找不到退为 `None`。合成清空的时刻：`Escape`、`Enter`、`reset()`、全覆盖上屏（spec 已修订列入全覆盖上屏：学习关时它不调 `on_commit`，也要执行推迟的重建）。

**Files:**
- Modify: `crates/lingxi-engine/src/engine.rs`（Task 8 版本：`Engine` 结构体、`new`、`reset`、`frame`）
- Modify: `crates/lingxi-engine/src/engine/learning.rs`（整文件替换）
- Modify: `crates/lingxi-engine/src/types.rs:53-62`（`Frame` 加字段）、`:68-74`（测试）
- Modify: `crates/lingxi-engine/tests/learning.rs`（use 区、加 9 条用例）
- Modify: `crates/lingxi-engine/tests/engine_prop.rs:1-11`、`:25-50`、`:78` 附近
- Test: 上述两个测试文件

**Interfaces:**
- Consumes: Task 8 的 `finish_commit`、`settle`、`last_commit`；Task 1 的 `Error::Learning`；Task 5 的 `FakeLearner`（`fail_persist`、`hint`、`staged`、`on_commit_swap`、`LearnLog::persists/rebuilds`）。
- Produces:
  - `pub fn Engine::persist(&mut self) -> Result<(), Error>`
  - `pub fn Engine::persist_hint(&self) -> bool`
  - `Frame.persist_hint: bool`
  - 私有字段 `dirty`、`reset_pending`、`user_epoch`

- [ ] **Step 1: 写失败测试**

`crates/lingxi-engine/tests/learning.rs`：use 区（Task 8 写的）整体改为

```rust
use std::collections::HashMap;

use lingxi_engine::lexicon::user_id;
use lingxi_engine::testkit::{FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary};
use lingxi_engine::{
    Base, CandidateKind, Commit, Engine, EngineConfig, Error, Frame, InputScheme, JoinedWord,
    KeyEvent, LearnError, NoLearner, SegmentSource, TextRef, syllable_id,
};
```

在文件末尾加：

```rust
#[test]
fn reset_with_unsaved_learning_raises_the_hint_until_persist() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    engine.reset();
    assert!(!engine.persist_hint(), "nothing learned yet");
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    assert!(!engine.persist_hint(), "dirty, but no reset and no learner hint");
    engine.reset();
    assert!(engine.persist_hint());
    assert!(engine.frame().persist_hint);
    engine.persist().unwrap();
    assert_eq!(log.persists(), 1);
    assert!(!engine.persist_hint());
    engine.reset();
    assert!(!engine.persist_hint(), "a successful persist cleared dirty");
}

#[test]
fn failed_persist_returns_the_error_keeps_dirty_but_drops_the_reset_hint() {
    let learner = FakeLearner {
        fail_persist: true,
        ..FakeLearner::default()
    };
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    engine.reset();
    assert!(engine.persist_hint());
    assert!(matches!(
        engine.persist(),
        Err(Error::Learning(LearnError::Persist { .. }))
    ));
    assert!(!engine.persist_hint());
    engine.reset();
    assert!(engine.persist_hint(), "still dirty after a failed persist");
}

#[test]
fn frames_carry_the_learner_hint_and_no_learner_persists_trivially() {
    let hinting = FakeLearner {
        hint: true,
        ..FakeLearner::default()
    };
    let mut engine = engine_with(hinting, true);
    assert!(type_keys(&mut engine, "wo").persist_hint);
    let mut plain = Engine::new(sample_base_with_lm(), quanpin());
    assert!(!type_keys(&mut plain, "wo").persist_hint);
    assert!(plain.persist().is_ok());
    plain.reset();
    assert!(!plain.persist_hint());
}

#[test]
fn a_rebuild_during_commit_re_resolves_the_last_word() {
    let mut learner = with_user(&[("豪的", "hao de")]);
    // 上屏时重建：新词典里「好哒」(hao da) 排在「豪的」(hao de) 前面，豪的 的下标从 0 变成 1
    learner.on_commit_swap = Some(user_dictionary(&[("好哒", "hao da"), ("豪的", "hao de")]));
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "haode");
    select_text(&mut engine, "豪的");
    let last = engine.last_commit().unwrap().clone();
    assert_eq!((last.id, last.text.as_str()), (user_id(1), "豪的"));
    assert_eq!(engine.resolve(&TextRef::Static { word_id: last.id }), "豪的");
}

#[test]
fn persist_mid_composition_defers_the_rebuild_until_the_composition_clears() {
    let learner = FakeLearner {
        staged: Some(user_dictionary(&[("好哒", "hao da")])),
        ..FakeLearner::default()
    };
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    let before = log.rebuilds();
    type_keys(&mut engine, "hao");
    engine.persist().unwrap();
    assert_eq!(log.rebuilds(), before, "composition not empty: no rebuild");
    engine.handle(KeyEvent::Escape);
    assert_eq!(log.rebuilds(), before + 1);
    let frame = type_keys(&mut engine, "haoda");
    assert!(frame.candidates.iter().any(|c| engine.resolve(&c.text) == "好哒"));
    // 合成为空时 persist 立即执行推迟的重建
    engine.handle(KeyEvent::Escape);
    let now = log.rebuilds();
    engine.persist().unwrap();
    assert_eq!(log.rebuilds(), now + 1);
}

#[test]
fn a_full_commit_runs_the_deferred_rebuild_even_with_learning_off() {
    let learner = FakeLearner {
        staged: Some(user_dictionary(&[("好哒", "hao da")])),
        ..FakeLearner::default()
    };
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    engine.set_learning(false);
    type_keys(&mut engine, "hao");
    engine.persist().unwrap();
    let before = log.rebuilds();
    // 学习关：不调 on_commit，但全覆盖上屏清空了合成，推迟的重建照样执行
    engine.handle(KeyEvent::Space);
    assert_eq!(log.rebuilds(), before + 1);
    assert!(log.commits().is_empty());
    let frame = type_keys(&mut engine, "haoda");
    assert!(frame.candidates.iter().any(|c| engine.resolve(&c.text) == "好哒"));
}

#[test]
fn user_word_leads_the_first_prefix_tier() {
    let mut engine = engine_with(with_user(&[("豪的", "hao de")]), true);
    let frame = type_keys(&mut engine, "haodeni");
    let first_word = frame
        .candidates
        .iter()
        .position(|c| !matches!(c.kind, CandidateKind::Sentence | CandidateKind::Raw))
        .unwrap();
    // R3：同覆盖键数（5）的第一层里用户词在首位，先于分数更高的「好的」
    assert_eq!(engine.resolve(&frame.candidates[first_word].text), "豪的");
    assert_eq!(frame.candidates[first_word].key_span, 5);
    let haode = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == "好的")
        .unwrap();
    assert!(first_word < haode);
}

#[test]
fn a_personal_bigram_flips_a_sentence_and_shows_in_explain() {
    let mut plain = Engine::new(sample_base_with_lm(), quanpin());
    let frame = type_keys(&mut plain, "woxian");
    assert_eq!(plain.resolve(&frame.candidates[0].text), "我线");
    let learner = FakeLearner {
        bigrams: HashMap::from([
            (("我".to_string(), "先".to_string()), (-0.1, 0.5)),
            (("我".to_string(), "线".to_string()), (-5.0, 0.5)),
        ]),
        ..FakeLearner::default()
    };
    let mut engine = engine_with(learner, true);
    let frame = type_keys(&mut engine, "woxian");
    assert_eq!(engine.resolve(&frame.candidates[0].text), "我先");
    let explain = engine.explain();
    assert_eq!(explain.chosen[1].text, "先");
    // 静态分是一元 + 回退（约 −7.86）；插值后约 −0.79
    assert!(explain.chosen[1].transition > -1.0, "{:?}", explain.chosen);
}

#[test]
fn predictions_after_a_user_word_are_empty_not_a_panic() {
    let mut engine = engine_with(with_user(&[("豪的", "hao de")]), true);
    type_keys(&mut engine, "haode");
    select_text(&mut engine, "豪的");
    assert!(engine.predictions(5).is_empty());
    // 下一次合成以用户词为首词上下文（bigram 查不到，回退），照常出候选
    let frame = type_keys(&mut engine, "ni");
    assert_eq!(engine.resolve(&frame.candidates[0].text), "你");
}
```

`crates/lingxi-engine/tests/engine_prop.rs`：第 1–4 行模块注释末尾加一句「学习层随机挂或不挂（FakeLearner 带两个用户词与权重）。」；第 6 行 use 改为 `use lingxi_engine::testkit::{FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary};`；`proptest!` 的参数表在 `spelling in any::<bool>(),` 后加 `learner in any::<bool>(),`；`let mut engine = Engine::new(base, config);` 之后加：

```rust
        if learner {
            engine = engine.with_learner(Box::new(FakeLearner {
                user: Some(user_dictionary(&[("豪的", "hao de"), ("好哒", "hao da")])),
                weights: std::collections::HashMap::from([("豪的".to_string(), 1.0)]),
                ..FakeLearner::default()
            }));
        }
```

循环体末尾（`let _ = engine.candidates(3, 7);` 之前）加：

```rust
            // 事件流里没有 reset，FakeLearner 也不提示：落盘提示始终为假
            prop_assert!(!frame.persist_hint);
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-engine --test learning`
Expected: 编译失败（`persist`、`persist_hint`、`Frame.persist_hint` 未定义）。

- [ ] **Step 3: 写实现**

`crates/lingxi-engine/src/types.rs` 的 `Frame` 在 `pub truncated: bool,` 之后加：

```rust
    /// 宿主看到为真就在下一个空闲点调 `Engine::persist()`（spec §7.5、§8.3）；
    /// = `Engine::persist_hint()`。
    pub persist_hint: bool,
```

测试 `default_frame_is_empty` 的最后一行改为 `assert!(!frame.has_more && !frame.truncated && !frame.persist_hint);`。

`crates/lingxi-engine/src/engine.rs`（Task 8 版本）：
- `Engine` 结构体在 `learning: bool,` 之后加：

```rust
    /// 调过 `on_commit` 且此后没有成功的 `persist`（spec §8.3「脏标记归引擎」）。
    dirty: bool,
    /// `reset()` 时 `dirty` 为真：提示宿主落盘；任一次 `persist` 调用后清零。
    reset_pending: bool,
    /// 上次读到的 `Learner::user_words_epoch`；变了就重解析末词 id。
    user_epoch: u32,
```

- `new` 里 `learning: true,` 之后加 `dirty: false,`、`reset_pending: false,`、`user_epoch: 0,`。
- `reset` 改为：

```rust
    pub fn reset(&mut self) {
        self.composition.clear();
        self.last_commit = None;
        if self.dirty {
            self.reset_pending = true;
        }
        self.settle();
    }
```

- `frame` 的 `Frame { … }` 字面量在 `truncated: self.composition.truncated,` 之后加 `persist_hint: self.persist_hint(),`。

`crates/lingxi-engine/src/engine/learning.rs` 整文件替换为：

```rust
//! 学习接线（spec §7.4、§7.5、§8.1、§8.3）：挂 learner、学习开关、全覆盖上屏的回调、落盘委托与
//! 落盘提示、合成清空后的推迟重建与末词重解析。引擎自身不做文件 I/O。
use super::Engine;
use crate::commit::{LastWord, joined_word};
use crate::error::Error;
use crate::learner::{Commit, CommittedSegment, Learner};
use crate::lexicon::is_user;

impl Engine {
    /// 挂上学习层（spec §7.5）。不挂时引擎行为与分期 3.5 逐字节相同。
    pub fn with_learner(mut self, learner: Box<dyn Learner>) -> Engine {
        self.user_epoch = learner.user_words_epoch();
        self.learner = Some(learner);
        self.relattice();
        self
    }

    /// 学习开关（默认开）。关时不调 `on_commit`、不推进 tick，用户词仍可查；宿主在密码框与安全
    /// 输入场景关闭，离开后恢复（spec §7.5 宿主契约）。
    pub fn set_learning(&mut self, enabled: bool) {
        self.learning = enabled;
    }

    /// `learner.persist_hint() || reset_pending`，与 `Frame.persist_hint` 同值。宿主切换上下文调
    /// `reset()` 后查它，为真即调 `persist()`。
    pub fn persist_hint(&self) -> bool {
        self.reset_pending || self.learner.as_ref().is_some_and(|l| l.persist_hint())
    }

    /// 唯一落盘入口（spec §8.3），不属于 Track A：宿主只在空闲或停用时调。委托 `Learner::persist`；
    /// 无 learner 时 `Ok(())`。失败只返回错误，内存表照旧、`dirty` 保持；`reset_pending` 不论成败清零。
    /// 返回时合成为空就立即执行推迟的用户词典重建，否则等合成清空。
    pub fn persist(&mut self) -> Result<(), Error> {
        let Some(learner) = self.learner.as_mut() else {
            return Ok(());
        };
        let result = learner.persist();
        self.reset_pending = false;
        if result.is_ok() {
            self.dirty = false;
        }
        if self.composition.is_empty() {
            self.settle();
        }
        result.map_err(Error::Learning)
    }

    /// 全覆盖上屏的收尾：清空合成、记住末词，学习开启且挂了 learner 时以 `Commit` 回调
    /// （`context` 是本次之前的末词文本，`joined` 由引擎按建词规则填）并记脏，再收尾。
    pub(super) fn finish_commit(&mut self, segments: Vec<CommittedSegment>, last: Option<LastWord>) {
        let context = self.last_commit.as_ref().map(|w| w.text.clone());
        self.composition.clear();
        self.last_commit = last;
        if self.learning && self.learner.is_some() {
            let joined = joined_word(&segments, &self.lexicon());
            let commit = Commit {
                segments,
                context,
                joined,
            };
            if let Some(learner) = self.learner.as_mut() {
                learner.on_commit(&commit);
            }
            self.dirty = true;
        }
        self.settle();
    }

    /// 合成刚清空后的收尾：执行 learner 推迟的用户词典重建，epoch 变了就重解析末词 id，
    /// 再重放空词图（上下文可能变了）。
    pub(super) fn settle(&mut self) {
        self.sync_learner();
        self.relattice();
    }

    fn sync_learner(&mut self) {
        let Some(learner) = self.learner.as_mut() else {
            return;
        };
        learner.rebuild_if_pending();
        let epoch = learner.user_words_epoch();
        if epoch == self.user_epoch {
            return;
        }
        self.user_epoch = epoch;
        let last = self.last_commit.take();
        self.last_commit = last.and_then(|last| self.re_resolve(last));
    }

    /// 用户词 id 在重建后失效：按规范音节与文本在两本词典里重新找；base 词 id 稳定，原样保留。
    fn re_resolve(&self, last: LastWord) -> Option<LastWord> {
        if !is_user(last.id) {
            return Some(last);
        }
        let id = self.lexicon().find(&last.syllables, &last.text)?;
        Some(LastWord { id, ..last })
    }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-engine`
Expected: 全部通过（`tests/learning.rs` 15 条、`engine_prop` 带学习层的分支、其余不变）。
Run: `cargo test --workspace && cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check && cargo check -p lingxi-engine --target aarch64-apple-ios`
Expected: 全绿、干净；iOS 目标能编译（引擎没有新平台依赖）。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-engine/src/engine.rs crates/lingxi-engine/src/engine/learning.rs crates/lingxi-engine/src/types.rs crates/lingxi-engine/tests/learning.rs crates/lingxi-engine/tests/engine_prop.rs
git commit -m "feat: 引擎落盘委托与落盘提示，合成清空后执行推迟重建并按 epoch 重解析末词"
```

---

### Task 10: 评测每句末 `Space` 的上屏键计时与报告字段

spec §11.2（复审）：`eval` 每句末尾另发一个 `Space` 并单独计时（上屏键），报告「上屏键 p50 / p99」；§4 分期 4 门槛 4 要求打字键与上屏键 p99 都 ≤ 5ms。假设文本仍取 `Space` 之前那一帧的首选。配置行加 `user_unigram_floor`。本任务不碰学习层，与线 2 并行。

**Files:**
- Modify: `crates/lingxi-cli/src/commands/eval/mod.rs:81-98`（`convert`）
- Modify: `crates/lingxi-cli/src/commands/eval/metrics.rs:18-61`（`Stats` 与百分位）、测试模块
- Modify: `crates/lingxi-cli/src/commands/eval/report.rs:79-97`（`render_metrics`）、`:124-137`（`summary`）、`:146-161`（`config_line`）、测试模块
- Modify: `crates/lingxi-cli/tests/cli.rs:183-215`（`eval_reports_top1_and_char_accuracy`）

**Interfaces:**
- Consumes: Task 5 的 `EngineConfig.user_unigram_floor`。
- Produces: `Stats.commit_latencies_us: Vec<u32>`、`Stats::commit_p50_us()`、`Stats::commit_p99_us()`；报告行 `| 上屏键延迟 p50 | … µs |`、`| 上屏键延迟 p99 | … µs |`；摘要行末尾 `; commit p50 {}µs p99 {}µs`；配置行含 `user_unigram_floor {}`。Task 21、22 复用 `convert`。

- [ ] **Step 1: 写失败测试**

`metrics.rs` 测试模块加：

```rust
    #[test]
    fn commit_percentiles_use_their_own_samples() {
        let mut s = Stats::default();
        s.latencies_us = vec![1, 1, 1];
        s.commit_latencies_us = vec![10, 30, 20];
        assert_eq!((s.p50_us(), s.p99_us()), (1, 1));
        assert_eq!((s.commit_p50_us(), s.commit_p99_us()), (20, 30));
    }
```

`report.rs` 测试：`config_line_lists_spelling_tunables` 末尾加 `assert!(line.contains("user_unigram_floor -8"), "{line}");`；`pct_and_summary_shapes` 末尾加 `assert!(line.ends_with("; commit p50 0µs p99 0µs"), "{line}");`。

`crates/lingxi-cli/tests/cli.rs` 的 `eval_reports_top1_and_char_accuracy` 在 `assert!(text.contains("chars 90.00% (9/10)"), "{text}");` 之后加 `assert!(text.contains("; commit p50 "), "{text}");`，在 `assert!(md.contains("| 字准确率 | 90.00% (9/10) |"), "{md}");` 之后加：

```rust
    assert!(md.contains("| 上屏键延迟 p50 |"), "{md}");
    assert!(md.contains("| 上屏键延迟 p99 |"), "{md}");
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-cli`
Expected: 编译失败（`commit_latencies_us` 未定义）；补上字段后 `pct_and_summary_shapes`、`eval_reports_top1_and_char_accuracy` 失败。

- [ ] **Step 3: 写实现**

`metrics.rs` 的 `Stats` 在 `pub latencies_us: Vec<u32>,` 之后加：

```rust
    /// 每句末 `Space`（上屏键）的延迟（spec §11.2）。
    pub commit_latencies_us: Vec<u32>,
```

`impl Stats` 里 `p99_us` 之后加：

```rust
    pub fn commit_p50_us(&self) -> u32 {
        percentile(&self.commit_latencies_us, 50.0)
    }

    pub fn commit_p99_us(&self) -> u32 {
        percentile(&self.commit_latencies_us, 99.0)
    }
```

`mod.rs` 第 81–98 行 `convert` 替换为：

```rust
/// 冷启动后逐键喂入并记录每键延迟；末帧覆盖全部键的首选文本为假设，没有则空串。之后另发一个
/// `Space` 并单独计时（上屏键，spec §11.2）：挂了学习层且学习开启时它照常回调 `on_commit`。
fn convert(engine: &mut Engine, keys: &str, stats: &mut Stats) -> String {
    engine.reset();
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        let t0 = Instant::now();
        frame = engine.handle(KeyEvent::Char(key));
        stats.latencies_us.push(micros(t0));
    }
    stats.keys += keys.len();
    let hypothesis = frame
        .candidates
        .first()
        .filter(|c| usize::from(c.key_span) == keys.len())
        .map(|c| engine.resolve(&c.text).to_string())
        .unwrap_or_default();
    let t0 = Instant::now();
    engine.handle(KeyEvent::Space);
    stats.commit_latencies_us.push(micros(t0));
    hypothesis
}

fn micros(t0: Instant) -> u32 {
    t0.elapsed().as_micros().min(u128::from(u32::MAX)) as u32
}
```

`report.rs` 的 `render_metrics` 在「每键延迟 p99」行之后加：

```rust
    out.push_str(&format!(
        "| 上屏键延迟 p50 | {} µs |\n",
        stats.commit_p50_us()
    ));
    out.push_str(&format!(
        "| 上屏键延迟 p99 | {} µs |\n",
        stats.commit_p99_us()
    ));
```

`summary` 替换为：

```rust
pub fn summary(stats: &Stats, max_keys: usize, elapsed: Duration) -> String {
    format!(
        "eval: {} evaluated, {} skipped (> max_keys {}); top1 {}; chars {}; p50 {}µs p99 {}µs; keys {}; {:.1}s; commit p50 {}µs p99 {}µs",
        stats.evaluated,
        stats.skipped,
        max_keys,
        pct(stats.exact, stats.evaluated),
        pct(stats.matched, stats.ref_chars),
        stats.p50_us(),
        stats.p99_us(),
        stats.keys,
        elapsed.as_secs_f64(),
        stats.commit_p50_us(),
        stats.commit_p99_us()
    )
}
```

（上屏键字段放在末尾：分期 3.5 的脚本用 `sed 's/; keys.*//'` 截摘要，仍然成立。）

`config_line` 的格式串与参数：`placeholder_score {}, ` 之后插入 `user_unigram_floor {}, `，参数表在 `c.placeholder_score,` 之后加 `c.user_unigram_floor,`。

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-cli`
Expected: 全部通过。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 干净。

- [ ] **Step 5: 提交**

```bash
git status --short
git add crates/lingxi-cli/src/commands crates/lingxi-cli/tests/cli.rs
git commit -m "feat: 评测每句末 Space 单独计时，报告上屏键 p50 与 p99"
```

---

# 线 2：学习 crate（`crates/lingxi-learning`，工作树 `.claude/worktrees/phase-4-learning-l2/`）

线 2 从 Task 1 的提交分支（见「并行线与依赖」第 2 条）。本线只动 `crates/lingxi-learning/**` 与 Task 11 带来的 `Cargo.lock` 变化。线 2 的代码只经 `lingxi_engine::{Learner, Commit, CommittedSegment, SegmentSource, JoinedWord, LearnError, Dictionary, Entry, WordId, MAX_SYLLABLES, MAX_TEXT_BYTES, syllable, syllable_id}` 认识引擎；不要依赖线 1 在 Task 2 之后才有的东西（`Lexicon`、`FakeLearner` 等都不在本线）。

### Task 11: 学习 crate 骨架、常数与 `LearnerConfig`

spec §5.3、§7.5、§12、附录 B（位置为 learning 的行）：新 crate `lingxi-learning` 依赖 `lingxi-engine`；学习常数集中在 `lingxi-learning/src/constants.rs`，经 `LearnerConfig` 在 `FileLearner::open(dir, config)` 注入，v1 不接 `--tune`。依赖只加白名单里的 `foldhash`；`LearnError` 按 spec 定义在引擎，本 crate 不需要自己的错误类型，所以不加 `thiserror`（见文末「spec 待澄清」）。`USER_WORD_MAX_CHARS` 由引擎执行（Task 7），不进 `LearnerConfig`。另有三个实现常数（批量淘汰、驻留表压缩），附录 B 已列，不进 `LearnerConfig`。

**Files:**
- Create: `crates/lingxi-learning/Cargo.toml`
- Create: `crates/lingxi-learning/src/lib.rs`
- Create: `crates/lingxi-learning/src/constants.rs`
- Create: `crates/lingxi-learning/src/config.rs`
- Modify: `Cargo.lock`（`cargo` 自动加 `lingxi-learning` 包条目）
- Test: `crates/lingxi-learning/src/config.rs` 的 `mod tests`

**Interfaces:**
- Consumes: Task 1 提交里的 `lingxi-engine` 接口（学习 crate 经 `lingxi-engine.workspace = true` 依赖它；根 `Cargo.toml` 不需要改）。
- Produces:
  - 常数：`HEAT_HALF_LIFE: f32 = 200.0`、`USER_WORD_HIDE_HEAT: f32 = 0.05`、`WEIGHT_CAP: f32 = 4.174_387`（ln 65）、`EXPLICIT_SELECTION_WEIGHT: f32 = 2.0`、`PERSIST_EVERY_COMMITS: u32 = 10`、`MAX_COUNTS: usize = 50_000`、`MAX_USER_WORDS: usize = 20_000`、`MAX_TRANSITIONS: usize = 100_000`、`PERSONAL_K: f32 = 8.0`、`PERSONAL_MU_CAP: f32 = 0.5`、`PERSONAL_LAMBDA: f32 = 0.8`、`TRIGRAM_DISCOUNT: f32 = 0.75`；实现常数 `EVICT_BATCH_DIVISOR: usize = 100`、`COMPACT_SLACK_DIVISOR: usize = 4`、`COMPACT_MIN_SLACK: usize = 1024`
  - `#[derive(Clone, Copy, Debug, PartialEq)] pub struct LearnerConfig { pub heat_half_life: f32, pub user_word_hide_heat: f32, pub weight_cap: f32, pub explicit_selection_weight: f32, pub persist_every_commits: u32, pub max_counts: usize, pub max_user_words: usize, pub max_transitions: usize, pub personal_k: f32, pub personal_mu_cap: f32, pub personal_lambda: f32, pub trigram_discount: f32 }`，`impl Default`
  - crate feature `testkit`（Task 19 填模块）

- [ ] **Step 1: 写骨架与失败测试**

`crates/lingxi-learning/Cargo.toml`：

```toml
[package]
name = "lingxi-learning"
version.workspace = true
edition.workspace = true
rust-version.workspace = true
license.workspace = true
description = "学习层：用户词、热度、个人 n-gram 的内存表与 TSV 加载 / 落盘"

[lints]
workspace = true

[features]
# 把 testkit 模块（学习目录固定件）暴露给 lingxi-cli 的测试；不是学习层 API。
testkit = []

[dependencies]
foldhash.workspace = true
lingxi-engine.workspace = true

[dev-dependencies]
lingxi-learning = { path = ".", features = ["testkit"] }
proptest.workspace = true
tempfile.workspace = true
```

`crates/lingxi-learning/src/lib.rs`：

```rust
//! 学习层（spec §8，2026-09-24 修订（分期 4））：用户词、热度、个人 n-gram 的内存表，TSV 加载与
//! 原子落盘；`FileLearner` 实现引擎的 `Learner`。文件 I/O 只在 `FileLearner::open` 与 `persist`。
//! 不读时钟、不起线程：时间是逻辑 tick（每次正向上屏加一）。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod config;
pub mod constants;

pub use config::LearnerConfig;
```

`crates/lingxi-learning/src/config.rs` 先只写测试：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_follow_constants() {
        let c = LearnerConfig::default();
        assert_eq!(c.heat_half_life, 200.0);
        assert_eq!(c.user_word_hide_heat, 0.05);
        assert!((c.weight_cap - 65f32.ln()).abs() < 1e-5);
        assert_eq!(c.explicit_selection_weight, 2.0);
        assert_eq!(c.persist_every_commits, 10);
        assert_eq!((c.max_counts, c.max_user_words, c.max_transitions), (50_000, 20_000, 100_000));
        assert_eq!((c.personal_k, c.personal_mu_cap), (8.0, 0.5));
        assert_eq!((c.personal_lambda, c.trigram_discount), (0.8, 0.75));
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-learning`
Expected: 编译失败（`LearnerConfig`、`constants` 内容未定义）。

- [ ] **Step 3: 写实现**

`crates/lingxi-learning/src/constants.rs`：

```rust
//! 学习层可调常数的默认值（spec 附录 B 位置为 learning 的行）。运行时值在 `LearnerConfig`，由宿主在
//! `FileLearner::open(dir, config)` 注入；v1 不接 `--tune`。

/// 热度半衰期（次上屏）：`heat_now = heat · 2^(−(tick − last_tick) / H)`。未扫参（spec §13）。
pub const HEAT_HALF_LIFE: f32 = 200.0;
/// 用户词隐藏阈：当前热度低于它的用户词不进用户词典。
pub const USER_WORD_HIDE_HEAT: f32 = 0.05;
/// 个人权重上限 ln(1 + 64) = ln 65。
pub const WEIGHT_CAP: f32 = 4.174_387;
/// 显式点选的份数；整句顺带的词段记 1 份。
pub const EXPLICIT_SELECTION_WEIGHT: f32 = 2.0;
/// 自上次落盘起累计这么多次上屏后提示宿主落盘。
pub const PERSIST_EVERY_COMMITS: u32 = 10;
/// 容量上限：计数表条数、用户词条数、个人 n-gram 转移数（二元 + 三元）。
pub const MAX_COUNTS: usize = 50_000;
pub const MAX_USER_WORDS: usize = 20_000;
pub const MAX_TRANSITIONS: usize = 100_000;
/// 个人插值 `μ = min(c(v) / (c(v) + K), μ 上限)`。
pub const PERSONAL_K: f32 = 8.0;
pub const PERSONAL_MU_CAP: f32 = 0.5;
/// 个人二元 `P2(w|v) = λ·c(v,w)/c(v) + (1−λ)·c(w)/N`。
pub const PERSONAL_LAMBDA: f32 = 0.8;
/// 个人三元的绝对折扣（v1 只记录并落盘三元，不接入打分，spec §8.2、§13）。
pub const TRIGRAM_DISCOUNT: f32 = 0.75;

// 以下是实现常数（附录 B 已列），不进 LearnerConfig、不接 --tune。

/// 计数表与用户词表超限时一次淘汰到上限的 (1 − 1/该值)，把每次上屏的 O(n) 选择摊薄。
pub const EVICT_BATCH_DIVISOR: usize = 100;
/// 驻留表压缩：空闲条目（驻留条数 − 活跃文本数）> max(活跃文本数 / 该值, COMPACT_MIN_SLACK) 时，落盘成功后压缩。
pub const COMPACT_SLACK_DIVISOR: usize = 4;
pub const COMPACT_MIN_SLACK: usize = 1024;
```

`config.rs` 测试模块之前写入：

```rust
//! 学习常数的运行时值（spec §7.5、§8.3）：默认取 `constants.rs`，宿主在 `FileLearner::open` 时注入。
use crate::constants::{
    EXPLICIT_SELECTION_WEIGHT, HEAT_HALF_LIFE, MAX_COUNTS, MAX_TRANSITIONS, MAX_USER_WORDS,
    PERSIST_EVERY_COMMITS, PERSONAL_K, PERSONAL_LAMBDA, PERSONAL_MU_CAP, TRIGRAM_DISCOUNT,
    USER_WORD_HIDE_HEAT, WEIGHT_CAP,
};

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LearnerConfig {
    pub heat_half_life: f32,
    pub user_word_hide_heat: f32,
    pub weight_cap: f32,
    pub explicit_selection_weight: f32,
    pub persist_every_commits: u32,
    pub max_counts: usize,
    pub max_user_words: usize,
    pub max_transitions: usize,
    pub personal_k: f32,
    pub personal_mu_cap: f32,
    pub personal_lambda: f32,
    pub trigram_discount: f32,
}

impl Default for LearnerConfig {
    fn default() -> Self {
        LearnerConfig {
            heat_half_life: HEAT_HALF_LIFE,
            user_word_hide_heat: USER_WORD_HIDE_HEAT,
            weight_cap: WEIGHT_CAP,
            explicit_selection_weight: EXPLICIT_SELECTION_WEIGHT,
            persist_every_commits: PERSIST_EVERY_COMMITS,
            max_counts: MAX_COUNTS,
            max_user_words: MAX_USER_WORDS,
            max_transitions: MAX_TRANSITIONS,
            personal_k: PERSONAL_K,
            personal_mu_cap: PERSONAL_MU_CAP,
            personal_lambda: PERSONAL_LAMBDA,
            trigram_discount: TRIGRAM_DISCOUNT,
        }
    }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-learning`
Expected: 1 passed。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check && cargo tree -p lingxi-learning --depth 1`
Expected: 干净；依赖只有 `foldhash` 与 `lingxi-engine`（dev 另有 proptest、tempfile）。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-learning/Cargo.toml crates/lingxi-learning/src/lib.rs crates/lingxi-learning/src/constants.rs crates/lingxi-learning/src/config.rs Cargo.lock
git commit -m "feat: 新建 lingxi-learning：学习常数与 LearnerConfig"
```

---

### Task 12: 字符串驻留

spec §8.2：文本 → u32 id，一张 foldhash 表；学习数据一律以文本为键，内存表存 id。每个文本只分配一次：`HashMap<Rc<str>, u32>` 与 `Vec<Rc<str>>` 共享同一个 `Rc<str>`（`Rc` 让 `FileLearner` 不是 `Send`；`Learner` 是否要求 `Send` 交 lingxi-ffi spec 裁决，spec §13）。另提供 `compacted`：按活跃 id 重建驻留表并给出旧 → 新映射（Task 18 的压缩用，Review Focus 5）。id 用尽（超过 `u32`）时 `intern` 返回 `None`，调用方丢弃该文本，不 panic。

**Files:**
- Create: `crates/lingxi-learning/src/intern.rs`
- Modify: `crates/lingxi-learning/src/lib.rs`（加 `pub mod intern;`）

**Interfaces:**
- Consumes: 无。
- Produces: `#[derive(Debug, Default)] pub struct Interner`，方法 `intern(&mut self, text: &str) -> Option<u32>`、`get(&self, text: &str) -> Option<u32>`、`text(&self, id: u32) -> Option<&str>`、`len(&self) -> usize`、`is_empty(&self) -> bool`、`compacted(&self, live: &[u32]) -> (Interner, foldhash::HashMap<u32, u32>)`

- [ ] **Step 1: 写失败测试**

`crates/lingxi-learning/src/intern.rs`（先只写测试；`lib.rs` 加 `pub mod intern;`）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn intern_is_idempotent_and_dense() {
        let mut interner = Interner::default();
        assert!(interner.is_empty());
        assert_eq!(interner.intern("我"), Some(0));
        assert_eq!(interner.intern("爱"), Some(1));
        assert_eq!(interner.intern("我"), Some(0));
        assert_eq!(interner.len(), 2);
        assert_eq!(interner.text(1), Some("爱"));
        assert_eq!(interner.text(2), None);
    }

    #[test]
    fn get_never_allocates() {
        let mut interner = Interner::default();
        interner.intern("我");
        assert_eq!(interner.get("我"), Some(0));
        assert_eq!(interner.get("你"), None);
        assert_eq!(interner.len(), 1);
    }

    #[test]
    fn compacted_keeps_only_live_texts_in_old_id_order() {
        let mut interner = Interner::default();
        for text in ["甲", "乙", "丙", "丁"] {
            interner.intern(text);
        }
        let (fresh, map) = interner.compacted(&[3, 1, 3, 9]);
        assert_eq!(fresh.len(), 2);
        assert_eq!(fresh.text(0), Some("乙"));
        assert_eq!(fresh.text(1), Some("丁"));
        assert_eq!((map.get(&1), map.get(&3), map.get(&0)), (Some(&0), Some(&1), None));
        assert!(!map.contains_key(&9));
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-learning intern::`
Expected: 编译失败（`Interner` 未定义）。

- [ ] **Step 3: 写实现**

```rust
//! 字符串驻留（spec §8.2）：文本 → u32 id，一张 foldhash 表。学习数据一律以文本为键，内存表存 id。
//! 每个文本只分配一次：查找表与按 id 取文本的数组共享同一个 `Rc<str>`。驻留只增不减；被淘汰的
//! 文本由 `compacted` 在落盘后回收（`tables` 负责调用）。
use std::rc::Rc;

use foldhash::HashMap;

#[derive(Debug, Default)]
pub struct Interner {
    ids: HashMap<Rc<str>, u32>,
    texts: Vec<Rc<str>>,
}

impl Interner {
    /// 已有返回原 id，否则分配下一个；id 用尽（超过 u32）时返回 None，调用方丢弃该文本。
    pub fn intern(&mut self, text: &str) -> Option<u32> {
        if let Some(&id) = self.ids.get(text) {
            return Some(id);
        }
        let id = u32::try_from(self.texts.len()).ok()?;
        let shared: Rc<str> = Rc::from(text);
        self.texts.push(Rc::clone(&shared));
        self.ids.insert(shared, id);
        Some(id)
    }

    /// 只查不建（打分路径用，不让查询撑大驻留表）。
    pub fn get(&self, text: &str) -> Option<u32> {
        self.ids.get(text).copied()
    }

    pub fn text(&self, id: u32) -> Option<&str> {
        self.texts.get(id as usize).map(|text| &**text)
    }

    pub fn len(&self) -> usize {
        self.texts.len()
    }

    pub fn is_empty(&self) -> bool {
        self.texts.is_empty()
    }

    /// 只保留 `live` 里的 id（去重、按旧 id 升序重新编号）；返回新表与 旧 id → 新 id 映射。
    /// 不存在的旧 id 被忽略。
    pub fn compacted(&self, live: &[u32]) -> (Interner, HashMap<u32, u32>) {
        let mut sorted = live.to_vec();
        sorted.sort_unstable();
        sorted.dedup();
        let mut fresh = Interner::default();
        let mut map = HashMap::default();
        for old in sorted {
            let Some(text) = self.text(old) else {
                continue;
            };
            if let Some(new) = fresh.intern(text) {
                map.insert(old, new);
            }
        }
        (fresh, map)
    }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-learning intern::`
Expected: 3 passed。`cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check` 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-learning/src/intern.rs crates/lingxi-learning/src/lib.rs
git commit -m "feat: 学习层字符串驻留表与按活跃 id 压缩"
```

---

### Task 13: 计数表（热度、半衰、个人权重、淘汰）

spec §8.2（裁决 R7）：按文本记 `(heat: f32, last_tick: u32)`，base 词与用户词都记。读：`heat_now = heat · 2^(−(tick − last_tick) / H)`；写：先折算到当前 tick 再累加份数，`last_tick = tick`。上限 5 万，超限淘汰热度最低者（一次淘汰到上限的 99%，同热度按 id 升序；用 `select_nth_unstable_by` 做 O(n) 选择）。tick 早于 last_tick 时按年龄 0 算；`H` 非正或非有限时不衰减（宿主注入了坏配置也不出 NaN）。个人权重 `min(ln(1 + heat_now), WEIGHT_CAP)` 在 Task 18 的 `Tables::weight` 算。

**Files:**
- Create: `crates/lingxi-learning/src/counts.rs`
- Modify: `crates/lingxi-learning/src/lib.rs`（加 `pub mod counts;`）

**Interfaces:**
- Consumes: Task 11 的 `EVICT_BATCH_DIVISOR`。
- Produces:
  - `#[derive(Clone, Copy, Debug, PartialEq)] pub struct Heat { pub heat: f32, pub last_tick: u32 }`
  - `pub fn decay(heat: f32, last_tick: u32, tick: u32, half_life: f32) -> f32`
  - `pub fn lowest_first<K: Ord>(ranked: &mut [(f32, K)], n: usize)`（把 (热度, 键) 最低的 n 条移到前 n 位）
  - `#[derive(Debug, Default)] pub struct Counts`，方法 `len`、`is_empty`、`get(id) -> Option<Heat>`、`heat_now(id, tick, half_life) -> f32`、`add(id, amount: f32, tick, half_life)`、`insert(id, Heat)`、`iter() -> impl Iterator<Item = (u32, Heat)>`、`evict_over(cap, tick, half_life) -> Vec<u32>`、`remap(&HashMap<u32, u32>)`

- [ ] **Step 1: 写失败测试**

`crates/lingxi-learning/src/counts.rs`（先只写测试；`lib.rs` 加 `pub mod counts;`）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn heat_halves_every_half_life_and_never_grows() {
        assert!((decay(4.0, 0, 200, 200.0) - 2.0).abs() < 1e-6);
        assert!((decay(4.0, 0, 400, 200.0) - 1.0).abs() < 1e-6);
        // tick 早于 last_tick：按年龄 0
        assert_eq!(decay(4.0, 100, 50, 200.0), 4.0);
        // 坏半衰期：不衰减、不出 NaN
        for bad in [0.0, -1.0, f32::NAN, f32::INFINITY] {
            assert_eq!(decay(1.0, 0, 1000, bad), 1.0);
        }
    }

    #[test]
    fn add_folds_the_decay_before_accumulating() {
        let mut counts = Counts::default();
        counts.add(7, 2.0, 0, 200.0);
        counts.add(7, 2.0, 200, 200.0);
        let heat = counts.get(7).unwrap();
        assert!((heat.heat - 3.0).abs() < 1e-6);
        assert_eq!(heat.last_tick, 200);
        assert!((counts.heat_now(7, 400, 200.0) - 1.5).abs() < 1e-6);
        assert_eq!(counts.heat_now(8, 400, 200.0), 0.0);
    }

    #[test]
    fn evicts_the_coldest_down_to_the_cap() {
        let mut counts = Counts::default();
        for (id, heat) in [(0, 5.0), (1, 1.0), (2, 4.0), (3, 2.0), (4, 3.0)] {
            counts.insert(id, Heat { heat, last_tick: 10 });
        }
        let mut evicted = counts.evict_over(3, 10, 200.0);
        evicted.sort_unstable();
        assert_eq!(evicted, [1, 3]);
        assert_eq!(counts.len(), 3);
        assert!(counts.evict_over(3, 10, 200.0).is_empty());
    }

    #[test]
    fn eviction_uses_decayed_heat_and_breaks_ties_by_id() {
        let mut counts = Counts::default();
        // tick 1000、H 100：id 5 与 2 折算后都是 2^−10，id 9 是 8·2^−10，id 1 是 1.0
        counts.insert(5, Heat { heat: 1.0, last_tick: 0 });
        counts.insert(2, Heat { heat: 1.0, last_tick: 0 });
        counts.insert(9, Heat { heat: 8.0, last_tick: 0 });
        counts.insert(1, Heat { heat: 1.0, last_tick: 1000 });
        let evicted = counts.evict_over(3, 1000, 100.0);
        // 超出 1 条：最冷的 2 与 5 并列，按 id 升序先淘汰 2
        assert_eq!(evicted, [2]);
        assert!(counts.get(5).is_some() && counts.get(9).is_some() && counts.get(1).is_some());
    }

    #[test]
    fn remap_renames_keys_and_drops_unmapped() {
        let mut counts = Counts::default();
        counts.insert(1, Heat { heat: 1.0, last_tick: 0 });
        counts.insert(2, Heat { heat: 2.0, last_tick: 0 });
        let map: HashMap<u32, u32> = [(2, 0)].into_iter().collect();
        counts.remap(&map);
        assert_eq!(counts.len(), 1);
        assert_eq!(counts.get(0).map(|h| h.heat), Some(2.0));
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-learning counts::`
Expected: 编译失败（`Counts`、`decay`、`Heat` 未定义）。

- [ ] **Step 3: 写实现**

```rust
//! 计数表（spec §8.2，裁决 R7）：按文本（驻留 id）记 (heat, last_tick)，base 词与用户词都记，热度
//! 只存一份。读时按半衰期折算到当前 tick；写时先折算再累加份数。超限淘汰热度最低者。
use foldhash::HashMap;

use crate::constants::EVICT_BATCH_DIVISOR;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Heat {
    pub heat: f32,
    pub last_tick: u32,
}

/// `heat · 2^(−(tick − last_tick) / H)`；tick 早于 last_tick 按年龄 0 算，H 非正或非有限时不衰减。
pub fn decay(heat: f32, last_tick: u32, tick: u32, half_life: f32) -> f32 {
    if half_life.is_nan() || half_life.is_infinite() || half_life <= 0.0 {
        return heat;
    }
    let age = tick.saturating_sub(last_tick) as f32;
    heat * (-age / half_life).exp2()
}

/// 把 `ranked` 里 (热度, 键) 最低的 `n` 条移到前 `n` 位（前 n 位内部顺序不定）。全序：热度升序、键升序。
pub fn lowest_first<K: Ord>(ranked: &mut [(f32, K)], n: usize) {
    if n == 0 || n >= ranked.len() {
        return;
    }
    ranked.select_nth_unstable_by(n - 1, |a, b| a.0.total_cmp(&b.0).then(a.1.cmp(&b.1)));
}

#[derive(Debug, Default)]
pub struct Counts {
    map: HashMap<u32, Heat>,
}

impl Counts {
    pub fn len(&self) -> usize {
        self.map.len()
    }

    pub fn is_empty(&self) -> bool {
        self.map.is_empty()
    }

    pub fn get(&self, id: u32) -> Option<Heat> {
        self.map.get(&id).copied()
    }

    /// 当前热度；没记过为 0。
    pub fn heat_now(&self, id: u32, tick: u32, half_life: f32) -> f32 {
        self.map
            .get(&id)
            .map_or(0.0, |h| decay(h.heat, h.last_tick, tick, half_life))
    }

    /// 先把热度折算到 `tick`，再累加 `amount` 份，`last_tick = tick`。
    pub fn add(&mut self, id: u32, amount: f32, tick: u32, half_life: f32) {
        let now = self.heat_now(id, tick, half_life);
        self.map.insert(
            id,
            Heat {
                heat: now + amount,
                last_tick: tick,
            },
        );
    }

    /// 加载路径：原样放入（同 id 后写的覆盖先写的）。
    pub fn insert(&mut self, id: u32, heat: Heat) {
        self.map.insert(id, heat);
    }

    pub fn iter(&self) -> impl Iterator<Item = (u32, Heat)> + '_ {
        self.map.iter().map(|(&id, &heat)| (id, heat))
    }

    /// 超过 `cap` 时淘汰当前热度最低者，一次淘汰到 `cap − cap / EVICT_BATCH_DIVISOR`；返回被淘汰的 id。
    pub fn evict_over(&mut self, cap: usize, tick: u32, half_life: f32) -> Vec<u32> {
        if self.map.len() <= cap {
            return Vec::new();
        }
        let target = cap - cap / EVICT_BATCH_DIVISOR;
        let excess = self.map.len() - target;
        let mut ranked: Vec<(f32, u32)> = self
            .map
            .iter()
            .map(|(&id, h)| (decay(h.heat, h.last_tick, tick, half_life), id))
            .collect();
        lowest_first(&mut ranked, excess);
        let evicted: Vec<u32> = ranked.into_iter().take(excess).map(|(_, id)| id).collect();
        for id in &evicted {
            self.map.remove(id);
        }
        evicted
    }

    /// 驻留表压缩后的 id 重映射；映射里没有的条目丢弃。
    pub fn remap(&mut self, map: &HashMap<u32, u32>) {
        let old = std::mem::take(&mut self.map);
        self.map = old
            .into_iter()
            .filter_map(|(id, heat)| Some((*map.get(&id)?, heat)))
            .collect();
    }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-learning counts::`
Expected: 5 passed。clippy / fmt 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-learning/src/counts.rs crates/lingxi-learning/src/lib.rs
git commit -m "feat: 学习层计数表：热度半衰折算、累加与超限淘汰"
```

---

### Task 14: 用户词表与用户词典

spec §8.2（裁决 R5）：每条存 `(音节键, 文本, 建词 tick)`，键是规范音节，不推读音、不存按键；热度不另存，隐藏与淘汰读计数表。上限 2 万，超限淘汰热度最低者。`heat_now < USER_WORD_HIDE_HEAT` 的用户词不进用户词典。用户词典只在建词、淘汰与 `persist` 时检查隐藏阈，集合变化时用 `Dictionary::from_entries` 重建 `Owned` 视图、epoch 加一；`persist` 只标记待重建（`mark_if_changed`），执行由 `rebuild_if_changed` 做。空集合时词典为 `None`。建词前逐条校验（`valid_word`：1–8 个合法音节、非空且 ≤ 255 字节的文本），不合法的条目不进词典——否则 `from_entries` 整批失败，全部用户词一起消失（Review Focus 1；引擎按 spec 总是填 `joined`，过滤只在这里）。为省内存不另存「当前词典对应的可见集合」：判断集合是否变化时，直接从当前用户词典的条目反查驻留 id（`book_keys`）与新的可建集合比较。本模块不知道 tick 与热度公式，热度由调用方以闭包给出。

**Files:**
- Create: `crates/lingxi-learning/src/words.rs`
- Modify: `crates/lingxi-learning/src/lib.rs`（加 `pub mod words;`）

**Interfaces:**
- Consumes: Task 12 的 `Interner`；Task 13 的 `lowest_first`；Task 11 的 `EVICT_BATCH_DIVISOR`；引擎再导出的 `Dictionary`、`Entry`、`MAX_SYLLABLES`、`MAX_TEXT_BYTES`、`syllable`。
- Produces:
  - `#[derive(Clone, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)] pub struct WordKey { pub text: u32, pub syllables: Vec<u16> }`
  - `pub fn valid_word(syllables: &[u16], text: &str) -> bool`
  - `#[derive(Default)] pub struct UserWords`，方法 `len`、`is_empty`、`insert(key, tick) -> bool`（新建为真）、`iter() -> impl Iterator<Item = (&WordKey, u32)>`、`dict() -> Option<&Dictionary>`、`epoch() -> u32`、`is_pending() -> bool`、`visible_set(heat: impl Fn(u32) -> f32, hide: f32) -> Vec<WordKey>`（已排序）、`book_keys(&Interner) -> Vec<WordKey>`（当前词典条目，已排序）、`mark_if_changed(Vec<WordKey>, &Interner)`、`rebuild_if_changed(Vec<WordKey>, &Interner) -> bool`、`evict_over(cap, heat: impl Fn(u32) -> f32) -> usize`、`text_ids() -> impl Iterator<Item = u32>`（词表引用的文本 id）、`remap(&HashMap<u32, u32>)`

- [ ] **Step 1: 写失败测试**

`crates/lingxi-learning/src/words.rs`（先只写测试；`lib.rs` 加 `pub mod words;`）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_engine::syllable_id;

    fn syl(names: &str) -> Vec<u16> {
        names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
    }

    fn texts(dict: &Dictionary) -> Vec<&str> {
        dict.entries().map(|e| e.text).collect()
    }

    /// 驻留表 + 一个词表；返回每个文本的 id。
    fn setup(rows: &[(&str, &str)]) -> (Interner, UserWords, Vec<u32>) {
        let mut interner = Interner::default();
        let mut words = UserWords::default();
        let mut ids = Vec::new();
        for (text, names) in rows {
            let id = interner.intern(text).unwrap();
            words.insert(
                WordKey {
                    text: id,
                    syllables: syl(names),
                },
                1,
            );
            ids.push(id);
        }
        (interner, words, ids)
    }

    #[test]
    fn visible_words_build_the_book_and_bump_the_epoch() {
        let (interner, mut words, ids) = setup(&[("豪的", "hao de")]);
        assert!(words.dict().is_none());
        let visible = words.visible_set(|_| 2.0, 0.05);
        assert!(words.rebuild_if_changed(visible, &interner));
        assert_eq!(words.epoch(), 1);
        assert_eq!(texts(words.dict().unwrap()), ["豪的"]);
        assert_eq!(
            words.book_keys(&interner),
            [WordKey {
                text: ids[0],
                syllables: syl("hao de")
            }]
        );
        // 同一可见集合不重建
        let visible = words.visible_set(|_| 2.0, 0.05);
        assert!(!words.rebuild_if_changed(visible, &interner));
        assert_eq!(words.epoch(), 1);
    }

    #[test]
    fn cold_words_are_hidden_and_an_empty_book_is_none() {
        let (interner, mut words, _) = setup(&[("豪的", "hao de")]);
        words.rebuild_if_changed(words.visible_set(|_| 2.0, 0.05), &interner);
        let visible = words.visible_set(|_| 0.01, 0.05);
        assert!(visible.is_empty());
        assert!(words.rebuild_if_changed(visible, &interner));
        assert!(words.dict().is_none());
        assert!(words.book_keys(&interner).is_empty());
        assert_eq!(words.epoch(), 2);
        assert_eq!(words.len(), 1, "hidden, not deleted");
    }

    #[test]
    fn marking_only_flags_pending_and_rebuilding_clears_it() {
        let (interner, mut words, _) = setup(&[("豪的", "hao de")]);
        let visible = words.visible_set(|_| 2.0, 0.05);
        words.mark_if_changed(visible.clone(), &interner);
        assert!(words.is_pending() && words.dict().is_none());
        words.rebuild_if_changed(visible.clone(), &interner);
        assert!(!words.is_pending());
        words.mark_if_changed(visible, &interner);
        assert!(!words.is_pending(), "unchanged set does not flag");
    }

    #[test]
    fn invalid_entries_are_filtered_before_building_the_book() {
        let mut interner = Interner::default();
        let mut words = UserWords::default();
        let good = interner.intern("豪的").unwrap();
        let long = interner.intern("好好好好好好好好好").unwrap();
        let empty = interner.intern("空").unwrap();
        let bogus = interner.intern("怪").unwrap();
        words.insert(WordKey { text: good, syllables: syl("hao de") }, 1);
        words.insert(WordKey { text: long, syllables: vec![syl("hao")[0]; 9] }, 1);
        words.insert(WordKey { text: empty, syllables: Vec::new() }, 1);
        words.insert(WordKey { text: bogus, syllables: vec![9999] }, 1);
        let visible = words.visible_set(|_| 1.0, 0.05);
        assert_eq!(visible.len(), 4);
        assert!(words.rebuild_if_changed(visible.clone(), &interner));
        // 一条不合法就会让 from_entries 整批失败；过滤后合法的照常可查
        assert_eq!(texts(words.dict().unwrap()), ["豪的"]);
        // 不合法条目不算「集合变化」：同一可见集合再来一次不重建、不涨 epoch
        assert!(!words.rebuild_if_changed(visible, &interner));
        assert_eq!(words.epoch(), 1);
        assert!(!valid_word(&[], "空") && !valid_word(&syl("hao"), ""));
        assert!(valid_word(&syl("hao de"), "豪的"));
    }

    #[test]
    fn insert_reports_new_words_only() {
        let (_, mut words, ids) = setup(&[("豪的", "hao de")]);
        let key = WordKey { text: ids[0], syllables: syl("hao de") };
        assert!(!words.insert(key.clone(), 9));
        assert_eq!(words.iter().map(|(_, tick)| tick).collect::<Vec<_>>(), [1]);
        // 同字不同音是另一个词
        assert!(words.insert(WordKey { text: ids[0], syllables: syl("hao di") }, 9));
    }

    #[test]
    fn evicts_the_coldest_words_over_capacity() {
        let (_, mut words, ids) = setup(&[("甲乙", "jia yi"), ("丙丁", "bing ding"), ("戊己", "wu ji")]);
        let heat = |id: u32| if id == ids[1] { 0.1 } else { 1.0 };
        assert_eq!(words.evict_over(2, heat), 1);
        assert_eq!(words.len(), 2);
        assert!(words.iter().all(|(key, _)| key.text != ids[1]));
        assert_eq!(words.evict_over(2, heat), 0);
    }

    #[test]
    fn remap_keeps_the_book_and_epoch_and_renames_keys() {
        let (interner, mut words, ids) = setup(&[("豪的", "hao de"), ("好哒", "hao da")]);
        words.rebuild_if_changed(words.visible_set(|_| 1.0, 0.05), &interner);
        let (fresh, map) = interner.compacted(&ids);
        words.remap(&map);
        assert_eq!(words.epoch(), 1);
        assert_eq!(texts(words.dict().unwrap()).len(), 2);
        let mut after: Vec<u32> = words.text_ids().collect();
        after.sort_unstable();
        let mut expected: Vec<u32> = ids.iter().map(|id| map[id]).collect();
        expected.sort_unstable();
        assert_eq!(after, expected);
        // 换了驻留表之后，同一可见集合仍判定为「未变化」
        let visible = words.visible_set(|_| 1.0, 0.05);
        assert!(!words.rebuild_if_changed(visible, &fresh));
        assert_eq!(words.epoch(), 1);
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-learning words::`
Expected: 编译失败（`UserWords`、`WordKey`、`valid_word` 未定义）。

- [ ] **Step 3: 写实现**

```rust
//! 用户词表（spec §8.2，裁决 R5）：每条存 (规范音节键, 文本, 建词 tick)；热度读计数表，不另存。
//! 可建集合（热度 ≥ 隐藏阈且条目合法）变化时用 `Dictionary::from_entries` 重建 Owned 用户词典，epoch
//! 加一；`persist` 只标记待重建，重建由调用方在合成为空时执行（spec §8.1「id 稳定性」）。当前词典对应
//! 的集合不另存，比较时从词典条目反查（`book_keys`），省一份与词表等大的内存。
use foldhash::HashMap;
use lingxi_engine::{Dictionary, Entry, MAX_SYLLABLES, MAX_TEXT_BYTES, syllable};

use crate::constants::EVICT_BATCH_DIVISOR;
use crate::counts::lowest_first;
use crate::intern::Interner;

/// 用户词的键：文本（驻留 id）与规范音节。同字不同音是两个词。
#[derive(Clone, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct WordKey {
    pub text: u32,
    pub syllables: Vec<u16>,
}

/// 能进用户词典的条目：1–`MAX_SYLLABLES` 个合法音节、非空且 ≤ `MAX_TEXT_BYTES` 字节的文本。
pub fn valid_word(syllables: &[u16], text: &str) -> bool {
    !syllables.is_empty()
        && syllables.len() <= MAX_SYLLABLES
        && syllables.iter().all(|&s| syllable(s).is_some())
        && !text.is_empty()
        && text.len() <= MAX_TEXT_BYTES
}

#[derive(Default)]
pub struct UserWords {
    /// 键 → 建词 tick。
    words: HashMap<WordKey, u32>,
    dict: Option<Dictionary>,
    epoch: u32,
    pending: bool,
}

impl UserWords {
    pub fn len(&self) -> usize {
        self.words.len()
    }

    pub fn is_empty(&self) -> bool {
        self.words.is_empty()
    }

    /// 新建返回真；已有（同文本同音节）不改建词 tick，返回假。
    pub fn insert(&mut self, key: WordKey, tick: u32) -> bool {
        if self.words.contains_key(&key) {
            return false;
        }
        self.words.insert(key, tick);
        true
    }

    pub fn iter(&self) -> impl Iterator<Item = (&WordKey, u32)> + '_ {
        self.words.iter().map(|(key, &tick)| (key, tick))
    }

    pub fn dict(&self) -> Option<&Dictionary> {
        self.dict.as_ref()
    }

    pub fn epoch(&self) -> u32 {
        self.epoch
    }

    pub fn is_pending(&self) -> bool {
        self.pending
    }

    /// 可见集合：当前热度 ≥ `hide` 的词，按 (文本 id, 音节) 排序。
    pub fn visible_set(&self, heat: impl Fn(u32) -> f32, hide: f32) -> Vec<WordKey> {
        let mut visible: Vec<WordKey> = self
            .words
            .keys()
            .filter(|key| heat(key.text) >= hide)
            .cloned()
            .collect();
        visible.sort();
        visible
    }

    /// 当前用户词典的条目，反查成 (驻留 id, 音节) 并排序；文本已不在驻留表的条目略去。
    pub fn book_keys(&self, interner: &Interner) -> Vec<WordKey> {
        let Some(dict) = &self.dict else {
            return Vec::new();
        };
        let mut keys: Vec<WordKey> = dict
            .entries()
            .filter_map(|entry| {
                Some(WordKey {
                    text: interner.get(entry.text)?,
                    syllables: dict.key_of(entry.id)?,
                })
            })
            .collect();
        keys.sort();
        keys
    }

    /// `persist` 用：可建集合与当前词典不同就标记待重建，不动词典（合成中用户词 id 保持有效）。
    pub fn mark_if_changed(&mut self, visible: Vec<WordKey>, interner: &Interner) {
        if buildable(visible, interner) != self.book_keys(interner) {
            self.pending = true;
        }
    }

    /// 可建集合变化时重建用户词典并 epoch 加一；返回是否重建。总是清掉待重建标记。
    pub fn rebuild_if_changed(&mut self, visible: Vec<WordKey>, interner: &Interner) -> bool {
        self.pending = false;
        let buildable = buildable(visible, interner);
        if buildable == self.book_keys(interner) {
            return false;
        }
        self.dict = build(&buildable, interner);
        self.epoch = self.epoch.wrapping_add(1);
        true
    }

    /// 超过 `cap` 时淘汰热度最低者（一次淘汰到上限的 99%，同热度按键升序）；返回淘汰条数。
    /// 已在用户词典里的被淘汰词要等下一次重建才消失。
    pub fn evict_over(&mut self, cap: usize, heat: impl Fn(u32) -> f32) -> usize {
        if self.words.len() <= cap {
            return 0;
        }
        let target = cap - cap / EVICT_BATCH_DIVISOR;
        let excess = self.words.len() - target;
        let mut ranked: Vec<(f32, WordKey)> = self
            .words
            .keys()
            .map(|key| (heat(key.text), key.clone()))
            .collect();
        lowest_first(&mut ranked, excess);
        for (_, key) in ranked.into_iter().take(excess) {
            self.words.remove(&key);
        }
        excess
    }

    /// 词表引用的全部文本 id（驻留表压缩用；当前词典里的文本另由 `book_keys` 给出）。
    pub fn text_ids(&self) -> impl Iterator<Item = u32> + '_ {
        self.words.keys().map(|key| key.text)
    }

    /// 驻留表压缩后的 id 重映射；用户词典对象与 epoch 不动（它的词 id 与驻留 id 无关）。
    pub fn remap(&mut self, map: &HashMap<u32, u32>) {
        let words = std::mem::take(&mut self.words);
        self.words = words
            .into_iter()
            .filter_map(|(key, tick)| {
                let text = *map.get(&key.text)?;
                Some((WordKey { text, ..key }, tick))
            })
            .collect();
    }
}

/// 可见集合里能真正进词典的条目（保持排序）：不合法的条目不算，免得每次比较都被判为「变化」。
fn buildable(visible: Vec<WordKey>, interner: &Interner) -> Vec<WordKey> {
    visible
        .into_iter()
        .filter(|key| {
            interner
                .text(key.text)
                .is_some_and(|text| valid_word(&key.syllables, text))
        })
        .collect()
}

/// 可建集合 → Owned 用户词典；空则 None。
fn build(buildable: &[WordKey], interner: &Interner) -> Option<Dictionary> {
    let entries: Vec<Entry> = buildable
        .iter()
        .filter_map(|key| {
            Some(Entry {
                syllables: key.syllables.clone(),
                text: interner.text(key.text)?.to_string(),
                weight: 1,
            })
        })
        .collect();
    if entries.is_empty() {
        return None;
    }
    Dictionary::from_entries(entries).ok()
}
```

（`book_keys` 与 `buildable` 的排序一致：两者都按 `WordKey` 的 `Ord`（文本 id、音节）排；词典里同键同文本只有一条，与词表的键一一对应。比较只发生在建词、淘汰、`persist` 与推迟重建时，不在按键路径上。）

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-learning words::`
Expected: 7 passed。clippy / fmt 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-learning/src/words.rs crates/lingxi-learning/src/lib.rs
git commit -m "feat: 学习层用户词表：可建集合、推迟重建、过滤非法条目、超限淘汰"
```

---

### Task 15: 个人 n-gram

spec §8.2：二元与三元计数（u32，不带 tick），上限 10 万转移（二元 + 三元条数），超限整体减半、归零项删除（循环到不超限）。一元不另存：`c(v) = Σ_w c(v,w)`（context_totals）、`c(w) = Σ_v c(v,w)`、`N = Σ c(v,w)`，都由二元表推出并增量维护，减半后重算。`personal_log_prob` 只用二元：前词从未见过返回 `None`；`P2(w|v) = λ·c(v,w)/c(v) + (1−λ)·c(w)/N`；`μ = min(c(v) / (c(v) + K), μ 上限)`；返回 `(ln P2, μ)`，`P2 = 0`（词从未作为后词出现）时是 `−∞`，由引擎的 `mix` 处理（Task 5）。三元只记录与落盘。

**Files:**
- Create: `crates/lingxi-learning/src/ngram.rs`
- Modify: `crates/lingxi-learning/src/lib.rs`（加 `pub mod ngram;`）

**Interfaces:**
- Consumes: Task 11 的 `LearnerConfig`。
- Produces: `#[derive(Debug, Default)] pub struct Ngram`，方法 `len() -> usize`（转移条数）、`is_empty`、`add_bigram(v, w, count)`、`add_trigram(u, v, w, count)`、`bigram(v, w) -> u32`、`trigram(u, v, w) -> u32`、`bigrams() -> impl Iterator<Item = ((u32, u32), u32)>`、`trigrams() -> impl Iterator<Item = ((u32, u32, u32), u32)>`、`halve_over(cap) -> usize`（删除条数）、`personal_log_prob(v: u32, w: Option<u32>, config: &LearnerConfig) -> Option<(f32, f32)>`、`ids() -> impl Iterator<Item = u32>`、`remap(&HashMap<u32, u32>)`

- [ ] **Step 1: 写失败测试**

`crates/lingxi-learning/src/ngram.rs`（先只写测试；`lib.rs` 加 `pub mod ngram;`）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    fn config() -> LearnerConfig {
        LearnerConfig::default()
    }

    #[test]
    fn bigram_probability_interpolates_with_the_personal_unigram() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 3);
        n.add_bigram(0, 2, 1);
        n.add_bigram(3, 1, 4);
        // c(0) = 4，c(0,1) = 3，c(1) = 7，N = 8
        let (logp, mu) = n.personal_log_prob(0, Some(1), &config()).unwrap();
        let p = 0.8 * 3.0 / 4.0 + 0.2 * 7.0 / 8.0;
        assert!((logp - (p as f32).ln()).abs() < 1e-6);
        assert!((mu - 4.0 / 12.0).abs() < 1e-6);
    }

    #[test]
    fn unseen_context_is_none_and_unseen_word_has_zero_probability() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 1);
        assert_eq!(n.personal_log_prob(5, Some(1), &config()), None);
        let (logp, _) = n.personal_log_prob(0, None, &config()).unwrap();
        assert_eq!(logp, f32::NEG_INFINITY);
        // 0 作后词从未出现：c(0,0) = 0、c(0) 作后词 = 0
        let (logp, _) = n.personal_log_prob(0, Some(0), &config()).unwrap();
        assert_eq!(logp, f32::NEG_INFINITY);
    }

    #[test]
    fn mu_is_capped() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 100);
        let (_, mu) = n.personal_log_prob(0, Some(1), &config()).unwrap();
        assert_eq!(mu, 0.5);
    }

    #[test]
    fn trigrams_count_as_transitions_but_do_not_score() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 1);
        n.add_trigram(2, 0, 1, 5);
        assert_eq!(n.len(), 2);
        assert_eq!(n.trigram(2, 0, 1), 5);
        let (logp, _) = n.personal_log_prob(0, Some(1), &config()).unwrap();
        assert!((logp - 0.0).abs() < 1e-6, "only the bigram counts: P2 = 1");
    }

    #[test]
    fn halving_drops_zeros_recounts_and_loops_until_under_the_cap() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 1);
        n.add_bigram(0, 2, 3);
        n.add_trigram(0, 1, 2, 4);
        assert_eq!(n.halve_over(3), 0);
        // 一次减半：1→0 删除、3→1、4→2，剩 2 条
        assert_eq!(n.halve_over(2), 1);
        assert_eq!((n.bigram(0, 1), n.bigram(0, 2), n.trigram(0, 1, 2)), (0, 1, 2));
        let (logp, _) = n.personal_log_prob(0, Some(2), &config()).unwrap();
        assert!((logp - 0.0).abs() < 1e-6, "totals were recounted: c(0) = 1, N = 1");
        // cap 0：一直减半到清空
        assert_eq!(n.halve_over(0), 2);
        assert!(n.is_empty());
        assert_eq!(n.personal_log_prob(0, Some(2), &config()), None);
    }

    #[test]
    fn counts_saturate_instead_of_overflowing() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, u32::MAX);
        n.add_bigram(0, 1, 5);
        assert_eq!(n.bigram(0, 1), u32::MAX);
        n.add_bigram(0, 1, 0);
        assert_eq!(n.len(), 1);
    }

    #[test]
    fn remap_renames_every_id_and_recounts() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 2);
        n.add_trigram(2, 0, 1, 1);
        let map: HashMap<u32, u32> = [(0, 10), (1, 11), (2, 12)].into_iter().collect();
        n.remap(&map);
        assert_eq!((n.bigram(10, 11), n.trigram(12, 10, 11)), (2, 1));
        assert!(n.personal_log_prob(10, Some(11), &config()).is_some());
        let mut ids: Vec<u32> = n.ids().collect();
        ids.sort_unstable();
        ids.dedup();
        assert_eq!(ids, [10, 11, 12]);
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-learning ngram::`
Expected: 编译失败（`Ngram` 未定义）。

- [ ] **Step 3: 写实现**

```rust
//! 个人 n-gram（spec §8.2）：二元与三元计数（u32，不带 tick）。一元不另存：c(v)、c(w)、N 由二元表
//! 推出并增量维护。超限整体减半、归零项删除。打分只用二元；三元 v1 只记录与落盘（spec §13）。
use foldhash::HashMap;

use crate::config::LearnerConfig;

#[derive(Debug, Default)]
pub struct Ngram {
    bigrams: HashMap<(u32, u32), u32>,
    trigrams: HashMap<(u32, u32, u32), u32>,
    /// c(v) = Σ_w c(v, w)。
    context_totals: HashMap<u32, u32>,
    /// c(w) = Σ_v c(v, w)。
    word_totals: HashMap<u32, u32>,
    /// N = Σ c(v, w)。
    total: u64,
}

fn bump(slot: &mut u32, count: u32) {
    *slot = slot.saturating_add(count);
}

impl Ngram {
    /// 转移条数（二元 + 三元），容量上限按它算。
    pub fn len(&self) -> usize {
        self.bigrams.len() + self.trigrams.len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    pub fn add_bigram(&mut self, v: u32, w: u32, count: u32) {
        if count == 0 {
            return;
        }
        bump(self.bigrams.entry((v, w)).or_insert(0), count);
        bump(self.context_totals.entry(v).or_insert(0), count);
        bump(self.word_totals.entry(w).or_insert(0), count);
        self.total = self.total.saturating_add(u64::from(count));
    }

    pub fn add_trigram(&mut self, u: u32, v: u32, w: u32, count: u32) {
        if count == 0 {
            return;
        }
        bump(self.trigrams.entry((u, v, w)).or_insert(0), count);
    }

    pub fn bigram(&self, v: u32, w: u32) -> u32 {
        self.bigrams.get(&(v, w)).copied().unwrap_or(0)
    }

    pub fn trigram(&self, u: u32, v: u32, w: u32) -> u32 {
        self.trigrams.get(&(u, v, w)).copied().unwrap_or(0)
    }

    pub fn bigrams(&self) -> impl Iterator<Item = ((u32, u32), u32)> + '_ {
        self.bigrams.iter().map(|(&key, &count)| (key, count))
    }

    pub fn trigrams(&self) -> impl Iterator<Item = ((u32, u32, u32), u32)> + '_ {
        self.trigrams.iter().map(|(&key, &count)| (key, count))
    }

    /// 超过 `cap` 条转移时整体减半、归零项删除，直到不超过；返回删除的条数。
    pub fn halve_over(&mut self, cap: usize) -> usize {
        let before = self.len();
        if before <= cap {
            return 0;
        }
        while self.len() > cap {
            self.bigrams.retain(|_, count| {
                *count /= 2;
                *count > 0
            });
            self.trigrams.retain(|_, count| {
                *count /= 2;
                *count > 0
            });
        }
        self.recount();
        before - self.len()
    }

    /// `(ln P2(w|v), μ)`；前词从未见过为 None。`w` 为 None 表示后词从未驻留（概率 0，ln 为 −∞）。
    pub fn personal_log_prob(
        &self,
        v: u32,
        w: Option<u32>,
        config: &LearnerConfig,
    ) -> Option<(f32, f32)> {
        let cv = *self.context_totals.get(&v)?;
        if cv == 0 || self.total == 0 {
            return None;
        }
        let cvw = w.map_or(0, |w| self.bigram(v, w));
        let cw = w
            .and_then(|w| self.word_totals.get(&w))
            .copied()
            .unwrap_or(0);
        let lambda = f64::from(config.personal_lambda);
        let p = lambda * f64::from(cvw) / f64::from(cv)
            + (1.0 - lambda) * f64::from(cw) / self.total as f64;
        let cv = cv as f32;
        let mu = (cv / (cv + config.personal_k)).min(config.personal_mu_cap);
        Some(((p as f32).ln(), mu))
    }

    /// 全部出现过的文本 id（驻留表压缩用）。
    pub fn ids(&self) -> impl Iterator<Item = u32> + '_ {
        self.bigrams
            .keys()
            .flat_map(|&(v, w)| [v, w])
            .chain(self.trigrams.keys().flat_map(|&(u, v, w)| [u, v, w]))
    }

    /// 驻留表压缩后的 id 重映射；映射不全的条目丢弃，然后重算合计。
    pub fn remap(&mut self, map: &HashMap<u32, u32>) {
        let get = |id: u32| map.get(&id).copied();
        let bigrams = std::mem::take(&mut self.bigrams);
        self.bigrams = bigrams
            .into_iter()
            .filter_map(|((v, w), count)| Some(((get(v)?, get(w)?), count)))
            .collect();
        let trigrams = std::mem::take(&mut self.trigrams);
        self.trigrams = trigrams
            .into_iter()
            .filter_map(|((u, v, w), count)| Some(((get(u)?, get(v)?, get(w)?), count)))
            .collect();
        self.recount();
    }

    fn recount(&mut self) {
        self.context_totals.clear();
        self.word_totals.clear();
        self.total = 0;
        for (&(v, w), &count) in &self.bigrams {
            bump(self.context_totals.entry(v).or_insert(0), count);
            bump(self.word_totals.entry(w).or_insert(0), count);
            self.total = self.total.saturating_add(u64::from(count));
        }
    }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-learning ngram::`
Expected: 7 passed。clippy / fmt 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-learning/src/ngram.rs crates/lingxi-learning/src/lib.rs
git commit -m "feat: 学习层个人 n-gram：二元插值概率、三元记录、超限整体减半"
```

---

### Task 16: TSV 行格式与原子写出

spec §8.3「原子写」「格式」：目录下三个 TSV——`words.tsv`（音节名以空格连、文本、建词 tick）、`counts.tsv`（文本、heat、last_tick）、`ngram.tsv`（前文一或两词以空格连、词、次数；三元行照常落盘）；每文件首行 `# lingxi-learning v1 tick=<n>`。文本字段禁制表符与换行，写前校验，违规条目丢弃并计数。n-gram 前文以空格连，所以前文里的词含空格同样违规（否则读回时二元会被当成三元，Review Focus 4）。原子写：同目录临时文件 → `sync_all` → rename，失败时删掉临时文件。`heat` 用 `f32` 的 `Display`（最短可往返表示），读回逐位相同。行格式函数公开，供 Task 23 的 `synth-learning` 复用，保证格式只有一处定义。

**Files:**
- Create: `crates/lingxi-learning/src/tsv/mod.rs`
- Create: `crates/lingxi-learning/src/tsv/write.rs`
- Modify: `crates/lingxi-learning/src/lib.rs`（加 `pub mod tsv;`）

**Interfaces:**
- Consumes: 引擎的 `LearnError`、`syllable`。
- Produces:
  - `tsv::{WORDS_FILE = "words.tsv", COUNTS_FILE = "counts.tsv", NGRAM_FILE = "ngram.tsv", HEADER_PREFIX = "# lingxi-learning v1 tick="}`、`pub fn tsv::header(tick: u32) -> String`
  - `#[derive(Clone, Debug, PartialEq)] pub struct WordRow { pub syllables: Vec<u16>, pub text: String, pub tick: u32 }`、`CountRow { pub text: String, pub heat: f32, pub last_tick: u32 }`、`NgramRow { pub context: Vec<String>, pub word: String, pub count: u32 }`、`Rows { pub tick: u32, pub words: Vec<WordRow>, pub counts: Vec<CountRow>, pub ngrams: Vec<NgramRow> }`（`Rows` 另 derive `Default`）
  - `tsv::write::{word_line(&[u16], &str, u32) -> Option<String>, count_line(&str, f32, u32) -> Option<String>, ngram_line(&[&str], &str, u32) -> Option<String>}`（每行含结尾换行；不合法为 None）
  - `pub struct tsv::write::Rendered { pub words: String, pub counts: String, pub ngram: String, pub dropped: u32 }`、`pub fn render(rows: &Rows) -> Rendered`
  - `pub fn tsv::write::write_all(dir: &Path, rendered: &Rendered) -> Result<(), LearnError>`、`pub fn write_atomic(dir: &Path, name: &str, content: &str) -> Result<(), LearnError>`

- [ ] **Step 1: 写失败测试**

`crates/lingxi-learning/src/tsv/mod.rs`：

```rust
//! 学习数据的 TSV 形式（spec §8.3）：`words.tsv`、`counts.tsv`、`ngram.tsv` 三个文件，每文件首行
//! `# lingxi-learning v1 tick=<n>`。行以文本为键，与内存驻留 id 无关。
pub mod write;

pub const WORDS_FILE: &str = "words.tsv";
pub const COUNTS_FILE: &str = "counts.tsv";
pub const NGRAM_FILE: &str = "ngram.tsv";
pub const HEADER_PREFIX: &str = "# lingxi-learning v1 tick=";

/// `words.tsv` 一行：规范音节（写出为音节名以空格连）、文本、建词 tick。
#[derive(Clone, Debug, PartialEq)]
pub struct WordRow {
    pub syllables: Vec<u16>,
    pub text: String,
    pub tick: u32,
}

/// `counts.tsv` 一行：文本、heat、last_tick。
#[derive(Clone, Debug, PartialEq)]
pub struct CountRow {
    pub text: String,
    pub heat: f32,
    pub last_tick: u32,
}

/// `ngram.tsv` 一行：前文一或两词（二元 / 三元）、词、次数。
#[derive(Clone, Debug, PartialEq)]
pub struct NgramRow {
    pub context: Vec<String>,
    pub word: String,
    pub count: u32,
}

/// 三个文件的全部行与逻辑 tick。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Rows {
    pub tick: u32,
    pub words: Vec<WordRow>,
    pub counts: Vec<CountRow>,
    pub ngrams: Vec<NgramRow>,
}

/// 每个文件的首行。
pub fn header(tick: u32) -> String {
    format!("{HEADER_PREFIX}{tick}\n")
}
```

`crates/lingxi-learning/src/tsv/write.rs` 先只写测试（`lib.rs` 加 `pub mod tsv;`）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::tsv::{CountRow, NgramRow, WordRow};
    use lingxi_engine::syllable_id;

    fn syl(names: &str) -> Vec<u16> {
        names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
    }

    #[test]
    fn lines_spell_out_their_fields() {
        assert_eq!(word_line(&syl("zhong guo"), "中国", 7).as_deref(), Some("zhong guo\t中国\t7\n"));
        assert_eq!(count_line("中国", 2.5, 9).as_deref(), Some("中国\t2.5\t9\n"));
        assert_eq!(ngram_line(&["我"], "爱", 3).as_deref(), Some("我\t爱\t3\n"));
        assert_eq!(ngram_line(&["我", "爱"], "北京", 1).as_deref(), Some("我 爱\t北京\t1\n"));
        // 词本身可以含空格（它独占一列），前文不行
        assert!(ngram_line(&["我"], "A 股", 1).is_some());
    }

    #[test]
    fn invalid_fields_are_rejected() {
        assert_eq!(word_line(&[], "中国", 1), None);
        assert_eq!(word_line(&[9999], "中国", 1), None);
        assert_eq!(word_line(&syl("zhong"), "中\t国", 1), None);
        assert_eq!(count_line("", 1.0, 1), None);
        assert_eq!(count_line("中\n国", 1.0, 1), None);
        assert_eq!(count_line("中国", f32::NAN, 1), None);
        assert_eq!(count_line("中国", -1.0, 1), None);
        assert_eq!(ngram_line(&[], "爱", 1), None);
        assert_eq!(ngram_line(&["我", "爱", "你"], "们", 1), None);
        assert_eq!(ngram_line(&["我 们"], "爱", 1), None);
        assert_eq!(ngram_line(&["我"], "爱\r", 1), None);
        assert_eq!(ngram_line(&["我"], "爱", 0), None);
    }

    #[test]
    fn render_keeps_headers_and_counts_dropped_rows() {
        let rows = Rows {
            tick: 42,
            words: vec![
                WordRow { syllables: syl("hao de"), text: "豪的".into(), tick: 3 },
                WordRow { syllables: Vec::new(), text: "坏".into(), tick: 3 },
            ],
            counts: vec![CountRow { text: "豪的".into(), heat: 2.0, last_tick: 3 }],
            ngrams: vec![NgramRow { context: vec!["我 们".into()], word: "爱".into(), count: 1 }],
        };
        let rendered = render(&rows);
        assert_eq!(rendered.words, "# lingxi-learning v1 tick=42\nhao de\t豪的\t3\n");
        assert_eq!(rendered.counts, "# lingxi-learning v1 tick=42\n豪的\t2\t3\n");
        assert_eq!(rendered.ngram, "# lingxi-learning v1 tick=42\n");
        assert_eq!(rendered.dropped, 2);
    }

    #[test]
    fn write_all_creates_the_directory_and_leaves_no_temp_files() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path().join("a/b");
        let rendered = render(&Rows { tick: 1, ..Rows::default() });
        write_all(&dir, &rendered).unwrap();
        let mut names: Vec<String> = std::fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        assert_eq!(names, ["counts.tsv", "ngram.tsv", "words.tsv"]);
        assert_eq!(
            std::fs::read_to_string(dir.join("words.tsv")).unwrap(),
            "# lingxi-learning v1 tick=1\n"
        );
    }

    #[test]
    fn a_failed_rename_leaves_no_temp_file_behind() {
        let dir = tempfile::tempdir().unwrap();
        // 目标名被一个非空目录占着：临时文件写得出来，rename 失败
        std::fs::create_dir_all(dir.path().join("words.tsv/inner")).unwrap();
        let err = write_atomic(dir.path(), "words.tsv", "x").unwrap_err();
        assert!(matches!(err, LearnError::Persist { .. }));
        assert!(!dir.path().join("words.tsv.tmp").exists());
        assert!(dir.path().join("words.tsv/inner").exists(), "the target is untouched");
    }

    #[test]
    fn write_failures_name_the_file() {
        let root = tempfile::tempdir().unwrap();
        let blocker = root.path().join("not-a-dir");
        std::fs::write(&blocker, "x").unwrap();
        let err = write_all(&blocker, &render(&Rows::default())).unwrap_err();
        assert!(matches!(err, LearnError::Persist { .. }));
        assert!(err.to_string().contains("not-a-dir"), "{err}");
        // 原文件不被动
        assert_eq!(std::fs::read_to_string(&blocker).unwrap(), "x");
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-learning tsv::write::`
Expected: 编译失败（`word_line`、`render`、`write_all`、`write_atomic` 未定义）。

- [ ] **Step 3: 写实现**

`write.rs` 测试模块之前写入：

```rust
//! 写出（spec §8.3）：文本字段禁制表符与换行，写前校验，违规条目丢弃并计数；原子写 = 同目录临时
//! 文件 → `sync_all` → rename。n-gram 前文以空格连，前文里的词含空格同样违规（否则读回时二元会被
//! 当成三元）。行格式函数公开，`lingxi synth-learning` 复用。
use std::fs::File;
use std::io::Write;
use std::path::Path;

use lingxi_engine::{LearnError, syllable};

use super::{COUNTS_FILE, NGRAM_FILE, Rows, WORDS_FILE, header};

/// `音节名 音节名\t文本\t建词tick\n`；空音节、未知音节 id 或文本违规为 None。
pub fn word_line(syllables: &[u16], text: &str, tick: u32) -> Option<String> {
    if syllables.is_empty() || !text_ok(text) {
        return None;
    }
    let names: Option<Vec<&str>> = syllables.iter().map(|&s| syllable(s)).collect();
    Some(format!("{}\t{text}\t{tick}\n", names?.join(" ")))
}

/// `文本\theat\tlast_tick\n`；heat 须有限且非负。
pub fn count_line(text: &str, heat: f32, last_tick: u32) -> Option<String> {
    let ok = text_ok(text) && heat.is_finite() && heat >= 0.0;
    ok.then(|| format!("{text}\t{heat}\t{last_tick}\n"))
}

/// `前文（一或两词以空格连）\t词\t次数\n`；前文词不得含空格，次数 ≥ 1。
pub fn ngram_line(context: &[&str], word: &str, count: u32) -> Option<String> {
    let ok = (1..=2).contains(&context.len())
        && context.iter().all(|c| text_ok(c) && !c.contains(' '))
        && text_ok(word)
        && count > 0;
    ok.then(|| format!("{}\t{word}\t{count}\n", context.join(" ")))
}

fn text_ok(text: &str) -> bool {
    !text.is_empty() && !text.contains(['\t', '\n', '\r'])
}

/// 三个文件的完整内容（含首行）与被丢弃的条目数。
pub struct Rendered {
    pub words: String,
    pub counts: String,
    pub ngram: String,
    pub dropped: u32,
}

pub fn render(rows: &Rows) -> Rendered {
    let mut dropped = 0u32;
    let mut keep = |out: &mut String, line: Option<String>| match line {
        Some(line) => out.push_str(&line),
        None => dropped = dropped.saturating_add(1),
    };
    let mut words = header(rows.tick);
    for row in &rows.words {
        keep(&mut words, word_line(&row.syllables, &row.text, row.tick));
    }
    let mut counts = header(rows.tick);
    for row in &rows.counts {
        keep(&mut counts, count_line(&row.text, row.heat, row.last_tick));
    }
    let mut ngram = header(rows.tick);
    for row in &rows.ngrams {
        let context: Vec<&str> = row.context.iter().map(String::as_str).collect();
        keep(&mut ngram, ngram_line(&context, &row.word, row.count));
    }
    Rendered {
        words,
        counts,
        ngram,
        dropped,
    }
}

/// 建目录后依次原子写三个文件；任一失败即返回，已写完的文件是完整的新版本，未写的保持旧版本。
pub fn write_all(dir: &Path, rendered: &Rendered) -> Result<(), LearnError> {
    std::fs::create_dir_all(dir).map_err(|source| LearnError::Persist {
        file: dir.display().to_string(),
        source,
    })?;
    write_atomic(dir, WORDS_FILE, &rendered.words)?;
    write_atomic(dir, COUNTS_FILE, &rendered.counts)?;
    write_atomic(dir, NGRAM_FILE, &rendered.ngram)
}

/// 同目录临时文件 → 写入 → `sync_all` → rename 覆盖目标。失败时目标文件不被改动，临时文件删除。
pub fn write_atomic(dir: &Path, name: &str, content: &str) -> Result<(), LearnError> {
    let path = dir.join(name);
    let tmp = dir.join(format!("{name}.tmp"));
    let result = write_then_rename(&tmp, &path, content);
    if result.is_err() {
        // 清理失败不掩盖原错误：返回的是写入 / 改名的那个错误；残留的 .tmp 下次落盘会被覆盖
        let _ = std::fs::remove_file(&tmp);
    }
    result.map_err(|source| LearnError::Persist {
        file: path.display().to_string(),
        source,
    })
}

fn write_then_rename(tmp: &Path, path: &Path, content: &str) -> std::io::Result<()> {
    let mut file = File::create(tmp)?;
    file.write_all(content.as_bytes())?;
    file.sync_all()?;
    drop(file);
    std::fs::rename(tmp, path)
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-learning tsv::`
Expected: 6 passed。clippy / fmt 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-learning/src/tsv/mod.rs crates/lingxi-learning/src/tsv/write.rs crates/lingxi-learning/src/lib.rs
git commit -m "feat: 学习数据 TSV 行格式、写前校验与原子写"
```

---

### Task 17: TSV 加载与容错

spec §8.3「加载」：逐条预校验（音节名可解析、文本非空、无制表符）后再交给内存表；坏行跳过并计入 `skipped_lines`；整文件解析失败（首行不合法）改名 `*.corrupt`（已有同名隔离文件时依次用 `.corrupt.1`、`.corrupt.2`……，不覆盖旧的）后该表空表启动，文件名记入 `corrupt_files`；加载失败永不阻止引擎启动；加载取三文件最大 tick。文件存在却读不出（非 UTF-8、权限等）同样按损坏处理改名保留，避免下一次 `persist` 用空表覆盖用户文件（Review Focus 3）；改名本身失败时文件名后注明原因。空行忽略、不计坏行。

**Files:**
- Create: `crates/lingxi-learning/src/tsv/read.rs`
- Modify: `crates/lingxi-learning/src/tsv/mod.rs`（加 `pub mod read;`）

**Interfaces:**
- Consumes: Task 16 的行类型与常数；引擎的 `syllable_id`、`MAX_SYLLABLES`、`MAX_TEXT_BYTES`。
- Produces:
  - `#[derive(Clone, Debug, Default, PartialEq, Eq)] pub struct LoadReport { pub skipped_lines: u32, pub dropped_entries: u32, pub corrupt_files: Vec<String> }`
  - `pub fn tsv::read::load(dir: &Path) -> (Rows, LoadReport)`
  - `pub fn tsv::read::parse_header(content: &str) -> Option<u32>`

- [ ] **Step 1: 写失败测试**

`crates/lingxi-learning/src/tsv/read.rs`（先只写测试；`tsv/mod.rs` 加 `pub mod read;`）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_engine::syllable_id;

    fn put(dir: &Path, name: &str, body: &str) {
        std::fs::write(dir.join(name), body).unwrap();
    }

    #[test]
    fn a_missing_directory_loads_empty_without_complaints() {
        let root = tempfile::tempdir().unwrap();
        let (rows, report) = load(&root.path().join("nope"));
        assert_eq!(rows, Rows::default());
        assert_eq!(report, LoadReport::default());
    }

    #[test]
    fn reads_rows_and_takes_the_largest_tick() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(d, WORDS_FILE, "# lingxi-learning v1 tick=3\nhao de\t豪的\t2\n\n");
        put(d, COUNTS_FILE, "# lingxi-learning v1 tick=7\n豪的\t2.5\t6\n");
        put(d, NGRAM_FILE, "# lingxi-learning v1 tick=5\n我\t爱\t4\n我 爱\t北京\t1\n");
        let (rows, report) = load(d);
        assert_eq!(report, LoadReport::default());
        assert_eq!(rows.tick, 7);
        assert_eq!(
            rows.words,
            [WordRow {
                syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
                text: "豪的".into(),
                tick: 2,
            }]
        );
        assert_eq!(rows.counts[0].heat, 2.5);
        assert_eq!(rows.ngrams.len(), 2);
        assert_eq!(rows.ngrams[1].context, ["我", "爱"]);
    }

    #[test]
    fn bad_lines_are_skipped_and_counted() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(
            d,
            WORDS_FILE,
            "# lingxi-learning v1 tick=1\nxx de\t怪\t1\nhao de\t\t1\nhao de\t豪的\n\t豪的\t1\nhao de\t豪的\t1\n",
        );
        put(d, COUNTS_FILE, "# lingxi-learning v1 tick=1\n豪的\tnan\t1\n豪的\t-1\t1\n豪的\t1\t1\textra\n");
        put(d, NGRAM_FILE, "# lingxi-learning v1 tick=1\n我 爱 你\t们\t1\n我\t爱\t0\n\t爱\t1\n我\t爱\t2\n");
        let (rows, report) = load(d);
        assert_eq!(report.skipped_lines, 4 + 3 + 3);
        assert!(report.corrupt_files.is_empty());
        assert_eq!((rows.words.len(), rows.counts.len(), rows.ngrams.len()), (1, 0, 1));
    }

    #[test]
    fn a_bad_header_is_quarantined_and_other_tables_still_load() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(d, WORDS_FILE, "# lingxi-learning v1 tick=2\nhao de\t豪的\t1\n");
        put(d, COUNTS_FILE, "hello\n豪的\t1\t1\n");
        let (rows, report) = load(d);
        assert_eq!(report.corrupt_files, ["counts.tsv"]);
        assert!(rows.counts.is_empty());
        assert_eq!(rows.words.len(), 1);
        assert!(!d.join("counts.tsv").exists());
        assert_eq!(
            std::fs::read_to_string(d.join("counts.tsv.corrupt")).unwrap(),
            "hello\n豪的\t1\t1\n"
        );
    }

    #[test]
    fn unreadable_or_non_utf8_file_is_quarantined_not_overwritten() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        let bytes = [0xff, 0xfe, b'\n', 0x80];
        std::fs::write(d.join(WORDS_FILE), bytes).unwrap();
        put(d, NGRAM_FILE, "");
        let (rows, report) = load(d);
        assert_eq!(rows, Rows::default());
        assert_eq!(report.corrupt_files, ["words.tsv", "ngram.tsv"]);
        // 原字节保留在 .corrupt 里，原名空出来，之后的 persist 不会覆盖用户数据
        assert_eq!(std::fs::read(d.join("words.tsv.corrupt")).unwrap(), bytes);
        assert!(!d.join(WORDS_FILE).exists() && d.join("ngram.tsv.corrupt").exists());
    }

    #[test]
    fn repeated_quarantines_keep_earlier_copies() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(d, COUNTS_FILE, "first\n");
        load(d);
        put(d, COUNTS_FILE, "second\n");
        let (_, report) = load(d);
        assert_eq!(report.corrupt_files, ["counts.tsv"]);
        assert_eq!(std::fs::read_to_string(d.join("counts.tsv.corrupt")).unwrap(), "first\n");
        assert_eq!(std::fs::read_to_string(d.join("counts.tsv.corrupt.1")).unwrap(), "second\n");
    }

    #[test]
    fn headers_parse_strictly() {
        assert_eq!(parse_header("# lingxi-learning v1 tick=12\nx"), Some(12));
        assert_eq!(parse_header("# lingxi-learning v1 tick=\n"), None);
        assert_eq!(parse_header("# lingxi-learning v2 tick=1\n"), None);
        // `str::lines` 把 \r\n 当一个行尾：CRLF 文件照常读
        assert_eq!(parse_header("# lingxi-learning v1 tick=1\r\n"), Some(1));
        assert_eq!(parse_header(""), None);
    }
}
```

`bad_lines_are_skipped_and_counted` 的计数：`words.tsv` 前 4 行坏（未知音节 `xx`、空文本、少一列、空音节名），第 5 行好；`counts.tsv` 3 行都坏（`nan`、负数、多一列）；`ngram.tsv` 前 3 行坏（三词前文、次数 0、空前文），第 4 行好。空行不算。

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-learning tsv::read::`
Expected: 编译失败（`load`、`LoadReport` 未定义）。

- [ ] **Step 3: 写实现**

测试模块之前写入：

```rust
//! 加载（spec §8.3）：逐行预校验后再交给内存表；坏行跳过并计入 `skipped_lines`；读不出或首行不合法
//! 的文件改名 `*.corrupt`、该表空表启动，文件名记入 `corrupt_files`。加载永不失败。
use std::io::ErrorKind;
use std::path::Path;

use lingxi_engine::{MAX_SYLLABLES, MAX_TEXT_BYTES, syllable_id};

use super::{
    COUNTS_FILE, CountRow, HEADER_PREFIX, NGRAM_FILE, NgramRow, Rows, WORDS_FILE, WordRow,
};

/// 加载问题（spec §8.3）。`dropped_entries` 另由内存表（超容量）与落盘（写前校验）累加。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct LoadReport {
    pub skipped_lines: u32,
    pub dropped_entries: u32,
    pub corrupt_files: Vec<String>,
}

pub fn load(dir: &Path) -> (Rows, LoadReport) {
    let mut report = LoadReport::default();
    let mut rows = Rows::default();
    if let Some((tick, body)) = read_table(dir, WORDS_FILE, &mut report) {
        rows.tick = rows.tick.max(tick);
        rows.words = parse_body(&body, parse_word, &mut report);
    }
    if let Some((tick, body)) = read_table(dir, COUNTS_FILE, &mut report) {
        rows.tick = rows.tick.max(tick);
        rows.counts = parse_body(&body, parse_count, &mut report);
    }
    if let Some((tick, body)) = read_table(dir, NGRAM_FILE, &mut report) {
        rows.tick = rows.tick.max(tick);
        rows.ngrams = parse_body(&body, parse_ngram, &mut report);
    }
    (rows, report)
}

/// 首行 `# lingxi-learning v1 tick=<u32>`，否则 None。
pub fn parse_header(content: &str) -> Option<u32> {
    content
        .lines()
        .next()?
        .strip_prefix(HEADER_PREFIX)?
        .parse()
        .ok()
}

/// 不存在为 None；读不出或首行不合法时改名 `*.corrupt` 并为 None。
fn read_table(dir: &Path, name: &str, report: &mut LoadReport) -> Option<(u32, String)> {
    let content = match std::fs::read_to_string(dir.join(name)) {
        Ok(content) => content,
        Err(err) if err.kind() == ErrorKind::NotFound => return None,
        Err(_) => {
            quarantine(dir, name, report);
            return None;
        }
    };
    let Some(tick) = parse_header(&content) else {
        quarantine(dir, name, report);
        return None;
    };
    Some((tick, content))
}

/// 改名到第一个不存在的 `name.corrupt`、`name.corrupt.1`、`name.corrupt.2`……，不覆盖更早的隔离文件。
fn quarantine(dir: &Path, name: &str, report: &mut LoadReport) {
    let free = (0..=u32::MAX)
        .map(|n| dir.join(corrupt_name(name, n)))
        .find(|path| !path.exists());
    let Some(target) = free else {
        report
            .corrupt_files
            .push(format!("{name} (no free .corrupt name; left in place)"));
        return;
    };
    match std::fs::rename(dir.join(name), &target) {
        Ok(()) => report.corrupt_files.push(name.to_string()),
        Err(err) => report
            .corrupt_files
            .push(format!("{name} (rename to .corrupt failed: {err})")),
    }
}

fn corrupt_name(name: &str, n: u32) -> String {
    if n == 0 {
        format!("{name}.corrupt")
    } else {
        format!("{name}.corrupt.{n}")
    }
}

fn parse_body<T>(content: &str, parse: fn(&str) -> Option<T>, report: &mut LoadReport) -> Vec<T> {
    let mut out = Vec::new();
    for line in content.lines().skip(1).filter(|line| !line.is_empty()) {
        match parse(line) {
            Some(row) => out.push(row),
            None => report.skipped_lines = report.skipped_lines.saturating_add(1),
        }
    }
    out
}

/// 恰好三列。
fn columns(line: &str) -> Option<[&str; 3]> {
    let mut parts = line.split('\t');
    let cols = [parts.next()?, parts.next()?, parts.next()?];
    parts.next().is_none().then_some(cols)
}

fn parse_word(line: &str) -> Option<WordRow> {
    let [names, text, tick] = columns(line)?;
    let syllables: Vec<u16> = names.split(' ').map(syllable_id).collect::<Option<_>>()?;
    let ok = syllables.len() <= MAX_SYLLABLES && !text.is_empty() && text.len() <= MAX_TEXT_BYTES;
    if !ok {
        return None;
    }
    Some(WordRow {
        syllables,
        text: text.to_string(),
        tick: tick.parse().ok()?,
    })
}

fn parse_count(line: &str) -> Option<CountRow> {
    let [text, heat, last_tick] = columns(line)?;
    let heat: f32 = heat.parse().ok()?;
    if text.is_empty() || !heat.is_finite() || heat < 0.0 {
        return None;
    }
    Some(CountRow {
        text: text.to_string(),
        heat,
        last_tick: last_tick.parse().ok()?,
    })
}

fn parse_ngram(line: &str) -> Option<NgramRow> {
    let [context, word, count] = columns(line)?;
    let context: Vec<String> = context.split(' ').map(str::to_string).collect();
    let count: u32 = count.parse().ok()?;
    let ok = (1..=2).contains(&context.len())
        && context.iter().all(|c| !c.is_empty())
        && !word.is_empty()
        && count > 0;
    ok.then(|| NgramRow {
        context,
        word: word.to_string(),
        count,
    })
}
```

（`parse_word` 里空音节名的行：`"".split(' ')` 得到一个空串，`syllable_id("")` 为 None，整行被拒；所以不必再单独判音节非空。）

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-learning tsv::`
Expected: 13 passed。clippy / fmt 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-learning/src/tsv/read.rs crates/lingxi-learning/src/tsv/mod.rs
git commit -m "feat: 学习数据 TSV 加载：逐行预校验、坏行计数、坏文件改名 .corrupt"
```

---

### Task 18: 内存表总成——`on_commit` 逻辑、行转换、推迟重建与驻留表压缩

spec §8.1「份数」「建词」、§8.2、§8.3：每次 `on_commit`（引擎只在学习开启时调）逻辑 tick 加一；显式点选的段（`selected`）记 `EXPLICIT_SELECTION_WEIGHT` = 2 份、整句顺带的词段记 1 份；n-gram 链从 `commit.context` 起，沿各段文本记二元与三元（各 +1）；`joined` 合规时：`exists == false` 建词并给拼接文本记 2 份初始热度，`exists == true` 只给拼接文本记 2 份；随后执行容量上限（计数与用户词淘汰热度最低者，n-gram 整体减半），建词、淘汰或有推迟的重建时在 `on_commit` 内直接重建用户词典。`Raw` 段（占位弧、未知字）不计数、打断 n-gram 链（spec 未明说，见文末「spec 待澄清」）。含制表符或换行的文本不进任何表；含空格的文本照常计数但不进 n-gram 链（Review Focus 4）。`persist` 调 `mark_pending_rebuild`（只标记），引擎在合成为空时经 `rebuild_if_pending` 执行。`to_rows` 按文本排序（落盘内容确定）；`from_rows` 建表后执行容量上限并构建用户词典，超限丢弃的条数计入 `dropped_entries`。`compact_if_bloated` 在落盘成功后回收被淘汰文本占着的驻留 id（Review Focus 5）。测试单独成 `tables/tests.rs`。

**Files:**
- Create: `crates/lingxi-learning/src/tables/mod.rs`
- Create: `crates/lingxi-learning/src/tables/tests.rs`
- Modify: `crates/lingxi-learning/src/lib.rs`（加 `pub mod tables;`）

**Interfaces:**
- Consumes: Task 12–17 的 `Interner`、`Counts`/`Heat`、`UserWords`/`WordKey`/`valid_word`、`Ngram`、`Rows` 等行类型；Task 11 的 `LearnerConfig`、`COMPACT_*`；引擎的 `Commit`、`CommittedSegment`、`SegmentSource`、`Dictionary`。
- Produces:
  - `#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)] pub struct TableSizes { pub user_words: usize, pub counts: usize, pub ngrams: usize }`（`ngrams` = 二元 + 三元条数；`user_words` 含被隐藏的词）
  - `#[derive(Default)] pub struct Tables`，方法 `tick() -> u32`、`sizes() -> TableSizes`、`user_words() -> Option<&Dictionary>`、`epoch() -> u32`、`weight(text, &LearnerConfig) -> f32`、`personal_log_prob(context: &[&str], word: &str, &LearnerConfig) -> Option<(f32, f32)>`、`apply(&Commit, &LearnerConfig)`、`mark_pending_rebuild(&LearnerConfig)`、`rebuild_if_pending(&LearnerConfig)`、`to_rows() -> Rows`、`from_rows(Rows, &LearnerConfig) -> (Tables, u32)`、`compact_if_bloated() -> bool`

- [ ] **Step 1: 写失败测试**

`crates/lingxi-learning/src/tables/tests.rs`：

```rust
use super::*;
use lingxi_engine::{JoinedWord, syllable_id};

use crate::tsv::write::render;

fn config() -> LearnerConfig {
    LearnerConfig::default()
}

fn syl(names: &str) -> Vec<u16> {
    names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
}

fn seg(text: &str, selected: bool) -> CommittedSegment {
    CommittedSegment {
        text: text.into(),
        syllables: Vec::new(),
        source: if selected {
            SegmentSource::Static(0)
        } else {
            SegmentSource::Sentence
        },
        selected,
    }
}

fn raw(text: &str) -> CommittedSegment {
    CommittedSegment {
        text: text.into(),
        syllables: Vec::new(),
        source: SegmentSource::Raw,
        selected: false,
    }
}

fn commit(segments: Vec<CommittedSegment>, context: Option<&str>, joined: Option<JoinedWord>) -> Commit {
    Commit {
        segments,
        context: context.map(str::to_string),
        joined,
    }
}

fn joined(text: &str, names: &str, exists: bool) -> Option<JoinedWord> {
    Some(JoinedWord {
        text: text.into(),
        syllables: syl(names),
        exists,
    })
}

fn heat(t: &Tables, text: &str) -> f32 {
    t.interner
        .get(text)
        .map_or(0.0, |id| t.counts.heat_now(id, t.tick, config().heat_half_life))
}

fn id(t: &Tables, text: &str) -> u32 {
    t.interner.get(text).unwrap()
}

fn user_texts(t: &Tables) -> Vec<String> {
    t.user_words()
        .map_or_else(Vec::new, |d| d.entries().map(|e| e.text.to_string()).collect())
}

fn haode() -> Commit {
    commit(vec![seg("豪", true), seg("的", true)], None, joined("豪的", "hao de", false))
}

#[test]
fn explicit_selections_count_two_shares_and_sentence_words_one() {
    let c = config();
    let mut t = Tables::default();
    t.apply(&commit(vec![seg("我", true), seg("爱", false)], None, None), &c);
    assert_eq!(t.tick(), 1);
    assert_eq!((heat(&t, "我"), heat(&t, "爱")), (2.0, 1.0));
    assert!((t.weight("我", &c) - 3f32.ln()).abs() < 1e-6);
    assert_eq!(t.weight("没见过", &c), 0.0);
    let capped = LearnerConfig { weight_cap: 0.5, ..c };
    assert_eq!(t.weight("我", &capped), 0.5);
}

#[test]
fn bigrams_and_trigrams_follow_the_chain_from_the_context() {
    let c = config();
    let mut t = Tables::default();
    t.apply(&commit(vec![seg("爱", false), seg("北京", false)], Some("我"), None), &c);
    let (wo, ai, bj) = (id(&t, "我"), id(&t, "爱"), id(&t, "北京"));
    assert_eq!((t.ngram.bigram(wo, ai), t.ngram.bigram(ai, bj)), (1, 1));
    assert_eq!(t.ngram.trigram(wo, ai, bj), 1);
    assert_eq!(t.sizes().ngrams, 3);
    assert_eq!(heat(&t, "我"), 0.0, "the context is not counted again");
    assert!(t.personal_log_prob(&["我"], "爱", &c).is_some());
    assert_eq!(t.personal_log_prob(&["北京"], "爱", &c), None);
    assert_eq!(t.personal_log_prob(&[], "爱", &c), None);
}

#[test]
fn raw_segments_break_the_chain_and_are_not_counted() {
    let c = config();
    let mut t = Tables::default();
    t.apply(&commit(vec![seg("我", true), raw("i"), seg("爱", true)], None, None), &c);
    assert!(t.interner.get("i").is_none());
    assert_eq!(t.sizes().ngrams, 0);
    assert_eq!(heat(&t, "爱"), 2.0);
}

#[test]
fn texts_with_separators_never_enter_the_tables() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(
            vec![seg("a\tb", true), seg("x y", true), seg("爱", true)],
            Some("我 们"),
            joined("好\n", "hao", false),
        ),
        &c,
    );
    for bad in ["a\tb", "好\n", "我 们"] {
        assert!(t.interner.get(bad).is_none(), "{bad:?}");
    }
    assert_eq!(heat(&t, "x y"), 2.0);
    assert_eq!(t.sizes().ngrams, 0, "a spaced text never joins the n-gram chain");
    assert_eq!(t.sizes().user_words, 0);
    assert_eq!(render(&t.to_rows()).dropped, 0);
}

#[test]
fn a_new_joined_word_is_created_with_initial_heat_and_rebuilt_at_once() {
    let c = config();
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    assert_eq!(user_texts(&t), ["豪的"]);
    assert_eq!(t.epoch(), 1);
    assert_eq!(heat(&t, "豪的"), 2.0);
    assert_eq!(t.sizes().user_words, 1);
    t.apply(&haode(), &c);
    assert_eq!(t.epoch(), 1, "same word again: no rebuild");
}

#[test]
fn an_existing_joined_word_is_only_counted() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(vec![seg("好", true), seg("的", true)], None, joined("好的", "hao de", true)),
        &c,
    );
    assert!(t.user_words().is_none());
    assert_eq!((t.epoch(), t.sizes().user_words), (0, 0));
    assert_eq!(heat(&t, "好的"), 2.0);
}

#[test]
fn persist_only_marks_and_the_rebuild_waits_for_the_engine() {
    let c = LearnerConfig {
        heat_half_life: 1.0,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    for _ in 0..6 {
        t.apply(&commit(Vec::new(), None, None), &c);
    }
    // 热度 2·2^−6 ≈ 0.031 < 0.05，但只在建词、淘汰与 persist 时检查隐藏阈
    assert_eq!(user_texts(&t), ["豪的"]);
    t.mark_pending_rebuild(&c);
    assert_eq!(user_texts(&t), ["豪的"], "persist only marks");
    t.rebuild_if_pending(&c);
    assert!(t.user_words().is_none());
    assert_eq!(t.epoch(), 2);
}

#[test]
fn capacity_limits_evict_and_halve() {
    let c = LearnerConfig {
        max_counts: 2,
        max_transitions: 1,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&commit(vec![seg("甲", true), seg("乙", true), seg("丙", true)], None, None), &c);
    assert_eq!(t.sizes().counts, 2);
    // 两条二元、一条三元超过 1：整体减半，全部归零删除
    assert_eq!(t.sizes().ngrams, 0);
    let c = LearnerConfig {
        max_user_words: 1,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    t.apply(
        &commit(vec![seg("好", true), seg("哒", true)], None, joined("好哒", "hao da", false)),
        &c,
    );
    assert_eq!(t.sizes().user_words, 1);
    assert_eq!(user_texts(&t), ["好哒"], "the colder word was evicted and the book rebuilt");
}

#[test]
fn rows_round_trip_through_from_rows() {
    let c = config();
    let mut t = Tables::default();
    t.apply(&commit(vec![seg("我", true), seg("爱", false), seg("北京", false)], Some("你"), None), &c);
    t.apply(&haode(), &c);
    let rows = t.to_rows();
    let (again, dropped) = Tables::from_rows(rows.clone(), &c);
    assert_eq!(dropped, 0);
    assert_eq!(again.to_rows(), rows);
    assert_eq!(again.tick(), t.tick());
    assert_eq!(user_texts(&again), user_texts(&t));
}

#[test]
fn from_rows_enforces_caps_and_reports_drops() {
    let rows = Rows {
        tick: 5,
        counts: ["甲", "乙", "丙"]
            .map(|text| CountRow {
                text: text.into(),
                heat: 1.0,
                last_tick: 5,
            })
            .to_vec(),
        ..Rows::default()
    };
    let c = LearnerConfig {
        max_counts: 1,
        ..config()
    };
    let (t, dropped) = Tables::from_rows(rows, &c);
    assert_eq!((t.sizes().counts, dropped), (1, 2));
}

#[test]
fn compaction_keeps_tables_and_user_book_intact() {
    let c = LearnerConfig {
        max_counts: 10,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    for i in 0..1500 {
        t.apply(&commit(vec![seg(&format!("词{i}"), true)], None, None), &c);
    }
    let rows = t.to_rows();
    let epoch = t.epoch();
    assert!(t.interner.len() > 1500);
    assert!(t.compact_if_bloated());
    assert!(t.interner.len() < 1500);
    assert_eq!(t.to_rows(), rows);
    assert_eq!(t.epoch(), epoch);
    assert_eq!(user_texts(&t), ["豪的"]);
    assert!(!t.compact_if_bloated(), "nothing left to reclaim");
}
```

`crates/lingxi-learning/src/tables/mod.rs` 先写模块注释、use 与 `#[cfg(test)] mod tests;`（实现留到 Step 3）；`lib.rs` 加 `pub mod tables;`。

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-learning tables::`
Expected: 编译失败（`Tables` 未定义）。

- [ ] **Step 3: 写实现**

`crates/lingxi-learning/src/tables/mod.rs` 全部内容：

```rust
//! 学习层的全部内存状态（spec §8.2）：驻留表、逻辑 tick、计数表、用户词表、个人 n-gram。`apply` 是
//! `on_commit` 的全部逻辑；`to_rows` / `from_rows` 在内存表与 TSV 行之间转换；`compact_if_bloated`
//! 回收被淘汰文本占着的驻留 id。
use foldhash::HashSet;
use lingxi_engine::{Commit, CommittedSegment, Dictionary, SegmentSource};

use crate::config::LearnerConfig;
use crate::constants::{COMPACT_MIN_SLACK, COMPACT_SLACK_DIVISOR};
use crate::counts::{Counts, Heat};
use crate::intern::Interner;
use crate::ngram::Ngram;
use crate::tsv::{CountRow, NgramRow, Rows, WordRow};
use crate::words::{UserWords, WordKey, valid_word};

#[cfg(test)]
mod tests;

/// 各表条目数（`eval --learn` 报告用）。`ngrams` = 二元 + 三元；`user_words` 含被隐藏的词。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TableSizes {
    pub user_words: usize,
    pub counts: usize,
    pub ngrams: usize,
}

#[derive(Default)]
pub struct Tables {
    interner: Interner,
    tick: u32,
    counts: Counts,
    words: UserWords,
    ngram: Ngram,
}

/// 能进任何表的文本：非空、不含制表符与换行（写前校验提前到入表）。
fn storable(text: &str) -> bool {
    !text.is_empty() && !text.contains(['\t', '\n', '\r'])
}

fn saturate(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}

impl Tables {
    pub fn tick(&self) -> u32 {
        self.tick
    }

    pub fn sizes(&self) -> TableSizes {
        TableSizes {
            user_words: self.words.len(),
            counts: self.counts.len(),
            ngrams: self.ngram.len(),
        }
    }

    pub fn user_words(&self) -> Option<&Dictionary> {
        self.words.dict()
    }

    pub fn epoch(&self) -> u32 {
        self.words.epoch()
    }

    /// `min(ln(1 + heat_now), WEIGHT_CAP)`；没见过的文本为 0（spec §8.2）。
    pub fn weight(&self, text: &str, config: &LearnerConfig) -> f32 {
        let Some(id) = self.interner.get(text) else {
            return 0.0;
        };
        let heat = self.counts.heat_now(id, self.tick, config.heat_half_life);
        (1.0 + heat).ln().min(config.weight_cap)
    }

    /// 只用二元：取前文最后一个词（spec §8.2）。前词没见过或没有前词为 None。
    pub fn personal_log_prob(
        &self,
        context: &[&str],
        word: &str,
        config: &LearnerConfig,
    ) -> Option<(f32, f32)> {
        let v = self.interner.get(context.last()?)?;
        self.ngram
            .personal_log_prob(v, self.interner.get(word), config)
    }

    /// 一次正向上屏（spec §8.1–§8.3）：tick 加一、计数、n-gram、建词、容量上限、必要时重建。
    pub fn apply(&mut self, commit: &Commit, config: &LearnerConfig) {
        self.tick = self.tick.saturating_add(1);
        let mut chain: Vec<u32> = Vec::new();
        let context = commit
            .context
            .as_deref()
            .filter(|text| storable(text) && !text.contains(' '));
        if let Some(text) = context {
            chain.extend(self.interner.intern(text));
        }
        for segment in &commit.segments {
            self.learn_segment(segment, &mut chain, config);
        }
        let created = self.learn_joined(commit, config);
        self.enforce_caps(created, config);
    }

    /// `Raw` 段与不可存的文本打断 n-gram 链；含空格的文本计数但不进链。
    fn learn_segment(&mut self, segment: &CommittedSegment, chain: &mut Vec<u32>, config: &LearnerConfig) {
        let text = segment.text.as_str();
        if segment.source == SegmentSource::Raw || !storable(text) {
            chain.clear();
            return;
        }
        let Some(id) = self.interner.intern(text) else {
            chain.clear();
            return;
        };
        let share = if segment.selected {
            config.explicit_selection_weight
        } else {
            1.0
        };
        self.counts.add(id, share, self.tick, config.heat_half_life);
        if text.contains(' ') {
            chain.clear();
            return;
        }
        if let [.., v] = chain.as_slice() {
            self.ngram.add_bigram(*v, id, 1);
        }
        if let [.., u, v] = chain.as_slice() {
            self.ngram.add_trigram(*u, *v, id, 1);
        }
        chain.push(id);
    }

    /// 拼接词记 `EXPLICIT_SELECTION_WEIGHT` 份；`exists == false` 且合法时建词。返回是否新建。
    fn learn_joined(&mut self, commit: &Commit, config: &LearnerConfig) -> bool {
        let Some(joined) = &commit.joined else {
            return false;
        };
        if !storable(&joined.text) {
            return false;
        }
        let Some(id) = self.interner.intern(&joined.text) else {
            return false;
        };
        self.counts.add(
            id,
            config.explicit_selection_weight,
            self.tick,
            config.heat_half_life,
        );
        if joined.exists || !valid_word(&joined.syllables, &joined.text) {
            return false;
        }
        let key = WordKey {
            text: id,
            syllables: joined.syllables.clone(),
        };
        self.words.insert(key, self.tick)
    }

    /// 容量上限；建词、淘汰或有推迟的重建时直接重建用户词典。返回丢弃的条目数。
    fn enforce_caps(&mut self, created: bool, config: &LearnerConfig) -> u32 {
        let (tick, half_life) = (self.tick, config.heat_half_life);
        let evicted_counts = self.counts.evict_over(config.max_counts, tick, half_life).len();
        let counts = &self.counts;
        let evicted_words = self
            .words
            .evict_over(config.max_user_words, |id| counts.heat_now(id, tick, half_life));
        let halved = self.ngram.halve_over(config.max_transitions);
        if created || evicted_words > 0 || self.words.is_pending() {
            self.rebuild(config);
        }
        saturate(evicted_counts + evicted_words + halved)
    }

    /// `persist` 用：可见集合变了只标记待重建（合成中用户词 id 保持有效）。
    pub fn mark_pending_rebuild(&mut self, config: &LearnerConfig) {
        let visible = self.visible(config);
        self.words.mark_if_changed(visible, &self.interner);
    }

    /// 引擎在合成为空时调用（`Learner::rebuild_if_pending`）。
    pub fn rebuild_if_pending(&mut self, config: &LearnerConfig) {
        if self.words.is_pending() {
            self.rebuild(config);
        }
    }

    fn visible(&self, config: &LearnerConfig) -> Vec<WordKey> {
        let (counts, tick, half_life) = (&self.counts, self.tick, config.heat_half_life);
        self.words.visible_set(
            |id| counts.heat_now(id, tick, half_life),
            config.user_word_hide_heat,
        )
    }

    fn rebuild(&mut self, config: &LearnerConfig) {
        let visible = self.visible(config);
        self.words.rebuild_if_changed(visible, &self.interner);
    }

    /// 全部表按文本排序成 TSV 行（落盘内容确定，便于比对）。
    pub fn to_rows(&self) -> Rows {
        let text = |id: u32| self.interner.text(id).map(str::to_string);
        let mut words: Vec<WordRow> = self
            .words
            .iter()
            .filter_map(|(key, tick)| {
                Some(WordRow {
                    syllables: key.syllables.clone(),
                    text: text(key.text)?,
                    tick,
                })
            })
            .collect();
        words.sort_by(|a, b| a.text.cmp(&b.text).then(a.syllables.cmp(&b.syllables)));
        let mut counts: Vec<CountRow> = self
            .counts
            .iter()
            .filter_map(|(id, h)| {
                Some(CountRow {
                    text: text(id)?,
                    heat: h.heat,
                    last_tick: h.last_tick,
                })
            })
            .collect();
        counts.sort_by(|a, b| a.text.cmp(&b.text));
        let mut ngrams = self.ngram_rows();
        ngrams.sort_by(|a, b| a.context.cmp(&b.context).then(a.word.cmp(&b.word)));
        Rows {
            tick: self.tick,
            words,
            counts,
            ngrams,
        }
    }

    fn ngram_rows(&self) -> Vec<NgramRow> {
        let text = |id: u32| self.interner.text(id).map(str::to_string);
        let bigrams = self.ngram.bigrams().filter_map(|((v, w), count)| {
            Some(NgramRow {
                context: vec![text(v)?],
                word: text(w)?,
                count,
            })
        });
        let trigrams = self.ngram.trigrams().filter_map(|((u, v, w), count)| {
            Some(NgramRow {
                context: vec![text(u)?, text(v)?],
                word: text(w)?,
                count,
            })
        });
        bigrams.chain(trigrams).collect()
    }

    /// 由 TSV 行建表（加载入口用）：执行容量上限并构建用户词典；返回超限丢弃的条目数。
    pub fn from_rows(rows: Rows, config: &LearnerConfig) -> (Tables, u32) {
        let mut tables = Tables {
            tick: rows.tick,
            ..Tables::default()
        };
        for row in rows.counts {
            if let Some(id) = tables.interner.intern(&row.text) {
                let heat = Heat {
                    heat: row.heat,
                    last_tick: row.last_tick,
                };
                tables.counts.insert(id, heat);
            }
        }
        for row in rows.words {
            let Some(id) = tables.interner.intern(&row.text) else {
                continue;
            };
            if valid_word(&row.syllables, &row.text) {
                let key = WordKey {
                    text: id,
                    syllables: row.syllables,
                };
                tables.words.insert(key, row.tick);
            }
        }
        for row in &rows.ngrams {
            tables.load_ngram(row);
        }
        let dropped = tables.enforce_caps(true, config);
        (tables, dropped)
    }

    fn load_ngram(&mut self, row: &NgramRow) {
        let ids: Option<Vec<u32>> = row
            .context
            .iter()
            .chain(std::iter::once(&row.word))
            .map(|text| self.interner.intern(text))
            .collect();
        match ids.as_deref() {
            Some([v, w]) => self.ngram.add_bigram(*v, *w, row.count),
            Some([u, v, w]) => self.ngram.add_trigram(*u, *v, *w, row.count),
            _ => {}
        }
    }

    /// 驻留表只增不减：被淘汰的文本仍占着 id。空闲条目（驻留条数 − 活跃文本数）>
    /// max(活跃 / COMPACT_SLACK_DIVISOR, COMPACT_MIN_SLACK) 时按活跃文本重建驻留表并重映射各表；
    /// 用户词典对象与 epoch 不动（它的词 id 与驻留 id 无关）。由 `FileLearner::persist` 在写成功后调用。
    pub fn compact_if_bloated(&mut self) -> bool {
        let live = self.live_ids();
        let slack = (live.len() / COMPACT_SLACK_DIVISOR).max(COMPACT_MIN_SLACK);
        if self.interner.len() <= live.len() + slack {
            return false;
        }
        let (interner, map) = self.interner.compacted(&live);
        self.counts.remap(&map);
        self.words.remap(&map);
        self.ngram.remap(&map);
        self.interner = interner;
        true
    }

    fn live_ids(&self) -> Vec<u32> {
        let mut live: HashSet<u32> = HashSet::default();
        live.extend(self.counts.iter().map(|(id, _)| id));
        live.extend(self.words.text_ids());
        // 当前用户词典里的文本（可能已被淘汰出词表、等下次重建才消失）也要保住驻留 id
        live.extend(self.words.book_keys(&self.interner).into_iter().map(|key| key.text));
        live.extend(self.ngram.ids());
        live.into_iter().collect()
    }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-learning tables::`
Expected: 11 passed。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check && wc -l crates/lingxi-learning/src/tables/*.rs`
Expected: 干净；两个文件都 ≤ 400 行。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-learning/src/tables crates/lingxi-learning/src/lib.rs
git commit -m "feat: 学习层内存表总成：上屏计数、n-gram 链、建词、容量上限、推迟重建与驻留压缩"
```

---

### Task 19: `FileLearner` 与 CLI 测试固定件

spec §8.3「入口与签名」：`FileLearner::open(dir: &Path, config: LearnerConfig) -> FileLearner` 是加载入口，永不失败，问题记在 `load_report() -> &LoadReport`；`persist(&mut self) -> Result<(), LearnError>` 是唯一落盘入口（`Engine::persist` 委托它）。`persist_hint()`：自上次 `persist` 起累计上屏数 ≥ `PERSIST_EVERY_COMMITS`；计数在每次 `persist` 调用后清零，不论成败。`persist` 先标记待重建（不重建），写三个文件，写前校验丢弃的条目累加进 `dropped_entries`，写成功后才视情况压缩驻留表（与 spec 一致）。加载时超容量丢弃的条目也计入 `dropped_entries`。文件 I/O 只在 `open` 与 `persist`。另提供 `table_sizes()`（`eval --learn` 报告「学习目录里各表的条目数」）与 feature `testkit` 下的学习目录固定件（供 lingxi-cli 测试）。

**Files:**
- Create: `crates/lingxi-learning/src/learner.rs`
- Create: `crates/lingxi-learning/src/testkit.rs`
- Modify: `crates/lingxi-learning/src/lib.rs`（加 `pub mod learner;`、testkit 模块与再导出）

**Interfaces:**
- Consumes: Task 18 的 `Tables`、`TableSizes`；Task 16/17 的 `render`、`write_all`、`load`、`LoadReport`；引擎的 `Learner`、`Commit`、`Dictionary`、`LearnError`。
- Produces（线 1 的 Task 21–23 依赖）：
  - `pub struct FileLearner`；`FileLearner::open(dir: &Path, config: LearnerConfig) -> FileLearner`、`load_report(&self) -> &LoadReport`、`table_sizes(&self) -> TableSizes`、`tick(&self) -> u32`；`impl Learner for FileLearner`
  - 再导出 `lingxi_learning::{FileLearner, LearnerConfig, LoadReport, TableSizes}`
  - `lingxi_learning::testkit::{SAMPLE_WORDS, SAMPLE_COUNTS, SAMPLE_NGRAM, write_sample_tables(dir: &Path)}`（feature `testkit`）：tick 10；用户词 `好哒 hao da`；计数 `好哒 2`、`你好 4`、`得 4`；二元 `你好 → 得` 10 次

- [ ] **Step 1: 写失败测试**

`crates/lingxi-learning/src/learner.rs` 先只写测试（`lib.rs` 加 `pub mod learner;`）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_engine::{CommittedSegment, JoinedWord, SegmentSource, syllable_id};

    fn haode() -> Commit {
        let seg = |text: &str| CommittedSegment {
            text: text.into(),
            syllables: vec![syllable_id(if text == "豪" { "hao" } else { "de" }).unwrap()],
            source: SegmentSource::Static(0),
            selected: true,
        };
        Commit {
            segments: vec![seg("豪"), seg("的")],
            context: Some("我".into()),
            joined: Some(JoinedWord {
                text: "豪的".into(),
                syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
                exists: false,
            }),
        }
    }

    #[test]
    fn a_missing_directory_starts_empty() {
        let root = tempfile::tempdir().unwrap();
        let learner = FileLearner::open(&root.path().join("none"), LearnerConfig::default());
        assert_eq!(learner.table_sizes(), TableSizes::default());
        assert_eq!(learner.load_report(), &LoadReport::default());
        assert!(learner.user_words().is_none());
        assert_eq!((learner.user_words_epoch(), learner.tick()), (0, 0));
        assert!(!learner.persist_hint());
    }

    #[test]
    fn persist_then_reopen_round_trips() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path().join("learn");
        let config = LearnerConfig::default();
        let mut learner = FileLearner::open(&dir, config);
        learner.on_commit(&haode());
        learner.on_commit(&haode());
        learner.persist().unwrap();
        let reopened = FileLearner::open(&dir, config);
        assert_eq!(reopened.table_sizes(), learner.table_sizes());
        assert_eq!(reopened.tick(), 2);
        assert_eq!(reopened.load_report(), &LoadReport::default());
        let texts: Vec<&str> = reopened.user_words().unwrap().entries().map(|e| e.text).collect();
        assert_eq!(texts, ["豪的"]);
        for text in ["豪", "的", "豪的", "我"] {
            assert_eq!(reopened.weight(text), learner.weight(text), "{text}");
        }
        assert_eq!(
            reopened.personal_log_prob(&["我"], "豪"),
            learner.personal_log_prob(&["我"], "豪")
        );
        assert!(reopened.personal_log_prob(&["我"], "豪").is_some());
    }

    #[test]
    fn the_hint_counts_commits_and_clears_on_every_persist_even_failed_ones() {
        let root = tempfile::tempdir().unwrap();
        let blocker = root.path().join("file");
        std::fs::write(&blocker, "x").unwrap();
        let config = LearnerConfig {
            persist_every_commits: 2,
            ..LearnerConfig::default()
        };
        let mut learner = FileLearner::open(&blocker, config);
        learner.on_commit(&haode());
        assert!(!learner.persist_hint());
        learner.on_commit(&haode());
        assert!(learner.persist_hint());
        let err = learner.persist().unwrap_err();
        assert!(matches!(err, LearnError::Persist { .. }));
        assert!(!learner.persist_hint());
        // 内存表照旧，用户文件没被动
        assert_eq!(learner.table_sizes().user_words, 1);
        assert_eq!(std::fs::read_to_string(&blocker).unwrap(), "x");
    }

    #[test]
    fn persist_marks_and_the_rebuild_waits_until_asked() {
        let root = tempfile::tempdir().unwrap();
        let config = LearnerConfig {
            heat_half_life: 1.0,
            ..LearnerConfig::default()
        };
        let mut learner = FileLearner::open(root.path(), config);
        learner.on_commit(&haode());
        let empty = Commit {
            segments: Vec::new(),
            context: None,
            joined: None,
        };
        for _ in 0..6 {
            learner.on_commit(&empty);
        }
        learner.persist().unwrap();
        assert!(learner.user_words().is_some(), "persist never rebuilds");
        let epoch = learner.user_words_epoch();
        learner.rebuild_if_pending();
        assert!(learner.user_words().is_none());
        assert_eq!(learner.user_words_epoch(), epoch + 1);
    }

    #[test]
    fn corrupt_files_are_reported_on_open() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(root.path().join("words.tsv"), "garbage\n").unwrap();
        let learner = FileLearner::open(root.path(), LearnerConfig::default());
        assert_eq!(learner.load_report().corrupt_files, ["words.tsv"]);
        assert!(root.path().join("words.tsv.corrupt").exists());
    }
}
```

`crates/lingxi-learning/src/testkit.rs` 先只写测试：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::{FileLearner, LearnerConfig, LoadReport, TableSizes};
    use lingxi_engine::Learner;

    #[test]
    fn sample_tables_load_cleanly() {
        let root = tempfile::tempdir().unwrap();
        write_sample_tables(root.path());
        let learner = FileLearner::open(root.path(), LearnerConfig::default());
        assert_eq!(learner.load_report(), &LoadReport::default());
        assert_eq!(
            learner.table_sizes(),
            TableSizes {
                user_words: 1,
                counts: 3,
                ngrams: 1
            }
        );
        // c(你好) = 10、c(你好, 得) = 10、c(得) = 10、N = 10：P2 = 1，μ 截到 0.5
        assert_eq!(learner.personal_log_prob(&["你好"], "得"), Some((0.0, 0.5)));
        assert!(learner.user_words().is_some());
    }
}
```

`lib.rs` 在 `pub mod learner;` 之后加：

```rust
#[cfg(any(test, feature = "testkit"))]
pub mod testkit;
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-learning`
Expected: 编译失败（`FileLearner`、`write_sample_tables` 未定义）。

- [ ] **Step 3: 写实现**

`learner.rs` 测试模块之前写入：

```rust
//! `FileLearner`（spec §8.3）：`Learner` 的实现。文件 I/O 只在 `open`（加载入口，永不失败）与
//! `persist`（唯一落盘入口）。不读时钟、不起线程；何时落盘由宿主看 `persist_hint` 决定。
use std::path::{Path, PathBuf};

use lingxi_engine::{Commit, Dictionary, LearnError, Learner};

use crate::config::LearnerConfig;
use crate::tables::{TableSizes, Tables};
use crate::tsv::read::{LoadReport, load};
use crate::tsv::write::{render, write_all};

pub struct FileLearner {
    dir: PathBuf,
    config: LearnerConfig,
    tables: Tables,
    report: LoadReport,
    /// 自上次 `persist` 调用起的上屏数。
    since_persist: u32,
}

impl FileLearner {
    /// 加载入口：读 `dir` 下三个 TSV（不存在即空表）；坏行、坏文件、超容量都只记进 `load_report`。
    pub fn open(dir: &Path, config: LearnerConfig) -> FileLearner {
        let (rows, mut report) = load(dir);
        let (tables, dropped) = Tables::from_rows(rows, &config);
        report.dropped_entries = report.dropped_entries.saturating_add(dropped);
        FileLearner {
            dir: dir.to_path_buf(),
            config,
            tables,
            report,
            since_persist: 0,
        }
    }

    /// 加载问题；落盘时写前校验丢弃的条目也累加在 `dropped_entries`。
    pub fn load_report(&self) -> &LoadReport {
        &self.report
    }

    pub fn table_sizes(&self) -> TableSizes {
        self.tables.sizes()
    }

    /// 逻辑 tick（每次 `on_commit` 加一，随数据落盘）。
    pub fn tick(&self) -> u32 {
        self.tables.tick()
    }
}

impl Learner for FileLearner {
    fn user_words(&self) -> Option<&Dictionary> {
        self.tables.user_words()
    }

    fn user_words_epoch(&self) -> u32 {
        self.tables.epoch()
    }

    fn weight(&self, text: &str) -> f32 {
        self.tables.weight(text, &self.config)
    }

    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)> {
        self.tables.personal_log_prob(context, word, &self.config)
    }

    fn on_commit(&mut self, commit: &Commit) {
        self.tables.apply(commit, &self.config);
        self.since_persist = self.since_persist.saturating_add(1);
    }

    fn persist_hint(&self) -> bool {
        self.since_persist >= self.config.persist_every_commits
    }

    /// 标记待重建（不重建）→ 渲染并原子写三个文件 → 写成功才压缩驻留表。失败只返回错误，内存表照旧；
    /// 上屏计数不论成败清零（spec §8.3）。
    fn persist(&mut self) -> Result<(), LearnError> {
        self.since_persist = 0;
        self.tables.mark_pending_rebuild(&self.config);
        let rendered = render(&self.tables.to_rows());
        self.report.dropped_entries = self.report.dropped_entries.saturating_add(rendered.dropped);
        let result = write_all(&self.dir, &rendered);
        if result.is_ok() {
            self.tables.compact_if_bloated();
        }
        result
    }

    fn rebuild_if_pending(&mut self) {
        self.tables.rebuild_if_pending(&self.config);
    }
}
```

`testkit.rs` 测试模块之前写入：

```rust
//! 测试固定件：给 lingxi-cli 的测试写一个小学习目录。只在 `cfg(test)` 或 feature `testkit` 下编译，
//! 不是学习层 API。词条手写，与样例词库 `assets/sample/sample.tsv` 的词对得上。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::Path;

use crate::tsv::{COUNTS_FILE, NGRAM_FILE, WORDS_FILE};

/// 一个用户词「好哒 hao da」（热度 2，可见）。
pub const SAMPLE_WORDS: &str = "# lingxi-learning v1 tick=10\nhao da\t好哒\t3\n";
pub const SAMPLE_COUNTS: &str = "# lingxi-learning v1 tick=10\n好哒\t2\t10\n你好\t4\t10\n得\t4\t10\n";
/// 「你好」之后总是「得」：挂上后 `nihaode` 的首选从「你好的」翻成「你好得」。
pub const SAMPLE_NGRAM: &str = "# lingxi-learning v1 tick=10\n你好\t得\t10\n";

/// 在 `dir`（不存在则建）写三个样例 TSV。
pub fn write_sample_tables(dir: &Path) {
    std::fs::create_dir_all(dir).expect("create learning dir");
    std::fs::write(dir.join(WORDS_FILE), SAMPLE_WORDS).expect("write words.tsv");
    std::fs::write(dir.join(COUNTS_FILE), SAMPLE_COUNTS).expect("write counts.tsv");
    std::fs::write(dir.join(NGRAM_FILE), SAMPLE_NGRAM).expect("write ngram.tsv");
}
```

`lib.rs` 最终为：

```rust
//! 学习层（spec §8，2026-09-24 修订（分期 4））：用户词、热度、个人 n-gram 的内存表，TSV 加载与
//! 原子落盘；`FileLearner` 实现引擎的 `Learner`。文件 I/O 只在 `FileLearner::open` 与 `persist`。
//! 不读时钟、不起线程：时间是逻辑 tick（每次正向上屏加一）。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod config;
pub mod constants;
pub mod counts;
pub mod intern;
pub mod learner;
pub mod ngram;
pub mod tables;
pub mod tsv;
pub mod words;

#[cfg(any(test, feature = "testkit"))]
pub mod testkit;

pub use config::LearnerConfig;
pub use learner::FileLearner;
pub use tables::TableSizes;
pub use tsv::read::LoadReport;
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-learning`
Expected: 全部通过（`learner::tests` 5 条、`testkit::tests` 1 条，以及前面各模块）。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check && cargo check -p lingxi-learning --target aarch64-apple-ios`
Expected: 干净；iOS 目标能编译（学习层只用 std 与 foldhash）。
Run: `awk 'FNR==1{skip=0; prev=""} prev ~ /#\[cfg\(test\)\]/ && /^[[:space:]]*mod tests \{/{skip=1} !skip && /std::fs|File::/{print FILENAME": "FNR} {prev=$0}' crates/lingxi-learning/src/*.rs crates/lingxi-learning/src/*/*.rs`
Expected: 每个文件只在遇到 `#[cfg(test)]` 紧跟 `mod tests {` 的内联测试模块时停止扫描（`#[cfg(test)] mod tests;` 这种外置测试模块声明不停止，其后的非测试代码照扫）；命中只在 `tsv/read.rs`（`open` 经 `load` 调用）与 `tsv/write.rs`（`persist` 经 `write_all` 调用），外加 `testkit.rs`（测试固定件，只在 `cfg(test)` / feature `testkit` 下编译，整文件都是测试工具）——文件 I/O 只在两个入口的调用链上。测试模块里的 `std::fs` 不计。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-learning/src/learner.rs crates/lingxi-learning/src/testkit.rs crates/lingxi-learning/src/lib.rs
git commit -m "feat: FileLearner 实现 Learner：加载永不失败、原子落盘、落盘提示与推迟重建"
```

---

### Task 20: 学习 crate 的属性测试

spec §11.1 分期 4：TSV 往返（proptest）、容量淘汰、热度衰减单调。本任务把它们做成跨模块的属性测试：任意合法行渲染后写盘再加载，逐字段相同；任意上屏序列落盘再打开，各表条目数、权重、个人概率、用户词典都相同；小容量配置下任意上屏序列之后各表都不超限；热度随年龄单调不增。

**Files:**
- Create: `crates/lingxi-learning/tests/properties.rs`

**Interfaces:**
- Consumes: Task 13 的 `counts::decay`；Task 16/17 的 `tsv::write::{render, write_all}`、`tsv::read::load`、行类型；Task 19 的 `FileLearner`、`LearnerConfig`、`LoadReport`；引擎的 `Learner`、`Commit` 等。
- Produces: 无（测试）。

- [ ] **Step 1: 写测试**

```rust
//! 学习层的属性测试（spec §11.1 分期 4）：TSV 往返、落盘再打开等价、容量上限、热度衰减单调。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::{Commit, CommittedSegment, JoinedWord, Learner, SegmentSource};
use lingxi_learning::counts::decay;
use lingxi_learning::tsv::read::load;
use lingxi_learning::tsv::write::{render, write_all};
use lingxi_learning::tsv::{CountRow, NgramRow, Rows, WordRow};
use lingxi_learning::{FileLearner, LearnerConfig, LoadReport};
use proptest::prelude::*;

/// 合法文本：不含空格、制表符、换行（汉字区段与小写字母）。
fn text() -> impl Strategy<Value = String> {
    "[a-z\u{4e00}-\u{4e0f}]{1,4}"
}

/// 音节 id 0..400 都在静态音节表内（表长 414）。
fn syllables() -> impl Strategy<Value = Vec<u16>> {
    prop::collection::vec(0u16..400, 1..=8)
}

fn rows() -> impl Strategy<Value = Rows> {
    let word = (syllables(), text(), any::<u32>()).prop_map(|(syllables, text, tick)| WordRow {
        syllables,
        text,
        tick,
    });
    let count = (text(), 0f32..1.0e6, any::<u32>()).prop_map(|(text, heat, last_tick)| CountRow {
        text,
        heat,
        last_tick,
    });
    let ngram = (prop::collection::vec(text(), 1..=2), text(), 1u32..1000)
        .prop_map(|(context, word, count)| NgramRow { context, word, count });
    (
        any::<u32>(),
        prop::collection::vec(word, 0..8),
        prop::collection::vec(count, 0..8),
        prop::collection::vec(ngram, 0..8),
    )
        .prop_map(|(tick, words, counts, ngrams)| Rows {
            tick,
            words,
            counts,
            ngrams,
        })
}

const VOCAB: [&str; 6] = ["我", "爱", "北京", "你好", "得", "豪的"];

fn segment() -> impl Strategy<Value = CommittedSegment> {
    (0..VOCAB.len(), any::<bool>(), 0u8..4).prop_map(|(i, selected, source)| CommittedSegment {
        text: VOCAB[i].to_string(),
        syllables: Vec::new(),
        source: match source {
            0 => SegmentSource::Raw,
            1 => SegmentSource::Sentence,
            2 => SegmentSource::Completion,
            _ => SegmentSource::Static(0),
        },
        selected,
    })
}

fn commit() -> impl Strategy<Value = Commit> {
    let joined = (0..VOCAB.len(), prop::collection::vec(0u16..400, 1..=4), any::<bool>())
        .prop_map(|(i, syllables, exists)| JoinedWord {
            text: VOCAB[i].to_string(),
            syllables,
            exists,
        });
    (
        prop::collection::vec(segment(), 0..4),
        prop::option::of(0..VOCAB.len()),
        prop::option::of(joined),
    )
        .prop_map(|(segments, context, joined)| Commit {
            segments,
            context: context.map(|i| VOCAB[i].to_string()),
            joined,
        })
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn tsv_round_trips(rows in rows()) {
        let dir = tempfile::tempdir().unwrap();
        let rendered = render(&rows);
        prop_assert_eq!(rendered.dropped, 0);
        write_all(dir.path(), &rendered).unwrap();
        let (loaded, report) = load(dir.path());
        prop_assert_eq!(report, LoadReport::default());
        prop_assert_eq!(loaded, rows);
    }

    #[test]
    fn learner_state_survives_persist_and_reopen(commits in prop::collection::vec(commit(), 0..24)) {
        let dir = tempfile::tempdir().unwrap();
        let config = LearnerConfig::default();
        let mut learner = FileLearner::open(dir.path(), config);
        for commit in &commits {
            learner.on_commit(commit);
        }
        learner.persist().unwrap();
        // 引擎在合成为空时会执行推迟的重建；对齐到这一步再比较用户词典
        learner.rebuild_if_pending();
        let reopened = FileLearner::open(dir.path(), config);
        prop_assert_eq!(reopened.table_sizes(), learner.table_sizes());
        prop_assert_eq!(reopened.tick(), learner.tick());
        for a in VOCAB {
            prop_assert_eq!(reopened.weight(a), learner.weight(a));
            for b in VOCAB {
                prop_assert_eq!(reopened.personal_log_prob(&[a], b), learner.personal_log_prob(&[a], b));
            }
        }
        let texts = |l: &FileLearner| -> Vec<String> {
            l.user_words().map_or_else(Vec::new, |d| d.entries().map(|e| e.text.to_string()).collect())
        };
        prop_assert_eq!(texts(&reopened), texts(&learner));
    }

    #[test]
    fn capacity_is_never_exceeded(commits in prop::collection::vec(commit(), 0..40)) {
        let config = LearnerConfig {
            max_counts: 3,
            max_user_words: 2,
            max_transitions: 4,
            ..LearnerConfig::default()
        };
        let dir = tempfile::tempdir().unwrap();
        let mut learner = FileLearner::open(dir.path(), config);
        for commit in &commits {
            learner.on_commit(commit);
            let sizes = learner.table_sizes();
            prop_assert!(sizes.counts <= 3 && sizes.user_words <= 2 && sizes.ngrams <= 4, "{sizes:?}");
        }
    }

    #[test]
    fn heat_decay_is_monotone_in_age(heat in 0f32..1.0e6, last in 0u32..10_000, a in 0u32..10_000, b in 0u32..10_000) {
        let (t1, t2) = (last + a.min(b), last + a.max(b));
        let early = decay(heat, last, t1, 200.0);
        let late = decay(heat, last, t2, 200.0);
        prop_assert!(late <= early && early <= heat);
        prop_assert!(late >= 0.0);
    }
}
```

- [ ] **Step 2: 跑测试**

Run: `cargo test -p lingxi-learning --test properties`
Expected: 4 passed。若 `learner_state_survives_persist_and_reopen` 失败，先看是不是用户词典的可见集合在落盘前没重建（本测试已在比较前调 `rebuild_if_pending`）；其余失败说明 Task 16–18 的往返有缺陷，回到对应任务修实现，不改本测试的断言。

- [ ] **Step 3: 覆盖率与提交**

Run: `cargo llvm-cov -p lingxi-learning --fail-under-lines 80 2>&1 | tail -3`
Expected: 行覆盖率 ≥ 80%。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 干净。

```bash
git add crates/lingxi-learning/tests/properties.rs
git commit -m "test: 学习层属性测试：TSV 往返、落盘再打开等价、容量上限、热度衰减单调"
```

线 2 到此完成，通知线 1 可以执行 Task 21（合并点）。

---

# 线 1（下）：合并与 CLI、评测、门禁（工作树 `.claude/worktrees/phase-4-learning/`）

### Task 21: 合入线 2（合并点）；`eval --learner <dir> [--learning on|off]`

**合并点**：前提是线 1 的 Task 1–10 与线 2 的 Task 11–20 都已提交。本任务第一步把 `phase-4-learning-l2` 合进 `phase-4-learning`。两条线没有共同修改的文件，合并不应有冲突；若有冲突，说明某条线越界改了对方的文件，停下查明，不要就地手工合并。

spec §11.2：`eval --learner <dir>` 挂载已有学习目录——`with_learner(FileLearner::open(dir, config))`，从不 `persist`；`--learning` 默认 `off`（挂载后 `set_learning(false)`，只读），`on` 时每句末尾的 `Space` 上屏照常调 `on_commit`，但不落盘。报告头部多一行说明学习目录、开关、各表条目数与加载问题。本任务把 `eval/mod.rs` 重构成「准备 → 一遍评测 → 写报告」三段，供 Task 22 的三步学习回归复用。

**Files:**
- Modify: `Cargo.toml:11-16`（根 `[workspace.dependencies]` 加 `lingxi-learning`）
- Modify: `crates/lingxi-cli/Cargo.toml:16-23`（依赖 `lingxi-learning`）
- Modify: `crates/lingxi-cli/src/commands/eval/mod.rs`（整文件替换，含 Task 10 的 `convert`）
- Create: `crates/lingxi-cli/src/commands/eval/learn.rs`
- Modify: `crates/lingxi-cli/src/commands/eval/report.rs:9-19`（`RunInfo` 加 `notes`）、`:64`（渲染 notes）、测试模块
- Create: `crates/lingxi-cli/tests/learning.rs`
- Modify: `Cargo.lock`

**Interfaces:**
- Consumes: 线 2 的 `FileLearner::open`、`load_report`、`table_sizes`、`LearnerConfig`、`TableSizes`、`testkit::write_sample_tables`；线 1 的 `Engine::with_learner`、`set_learning`、Task 10 的上屏键计时。
- Produces（Task 22 复用）：`eval::Options` 新字段 `learner: Option<PathBuf>`、`learning: String`（`on` / `off`）；私有 `struct Setup { config: EngineConfig, cases: Vec<set::Case>, dict_bytes: u64 }`、`struct Pass { stats: Stats, has_lm: bool, elapsed: Duration }`、`fn prepare(&Options) -> Result<Setup, Box<dyn Error>>`、`fn limited(setup: &Setup, limit: Option<usize>) -> impl Iterator<Item = &set::Case>`、`fn evaluate(&Options, &Setup, Option<(Box<dyn Learner>, bool)>) -> Result<Pass, Box<dyn Error>>`、`fn finish(&Options, &Setup, &Pass, notes: &[String], section: &str) -> CommandResult`；`learn::{Mount, mount(dir, learning) -> Mount, Mount::note(&self) -> String, Mount::into_learner(self) -> (Box<dyn Learner>, bool), sizes_text(TableSizes) -> String}`（均 `pub(super)`：与 `eval` 私有的 `Setup` 同一可见范围，不触发 `private_interfaces`）；`RunInfo.notes: &[String]`

- [ ] **Step 1: 合入线 2**

在线 1 工作树里（每条 git 命令单独一次 Bash 调用）：

```bash
git status --short
git merge --no-ff phase-4-learning-l2 -m "chore: 合入学习 crate 线（分期 4 线 2）"
```

Expected: 合并成功、无冲突。然后（先跑内存检查）：

Run: `cargo test --workspace`
Expected: 全绿（两条线各自的测试都在）。

- [ ] **Step 2: 写失败测试**

根 `Cargo.toml` 的 `[workspace.dependencies]` 在 `lingxi-lm = …` 行后加（学习 crate 已随合并进来，CLI 从本任务起引用它）：

```toml
lingxi-learning = { path = "crates/lingxi-learning" }
```

`crates/lingxi-cli/Cargo.toml` 依赖区改为：

```toml
[dependencies]
clap.workspace = true
lingxi-engine.workspace = true
lingxi-learning.workspace = true

[dev-dependencies]
lingxi-dict.workspace = true
lingxi-engine = { workspace = true, features = ["testkit"] }
lingxi-learning = { workspace = true, features = ["testkit"] }
tempfile.workspace = true
```

新建 `crates/lingxi-cli/tests/learning.rs`：

```rust
//! 学习层的命令行接线（spec §11.2，分期 4）：`--learner` 挂载、`--learn` 三步学习回归、
//! `synth-learning` 合成表。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

const FILES: [&str; 3] = ["words.tsv", "counts.tsv", "ngram.tsv"];

fn lingxi(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args(args)
        .output()
        .unwrap()
}

fn stdout(output: &Output) -> String {
    String::from_utf8(output.stdout.clone()).unwrap()
}

fn stderr(output: &Output) -> String {
    String::from_utf8_lossy(&output.stderr).into_owned()
}

fn sample_lm(dir: &Path) -> String {
    lingxi_engine::testkit::write_sample_lx(dir)
        .to_str()
        .unwrap()
        .to_string()
}

fn write(dir: &Path, name: &str, body: &str) -> String {
    let path = dir.join(name);
    std::fs::write(&path, body).unwrap();
    path.to_str().unwrap().to_string()
}

fn snapshot(dir: &Path) -> Vec<Vec<u8>> {
    FILES
        .iter()
        .map(|name| std::fs::read(dir.join(name)).unwrap())
        .collect()
}

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(name)
}

#[test]
fn a_mounted_learner_flips_a_sentence_and_never_writes() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let learn_dir = tmp.path().join("learn");
    lingxi_learning::testkit::write_sample_tables(&learn_dir);
    let before = snapshot(&learn_dir);
    let learn = learn_dir.to_str().unwrap();
    let set = write(tmp.path(), "set.tsv", "# 学习挂载\n你好得\tnihaode\tnihcde\n");
    let off = lingxi(&["eval", "--set", &set, "--dict", &lx]);
    assert!(stdout(&off).contains("top1 0.00% (0/1)"), "{}", stdout(&off));
    let report = tmp.path().join("r.md");
    let on = lingxi(&[
        "eval", "--set", &set, "--dict", &lx, "--learner", learn, "--report",
        report.to_str().unwrap(),
    ]);
    assert!(on.status.success(), "{}", stderr(&on));
    // 固定件的个人二元「你好 → 得」把首选从「你好的」翻成「你好得」
    assert!(stdout(&on).contains("top1 100.00% (1/1)"), "{}", stdout(&on));
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("learning off"), "{md}");
    assert!(md.contains("用户词 1、计数 3、n-gram 1"), "{md}");
    assert!(md.contains("跳过 0 行、丢弃 0 条、损坏文件 []"), "{md}");
    let learning_on = lingxi(&[
        "eval", "--set", &set, "--dict", &lx, "--learner", learn, "--learning", "on",
    ]);
    assert!(learning_on.status.success(), "{}", stderr(&learning_on));
    assert!(stdout(&learning_on).contains("top1 100.00% (1/1)"));
    assert_eq!(snapshot(&learn_dir), before, "the mount never persists");
}

#[test]
fn a_corrupt_learning_file_is_reported_and_quarantined() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let learn_dir = tmp.path().join("learn");
    std::fs::create_dir_all(&learn_dir).unwrap();
    write(&learn_dir, "words.tsv", "garbage\n");
    let report = tmp.path().join("r.md");
    let set = fixture("tests/fixtures/eval-sample.tsv");
    let out = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learner",
        learn_dir.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(out.status.success(), "{}", stderr(&out));
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("损坏文件 [words.tsv]"), "{md}");
    assert!(learn_dir.join("words.tsv.corrupt").exists());
}

#[test]
fn the_learning_flag_only_takes_on_or_off() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let set = fixture("tests/fixtures/eval-sample.tsv");
    let out = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learner",
        tmp.path().to_str().unwrap(),
        "--learning",
        "maybe",
    ]);
    assert!(!out.status.success());
    assert!(stderr(&out).contains("maybe"), "{}", stderr(&out));
}
```

`report.rs` 测试模块加（头部加 `use std::path::Path;` 若尚未引入——模块顶部已 `use std::path::Path;`，测试里 `use super::*;` 即可）：

```rust
    #[test]
    fn notes_follow_the_config_line() {
        let config = EngineConfig::default();
        let notes = vec!["learner: `x`".to_string()];
        let info = RunInfo {
            set: Path::new("s.tsv"),
            lines: 0,
            dict: Path::new("d.lx"),
            dict_bytes: 0,
            scheme: "quanpin",
            tunes: &[],
            config: &config,
            has_lm: true,
            elapsed: Duration::ZERO,
            notes: &notes,
        };
        let md = render(&info, &Stats::default());
        assert!(md.contains("\n- learner: `x`\n- build: "), "{md}");
    }
```

- [ ] **Step 3: 跑测试确认失败**

Run: `cargo test -p lingxi-cli --test learning`
Expected: 失败（`--learner` 是未知参数，clap 报错）；`cargo test -p lingxi-cli` 编译失败（`RunInfo` 没有 `notes`）。

- [ ] **Step 4: 写实现**

`crates/lingxi-cli/src/commands/eval/report.rs`：`RunInfo` 在 `pub elapsed: Duration,` 之后加

```rust
    /// 头部附加说明（学习目录挂载等），每条一行，出现在 config 行之后。
    pub notes: &'a [String],
```

`render_header` 里 `out.push_str(&format!("- config: {}\n", config_line(info.config)));` 之后加：

```rust
    for note in info.notes {
        out.push_str(&format!("- {note}\n"));
    }
```

`crates/lingxi-cli/src/commands/eval/mod.rs` 整文件替换为：

```rust
//! `lingxi eval`：每句冷启动、逐键喂引擎并计时，末帧首选与参考比对，句末 Space 另计上屏键延迟，
//! 输出 markdown 报告。`--learner` 挂载已有学习目录（从不落盘）；学习相关的接线在 learn.rs。
mod learn;
mod metrics;
mod report;
mod set;

use std::path::PathBuf;
use std::time::{Duration, Instant};

use clap::Args;
use lingxi_engine::{Base, Engine, EngineConfig, Frame, InputScheme, KeyEvent, Learner};

use super::CommandResult;
use crate::tune;
use metrics::Stats;
use report::RunInfo;

#[derive(Args)]
pub struct Options {
    /// 三或四列 TSV：句子、全拼按键、小鹤按键[、扰动位置（不评分）]；# 行跳过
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
    /// 挂载已有学习目录（spec §11.2）：从不落盘
    #[arg(long)]
    pub learner: Option<PathBuf>,
    /// 挂载后的学习开关：off（默认，只读）或 on（每句末 Space 照常回调 on_commit，但不落盘）
    #[arg(long, default_value = "off", value_parser = ["on", "off"])]
    pub learning: String,
}

/// 与学习层无关、各遍评测共用的输入。
struct Setup {
    config: EngineConfig,
    cases: Vec<set::Case>,
    dict_bytes: u64,
}

/// 一遍评测的结果。
struct Pass {
    stats: Stats,
    has_lm: bool,
    elapsed: Duration,
}

pub fn run(options: &Options) -> CommandResult {
    let setup = prepare(options)?;
    let mount = options
        .learner
        .as_deref()
        .map(|dir| learn::mount(dir, options.learning == "on"));
    let notes: Vec<String> = mount.iter().map(learn::Mount::note).collect();
    let pass = evaluate(options, &setup, mount.map(learn::Mount::into_learner))?;
    finish(options, &setup, &pass, &notes, "")
}

fn prepare(options: &Options) -> Result<Setup, Box<dyn std::error::Error>> {
    let scheme = InputScheme::by_name(&options.scheme)
        .ok_or_else(|| format!("unknown scheme `{}`; use quanpin or xiaohe", options.scheme))?;
    let config = tune::apply(EngineConfig::new(scheme), &options.tunes)?;
    let src = std::fs::read_to_string(&options.set)?;
    let cases = set::parse_set(&src, &options.scheme)?;
    let dict_bytes = std::fs::metadata(&options.dict)?.len();
    Ok(Setup {
        config,
        cases,
        dict_bytes,
    })
}

/// 按 `--limit` 截取的用例；超过 max_keys 的由调用方跳过（评测计数、教学直接略过）。
fn limited(setup: &Setup, limit: Option<usize>) -> impl Iterator<Item = &set::Case> {
    setup.cases.iter().take(limit.unwrap_or(usize::MAX))
}

/// 一遍评测；`learner` 为 (学习层, 学习开关)。
fn evaluate(
    options: &Options,
    setup: &Setup,
    learner: Option<(Box<dyn Learner>, bool)>,
) -> Result<Pass, Box<dyn std::error::Error>> {
    let base = Base::open(&options.dict)?;
    let has_lm = base.lm.is_some();
    let mut engine = Engine::new(base, setup.config);
    if let Some((learner, learning)) = learner {
        engine = engine.with_learner(learner);
        engine.set_learning(learning);
    }
    let mut stats = Stats::default();
    let started = Instant::now();
    for case in limited(setup, options.limit) {
        if case.keys.len() > setup.config.max_keys {
            stats.skipped += 1;
            continue;
        }
        let hypothesis = convert(&mut engine, &case.keys, &mut stats);
        stats.record(case.line, &case.sentence, &hypothesis);
    }
    Ok(Pass {
        stats,
        has_lm,
        elapsed: started.elapsed(),
    })
}

/// 写报告（`section` 追加在末尾）并打印摘要。
fn finish(
    options: &Options,
    setup: &Setup,
    pass: &Pass,
    notes: &[String],
    section: &str,
) -> CommandResult {
    let info = RunInfo {
        set: &options.set,
        lines: setup.cases.len(),
        dict: &options.dict,
        dict_bytes: setup.dict_bytes,
        scheme: &options.scheme,
        tunes: &options.tunes,
        config: &setup.config,
        has_lm: pass.has_lm,
        elapsed: pass.elapsed,
        notes,
    };
    if let Some(path) = &options.report {
        if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::write(path, report::render(&info, &pass.stats) + section)?;
    }
    println!(
        "{}",
        report::summary(&pass.stats, setup.config.max_keys, pass.elapsed)
    );
    Ok(())
}

/// 冷启动后逐键喂入并记录每键延迟；末帧覆盖全部键的首选文本为假设，没有则空串。之后另发一个
/// `Space` 并单独计时（上屏键，spec §11.2）：挂了学习层且学习开启时它照常回调 `on_commit`。
fn convert(engine: &mut Engine, keys: &str, stats: &mut Stats) -> String {
    engine.reset();
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        let t0 = Instant::now();
        frame = engine.handle(KeyEvent::Char(key));
        stats.latencies_us.push(micros(t0));
    }
    stats.keys += keys.len();
    let hypothesis = frame
        .candidates
        .first()
        .filter(|c| usize::from(c.key_span) == keys.len())
        .map(|c| engine.resolve(&c.text).to_string())
        .unwrap_or_default();
    let t0 = Instant::now();
    engine.handle(KeyEvent::Space);
    stats.commit_latencies_us.push(micros(t0));
    hypothesis
}

fn micros(t0: Instant) -> u32 {
    t0.elapsed().as_micros().min(u128::from(u32::MAX)) as u32
}
```

新建 `crates/lingxi-cli/src/commands/eval/learn.rs`：

```rust
//! 学习层的评测接线（spec §11.2）：`--learner` 挂载已有目录（从不落盘）。`--learn` 的三步学习回归
//! 在 Task 22 加入本文件。
use std::path::{Path, PathBuf};

use lingxi_engine::Learner;
use lingxi_learning::{FileLearner, LearnerConfig, TableSizes};

/// 挂载的学习目录。
pub(super) struct Mount {
    dir: PathBuf,
    learner: FileLearner,
    learning: bool,
}

pub(super) fn mount(dir: &Path, learning: bool) -> Mount {
    Mount {
        dir: dir.to_path_buf(),
        learner: FileLearner::open(dir, LearnerConfig::default()),
        learning,
    }
}

impl Mount {
    /// 报告头部的一行：目录、学习开关、各表条目数与加载问题。
    pub fn note(&self) -> String {
        let report = self.learner.load_report();
        format!(
            "learner: `{}`（learning {}；{}；加载：跳过 {} 行、丢弃 {} 条、损坏文件 [{}]）",
            self.dir.display(),
            if self.learning { "on" } else { "off" },
            sizes_text(self.learner.table_sizes()),
            report.skipped_lines,
            report.dropped_entries,
            report.corrupt_files.join(", ")
        )
    }

    pub fn into_learner(self) -> (Box<dyn Learner>, bool) {
        let learner: Box<dyn Learner> = Box::new(self.learner);
        (learner, self.learning)
    }
}

pub(super) fn sizes_text(sizes: TableSizes) -> String {
    format!(
        "用户词 {}、计数 {}、n-gram {}",
        sizes.user_words, sizes.counts, sizes.ngrams
    )
}
```

- [ ] **Step 5: 跑测试确认通过**

Run: `cargo test -p lingxi-cli`
Expected: 全部通过（`tests/cli.rs` 不变、`tests/learning.rs` 3 条、`report::tests::notes_follow_the_config_line`）。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 干净。

- [ ] **Step 6: 提交**

```bash
git status --short
git add Cargo.toml Cargo.lock crates/lingxi-cli/Cargo.toml crates/lingxi-cli/src/commands crates/lingxi-cli/tests/learning.rs
git commit -m "feat: 评测挂载学习目录（--learner、--learning on|off），报告写学习表概况"
```

---

### Task 22: `eval --learn <dir>` 三步学习回归

spec §11.2（裁决 R8）：(1) 第一遍冷评，不挂 learner；(2) 用独立的 `FileLearner::open(dir, 默认 LearnerConfig)`，把每句参考文本按 base 词库最长匹配切段，构造 `Commit`（段 `selected = true`，`syllables` 取 `key_of`，`joined` 按 §8.1 同一规则由 CLI 经 `Lexicon` 填）逐句喂给 `on_commit`（教师强制），全部喂完后 `persist()`；(3) 第二遍以 `with_learner(FileLearner::open(dir, config))` 且 `set_learning(false)` 评同一集合。报告字段：两遍字准确率、差值、学习目录里各表的条目数。细节（spec 未定，见文末「spec 待澄清」）：最长匹配每步最多 `MAX_SYLLABLES`（8）个字；同一文本有多个读音槽时取一元最高的那个（它的 `key_of` 作规范键）；词库里查不到的字成一段 `Raw`（于是该句不建词）；教学用例与评测同一截取（`--limit`，跳过超过 `max_keys` 的句子）；每句 `context = None`（与评测每句 `reset()` 一致）。`--learn` 与 `--learner` 互斥。`<dir>` 已有数据时在其上继续学——门槛验证要用空目录（Task 25 先删）。

**Files:**
- Modify: `crates/lingxi-cli/src/commands/eval/mod.rs`（`Options` 加 `learn`；`run` 开头分派）
- Modify: `crates/lingxi-cli/src/commands/eval/learn.rs`（加 `run`、`teach`、`text_index`、`segment` 与单元测试）
- Modify: `crates/lingxi-cli/src/commands/eval/report.rs`（加 `learn_section`、`learn_summary` 与测试）
- Modify: `crates/lingxi-cli/tests/learning.rs`（加用例）

**Interfaces:**
- Consumes: Task 21 的 `Setup`、`evaluate`、`finish`、`limited`、`sizes_text`；引擎的 `joined_word`、`Lexicon`、`Commit`、`CommittedSegment`、`SegmentSource`、`Dictionary`、`WordId`、`MAX_SYLLABLES`；线 2 的 `FileLearner::persist`（经 `Learner`）。
- Produces: `eval --learn <dir>`；`report::learn_section(first: &Stats, second: &Stats, taught: usize, sizes: &str) -> String`、`report::learn_summary(first: &Stats, second: &Stats, sizes: &str) -> String`（`learn: first …; second …; delta ±x.xxpp; 用户词 …`）

- [ ] **Step 1: 写失败测试**

`crates/lingxi-cli/tests/learning.rs` 末尾加：

```rust
#[test]
fn learn_runs_three_steps_and_writes_the_tables() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let learn_dir = tmp.path().join("learn");
    let report = tmp.path().join("r.md");
    let set = fixture("tests/fixtures/eval-sample.tsv");
    let out = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learn",
        learn_dir.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(out.status.success(), "{}", stderr(&out));
    assert!(
        stdout(&out).contains("learn: first 90.00% (9/10); second "),
        "{}",
        stdout(&out)
    );
    for name in FILES {
        assert!(learn_dir.join(name).exists(), "{name}");
    }
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("## 学习回归（--learn）"), "{md}");
    assert!(md.contains("| 第一遍字准确率（冷评，无学习层） | 90.00% (9/10) |"), "{md}");
    assert!(md.contains("| 教学句数 | 4 |"), "{md}");
    // 好的 / 你好 各一段；你好的、你好得 各切成两段并建出两个用户词；两条二元
    assert!(md.contains("| 学习目录 | 用户词 2、计数 6、n-gram 2 |"), "{md}");
    let both = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learn",
        learn_dir.to_str().unwrap(),
        "--learner",
        learn_dir.to_str().unwrap(),
    ]);
    assert!(!both.status.success(), "--learn and --learner conflict");
}
```

`learn.rs` 末尾加单元测试：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_engine::syllable_id;
    use lingxi_engine::testkit::sample_dictionary;

    #[test]
    fn longest_match_prefers_long_words_and_marks_unknown_chars_raw() {
        let dict = sample_dictionary();
        let index = text_index(&dict);
        let segments = segment("中华人民共和国你好x", &index, &dict);
        let texts: Vec<&str> = segments.iter().map(|s| s.text.as_str()).collect();
        assert_eq!(texts, ["中华人民共和国", "你好", "x"]);
        assert!(segments.iter().all(|s| s.selected));
        assert!(matches!(segments[1].source, SegmentSource::Static(_)));
        assert_eq!(segments[2].source, SegmentSource::Raw);
        assert!(segments[2].syllables.is_empty());
        assert_eq!(
            segments[1].syllables,
            [syllable_id("ni").unwrap(), syllable_id("hao").unwrap()]
        );
    }

    #[test]
    fn a_text_with_several_readings_takes_the_likeliest_slot() {
        let dict = sample_dictionary();
        let index = text_index(&dict);
        // 样例里「行」有 xing 4000 与 hang 800 两个槽
        let segments = segment("行", &index, &dict);
        assert_eq!(segments[0].syllables, [syllable_id("xing").unwrap()]);
    }
}
```

`report.rs` 测试模块加：

```rust
    #[test]
    fn learn_section_and_summary_report_both_passes() {
        let mut first = Stats::default();
        first.record(1, "你好得", "你好的");
        let mut second = Stats::default();
        second.record(1, "你好得", "你好得");
        let section = learn_section(&first, &second, 1, "用户词 1、计数 2、n-gram 3");
        assert!(section.contains("| 第一遍字准确率（冷评，无学习层） | 66.67% (2/3) |"), "{section}");
        assert!(section.contains("| 第二遍字准确率（挂载学习目录，只读） | 100.00% (3/3) |"), "{section}");
        assert!(section.contains("| 差值 | +33.33 pp |"), "{section}");
        assert!(section.contains("| 学习目录 | 用户词 1、计数 2、n-gram 3 |"), "{section}");
        let line = learn_summary(&first, &second, "用户词 1、计数 2、n-gram 3");
        assert_eq!(
            line,
            "learn: first 66.67% (2/3); second 100.00% (3/3); delta +33.33pp; 用户词 1、计数 2、n-gram 3"
        );
    }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-cli`
Expected: 编译失败（`segment`、`text_index`、`learn_section` 未定义）；补上后 `tests/learning.rs` 的新用例失败（`--learn` 未知）。

- [ ] **Step 3: 写实现**

`mod.rs` 的 `Options` 在 `learner` 字段之前加：

```rust
    /// 学习回归（spec §11.2）：冷评 → 按参考文本教学习层并落盘到此目录 → 挂载只读再评
    #[arg(long, conflicts_with = "learner")]
    pub learn: Option<PathBuf>,
```

`run` 在 `let setup = prepare(options)?;` 之后加：

```rust
    if let Some(dir) = &options.learn {
        return learn::run(options, &setup, dir);
    }
```

`learn.rs` 的 use 区改为：

```rust
use std::collections::HashMap;
use std::path::{Path, PathBuf};

use lingxi_engine::{
    Base, Commit, CommittedSegment, Dictionary, Learner, Lexicon, MAX_SYLLABLES, SegmentSource,
    WordId, joined_word,
};
use lingxi_learning::{FileLearner, LearnerConfig, TableSizes};

use super::{Options, Setup, evaluate, finish, limited, report};
use crate::commands::CommandResult;
```

模块注释改为「学习层的评测接线（spec §11.2）：`--learner` 挂载已有目录（从不落盘）；`--learn` 三步学习回归（冷评 → 教师强制教学并落盘 → 挂载只读再评）。」；在 `sizes_text` 之后加：

```rust
/// `--learn` 三步（spec §11.2，裁决 R8）。
pub(super) fn run(options: &Options, setup: &Setup, dir: &Path) -> CommandResult {
    let first = evaluate(options, setup, None)?;
    let taught = teach(options, setup, dir)?;
    let learner = FileLearner::open(dir, LearnerConfig::default());
    let sizes = sizes_text(learner.table_sizes());
    let boxed: Box<dyn Learner> = Box::new(learner);
    let second = evaluate(options, setup, Some((boxed, false)))?;
    let section = report::learn_section(&first.stats, &second.stats, taught, &sizes);
    let notes = vec![format!(
        "learn: `{}`（第一遍冷评；第二遍挂载学习目录、学习关闭；本报告的指标是第二遍）",
        dir.display()
    )];
    finish(options, setup, &second, &notes, &section)?;
    println!(
        "{}",
        report::learn_summary(&first.stats, &second.stats, &sizes)
    );
    Ok(())
}

/// 教学（教师强制）：每句参考文本按 base 词库最长匹配切段、全部当显式点选，`joined` 按引擎同一规则
/// 经 `Lexicon`（base + 正在长出来的用户词典）填，逐句喂 `on_commit`；最后落盘。返回教学句数。
fn teach(options: &Options, setup: &Setup, dir: &Path) -> Result<usize, Box<dyn std::error::Error>> {
    let base = Base::open(&options.dict)?;
    let index = text_index(&base.dict);
    let mut learner = FileLearner::open(dir, LearnerConfig::default());
    let mut taught = 0;
    let max_keys = setup.config.max_keys;
    for case in limited(setup, options.limit).filter(|c| c.keys.len() <= max_keys) {
        let segments = segment(&case.sentence, &index, &base.dict);
        let joined = joined_word(&segments, &Lexicon::new(&base.dict, learner.user_words()));
        learner.on_commit(&Commit {
            segments,
            context: None,
            joined,
        });
        taught += 1;
    }
    learner.persist()?;
    Ok(taught)
}

/// 文本 → (一元最高的槽 id, 它的一元)；多读音文本取最可能的读音。
fn text_index(dict: &Dictionary) -> HashMap<&str, (WordId, f32)> {
    let mut index: HashMap<&str, (WordId, f32)> = HashMap::new();
    for entry in dict.entries() {
        let slot = index.entry(entry.text).or_insert((entry.id, entry.logp));
        if entry.logp > slot.1 {
            *slot = (entry.id, entry.logp);
        }
    }
    index
}

/// 最长匹配：从左到右，每个位置取词库里最长（≤ `MAX_SYLLABLES` 字）的词；一个字也查不到时成一段
/// `Raw`。每段都是显式点选，音节取 `key_of` 规范键。
fn segment(
    sentence: &str,
    index: &HashMap<&str, (WordId, f32)>,
    dict: &Dictionary,
) -> Vec<CommittedSegment> {
    let starts: Vec<usize> = sentence
        .char_indices()
        .map(|(offset, _)| offset)
        .chain(std::iter::once(sentence.len()))
        .collect();
    let chars = starts.len() - 1;
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars {
        let longest = (1..=MAX_SYLLABLES.min(chars - i)).rev().find_map(|n| {
            let text = sentence.get(starts[i]..starts[i + n])?;
            index.get(text).map(|&(id, _)| (n, text, id))
        });
        let (width, segment) = match longest {
            Some((n, text, id)) => (
                n,
                CommittedSegment {
                    text: text.to_string(),
                    syllables: dict.key_of(id).unwrap_or_default(),
                    source: SegmentSource::Static(id),
                    selected: true,
                },
            ),
            None => (
                1,
                CommittedSegment {
                    text: sentence.get(starts[i]..starts[i + 1]).unwrap_or("").to_string(),
                    syllables: Vec::new(),
                    source: SegmentSource::Raw,
                    selected: true,
                },
            ),
        };
        out.push(segment);
        i += width;
    }
    out
}
```

`report.rs` 在 `summary` 之后加：

```rust
/// `--learn` 的报告段（spec §11.2）：两遍字准确率、差值、教学句数、学习目录各表条目数。
pub fn learn_section(first: &Stats, second: &Stats, taught: usize, sizes: &str) -> String {
    format!(
        "\n## 学习回归（--learn）\n\n| 指标 | 值 |\n|---|---:|\n| 第一遍字准确率（冷评，无学习层） | {} |\n| 第二遍字准确率（挂载学习目录，只读） | {} |\n| 差值 | {:+.2} pp |\n| 教学句数 | {taught} |\n| 学习目录 | {sizes} |\n",
        pct(first.matched, first.ref_chars),
        pct(second.matched, second.ref_chars),
        delta_pp(first, second)
    )
}

pub fn learn_summary(first: &Stats, second: &Stats, sizes: &str) -> String {
    format!(
        "learn: first {}; second {}; delta {:+.2}pp; {sizes}",
        pct(first.matched, first.ref_chars),
        pct(second.matched, second.ref_chars),
        delta_pp(first, second)
    )
}

fn delta_pp(first: &Stats, second: &Stats) -> f64 {
    100.0 * (ratio(second.matched, second.ref_chars) - ratio(first.matched, first.ref_chars))
}

fn ratio(num: usize, den: usize) -> f64 {
    if den == 0 {
        0.0
    } else {
        num as f64 / den as f64
    }
}
```

（`learn.rs` 里 `use super::report;`：`report` 是 `eval` 的私有子模块，同级的 `learn` 可以访问；`learn_section` / `learn_summary` 是 `pub fn`。）

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-cli`
Expected: 全部通过。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 干净。

- [ ] **Step 5: 提交**

```bash
git status --short
git add crates/lingxi-cli/src/commands crates/lingxi-cli/tests/learning.rs
git commit -m "feat: 评测 --learn 三步学习回归：冷评、教师强制教学并落盘、挂载只读再评"
```

---

### Task 23: `lingxi synth-learning` 满容量合成学习表

spec §11.2（复审）：`synth-learning <dir> --words 20000 --counts 50000 --transitions 100000 --seed <n>`，`lingxi-cli` 新子命令、离线开发工具，生成门槛 4 用的满容量合成学习表——在 `<dir>` 写三个 TSV（格式同 §8.3，行格式函数复用 `lingxi_learning::tsv::write`）；用户词、计数文本与音节从 base.lx 抽样（`--dict <lx>`），转移随机；同 seed 同输入输出相同。构造（spec 未定，见文末「spec 待澄清」）：用户词 = 两个 ≤ 4 字的 base 词拼接（≤ 8 音节，文本去重）；计数 = 全部用户词文本在前（热度 2.0，保证用户词全部可见）+ 抽样的 base 词文本（热度 2.0）；转移 = 计数文本之间随机成对的二元（去重，次数 1–9）；tick 1000。伪随机数手写 SplitMix64（不引依赖）；词库太小时每类最多尝试 20 倍次数后停下，输出实际条数，不死循环。

**Files:**
- Create: `crates/lingxi-cli/src/commands/synth.rs`
- Modify: `crates/lingxi-cli/src/commands/mod.rs:1-2`（加 `pub mod synth;`）
- Modify: `crates/lingxi-cli/src/main.rs:20-58`（子命令与分派）
- Modify: `crates/lingxi-cli/tests/learning.rs`（加用例）

**Interfaces:**
- Consumes: Task 16 的 `tsv::{header, WORDS_FILE, COUNTS_FILE, NGRAM_FILE}`、`tsv::write::{word_line, count_line, ngram_line}`；Task 19 的 `FileLearner`（测试）；引擎的 `Base`、`Dictionary`、`MAX_SYLLABLES`。
- Produces: 子命令 `lingxi synth-learning <DIR> --dict <PATH> [--words N] [--counts N] [--transitions N] [--seed N]`；标准输出一行 `synth-learning: words {} counts {} transitions {} → {dir}`。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-cli/tests/learning.rs` 头部加 `use lingxi_learning::{FileLearner, LearnerConfig, LoadReport, TableSizes};` 与 `use lingxi_engine::Learner;`，末尾加：

```rust
#[test]
fn synth_learning_is_deterministic_and_loads_cleanly() {
    let tmp = tempfile::tempdir().unwrap();
    let dict = fixture("../../assets/sample/sample.tsv");
    let run = |name: &str, seed: &str| {
        let dir = tmp.path().join(name);
        let out = lingxi(&[
            "synth-learning",
            dir.to_str().unwrap(),
            "--dict",
            dict.to_str().unwrap(),
            "--words",
            "5",
            "--counts",
            "20",
            "--transitions",
            "30",
            "--seed",
            seed,
        ]);
        assert!(out.status.success(), "{}", stderr(&out));
        assert!(
            stdout(&out).contains("synth-learning: words 5 counts 20 transitions 30"),
            "{}",
            stdout(&out)
        );
        dir
    };
    let a = run("a", "7");
    let b = run("b", "7");
    let c = run("c", "8");
    assert_eq!(snapshot(&a), snapshot(&b), "same seed, same bytes");
    assert_ne!(snapshot(&a), snapshot(&c), "another seed, other tables");
    let learner = FileLearner::open(&a, LearnerConfig::default());
    assert_eq!(learner.load_report(), &LoadReport::default());
    assert_eq!(
        learner.table_sizes(),
        TableSizes {
            user_words: 5,
            counts: 20,
            ngrams: 30
        }
    );
    assert!(learner.user_words().is_some(), "every synthetic user word is visible");
    assert!(stdout(&lingxi(&["--help"])).contains("synth-learning"));
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cargo test -p lingxi-cli --test learning -- synth`
Expected: FAIL（`synth-learning` 不是已知子命令）。

- [ ] **Step 3: 写实现**

`crates/lingxi-cli/src/commands/synth.rs`：

```rust
//! `lingxi synth-learning`（spec §11.2）：生成满容量合成学习表，供分期 4 门槛 4 的延迟评测。离线开发
//! 工具。用户词 = 两个 ≤ 4 字的 base 词拼接（≤ 8 音节）；计数 = 全部用户词文本 + 抽样的 base 词文本；
//! 转移 = 计数文本之间随机成对的二元。同 seed、同词库输出逐字节相同（SplitMix64，手写，不引依赖）。
use std::collections::HashSet;
use std::path::{Path, PathBuf};

use clap::Args;
use lingxi_engine::{Base, Dictionary, MAX_SYLLABLES};
use lingxi_learning::tsv::write::{count_line, ngram_line, word_line};
use lingxi_learning::tsv::{COUNTS_FILE, NGRAM_FILE, WORDS_FILE, header};

use super::CommandResult;

/// 合成表的逻辑 tick；热度取它时全部条目都远高于隐藏阈（0.05），用户词全部可见。
const SYNTH_TICK: u32 = 1000;
const SYNTH_HEAT: f32 = 2.0;
/// 拼用户词的单个 base 词最多几个字（两个拼起来 ≤ 8 字）。
const MAX_PART_CHARS: usize = 4;
/// 每要一条最多尝试几次：词库太小时提前停下，不死循环。
const ATTEMPTS_PER_ITEM: usize = 20;
/// 合成二元的次数取 1..=该值。
const MAX_NGRAM_COUNT: u64 = 9;

#[derive(Args)]
pub struct Options {
    /// 输出目录：写 words.tsv、counts.tsv、ngram.tsv（已有同名文件会被覆盖）
    pub dir: PathBuf,
    /// 抽样用的词库（.lx；.tsv 也可）
    #[arg(long)]
    pub dict: PathBuf,
    /// 用户词条数
    #[arg(long, default_value_t = 20_000)]
    pub words: usize,
    /// 计数表条数（含全部用户词文本）
    #[arg(long, default_value_t = 50_000)]
    pub counts: usize,
    /// 个人二元条数
    #[arg(long, default_value_t = 100_000)]
    pub transitions: usize,
    #[arg(long, default_value_t = 1)]
    pub seed: u64,
}

pub fn run(options: &Options) -> CommandResult {
    let base = Base::open(&options.dict)?;
    if base.dict.is_empty() {
        return Err("dictionary is empty".into());
    }
    let mut rng = SplitMix64(options.seed);
    let words = user_words(&base.dict, options.words, &mut rng);
    let texts = count_texts(&base.dict, &words, options.counts, &mut rng);
    let pairs = transitions(texts.len(), options.transitions, &mut rng);
    write_tables(&options.dir, &words, &texts, &pairs)?;
    println!(
        "synth-learning: words {} counts {} transitions {} → {}",
        words.len(),
        texts.len(),
        pairs.len(),
        options.dir.display()
    );
    Ok(())
}

/// SplitMix64：确定性、够均匀，手写几行，不引随机数库。
struct SplitMix64(u64);

impl SplitMix64 {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    /// `0..n` 里的一个数；调用方保证 `n > 0`。
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }
}

/// (文本, 规范音节)。
type Word = (String, Vec<u16>);

fn random_word(dict: &Dictionary, rng: &mut SplitMix64) -> Option<Word> {
    let id = u32::try_from(rng.below(dict.len())).ok()?;
    let text = dict.text(id)?;
    if text.chars().count() > MAX_PART_CHARS {
        return None;
    }
    Some((text.to_string(), dict.key_of(id).unwrap_or_default()))
}

fn user_words(dict: &Dictionary, n: usize, rng: &mut SplitMix64) -> Vec<Word> {
    let mut seen: HashSet<String> = HashSet::new();
    let mut out = Vec::new();
    for _ in 0..n.saturating_mul(ATTEMPTS_PER_ITEM) {
        if out.len() >= n {
            break;
        }
        let (Some(a), Some(b)) = (random_word(dict, rng), random_word(dict, rng)) else {
            continue;
        };
        let text = a.0 + &b.0;
        let syllables = [a.1, b.1].concat();
        if syllables.is_empty() || syllables.len() > MAX_SYLLABLES || !seen.insert(text.clone()) {
            continue;
        }
        out.push((text, syllables));
    }
    out
}

/// 全部用户词文本在前，再补抽样的 base 词文本，去重到 `n` 条。
fn count_texts(dict: &Dictionary, words: &[Word], n: usize, rng: &mut SplitMix64) -> Vec<String> {
    let mut seen: HashSet<String> = HashSet::new();
    let mut out = Vec::new();
    for (text, _) in words.iter().take(n) {
        if seen.insert(text.clone()) {
            out.push(text.clone());
        }
    }
    for _ in 0..n.saturating_mul(ATTEMPTS_PER_ITEM) {
        if out.len() >= n {
            break;
        }
        let Some(text) = u32::try_from(rng.below(dict.len()))
            .ok()
            .and_then(|id| dict.text(id))
        else {
            continue;
        };
        if seen.insert(text.to_string()) {
            out.push(text.to_string());
        }
    }
    out
}

/// 计数文本下标之间随机成对（去重），次数 1..=MAX_NGRAM_COUNT。
fn transitions(texts: usize, n: usize, rng: &mut SplitMix64) -> Vec<(usize, usize, u32)> {
    if texts == 0 {
        return Vec::new();
    }
    let mut seen: HashSet<(usize, usize)> = HashSet::new();
    let mut out = Vec::new();
    for _ in 0..n.saturating_mul(ATTEMPTS_PER_ITEM) {
        if out.len() >= n {
            break;
        }
        let pair = (rng.below(texts), rng.below(texts));
        if !seen.insert(pair) {
            continue;
        }
        let count = 1 + (rng.next() % MAX_NGRAM_COUNT) as u32;
        out.push((pair.0, pair.1, count));
    }
    out
}

fn write_tables(
    dir: &Path,
    words: &[Word],
    texts: &[String],
    pairs: &[(usize, usize, u32)],
) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)?;
    let mut w = header(SYNTH_TICK);
    for (text, syllables) in words {
        w.extend(word_line(syllables, text, SYNTH_TICK));
    }
    let mut c = header(SYNTH_TICK);
    for text in texts {
        c.extend(count_line(text, SYNTH_HEAT, SYNTH_TICK));
    }
    let mut g = header(SYNTH_TICK);
    for &(v, x, count) in pairs {
        if let (Some(context), Some(word)) = (texts.get(v), texts.get(x)) {
            g.extend(ngram_line(&[context.as_str()], word, count));
        }
    }
    std::fs::write(dir.join(WORDS_FILE), w)?;
    std::fs::write(dir.join(COUNTS_FILE), c)?;
    std::fs::write(dir.join(NGRAM_FILE), g)
}
```

（`String::extend(Option<String>)`：`String` 实现了 `Extend<String>`，`Option` 是迭代器，`None` 什么都不加——不合法的行静默跳过。样例与 base.lx 的文本都不含空格与制表符，实测条数与请求相等；有偏差时标准输出的实际条数会显示出来。）

`crates/lingxi-cli/src/commands/mod.rs` 加 `pub mod synth;`。

`crates/lingxi-cli/src/main.rs`：第 1 行注释改为「灵犀核心引擎命令行：查询、评测与合成学习表。基准在计划 5，打包见 tools/lx-build。」；`Command` 枚举在 `Eval(...)` 之后加：

```rust
    /// 生成满容量合成学习表（words.tsv / counts.tsv / ngram.tsv），供学习层的延迟评测
    SynthLearning(commands::synth::Options),
```

`match cli.command` 里加：

```rust
        Command::SynthLearning(options) => commands::synth::run(&options),
```

- [ ] **Step 4: 跑测试确认通过**

Run: `cargo test -p lingxi-cli`
Expected: 全部通过（`tests/cli.rs` 的 `help_succeeds_and_lists_subcommands` 只断言含 `query`、不含 `pack`，不受影响）。
Run: `cargo clippy --all-targets --all-features -- -D warnings && cargo fmt --all --check`
Expected: 干净。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-cli/src/commands/synth.rs crates/lingxi-cli/src/commands/mod.rs crates/lingxi-cli/src/main.rs crates/lingxi-cli/tests/learning.rs
git commit -m "feat: lingxi synth-learning 生成满容量合成学习表"
```

---

### Task 24: R1 新分层下重扫 `fuzzy_penalty` 与 `correction_penalty`

spec §7.3 第 1 条（R1）与 §12 分期 4「扫参」：新分层下重扫 `fuzzy_penalty` 与 `correction_penalty`，结果表进 `docs/eval/`，终值回写 `constants.rs` 与附录 B；验收按 §4 分期 4 第 5 条（新分层下 fuzzy 集与 typo 集开关对比的提升不低于分期 3.5 记录值 fuzzy +22.79pp、typo +40.25pp；干净集降幅只记录）。网格 spec 未给（见文末「spec 待澄清」）：沿用分期 3.5 的 `fuzzy_penalty ∈ {−0.35, −0.69, −1.4}`；`correction_penalty` 在分期 3.5 网格 {−3.0, −4.6, −6.9} 上加更轻的 −1.5（分期 3.5 终值 −3.0 在网格边缘，R1 后纠错句只靠惩罚与全精确句比分，更轻的值可能更好）。一次只动一个，其余保持当前值；只在 release 下测，只看准确率，4 路并行。本任务建 `docs/eval/2026-09-24-phase-4.md` 并写入扫参一节，Task 25 补齐其余各节。

**Files:**
- Create: `../../../data/plan4/run1.sh`、`../../../data/plan4/t24-sweep.sh`（不入库）
- Create: `docs/eval/2026-09-24-phase-4.md`（本任务只写「扫参」一节与标题）
- Modify（仅当终值变化）: `crates/lingxi-engine/src/constants.rs`（`FUZZY_PENALTY`、`CORRECTION_PENALTY` 的值与 ln 注释）、`crates/lingxi-engine/src/config.rs`（`defaults_follow_constants` 里写死的两个默认值）、spec 附录 B 两行

**Interfaces:**
- Consumes: Task 4 的 R1；Task 10 的评测摘要格式；`assets/eval/hand-200{,-typo,-fuzzy}.tsv`（分期 3.5 产物）。
- Produces: 两个惩罚的终值；报告的扫参一节。Task 25 依赖。

- [ ] **Step 1: 写脚本**

`mkdir -p ../../../data/plan4`。写 `../../../data/plan4/run1.sh`：

```bash
#!/bin/bash
# 单次评测：名字 集合 方案 [--tune …]；报告与一行摘要写进 sweep/。
set -euo pipefail
D=../../../data
name=$1 set=$2 scheme=$3; shift 3
target/release/lingxi eval --set "$set" --scheme "$scheme" --dict $D/out/base.lx "$@" \
  --report $D/plan4/sweep/$name.md | sed "s/; keys.*//; s/^/$name: /" > $D/plan4/sweep/$name.txt
```

写 `../../../data/plan4/t24-sweep.sh`：

```bash
#!/bin/bash
# 分期 4：R1 新分层下重扫 fuzzy_penalty 与 correction_penalty（spec §4 分期 4 第 5 条、§12），一次只动一个。
set -euo pipefail
D=../../../data
mkdir -p $D/plan4/sweep
cargo build --release -q -p lingxi-cli
H=assets/eval/hand-200.tsv
T=assets/eval/hand-200-typo.tsv
Z=assets/eval/hand-200-fuzzy.tsv
C="--tune correction_enabled=1"
F3="--tune fuzzy_z_zh=1 --tune fuzzy_in_ing=1 --tune fuzzy_n_l=1"
F11=""
for r in z_zh c_ch s_sh n_l f_h r_l an_ang en_eng in_ing ian_iang uan_uang; do F11="$F11 --tune fuzzy_$r=1"; done
{
  echo "hand-q $H quanpin"
  echo "fuzzy-off $Z quanpin"
  echo "typo-off $T quanpin"
  for v in -0.35 -0.69 -1.4; do
    echo "fuzzy$v-fuzzy-on $Z quanpin --tune fuzzy_penalty=$v $F3"
    echo "fuzzy$v-hand-all $H quanpin --tune fuzzy_penalty=$v $F11"
  done
  for v in -1.5 -3.0 -4.6 -6.9; do
    echo "correction$v-typo $T quanpin --tune correction_penalty=$v $C"
    echo "correction$v-hand-q $H quanpin --tune correction_penalty=$v $C"
  done
} > $D/plan4/sweep/jobs.lst
xargs -P 4 -L 1 bash $D/plan4/run1.sh < $D/plan4/sweep/jobs.lst
cat $D/plan4/sweep/*.txt | sort
```

- [ ] **Step 2: 跑扫参**

先跑内存检查。Run: `bash ../../../data/plan4/t24-sweep.sh 2>&1 | tail -20`（17 次 hand-200 规模评测，约 5 分钟）
Expected: 17 行摘要。

**取值规则**（写进报告）：
- `fuzzy_penalty ∈ {−0.35, −0.69, −1.4}`：取 fuzzy 集（三条规则开）字准确率最高者；约束：hand-200 全拼开 11 条规则相对 `hand-q` 的降幅 ≤ 1pp，且 fuzzy 集相对 `fuzzy-off` 的提升 ≥ +22.79pp。
- `correction_penalty ∈ {−1.5, −3.0, −4.6, −6.9}`：取 typo 集（纠错开）字准确率最高者；约束：typo 集相对 `typo-off` 的提升 ≥ +40.25pp；hand-200 全拼开纠错的降幅只记录，平手时取降幅小的。
- 与现值相差 < 0.05pp 视为平手，保留现值；没有值满足约束时取约束违反最轻的并在报告写明，Task 25 判定门槛 5 不过、按停止条件处理。

- [ ] **Step 3: 终值写回（仅当变化）**

若终值与现值（fuzzy −0.69、correction −3.0）不同：改 `crates/lingxi-engine/src/constants.rs` 对应常数的值与其后的 `ln` 注释（例如 −1.5 写 `≈ ln 0.22`，−4.6 写 `≈ ln 0.01`）；改 `config.rs` 的 `defaults_follow_constants` 里写死的值；spec 附录 B「模糊音惩罚」「纠错惩罚」两行的值列换成终值，并在该行说明里加「2026-09-24 修订（分期 4）：R1 新分层下重扫，终值按 docs/eval/2026-09-24-phase-4.md 回写」；附录 B 末段的「终值来源」一句同步。然后先跑内存检查，再 `cargo test --workspace`——黄金用例里需要特定惩罚的都已用 `engine_lm_tuned` 钉死，不随终值漂移；若仍有用例因终值失败，改成 `engine_lm_tuned` 钉死原值，不改断言。

若两个值都保留：代码与 spec 不动。

- [ ] **Step 4: 报告的扫参一节**

新建 `docs/eval/2026-09-24-phase-4.md`（用 Write 工具），内容（数字全部来自 `../../../data/plan4/sweep/*.txt`，不估算）：

```markdown
# 分期 4 学习与落盘评测（2026-09-24）

（门槛判定、六份基线、学习回归、延迟、内存各节由 Task 25 补齐。）

## 扫参：R1 新分层下的模糊音 / 纠错惩罚（一次只动一个，其余为当时的现值）

| 惩罚 | 取值 | fuzzy 集（3 条开） | 相对全关 | hand-200 全拼开 11 条 | 相对干净 | typo 集（纠错开） | 相对关 | hand-200 全拼开纠错 | 相对干净 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
（7 行：fuzzy 3 + correction 4；不相关的格子写 —）

基准：hand-200 全拼 <hand-q>、fuzzy 集全关 <fuzzy-off>、typo 集纠错关 <typo-off>。取值规则：<照抄 Step 2 的规则>。终值：fuzzy_penalty <…>、correction_penalty <…>（<保留 / 由 … 改为 …>）。
```

- [ ] **Step 5: 提交**

```bash
git status --short
git add docs
git add crates/lingxi-engine/src/constants.rs crates/lingxi-engine/src/config.rs
git commit -m "docs: R1 新分层下重扫模糊音与纠错惩罚，终值回写"
```

（`git add docs` 带上报告与可能改动的 spec；常数没改时第二条 `git add` 无效果。）

---

### Task 25: 六份基线、分期 4 门槛验证与评测报告

spec §4「分期 4 验收门槛」六条与 §12「验收按 §4 分期 4 验收门槛」。全部命令含 `eval` 或要跑很久，一律写脚本放 `../../../data/plan4/`，用 `bash` 执行；只在 release 下测；延迟测量时不要有别的进程占 CPU。**顺序**：①无 learner 的六份基线（门槛 1）→ ②扰动集开关对比（门槛 5）→ ③学习回归与学完的表评维基（门槛 2、3）→ ④满容量合成表的延迟（门槛 4）与学习层内存 → ⑤判定 → ⑥报告与文档。门槛 6（覆盖率）在 Task 26。

**Files:**
- Create: `../../../data/plan4/t25-*.sh`（不入库）
- Create: `docs/eval/2026-09-24-{wiki,lccc,hand-200}-{quanpin,xiaohe}.md`（`make eval` 生成，六份）
- Modify: `docs/eval/2026-09-24-phase-4.md`（补齐各节）
- Modify: `CLAUDE.md:10`、`:36-37`、`:44-45`、`:49`、`:73`、「常用命令」一节

**Interfaces:**
- Consumes: Task 21–24 的全部 CLI 能力与终值常数。
- Produces: 门槛判定表与报告；CLAUDE.md 同步。Task 26 依赖。

- [ ] **Step 1: 六份基线（门槛 1）**

写 `../../../data/plan4/t25-baseline.sh`：

```bash
#!/bin/bash
# 分期 4 门槛 1：无 learner 的六份基线，与分期 3.5（2026-09-23）报告逐项比对（去掉延迟、耗时、构建、配置、词库行）。
set -euo pipefail
DATE=2026-09-24
D=../../../data
cargo build --release -q -p lingxi-cli
make eval DATA=$D DATE=$DATE
drop='µs\|总耗时\|^- build\|^- config\|^- dict'
for f in wiki-quanpin wiki-xiaohe lccc-quanpin lccc-xiaohe hand-200-quanpin hand-200-xiaohe; do
  if diff <(grep -v "$drop" docs/eval/2026-09-23-$f.md) <(grep -v "$drop" docs/eval/$DATE-$f.md) > $D/plan4/diff-$f.txt; then
    echo "$f: identical"
  else
    echo "$f: DIFFERS（见 $D/plan4/diff-$f.txt）"
  fi
done
grep -h "字准确率\|每键延迟\|上屏键延迟" docs/eval/$DATE-*-quanpin.md docs/eval/$DATE-*-xiaohe.md
```

先跑内存检查。Run: `bash ../../../data/plan4/t25-baseline.sh 2>&1 | tail -30`（约 10–15 分钟）
Expected: 六行 `identical`（字准确率、首选率、分桶与前 20 错例都与分期 3.5 相同）；若有 `DIFFERS`，打开对应 diff：只允许是 R1 / R2 引起的变化且字准确率不降（门槛 1 原文）。默认配置下模糊音与纠错全关、首选总是整句，R1 / R2 预期不改变任何假设；出现差异先查是不是别的改动漏进了默认路径。

- [ ] **Step 2: 扰动集开关对比（门槛 5）**

若 Task 24 没改终值，Step 2 直接复用 `../../../data/plan4/sweep/` 里现值那几格（`fuzzy-0.69-fuzzy-on` / `fuzzy-off`、`correction-3.0-typo` / `typo-off`、`fuzzy-0.69-hand-all`、`correction-3.0-hand-q` 对 `hand-q`）；若改了终值，写 `../../../data/plan4/t25-spelling.sh` 在新默认下重跑这六格：

```bash
#!/bin/bash
# 分期 4 门槛 5：新分层与终值下，typo / fuzzy 扰动集的开关对比；干净集降幅只记录。
set -euo pipefail
D=../../../data
mkdir -p $D/plan4/final
cargo build --release -q -p lingxi-cli
L=target/release/lingxi
DICT=$D/out/base.lx
F3="--tune fuzzy_z_zh=1 --tune fuzzy_in_ing=1 --tune fuzzy_n_l=1"
F11=""
for r in z_zh c_ch s_sh n_l f_h r_l an_ang en_eng in_ing ian_iang uan_uang; do F11="$F11 --tune fuzzy_$r=1"; done
run() { # 名字 集合 [--tune …]
  local name=$1 set=$2; shift 2
  echo "== $name: $($L eval --set "$set" --scheme quanpin --dict "$DICT" "$@" --report "$D/plan4/final/$name.md" | sed 's/; keys.*//')"
}
{
  run typo-on        assets/eval/hand-200-typo.tsv  --tune correction_enabled=1
  run typo-off       assets/eval/hand-200-typo.tsv
  run hand-corr-on   assets/eval/hand-200.tsv       --tune correction_enabled=1
  run fuzzy-on       assets/eval/hand-200-fuzzy.tsv $F3
  run fuzzy-off      assets/eval/hand-200-fuzzy.tsv
  run hand-fuzzy-all assets/eval/hand-200.tsv       $F11
} | tee $D/plan4/final/spelling.txt
```

Run: `bash ../../../data/plan4/t25-spelling.sh 2>&1 | tail -8`
Expected: 六行摘要。门槛 5：`typo-on − typo-off ≥ +40.25pp`，`fuzzy-on − fuzzy-off ≥ +22.79pp`。

- [ ] **Step 3: 学习回归与学完的表评维基（门槛 2、3）**

写 `../../../data/plan4/t25-learn.sh`：

```bash
#!/bin/bash
# 分期 4 门槛 2（hand-200 全拼 --learn 第二遍 ≥ 第一遍 + 3pp）与门槛 3（学完的表只读挂载评维基全拼，降幅 ≤ 0.2pp）。
set -euo pipefail
D=../../../data
mkdir -p $D/plan4/final
cargo build --release -q -p lingxi-cli
L=target/release/lingxi
DICT=$D/out/base.lx
rm -rf $D/plan4/learn-hand
$L eval --set assets/eval/hand-200.tsv --scheme quanpin --dict $DICT \
  --learn $D/plan4/learn-hand --report $D/plan4/final/learn-hand.md | tee $D/plan4/final/learn.txt
$L eval --set $D/corpus/heldout-wiki.tsv --scheme quanpin --dict $DICT \
  --learner $D/plan4/learn-hand --report $D/plan4/final/wiki-learned.md | sed 's/; keys.*//' | tee -a $D/plan4/final/learn.txt
ls -l $D/plan4/learn-hand
```

Run: `bash ../../../data/plan4/t25-learn.sh 2>&1 | tail -10`（维基一遍约 10 分钟）
Expected: 第一行 `learn: first …; second …; delta …pp; 用户词 …`；门槛 2：delta ≥ +3.00pp。门槛 3：`wiki-learned` 的字准确率对 Step 1 的 `2026-09-24-wiki-quanpin.md` 降幅 ≤ 0.2pp。

- [ ] **Step 4: 满容量合成表的延迟（门槛 4）与学习层内存**

写 `../../../data/plan4/t25-latency.sh`：

```bash
#!/bin/bash
# 分期 4 门槛 4：满容量合成学习表（2 万用户词、5 万计数、10 万转移）挂载且学习开启，维基全拼打字键与上屏键 p99 ≤ 5ms。
# 另测学习层的内存：同一小截评测挂 / 不挂合成表的最大常驻集之差（spec §8.2「满容量最坏总占用 ≤ 10MB」按实测写进报告）。
set -euo pipefail
D=../../../data
mkdir -p $D/plan4/final
cargo build --release -q -p lingxi-cli
L=target/release/lingxi
DICT=$D/out/base.lx
rm -rf $D/plan4/synth
$L synth-learning $D/plan4/synth --dict $DICT --words 20000 --counts 50000 --transitions 100000 --seed 20260924
$L eval --set $D/corpus/heldout-wiki.tsv --scheme quanpin --dict $DICT \
  --learner $D/plan4/synth --learning on --report $D/plan4/final/wiki-synth-on.md | tee $D/plan4/final/latency.txt
grep -h "延迟\|learner" $D/plan4/final/wiki-synth-on.md
for mode in without with; do
  extra=""
  [ "$mode" = with ] && extra="--learner $D/plan4/synth"
  /usr/bin/time -l $L eval --set assets/eval/hand-200.tsv --scheme quanpin --dict $DICT $extra 2>&1 >/dev/null \
    | grep "maximum resident set size" | sed "s/^/$mode: /" | tee -a $D/plan4/final/latency.txt
done
```

Run: `bash ../../../data/plan4/t25-latency.sh 2>&1 | tail -12`（约 12 分钟）
Expected: `synth-learning: words 20000 counts 50000 transitions 100000`；报告的「每键延迟 p99」与「上屏键延迟 p99」都 ≤ 5000 µs；两行 `maximum resident set size`，差值即学习层（满容量）占用的上界估计。

报告里另按结构大小核算一遍，与实测并列。写计划时按本计划的结构（`Rc<str>` 共享驻留、`UserWords` 不存可见集合）估算的满容量预期，供对照（hashbrown 按装载因子 7/8、每条 1 字节控制位计；平均文本约 2 个汉字）：

| 表 | 条目 | 每条约 | 小计 |
|---|---:|---:|---:|
| 驻留表（`Rc<str>` 一次分配约 32 B + 查找表键值约 24 B + 数组胖指针 16 B） | 约 5 万文本（计数文本；用户词与转移文本多在其中） | 约 80 B | 约 4.0 MB |
| 计数表 `HashMap<u32, Heat>` | 5 万 | 约 16 B | 约 0.8 MB |
| 用户词表 `HashMap<WordKey, u32>`（键 32 B + 值 + 音节 `Vec` 堆分配） | 2 万 | 约 60 B | 约 1.2 MB |
| Owned 用户词典（KEYS / KIDX / SLOT / TEXT） | 2 万 | 约 35 B | 约 0.7 MB |
| 个人二元 `HashMap<(u32,u32), u32>` | 10 万 | 约 16 B | 约 1.6 MB |
| `context_totals` + `word_totals` | 各至多约 5 万 | 约 10 B | 约 1.0 MB |
| 合计 | | | **约 9 MB（预期区间 8–10 MB）** |

判定：预期 8–10MB，应在 spec §8.2「满容量最坏总占用 ≤ 10MB」之内。实测与核算都写进报告（哪张表占大头）；若超出 10MB，如实记录超出多少，回到 spec 调容量上限（不在本计划里改结构或常数），交人决定。

- [ ] **Step 5: 判定门槛**

| # | 门槛（spec §4 分期 4） | 判定数据 |
|---|---|---|
| 1 | 无 learner 时六份基线的假设与字准确率与分期 3.5 相同，或只因 R1 / R2 改变且默认配置下不降（判据：报告字段——首选率、字准确率、分桶、前 20 错例——逐行相同，spec §4 已改为此代理判据） | Step 1 的六行比对与 diff 文件 |
| 2 | `eval --learn`：hand-200 全拼第二遍 ≥ 第一遍 + 3pp | Step 3 的 `learn:` 行 |
| 3 | hand-200 学完的表只读挂载评维基全拼，降幅 ≤ 0.2pp | `wiki-learned` 对 `2026-09-24-wiki-quanpin` |
| 4 | 满容量合成表、`--learning on`、维基全拼：打字键 p99 ≤ 5ms 且上屏键 p99 ≤ 5ms | `wiki-synth-on` 的两行延迟 |
| 5 | 新分层下 fuzzy 集提升 ≥ +22.79pp、typo 集提升 ≥ +40.25pp；干净集降幅只记录 | Step 2 |
| 6 | 覆盖率 ≥ 80% | Task 26 Step 1 |

**停止条件**：任何一条不过，不要在本计划里改算法、改网格或调学习常数（`HEAT_HALF_LIFE`、`USER_UNIGRAM_FLOOR` 等都是 spec 定的值，§13 已记未扫参）——这些都是设计变更，按 CLAUDE.md 先改 spec 再动代码。照常完成 Step 6 的报告（写清失败项、差距、错例与可能的原因），提交后停下，把判定表交给人决定。门槛 2 的可选方向只列在报告里：调 `USER_UNIGRAM_FLOOR` / `EXPLICIT_SELECTION_WEIGHT`、教学时带句间 context、个人三元接入打分（§13 停放项）。

- [ ] **Step 6: 报告、CLAUDE.md**

1. 用 Write / Edit 补齐 `docs/eval/2026-09-24-phase-4.md`（保留 Task 24 的扫参一节；数字全部来自报告与 `../../../data/plan4/final/*.txt`，不估算）：

```markdown
# 分期 4 学习与落盘评测（2026-09-24）

数据：`data/out/base.lx`（<字节>，build_id <id>，与分期 3.5 同一份）；引擎终值常数：fuzzy_penalty <…>、correction_penalty <…>、user_unigram_floor −8.0；学习常数取 LearnerConfig 默认值；Apple Silicon，release。

## 门槛判定（spec §4 分期 4）

| # | 门槛 | 结果 | 判定 |
|---|---|---|---|
| 1 | 无 learner 六份基线与分期 3.5 相同或只因 R1/R2 改变且不降 | <六行比对结论> | 过 / 不过 |
| 2 | --learn 第二遍 ≥ 第一遍 + 3pp | <第一遍> → <第二遍>（<差值>） | |
| 3 | 学完的表评维基全拼降幅 ≤ 0.2pp | <wiki-learned> 对 <wiki-quanpin> | |
| 4 | 满容量合成表打字键 / 上屏键 p99 ≤ 5ms | <p99> / <p99>（无学习层参考：<p99> / <p99>） | |
| 5 | fuzzy 集 ≥ +22.79pp、typo 集 ≥ +40.25pp | <…> / <…>；干净集开开关降幅 <…> / <…> | |
| 6 | 覆盖率 ≥ 80% | <Task 26 的数字> | |

## 六份基线

| 集合 | 方案 | 评测 | 整句首选率 | 字准确率 | 分期 3.5 | 差 | p50 µs | p99 µs | 上屏键 p50 | 上屏键 p99 |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
（六行）

## 学习回归（--learn，hand-200 全拼）

两遍字准确率、差值、教学句数、学习目录条目数（抄 `learn-hand.md` 的「学习回归」一节）；第二遍的前 20 错例与第一遍对照，按「用户词整句命中 / 个人二元翻转 / 未翻转」归类计数。教师强制的偏差见 spec §13。

## 学完的表评维基（门槛 3）

## 延迟：满容量合成学习表（门槛 4）

合成表条目数、打字键与上屏键 p50 / p99；与 Step 1 无学习层的 wiki-quanpin 对照。

## 学习层内存

实测：挂 / 不挂满容量合成表的最大常驻集之差 <…> MB。按结构核算：<逐表估算与合计>。spec §8.2 的 10MB：<在上限内 / 超出多少>。

## 扫参：R1 新分层下的模糊音 / 纠错惩罚

（Task 24 已写）

## 结论与下一步（不在本计划内实施）

<余量；未过门槛的差距与数据；§13 停放项：USER_UNIGRAM_FLOOR 与 HEAT_HALF_LIFE 未扫参、个人三元未接入打分、全拼纠错默认开的条件（用户词能否抵消干净集损失）>
```

2. `CLAUDE.md`（用 Edit 工具）：
   - 第 10 行「计划」改为：`- 计划：\`docs/superpowers/plans/\`（计划 1–4 与 3.5 = 分期 0–4 与 3.5 已合入 main；分期 5 性能收口未做）`。
   - 第 36 行 `← lingxi-learning （分期 4，待实施）用户词、…` 去掉「（分期 4，待实施）」；第 37 行 `← lingxi-cli` 那行的子命令加上 `lingxi synth-learning`。
   - 第 44 行末尾「（spec §7.5、§8；2026-09-24 修订（分期 4），待实施）」去掉「，待实施」。
   - 第 45 行「按键流水线」里 `candidates（整句 K=3 条按精确键数分层全进候选（分期 4 实施后改为 R1：只按简拼/半音节分层）→ 前缀词两层（第二层含简拼/半音节/模糊/纠错）→ 词补全（分期 4 实施后改为 R2：补全并入前缀归并）；按文本去重）` 改为 `candidates（整句 K=3 条按「含简拼/半音节」分层全进候选（R1）→ 前缀词与补全统一归并：覆盖键数、完整匹配、全 Exact、用户词（is_user && all_exact）、分数（R2/R3）；按文本去重）`；并在该行 `→ Frame` 之后补「全覆盖上屏经 `commit.rs` 展开成 `Commit` 回调 `Learner::on_commit`（`engine/learning.rs`）」。
   - 第 49 行「trait 接缝」里「`Learner` 已在分期 4 spec §8.1 定义（待实施）」改为「`Learner` 由 lingxi-learning 的 `FileLearner` 实现」，「`on_commit` 调用点是 `engine.rs` 全覆盖上屏处的「分期 4」注释」改为「`on_commit` 在 `engine/learning.rs` 的 `finish_commit`」。
   - 第 73 行命令注释「nigao 的「你好」只在第 3 位（分期 4 R1 已裁决，实施后翻转）」：先跑 `cargo run --release -p lingxi-cli -- query nigao --dict ../../../data/out/base.lx --tune correction_enabled=1`，按实际名次改写（例如「R1 后 nigao 的「你好」在第 N 位」）。
   - 「常用命令」的查询与评测一段末尾加：

     ```bash
     cargo run --release -p lingxi-cli -- eval --set assets/eval/hand-200.tsv --dict data/out/base.lx --learn /tmp/learn-hand   # 学习回归（目录须为空）
     cargo run --release -p lingxi-cli -- eval --set data/corpus/heldout-wiki.tsv --dict data/out/base.lx --learner /tmp/learn-hand   # 只读挂载
     cargo run --release -p lingxi-cli -- synth-learning /tmp/synth --dict data/out/base.lx --seed 20260924   # 满容量合成学习表
     ```

先跑内存检查。Run: `cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; echo done`
Expected: 只打印 `done`。

- [ ] **Step 7: 提交**

```bash
git status --short
git add docs CLAUDE.md
git commit -m "docs: 分期 4 六份基线、学习回归、满容量延迟与门槛判定，文档同步学习层"
```

---

### Task 26: 合入前门禁、spec 状态行盖章、合入

**Files:**
- 无代码改动（发现问题回到对应任务修）。
- Modify（合入后，在主检出）: `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md:4`（状态行）

**Interfaces:**
- Consumes: Task 1–25 的全部交付。
- Produces: `phase-4-learning` fast-forward 进 `main`；spec 状态行记录合入。

- [ ] **Step 1: 全部门禁（与 CI 一致）**

每条 `cargo` 之前跑一次内存检查（输出 < 4 就等 60 秒再查）。

```bash
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace 2>&1 | grep -E 'test result: F|panicked'; echo "tests done"
cargo llvm-cov --workspace --all-features --fail-under-lines 80 2>&1 | tail -3
cargo audit
cargo check -p lingxi-engine --target aarch64-apple-ios
cargo check -p lingxi-learning --target aarch64-apple-ios
uv run --directory tools/corpus pytest -q
```

Expected: fmt / clippy 干净；测试无 FAILED / panicked；覆盖率行 ≥ 80%（把数字填进 `docs/eval/2026-09-24-phase-4.md` 门槛 6 一行，并在分支上提交：`git add docs` 后 `git commit -m "docs: 分期 4 报告补覆盖率"`）；`cargo audit` 无漏洞（本期只新加 workspace 内 crate，外部依赖只有已在锁文件里的 foldhash）；两个 iOS 检查都能编译；pytest 全绿（本期没动 Python）。

- [ ] **Step 2: 熵减与约束核对**

```bash
grep -rn "Kind::Learning\|WrongKind\|Learning = 2" crates tools
grep -rn "last_commit_word" crates
grep -rn "此处调用 Learner::on_commit" crates
grep -rn "fn top_words" crates
grep -n "exact_keys" crates/lingxi-engine/src/candidates/sentence.rs
grep -rln "std::thread\|std::time\|Instant::now" crates/lingxi-engine/src crates/lingxi-learning/src
grep -rn "tokio\|rayon\|serde" crates/lingxi-engine/Cargo.toml crates/lingxi-learning/Cargo.toml
grep -rn "unsafe {\|unsafe fn\|unsafe impl" crates/lingxi-engine/src crates/lingxi-learning/src
```

Expected: 每条都没有输出（学习层与引擎不读时钟、不起线程；没有白名单外依赖；没有 unsafe）。再核对文件大小：

```bash
wc -l crates/lingxi-engine/src/*.rs crates/lingxi-engine/src/*/*.rs crates/lingxi-learning/src/*.rs crates/lingxi-learning/src/*/*.rs crates/lingxi-cli/src/commands/*.rs crates/lingxi-cli/src/commands/*/*.rs | sort -n | tail -8
```

Expected: 没有源文件超过 800 行；本期新建的文件都 ≤ 400 行（超过的在报告「结论」里记为分期 5 的拆分项，不在本任务拆）。

- [ ] **Step 3: GPL 与原创性核对**

```bash
git diff main --stat -- assets
git diff main -- crates/lingxi-learning/src/testkit.rs
```

Expected: `assets/` 无改动；测试固定件（`testkit.rs` 两处、`tests/*.rs`）里的词条只有手写的「豪的」「好哒」「昊」「蒿」「中华小吃」与样例词库已有的词，权重自拟；`docs/eval/` 报告只含 hand-200 原创句与留出集的维基 / LCCC 句，不含 rime-ice 词条样例。

- [ ] **Step 4: 合入**

按 superpowers:finishing-a-development-branch 与仓库记忆里的工作树流程：在线 1 与线 2 的会话各自 `ExitWorktree(keep)`，然后在主检出（每条 git 命令单独一次调用）：

```bash
git merge --ff-only phase-4-learning
git worktree remove .claude/worktrees/phase-4-learning
git worktree remove .claude/worktrees/phase-4-learning-l2
git branch -d phase-4-learning
git branch -d phase-4-learning-l2
git log --oneline -1
```

记下 `git log --oneline -1` 打出的短哈希 `<H>` 与当天日期 `<D>`（形如 2026-09-2x）。

- [ ] **Step 5: spec 状态行盖章**

在主检出用 Edit 工具，给 `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md` 第 4 行（以「- 状态：」开头的那一行）**末尾追加**下面这句（`<D>`、`<H>` 换成 Step 4 记下的日期与短哈希，其余一字不改）：

```
；计划 4（分期 4）已实施合入 main（<D>，fast-forward 至 <H>；双线：引擎接线与排序 / 学习 crate 与落盘），评测见 docs/eval/2026-09-24-phase-4.md
```

然后：

```bash
git add docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md
git commit -m "docs: spec 状态行记分期 4 合入 main"
```

---

## spec 待澄清与本计划的假设

写计划时发现 spec 不足以唯一确定代码的地方。标「已于 spec 修订落实」的条目，spec 已按本计划的做法补正（2026-09-24 审查裁决）；其余仍是本计划的假设，执行中若人另有裁决，先改 spec（标「2026-09-24 修订（分期 4）」）再改对应任务。

1. **已于 spec 修订落实。** `USER_WORD_MAX_CHARS` 归引擎 `constants.rs`、不可 `--tune`（附录 B 已修订）（Task 7）。
2. **已于 spec 修订落实。** 建词规则「合规时总是填充」：引擎的 `joined_word` 不另加音节数 / 空音节护栏；存不进用户词典的拼接词由学习层建词前的 `valid_word` 过滤（Task 7、14、18）。
3. **`Raw` 段在学习层怎么处理**（§8.1–§8.2）：spec 只说 `Raw` 段不建词。假设：不计数、不进 n-gram，并打断 n-gram 链（Task 18）。
4. **`dropped_entries` 的口径**（§8.3）：它在 `LoadReport` 里，但定义为「写前校验丢弃」。假设：加载时超容量丢弃、落盘时写前校验丢弃都累加进同一计数（Task 18、19）。另：n-gram 前文以空格连，spec 没禁前文含空格；假设写出时把前文含空格的行也算违规丢弃，入表时含制表符 / 换行的文本不进任何表、含空格的文本不进 n-gram 链（Task 16、18）。
5. **已于 spec 修订落实。** 超限时一次淘汰到上限的 99%（`EVICT_BATCH_DIVISOR = 100`，实现常数，附录 B 已列），用 O(n) 选择而非排序（Task 13、14）。
6. **已于 spec 修订落实。** 驻留表落盘后按活跃文本压缩（`COMPACT_SLACK_DIVISOR`、`COMPACT_MIN_SLACK`，附录 B 已列），用户词典对象与 epoch 不变；驻留表用 `Rc<str>` 共享一次分配，`UserWords` 不另存可见集合（Task 12、14、18）。满容量内存预期 8–10MB，spec §8.2 已改为 ≤ 10MB；Task 25 Step 4 实测判定，超出则回到 spec 调容量。
7. **已于 spec 修订落实。** 补全排序分与前缀词完全相同：`Scorer::prefix_score`（base 补全词加 weight）（Task 6）。
8. **已于 spec 修订落实。** `rebuild_if_pending` 的调用时刻包括全覆盖上屏（Task 9）。另（仍是假设）：`Learner::personal_log_prob` 在前文为空（句首）时返回 `None`，引擎只在前词已知时调用（Task 5、18）。
9. **扫参网格**（§4 分期 4 第 5 条、§12）：spec 只说「新分层下重扫」。假设：`fuzzy_penalty` 沿用分期 3.5 网格 {−0.35, −0.69, −1.4}；`correction_penalty` 在分期 3.5 网格上加更轻的 −1.5；取值规则沿用分期 3.5，并把门槛 5 的两个提升值加为约束（Task 24）。
10. **`eval --learn` 的切段细节**（§11.2）：「按 base 词库最长匹配切段」未定最长长度、多读音取哪个槽、查不到的字怎么办、教学用例的截取与上下文。假设：每步最多 8 字；同一文本取一元最高的槽（它的 `key_of` 作规范键）；查不到的字成一段 `Raw`（该句因此不建词）；教学与评测同一截取（`--limit`、跳过超 `max_keys`）；每句 `context = None`；目录已有数据时在其上继续学（Task 22）。
11. **`synth-learning` 的构造**（§11.2）：spec 只给条数与「从 base.lx 抽样、转移随机」。假设：用户词 = 两个 ≤ 4 字 base 词拼接（≤ 8 音节）；计数 = 全部用户词文本 + 抽样 base 文本，热度 2.0、tick 1000（保证用户词全部可见）；转移只写二元（三元不参与打分，不影响延迟）（Task 23）。
12. **已于 spec 修订落实。** 门槛 1 以报告字段（首选率、字准确率、分桶、前 20 错例）逐行相同为代理判据（spec §4 已改）（Task 25）。
13. **依赖**：任务说明要求学习 crate 依赖 engine + foldhash + thiserror；按 spec，`LearnError` 定义在引擎，学习 crate 没有自己的错误类型，所以不加 `thiserror`（Task 11）。`Dictionary` / `Entry` / 音节函数由引擎再导出，学习 crate 不直接依赖 lingxi-dict / lingxi-pinyin（Task 1）。根 `Cargo.toml` 的 `lingxi-learning` workspace 依赖项在合并后的 Task 21 才加（审查裁决）。
14. **删 `Kind::Learning` 的连带**（§6.1、§8.3）：删除后 `lingxi-dict` 与 `lingxi-lm` 的 `WrongKind` 检查不可达。假设：一并删除这两个错误变体与检查（Task 2）。
15. **已于 spec 修订落实。** spec 未列的小接口：`Engine::last_commit()`、`FileLearner::table_sizes()` / `tick()`、`NoLearner`、`lingxi_learning::tsv` 的公开行格式函数；以及两条 tier 黄金用例改名为 `fuzzy_z_zh_sentence_ranks_by_score_against_an_exact_rival` 与 `one_neighbor_key_typo_sentence_ranks_by_score_against_an_exact_rival`（Task 4）。

---

## 自审记录（写计划时已做，执行者可跳过）

**Spec 覆盖**（逐条「2026-09-24 修订（分期 4）」）：§2 用户学习与宿主驱动落盘、v1 不包含项 → Task 9、18、19（不包含项均未实现）；§3「并发」「落盘格式」→ Task 16、19、26 Step 2；§4 分期 4 门槛 1–6 → Task 25 Step 5 判定表与 Task 26 Step 1；§5.2 不读时钟不起线程 → Task 26 Step 2；§5.3 `lingxi-learning` 与 I/O 入口 → Task 11、19；§6.1 删 `Kind::Learning` → Task 2；§6.3 多词库由 `Lexicon` 取代 → Task 3；§7.2 每格 base 截断 + user 全追加、用户词一元、个人插值、base 词不加 weight → Task 3、5；§7.3 R1 → Task 4，R2/R3 与补全转移分 → Task 6，补全只查 base → Task 3；§7.4 上屏回调、`Commit` 构造、`Enter` 不学习、`composition::Segment` 补字段 → Task 7、8；§7.5 `with_learner` / `persist` / `set_learning` / `persist_hint` / `Frame.persist_hint`、`lexicon` 模块与替换位置、`user_unigram_floor`、宿主契约 → Task 3、5、8、9；§8.1 trait 与类型、id 稳定性与 epoch 重解析、推迟重建、份数、建词护栏、隐私开关 → Task 1、7、8、9、18；§8.2 驻留、计数表、权重、用户词表、个人 n-gram、打分接线、满容量 ≤ 10MB → Task 5、12–15、18、25 Step 4；§8.3 tick、入口签名、脏标记、落盘失败、原子写、格式、写前校验、加载容错 → Task 9、16、17、19；§10 `Error::Learning` → Task 1；§11.1 分期 4 测试清单 → Task 3–9、13–20；§11.2 `eval` 上屏键、`--learn`、`--learner`、`synth-learning` → Task 10、21–23；§12 交付清单与熵减 → 全部任务；§13 各停放项 → Task 25 报告的「结论」；附录 B 新增 5 行与替换 1 行 → Task 5、11、24。

**占位符扫描**：全文无 TBD / TODO / 「类似 Task N」；每个代码步骤给出完整代码块或逐处的精确替换；Task 24–26 报告与盖章里的 `<…>` 是执行时填入的实测数字、日期与提交哈希，模板结构完整。

**类型一致**：`Learner` / `Commit` / `CommittedSegment` / `SegmentSource` / `JoinedWord` / `LearnError`（Task 1）→ Task 5、7–9、18、19、22 同名同签名；`Lexicon::{new, lookup, lookup_prefix, text, key_of, find}`（Task 3）→ Task 5–9、22；`Scorer::new` 在 Task 3 为三参、Task 5 起四参（中间没有其他调用方，测试都走 `for_base` / `for_engine`）；`completions` 与 `assemble` 在 Task 3 的中间签名到 Task 6 一次改完（引擎与测试辅助同任务更新）；`Ranked.complete` / `user_first` / `merge`（Task 6）→ Task 8 的引擎；`Sentence.abbrev/partial`（Task 4）→ `parts`（Task 7）→ `candidate_segments`；`LastWord`（Task 7）→ Task 8、9；`FakeLearner` 字段与 `LearnLog::{commits, persists, rebuilds}`（Task 5）→ Task 6、8、9；学习 crate 的 `Heat` / `lowest_first` / `WordKey` / `Ngram` / 行类型 / `Rendered` / `LoadReport` / `TableSizes` / `Tables` 在 Task 12–20 一致（`UserWords::mark_if_changed(Vec<WordKey>, &Interner)`、`book_keys(&Interner)` 在 Task 14 定义、Task 18 调用）；`FakeLearner` 字段全部公开（含 `pending`），下游 `..FakeLearner::default()` 可用；`TableSizes { user_words, counts, ngrams }` → Task 21–23 的报告与断言；`tsv::write::{word_line, count_line, ngram_line}` 与 `tsv::{header, *_FILE}`（Task 16）→ Task 23。

**Review Focus 对应测试**：1 → Task 14 `invalid_entries_are_filtered_before_building_the_book`、Task 7 `joined_respects_the_char_limit_and_otherwise_always_fills`；2 → Task 5 `mix_handles_zero_probability_nan_and_out_of_range_mu`；3 → Task 17 `unreadable_or_non_utf8_file_is_quarantined_not_overwritten`；4 → Task 18 `texts_with_separators_never_enter_the_tables`、Task 16 `invalid_fields_are_rejected`；5 → Task 18 `compaction_keeps_tables_and_user_book_intact`。

**刻意不做**（spec 已写明留给后续或 v2）：学习数据多设备合并、上屏后撤销窗口、`predictions()` 混入个人 bigram、第三本词典、个人三元接入打分与前二词上下文（分期 5）、`USER_UNIGRAM_FLOOR` 与 `HEAT_HALF_LIFE` 扫参、`Learner: Send` 与用户词零拷贝取文本（lingxi-ffi spec）、全拼纠错默认开、`SpanCache` / `bench`（分期 5）。
