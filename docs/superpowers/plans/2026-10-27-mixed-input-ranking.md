# Mixed Input Candidate Ranking Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 明确中文词条优先，其次精确英语，再保留其他有效 L1 候选；去掉 Raw＋Word 自动拼接，并使英语不进入中文学习。

**Architecture:** 继续由 Rust 候选装配统一排序，直接使用 `Ranked`、`Sentence.parts` 和当前 `Lexicon` 的来源证据，在去重前决定资格。复用 `EnglishIndex` 的 raw-key 精确查询与 `SegmentSource::English`，在学习表写入入口排除英语。Swift 和 FFI 继续使用既有候选身份、分页和选择协议。

**Tech Stack:** Rust workspace（engine、learning、ffi）、现有 TSV 英语资源、macOS Swift Package；不加依赖。

**Spec:** [2026-10-27-mixed-input-ranking-design.md](../specs/2026-10-27-mixed-input-ranking-design.md)，用户已批准；执行时同时阅读本计划与该设计。

## Global Constraints

- 最终顺序：**明确中文词条 → 精确英文词条 → 其他有效 L1 候选**。中文两组内部稳定保序；无英语精确命中时不重排有效中文。
- 明确中文须是真实基础／领域／用户词条，包含中文，全跨度、完整、全 Exact；简拼、补全、模糊音、纠错与临时多词拼句均不满足。合法混合词条不因含拉丁字母而排除。
- 英语仅查剩余 raw keys 的精确词条，沿用资源 display 与既有字符范围，不做前缀补全、大小写键路由或语言猜测。
- 同一路径同时含 `Part::Raw` 和 `Part::Word` 就不展示，有无英文资源均适用；全 Raw 与用户主动选择的中英段保留。没有有效候选时必须有覆盖剩余按键的原文候选。
- 过滤、分类发生在去重丢失证据之前；同文本强证据不被弱路径遮蔽；英语与同文本 Raw 合并后保留 English 身份。
- 英语不写中文词条／counts／ngram，不参与跨语言建词，打断中文 n-gram 链；同次提交的既选中文仍学习。保留既有逻辑 tick，不新增英文学习或清理历史文件。
- Rust 是唯一排序入口；不改 FFI ABI，不在 Swift 重排，不新增全词表扫描、同步 I/O、AI 请求、评分阈值、词库来源或设置项。
- 实施遵守 `CLAUDE.md`、`core/CLAUDE.md`；文件上限 800 行、函数 50 行内。已有超限文件不继续堆积新测试，新增独立测试文件。
- 以下 `[G] cargo …` 均指在仓库根执行 `lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo …`。所有 Cargo 命令包括 fmt 都逐条串行经过锁和 ≥4 GiB 内存门禁；门禁失败停止并记录，不绕过。
- 测试只用原创、样例或内存构造的词条，不提交二进制 `.lx`，不将用户实际学习文件作为固定件。

## Review Focus

1. 弱整句先出现、同文本精确用户词稍后出现：必须保留强词条身份与中文优先资格。Task 1 测试 `exact_identity_survives_earlier_weak_path`。
2. 明确中文超过首屏容量：英语可以到后页，不能挤过任何明确中文。Task 1 `all_exact_words_precede_english_across_page_sizes`，Task 3 验证绝对索引。
3. 英语资源缺失、未命中、所有整句均为混合回退：依然过滤且原文仍可选择。Task 1 `mixed_fallback_filter_is_independent_of_english`。
4. 部分选中文后选英语并落盘重开：中文仍学习，英语不入表、不跨段连接。Task 2 `selected_chinese_then_english_persists_only_chinese`。
5. 翻页／方案切换／AI 旧结果到达后选择：提交必须与当前所见身份一致，英语不能变成 AI anchor。Task 3 覆盖导航、失效与 L2 排除。

## File Map

