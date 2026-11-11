# Productive Short Phrase L1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在无上下文、冷学习、AI 关闭时，让报告的六个自然短表达通过 L1 组词进入前 5 项，而不是枚举完整短语或等待 AI。

**Architecture:** 在原总束宽内保留少量同状态的不同输出历史，继续使用现有 sentence 生成和 `CandidateEvidence` 排序。先证明训练词表与运行词表不一致的机制，再导出既有筛选结果、冻结成员、重新计数并按一致的一元／二元证据打包。搜索与数据分别对照；不足以达标时回报，不扩大预算或叠加前缀权重。

**Tech Stack:** 现有 Rust engine / ffi / lx-build、原创 JSON 固定件、现有 Makefile 与离线评估工具；不新增依赖。

**Spec:** `docs/superpowers/specs/2026-11-08-productive-short-phrase-candidates-design.md`（2026-11-08 用户已批准）。L2 单独见同目录 `2026-11-08-productive-short-phrase-l2.md`。

## Global Constraints

- “进入首屏即可，不要求无上下文时成为首选”；实际 L1 前 5 项，不包括 L2 槽位；另回归 page size 8。
- “空白隔离学习状态、无上下文、AI 关闭”；全拼与小鹤双拼使用相同规范读音，不读真实学习记录。
- 每状态路径上限从 `{1,2,3}` 在 dev 选择满足目标的最小值，`1` 为对照；每束保留原 `beam_width` 上限，不增加 span 范围、`SENTENCE_ALTERNATIVES`、`max_candidates` 或协议容量。
- `whole_word_bonus=1.0`；单一 `CandidateEvidence`、主动偏好、静态 owner、规范读音、导航冻结、提交／学习路径不变。
- 不新增前缀白名单、统一 1＋2 奖励、独立救援排序器、词性模型、运行时平滑公式、公开配置、FFI 或 `.lx` 格式。
- 至少 40 个独立自然短表达，dev／heldout 各至少 20 个；另冻结至少 20 个歧义与正常整句对照；六个现场词不算 heldout。
- “不能再次按新计数悄悄裁出不同词表”；最终成员与规范读音必须与冻结词表一致，一元分与二元计数使用一致的最终计数／先验规则。
- 只用已有准入语料与词源；正式输入只读，新产物隔离，不覆盖 `core/data/out`、用户数据或已安装 bundle。
- Rust 离线、单线程、无时钟／平台 API／网络；unsafe 仍只允许 format / ffi；不复制参考项目代码或数据。
- 纯引擎 P99 ≤5 ms、宿主按键 P95 ≤5 ms、L1 首次可见 P95 ≤20 ms、L2 校验应用 P95 ≤2 ms；分别报告 P50／P95／P99，未测不声称通过。
- RED→GREEN→重构；修改代码覆盖率至少 80%；所有 Cargo 命令，包括 fmt，必须经过共同锁与内存 guard。
- 本计划批准不自动授权提交、合并、推送、安装、读取配置或真实模型请求；各任务提交命令仅为获得额外授权后的检查点。

## Review Focus

1. 占位弧的 `last_word=None` 不代表相同上下文：Task 2 测试不同 `Context` 不误并，tail 不作为后续可延伸路径。
2. 同文多切分和重叠资源不能耗尽配额，但有效不同读音不能被错去重：Task 2 测试 owner／读音／覆盖身份与稳定顺序。
3. 重计数可能让原来低频、零计数或歧义词再次被过滤：Task 4–5 核对完整 `(text, syllables)` 成员、flags 与读音先验。
4. 六个现场词通过而 domain、长输入或用户主动偏好退步：Task 6 同时执行独立留出、既有正式门和满学习性能场景。
5. 正式资源缺失、旧二进制、skip 或旧性能报告被误当本次通过：Task 1／6 要求当前源码构建身份、资源 hash 和 required 模式，缺失明确 BLOCKED。

---

## 文件结构与执行约定

路径均相对本 worktree 根：`/Volumes/TBU/Workspace/Lingxi/.worktrees/productive-phrase-candidates`，分支 `design/productive-phrase-candidates`，起点 `c97073fab3fad2fe3e60239accb8441ba5bc3b37`。

