# 学习数据安全与句首保留标记 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** 加载受阻时保全磁盘学习数据，并让 `<s>` 在正式数据生产和学习路径中仅表示句首前文。

**Architecture:** 按表加载并记录结构化问题，FileLearner 在保存前统一检查不可覆盖状态。句首符号归 lingxi-format 所有，engine 和 lx-build 重导出；学习 TSV 与 vocab 入口统一校验合法位置。正常格式、评分和依赖方向保持不变。

**Tech Stack:** Rust 1.96.0 / edition 2024，现有 std::fs、thiserror、tempfile、proptest；不增加依赖。

**Spec:** [已批准设计](../specs/2026-09-26-learning-data-safety-design.md)；用户于 2026-09-26 确认。执行前完整读取该 spec 与主引擎规范。

## Global Constraints

- “本批不改候选排序、热度衰减、容量淘汰、重建时机或性能门槛，也不引入线程、时钟、网络、Apple API 与新依赖。”
- “先以字节读取文件，再单独验证 UTF-8。”
- “保护状态在加载时确定，持续到该实例销毁。”
- “受保护实例继续提供已加载数据的查询，也可进行内存学习。”
- “本批不提供阻塞期间内存增量的导出、回放或自动合并。”
- “没有阻塞记录时仍按 `counts → ngram → words` 各自原子写。”
- “本批保护 lx-build 正式生产路径及学习路径，不新增对既有 `.lx` 所有词文本的启动扫描，也不修改 `lingxi-dict` 通用构造 API。”
- Rust 库文件 I/O 只在加载/落盘入口；unsafe 不扩散到其他 crate；非测试代码禁 unwrap/expect；文件上限 800 行。
- 中文文档和注释，英文标识符与提交类型；测试使用原创固定件，不引入外部词条。
- 在公开仓库隔离工作树执行产品改动；保持主检出 data/，不清理、不重新构建真实词库。依据宿主环境的权限规则创建工作树。
- 代码实施前先回写主规范；不重写历史、不推送、不创建 PR，交付步骤按整条修复路线另行处理。

## Review Focus

1. 读取 API 本身返回 InvalidData 时仍属于 I/O 故障，不能当作 UTF-8 内容损坏隔离：Task 1 测试 `read_errors_block_without_quarantine` 的 InvalidData 分支。
2. 已有 `.corrupt` 副本且检查下个名称失败时，不能把名称当作空闲：Task 1 测试 `quarantine_probe_error_preserves_every_file`。
3. 一张表保护失败时另外两张表及已有 `.tmp` 必须保持原样，且旧实例在故障解除后仍禁写：Task 1/2 的三表轮换快照和恢复测试。
4. 无注音或音节数错误的 `<s>` 仍按保留文本计数，不能消失在推音/长度统计中：Task 5 的原始行优先分类测试。
5. 合法 `v1` 前缀相似项与超大未来版本不能解析溢出后被误隔离：Task 1 的版本矩阵测试。

## 文件结构与职责

| 文件 | 操作与职责 |
|---|---|
| `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`、`CLAUDE.md` | 回写获批契约，纠正 TableSizes 与句首合入状态 |
| `crates/lingxi-learning/src/tsv/load_report.rs` | 新建：LoadReport、LoadBlock、LoadBlockReason |
| `crates/lingxi-learning/src/tsv/read.rs` | 字节读取、内容分类、表加载与报告归并；保留旧报告类型导出路径 |
| `crates/lingxi-learning/src/tsv/quarantine.rs` | 新建私有模块：隔离目标查找与 rename；失败返回 io::Error |
| `crates/lingxi-learning/src/tsv/read/tests.rs` | 从 read.rs 移出原测试并添加加载矩阵 |
| `crates/lingxi-learning/src/learner.rs`、`learner/tests.rs` | 保存预检；原测试移出，新测试验证真实实例禁写 |
| `crates/lingxi-learning/src/lib.rs`、`tsv/mod.rs` | 模块声明与公开重导出 |
| `crates/lingxi-engine/src/learner.rs` | LearnError 新变体；句首常量重导出 |
| `crates/lingxi-learning/tests/data_safety.rs` | 新建：真实 Engine/FileLearner 错误、目录快照、重新加载恢复 |
| `crates/lingxi-cli/src/commands/eval/learn.rs`、`tests/learning_safety.rs` | 加载诊断、CLI 实际输出回归 |
| `crates/lingxi-format/src/symbols.rs`、`src/lib.rs` | 唯一 SENTENCE_START 定义与导出 |
| `crates/lingxi-engine/src/testkit.rs`、`tools/lx-build/src/counts.rs` | 共享测试辅助与计数别名消费共同符号 |
| `crates/lingxi-learning/src/tsv/validation.rs` | 新建私有模块：文本、词、前文校验，无 I/O |
| `crates/lingxi-learning/src/tsv/{read,write}.rs`、`src/tables/mod.rs` | 使用共同校验，保留 Raw 清链与句首语义 |
| `tools/lx-build/src/vocab.rs`、`commands/import_tsv.rs` | 保留词条拒绝、词表读写预检 |
| `tools/lx-build/src/{seed,report}.rs`、`commands/{import_rime,import_seed}.rs` | 容错导入丢弃原因与 reserved_text 统计 |
| `tools/lx-build/tests/reserved_text.rs` | 新建：TSV、pack、Rime、seed 的 CLI 回归 |
| `docs/eval/2026-09-26-learning-data-safety.md` | 新建：最终代码提交、命令、验证结果与范围限制 |