| 文件 | 职责 |
| --- | --- |
| `core/crates/engine/src/candidates/assemble.rs` | 去重前保留证据、过滤混合回退、稳定分组、英语／Raw 合并 |
| `core/crates/engine/src/candidates/assemble/mixed_input_tests.rs`（新建） | 私有装配证据测试；由 assemble.rs 的测试子模块注册 |
| `core/crates/engine/tests/mixed_input.rs`（新建） | 真实 Engine、全拼／双拼、选择与回退回归 |
| `core/crates/engine/src/engine.rs` | 仅在原文兜底、预编辑或装配调用需要时作小范围接线；不向现有大文件追加测试 |
| `core/crates/learning/src/tables/mod.rs` | English 来源排除和 n-gram 断链 |
| `core/crates/learning/tests/english_isolation.rs`（新建） | Tables 与真实 Engine＋FileLearner 的学习／落盘测试 |
| `core/crates/ffi/tests/mixed_input.rs`（新建） | 原 ABI 的英语身份、分页与选择回归 |
| `core/crates/ffi/src/host/l2/tests.rs` | 验证英语不会成为中文 L2 anchor；必要时独立测试子模块，避免超限 |
| `docs/superpowers/specs/2026-10-27-mixed-input-ranking-design.md` | 已批准状态及实施进度 |
| `docs/superpowers/plans/2026-10-24-unified-english-frequency-refactor.md` | 标注本次覆盖的旧排序／学习规则 |

不预先改动分词、束搜索、中文 Scorer、词库资源或 Swift 生产代码。`Sentence.parts` 足以在装配层过滤；若修改 sentence 生成会改变预编辑或有效 N-best，优先留在装配层处理，不扩大搜索算法范围。

---

### Task 1: 修正候选证据、过滤与英语位置

**Files:** 上表前四项；现有参考测试在 `core/crates/engine/src/candidates/assemble.rs`、`core/crates/engine/src/engine.rs:695`。

**Interfaces:**

- Consumes: `Ranked { word_id, key_span, exact, complete, … }`、`Sentence { parts, all_exact, key_span, single_word, … }`、当前 `Lexicon<'_>`、`EnglishIndex::lookup(&self, raw_key: &str) -> Option<EnglishEntry<'_>>`。
- Produces: 保持 `assemble(sentences: &[Sentence], ranked: &[Ranked], lexicon: &Lexicon<'_>) -> Vec<Candidate>` 与 `assemble_with_english(sentences: &[Sentence], ranked: &[Ranked], lexicon: &Lexicon<'_>, english: Option<&EnglishIndex>, raw_keys: &[u8], visible_limit: usize) -> Vec<Candidate>` 的调用契约；`visible_limit` 不再用于让英语反超中文。
- `Candidate.kind`、`text`、`key_span` 和用户词 id 仍是后续选择与学习的输入，不增对外类型。

- [x] **Step 1: 添加失败测试。** 新私有子模块访问 assemble 的类型；复用现有 `english` 资源格式与 `full_span_ranked` 固定件思路，直接构造真实来源证据。公开引擎测试使用 `Base::from_dictionary`、`Base::with_english`、`engine::testkit::user_dictionary(rows: &[(&str, &str)]) -> Dictionary`、`sample_base_with_lm`，通过 `Engine::handle(KeyEvent::Char(_))` 输入，通过 `Engine::resolve` 读文本，不重写排序算法。

测试名称与核心断言如下；表中的向量是最终候选文本顺序，额外断言身份和跨度。

