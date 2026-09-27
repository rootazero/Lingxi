# 学习层容量、建词延迟与内存 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 满容量时逐段建词仍在 5 ms 内上屏，新词下一次输入可见，用户词合并留给宿主空闲入口，并控制学习层容量与内存峰值。

**Architecture:** `lingxi-engine` 定义只读用户词接口和显式维护入口；`lingxi-learning` 用打包快照、按首音节索引的有界增量层及墓碑提供统一视图。源表独立落盘，n-gram 按确定顺序小批淘汰；CLI 新增真正经过 `Engine::handle` 的建词基准。

**Tech Stack:** Rust workspace；现有 `foldhash`、`lingxi-dict`、`lingxi-pinyin`、`lingxi-engine`、`lingxi-learning`、`lingxi-cli`；Apple Silicon Release 基准与现有 llvm-cov/iOS target 门禁。

**Spec:** `docs/superpowers/specs/2026-09-27-learning-capacity-performance-design.md`。执行前同时读主规范 §4、§7.5、§8.1–8.3、§11、§13。

## Global Constraints

- 主规范先按本设计标「2026-09-27 修订（C 批）」再动生产代码；交流、文档和注释用中文，标识符用英文。
- `max_user_words = 20_000`、`max_counts = 50_000`、`max_transitions = 100_000`，三元上限 `40_000`；源表硬上限不放松。
- 满容量新词、首次三表越限、隐藏复活的端到端上屏 p99 各 ≤ 5 ms，全拼和小鹤各自判定；每场景 3 轮、每轮至少 30 个独立满容量起点，30 个样本的 p99 即最大值。
- Apple Silicon Release：学习层相对无 learner 的存活堆增量 ≤ 20 MiB、峰值 `phys_footprint` 增量 ≤ 40 MiB；内存场景含加载、越限、合并和 40,000 次无维护/无保存上屏。
- §4 的 15 MB 引擎匿名内存门槛用于无 learner；iOS 扩展总内存门槛留给宿主实测。
- `handle` 永不 panic、永不返回错误；引擎不读时钟、不起线程，文件 I/O 仍只在 `FileLearner::open` / `persist`；`maintain` 不做 I/O。
- 学习 TSV 仍为 v1；A 批 `LoadBlocked` 禁写保护和 B 批同文本用户词身份不回退；无 learner 行为保持。
- 代码在独立 worktree 实施，完成后 `--ff-only` 合回公开本地 `main`；公开报告与私有账本分别提交，不 push 或创建 PR。

## File Structure

| 文件 | 职责 |
|---|---|
| `crates/lingxi-engine/src/lexicon.rs` | 用户词只读接口、两级 id 分派及 base/user 查询 |
| `crates/lingxi-engine/src/learner.rs`、`src/engine/learning.rs`、`src/lib.rs` | `Learner` 视图、维护结果/错误、显式 `Engine::maintain` 与 epoch 处理 |
| `crates/lingxi-learning/src/words.rs` | 源词表、打包快照、增量查词索引和墓碑 |
| `crates/lingxi-learning/src/tables/mod.rs`、`src/learner.rs` | 统一视图、上屏增量更新、持久化源表与维护委托 |
| `crates/lingxi-learning/src/ngram.rs`、`src/constants.rs`、`src/config.rs` | 二/三元上限、小批淘汰、统计合计 |
| `crates/lingxi-learning/src/intern.rs`、`src/counts.rs`、`src/tsv/read.rs` | 活跃文本回收和加载期内存收敛；具体分配优化由测量决定 |
| `crates/lingxi-cli/src/commands/bench_learning.rs`、`src/main.rs`、`src/commands/mod.rs`、`Cargo.toml` | 版本化引擎端到端建词/维护基准 |
| `crates/lingxi-engine/tests/learning.rs`、`crates/lingxi-learning/tests/engine_roundtrip.rs` | 真实候选、上屏、维护、保存重开与两种输入方案 |
| `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md` | C 批主规范回写 |
| `docs/eval/2026-09-27-learning-capacity-performance.md` | 延迟、内存、行为与门禁证据 |
| 私有仓库 `../docs/decisions/2026-09-26-engine-backlog-audit.md` | C 批欠账状态与后续工作边界 |

