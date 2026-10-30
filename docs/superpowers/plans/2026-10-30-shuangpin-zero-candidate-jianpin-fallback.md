# 双拼零中文候选简拼回退 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 双拼正常中文候选为空时，按当前双拼方案逐键简拼重查，同时保持正常候选、全拼和原始键上屏行为不变。

**Architecture:** 在 pinyin/DAG 增加独立的单键 `Abbrev` 路径枚举，在前缀候选层复用现有查词和排序。`Engine::candidate_list` 先计算正常结果，只有没有普通中文候选时才执行第二遍并重新装配；不修改正常 Lattice 或用户配置。

**Tech Stack:** Rust、Cargo、现有 pinyin/engine DAG 与候选装配、Bun 无关。

**Spec:** `docs/superpowers/specs/2026-10-30-shuangpin-zero-candidate-jianpin-fallback-design.md`

## Global Constraints

- 不把双拼原始键当作全拼首字母；小鹤 `i` 在回退中仍表示 `ch`。
- 回退只针对当前剩余的一个双拼键对（两个原始字母键）；更长输入保持既有英文补全行为。
- 不修改全拼 `jianpin_enabled = false` 的既有行为；全拼 `nh` 仍不得命中“你好”。
- 正常结果有任何 `Sentence` / `Word` / `Char` / `Completion` 中文候选时不得回退；在一个双拼键对的零中文场景中，Raw、English、Emoji 不阻止回退。
- 回退不额外读取 `jianpin_enabled`，开启和关闭常规简拼时契约一致。
- 复用现有最大词长、路径上限、词典／用户词、上下文、个人权重和候选装配；不新增配置、I/O、线程或持久状态。
- Enter 始终提交 `raw_input`；中文候选选择继续走既有学习与部分选择路径。
- 遵守项目 Rust 风格：避免 `else`、不必要抽象和重复验证；测试从 `core` 目录运行。

## Review Focus

- 正常完整或部分中文候选存在时，结果必须逐项保持原样：Task 2 `normal_chinese_candidates_suppress_fallback`。
- 合法完整双拼键对但词典无结果也必须回退：Task 2 `valid_pair_without_dictionary_result_uses_fallback`。
- 回退候选的完整／部分选择、中文学习和 Raw Enter 不得分叉：Task 2 `fallback_selection_learning_and_raw_enter_keep_contracts`。
- 分隔符、非法键、奇数键和路径上限不得 panic 或伪造音节：Task 1 pinyin/DAG 边界测试与 Task 2 失败兜底测试。
- 英文不得压住完整中文回退候选，全拼也不得意外获得该回退：Task 2 `fallback_chinese_precedes_english_and_quanpin_stays_unchanged`。

---

### Task 1: 双拼单键回退路径与查词

**Files:**
- Modify: `core/crates/pinyin/src/shuangpin/mod.rs`
- Modify: `core/crates/pinyin/src/scheme.rs`
- Modify: `core/crates/engine/src/dag.rs`
- Modify: `core/crates/engine/src/candidates/prefix.rs`

**Interfaces:**
- Produces: `pinyin::shuangpin::fallback_edges_at(scheme: &Scheme, keys: &[u8], at: usize) -> Vec<Edge>`；每个键调用 `decode_single`，生成 `len = 1` 的 `Abbrev`；紧跟的 `'` 折进边长，独立 `'` 生成 `SyllableSpec::SEPARATOR`，非法键／越界返回空。
- Produces: `InputScheme::shuangpin_fallback_edges_at(&self, keys: &[u8], at: usize) -> Vec<Edge>`；双拼委托上项，全拼返回空。
- Produces: `dag::shuangpin_fallback_paths_from(scheme: InputScheme, keys: &[u8], start: usize, max_syllables: usize, cap: usize) -> Vec<SpanPath>`；复用 `Walker`，不生成模糊音或纠错路径。
- Produces: `prefix::shuangpin_fallback_rank(scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8], ctx: Context) -> Vec<Ranked>`；与正常 `rank` 共用查词、`Ranked` 构造和 `merge`。

- [ ] **Step 1: 写 pinyin/DAG/prefix 失败测试**

在现有测试模块中加入：
- `fallback_edges_decode_each_key_with_the_active_shuangpin_table`：小鹤 `ap` 的两个偏移分别得到 `a`、`p` 范围；`in` 偏移 0 得到 `ch` 范围；正常 `edges_at(ap, 0)` 仍为空。
- `fallback_edges_handle_separator_invalid_and_out_of_bounds_keys`：撇号边、折入撇号的边长、非法键和 `usize::MAX`。
- `shuangpin_fallback_paths_respect_limits_and_quanpin_is_empty`：路径边界全为单键（撇号除外），遵守 `max_syllables` / `cap`，全拼为空。
- `fallback_rank_uses_existing_dictionary_and_context_scoring`：用小鹤 `ap` 词库“阿婆 `a po`／阿潘 `a pan`”验证能查出且经 `merge` 排序，全拼相同原始键不查词。

- [ ] **Step 2: 运行测试并确认因接口缺失而失败**

Run: `cd core && cargo test -p pinyin fallback_ && cargo test -p engine fallback_`
Expected: 编译失败，明确缺少新的 fallback 接口或行为断言失败。

