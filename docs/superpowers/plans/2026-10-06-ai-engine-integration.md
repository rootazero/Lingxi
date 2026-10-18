# Lingxi AI 引擎集成实施计划

> **〔2026-10-18 执行约束（Task 0 文档同步）〕** 不得按旧 rank/reorder/Continuation 步骤执行；相关步骤已被 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，§16）覆盖。继续执行的部分必须与 1018 spec 的尾槽候选 + 联想区 + Tab-only 接受语义一致。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在不进入 Track A 的前提下，为 `ai` crate 建立 L1 候选快照、Track B 候选重排、有界输入上下文、无标点纠错建议和显式 Track C 的完整 Rust 契约。

**Architecture:** `engine` 继续只负责确定性按键到 `Frame`；未来 host façade 从 `Frame` 构造 `CandidateSnapshot`，交给 `ai::AiRuntime` 的统一 Scheduler。`ai` 只返回合法候选排列、独立纠错建议和结构化 Provider effects，所有异步结果用 generation、revision、digest 和目标范围校验；Engine 不依赖 AI。

**Tech Stack:** Rust 2024、rust-version 1.96、`thiserror`、现有 `proptest`；不新增依赖，不使用 Tokio、Rayon、线程、系统时钟或网络。

**Spec:** `docs/superpowers/specs/2026-10-06-ai-engine-integration-design.md`

## Global Constraints

- Track A 完全本地同步，单键 p99 ≤ 5ms；`Engine::handle()` 不调用 AI、不等待 Provider、不创建 Provider request。
- `ai` 不依赖 `engine`；Rust 层不联网、不采音、不调用系统 API、不启动线程、不读取系统时钟。
- 所有时间由宿主注入；Track B debounce 初始范围为 50–150ms；timer 由宿主持有。
- AI 候选只能返回当前 L1 候选的完整合法排列，不能添加、删除、改写候选或改变 Engine preedit。
- 候选结果必须匹配 `Generation + CompositionRevision + ContextRevision + CandidateDigest`；纠错结果还必须匹配 target、original digest 和 transaction 状态。
- `ContextBuffer` 上限为 4096 UTF-8 字节、最多 64 段；超限淘汰最旧完整段，不截断当前段。
- 本地 Track B 纠错只生成建议；Track C 仅由用户显式纠错、改写、翻译、回复或 Agent 意图触发。
- 密码 / 安全输入禁止云端请求；错误、统计和日志不得包含用户文本、完整上下文、完整 Provider 输出或剪贴板内容。
- 活动 request、context、suggestion 有界；非测试代码不使用 `unwrap` / `expect`，不新增 `unsafe`。
- 每条 Cargo 命令前在 `/tmp/lingxi-cargo.lock` 下重新检查可用内存估算；低于 4 GiB 时只清理系统页缓存后复查，不删除项目文件；Cargo 串行执行。
- 代码文件遵守 `core/CLAUDE.md` 的 200–400 行常规规模、800 行上限、函数 50 行内和嵌套不超过 4 层。

## Review Focus

- 同一 generation 内候选内容变化：旧排列必须因 composition revision 或 digest 不匹配而被丢弃；由 Task 3 的候选交付测试覆盖。
- Provider 返回缺失、重复、未知候选 id：必须整条丢弃且保留 L1 顺序；由 Task 1/3 的校验测试覆盖。
- 上下文达到 4096 字节且最新段超过剩余空间：必须淘汰完整旧段并保留最新段；由 Task 2 的容量测试覆盖。
- 无标点聊天的 QuietPeriod：只能生成 CorrectionSuggestion，不能自动写回宿主或触发云端 Track C；由 Task 4/5 的边界和事务测试覆盖。
- 语音 Final 迟到或隐私收紧：不能隐式触发 Track C，旧 Provider result 必须零副作用；由 Task 6 的回归测试覆盖。

---

### Task 1: 建立候选快照、版本和结构化输出类型

**Files:**
- Create: `core/crates/ai/src/candidate.rs`
- Create: `core/crates/ai/tests/candidate.rs`
- Modify: `core/crates/ai/src/types.rs: public identity and provider output types`
- Modify: `core/crates/ai/src/lib.rs: module declarations and controlled exports`
- Modify: `core/crates/ai/tests/public_api.rs: public type assertions`

