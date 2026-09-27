# 同文本用户词候选身份 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让全精确的同文本整句在原候选位置承接已有可见用户词的身份，使上屏继续学习这个词。

**Architecture:** 整句保留现有评分、K 条选择和预编辑路径，只增加“路径全精确”的内部标记。候选组装用整句各弧的规范音节键，在可见用户词典中按读音和文本精确查找；命中时输出用户词 `Static` 候选，现有上屏流程随之生成单段点选记录。

**Tech Stack:** Rust workspace；`lingxi-engine`、`lingxi-learning`、`lingxi-cli`；现有样例词库与真实 `data/out/base.lx`。

**Spec:** `docs/superpowers/specs/2026-09-27-candidate-identity-design.md`。执行前读该文件及主规范 §7.3–7.5、§8.1–8.2、§11、§13。

## Global Constraints

- 保持 `Candidate`、`Learner` 的公开类型和学习 TSV v1 格式；不新增依赖、文件 I/O、缓存或时钟。
- 保持整句得分、K = 3、R1 分层、R2/R3 归并键、`MAX_CANDIDATES`、句首 μ 与热度衰减。
- 只认**当前可见用户词典**里的同文本同规范音节词；`Lexicon::find` 先查 base，不能用于此匹配。
- 路径须全部为 `Exact` 词弧且覆盖全部剩余键；`Fuzzy`、`Correction`、`Abbrev`、`Partial`、`Raw` 不触发。
- 隐藏词仍经手动逐段点选复活；当前真实词库补全排序不调整。

## File Structure

| 文件 | 职责 |
|---|---|
| `crates/lingxi-engine/src/lexicon.rs` | 仅查可见用户词的同音同字词 |
| `crates/lingxi-engine/src/candidates/sentence.rs` | 记录整句是否全精确；保留原路径与预编辑信息 |
| `crates/lingxi-engine/src/candidates/assemble.rs` | 同位替换候选身份，沿用文本去重 |
| `crates/lingxi-engine/tests/learning.rs` | FakeLearner 核对候选与 Commit 语义 |
| `crates/lingxi-learning/tests/engine_roundtrip.rs` | 真实建词、热度、转移、隐藏复活和落盘重开 |
| `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md` | 主规范回写 |
| `docs/eval/2026-09-27-candidate-identity.md` | 最终证据与范围 |
| 私有仓库 `../docs/decisions/2026-09-26-engine-backlog-audit.md` | H19/H26/H27/H29 状态 |

## Review Focus

1. 同文本但不同规范读音：不得把候选记成另一读音的用户词；Task 2 的 `same_text_different_reading_keeps_sentence_identity`。
2. R1 同层的纠错/模糊路径：不因 `abbrev == partial == 0` 被当作全精确；Task 2 的 `non_exact_sentence_never_adopts_user_identity`。
3. Raw 和部分覆盖：不得产生用户词候选身份或超出剩余键数的 `key_span`；Task 2 的 `raw_and_partial_paths_do_not_promote`。
4. 用户词在上屏后重建词典、id 变化：末词仍指向正确文本和读音；Task 3 的 `promoted_word_reresolves_after_epoch_change`。
5. 隐藏词没有可见 id：不能悄悄被匹配；手动再拼能复活；Task 4 的 `hidden_word_requires_manual_rejoin_before_promotion`。

---

### Task 1: 可见用户词精确查找与主规范

**Files:** Modify `crates/lingxi-engine/src/lexicon.rs`; modify `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`。

**Interfaces:** Produce `Lexicon::find_user(&self, syllables: &[u16], text: &str) -> Option<WordId>`；只返回带 `USER_WORD_TAG` 的可见用户词 id，规范键无效时返回 `None`。

