# L1 排序、主动调频与首选稳定性 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 修复完整词组与个人表达混合排序，实现用户可配置的主动选词阈值和跨输入稳定首选，并验证候选在同轮输入中不无故跳位。

**Architecture:** 继续使用现有 CandidateEvidence 单一比较器。Rust engine 定义主动选择与偏好契约，FileLearner 持有有界计数及持久化，Swift 只传真实用户意图和设置；通过新增函数扩展 ABI，不复用冻结结构的 reserved 字段。当前输入中的偏好由精确规范读音和逻辑 tick 仲裁，不能依赖 WordId、临时 token 或 UI 下标。

**Tech Stack:** Rust workspace、现有 pinyin/dict/lm/learning/ffi、cbindgen、Swift 6.4.0、现有 AppKit/IMKit 宿主与 Swift Testing/XCTest；不引入新依赖。

**Spec:** `docs/superpowers/specs/2026-11-05-l1-ranking-learning-stability-design.md`（2026-11-05 用户已批准完整设计；多切分裁决见 §6.3）。

## Global Constraints

- 自动调频：**1–4 次，默认 2 次**；数字键、点击、导航后确认计票，直接 Space 接受默认首选不计票。
- 偏好身份是完整规范音节与文本；全拼/双拼共享，只有当前合法完整精确读音可以使用。
- 每个读音键一个当前首选；最多 **4096 个读音键、每键 4 个待竞争目标**；沿用 **1–16 音节**选择边界。
- 重建首选后重置竞争轮次；普通使用、热度衰减和未达阈值的主动选择不更新取得首选时间。
- “先/xian”与“西安/xi an”可以按阈值相互替换；明确 `xi'an` 不能接受单音节路径。
- 普通 Space 可保留原表达学习，不得自动生成稳定偏好；旧 uses/heat 不自动迁移为主动票。
- L1 离线独立；Rust 不联网、不调系统时钟、不起线程、不引入 tokio；unsafe 仍只在 format/ffi。
- 只用现有原子写、加载保护、statistics.clear 和维护边界；不清空真实用户数据，不新增 Swift 事实源。
- 已建立偏好阻止冲突 L2.B，但不全局关闭 AI；保留 L2.A 1–2 槽及无偏好时既有 L2.B。
- 不修改候选框布局/宽度，不恢复已撤回的 2026-11-04 presentation snapshot 设计。
- 性能分别报告 P50/P95/P99：按键 P95 ≤5ms，L1 可见 P95 ≤20ms，L2 校验/应用 P95 ≤2ms；保留引擎既有 p99 约束。
- 代码在独立 worktree 实施；Cargo 经 `/tmp/lingxi-cargo.lock` 与 `/tmp/lingxi-cargo-guard.sh`。资源只读使用原位置，不复制用户学习目录进仓库。
- API key 仍只由现有 config.json 路径持有；本计划不读取凭据、不联网、不调用模型。
- 本计划已于 2026-11-05 获用户批准并选择 Native，但不是提交/合并/安装授权。各任务形成独立检查点；只有用户另行授权提交才提交，生产代码提交前必须 `/verify`，然后立即执行 commit；docs-only/test-only 遵循其检查规则。

## Review Focus

1. 默认 Space 经 AI 投影或“先导航后回到首项”进入同一选择函数：必须按动作意图判断，不能按下标或调用函数猜测；Task 8/11 覆盖。
2. 两个切分都曾达阈值、旧首选再次参选：必须重新累积 N 票，普通接受不刷新仲裁时间；Task 2/4/5 覆盖。
3. 先主动选部分词、再撤销该段或 Raw Enter：未最终确认的票不得泄漏或重复记到整句；Task 4/8 覆盖。
4. 表达文本被清空、偏好表还在，或新表在统计清理中途失败：不能凭偏好造回被删除表达，也不能恢复已清偏好；Task 3/5 覆盖。
5. 运行中改阈值、词库 reload、晚到 L2 结果同时发生：本轮候选/提交身份不能静默改变，下一轮才使用新阈值；Task 7/9/10/11 覆盖。

---

## 0. 范围、执行约定与文件责任

这是一个有依赖的功能链，不拆成互不相干的子项目：计数 → 保存 → 引擎 → ABI → 宿主 → 设置 → 验收。Task 1、6 的诊断/前缀修复可单独验证，其余按编号依赖执行。不要并发修改共享类型、头文件或同一 Swift package。

**基线：** main `304a541c`；执行前重新记录 HEAD 和干净状态。如果代码已有变化，先核对本计划接口，不能把旧行号当当前事实。设计/计划本身的未提交文件应保留，不得清理掉。

**工作树：** 审批执行方式后，使用 `superpowers:using-git-worktrees` 创建隔离工作树；不在 main 写产品代码。既有真实 base/domain 在 `/Volumes/TBU/Workspace/Lingxi/core/data/out/`，从工作树通过绝对路径只读打开，不运行 make 重建它们。

**研究复用：** 实施前查 `gh search repos 'input method user dictionary' --limit 5` 与 `gh search code 'UserDictionary::UpdateEntry' --repo rime/librime --limit 5`；网络/认证不可用则记录，使用设计已核实的本地 librime/qingjian/aime/wanxiang 机制，不安装依赖或复制外部实现。

**Cargo 运行约定：** 在第一个任务中用 Write 创建临时 `/tmp/lingxi-l1-plan-cargo.py`，内容如下；不将该会话工具提交：

```python
import fcntl
import subprocess
import sys
with open('/tmp/lingxi-cargo.lock', 'a') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    result = subprocess.run(['/tmp/lingxi-cargo-guard.sh', 'cargo', *sys.argv[1:]])
raise SystemExit(result.returncode)
```