**Interfaces:**
- Produces `CandidateId`, `CandidateDigest`, `TextDigest`, `CompositionRevision`, `ContextRevision`, `CandidateItem`, `CandidateKind`, `CandidateSnapshot`, `CandidateReorder` and shared `Confidence`。
- `CandidateSnapshot::new(generation: Generation, composition_revision: CompositionRevision, context_revision: ContextRevision, phonetic: String, candidates: Vec<CandidateItem>) -> Result<Self, CandidateSnapshotError>`。
- `CandidateSnapshot::validate_reorder(&self, reorder: &CandidateReorder) -> Result<Vec<usize>, CandidateReorderError>`：只接受与快照完全相同的完整排列，返回用于展示重排的当前索引序列。
- `CandidateReorder::new(request_id: RequestId, generation: Generation, composition_revision: CompositionRevision, context_revision: ContextRevision, candidate_digest: CandidateDigest, ordered_ids: Vec<CandidateId>, confidence: Option<Confidence>) -> Self`。
- `CandidateKind` 是 ai 自有的无依赖标签，含 `Sentence`、`Word`、`Char`、`Raw`、`Completion`；host façade 负责从 Engine 的 kind 映射。
- `CandidateId`、`CandidateDigest`、`TextDigest` 使用封装的 `u64`，提供 `new` / `get`；`Confidence` 使用 0–10000 的 `u16` basis points，提供范围校验；digest 仅作确定性身份校验，不宣称密码学安全。

- [ ] **Step 1: Write the failing tests**

  在 `core/crates/ai/tests/candidate.rs` 中写测试：
  - `snapshot_rejects_duplicate_candidate_ids`：构造重复 id，断言 `CandidateSnapshotError::DuplicateId`。
  - `reorder_accepts_exact_permutation`：同一快照的完整排列返回正确索引序列。
  - `reorder_rejects_missing_duplicate_unknown_and_stale_digest`：分别断言缺 id、重复 id、未知 id、generation/revision/digest 不匹配全部失败。
  - `reorder_does_not_change_candidate_payload`：校验只返回索引，不修改候选文本、`key_span` 或 kind。
  - `candidate_capacity_is_bounded`：超过候选数量上限或 id 序列上限被拒绝。

- [ ] **Step 2: Run tests to verify they fail**

  Run from `core/` with the project cargo guard and memory check:
  `cargo test -p ai --test candidate`

  Expected: FAIL because the new types and validation methods do not exist.

- [ ] **Step 3: Implement `candidate.rs` and the shared revision types**

  添加受容量保护的候选快照和结果校验。构造快照时检查候选 id 唯一、候选文本与序列长度上限；`validate_reorder` 先校验四项身份，再用一次布尔 seen 表检查排列完整性，失败不返回部分结果。候选文本保留在快照中，digest 不输出原文。

- [ ] **Step 4: Export the types and run the focused tests**

  在 `lib.rs` 中只导出宿主和 Provider 必需的值类型；更新 `public_api.rs` 的 `Debug + Clone + Eq` 断言。运行 `cargo test -p ai --test candidate --test public_api`，Expected: PASS。

- [ ] **Step 5: Commit**

  ```bash
  git add core/crates/ai/src/candidate.rs core/crates/ai/src/types.rs core/crates/ai/src/lib.rs core/crates/ai/tests/candidate.rs core/crates/ai/tests/public_api.rs
  git commit -m "feat: add candidate ranking contracts"
  ```

### Task 2: 实现有界 ContextBuffer 和 BoundarySignal

**Files:**
- Create: `core/crates/ai/src/context.rs`
- Create: `core/crates/ai/tests/context.rs`
- Modify: `core/crates/ai/src/constants.rs: AI capacity constants`
- Modify: `core/crates/ai/src/lib.rs: context exports`

**Interfaces:**
- Produces `ContextBuffer`, `ContextSegment`, `ContextWindow`, `ContextRevision`, `BoundarySignal`, `BoundaryKind`, `TextTarget`, `ContextClearReason`, `ContextError`。
- `ContextSegment { text: String, source: Source, generation: Generation }`；`TextTarget { session: SessionId, anchor: Cursor, head: Cursor }`。
- `ContextBuffer::new(session_id: SessionId) -> Self`。
- `ContextBuffer::append(&mut self, segment: ContextSegment) -> Result<ContextRevision, ContextError>`：拒绝单段超过 4096 字节；按完整段淘汰旧段并推进 revision。
- `ContextBuffer::snapshot(&self) -> ContextWindow`：返回与 Buffer 解耦的只读副本。
- `ContextBuffer::clear(&mut self, reason: ContextClearReason) -> ContextRevision`。
- `ContextWindow::revision(&self) -> ContextRevision`、`bytes(&self) -> usize`、`segments(&self) -> &[ContextSegment]`。
- `BoundarySignal::new(kind: BoundaryKind, now_ms: u64, target: TextTarget, explicit: bool) -> Self`。