| 测试 | 固定件与断言 |
| --- | --- |
| `exact_english_precedes_weak_chinese` | `app/net/application/wall` 各有英语、无明确中文，英语第 0；分数更高的简拼／补全／模糊音／纠错／多词全 Exact 整句都在后面 |
| `exact_chinese_word_precedes_english` | 全拼 `an/can/women` 对“安／餐／我们”；小鹤 `hove/bung` 对“或者／不能”；分数或英语 frequency 不能改变分组 |
| `exact_identity_survives_earlier_weak_path` | 同文本弱整句先出现，后有全跨度精确用户词；只一条，保留 `TextRef::Static` 的用户 id；同文本不同读音、模糊／纠错路径不能冒用身份 |
| `all_exact_words_precede_english_across_page_sizes` | 10 条不同文本精确中文后才是英语；visible_limit 取 1、5、8、16 时英语绝对位置均为 10 |
| `mixed_fallback_filter_is_independent_of_english` | Raw＋Word 路径在资源 None、空索引、未命中、命中四种情况都不展示；纯词条 `T恤`、纯 Word 多词句、纯 Raw 不误删 |
| `english_replaces_identical_raw_identity` | raw `app` 与英语 display `app` 只一条，kind 为 English、跨度为 3；资源 display `App` 沿用资源大小写 |
| `no_english_keeps_valid_chinese_order` | 无精确英语时，过滤后其余中文相对顺序与原列表一致；`ap` 不补全为 `app` 或 `application` |
| `filtered_empty_list_retains_selectable_raw` | 全混合回退、空 ranked 时，非空原始输入有 Raw；空输入仍空；原文选择提交精确 raw keys |

在 `core/crates/engine/tests/mixed_input.rs` 定义复用 helper `fn type_keys(engine: &mut Engine, keys: &str) -> Frame`，实现只逐键调用真实 `handle`。核心断言示例：

```rust
assert_eq!(frame.candidates[0].kind, CandidateKind::English);
assert_eq!(engine.resolve(&frame.candidates[0].text), "app");
assert_eq!(frame.candidates[0].key_span, 3);
let selected = engine.handle(KeyEvent::Select(0));
assert_eq!(selected.commit.as_deref(), Some("app"));
```

- [x] **Step 2: 运行 RED。** `[G] cargo test -p engine candidates::assemble`，然后 `[G] cargo test -p engine --test mixed_input`。预期因当前英语位置、混合路径或身份断言失败；编译错误、0 tests、门禁阻塞不算行为 RED。
- [x] **Step 3: 实现最小装配变更。** 在按文本合并前，用来源为每个候选保留“真实中文完整精确词条”资格；同文本存在强词条证据时采用其候选身份。过滤含 Word 又含 Raw 的自动路径；纯 Raw 与词库混合词不靠字符串正则区分。有英语精确命中时稳定输出三组，移除 `min(visible_limit - 1)` 强制首屏规则；英语同文本 Raw 合并时保留 English。无英语命中只过滤、保序。不得为了分类扫描整本词典；使用已生成的 ranked 和词典精确身份查询。
- [x] **Step 4: 补原文兜底并验证消费。** 原始输入非空且最终无候选时构造全跨度 Raw；保持 `build_preedit` 的 raw 序列与编辑边界。用 Engine 回归 Space、Select、部分中文选择后的英语查询、Backspace、Escape、Enter；英语选择不得错误沿用旧 `sentences[0]` 的混合路径。
- [x] **Step 5: 运行 GREEN。** 重跑 RED 命令，再运行 `[G] cargo test -p engine`。修订旧 `english_is_after_clean_full_span_but_kept_in_the_visible_page` 与 `exact_english_candidates_use_raw_keys_and_stay_visible` 的首屏断言，使其验证新中文优先规则；保留 raw-query、大小写 display、无补全断言。所有现有去重／用户身份／增量等价测试须通过。
- [x] **Step 6: 提交。** 只 stage 本任务文件，`git commit -m "fix(engine): prioritize exact words in mixed input"`。

### Task 2: 隔离英语与中文学习

**Files:** `core/crates/learning/src/tables/mod.rs`；新建 `core/crates/learning/tests/english_isolation.rs`。参考 `core/crates/learning/tests/engine_roundtrip.rs`；不向已超限的 `tables/tests.rs` 添加测试。

**Interfaces:**

- Consumes: Task 1 的真实 `CandidateKind::English`；现有 `candidate_segments` 将其转为 `CommittedSegment { source: SegmentSource::English, syllables: Vec::new(), … }`。
- Produces: 保持 `Tables::apply(&mut self, commit: &Commit, config: &LearnerConfig)`、`Tables::to_rows(&self) -> Rows`、`FileLearner::open` 和 `Engine::persist` 契约，不增 TSV 文件或列。