下文记为 `python3 -I /tmp/lingxi-l1-plan-cargo.py ...`；每次从工作树根运行。guard 缺失先读取现有工程约定恢复，不绕过内存检查；低于 4 GiB 按现有 guard 处理，仍不足即停止。Swift 构建/测试串行运行，并链接本工作树构建的 archive，不链接 main 的旧 libffi.a。

| 责任 | 创建/修改的主要文件 |
| --- | --- |
| 规范类型/偏好决策 | 新建 `core/crates/engine/src/selection.rs`；修改 `engine/src/{lib.rs,learner.rs}` |
| 有界偏好状态 | 新建 `core/crates/learning/src/preferences.rs` 与 `preferences/tests.rs`；修改 `learning/src/{lib.rs,constants.rs,tables/mod.rs,learner.rs}` |
| 新表读写/清理 | 新建 `learning/src/tsv/preferences.rs`；修改 `tsv/{mod.rs,read.rs,write.rs}` 与现有数据安全测试 |
| 选择事实 | 新建 `engine/src/engine/selection.rs`；修改 `engine.rs`、`composition.rs`、`engine/{learning.rs,personal_expressions.rs,l2.rs,preview.rs}` |
| 全局排序/召回 | 修改 `candidates/{evidence.rs,assemble.rs,prefix.rs}`、`engine/personal_expressions.rs`、`constants.rs`、`config.rs`、`lexicon.rs`、`candidates/completion.rs` |
| ABI | 新建 `ffi/src/host/selection_intent.rs`；修改 `host.rs`、`ai_abi.rs`、`ai_host/exports.rs`、`host/{selection.rs,l2.rs,l2_promotion.rs}`、`lib.rs` 和 cbindgen 配置/生成头 |
| 宿主意图/桥接 | 新建 `HostSupport/SelectionIntent.swift`；修改 `RustHostBridge.swift`、`RustFFIBackend.swift`、`RustAIHostBridge.swift`、`PredictionCoordinator.swift`、`InputController.swift` |
| 设置 | 修改 `LingxiConfiguration.swift`、`HostConfig.swift`、`PreferencesFieldValues.swift`、`PreferencesWindowController.swift`、`InputController.swift` |
| 诊断/验收 | CLI query/eval 的 domain 入口、Rust/Swift 集成测试、现有性能 runner；不建新通用评测框架 |

路径缩写约定：下文 `engine/`、`learning/`、`ffi/` 开头的路径相对 `core/crates/`；CLI 的 `commands/` 相对 `core/crates/cli/src/`；Swift 的 `Sources/`、`Tests/` 及目标目录缩写相对 `apple/macos/`。同一 Files 条目内省略的目录沿用紧邻的完整目录，不在仓库根创建同名目录。

大文件只做局部修改；独立选择意图/偏好概念放新文件，不顺便重构整个 InputController 或 learner。测试专用构造器继续用既有 testkit，不复制产品比较器。

## 1. 跨任务接口决议（system design / tech doc）

### Rust 类型与所有权

在 `engine/src/selection.rs` 定义并在 `lib.rs` 重导出：

```rust
pub enum SelectionIntent { Passive, Explicit }
pub struct SelectionThreshold(u8); // Default=2; TryFrom<u32> 仅接受 1..=4
pub struct SelectionTarget { pub syllables: Vec<u16>, pub text: String }
pub struct SelectionPreference { pub target: SelectionTarget, pub established_tick: u32 }
pub struct SelectionContext {
    pub readings: Vec<Vec<u16>>,
    pub winner: Option<SelectionPreference>,
    pub round_tick: u32,
}
pub struct ActiveSelection {
    pub target: SelectionTarget,
    pub context: SelectionContext,
    pub threshold: SelectionThreshold,
}
```

需要的 derive：Intent/Threshold 为 Copy/Eq；其余为 Clone/Debug/Eq。`SelectionThreshold::get(self) -> u8`；类型错误用现有风格的局部错误类型，不引新错误框架。

新增 Learner 默认方法：

- `selection_preferences(&self, readings: &[Vec<u16>]) -> Vec<SelectionPreference>`，按传入键有界查询，旧实现返回空。
- `on_active_selections(&mut self, selections: &[ActiveSelection])`，旧实现 no-op；FileLearner 在该次 `on_commit` 已推进的 tick 上应用这些票，不再加 tick。

保留原 `Commit`/`CommittedSegment.selected` 含义与布局，不给每个 Sentence 内部段伪造 explicit 标记，也不为加一个字段机械改写所有 Commit 固定件。

`selection_context(readings: Vec<Vec<u16>>, stored: &[SelectionPreference], eligible: &[SelectionTarget]) -> SelectionContext` 是 engine 中的纯函数：readings 排序去重；round_tick 为这些键已建立记录的最大 tick（包括暂时不可召回的目标，避免复用旧轮票）；winner 仅从当前合法 eligible 中按建立 tick 降序、规范读音/文本稳定平局选取。

### 计数算法与文件

`learning::preferences::SelectionPreferences` 提供：

- `query(&self, readings: &[Vec<u16>]) -> Vec<SelectionPreference>`。
- `observe(&mut self, selection: &ActiveSelection, tick: u32)`。
- `clear(&mut self) -> bool`、`rows(&self) -> Vec<PreferenceRow>`、`load(&mut self, row: PreferenceRow)`、`finish_load(&mut self) -> u32`。

`PreferenceRow`/`PreferenceRole` 定义在 `learning/src/preferences.rs`，为同一键下的一条 Established 或 Pending 记录；字段为规范读音、文本、role、count、round_tick、established_tick、last_explicit_tick。Task 2 先提供纯状态行模型，Task 3 在 `learning/src/tsv/preferences.rs` 添加编解码，避免前一个任务依赖尚未创建的类型。文件 `selection-preferences-v1.tsv`，沿用 `# learning v1 tick=<n>` 头；7 列：音节名空格连接、文本、`P`/`V`、票数、轮次 tick、达标 tick、最近主动 tick。P 行 count/round 为 0，V 行 established 为 0。