- [ ] **Step 1: Write the failing tests**

  在 `core/crates/ai/tests/context.rs` 中写测试：
  - `append_advances_revision_and_snapshot_is_owned`：append 后 revision 增加；修改 Buffer 后旧 Window 不变。
  - `context_evicts_complete_old_segments_at_byte_limit`：构造总量超过 4096 字节，断言只淘汰旧完整段，最新段不被截断。
  - `context_rejects_single_segment_over_limit`：单段超限返回结构化错误且 Buffer/revision 不变。
  - `context_evicts_after_sixty_four_segments`：断言最多保留 64 段。
  - `clear_invalidates_old_revision`：clear 后旧 window revision 不再匹配。
  - `boundary_signal_preserves_injected_time_and_target`：验证 no clock semantics。

- [ ] **Step 2: Run tests to verify they fail**

  Run: `cargo test -p ai --test context`

  Expected: FAIL because `ContextBuffer` and `BoundarySignal` are not defined.

- [ ] **Step 3: Implement `context.rs` and constants**

  在 `constants.rs` 集中定义 `MAX_CONTEXT_BYTES = 4096`、`MAX_CONTEXT_SEGMENTS = 64` 及单段/边界请求容量。Buffer 使用 `VecDeque` 或等价的有界顺序容器；淘汰、clear 和 snapshot 都只做内存操作，不落盘、不记录用户文本。

- [ ] **Step 4: Run focused tests and source constraints**

  Run: `cargo test -p ai --test context --test source_constraints`

  Expected: PASS；source constraints 不应发现 `std::time`、线程、Tokio 或系统 API。

- [ ] **Step 5: Commit**

  ```bash
  git add core/crates/ai/src/context.rs core/crates/ai/src/constants.rs core/crates/ai/src/lib.rs core/crates/ai/tests/context.rs
  git commit -m "feat: add bounded input context"
  ```

### Task 3: 将候选重排接入 Provider、Registry 和 Scheduler

**Files:**
- Modify: `core/crates/ai/src/types.rs: ProviderRequest, ProviderResult, ProviderStatus`
- Modify: `core/crates/ai/src/provider.rs: ProviderCapabilities and LanguageModelProvider`
- Modify: `core/crates/ai/src/registry.rs: operation metadata and bounded records`
- Modify: `core/crates/ai/src/scheduler.rs: candidate Track B slot`
- Modify: `core/crates/ai/src/route.rs: candidate ranking route`
- Modify: `core/crates/ai/src/runtime/mod.rs: scheduling and delivery`
- Create: `core/crates/ai/tests/candidate_runtime.rs`
- Modify: `core/crates/ai/tests/provider.rs`, `core/crates/ai/tests/scheduler.rs`, `core/crates/ai/tests/public_api.rs`

**Interfaces:**
- `ProviderOperation` 在本任务只增加 `CandidateRanking(CandidateRankingInput)`；`Correction` 由 Task 4、`Rewrite` / `Action` 由 Task 6 增加。
- `CandidateRankingInput { snapshot: CandidateSnapshot, context: ContextWindow, privacy: RequestPrivacy }`。
- `ProviderRequest::operation(&self) -> &ProviderOperation` and `ProviderRequest::context(&self) -> &ContextWindow`。
- `ProviderResult::new(request_id: RequestId, generation: Generation, track: Track, status: ProviderStatus, output: Option<ProviderOutput>, usage: ProviderUsage) -> Self`。
- `ProviderStatus` 只表示 `Succeeded`、`Failed(FailureCode)` 或 `TimedOut`；成功内容统一放在 `ProviderOutput`，不再使用 `Succeeded(String)`。
- `ProviderOutput` 在本任务定义 `CandidateReorder(CandidateReorder)`、`Continuation(Continuation)`、`FinalText(FinalText)`；`Suggestion` 由 Task 4 增加。
- `ProviderCapabilities::supports_operation(&self, operation: OperationKind) -> bool`。
- `AiRuntime::schedule_candidate_ranking(&mut self, snapshot: CandidateSnapshot, context: ContextWindow, now_ms: u64) -> Vec<SchedulerEffect>`。
- `AiRuntime::deliver` 对 `CandidateReorder` 返回结构化 `Delivery` effect；结果校验失败返回 stale/invalid outcome，不修改当前展示顺序。