- [x] **Step 1: 写表层失败测试。** 使用真实 `Tables`、`Commit` 与 `LearnerConfig::default()`；构造中文→English→中文的段序列及合法中文 syllables，检查导出的 `Rows`。只检查新增学习，不要求 tick 不变，不假设旧英语数据被清理。

```rust
// english_segments_do_not_enter_chinese_tables
assert!(rows.words.iter().all(|row| row.text != "app"));
assert!(rows.counts.iter().all(|row| row.text != "app"));
assert!(rows.ngrams.iter().all(|row| {
    row.word != "app" && row.context.iter().all(|text| text != "app")
}));
// english_breaks_the_ngram_chain
assert!(!rows.ngrams.iter().any(|row| {
    row.context == vec![String::from("我")] && row.word == "好"
}));
assert!(rows.counts.iter().any(|row| row.text == "我"));
assert!(rows.counts.iter().any(|row| row.text == "好"));
```

- [x] **Step 2: 运行 RED。** `[G] cargo test -p learning --test english_isolation`，确认当前 English 被学习的实际断言失败。
- [x] **Step 3: 最小修复。** 在 `Tables::learn_segment(&mut self, segment: &CommittedSegment, chain: &mut Vec<u32>, config: &LearnerConfig)` 入口将 `SegmentSource::English` 与 Raw 一样断链后返回，不能提前返回整个 `apply`。保留每次正向提交 tick 递增、容量维护与其他段学习。确认现有 joined 构造已排除 English，未发现实际越界前不改其协议或全局文本校验器。
- [x] **Step 4: 添加真实集成测试 `selected_chinese_then_english_persists_only_chinese`。** 用 tempfile、真实 `FileLearner`、带英语资源的 Base；在全拼和小鹤分别部分选择中文，再对剩余 raw keys 选择英语。断言提交文本、中文 counts 存在、无英语词条／counts／ngram、无跨英语 joined。persist 后读 TSV 并重开：数据仍满足这些断言，中文词可继续学习。另以连续 20 次英语选择确认不会积累英语条目；中文学习和用户词重建原有回归继续通过。
- [x] **Step 5: 运行 GREEN。** `[G] cargo test -p learning --test english_isolation`、`[G] cargo test -p learning --test engine_roundtrip`、`[G] cargo test -p learning` 逐条通过。将既选中文与英语共同提交的测试也用于确认不能简单丢弃整个 Commit。
- [x] **Step 6: 提交。** `git commit -m "fix(learning): exclude English from Chinese statistics"`，仅包含本任务文件。

### Task 3: 验证宿主身份、失效与实际输入

**Files:** 新建 `core/crates/ffi/tests/mixed_input.rs`；必要的 `core/crates/ffi/src/host/l2/tests.rs` 测试；本计划、设计文档和被修订的 2026-10-24 旧计划。不改 ABI 或新增 Swift 英语排序。

**Interfaces:**

- Consumes: Tasks 1–2 的引擎顺序和 English 学习边界；`LxHostConfig.english_path`、`lx_host_create`、`lx_host_process`、既有 `LxEvent`、`LxFrame` 和候选选择 freshness 协议。
- Produces: 原 ABI 的真实集成测试与实际验证记录。FFI 测试沿用 `core/crates/ffi/tests/host.rs` 的 sample `.lx`、临时英语资源、`feed_chars` 和读取 frame 的方式；不扩大公共 testkit API。