observe：目标是当前有效 winner 时不抢更新建立时间；否则按本轮 round_tick 累加该目标一票，最多保留 4；达到阈值才建立/重新取得首选并用本次 tick 更新，清除本次 readings 竞争集合的待竞争票，保留各规范键的已建立正文。Pending 的轮次不等于当前竞争 round 时先丢弃旧轮票。每键待竞争者最多 4，键最多 4096，按设计规定的 tick/票数/稳定文本准入淘汰；不在读查询上淘汰。

### 新 ABI：加函数，不变旧结构

以下所有函数返回 `LxStatus`，`out` 类型沿用 `*mut *const LxFrame`：

- `lx_host_process_with_selection_intent(host, event: *const LxEvent, intent: u32, out)`。
- `lx_host_select_candidate_v2_with_intent(host, event: *const LxAiEvent, intent: u32, out)`。
- `lx_host_select_l2_candidate_with_intent(host, token_id: u64, expected_generation: u64, intent: u32, out)`。
- `lx_host_select_l2_promotion_target_with_intent(host, expected_generation: u64, display_revision: u64, stable_id: u64, intent: u32, out)`。
- `lx_host_set_selection_threshold(host, threshold: u32)`。

intent 仅 0=Passive、1=Explicit，未知值在边界拒绝；主动 process 只接受原本的候选选择/Space 事件。旧入口委托同一实现并传 Passive，不从旧 Select 或非零序号推断意图。保留 ABI v1、HostConfig v5 的既有大小/version/flags/reserved 校验。不得用“先 set 意图，再调用旧选择”的可泄漏句柄状态代替参数传递。

Swift `SelectionIntent: UInt32, Sendable` 对应 passive/explicit；HostBackend 新增 `process(_:selectionIntent:) throws -> FrameSnapshot`、`aiSelectDisplayCandidate(_:nowMs:selectionIntent:) throws -> FrameSnapshot`、`selectL2Candidate(tokenID:generation:selectionIntent:) throws -> FrameSnapshot`、`selectL2PromotionTarget(generation:displayRevision:stableID:selectionIntent:) throws -> FrameSnapshot`，以及 `setSelectionThreshold(_ threshold: UInt32) throws`。参数类型沿用各原方法，新增 selectionIntent 为 SelectionIntent。旧重载保留；旧 fake 的新 explicit 方法默认抛 ABI unsupported，不假装执行成功。真实 backend 静态调用新导出并立即深拷贝返回帧。

---

### Task 1: 建立可重跑的正式资源基线与 domain 诊断入口

**Files:** Modify `core/crates/cli/src/main.rs`、`commands/query.rs`、`commands/eval/{mod.rs,learn.rs,json_report.rs}`；Create `core/crates/cli/src/commands/base.rs`、`core/crates/cli/tests/domain_query.rs`、`core/assets/eval/l1-ranking-dev.tsv`、`core/assets/eval/l1-ranking-dev.readings.json`；Modify `commands/mod.rs`。

**Interfaces:** Consumes `Base::open`、`Base::with_domain(Dictionary)`；Produces CLI `query/eval --domain PATH`，以及 `commands::base::open(dict: &Path, domain: Option<&Path>) -> Result<Base, Box<dyn std::error::Error>>`。无参数时保持原行为。

- [ ] **Step 1 — 写失败测试：** `query_loads_domain_only_phrase` 用原创 fixture 中仅 domain 存在的词断言可查询；`eval_and_teaching_share_domain` 断言冷评/教学/重开用同一资源；`missing_domain_is_error` 不静默退回 base。
- [ ] **Step 2 — RED：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p cli --test domain_query`；预期新参数/接口不存在而失败，不能是文件路径错误。
- [ ] **Step 3 — 最小实现：** 两个 CLI 入口共用 base loader，JSON 报告增加可选 domain 路径及大小/资源身份；教学也用相同 loader。query 的 explain 仍是 lattice 路径说明，报告不得误称它解释了最终全局首选。
- [ ] **Step 4 — 固定独立开发输入：** 编写 48 条原创 dev 用例：完整词竞争、正常多词句、同音/多切分、domain/补全各 12 条，放入上述 TSV，sidecar 沿用现有 v1 readings schema；全拼/小鹤键由规范读音确定，不向词库注入答案。报告词单列 probes，不混入 48 条。创建后冻结文件 hash，校准不得临时删换失败样本；质量门是 dev 字准确率与整句准确率均不低于相同配置基线，边界禁止行为为 0。
- [ ] **Step 5 — GREEN 与基线：** 重跑测试；使用设计中的资源 hash、空的隔离 learner，运行三个 chuandao 阶段和高频词 query；用 eval 记录 48 条 dev、原有手写集、`core/data/corpus/heldout-wiki.tsv` 与 `heldout-lccc.tsv` 对照。归档命令、exit、配置、版本和输出到新建的 `.superpowers/sdd/2026-11-05-l1-stability/baseline/`，不可覆盖旧实验。未跑集合明确标未跑；手写/heldout 只作冻结验收，不据其结果调 bonus。
- [ ] **Step 6 — 检查点：** 只交付诊断能力、固定开发输入与基线，不改变排名；按执行方式记录验证/review，未经另行授权不 commit。

### Task 2: 有界主动偏好状态机与多切分仲裁

**Files:** Create `engine/src/selection.rs`、`learning/src/preferences.rs`、`learning/src/preferences/tests.rs`；Modify `engine/src/{lib.rs,learner.rs}`、`learning/src/{lib.rs,constants.rs}`。

**Interfaces:** Produces §1 的全部纯类型、Learner 默认方法、SelectionPreferences.query/observe/clear/rows/load/finish_load；Task 3 持久化，Task 4 调用 observe 所需快照。P/V 行模型与编解码分离。

- [ ] **Step 1 — 写失败测试：** `thresholds_one_through_four` 对每个 N 断言 N−1 无首选、N 建立；`passive_is_not_a_vote`；`interleaved_votes_are_not_consecutive`；`both_old_winners_need_a_new_round`；`recent_use_does_not_refresh_established_tick`；`selection_context_respects_eligible_readings`。使用 sample/testkit 音节，不用 raw key 持久身份。
- [ ] **Step 2 — RED：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p learning preferences` 与 `... -p engine selection`；预期缺新契约/状态机。
- [ ] **Step 3 — 最小实现：** 从同一规范读音 bucket 查状态；round 与 established tick 分开，选择旧 canonical winner 但它不是当前多切分有效 winner 时也须累计 N 票。默认常数 4096/4/2 集中定义，票数饱和到 4；NoLearner 保持无效果。
- [ ] **Step 4 — GREEN：** Step 1 同时预写以下边界测试，再在此统一运行：4097 键、同键第 5 个待竞争目标、建立项不被本键待竞争淘汰、相同 tick 平局、接近 u32::MAX、不相关键不被清票；query 不改变尺寸/顺序/tick。这些测试不能留到实现后才补写。
- [ ] **Step 5 — 检查点：** 状态机不访问 FS、不依赖 engine 运行态；记录测试结果，等待下一任务。