- [ ] **Step 1: Extend provider tests before implementation**

  在 `candidate_runtime.rs` 与现有 provider 测试中加入：
  - `candidate_ranking_is_debounced_and_emits_wake`：调度只返回 `WakeAt`，不阻塞并立即发 request。
  - `candidate_ranking_emits_one_latest_request`：新快照取消旧槽位，同一时刻最多一个候选 request。
  - `candidate_ranking_applies_only_matching_snapshot`：正确排列生成候选排序 effect。
  - `candidate_ranking_drops_stale_revision_and_digest`：四项身份任一不匹配均零副作用。
  - `candidate_ranking_failure_keeps_l1_order`：失败/超时/隐私收紧不产生替代候选。
  - `track_a_never_creates_provider_request`：键盘 L1 dispatch 仍不发 Provider request。

- [ ] **Step 2: Run the affected tests to capture the old contract failures**

  Run: `cargo test -p ai --test candidate_runtime --test provider --test scheduler --test public_api`

  Expected: new candidate tests fail to compile or fail because no candidate operation/effect exists；现有语音和旧 Provider 测试应先保留其原失败信息，不能删除以掩盖回归。

- [ ] **Step 3: Add structured provider operation and output types**

  将旧 `ProviderStatus::Succeeded(String)` 迁移为结构化 `ProviderOutput`；更新 MockProvider、registry 的 original input/operation 保存和所有测试构造器。保留语音已有 `FinalText` 语义，但不再让字符串结果承担候选重排或纠错语义。

- [ ] **Step 4: Add candidate Track B scheduling and runtime delivery**

  Scheduler 新增独立 candidate slot，复用现有宿主 `WakeAt`、逻辑取消和 request identity；`schedule_candidate_ranking` 以 `CandidateRankingInput` 生成 request。`deliver` 先检查 registry、generation、track，再调用 `CandidateSnapshot::validate_reorder`；任何失败不改 continuation、context 或展示快照。

- [ ] **Step 5: Migrate existing tests and run focused gates**

  更新 `voice_tracks.rs`、`voice_types.rs`、`provider.rs` 等旧测试到结构化 output，并运行：
  `cargo test -p ai --test candidate_runtime --test provider --test scheduler --test voice_tracks --test public_api`

  Expected: PASS；Candidate 与 Continuation 的 effect 类型独立。

- [ ] **Step 6: Commit**

  ```bash
  git add core/crates/ai/src/types.rs core/crates/ai/src/provider.rs core/crates/ai/src/registry.rs core/crates/ai/src/scheduler.rs core/crates/ai/src/route.rs core/crates/ai/src/runtime/mod.rs core/crates/ai/tests/candidate_runtime.rs core/crates/ai/tests/provider.rs core/crates/ai/tests/scheduler.rs core/crates/ai/tests/public_api.rs core/crates/ai/tests/voice_tracks.rs core/crates/ai/tests/voice_types.rs
  git commit -m "feat: schedule asynchronous candidate ranking"
  ```

### Task 4: 建立纠错建议类型和边界触发流程

**Files:**
- Create: `core/crates/ai/src/correction.rs`
- Create: `core/crates/ai/tests/correction.rs`
- Modify: `core/crates/ai/src/types.rs: correction operation and output`
- Modify: `core/crates/ai/src/scheduler.rs: correction Track B slot`
- Modify: `core/crates/ai/src/runtime/mod.rs: boundary dispatch`
- Modify: `core/crates/ai/src/lib.rs: correction exports`