## Review Focus

1. 非精确音节区间命中增量词：简拼/半音节不能因索引只看首音节而漏掉或误收；Task 2 的 `delta_lookup_matches_every_spec_position`。
2. 墓碑、增量槽复用与旧 id：淘汰后不能把仍在合成中的 id 指向另一词；Task 3 的 `mid_composition_id_survives_persist_and_delta_reuse`。
3. 空/零容量及超限旧文件：不下溢、不死循环，加载后各表满足硬上限；Task 4 的 `zero_caps_and_oversized_rows_terminate`。
4. 保存被 `LoadBlocked` 禁止时仍可继续查询内存增量，但任何学习文件不变；Task 3 的 `blocked_persist_keeps_delta_visible_and_disk_untouched`。
5. 长时间没有维护或保存：驻留 id 复用不能改变活跃 n-gram 和用户词引用，内存不随已淘汰文本线性增长；Task 5 的 `churn_without_maintenance_reclaims_dead_texts`。

---

### Task 1: 主规范、用户词视图接口与 id 分派

**Files:** Modify `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`、`crates/lingxi-engine/src/lexicon.rs`、`src/learner.rs`、`src/lib.rs`、`crates/lingxi-learning/src/learner.rs`、`src/tables/mod.rs`、现有 FakeLearner 测试实现。

**Interfaces:** Produce object-safe `UserLexicon` in `lexicon.rs`: `lookup(&self, specs: &[SyllableSpec]) -> Vec<u32>`、`text(&self, local_id: u32) -> Option<&str>`、`key_of(&self, local_id: u32) -> Option<Vec<u16>>`、`find(&self, syllables: &[u16], text: &str) -> Option<u32>`。`Dictionary` implements it. `lingxi-engine` crate root reexports `UserLexicon` and `SyllableSpec` to learning. `Learner::user_words() -> Option<&dyn UserLexicon>`；`Lexicon::new(base: &Dictionary, user: Option<&dyn UserLexicon>)`。`USER_WORD_TAG = 0x8000_0000`、`DELTA_USER_TAG = 0x4000_0000`；`user_id(local_id)` 保留高位包装，`user_index(id)` 保留完整 31 位本地下标，`is_delta_user(id)` 检查次高位。

- [ ] **Step 1: 回写主规范。** 在 §4、§7.5、§8.1–8.3、§11、§13 标注 C 批修订：统一视图、id 位、显式维护、三元 4 万和 20/40 MiB；删除“只有两本词典、第三本不做”“`on_commit` 整本重建”“10 MB 总占用”等冲突说法，保留历史报告数字。
- [ ] **Step 2: 写失败测试。** 在 `lexicon.rs` 加 `user_view_preserves_base_and_snapshot_ids`、`delta_tag_never_collides_with_snapshot`：`Dictionary` 作为 user 时原查询不变；`user_id(DELTA_USER_TAG | 7)` 与 `user_id(7)` 不同，`user_index` 可还原完整本地下标；空/非法规范键的 `find_user` 为 `None`。
- [ ] **Step 3: 运行红灯。** `cargo test -p lingxi-engine user_view_preserves_base_and_snapshot_ids`；预期新 trait 或标记函数尚不存在。
- [ ] **Step 4: 实现接口并绿灯。** 用 `Dictionary` 的现有 `lookup/text/key_of` 实现 trait，`Lexicon` 分派本地 id；同步 `Learner`、`NoLearner`、`FileLearner` 和 FakeLearner 的返回类型。运行 `cargo test -p lingxi-engine -p lingxi-learning`，预期全部通过。
- [ ] **Step 5: 提交。** 只提交本任务文档、接口、适配和测试；`git commit -m "refactor: 抽象用户词只读视图"`。

### Task 2: 源表、快照、增量索引与墓碑