### Task 3: 新表保存、旧数据兼容与统计清理安全

**Files:** Create `learning/src/tsv/preferences.rs`；Modify `learning/src/{learner.rs,tables/mod.rs}`、`tsv/{mod.rs,read.rs,write.rs}`、`tables/tests.rs`；Create `learning/tests/selection_preference_persistence.rs`；Modify `learning/tests/data_safety.rs`。

**Interfaces:** Consumes Task 2 的 `PreferenceRow`；Produces `tsv::preferences::parse(line: &str) -> Option<PreferenceRow>`、`line(row: &PreferenceRow) -> Option<String>`、Rows.preferences、Rendered.preferences、FileLearner 两个新 trait 方法。`on_commit` 仍只推进一次 tick；随后 `on_active_selections` 用同一 tick 更新。

- [ ] **Step 1 — 写失败测试：** `pending_votes_and_winner_survive_reopen`、`legacy_uses_do_not_become_votes`、`preferences_only_statistics_clear_is_not_noop`、`clear_marker_blocks_preference_resurrection`、`unreadable_preferences_refuse_all_persist`。
- [ ] **Step 2 — RED：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p learning --test selection_preference_persistence`；验证尚无新表/清理行为。
- [ ] **Step 3 — 最小实现：** 在 read/load_into 的两条路径均接入新文件，未知版本与隔离失败沿用现有 blocked_files；边界验证 1–16 个汉字/匹配音节、票数/role/同键唯一首选与容量，内部不重复验证。write_all 顺序为旧四表 → preferences，个人表达正文先于其偏好发布。
- [ ] **Step 4 — GREEN/失败注入：** statistics.clear 先落标记，再清内存与新表，最后删标记；读取标记时忽略旧偏好，不因中途失败复活。扩展清理文案/统计判断所需事实，但不新增 public ABI 统计字段。测坏行、重复行、超容量、未来版本、写失败、清理前/后失败、原四表不变、空文件兼容。
- [ ] **Step 5 — 全 learning 验证：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p learning`；只有本次增量的真实覆盖率/失败可作证据，不读取真实用户学习目录。

### Task 4: 引擎贯通主动选择与按次计票

**Files:** Create `engine/src/engine/selection.rs`；Modify `engine.rs`、`composition.rs`、`engine/{learning.rs,personal_expressions.rs,l2.rs,preview.rs}`；Create `learning/tests/selection_intent_roundtrip.rs`；Modify 对应 composition 测试。

**Interfaces:** Produces `Engine::handle_with_selection_intent(&mut self, event: KeyEvent, intent: SelectionIntent) -> Frame`、`Engine::set_selection_threshold(&mut self, threshold: SelectionThreshold)`、`select_correction_with_intent(&mut self, token: CorrectionToken, intent: SelectionIntent) -> Frame`、`select_l2_candidate_with_intent(&mut self, token_id: u64, learn: bool, intent: SelectionIntent) -> Result<Frame, L2TokenError>`、`confirm_commit_with_intent(&mut self, prepared: PreparedCommit, receipt: AtomicCommitReceipt, intent: SelectionIntent) -> Result<CommitOutcome, CommitError>`。原 handle/select_correction/select_l2/confirm 方法委托 Passive。Association 的既有 PreparedCommit 确认接口可承接 typed intent，但没有生产调用者的旧接口不新增专用 ABI。