- 固定件：新建 `core/assets/eval/productive-phrases/{manifest,probes,dev,heldout,negative}.json`；只放原创／用户报告文本，不放参考词库原文。
- 引擎：修改 `core/crates/engine/src/{constants.rs,lattice/mod.rs,lattice/beam.rs}`；新增私有 `lattice/history.rs` 负责有界回溯输出等价比较；不改公共 API。
- 正式资源测试：新建 `core/crates/ffi/tests/l1_productive_phrases.rs`；抽取既有 `l1_ranking_resources.rs` 的资源／Host 测试工具到 `tests/l1_resource_support/mod.rs`，两份测试共享，不新造 Provider。
- 构建：修改 `core/tools/lx-build/src/commands/pack.rs`，新增 `commands/pack/retained_vocab.rs`；保留词表仍是现有五列 TSV，不增加持久格式。
- 流水线：修改 `core/Makefile`，新建 `core/tools/lx-build/tests/retained_vocab.rs`、`vocabulary_consistency.rs`；统计诊断复用 `lm_build.rs`／`report.rs`，不另写二进制解析器。
- 验收：新建 `docs/eval/2026-11-08-productive-short-phrase-l1.md`；实验产物写入外部隔离目录，最终报告只含可公开的指标／身份，不提交 `.lx` 或语料。

**Cargo 命令约定：** 执行阶段用 Write 建立 `/tmp/lingxi-productive-cargo.py`，内容如下；下文每次使用此入口，不依赖跨工具调用保存的 shell alias。

```python
import fcntl
import subprocess
import sys

with open('/tmp/lingxi-cargo.lock', 'a') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    result = subprocess.run(['/tmp/lingxi-cargo-guard.sh', 'cargo', *sys.argv[1:]])
sys.exit(result.returncode)
```

从 worktree 根运行。guard 不存在则按 `core/CLAUDE.md` 恢复相同门禁，不绕过。正式实验工具要求完整构建源 clean HEAD；未获本地检查点提交授权时可写代码并运行 focused tests，但正式实验停在该门，不能伪造 clean 身份。获得授权后，各任务提交前先 `/verify`（纯文档／纯测试提交除外），再用约定的 conventional commit，不加署名。

### Task 1: 冻结输入与正式 L1 首屏验收入口

**Files:** Create `core/assets/eval/productive-phrases/*.json`、`core/crates/ffi/tests/l1_productive_phrases.rs`、`core/crates/ffi/tests/l1_resource_support/mod.rs`；Modify `core/crates/ffi/tests/l1_ranking_resources.rs`。

**Interfaces:** 共享 `Resources`、`resources() -> Option<Resources>`、`Host::new(&Resources, &Path, u32) -> Host`、`Host::feed(&self, &str) -> Vec<Candidate>`，保持原行为；增加测试用 `Host::commit_text(&self, &[Candidate], &str, bool) -> String`，通过真实 Select 事件读取提交文本。正式资源继续使用 `LINGXI_L1_BASE`、`LINGXI_L1_DOMAIN`、`LINGXI_REQUIRE_REAL_RESOURCES=1`。固定件每项含 `id/family/main_verb/canonical_reading/quanpin/xiaohe/accepted_texts`；manifest 记录四份数据文件 SHA-256、分组规则和源 HEAD，不含用户历史。

- [ ] **Step 1 — 写 RED：** `fixture_splits_are_frozen_and_family_disjoint` 断言 probes 恰为六个报告目标、dev≥20、heldout≥20、negative≥20，family 与主要动词不跨 dev／heldout，输入能解码为声明读音。`real_resources_are_required_in_acceptance` 断言 required=1 且路径缺失时失败，不返回成功 skip；通过现有门禁函数提取纯检查测试，避免测试并发修改进程环境。
- [ ] **Step 2 — 跑 RED：** `python3 /tmp/lingxi-productive-cargo.py test -p ffi --test l1_productive_phrases`；预期固定件／新验收入口不存在导致 FAIL。
- [ ] **Step 3 — 建入口并冻结：** 抽取现有测试 helper，不改变旧用例；新资源测试逐项创建 tempfile 学习目录并重置上下文，运行真正的全拼／双拼按键。前 5 项命中后 Select，断言实际 commit 属于 accepted 集合。输出 rank、top5、commit、scheme、资源启用状态；资源 SHA 和源码身份写验收报告。至少保留“以事实为依据、为人民服务、正甲板”等多解对照，不要求把其他合法同音意图排除。
- [ ] **Step 4 — 跑 GREEN 与质量基线：** 上述无正式资源契约测试及 `--test l1_ranking_resources` 应 PASS。另以正式 base＋domain 和 required=1 运行六探针，记录当前实际 FAIL／PASS；这项质量失败暂不修测试、不放宽前 5 项。重新构建当前基线，不直接使用调查时旧 release 文件。heldout 只冻结，不用于 Task 2 调参。
- [ ] **Step 5 — 检查点：** 记录 fixture hash 和当前基线；额外授权后提交 `test: freeze productive phrase L1 acceptance fixtures`。