**Files:** Modify `crates/lingxi-learning/Cargo.toml`、`src/words.rs`、`src/tables/mod.rs`、`src/tables/tests.rs`；按职责可新增 `src/words/delta.rs`，`words.rs` 保持协调入口。

**Interfaces:** Consume Task 1 的 `UserLexicon` 与 id 标记；`Tables` implements `UserLexicon`，`Tables::user_words() -> Option<&dyn UserLexicon>`。`UserWords::apply_visibility(&mut self, counts: &Counts, tick: u32, config: &LearnerConfig, interner: &Interner) -> bool` 返回是否有旧 id 失效；`UserWords::lookup_delta(&self, specs: &[SyllableSpec], interner: &Interner) -> Vec<u32>`；`UserWords::maintain_snapshot(&mut self, interner: &Interner) -> Result<bool, lingxi_dict::Error>`；`Tables::maintain_snapshot(&mut self, config: &LearnerConfig) -> Result<bool, lingxi_dict::Error>` 先应用待可见性变更再委托。learning crate 在本任务增加对已有 `lingxi-dict` 的直接依赖。源表 `iter()` 仍供 TSV 写出。增量索引以 `(音节数, 首音节 id)` 分桶，桶内逐位用 `SyllableSpec::contains` 过滤；精确查找同时比规范键和文本。

- [ ] **Step 1: 写失败测试。** `new_word_is_visible_without_snapshot_rebuild`：加载一个已有快照，`Tables::apply` 新建“豪的”，下一次查询能得到 delta id，快照未变、epoch 仅在已有 id 失效时改变。`delta_lookup_matches_every_spec_position`：首位区间与后位区间都正确匹配，错误的第二音节不匹配。`tombstone_hides_evicted_snapshot_word`：小容量越限后被淘汰快照词不能再查到；同音同字仅返回一个可见 id。
- [ ] **Step 2: 运行红灯。** `cargo test -p lingxi-learning new_word_is_visible_without_snapshot_rebuild`；预期当前 `apply` 仍触发整本重建，测试失败。
- [ ] **Step 3: 实现索引与可见性。** `apply` 保持源表、热度、n-gram 的原语义；建词、复活、淘汰只更新有界增量/墓碑，不调用 `Dictionary::from_entries`。快照词被墓碑遮住、增量词去重优先；槽复用前检查合成稳定性所需的 epoch 契约。隐藏阈仍只在既有的上屏受影响词与 `persist` 判定点检查，不在每次查询全表扫描。
- [ ] **Step 4: 运行绿灯与容量测试。** `cargo test -p lingxi-learning`；小容量配置下断言源词表、有效增量和墓碑分别不超过上限，且不调用空闲维护也能继续建词。
- [ ] **Step 5: 提交。** `git commit -m "feat: 增量查询用户词并屏蔽旧快照"`。

### Task 3: 显式维护、epoch 与落盘安全

**Files:** Modify `crates/lingxi-engine/src/learner.rs`、`src/engine/learning.rs`、`src/lib.rs`、`crates/lingxi-learning/src/learner.rs`、`src/words.rs`、`src/tables/mod.rs`、`crates/lingxi-learning/tests/engine_roundtrip.rs`、`tests/data_safety.rs`。

**Interfaces:** Produce `Engine::maintain(&mut self) -> Result<MaintainOutcome, Error>`，`MaintainOutcome::{Deferred, Unchanged, Merged}`；`Learner::maintain(&mut self) -> Result<bool, LearnError>` 默认 `Ok(false)`，`FileLearner` 委托 Task 2 的 `Tables::maintain_snapshot`。`LearnError::Build(lingxi_dict::Error)` 保留具体构建错误。`rebuild_if_pending` 的整本构建入口删除；合成清空只应用轻量待可见性变更并按 epoch 重解析。