只拆将要扩展的 read/learner 内嵌测试；纯移动时保留原测试名和断言。旧断言若表达已被本 spec 修订的行为，按新契约改写并保留其实际覆盖的场景。新集成测试文件各自保留少量私有工具函数，不顺便重构整个测试目录。

## 依赖与执行方式

顺序为 Task 1 → 2 → 3 → 4 → 5 → 6。Task 1 内先提交规范更新，再完成加载与保存的完整安全闭环。后续每项独立运行红灯/绿灯测试并提交；不把尚未联通的加载保护单独合回 main。

建议本会话逐项执行，末尾独立审查整个分支。任务共用 learner、TSV 和 vocab 接口，串行实施更容易核对契约。用户已于 2026-09-26 确认计划并选择 Native：本会话逐任务执行，末尾独立审查；2026-09-27 完成实现、修补与最终门禁，见 [验收报告](../../eval/2026-09-26-learning-data-safety.md)。

---

### Task 1: 实现加载分类与保存前保护

**Files:** 主规范、公开 CLAUDE.md；`crates/lingxi-learning/src/{lib,learner}.rs`、`src/learner/tests.rs`、`src/tsv/{mod,read,load_report,quarantine}.rs`、`src/tsv/read/tests.rs`；`crates/lingxi-engine/src/learner.rs`。

**Interfaces:**
- Produces：spec §4 定义的 LoadReport/LoadBlock/LoadBlockReason、`LearnError::LoadBlocked { files: Vec<String> }`，字段、类型与派生按原文。
- 保留 `tsv::read::load(&Path) -> (Rows, LoadReport)`、`tsv::read::LoadReport` 和 crate 根导出。
- 内部注入入口：`pub(crate) fn load_with(dir: &Path, read: &mut dyn FnMut(&Path) -> std::io::Result<Vec<u8>>, isolate: &mut dyn FnMut(&Path, &str) -> std::io::Result<()>) -> (Rows, LoadReport)`。
- `quarantine::quarantine(dir: &Path, name: &str) -> std::io::Result<()>` 为 crate 内部函数；模块内 `quarantine_with(dir: &Path, name: &str, exists: &mut dyn FnMut(&Path) -> std::io::Result<bool>, rename: &mut dyn FnMut(&Path, &Path) -> std::io::Result<()>) -> std::io::Result<()>` 提供最小故障注入。
- FileLearner 私有 `from_loaded(dir: &Path, config: LearnerConfig, rows: Rows, report: LoadReport) -> Self` 复用构造逻辑；open 调 load 后委托。测试在 learner 子模块通过 load_with 获取真实 report，再构造真实实例；不增加公开测试构造器。

- [x] **Step 1: 回写主规范并单独提交文档**

逐条执行 spec §8 的回写清单，完整写出保护/恢复契约与 API；正常保存失败时不能笼统承诺“本会话新增学习永不丢”。状态区分已合入句首修复、本批设计获批与本批尚未实现。CLAUDE.md 同步报告及错误入口。