### Task 2: 同状态有界 n-best 与输出身份去重

**Files:** Modify `core/crates/engine/src/constants.rs`、`lattice/beam.rs`、`lattice/mod.rs`；Create `core/crates/engine/src/lattice/history.rs`、`core/crates/engine/tests/productive_phrases.rs`；Extend `tests/lattice_prop.rs`。

**Interfaces:** 私有 `Node::from_candidates(candidates: Vec<PartialPath>, width: usize, per_state_limit: usize, nodes: &[Node], lexicon: &Lexicon<'_>, keys: &[u8]) -> Node`。私有 `history::same_output(a: &PartialPath, b: &PartialPath, nodes: &[Node], lexicon: &Lexicon<'_>, keys: &[u8]) -> bool` 比较输出、规范读音与覆盖身份，允许同文不同切分合并而非仅按 back 指针去重。`STATE_PATHS_PER_WORD` 放入 constants.rs，只用于内部调用，不接用户配置或 FFI。

- [ ] **Step 1 — 写 RED：** 在 beam 单测增加 `keeps_distinct_histories_with_same_state`、`equivalent_output_uses_one_quota`、`different_context_placeholder_paths_are_not_merged`；使用原 `path` helper，给 A／B 不同历史、相同末词分数 10／9，limit=2 时断言二者均保留；重复 A 不占第三个名额。另断言 `paths.len() <= width`、`tail.len() <= width`，相同文本不同合法读音仍保留。增加不同末词竞争、稳定平局和 tail 不延伸测试。
- [ ] **Step 2 — 跑 RED：** `python3 /tmp/lingxi-productive-cargo.py test -p engine lattice::`；预期新增同末词多历史测试失败，保留已有正确测试，只有“永远每末词一条”的旧特定断言需随新契约更新。
- [ ] **Step 3 — 最小实现：** 沿用原排序，normal／tail 分开；等价状态包含末词与有效 `Context`，节点位置隐含覆盖终点；同状态先排除等价输出再限制 distinct history 数，最后截原总 width。用有界回溯比较，不为每次扩展复制完整句子；保留原最佳路径和稳定 tie-break。调用方只传已构建节点，不持久缓存词文本或引入系统时钟。
- [ ] **Step 4 — 集成 GREEN：** 合成 Engine 测试不收录完整目标词，只收短词及竞争同音词，断言两条自然组合同时进入原 sentence／CandidateEvidence 通道；覆盖逐键=整体重建、退格重输、显式分隔、双拼原码、占位、长输入、已选前缀。运行 `test -p engine --test productive_phrases`、`--test lattice_prop`、`--test candidate_ranking`、`--test shuangpin_input`（均加共同 wrapper）；既有主动偏好与学习测试不得退步。
- [ ] **Step 5 — dev 网格与诊断：** 顺序构建常数为 1／2／3 的源变体，分别记录源码／构建身份，使用 Task 1 相同 dev 与旧正式资源对照。记录状态剪枝、终点三条 sentence 截断、最终排序三处的目标存活；复用 explain 和模块内测试诊断，不新增公开协议。正式 clean-HEAD 门按上节授权执行。选择满足最终目标且不损害既有门的最小值；搜索单独未达六探针不宣称失败已修复，继续数据对照。此处先记录终点预算损失，不提前放弃后续数据对照；完成 Task 5 后若剩余瓶颈仍卡在终点预算，停止并带证据修订设计，不扩大常数。
- [ ] **Step 6 — 检查点：** 冻结源变体与未解决样本；额外授权后提交 `fix: preserve bounded distinct histories in L1 search`。