- [ ] **Step 1 — 写失败测试：** `explicit_select_votes_once`、`passive_space_still_learns_expression_without_vote`、`sentence_vote_is_not_per_internal_segment`、`partial_explicit_then_passive_tail_votes_only_for_the_part`、`restore_or_cancel_partial_discards_vote`、`raw_enter_discards_uncommitted_preference_evidence`、`paused_learning_does_not_vote`。
- [ ] **Step 2 — RED：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p learning --test selection_intent_roundtrip`。
- [ ] **Step 3 — 最小实现：** Segment 新增 `active_selection: Option<ActiveSelection>`，commit_partial 接收此事实；restore/clear 随段移除，不建平行待提交票队列。最终有效 commit 收集这些事实及当前主动整条选择；在一次 `learner.on_commit` 后一次调用 `on_active_selections`。保留原 selected 与表达保存语义。
- [ ] **Step 4 — 精确读音与配置：** 新私有 `prepare_active_selection` 从已校验候选文本/规范音节生成事实。Exact 根据所覆盖 raw span 的有界 DAG 收集竞争读音；Correction/更长 Completion/Association 只用选中最终规范读音，不把原错键/短前缀作为键。当前 composition 捕获 threshold，setter 只更新下一轮默认；不为此清 composition 或重算当前帧。
- [ ] **Step 5 — GREEN：** 覆盖字/词/句子/个人表达/L2 token、无效 index/token、不支持长度/Raw/英文/emoji、重复确认，以及全拼/小鹤相同规范读音共享票。以上只验证计票，首选应用在 Task 5。

### Task 5: 单一全局比较器、偏好应用与可比较联合评分

**Files:** Modify `engine/src/candidates/{evidence.rs,assemble.rs,prefix.rs}`、`engine/personal_expressions.rs`、`engine/selection.rs`、`constants.rs`、`config.rs`；Modify `engine/tests/candidate_ranking.rs`、`learning/tests/personal_expression_candidates.rs`；Create `learning/tests/stable_preference_ranking.rs`。

**Interfaces:** Consumes Task 2/4；Produces `Engine::current_selection_preference(&self) -> Option<SelectionPreference>`（只认当前合法召回与完整路径），CandidateEvidence 的 canonical reading、可选 established tick 和单一有效分；后续 L2 冲突门使用此方法，不从 index 0 文本猜偏好。

- [ ] **Step 1 — 写失败测试：** 静态/domain owner 合并后保留偏好；无偏好时 domain 合理整词能胜主库拼句，低分 domain 整词仍输给自然句；缺模型分不以 0 胜负 log score；候选池枚举顺序变化不影响结果。新增 `xian_preferences_can_be_reclaimed_after_n_votes` 与 `explicit_separator_excludes_other_reading`，每次改选达标前后断言首项文本及提交读音。
- [ ] **Step 2 — RED：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p learning --test stable_preference_ranking`；`... -p engine --test candidate_ranking`。旧来源测试不能简单删除，改成正/负两个有模型证据的场景。
- [ ] **Step 3 — 固定比较键：** 硬覆盖/状态/exact → 达标偏好及跨切分建立 tick → 无偏好路径的默认切分证据 → 仅两者都是 Completion 时比较新增音节数（Task 6）→ effective score → 来源/类型平局 → 规范读音/文本/稳定资源身份。standard_reading 不得在达标偏好之前否决另一合法切分；临时 token 与容器枚举顺序不作高优先级平局。candidate_list 内调用纯仲裁函数，public current_selection_preference 不得造成 candidate_list 与自身的递归调用，也不新建通用缓存。
- [ ] **Step 4 — 联合分公式：** 词的基础有效分复用 `Scorer::prefix_score`（已含个人贡献）；OOV 表达复用现有用户 floor、weight、personal mix；Sentence 用 path score，加一次整条 expression weight。同文同读音合并取这些有效证据的 max，不相加双计；保留真实静态提交 owner。合并后对有合法静态整词 owner 的候选加一次有界 `whole_word_bonus`，其余不加；ScoreEvidence 比较 effective，不再先比占位 model/learned/source。
- [ ] **Step 5 — 有限校准与 GREEN：** 为 `EngineConfig::set("whole_word_bonus", value)` 增加有限非负调优项，扫描固定网格 `{0, 0.5, 1, 2, 3, 4}`。Task 1 的 reported probes 与独立原创开发集全部满足、原开发门不回退时，选择最小值并写 constants；无可行值则停止并报告，不扩大网格追答案。冻结选择与构建 hash 后才跑 heldout。其他相近分数及真实句子胜出用参数化 fixture 固定，不把 bonus 等同“所有整词第一”。
- [ ] **Step 6 — 回归检查点：** current preference 必须由已达标事实且候选真实可召回，表达桶先为它保留一个名额再填其余到 4；删个人表达不能靠偏好表造回词；同文同读音只展示/提交/计票一次。

### Task 6: 扩展词库前缀补全与三阶段输入

**Files:** Modify `engine/src/lexicon.rs`、`candidates/completion.rs`、`candidates/assemble.rs`；Modify `engine/tests/candidate_ranking.rs`；Create `engine/tests/domain_completion.rs`。

**Interfaces:** 保持 `Lexicon::lookup_prefix(&self, specs: &[SyllableSpec], limit: usize) -> Vec<WordId>`；返回原有 base id 与带 domain tag 的 id，前缀补全仍 `complete=false`、CandidateKind::Completion，不进入 lattice 造句。