**Interfaces:**
- `ProviderOperation` 增加 `Correction(CorrectionInput)`；`ProviderOutput` 增加 `Suggestion(CorrectionSuggestion)`。
- `CorrectionInput { signal: BoundarySignal, target: TextTarget, text: String, original_digest: TextDigest, context: ContextWindow, privacy: RequestPrivacy }`；文本和 context 均受已有容量上限约束。
- `CorrectionSuggestion::new(suggestion_id: SuggestionId, generation: Generation, context_revision: ContextRevision, target: TextTarget, original_digest: TextDigest, replacement: String, confidence: Confidence, origin: CorrectionOrigin) -> Result<Self, CorrectionError>`。
- `CorrectionSuggestion::is_current(&self, generation: Generation, context_revision: ContextRevision, target: &TextTarget, original_digest: TextDigest) -> bool`。
- `AiRuntime::apply_boundary(&mut self, signal: BoundarySignal) -> Vec<SchedulerEffect>`：Punctuation、CandidateCommit、QuietPeriod、SendAction、FocusChange 可进入本地 Track B；`ExplicitCorrection` 只创建显式意图入口，由 Task 6 决定是否 Track C。
- `AiRuntime::suggestion(&self) -> Option<&CorrectionSuggestion>` and `AiRuntime::dismiss_suggestion(&mut self, suggestion_id: SuggestionId)`。

- [ ] **Step 1: Write failing tests**

  在 `correction.rs` 中测试：
  - `quiet_period_creates_local_correction_request_without_cloud_track_c`。
  - `punctuation_and_send_are_boundary_signals`。
  - `suggestion_requires_current_generation_context_target_and_digest`。
  - `low_confidence_suggestion_is_rejected_before_exposure`。
  - `new_boundary_replaces_previous_suggestion`。
  - `suggestion_payload_is_bounded_and_empty_replacement_is_rejected`。

- [ ] **Step 2: Run focused tests to verify failure**

  Run: `cargo test -p ai --test correction`

  Expected: FAIL because correction domain types and boundary runtime entry do not exist.

- [ ] **Step 3: Implement correction domain types and validation**

  在 `correction.rs` 集中放置 suggestion capacity、confidence validation、origin 和 target matching。建议对象永不直接调用宿主写回；只有结构化 output effect 可以被组合层展示。

- [ ] **Step 4: Implement BoundarySignal dispatch**

  `apply_boundary` 使用宿主传入 `now_ms`，通过 Scheduler 的本地 Track B debounce 生成 request；QuietPeriod、标点和提交都不得走云端 Track C。新 boundary 使旧 suggestion 隐藏或回收，并在 context/generation 改变时拒绝旧结果。

- [ ] **Step 5: Run focused tests and commit**

  Run: `cargo test -p ai --test correction --test context --test scheduler`

  Expected: PASS。

  ```bash
  git add core/crates/ai/src/correction.rs core/crates/ai/src/types.rs core/crates/ai/src/scheduler.rs core/crates/ai/src/runtime/mod.rs core/crates/ai/src/lib.rs core/crates/ai/tests/correction.rs
  git commit -m "feat: add boundary driven correction suggestions"
  ```

### Task 5: 将纠错建议安全连接到 EditTransaction

**Files:**
- Modify: `core/crates/ai/src/transaction.rs: target digest and suggestion acceptance`
- Modify: `core/crates/ai/src/error.rs: structured suggestion/target errors`
- Modify: `core/crates/ai/src/runtime/mod.rs: accept and dismiss APIs`
- Create: `core/crates/ai/tests/correction_transaction.rs`
- Modify: `core/crates/ai/tests/transaction.rs`, `core/crates/ai/tests/transaction_properties.rs`, `core/crates/ai/tests/public_api.rs`

**Interfaces:**
- `EditTransaction::begin_suggestion(suggestion: &CorrectionSuggestion, transaction_id: TransactionId) -> Result<PendingTransaction, AiError>`。
- `AiRuntime::accept_suggestion(&mut self, suggestion_id: SuggestionId, transaction_id: TransactionId, target: TargetSnapshot, original_digest: TextDigest) -> Result<PendingTransaction, AiError>`。
- `PendingTransaction` 新增只读 `original_digest() -> TextDigest`；既有 generation/session/anchor/head 校验保持不变。
- `AiRuntime::apply_accepted_edit(&mut self, transaction: &mut EditTransaction, target: &TargetSnapshot, replacement: String) -> Result<AppliedEdit, AiError>`。

- [ ] **Step 1: Write failing transaction tests**

  在 `correction_transaction.rs` 中测试：
  - `accepting_current_suggestion_creates_one_pending_transaction`。
  - `changed_cursor_generation_session_or_original_digest_rejects_atomically`。
  - `accepted_suggestion_cannot_be_applied_twice`。
  - `successful_edit_advances_generation_and_invalidates_old_results`。
  - `suggestion_acceptance_does_not_call_engine_or_learner`：验证 AI crate 只返回事务结果，不持有 Engine。