- [x] **Step 1: 添加 FFI 集成测试。** 验证 `app/net/application/wall` 在无明确中文的固定件中领先且携带 English 身份；10 条明确中文后英语跨页时，翻页、高亮、Space 与绝对索引 Select 均提交所见文本。输入／方案切换后，通过现有带身份的候选选择入口提交旧 generation，必须被拒绝；不向普通 `LxEvent` 新增身份字段。无资源时没有英语却仍能选原文。与真实 Engine 结果逐条比较 kind、text、span，不能在测试里再实现一套排序。
- [x] **Step 2: 验证 AI 边界。** 在现有 host L2 测试固定件中加入英语在首位和后页的场景，确认生成的中文 AI 预览／anchor 不包含英语；内部快照保留 Raw 占位，与完整 L1 列表同长以保持索引。输入改变后的旧 L2 返回不改变当前英语选择身份。AI 关闭和离线无需网络仍能获得相同 L1 顺序。针对新增测试跑 RED／GREEN；若既有实现已满足，记录首次即 GREEN，不虚构失败。
- [x] **Step 3: 运行宿主回归。** `[G] cargo test -p ffi --test mixed_input`、`[G] cargo test -p ffi --test host`、`[G] cargo test -p ffi --lib host::l2` 逐条通过。对当前构建的 FFI archive 运行 `apple/macos` 的 `LeadEnglishPanelTests`、`CandidateNavigationTests` 和 `SelectCandidateBridgeTests`，确认执行用例数大于 0。Swift 测试遵守该包现有 `LINGXI_FFI_ARCHIVE` 和内存 guard 约定，不误用安装版旧 archive。
- [ ] **Step 4: 全量静态与 Rust 门禁。** 依次运行 `[G] cargo fmt --all --check`、`[G] cargo clippy --all-targets --all-features -- -D warnings`、`[G] cargo test --workspace`、`[G] cargo llvm-cov --workspace --fail-under-lines 80`、`[G] cargo audit`、`[G] cargo check -p engine --target aarch64-apple-ios`。缺工具／target 或既有失败如实记录；未通过的必要门禁不得标完成。不运行无关的 Bun/OpenCode 检查。
- [ ] **Step 5: 实际 macOS 输入与性能。** 用当前构建及真实安装资源回放截图四词、`an/can/women`、小鹤 `hove/bung`，横／竖候选布局分别验证 Space、数字、Tab 后 Space、点击、分页、回车原始编码；Tab 按当前规范只移动选词，不直接提交。实际词库若有明确中文命中，按中文优先验收，不硬编码四词永远第 1。记录完整顺序、提交文本、资源版本和输入方案；桌面环境不可用时将这部分标为未验证。

按现有性能入口补充同一批混输回放，变更前后以相同构建模式／词库／机器采样，分别记录按键处理和首次候选可见的 P50/P95/P99。验收基线为按键处理 P95 ≤5 ms、L1 首次候选可见 P95 ≤20 ms；离线 Engine 计时不能冒充 UI 首次可见耗时。无实测不得声称达标。

- [x] **Step 6: 同步文档并自查。** 设计标注已批准及实际实施状态；旧计划顶部链接本设计，明确 `clean Chinese full-span` 与“英语必须进入首屏”被覆盖，English 不写中文学习，旧计划的独立资源／精确查询／身份边界继续有效。逐项核对设计验收表，汇报改动、真实测试结果、手动／性能未验证项。
- [x] **Step 7: 提交。** `git commit -m "test(input): verify mixed input selection and isolation"`，仅 stage 本任务测试、文档及测试暴露的必要修复。用户批准部署或安装前仅准备可审阅构建，不主动替换其正在运行的输入法。

## Execution Handoff

三个任务按顺序执行；候选证据与学习写入都在 Rust 内，测试依赖同一候选契约，拆成并发修改收益有限。推荐 **Native**：在当前会话逐项实施，最后使用一名独立 reviewer 审查整组变更。若用户选择 Subagent-driven，则每项完成后由新的 reviewer 检查再开始下一项，并在最后整体审查。

测试 helper 在新文件内实现，只有多个测试复用时才提取；表中的断言应落到真实候选／学习输出，不将测试中的预期分类函数用于生产排序。

计划状态：用户选择 Native，三个任务的核心实现及自动回归已完成；其后按用户要求快进合入 `main`，原开发 worktree／分支已删除。主线全量格式、严格 Clippy、Rust／Swift／Python 测试通过，UI 延迟测量完成；按键 P95 尚未达到 5 ms，完整 audit 的联网 yanked 查询与外部 IMK 客户端验收未标通过。当前结果见 [主线集成与验证记录](2026-10-27-main-integration-verification.md)。

## Verification Record — 2026-10-27