### Task 3: 用原创小语料验证词表不一致机制

**Files:** Create `core/tools/lx-build/tests/vocabulary_consistency.rs`。

**Interfaces:** 只消费现有 `lx-build count`／`pack` 与现有五列 vocab TSV、unigram／bigram TSV；本任务不改生产流水线。测试临时目录包含完整词表、筛选后短词表和两条 count 路线。

- [ ] **Step 1 — 写 RED：** 构造原创“待归档”机械实验：高权重完整三字条目、可组成的“待／归档”和同音竞争短词，语料重复至少 12 次。按现有规则最终裁掉三字条目并保留短词。断言旧 count→pack 的保留词对缺证，而“最终词表→count→pack”出现 `<s>→待`、`待→归档`，输入成员无漂移；旧路线不具有一致性作为对照，不将缺证断言写成生产预期。
- [ ] **Step 2 — 跑 RED：** `python3 /tmp/lingxi-productive-cargo.py test -p lx-build --test vocabulary_consistency`；初始一致性路线尚未接入，预期缺少词对断言失败。
- [ ] **Step 3 — 完成对照：** 测试 helper 用既有 count 命令在冻结短词表上重新切词；最终 pack 关闭再次筛选：`--max-entries 0 --ambiguous-min-count 0 --min-category-count 0`，保持 `kappa=100` 等同一正平滑规则。比较一元、句首和 bigram，以及模型可查询转移／相对评分，不声称人工语料代表真实质量。
- [ ] **Step 4 — 跑 GREEN／决策门：** 同一测试 PASS 且明确显示旧路线缺证、新路线恢复，才进入 Task 4。若机制无法复现，记录并停止数据实现分支；不是修改断言或正式 counts 强行造绿。保留 Task 2 的独立收益，但整体六探针门可能仍为 BLOCKED／FAIL。
- [ ] **Step 5 — 检查点：** 实验结果进入验收报告；额外授权后提交 `test: reproduce retained vocabulary counting mismatch`。

### Task 4: 从既有筛选结果导出冻结词表

**Files:** Modify `core/tools/lx-build/src/commands/pack.rs`；Create `core/tools/lx-build/src/commands/pack/retained_vocab.rs`、`core/tools/lx-build/tests/retained_vocab.rs`；Update pack Options 相关现有测试构造。

**Interfaces:** `pack::Options` 新增 `pub retained_vocab_out: Option<PathBuf>`，CLI 为 `--retained-vocab-out <PATH>`；私有 `retained_vocab::write(input: &Path, output: &Path, scored: &Scored) -> Result<()>`。按已选 `(text, syllables)` 从原 vocab 导出现有五列内容，保留 weight／prior／flags，不从量化后的 `.lx` 反推权重，不增加 select 子命令或新过滤器。

- [ ] **Step 1 — 写 RED：** `exports_exact_retained_members_and_original_metadata` 断言导出集合等于 SLOT 集合、同文多读音分别保留、flags／prior／weight 与原 vocab 相等；`export_is_deterministic_and_does_not_change_pack_bytes` 断言加导出选项不改变主 `.lx` bytes／build_id；`refuses_export_over_input` 断言输出别名指向输入或主 `.lx` 输出时拒绝，不覆盖输入。
- [ ] **Step 2 — 跑 RED：** `python3 /tmp/lingxi-productive-cargo.py test -p lx-build --test retained_vocab`；预期未知 `--retained-vocab-out` 导致 FAIL。
- [ ] **Step 3 — 实现导出：** 在消费 `scored.entries` 前导出；复用 `vocab::read_vocab`／`write_vocab` 和原筛选结果，按规范键稳定排序。输出路径别名在此文件写入边界检查一次；错误传播使用现有 `Error/Result`，不新增依赖或通用事务框架。无选项时旧行为／字节身份不变。
- [ ] **Step 4 — 跑 GREEN：** 同时运行 `test -p lx-build --test retained_vocab`、`--test build`、`--test pack_meta`、`--test flags_round_trip`，均走 wrapper；现有 pack 构造和 source 元数据测试保持 PASS。
- [ ] **Step 5 — 检查点：** 记录字段与兼容性证据；额外授权后提交 `feat: export retained vocabulary from dictionary packing`。