- [ ] **Step 2: Run tests to verify failure**

  Run: `cargo test -p ai --test correction_transaction --test transaction --test transaction_properties`

  Expected: new tests fail to compile until digest-aware transaction APIs exist；现有 transaction tests不得被删改为绕过校验。

- [ ] **Step 3: Extend transaction state with original digest**

  给 `PendingTransaction` 和 `AppliedEdit` 保存候选/目标原文 digest；接受 suggestion 时先验证 suggestion 状态、generation、session、target 和 digest，再创建 Pending 状态。失败必须原子地返回 `Stale` 或 `Rejected`，不清空可重试的外部状态。

- [ ] **Step 4: Connect runtime acceptance and single-apply lifecycle**

  Runtime 成功应用后回收 suggestion、推进 generation、使候选和 Provider request 失效；Provider 迟到结果只能返回 stale outcome。不得在 ai crate 中执行宿主文本写入。

- [ ] **Step 5: Run focused and property tests**

  Run: `cargo test -p ai --test correction_transaction --test transaction --test transaction_properties --test properties`

  Expected: PASS；原有 EditTransaction 状态机和属性不变量继续成立。

- [ ] **Step 6: Commit**

  ```bash
  git add core/crates/ai/src/transaction.rs core/crates/ai/src/error.rs core/crates/ai/src/runtime/mod.rs core/crates/ai/tests/correction_transaction.rs core/crates/ai/tests/transaction.rs core/crates/ai/tests/transaction_properties.rs core/crates/ai/tests/public_api.rs
  git commit -m "feat: bind correction suggestions to edit transactions"
  ```

### Task 6: 收紧显式 Track C 并清理旧结果路径

**Files:**
- Modify: `core/crates/ai/src/runtime/voice.rs: Final handling and explicit refinement`
- Modify: `core/crates/ai/src/route.rs: explicit operation routing`
- Modify: `core/crates/ai/src/provider.rs: operation capabilities`
- Modify: `core/crates/ai/src/runtime/mod.rs: explicit Track C entry and output`
- Modify: `core/crates/ai/src/scheduler.rs: remove obsolete configuration/paths`
- Modify: `core/crates/ai/src/continuation.rs: preserve candidate separation`
- Modify: `core/crates/ai/tests/voice_tracks.rs`, `core/crates/ai/tests/voice_privacy.rs`, `core/crates/ai/tests/voice_session.rs`, `core/crates/ai/tests/source_constraints.rs`
- Create: `core/crates/ai/tests/explicit_track_c.rs`

**Interfaces:**
- `AiRuntime::request_explicit_operation(&mut self, operation: ProviderOperation, generation: Generation, now_ms: u64) -> Vec<SchedulerEffect>`。
- `ProviderCapabilities::supports_operation(&self, kind: OperationKind) -> bool`；不支持的 operation 在 Scheduler 侧拒绝，不创建 registry record。
- 语音 `Final` 只返回本地 recognized/preview final；`AiRuntime::request_explicit_operation` 才能为 `Voice` 发 refinement Track C。
- 旧 `FinalReady` 只能保留在语音领域仍需要的结构化 final 通道，删除其作为一般键盘纠错字符串结果的用法；删除未使用 `committed_merge_ms` 等死配置前先由测试确认无调用者。

- [ ] **Step 1: Write regression tests**

  在 `explicit_track_c.rs` 和现有 voice tests 中加入：
  - `voice_final_does_not_issue_track_c_implicitly`。
  - `explicit_voice_refinement_issues_track_c`。
  - `quiet_period_punctuation_and_candidate_commit_never_issue_cloud_request`。
  - `unsupported_provider_operation_is_rejected_before_registry_insert`。
  - `privacy_tightening_cancels_cloud_request_and_late_result_is_side_effect_free`。
  - `continuation_never_enters_candidate_reorder_output`。

- [ ] **Step 2: Run tests against old behavior**

  Run: `cargo test -p ai --test explicit_track_c --test voice_tracks --test voice_privacy --test voice_session`

  Expected: the implicit voice-final test fails against current behavior, proving the regression is pinned before cleanup.

- [ ] **Step 3: Implement explicit operation routing and capability checks**

  将 Track C 的调度入口收敛为显式 operation；voice final path 只完成识别文本生命周期，不再自动调用 `dispatch_voice_final`。对 capability 不支持、隐私不允许或输入超限的请求在 registry 插入前拒绝。