Run：`git diff --check`。Expected：无输出；审阅差异确认没有修改预算或评分。仅暂存这两个文档，提交 `docs: 回写学习数据安全与保留标记契约`。

- [x] **Step 2: 写加载、隔离与保存失败测试**

在 read/tests.rs 保留旧测试，新增下列测试；用真实文件字节配合注入闭包，不只手工构造错误报告：

```rust
// read_errors_block_without_quarantine：逐表测试 PermissionDenied、Other。
assert!(report.corrupt_files.is_empty());
assert_eq!(report.blocked_files[0].reason, LoadBlockReason::Read(kind));
assert_eq!(isolate_calls, 0);
// read_invalid_data_is_not_content_corruption：read 返回 InvalidData，仍不隔离。
// malformed_content_is_quarantined：成功读取 b"\xff" 或坏 v1 首行，隔离恰好一次。
// header_versions_are_classified_without_integer_conversion：
// v1 tick=7 → tick 7；v1 tick=x、v1 tick=4294967296 → 隔离；
// v2、v01、v999999999999999999999999999999 → UnsupportedVersion，保留 token 原文。
// v1x、空首行 → 坏首行；v2 任意后续字段 → 未知版本，不按 v1 解析。
```

在 quarantine 模块测试 `quarantine_preserves_existing_backups`、`quarantine_probe_error_preserves_every_file`、`quarantine_rename_failure_is_reported`：保留 `.corrupt`、`.corrupt.1` 的字节；exists 错误不调 rename；rename 错误原样返回。没有空闲编号的分支返回 AlreadyExists，不写循环数十亿次的测试。

在 learner/tests.rs 新增 `blocked_persist_never_writes_any_table`：三个文件分别作为 Read 或隔离失败阻塞源，其他文件正常加载；放入已有 `.tmp` 与 `.corrupt` 哨兵。on_commit 后取得目录快照，再调用真实 persist：

```rust
assert!(matches!(learner.persist(), Err(LearnError::LoadBlocked { files }) if files == [blocked_name]));
assert_eq!(snapshot(dir), before_files);
assert_eq!(learner.tick(), before_tick);
assert_eq!(learner.user_words_epoch(), before_epoch);
assert_eq!(learner.tables.to_rows(), before_rows);
assert_eq!(learner.load_report(), &before_report);
assert!(!learner.persist_hint()); // 按现有契约，尝试保存即清零次数。
```

测试私有 `snapshot(dir: &Path) -> BTreeMap<OsString, Vec<u8>>` 枚举该平面目录的全部条目、读取字节；遇非文件即失败，避免忽略新增目录。测试辅助函数仅存在于测试模块。补“缺目录正常首次保存”“坏行跳过后仍可保存”“坏内容隔离成功后重建且保留副本”“多表阻塞按加载顺序记录”用例。

将旧 `a_failed_quarantine_rename_is_reported_and_the_file_left_in_place` 从依赖 chmod 改成注入 rename 失败，并把原 corrupt_files 字符串断言改为 blocked_files 的 Quarantine 分类及原文件字节断言；非 UTF-8 测试去掉名称里的 unreadable，保留内容隔离断言，I/O 不可读场景由新增矩阵覆盖。新增 `permission_recovery_requires_a_new_learner`：注入 PermissionDenied 后构造旧实例，再用成功读取构造新实例；旧实例仍拒绝、新实例可保存，磁盘旧学习内容保留。

- [x] **Step 3: 跑红灯并确认失败原因**

Run：`cargo test -p lingxi-learning --lib`。Expected：新接口尚未定义导致编译失败，或缺保护行为导致断言失败；先排除测试代码本身的拼写/类型错误。记录失败与对应需求。

- [x] **Step 4: 实现接口与分支**

从 read/learner 移出测试；报告类型位于 load_report.rs，read.rs 保留重导出。load 的生产 read 使用 std::fs::read，isolate 使用 quarantine。先分类读取结果、再 UTF-8、再版本 token 和 v1 首行；严格使用 spec §3 表格。保留 parse_header(&str) -> Option<u32> 的现有公开接口，未来版本识别用 read.rs 私有函数 `unsupported_version(content: &str) -> Option<&str>`。