- [ ] **Step 1 — 写失败测试：** base/domain 各有不同长度扩展、同文同读音与同文异音；`domain_prefix_is_recalled_with_a_bounded_budget`、`complete_word_beats_long_completion`、`partial_input_never_claims_complete_reading`；断言候选身份及选择消耗键数。
- [ ] **Step 2 — RED：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p engine --test domain_completion`。
- [ ] **Step 3 — 最小实现：** 两本词库各只查询前缀索引，不扫描全词表。取现有预算的有界结果，补全内部按“新增音节数升序 → 同量纲 score 降序 → 规范读音/文本稳定平局”归并去重，再应用总预算；不得在合并前让 base 用完所有名额。将新增音节数携带到 CoverageEvidence，在同一个全局比较器中保持此顺序，不另作显示后救援。完整词仍先于 Completion。沿用已有完整路径触发范围，不扩展 fuzzy/简拼历史扫描。
- [ ] **Step 4 — GREEN 与正式资源：** query/eval 同时挂两库；`chuandao` 仍为正常词，`chuandaoqiao` 首行可选“船到桥头”补全，完整输入“船到桥头”首选。测试小鹤对应编码、limit=1/既有默认、domain 停用、空/无效前缀和多音字去重。
- [ ] **Step 5 — 检查点：** 若既有 completion_candidates 预算不能兼顾三阶段，先报告具体候选竞争证据；不暗增全局 max_candidates、改候选 UI 或引入独立补全救援排序。

### Task 7: 加法扩展 FFI 选择意图与运行时阈值

**Files:** Create `ffi/src/host/selection_intent.rs`、`ffi/tests/selection_intent.rs`；Modify `ffi/src/{host.rs,lib.rs,ai_abi.rs}`、`ai_host/exports.rs`、`host/{selection.rs,l2.rs,l2_promotion.rs}`、`cbindgen{,-ai}.toml`；Regenerate `include/lingxi_track_{a,b_ai}.h`。

**Interfaces:** Produces §1 五个新导出。旧入口调用相同 typed 内部路径、传 Passive；不更改 SelectionRecordV2 wire schema、event size、config size 或 flags 规则。阈值 setter 返回状态，不产生新帧，不推进 generation。

- [ ] **Step 1 — 写失败测试：** 四种域分别显式计票/被动不计；旧 ABI Select 不推断主动；非法 intent/threshold、stale stamp/token/projection、空 out 均零副作用；主动 CHAR 请求无效。`threshold_update_does_not_change_active_frame`。
- [ ] **Step 2 — RED：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p ffi --test selection_intent`，再运行 `--test layout --test ai_layout --test decode` 固定旧布局。
- [ ] **Step 3 — 最小实现：** 只在各入口边界解码一次 u32 意图与阈值，沿原 trusted mapping、token 单次消费、generation/digest 校验传到 Task 4；不新增“句柄下一次选择”的隐式状态。Association/完整补全的现有 preview/confirm 路径同样保留意图。
- [ ] **Step 4 — 生成/验证头：** 从根运行 `cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi --output core/crates/ffi/include/lingxi_track_a.h` 与 AI 配置对应命令；A 头排除 LxAiEvent 重载，B 头导出 typed AI 选择新符号。头文件不手写，不调用系统凭据 API。
- [ ] **Step 5 — GREEN：** 重跑意图与布局测试、`python3 -I /tmp/lingxi-l1-plan-cargo.py build --locked --offline --release -p ffi`；新增符号必须存在于新 archive，旧头/旧调用布局仍过。

### Task 8: macOS 真实动作意图贯通所有候选域

**Files:** Create `apple/macos/Sources/HostSupport/SelectionIntent.swift`、`Tests/NavigationTests/ActiveSelectionIntentTests.swift`、`Tests/FFIBridgeTests/SelectionIntentFFITests.swift`；Modify `Sources/RustHostBridge/RustHostBridge.swift`、`RustHostBridgeFFI/RustFFIBackend.swift`、`AIHostBridge/{AIHostBridge.swift,RustAIHostBridge.swift}`、`InputController/{InputController.swift,PredictionCoordinator.swift}`。

**Interfaces:** Produces `CandidateConfirmationOrigin { direct, keyboard }` 和纯值 `SelectionIntentTracker`：`mutating func navigated()`、`func intent(for origin: CandidateConfirmationOrigin) -> SelectionIntent`、`mutating func invalidate()`。四条 HostBackend/Bridge 选择重载显式接收 selectionIntent，PredictionCoordinator/AI bridge 继续传相同值。

- [ ] **Step 1 — 写失败测试：** 数字首项、数字非首项、点击是 explicit；直接 Space 是 passive，即使经 V2 publication、promotion 或 L2 token；导航后回首项确认也是 explicit；仅导航不计；导航后键入/删除/取消/换焦点不把标记带下一轮。
- [ ] **Step 2 — RED：** `LINGXI_FFI_ARCHIVE=<本工作树绝对路径>/core/target/release/libffi.a swift test --package-path apple/macos --filter ActiveSelectionIntentTests`；预期缺 tracker/意图重载。
- [ ] **Step 3 — 最小实现：** public 点击入口默认 direct，键盘 Space 的内部重路由必须显式传 keyboard 对应意图，不能因最后调用 selectCandidate(payload:) 就当点击。在导航动作实际进入候选域时设置 tracker；在输入候选状态失效/提交/激活变化时重置。Raw Enter 保持原语义，不能为了计票改成选择。
- [ ] **Step 4 — 接桥与真实 FFI：** RustFFIBackend 调 Task 7 新符号；AI event 仍用原稳定 selection payload，不附模型可写的意图字段。所有选择域在同一 host 串行队列执行；新 fake 显式模拟/记录重载，老 fake 不支持 explicit 时抛错误而非退回旧路径。
- [ ] **Step 5 — GREEN：** 运行 `--filter 'ActiveSelectionIntentTests|SelectionIntentFFITests|CandidateSelectionTests|CorrectionSelectionTests'`；面板一律 offscreen，临时 config/learner，禁止切输入法/抢焦点。重复 stale payload、单次消费失败不能增加票。

### Task 9: 设置 1–4 次、默认 2 次及配置应用

**Files:** Modify `HostSupport/LingxiConfiguration.swift`、`RustHostBridge/HostConfig.swift`、`RustHostBridge.swift`、`RustHostBridgeFFI/RustFFIBackend.swift`、`InputController/{PreferencesFieldValues.swift,PreferencesWindowController.swift,InputController.swift}`；Create `Tests/HostSupportTests/SelectionThresholdConfigurationTests.swift`、`Tests/TrackBTests/SelectionThresholdSettingsTests.swift`。