以下保留合并前开发分支阶段的历史记录，原格式／Clippy 阻塞及未测量状态已由上面的主线验证更新。

当时的代码位于 `mixed-input` 分支、`.worktrees/mixed-input`。候选装配、学习入口及 FFI 接线均复用现有协议，没有新增依赖或修改 Swift 生产代码。主要实施提交：`aa60ed5`（候选规则）、`76a9d04`（英语学习隔离）；宿主验证及必要修复随本记录提交。

### 实施澄清与审查修复

- 自动混合路径过滤后，如果仅剩部分跨度中文，提供完整 Raw 首选，保留引擎首选覆盖剩余输入的约定，中文前缀仍可选。预编辑按最终首选而非旧最佳整句分段。
- 独立审查发现：在 L2 快照中直接跳过 English 会使后续中文的绝对索引左移。现保留为 Raw 占位，中文 AI 预览继续排除它。新增真实“英语首位＋后续中文组合句置换”测试，验证投影索引、显示首项与选词提交；临时恢复旧跳过行为后出现 `None != Some(1)`，恢复修复后通过。
- 延续 anchor 的英语排除同时有有效中文正例，避免仅因固定件不满足其他门禁而得到空结果。另一轮独立复审超时，未取得最终结论，不将其计作审查通过。
- 修正旧 L2 所有权测试的固定件，明确预热目标用户词身份；旧场景原先未可靠构造其要断言的用户词身份。

### 自动验证

最终日志位于工作树 `.superpowers/sdd/2026-10-27-mixed-input-ranking/`（本地忽略目录，不提交构建输出）。所有 Cargo 检查均经过本计划的锁和内存门禁。

| 检查 | 结果与证据 |
| --- | --- |
| `cargo test --workspace` | 1,747 通过、0 失败、3 忽略；`final-workspace.log` |
| `cargo llvm-cov --workspace --fail-under-lines 80` | 通过，行覆盖率 93.25%；`final-coverage.log` |
| engine＋learning 严格 Clippy（all targets/features） | 通过；`final-clippy-scoped.log` |
| ffi 的 lib、mixed_input、host Clippy | 通过；仅为依赖中原有 `collapsible_if`／`too_many_arguments` 两类问题指定 allow，非全仓库严格通过；`final-clippy-ffi-scoped.log` |
| 当前构建的 FFI＋Swift 三组测试 | 33 项实际执行并通过：面板 15、导航 14、桥接 4；显式 `LINGXI_FFI_ARCHIVE` 指向当前 debug archive；`final-swift.log` |
| `cargo check -p engine --target aarch64-apple-ios` | 通过；`task3-ios.log` |
| 依赖漏洞扫描 | `cargo audit --no-fetch --no-yanked` 通过：已加载 1,380 条公告，扫描 90 个依赖；`final-audit-offline.log`。完整 audit 的联网撤回包检查超时，不能称完整审计通过 |

### 未完成的验收

- 全量 `cargo fmt --all --check` 被 8 个未修改的既有文件阻塞：ai 的 correction_transaction、keyboard_correction_contract、l2_provider_contract；ffi 的 ai_host/exports、ai_host/l3_observation、ai_wire/l2_overlay、cloud_l2_end_to_end、l3_commit_ledger。仅格式化本次修改，不混入无关重排；详见 `final-fmt.log`。
- 全量严格 Clippy 被原有 `ai/src/l2_contract.rs` 的 `collapsible_if`、`too_many_arguments` 阻塞；继续检查 ffi all-targets 时还可见原有 `ffi/tests/ai_host_support/mod.rs:21` 的 `unused import: wire::*`。本次新增测试发现的 Iterator::last 告警已修复，保持逐键执行语义。
- 未安装／替换正在运行的系统输入法；未进行真实 IMK 客户端的横竖布局、点击、数字选词与截图四词回放。Swift 与 FFI 自动测试不等同系统级输入验收。
- 未测量按键处理和 UI 首次候选可见的 P50／P95／P99，不声称达到性能基线。历史英语学习数据未迁移或清理。