quarantine 用 `symlink_metadata` 查目录项（2026-09-27 审查修正：悬空链接也占名），仅 NotFound 视为空闲、其他错误立即返回；成功才记 corrupt_files，失败记 LoadBlock。from_loaded 保留配置夹值、超容量统计与建表规则。persist 清零次数后立刻检查 report；受阻时不进入 mark/render/write/compact。更新已有 LoadReport 字面量及 LearnError 匹配，新增错误展示测试。

- [x] **Step 5: 跑绿灯与接口兼容测试**

Run：`cargo test -p lingxi-learning --lib`；`cargo test -p lingxi-engine --lib`。Expected：退出 0，旧 TSV/learner 测试和新矩阵均通过。

- [x] **Step 6: 提交**

仅暂存本任务列出的源文件与测试，先 `git diff --cached --check`，提交 `fix: 加载受阻时禁止覆盖学习数据`。

### Task 2: 验证宿主恢复并补 CLI 诊断

**Files:** 新建 `crates/lingxi-learning/tests/data_safety.rs`、`crates/lingxi-cli/tests/learning_safety.rs`；修改 `crates/lingxi-cli/src/commands/eval/learn.rs`。

**Interfaces:**
- Consumes：Task 1 的 LoadReport 与 LearnError，既有 Engine::persist/reset/persist_hint 和 FileLearner::open。
- Produces：`Mount::note(&self) -> String` 扩展诊断；方法签名不变，无新生产 API。

- [x] **Step 1: 写真实 Engine 和 CLI 回归**

`engine_blocked_persist_preserves_directory`：使用未知版本阻塞一个表，其他表合法，三个表轮换；sample_base_with_lm 构建真实引擎，上屏后 reset，断言：

```rust
assert!(engine.persist_hint());
assert!(matches!(engine.persist(), Err(lingxi_engine::Error::Learning(LearnError::LoadBlocked { .. }))));
assert_eq!(snapshot(dir), before);
engine.reset();
assert!(engine.persist_hint()); // 失败没有把 dirty 清掉。
```

`old_instance_stays_blocked_new_instance_reloads`：旧实例加载 v2 后，测试外部把文件替换成有效 v1（模拟环境修复）；旧实例保存仍拒绝且文件不变；新 FileLearner 正常加载原表、report 无阻塞、学习后可保存重开。新实例不得含只存在于旧实例的学习增量。真实 PermissionDenied 的恢复契约另在 Task 1 注入测试验证，避免只覆盖未来版本。

`healthy_learning_roundtrip_supports_both_schemes`：对 `("quanpin", "hao")` 与 `("xiaohe", "hc")` 各使用独立临时目录、`InputScheme::by_name` 和 sample_base_with_lm。每轮 reset 后输入并显式选择“豪”，共 10 轮；断言能正常上屏、保存重开后句首首位为“豪”、学习报告无阻塞。逐键定位候选文本后 Select，不硬编码候选序号。

CLI 测试 `eval_reports_blocked_learning_without_modifying_files`：Command::new(env!("CARGO_BIN_EXE_lingxi")) 使用 sample.tsv 与临时原创一行 eval 集，通过 `--learner` 分别以 `--learning on/off` 挂载未知版本文件；退出成功、目录字节不变，stdout/报告注明阻塞文件、版本原因和：

```rust
assert!(report_text.contains("学习保存受阻"));
assert!(report_text.contains("本会话学习未保存"));
assert!(report_text.contains("需重新加载"));
assert!(!report_text.contains("密文哨兵")); // 表正文不得出现在诊断中。
```

测试私有 snapshot 签名与 Task 1 相同；不建立跨 crate 公共测试工具。补正常挂载、仅成功隔离时不显示“保存受阻”的对照。

- [x] **Step 2: 跑红灯**

Run：`cargo test -p lingxi-learning --test data_safety`；`cargo test -p lingxi-cli --test learning_safety`。Expected：Engine 行为在 Task 1 后可已通过；CLI 新诊断断言应失败，不能为制造红灯改坏实现。

- [x] **Step 3: 更新诊断并完成恢复验证**

Mount::note 追加每个阻塞文件的原因和上述固定说明，使用元信息而非原始表正文；原有条数和成功隔离信息保留。测试如揭示引擎传播问题，只修符合 spec 的接线，不重写提示节奏。核对 Task 1 权限恢复测试：同一受阻实例不解除保护，新读取成功的实例正常保存。