- [ ] **Step 3: 实现独立回退取边与路径枚举**

在 `shuangpin/mod.rs` 实现 `fallback_edges_at`，在 `scheme.rs` 增加 `InputScheme` 包装。`dag.rs` 让 `Walker` 使用正常／双拼回退两种内部取边模式；正常 `paths_from` 的签名、顺序、纠错和模糊音行为不变，回退入口不跑 correction 第二遍。

- [ ] **Step 4: 复用前缀查词与排序**

把正常 `rank` 中“路径 → `Ranked` → `merge`”的共用部分收束为私有辅助函数；`shuangpin_fallback_rank` 只替换路径来源。不得复制评分公式或另建候选类型。

- [ ] **Step 5: 运行聚焦与既有回归**

Run: `cd core && cargo test -p pinyin && cargo test -p engine --lib dag:: && cargo test -p engine --lib candidates::prefix::`
Expected: 全部 PASS，尤其正常双拼键对、末尾单键、全拼简拼开关与 DAG 上限测试不变。

- [ ] **Step 6: 提交本任务**

```bash
git add core/crates/pinyin/src/shuangpin/mod.rs core/crates/pinyin/src/scheme.rs core/crates/engine/src/dag.rs core/crates/engine/src/candidates/prefix.rs
git commit -m "feat(core): add shuangpin fallback spelling paths"
```

### Task 2: Engine 零中文候选第二遍与端到端契约

**Files:**
- Modify: `core/crates/engine/src/engine.rs`（`candidate_list`）
- Test: `core/crates/engine/tests/shuangpin_input.rs`

**Interfaces:**
- Consumes: Task 1 的 `prefix::shuangpin_fallback_rank`。
- Produces: 不改变公共 Engine API；`candidate_list` 在正常结果无普通中文候选且回退查词非空时返回 `sentences = []` 与回退装配候选，否则逐字返回正常结果。

- [ ] **Step 1: 写端到端失败测试**

在 `shuangpin_input.rs` 增加带“阿婆／阿潘／阿片／啊／常年／承诺／车内／成年／吃奶／潮男／回程／你好”的独立小鹤词库 fixture，以及 `texts` 辅助复用：
- `zero_chinese_candidates_fall_back_for_jianpin_on_and_off`：两种开关下 `ap` 都含“阿婆／阿潘”，`in` 都含“常年／承诺”，且首候选为完整中文。
- `valid_pair_without_dictionary_result_uses_fallback`：`hc` 正常解码 `hao` 但 fixture 无该词，回退命中“回程 `hui cheng`”。
- `normal_chinese_candidates_suppress_fallback`：正常完整中文与只有部分覆盖中文时，均不出现额外回退词，候选与正常路径一致。
- `fallback_chinese_precedes_english_and_quanpin_stays_unchanged`：附英文 `in` 资源时完整中文回退候选在英文前；全拼关闭简拼 `nh` 不命中“你好”。
- `fallback_selection_learning_and_raw_enter_keep_contracts`：选择“阿婆”提交并记录一次中文学习；选择单键覆盖“啊”只成段并留下 `p`；Enter 分别提交原始 `ap` / `in`，不产生中文学习。
- `failed_fallback_preserves_raw_and_never_panics`：无法 `decode_single` 的输入、奇数键和分隔符输入保持现有 Raw／English 兜底。

- [ ] **Step 2: 运行测试并确认当前实现失败**

Run: `cd core && cargo test -p engine --test shuangpin_input`
Expected: 新增 `ap` / `in` 等断言 FAIL；既有双拼测试 PASS。

- [ ] **Step 3: 在 `candidate_list` 接入仅零中文候选的第二遍**

保留当前 `sentences`、正常 `rank`、completions 和第一次装配。若第一次结果已有 `Sentence` / `Word` / `Char` / `Completion`，立即返回。否则调用 `shuangpin_fallback_rank`；为空则返回第一次结果，非空则以空 sentences 和回退 ranked 再调用 `assemble_with_resources`，保持英文、Raw、Emoji 的既有装配规则。

- [ ] **Step 4: 运行新增测试与相关回归**

Run: `cd core && cargo test -p engine --test shuangpin_input && cargo test -p engine --test mixed_input && cargo test -p engine --lib jianpin_disabled`
Expected: 全部 PASS；正常中英文混输、Raw Enter 和全拼关闭简拼行为无回归。

- [ ] **Step 5: 运行完整验证**

Run: `cd core && cargo fmt --check && cargo test -p pinyin -p engine && cargo clippy -p pinyin -p engine --all-targets -- -D warnings`
Expected: 全部 PASS，无格式或 Clippy 错误。

- [ ] **Step 6: 更新设计状态并提交**

把 spec 状态从“待用户批准”更新为“已批准并实施”，记录实际验证命令；不宣称完成原生函数体反编译。

```bash
git add core/crates/engine/src/engine.rs core/crates/engine/tests/shuangpin_input.rs docs/superpowers/specs/2026-10-30-shuangpin-zero-candidate-jianpin-fallback-design.md
git commit -m "fix(core): fall back to shuangpin abbreviations without Chinese candidates"
```