**Interfaces:** `LingxiConfiguration.selectionThreshold: Int = 2`，JSON `selection_threshold`；`HostConfig.selectionThreshold: UInt32 = 2`；bridge/backend `setSelectionThreshold(_ threshold: UInt32) throws`。配置值仅在解码/设置输入边界验证，内部传已验证整数。

- [ ] **Step 1 — 写失败测试：** 1/2/3/4 roundtrip，缺失/null/错误类型/0/5 均默认 2；旧 key/token/provider 不被修改；创建/激活/reload 使用保存值。运行中由 2 改 4 不取消已有偏好，也不在当前组合内改变已捕获阈值。
- [ ] **Step 2 — RED：** `swift test --package-path apple/macos --filter SelectionThresholdConfigurationTests`，以及链接新 archive 的 `--filter SelectionThresholdSettingsTests`。
- [ ] **Step 3 — 最小实现：** 现有学习/隐私设置区加 NSPopUpButton，项目恰为“1 次”“2 次”“3 次”“4 次”，AX id `Preferences.learning.selectionThreshold`。标签“主动选词调频次数”；说明“主动选中达到次数后设为首选，直接空格接受默认首选不计”。复用 existing row/style，无新窗口或稳定模式开关。
- [ ] **Step 4 — 持久/运行边界：** backend 创建后、首个键前应用 setter；字典 reload 沿 HostConfig 保留阈值；配置镜像激活/重载路径同步。沿用现有保存后 runtime-apply 错误反馈：区分“保存失败”和“已保存但未应用”，不得静默成功；不为失败新建全配置事务框架。修改阈值不追溯激活已有票，只由后续主动选择触发判断。
- [ ] **Step 5 — GREEN：** headless 设置断言四项/默认项/保存重开/清统计后的文案；暂停学习、隐私 gate 关闭不加票。更新清除学习统计说明，明确也清主动票与稳定首选、保留表达正文/用户词。

### Task 10: 同轮跳动取证与最小稳定性修复

**Files:** Create `ffi/tests/l1_stability.rs`、`apple/macos/Tests/TrackBTests/L1CandidateStabilityTests.swift`；现有取证入口 `HostSupport/CandidatePanelDebugTrace.swift`；若回放证实需修复，修改范围限 `engine.rs` 的 candidate_list/revision、`ffi/src/host.rs` 的现有候选缓存、`InputController` 的现有 generation/投影/导航路径。

**Interfaces:** Consumes Task 5 的最终 L1 顺序与当前偏好、现有 frame/digest/navigation/publication identity；不产生新公共 UI 快照/缓存 API。