- [x] **Step 4: 跑绿灯**

Run：重复 Step 2 两条命令，再运行 `cargo test -p lingxi-learning --test engine_roundtrip`、`cargo test -p lingxi-cli --test learning`。Expected：全部退出 0，原学习流程未退化。

- [x] **Step 5: 提交**

暂存本任务文件，检查暂存差异，提交 `fix: 明确学习保存受阻的诊断与恢复契约`。

### Task 3: 统一句首常量和学习 TSV 校验

**Files:** 新建 `crates/lingxi-format/src/symbols.rs`、`crates/lingxi-learning/src/tsv/validation.rs`；修改 format/lib.rs、engine/{learner,testkit}.rs、lx-build/counts.rs、learning/tsv/{mod,read,write}.rs、learning/tables/mod.rs 及其现有测试。

**Interfaces:**
- Produces：`lingxi_format::symbols::SENTENCE_START`，根重导出；engine::learner 同名重导出；`counts::START` 用 `pub use lingxi_format::SENTENCE_START as START`。
- 内部校验：`text_ok(text: &str) -> bool`（原 TSV 普通文本规则）、`word_ok(text: &str) -> bool`（text_ok 且不等于句首标记）、`context_word_ok(text: &str, position: usize) -> bool`（text_ok、无空格且标记只能在 position 0）；均 pub(crate)，validation 模块不公开。
- 公开 word_line/count_line/ngram_line 签名不变。实施裁决：调用者均改用共同的词/前文校验后，移除无人使用的 crate 私有 write::text_ok 重导出。

- [x] **Step 1: 写保留位置矩阵与协议断言**

在 write.rs 测试新增 `reserved_marker_is_only_a_leading_context`：

```rust
assert!(word_line(&[lingxi_engine::syllable_id("hao").unwrap()], "<s>", 1).is_none());
assert!(count_line("<s>", 1.0, 1).is_none());
assert!(ngram_line(&["我"], "<s>", 1).is_none());
assert!(ngram_line(&["我", "<s>"], "你", 1).is_none());
assert_eq!(ngram_line(&["<s>", "我"], "你", 1).as_deref(), Some("<s> 我\t你\t1\n"));
assert!(count_line("x<s>", 1.0, 1).is_some());
```

read/tests.rs 对同一字段矩阵验证坏行计数及合法往返；write::render 验证非法行 dropped。tables 原 `<s>` 段/拼接词和 Raw 清链测试保持，并核实非法段之后不自动记录句首转移。format 与 engine/counts 各用字面量断言协议值和重导出相等。

- [x] **Step 2: 跑红灯**

Run：`cargo test -p lingxi-learning reserved_marker`。Expected：当前 word_line/count_line/ngram_line 接受非法标记，新断言失败。

- [x] **Step 3: 实现唯一符号与共同校验**

新增 format 常量及重导出，替换生产定义和 testkit 比较；学习读写与 tables 调共同 helper。创建句首前文的路径使用 context_word_ok，不能使用 word_ok 把合法 `<s>` 清掉。保留现有数值、音节和字节数验证，移除重复文本条件时不扩大合法输入。

- [x] **Step 4: 验证学习与构建兼容**

Run：`cargo test -p lingxi-format`；`cargo test -p lingxi-learning`；`cargo test -p lingxi-engine`；`cargo test -p lx-build counts::`。

Expected：均退出 0；`rg -n 'const (SENTENCE_START|START).*"<s>"' crates tools/lx-build/src` 只有 format/symbols.rs 的生产定义。

- [x] **Step 5: 提交**

提交本任务文件：`fix: 统一句首符号并校验学习表中的合法位置`。

### Task 4: 防止 vocab 和严格 TSV 导入绕过保留文本规则

**Files:** `tools/lx-build/src/vocab.rs`、`commands/import_tsv.rs`；为枚举穷尽匹配同步 `commands/import_rime.rs`、`seed.rs`；新建 `tools/lx-build/tests/reserved_text.rs`。

**Interfaces:**
- Consumes：Task 3 的 format::SENTENCE_START。
- Produces：`DropReason::ReservedText`；保持 `check_entry(&str, &[u16]) -> Option<DropReason>`、`read_vocab(&Path) -> Result<Vec<VocabEntry>>`、`write_vocab(&Path, &[VocabEntry]) -> Result<()>`。
- check_entry 先判断文本精确等于标记，后检查其他规则；write_vocab 完成全部 check_entry 后才创建目录或写文件。