### Task 5: 冻结成员后的最终计数与打包配方

**Files:** Modify `core/Makefile`、`core/tools/lx-build/src/{lm_build.rs,report.rs}`、`core/tools/lx-build/tests/{vocabulary_consistency.rs,score_report.rs}`、`docs/data/base-lx-recipe.md`、`docs/governance/dictionary-management.md`；Create `core/tools/lx-build/tests/frozen_recipe.rs`。

**Interfaces:** 新增 Make 目标 `retained-base`，复用现有 corpus、vocab、count／pack 参数，产物为 `$(GEN)/retained/base/vocab.tsv`、该目录内最终 counts、`$(OUT)/base-retained.lx` 及 build report。过程固定为“旧计数选择＋导出 → 冻结词表最终 count → 最终 pack”；最终 pack 使用 Task 3 的零筛选阈值，保留 `kappa=100`、原 lambda／min_bigram／max_successors，不改原 `base` 目标默认语义，正式替换另行审批。诊断在现有 `LmStats` 增加 `start`／`ordinary` 两组 `LmStageStats`，字段分别为 `input_text_pairs`、`unknown_text_pairs`、`pruned_reading_pairs_min`、`pruned_reading_pairs_cap`、`kept_reading_pairs`（均 `u64`）；明确文本行与读音展开对的单位，不把两者相加。保留旧总计字段含义。所有执行 `make` 的地方都显式 `LXB=<经 guard 构建的 lx-build 绝对路径>`，不使用默认的未加锁 cargo run。

- [ ] **Step 1 — 写 RED：** `frozen_recipe_counts_and_packs_the_same_members` 用临时 corpus、Make 变量覆盖和编译出的 lx-build 执行完整新目标，断言导出／最终 SLOT 的 `(text, syllables)` 集合相等，final `.lx` unigram 与同一 final counts／prior 计算一致。包含零计数、歧义读音、基础／类别保留层及同文多读音；`frozen_recipe_is_byte_reproducible` 断言两次隔离构建 bytes 相等。旧默认目标的参数不被新目标污染。
- [ ] **Step 2 — 跑 RED：** `python3 /tmp/lingxi-productive-cargo.py test -p lx-build --test frozen_recipe`；预期 Make 目标不存在。集成测试将 `LXB` 设为已构建二进制，不在 Cargo 测试进程持锁时嵌套 Cargo，避免死锁。
- [ ] **Step 3 — 接流水线与诊断：** 选择阶段导出后，最终 count 只读该词表；final pack 禁止二次成员筛选，以正 kappa 防止零有效频条目消失；写后仍核对成员集合，不通过重复筛选修正差异。报告区分 `<s>`／普通词对的输入计数、unknown-text 映射损失、min_bigram 过滤和 max_successors 裁剪；保留已有总计字段，不改变运行时模型格式。
- [ ] **Step 4 — 跑 GREEN：** `--test frozen_recipe`、`--test vocabulary_consistency`、`--test score_report` 及 lx-build 全测应 PASS。文档写明 selection 参数与 final 参数不同但成员冻结，记录完整语料／词表／counts hash，禁止手改 counts 作为正式证据。
- [ ] **Step 5 — 正式重建前置门：** 核验已有准入的本地 corpus、vocab、许可证、清单、可用磁盘和 guard；任一缺失标 BLOCKED，不下载新来源或覆盖正式输出。根据实际 worktree 相对路径设置 `DATA` 到新隔离目录，并只读引用已有输入；不能照搬旧 worktree 的 `../../../data`，也不能把现有正式 DATA 当可写输出。基本／类别嵌套和 domain 全部校验；domain 不需重建则锁定旧 hash 并解释，新 final base＋原 domain 也必须作为正式组合回归。
- [ ] **Step 6 — 检查点：** 数据可用后在批准的 clean 源版本执行新配方，保留选择和最终产物身份；额外授权后提交 `fix: recount language models against frozen runtime vocabulary`。

### Task 6: 联合对照、完整契约与性能验收

**Files:** Extend `core/crates/ffi/tests/l1_productive_phrases.rs`、`core/crates/engine/tests/productive_phrases.rs`；必要测试落到既有 `apple/macos/Tests/{TrackBTests,InputControllerTests,NavigationPerformanceTests}` 对应文件；Create `docs/eval/2026-11-08-productive-short-phrase-l1.md`；Modify `docs/superpowers/specs/2026-11-{03-keyboard-l1-candidate-ranking,05-l1-ranking-learning-stability}-design.md`。