- [ ] **Step 1: 写失败测试。** 在 `lexicon.rs` 测试模块加 `find_user_only_reads_visible_user_book`：base 中有同音同字时仍返回 `None`；用户词典中命中返回 `Some(user_id(0))`；同字异音、空键、超过 `MAX_SYLLABLES`、无 user 均返回 `None`。
- [ ] **Step 2: 运行红灯。** `cargo test -p lingxi-engine find_user_only_reads_visible_user_book`；预期因方法不存在而编译失败。
- [ ] **Step 3: 实现接口。** 复用 `Lexicon::find` 的精确 `SyllableSpec` 查找方式，但只读 `self.user`，仅接受下标 `< USER_WORD_TAG`，按词典既有顺序取第一个匹配文本的 id。
- [ ] **Step 4: 运行绿灯。** 同一测试通过。将 B 批规则回写主规范 §7.3–7.5、§8.1–8.2、§11、§13，并清除 §13 “留给后续 spec” 的旧结论；历史评测数字不改。
- [ ] **Step 5: 提交。** `git add crates/lingxi-engine/src/lexicon.rs docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`；`git commit -m "feat: 精确查找可见用户词并同步候选规范"`。

### Task 2: 整句精确性与原位身份替换

**Files:** Modify `crates/lingxi-engine/src/candidates/sentence.rs`、`crates/lingxi-engine/src/candidates/assemble.rs`。

**Interfaces:** Consume Task 1 的 `Lexicon::find_user`；`Sentence` 增加内部使用的 `all_exact: bool`。`assemble(sentences, ranked, lexicon) -> Vec<Candidate>` 签名不变。

- [ ] **Step 1: 写失败测试。** 在两个模块的现有测试中加 `same_text_user_word_replaces_sentence_in_place`，断言“豪的”保留原索引与 `key_span`、只有一个同文本候选、其 `TextRef::Static` id 是用户词、`kind == Word`，首位整句的 `bounds` 不变。加 Review Focus 中 Task 2 的三个反例，分别断言不同读音、各类非精确弧与 Raw/部分覆盖不替换；单词弧沿原退化路径。
- [ ] **Step 2: 运行红灯。** `cargo test -p lingxi-engine same_text_user_word_replaces_sentence_in_place` 和三个反例过滤测试；新正例至少一项失败，记录原因。
- [ ] **Step 3: 实现最小改动。** `from_trace` 仅当每条弧有词且 `arc.spelling.is_exact()`、末弧结束处等于 `keys.len()` 时置 `all_exact`；`assemble` 对多词、全精确整句按 `parts` 顺序拼接 `lexicon.key_of`，调用 `find_user`，命中则在原槽输出用户词 `Static/Word`。保留 `sentences` 和前缀/补全归并、按文本去重的原次序。
- [ ] **Step 4: 运行绿灯与局部回归。** `cargo test -p lingxi-engine` 全通过；检查无 learner 的整句与补全黄金用例顺序未变。
- [ ] **Step 5: 提交。** `git add crates/lingxi-engine/src/candidates/sentence.rs crates/lingxi-engine/src/candidates/assemble.rs`；`git commit -m "fix: 同位保留整句中的用户词身份"`。

### Task 3: FakeLearner 上屏归属

**Files:** Modify `crates/lingxi-engine/tests/learning.rs`。

**Interfaces:** Consume Task 2 的候选行为与现有 `LearnLog::commits()`、`Engine::last_commit()`；不改公开上屏接口。

- [ ] **Step 1: 写跨层测试。** `same_text_sentence_commits_as_one_selected_user_word`：复用 Task 2 已确认有两词整句路径的样例，用 `FakeLearner` 的个人 bigram 使它胜出；全拼 `haode` 与小鹤 `hcde` 均检查原位候选 id、空格上屏为单个 `SegmentSource::User(id)` 且 `selected`、规范键 `hao de`、`joined == None`、末词是该 id。另测有前词时 `Commit.context` 为该词，学习关闭时无新回调。`promoted_word_reresolves_after_epoch_change` 用 `FakeLearner.on_commit_swap` 在这次上屏后换一份仍含该词、但 id 顺序不同的用户词典，断言末词重新解析后的文本、规范键和新 id。
- [ ] **Step 2: 运行定向测试。** `cargo test -p lingxi-engine --test learning same_text_sentence_commits_as_one_selected_user_word`；Task 2 若已覆盖上屏身份，本测试可直接通过。失败时记录具体断言。
- [ ] **Step 3: 若失败，修 Task 2 漏掉的接线。** 不在 `commit.rs` 新增特殊分支；若需额外生产代码，先对照 spec 确认仅为身份替换接线。
- [ ] **Step 4: 运行绿灯。** `cargo test -p lingxi-engine --test learning` 通过，记录全拼与小鹤两方案的 Commit 证据。
- [ ] **Step 5: 提交。** `git add crates/lingxi-engine/tests/learning.rs` 及必要的 B 批代码文件；`git commit -m "test: 验证同文本用户词的上屏归属"`。