- [ ] **Step 1: 写失败测试。** 在真实 engine roundtrip 加全拼 `haode`、小鹤 `hcde` 建词后下一次输入可见、`maintain` 前后同文本身份/学习归属/末词不变；`maintain` 在合成非空返回 `Deferred`，空闲时第一次 `Merged`、第二次 `Unchanged`，无 learner 返回 `Unchanged`。补 `mid_composition_id_survives_persist_and_delta_reuse`：中途 `persist` 后当前候选 id 仍解析原文本；合成清空后才应用隐藏，槽复用不会改旧 id 文本。
- [ ] **Step 2: 写失败保护测试。** `blocked_persist_keeps_delta_visible_and_disk_untouched` 使用已有 A 批故障注入：加载受阻后建词，`persist` 返回 `LoadBlocked`，三表及临时文件快照不变，增量词仍可查；维护不解除保护。另在 `words.rs` 注入构建失败，断言快照、增量、墓碑、epoch 和可见词均未变，下一次维护可重试。
- [ ] **Step 3: 运行红灯。** `cargo test -p lingxi-learning --test engine_roundtrip maintain` 与 `cargo test -p lingxi-learning --test data_safety blocked_persist_keeps_delta_visible`；预期维护接口不存在。
- [ ] **Step 4: 实现并绿灯。** `maintain` 仅在空合成构建，成功才原子替换快照与清理增量/墓碑；`persist` 从源表写 v1，成功不合并；旧 `settle/sync_learner` 只做轻量 epoch 同步。运行 `cargo test -p lingxi-engine -p lingxi-learning`；预期上述行为和旧持久化测试全部通过。
- [ ] **Step 5: 提交。** `git commit -m "feat: 显式维护用户词快照并保持落盘隔离"`。

### Task 4: n-gram 小批淘汰与合计

**Files:** Modify `crates/lingxi-learning/src/ngram.rs`、`src/constants.rs`、`src/config.rs`、`src/tables/mod.rs`、`src/tables/tests.rs`、`tests/properties.rs`。

**Interfaces:** `LearnerConfig::max_trigrams: usize` 默认 `MAX_TRIGRAMS = 40_000`；有效三元上限为 `min(max_trigrams, max_transitions)`。`Ngram::evict_over(&mut self, total_cap: usize, trigram_cap: usize) -> Vec<NgramEviction>`；`NgramEviction::{Bigram(u32, u32), Trigram(u32, u32, u32)}` 返回被删键供驻留引用释放。`NGRAM_EVICT_BATCH = 256` 为学习层实现常数。先处理三元上限，再处理总上限；按 `(count, key)` 全序选前至多 256 项，若超额更大则删足以达硬上限的数量；总上限优先删三元，二元只在三元不足时删。

- [ ] **Step 1: 写失败测试。** `overflow_removes_only_lowest_256_trigrams`：40,001 条三元、其余计数为 1，恰删 256 条，未删项计数不变；平局按键序。`total_overflow_prefers_trigrams_then_bigrams`：三元不足时只删所需低计数二元，`c(v)`、`c(w)`、`N` 与表求和一致。`zero_caps_and_oversized_rows_terminate`：两个上限为 0 与加载超容量旧 v1 行都终止、条数合规且 `dropped_entries` 正确。
- [ ] **Step 2: 运行红灯。** `cargo test -p lingxi-learning overflow_removes_only_lowest_256_trigrams`；预期当前整体减半语义失败。
- [ ] **Step 3: 实现并绿灯。** 用选择前 K 而非对全表排序；普通旧键计数更新不扫描。删二元时增量更新合计，删三元不动二元概率；`Tables::apply/from_rows` 使用新接口。运行 `cargo test -p lingxi-learning` 和 `cargo test -p lingxi-learning --test properties`，预期通过。
- [ ] **Step 4: 提交。** `git commit -m "perf: 小批淘汰个人转移并保持二元合计"`。

### Task 5: 驻留文本回收与加载/合并内存

**Files:** Modify `crates/lingxi-learning/src/intern.rs`、`src/counts.rs`、`src/ngram.rs`、`src/words.rs`、`src/tables/mod.rs`、`src/tsv/read.rs`、对应单测；性能测量可在 `data/` 留未跟踪原始产物。