- [x] **Step 1: 写失败测试**

vocab 单测 `reserved_vocab_is_rejected_before_output_changes` 使用有效音节 hao：

```rust
assert_eq!(check_entry("<s>", &[hao]), Some(DropReason::ReservedText));
assert!(write_vocab(&out, &entries_with_reserved_text).is_err());
assert_eq!(std::fs::read(&out).unwrap(), b"sentinel");
assert!(matches!(read_vocab(&input), Err(crate::error::Error::Parse { line: 2, .. })));
```

新增 CLI 测试 `import_tsv_reserved_text_keeps_output`：输入 `"<s>\thao\t100\n"`，命令失败、错误提到 reserved，原 out 字节不变；输出路径不存在时不能创建文件/父目录。

`pack_cannot_bypass_reserved_vocab_check`：直接写五列 vocab（头 `# lx-build vocab v1`，保留词行 `<s>\thao\t100\t1.000000\t0`）、有效 counts 文件；预放 out/report/NOTICE 哨兵。运行 pack，断言失败含输入行号、三个输出字节不变。有效 counts 是必要条件，不能让错误提前发生在缺失输入上。另直接调用 read_vocab 的测试证明 count/keys 共用入口已封住。

- [x] **Step 2: 跑红灯**

Run：`cargo test -p lx-build vocab::`；`cargo test -p lx-build --test reserved_text`。Expected：缺枚举编译失败或现有读写接受保留文本；定位到需求而非坏固定件。

- [x] **Step 3: 实现读写预检**

parse_row 将 ReservedText 映射成明确的 `reserved text <s>` 原因，经现有 read_vocab 加路径行号；write_vocab 预检在构造输出/写磁盘前完成。import-tsv 通过该入口失败，不输出部分成功结果。现有两个容错导入器新增枚举匹配并拒绝条目以保持可编译；专用统计在 Task 5 完成。

- [x] **Step 4: 跑绿灯与原导入回归**

Run：重复 Step 2，再运行 `cargo test -p lx-build --test cli`。Expected：退出 0；普通文本与正常构建行为保持。

- [x] **Step 5: 提交**

提交 `fix: 在词表读写边界拒绝句首保留文本`，只包含本任务文件。

### Task 5: 完成 Rime/seed 容错导入的分类与报告

**Files:** `tools/lx-build/src/{seed,report}.rs`、`commands/{import_rime,import_seed}.rs`、`tests/reserved_text.rs`。

**Interfaces:**
- Consumes：Task 4 的 DropReason::ReservedText、check_entry 与 write_vocab。
- Produces：FileStats、SeedStats 各增加 `pub reserved_text: usize`；Rime Markdown 报告新增同名列与合计；seed stdout 新增 `reserved_text: N`。

- [x] **Step 1: 写原始输入优先分类测试**

`rime_reserved_rows_are_counted_before_reading_inference`：原创字典含三条 `<s>`（有效编码 hao、无编码、非法编码），另一个合法词；报告断言 reserved_text=3、kept=1，不把这三条计入 no_code/unmappable/duplicates；输出不含保留文本词条。Importer::push 直接处理保留项的单测断言一次计数，完整导入不得重复计算。

`seed_reserved_phrases_are_counted_before_length_checks`：临时 phrases 含 `<s>: hao`、`<s>: invalid` 和一个合法原创短语；断言 reserved_text=2，保留项不计入 mismatch/unmappable，stdout 能看到计数。输入字符/主读音固定件有效，避免在读短语前失败。

```rust
assert_eq!(stats.reserved_text, 2);
assert_eq!(stats.mismatch, 0);
assert_eq!(stats.unmappable, 0);
assert!(entries.iter().all(|entry| entry.text != "<s>"));
```

Rime 报告测试断言逐文件与 total 都正确，Markdown 每行列数一致；普通输入 reserved_text=0。测试代码不从真实 Rime 数据复制词条。

- [x] **Step 2: 跑红灯**

Run：`cargo test -p lx-build --test reserved_text`；`cargo test -p lx-build seed::`；`cargo test -p lx-build report::`。Expected：字段尚不存在或统计/输出断言失败。