### Task 4: 真实学习层往返与隐藏复活

**Files:** Modify `crates/lingxi-learning/tests/engine_roundtrip.rs`。

**Interfaces:** Consume真实 `FileLearner`、`Engine` 和 Task 2 的候选身份；TSV 仍为 v1。

- [ ] **Step 1: 写跨层测试。** 增加 `promoted_word_survives_persist_reopen` 与 Review Focus 中 Task 4 的隐藏复活例：拼选建词后重新输入同文本，确认首位用户 id 并空格上屏；保存的 `counts.tsv` 中“豪的”热度增加，`ngram.tsv` 新增 `<s> → 豪的`，重开后仍可识别，末词文本/规范键仍为“豪的”/`hao de`。隐藏后直接输入不冒充用户词；手动“豪”“的”再拼后立即可见并再次被同位识别。
- [ ] **Step 2: 运行定向测试。** `cargo test -p lingxi-learning --test engine_roundtrip promoted_word_survives_persist_reopen` 与 `hidden_word_requires_manual_rejoin_before_promotion`；Task 2 若已覆盖跨层行为，测试可直接通过。失败时记录具体断言。
- [ ] **Step 3: 若失败，修正跨层遗漏。** 保持隐藏阈、重建时机和文件格式；只修 B 批身份接线及测试辅助函数。
- [ ] **Step 4: 运行绿灯。** `cargo test -p lingxi-learning --test engine_roundtrip` 通过。
- [ ] **Step 5: 提交。** `git add crates/lingxi-learning/tests/engine_roundtrip.rs` 及必要的 B 批代码文件；`git commit -m "test: 验证用户词增量学习与隐藏复活"`。

### Task 5: 真实补全证据、报告与最终门禁

**Files:** Create `docs/eval/2026-09-27-candidate-identity.md`；modify 私有仓库 `../docs/decisions/2026-09-26-engine-backlog-audit.md`。

**Interfaces:** 本任务只生成证据与状态，不改变候选行为。

- [ ] **Step 1: 核对输入。** 记录公开代码提交与 `shasum -a 256 data/out/base.lx`，预期为 `e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b`；不一致时在报告中记录实际哈希，不复用旧排名。
- [ ] **Step 2: 复测补全。** 运行 `cargo run --quiet -p lingxi-cli -- query zhonghuarenmin --scheme quanpin --dict data/out/base.lx --limit 10` 及小鹤 `vshxrfmb` 同参数；记录“中华人民共和国”的实际名次，预期两者均第 4；若退到首页外，先定位原因并按 spec 另立排序设计。
- [ ] **Step 3: 运行门禁。** `cargo fmt --all --check`；`cargo clippy --all-targets --all-features -- -D warnings`；`cargo test --workspace`；`cargo llvm-cov --workspace --fail-under-lines 80`；`cargo audit`；`cargo check -p lingxi-engine -p lingxi-learning --target aarch64-apple-ios`；`uv run --directory tools/corpus pytest -q`；`git diff --check`。运行后记录通过数、覆盖率和任何环境限制。
- [ ] **Step 4: 写报告与更新账本。** 报告列出代码提交、测试行为、补全命令/哈希/名次和未在 B 批重测的语料/满容量门槛；私有 H19/H26/H27/H29 按证据更新，H26 的 D/E 重扫仍保持开放。
- [ ] **Step 5: 提交。** 两个 Git 仓库分别提交各自文档；不把私有账本放进公开仓库，不 push 或创建 PR。

## 完成与审查

新生产行为先写失败测试，再做 RED → GREEN；下游端到端回归若在上游实现后直接通过，保留该测试并提交。最终代码由一个独立审查者审查整分支：检查身份误认、文本去重、`preedit` 与上屏记录一致性，以及真实学习层往返。修复审查发现的问题后，对最终代码重跑受影响的门禁，再决定本地合入方式。C–F 批和后续子项目仍按已确认总路线继续。