**Interfaces:** `Interner` 管理按文本查找、可复用的 `u32` 槽及每槽活跃表引用数；`retain(&mut self, id: u32) -> bool` / `release(&mut self, id: u32) -> bool` 在源词、热度和每条二/三元键的插入与删除处成对调用，无效 id 返回 `false`，同一 n-gram 键内重复出现的 id 也逐次计引用。零引用槽在一次上屏结束的有界回收步骤进入 free list。用户词快照若直接持有独立文本则不占驻留引用；增量索引若持有驻留 id 必须计引用。`Tables::intern_stats() -> (usize, usize, usize)` 返回内部测试用 `(active, allocated_slots, free)`；旧 `compact_if_bloated` 若保留，必须同步重映射引用计数，正确性不依赖保存。

- [ ] **Step 1: 写失败测试。** `churn_without_maintenance_reclaims_dead_texts`：小上限下 40,000 次产生不同文本并淘汰，活跃引用的文本、用户词和 n-gram 始终可解析，驻留槽数有界且不随上屏次数线性增长；加载/合并前后 `to_rows` 相同。再测被淘汰的二元前词仍被另一三元引用时不得复用其文本槽。
- [ ] **Step 2: 运行红灯。** `cargo test -p lingxi-learning churn_without_maintenance_reclaims_dead_texts`；预期旧驻留表只增不减。
- [ ] **Step 3: 实现回收并绿灯。** 对所有建键/删键路径成对维护引用；回收前保证本次 `Commit` 的临时 id 已处理完。运行 `cargo test -p lingxi-learning` 与现有 TSV 往返、A 批保护测试；失败时先查漏掉的引用更新，不以全表热路径压缩掩盖。
- [ ] **Step 4: 减少加载峰值。** 用满容量表先测 `FileLearner::open`、空闲合并的活堆与 `phys_footprint`，定位最大暂存分配；在 `read`/`from_rows` 与快照构建处做最小改动（预分配、减少重复 String 或释放中间容器），每改一处重测。测试 `loaded_tables_match_before_after_memory_work` 断言 v1 读取、写出与评分不变。目标见 Global Constraints；若未达标，本任务继续，不将超额改写为通过。
- [ ] **Step 5: 提交。** `git commit -m "perf: 回收淘汰文本并压低学习层内存"`。

### Task 6: 引擎端到端基准与回归证据

**Files:** Create `crates/lingxi-cli/src/commands/bench_learning.rs`、CLI 集成测试；modify `crates/lingxi-cli/Cargo.toml`、`src/main.rs`、`src/commands/mod.rs`、`crates/lingxi-learning/tests/engine_roundtrip.rs`。

**Interfaces:** CLI `lingxi bench-learning --dict <lx> --learner <dir> --scheme quanpin|xiaohe --seed <u64> --trials <usize> --rounds <usize> --churn-commits <usize>`；默认 30 次/3 轮、40,000 次长跑。命令只写 stdout/指定报告，不修改输入学习目录：用 CLI 新增的 `tempfile` 运行时依赖为每个起点复制到临时目录并打开独立 `FileLearner`。基准使用现有 `synth-learning` 输出作为满容量输入；报告分场景列 p50/p99/max，普通键、`Space`、新词、首次三表越限、隐藏复活与 `maintain` 各自计时；长跑每隔固定次数断言词可见及表容量。增量层、墓碑、驻留槽的高水位由 `Tables` 内部测试同时记录。基准时钟只在 CLI 离线工具使用，不进入库 crate。