**Interfaces:** Task 1 同一 Case／Host、Task 2 冻结的内部路径上限、Task 5 最终资源。验收报告为当前基线／仅搜索／仅数据／搜索＋数据四格，固定同一输入、同源构建、独立学习目录与同一 domain 状态；不得把数据增益写成搜索算法独占收益。

- [ ] **Step 1 — 补 RED 契约：** 正式资源六探针要求 `rank <= 5` 且选择后 commit 精确；5／8 页面设置下仍为 L1 可选。增加主动偏好保持第一、部分选择后仅提交剩余输入、稳定候选 identity、same-text owner 不漂移、退格重输和导航冻结；过期 L2 结果不能改变冻结选择。相关用例先在旧行为或故意破坏的隔离测试分支确认能失败，不在正式分支保留破坏代码。
- [ ] **Step 2 — 四格正式质量：** 用相应源码／资源组合、required=1 跑 `test -p ffi --test l1_productive_phrases -- --nocapture`；一次固定 dev 上限后才运行 heldout，heldout 不反向调参。报告六探针逐项实际排名、40 个独立样本前 5 召回及改进／持平／失败数、20 对照的 accepted-set 命中；旧总体质量／类别门、`l1_ranking_resources`、全拼／双拼正式评测均不回退。无法用当前预算达门则 STOP／设计回访。
- [ ] **Step 3 — 性能：** 复用 `core/crates/engine/tests/l1_track_a_p99.rs`、`core/crates/ffi/tests/l1_engine_performance.rs` 和 `apple/macos/Scripts/profile-personal-expressions/run.sh` 的现有隔离方式；引擎 perf 显式提供 `LINGXI_L1_BASE/DOMAIN`、`LINGXI_ENGINE_PERF_SCENARIO/OUTPUT`。warmup=200、samples=2000；同音密集、domain、长输入、满学习 4096 键与导航场景逐一报告 P50／P95／P99、每节点／状态路径数、候选数、分配和峰值内存。未覆盖真实 IMK／屏幕可见就标 NOT MEASURED，不拿 CLI／offscreen 代替。
- [ ] **Step 4 — 全量门：** 在 wrapper 下依次运行 `fmt --all --check`、`clippy --all-targets --all-features -- -D warnings`、`test --workspace`、`llvm-cov --workspace --fail-under-lines 80`、`check -p engine --target aarch64-apple-ios`。Swift 在隔离 HOME、显式关闭真实 Provider opt-in 后运行相关 InputController／TrackB／Navigation 测试与覆盖率；所需 Apple target／工具缺失则记录，禁止自动安装。基线已失败与本轮新增失败分列。
- [ ] **Step 5 — 审查与事实源：** Native 使用最终独立分支 reviewer；Subagent-driven 按所选技能逐任务审查并做全分支审查。文件写入与构建边界改动另做 security-reviewer 检查；CRITICAL／HIGH 修复后重跑相应 RED／GREEN 和正式门。按“2026-11-08 修订”同步 11-03／11-05 的搜索保留说明及 Task 5 构建配方，不改 Tier 1 宪法或其他已批准排序政策。无法测量的边界写入报告。
- [ ] **Step 6 — 交付检查点：** 给出可复现命令、原始结果位置、源／资源 hash、选择的路径上限、所有 PASS／FAIL／BLOCKED／NOT MEASURED、回退资源身份和未做事项。额外授权后提交 `fix: validate productive phrase L1 recall and resource consistency`；未经另行授权不合并、不替换已安装资源。

## 计划自审覆盖

设计 §1–5 → Task 1／2／6；§6 → Task 3／4／5；§8.1–8.2、§8.4 → Task 1／2／6；§9 的共享平台／许可／审批 → Global Constraints 与 Task 5／6；§7、§8.3 → 独立 L2 计划。固定预算、终点瓶颈回访、未知数据阻塞、真实宿主未测与最终词表不漂移都有明确门；未留无归属的设计要求。

**执行批准前不开始 Task 1。** 当前已批准的是设计，不是本计划执行、数据重建或提交。