- [ ] **Step 1 — 建回放断言：** 先测同输入重复 frame/querySlice/maintain/persist、同文本不同上下文的重复输入、AI 关闭、受控 L2.A、合法 L2.B、乱序/超时、导航后回首项。捕获 L1 顺序、显示顺序、digest、generation、revision 与最终选词映射；所有文本来自原创 fixture 或隔离 probe。
- [ ] **Step 2 — RED 或诚实的未复现：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p ffi --test l1_stability`；链接新 archive 跑 `swift test --package-path apple/macos --filter L1CandidateStabilityTests`。至少获得一个能解释实际跳动路径的失败回放，不能把原本已通过的确定性测试当作复现证据。
- [ ] **Step 3 — 证据决定落点：** L1 真的重排则修其状态/排序依赖；仅显示投影变化则修现有 publish/identity/freeze 连接；若实际只有一次合法 L2.B 且无已建立偏好，按设计边界区分而非误称 L1 调频。无复现时不写猜测修复，保留测试并在交付中列 concern；真实屏幕复现另行征得安装/采集授权。
- [ ] **Step 4 — GREEN：** 修复后重跑全部回放；同轮相同状态 L1 同序，晚到维护/上下文不抢排，导航对象不移动；真实键入/部分选词/方案或隐私失效仍能正常取消/重算。错误/旧 generation 仍零副作用。
- [ ] **Step 5 — 检查点：** 记录“事件 → 哪一层变化 → 修复 → 回放证据”；不使用新 presentation snapshot 方案、通用 memoization 或无界候选缓存。

### Task 11: L2.B 尊重稳定偏好，保留补充与正常置换

**Files:** Modify `ffi/src/host/{l2.rs,l2_promotion_apply.rs}`、`ffi/src/host/l2/tests.rs`（声明新测试模块）；Create `ffi/src/host/l2/tests/selection_preference.rs`；Modify `Tests/TrackBTests/L1CandidateStabilityTests.swift`。

**Interfaces:** Consumes `Engine::current_selection_preference()`；新增私有 `promotion_conflicts_with_selection_preference(&self, target: &str) -> bool`。不改模型请求 schema，不把个人偏好表发给 Provider。

- [ ] **Step 1 — 写失败测试：** 达标 A + 模型提议 B 时不置换；A 仍是首选，B 可按既有规则进入补充槽；模型目标本来是 A 不重复移动；无偏好时受控合法 Exact 仍能置换；只有 Pending 一票不能假称稳定偏好。
- [ ] **Step 2 — RED：** `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p ffi selection_preference`；确保受控完整 Exact 的无偏好正例确实触发 promotion，不利用 calibration 未配置的拒绝冒充门禁。
- [ ] **Step 3 — 最小实现：** resolve gate 前与 apply 再校验处复用同一冲突判断；只看当前完整读音的有效稳定偏好。若用户换词/清理/资源变化，旧 pending projection 必须由既有身份失效处理。保留 L2.A dedupe/槽位、无偏好 L2.B、已选前缀、隐私和单次 apply。
- [ ] **Step 4 — GREEN：** 加测不同上下文不推翻 A、未匹配长输入不继承短词保护、AI on/off 同一达标首选；经投影默认 Space passive、数字/导航确认 explicit；补全按完整规范读音计票而不是前缀。
- [ ] **Step 5 — 检查点：** 记录模型提议与本地 veto 的分层证据，不把“关闭全部 L2.B”当验收通过。

### Task 12: 全链路、质量/性能验收与事实源同步

**Files:** Create `ffi/tests/l1_ranking_resources.rs`、`Tests/NavigationPerformanceTests/SelectionPreferencePerformanceTests.swift`；Modify `apple/macos/Scripts/profile-personal-expressions/run.sh`（复用现有隔离性能骨架）；Create `docs/eval/2026-11-05-l1-ranking-learning-stability.md`；同步设计 §10 所列旧规范与必要 CLAUDE/AGENTS 指针。

**Interfaces:** 正式资源测试读 `LINGXI_L1_BASE`、`LINGXI_L1_DOMAIN` 两个绝对路径；`LINGXI_REQUIRE_REAL_RESOURCES=1` 时资源缺失必须 FAIL。所有学习目录 tempfile 创建，不加载真实历史；默认无资源可显式 skip，但 skip 不算本任务验收。

- [ ] **Step 1 — 写资源回归：** 通过公共 host ABI 同时挂两库，记录 hashes；三阶段输入、冷启动高频词、2 次主动建立、反向需新 2 次、保存重启、全拼/小鹤、旧错表达与正确 owner 冲突。报告词仅使用用户提供的 reported probes，不从参考项目导入词表/期望文本；原创同结构 fixture 测泛化。
- [ ] **Step 2 — 跑正式门：** 设置上述变量后 `python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p ffi --test l1_ranking_resources -- --nocapture`。预期每组真实执行，无 SKIP；fixture 成功不能代替本项。
- [ ] **Step 3 — 全量质量/功能：** `... fmt --all --check`、`... clippy --all-targets --all-features -- -D warnings`、`... test --workspace`、`... llvm-cov --workspace --fail-under-lines 80`、`... check -p engine --target aarch64-apple-ios`；必要时安装目标/工具须先遵循权限，不因缺工具假称通过。Swift 链接本工作树新 archive，运行 `swift test --package-path apple/macos --enable-code-coverage`，所有新增 UI 测试 headless/offscreen。
- [ ] **Step 4 — 留出与性能：** 用 Task 1 新 domain CLI 重跑同版本资源的既有原创/heldout 集并与冻结基线对照，不读留出集继续调 bonus。性能场景为偏好为空/4096 键/同音四挑战/多切分/连续提交/维护/domain 前缀；warmup=200、samples=2000，复用原 runner 新进程隔离。报告按键、offscreen 首次候选、L2 应用 P50/P95/P99、峰值与分配；真实屏幕可见延迟未测则明确标注，不把 offscreen 等同真实 IME。
- [ ] **Step 5 — 同步事实源：** 对 11-01 表达保存与主动偏好区别、11-03 全局比较契约、v2.0 与 AI ranking 的个人偏好冲突门逐处标“2026-11-05 修订”；撤回 snapshot 文档不恢复。只在宪法级表述冲突时成对同步根 CLAUDE/AGENTS/core 指针，不复制内部字段表到 Tier 1。
- [ ] **Step 6 — 独立整分支 review 与交付：** 依用户选择的执行流程完成 review，修复确认的问题后重跑对应 gate；报告基线已有失败、新增失败、跳动仍未复现的范围、性能未达标及未执行的真实 IMK 验证。未经另行授权不 commit/push/merge/install；不以本计划批准代替上述授权。

## 2. 实施停止条件与验收记录

- 核心根因不同于已复现证据、受控失败回放不能成立、限定 bonus 网格无可行点或出现新普遍质量退化时，停止对应修改并汇报；不要继续叠加阈值/白名单。
- 同轮跳动无法复现时可以完成已证明的排序/调频修复，但交付必须标未完全验证；不能声称用户报告的两种跳动都已解决。
- ABI 生成头/布局、隐私、安全输入、选择身份、学习数据安全或 80% Rust 覆盖门不通过，不能进入完成声明。
- 所有 baseline/candidate 测量写新目录，附 HEAD、resource hashes、config、样本数、命令与退出码；不覆盖旧证据，不把真实学习数据提交。
- 质量门以设计规定的确定性零违规与既有正式门为准；基线本已失败的门单列，新增退化不能用“基线也红”豁免。

## 3. 自审与执行交接

作者已完成自行审阅（未另派计划审阅 agent）：

- 设计覆盖：§§1–4 → Task 1/5；§5 → Task 4/7/8；§6 → Task 2–5；§7 → Task 5/6；§8 → Task 10/11；§9 → Task 3/7/9；§§10–13 → Task 1/12 与本节。
- 步骤检查：每个任务都有具体 RED/GREEN、接口和检查点；48 条开发输入与 bonus 网格/停止条件明确，不留“适当调参”空项。
- 类型/路径检查：修正 PreferenceRow 在前置任务中的归属、实际 AIHostBridge.swift 文件名、旧 CorrectionToken 选择的意图传递与新增测试模块声明。
- Review Focus：五类失效均已分配到具名测试；补全扩展长度在唯一比较器内排序，不另建救援步骤。
- 比例与范围：12 个依赖任务，复用当前模块，无新通用框架、第二套排序器或原始输入日志；实现代码仍为零。

2026-11-05 执行记录：用户已批准计划并选择 **Native**。任务步骤保留为原计划，实际 RED/GREEN、执行裁决与完成检查点记录在本计划工作树的 `.superpowers/sdd/2026-11-05-l1-ranking-learning-stability/progress.md`；最终证据与未通过项见 [验收报告](../../eval/2026-11-05-l1-ranking-learning-stability.md)。当前仍在验收，不能把设计/计划批准当作性能达标、独立 review、提交或安装授权。