- [ ] **Step 1: 写失败测试。** CLI 集成测试用小固定词库/小容量学习目录运行 `--trials 2 --rounds 1 --churn-commits 4`，断言输出有六类场景、两次独立起点、真实 `Engine::handle(Select)` 产生建词且输入目录字节不变；不检查微秒数字。真实 roundtrip 增加两方案的建词、保存重开、同文本身份回归。
- [ ] **Step 2: 运行红灯。** `cargo test -p lingxi-cli bench_learning`；预期子命令不存在。
- [ ] **Step 3: 实现并绿灯。** 基准准备与计时分离，逐场景每轮 30 个独立满容量起点；第 99 百分位采用 nearest-rank，30 个样本取最大。CLI 输出场景、耗时和表条目数；硬件、构建、`shasum -a 256` 得到的词库哈希及后台负载由运行者写进报告，不向库 crate 加依赖。运行 `cargo test -p lingxi-cli` 和 `cargo test -p lingxi-learning --test engine_roundtrip`。
- [ ] **Step 4: 提交。** `git commit -m "test: 建立满容量建词端到端基准"`。

### Task 7: 满容量验收、门禁与账本

**Files:** Create `docs/eval/2026-09-27-learning-capacity-performance.md`；modify 私有仓库 `../docs/decisions/2026-09-26-engine-backlog-audit.md`；若测量暴露新瓶颈，先改设计/主规范并补对应测试后再改代码。

**Interfaces:** 只记录最终构建与实际输入的证据，不改变测试口径。公开报告列词库哈希、学习表大小、每场景每轮 p50/p99/max、内存原始字节/增量、长跑高水位、合并错误测试和门禁结果。

- [ ] **Step 1: 生成独立满容量输入。** 使用 `data/out/base.lx` 与固定 seed 运行 `synth-learning --words 20000 --counts 50000 --transitions 100000`；记录实际 SHA-256 和加载后的三表条数。为三元 4 万单独准备合法 v1 表；若现有 `synth-learning` 只能产二元，扩展它的测试数据选项并加确定性测试后再评测。
- [ ] **Step 2: 跑 Release 基准。** 全拼、小鹤各执行 `bench-learning` 三轮，每轮至少 30 独立起点；三种建词场景各轮 p99 ≤ 5 ms，普通逐键与 `Space` 也 ≤ 5 ms。越限、复活不混入普通样本；维护耗时单列不计入上屏门槛。失败先定位热点、按 TDD 修复、重跑全部受影响场景。
- [ ] **Step 3: 测内存和长期行为。** Apple Silicon 同一 Release 构建，取无 learner/有 learner 的存活堆及 peak `phys_footprint` 原始字节；测加载、越限、空闲合并、40,000 次无维护/无保存上屏。增量分别 ≤ 20 MiB / ≤ 40 MiB；检查源表、增量层、墓碑和驻留槽高水位。不达标继续优化并重测。
- [ ] **Step 4: 跑最终门禁。** `cargo fmt --all --check`；`cargo clippy --all-targets --all-features -- -D warnings`；`cargo test --workspace`；`cargo llvm-cov --workspace --fail-under-lines 80`；`cargo audit`；`cargo check -p lingxi-engine -p lingxi-learning --target aarch64-apple-ios`；`uv run --directory tools/corpus pytest -q`；B 批真实词库两方案补全首页查询；`git diff --check`。报告实际输出与环境限制。
- [ ] **Step 5: 写报告并审查。** 报告注明旧 `FileLearner::on_commit` 直调与本批 `Engine::handle` 口径不同；私有账本仅在证据齐全后把 C 批标完成。请求独立整分支代码审查，重点核对数据不丢、id 稳定、容量/概率合计和基准没有漏掉建词；修复后重跑受影响门禁。
- [ ] **Step 6: 提交并本地合入。** 两仓分别提交文档；按完成分支流程将公开 worktree 分支 `--ff-only` 合回公开 `main`，验证状态干净。不 push、不创建 PR。

## 完成标准

每项生产改动先失败测试，再 RED → GREEN → 提交；下游端到端测试若因上游实现而直接通过，保留测试并记录验证。最终报告的六个建词 p99 判定（3 场景 × 2 方案）、两项内存增量、40,000 次长跑、A/B 回归及工程门禁须全部有实际证据；任一未达标，C 批保持开放。D–F 批仍按总路线另立设计与计划。