- [x] **Step 3: 实现早期分类与统计**

在 Rime 处理原始文本后、编码解析/推音之前拒绝标记；Importer::push 保留防御分支，各次调用只有一个终止分支计数。在 seed 取出 phrase 文本后、音节解析/字符数量检查之前拒绝。同步报告表头、分隔行、每文件行、合计及 seed stdout。write_vocab 继续承担最终护栏。

- [x] **Step 4: 跑绿灯和完整工具测试**

Run：`cargo test -p lx-build`。Expected：退出 0，包括原 count→pack 句首计数与正常构建测试；若既有统计字面量需补字段，更新默认值而不减弱断言。

- [x] **Step 5: 提交**

提交 `fix: 报告容错导入中被拒绝的句首保留文本`。

### Task 6: 最终门禁、文档核对与批次交付

**Files:** 新建 `docs/eval/2026-09-26-learning-data-safety.md`；更新主规范、本批 spec 和本计划的完成状态。

**Interfaces:** 消费 Tasks 1–5 的最终代码及测试证据；产出可以回指实际代码提交的验证报告。

- [x] **Step 1: 完成接口与需求核对**

检查本 spec §1–9 每项对应实现/测试，尤其是 Read InvalidData、版本 token、隔离失败、三表零写入、重新加载限制、公开 TSV 格式化函数及直接 pack。核对 LoadReport/LoadBlock/LearnError 全部导出、CLI 文案和 TableSizes 名称；公开资料不依赖私有路线清单才能理解行为。文件超过 800 行须按现有职责拆分。

- [x] **Step 2: 对最终代码运行门禁**

逐条执行并保存结果：

```bash
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
cargo llvm-cov --workspace --fail-under-lines 80
cargo check -p lingxi-engine -p lingxi-learning --target aarch64-apple-ios
cargo audit
uv run --directory tools/corpus pytest -q
git diff --check
```

Expected：全部退出 0，行覆盖率 ≥80%。环境缺组件、依赖缓存或网络权限时按实际错误处理并记录，不写成通过；不得为通过 audit 私自升级依赖。最后一次代码修改后，受影响门禁与最终证据必须重新对应；若只更正文档且没有代码变化，不重复运行相同测试。

- [x] **Step 3: 审查并处理发现**

按用户选择的执行方式完成审查：本会话执行时在此对整个分支做一次独立审查；逐任务子代理执行时保留各任务审查并补整体审查。审查范围是基线 dac05ba 至最终修复代码，覆盖本批 spec 和计划。修复重要发现后重跑对应测试；设计偏离先修订 spec，不能通过削弱断言收口。

- [x] **Step 4: 写验证报告并提交状态**

报告包含最终代码 SHA、工具链、实际命令/退出结果、覆盖率、真实文件保护/恢复结论及已知限制；明确未运行真实语料扫参或性能矩阵。更新 spec 为已实施并引用证据；计划勾选实际完成项。提交 `docs: 记录学习数据安全修复的验收结果`。

- [ ] **Step 5: 交付该批次**

报告代码、文档提交及干净工作区，依仓库规则在条件满足时 fast-forward 合入 main；保持未推送状态，远端交付归总路线 F 批。私有路线账本追加 A 批证据与仍未恢复的历史审查项，不将 B–F 批或缺失 Minor 标成完成。

## 自审覆盖表

| 设计要求 | 实施任务 |
|---|---|
| §1–3 加载/隔离与正常启动 | Task 1 |
| §4 报告、错误接口、CLI | Tasks 1–2 |
| §5 保存预检、生命周期、增量限制 | Tasks 1–2 |
| §6 唯一符号、合法位置、Raw 清链 | Task 3 |
| §7 严格词表入口与容错导入 | Tasks 4–5 |
| §8 主规范、TableSizes、状态 | Task 1 Step 1；Task 6 |
| §9 文件快照、两种输入方案回归、门禁 | Tasks 1–6；Task 2 两方案真实学习往返；既有黄金测试随 workspace tests 执行 |

自审结论：接口名称与类型一致，六个任务覆盖所有批准条款；五条 Review Focus 均分配到明确测试。实施方法为用户批准的 Native；独立审查三项发现均以 RED→GREEN 修复。