- [ ] **Step 4: Remove dead paths and migrate public tests**

  删除确认无调用者的旧字段、旧 free-string output 分支和重复结果通道；更新 source constraint test，确保不出现旧 `SpeechProvider`、错误的自动云端路径或新依赖。保留已有 voice fallback 的结构化 origin 语义。

- [ ] **Step 5: Run the complete AI test suite**

  Run: `cargo test -p ai --all-targets --all-features`

  Expected: PASS；generation 单调、request 有界、语音 session、privacy、transaction 和 candidate/correction tests 全部通过。

- [ ] **Step 6: Commit**

  ```bash
  git add core/crates/ai/src/runtime/voice.rs core/crates/ai/src/route.rs core/crates/ai/src/provider.rs core/crates/ai/src/runtime/mod.rs core/crates/ai/src/scheduler.rs core/crates/ai/src/continuation.rs core/crates/ai/tests/explicit_track_c.rs core/crates/ai/tests/voice_tracks.rs core/crates/ai/tests/voice_privacy.rs core/crates/ai/tests/voice_session.rs core/crates/ai/tests/source_constraints.rs
  git commit -m "fix: require explicit track C operations"
  ```

### Task 7: 完成公共契约审计、属性测试和全局门禁

**Files:**
- Modify: `core/crates/ai/tests/properties.rs: candidate/context/suggestion state model`
- Modify: `core/crates/ai/tests/voice_properties.rs: explicit Track C invariant`
- Modify: `core/crates/ai/tests/public_api.rs: final root exports`
- Modify: `core/crates/ai/tests/source_constraints.rs: dependency and forbidden API checks`
- Modify: `docs/superpowers/specs/2026-10-06-ai-engine-integration-design.md: implementation status only if required by project convention`
- Modify: `core/CLAUDE.md: AI overview only if the final public boundary differs`

**Interfaces:**
- No new product API; this task verifies the interfaces produced by Tasks 1–6.
- Property model must preserve: generation monotonicity, candidate reorder all-or-nothing, context boundedness, suggestion single-apply, active request bound and stale zero side effects.

- [ ] **Step 1: Add property tests before final gates**

  Extend proptest models with random candidate permutations, context append/clear, boundary signals, provider result order, privacy changes and transaction acceptance. Assert after every operation: no panic, active requests within configured bound, context ≤ 4096 bytes/64 segments, no stale result changes visible state, and no suggestion applies twice.

- [ ] **Step 2: Run property and public API tests**

  Run: `cargo test -p ai --test properties --test voice_properties --test public_api --test source_constraints`

  Expected: PASS with no forbidden symbols or unexported required contract.

- [ ] **Step 3: Perform source and diff review**

  Run `git diff --check`, `git diff --stat`, `rg -n "tokio|rayon|std::thread|std::time|Instant|SystemTime|unwrap\(|expect\(" core/crates/ai/src` and inspect every match. Confirm no user text is emitted in stats/errors and no Engine dependency was added to `ai/Cargo.toml`.

- [ ] **Step 4: Run final project gates under the resource guard**

  From `core/`, run serially with `/tmp/lingxi-cargo.lock` and the 4 GiB check:
  `cargo fmt --all --check`
  `cargo clippy --all-targets --all-features -- -D warnings`
  `cargo test --workspace`
  `cargo check -p engine --target aarch64-apple-ios`
  `cargo check -p ai --target aarch64-apple-ios`
  `cargo tree -p ai -e normal`

  Expected: all commands exit 0; `cargo tree -p ai -e normal` contains only the allowed normal dependency set.

- [ ] **Step 5: Commit final tests and documentation updates**

  ```bash
  git add core/crates/ai/tests docs/superpowers/specs/2026-10-06-ai-engine-integration-design.md core/CLAUDE.md
  git commit -m "test: verify AI engine integration invariants"
  ```

## Handoff and execution order

按 Task 1 → 7 顺序执行；Task 1–2 的纯领域类型先完成，Task 3–5 共享统一 Provider/Runtime 契约，Task 6 处理已有语音回归，Task 7 才运行 workspace 门禁。每个任务结束必须有独立提交和对应 focused tests；不得把失败测试删除或改弱来通过门禁。

实施仍需在新的实现 worktree 中进行；当前设计 worktree 只保存规格和本计划。执行者应从当前设计分支创建实现分支，并在每条 Cargo 命令前执行项目资源 guard。
