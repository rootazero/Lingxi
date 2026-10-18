# Lingxi L1/L2/L3 行为修订实施计划

> 状态：已批准设计稿的实施计划，执行方式 `subagent-driven` 已确认
>
> 唯一行为契约：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`
>
> 计划日期：2026-10-18

## 目标

把 Lingxi 的 AI 行为从“L2 重排 + 独立续写 + 显式 L3”改为：

- L1 首帧立即使用本地词库排序，完全不等待 AI，也不因 AI 失败改变候选。
- L2 保留 L1 的顺序，在候选首行末尾补充 1–2 个经本地拼音证明的 AI 词；默认 2 个，可设 1 或 2。AI 词使用当前拼音和 Lingxi 最近成功上屏文字判断意图，例如 `tishici` 生成“提示词”，前文“鸟儿”后输入 `feixiang` 优先生成“飞向”“飞翔”。
- 联想显示在候选区上方，只能由 Tab 接受，不再打开独立续写窗口。
- L3 在 `。！？.!?`（排除数字、版本号、网址和主机名内部的 ASCII 点号）或回车形成句界后，自动检查刚刚由 Lingxi 上屏的自产句；最多自动执行 1–2 个汉字对汉字替换。无法证明时保留原文。

本计划不把旧的 `2026-10-15-cloud-l2-correction-candidates.md` 或旧 Track B/C 计划当作行为契约；它们只能提供测试命名和文件组织参考。

## Global Constraints

- 先在独立 git worktree 实现，完成验证后再按仓库要求以 `--ff-only` 合回 `main`；计划阶段不改产品代码。settings UI worktree `Lingxi-settings-ui` / `feat/settings-ui-r1` 已不存在且相关变更已合入当前 `main`（已知合入 commit `85a7b32`、`2639cbc`）；执行前只需核对当前 HEAD，禁止另建并行 settings 实现。
- `core/` 中 Rust 不联网、不调用 macOS API、不读取系统时间；网络和平台能力留在 Swift Provider/Host 边界。Rust 只消费宿主注入的时间、上下文和结果。
- Track A/L1 不进入 Scheduler、不等待 Provider、不受 AI 结果阻塞；所有 L2/L3 结果必须带 generation、session、config/privacy revision 和文档/组合身份，失效即丢弃。
- L2 绝不能重排、删除或延迟 L1。L2 无结果、超时、解析失败、拼音证明失败、保护条件不满足时保持完整 L1，不画占位。
- L2 只发布到当前首行末尾；默认 2 个尾槽，可设 1/2。第一页/高亮保护沿 Qingjian 原则执行：仍在第一页且高亮未落入会被挤走的末尾本地槽时才发布；已翻页或关注受影响槽位时丢弃。单纯移动到安全本地候选不使请求自动失效，但发布时重新检查快照。
- Provider wire 必须是有界 JSON；词项必须带 `text` 和 `pinyin`，本地 trim、去换行、去空项、去重、截断和当前页同文丢弃；AI 词可以已存在于词库，但不得因重复身份破坏 L1 选择语义。
- L2 词继续使用现有 Lingxi 星号 AI 标识，复用 `CorrectionAccent.swift` 的 vector path；不引入 Qingjian 云朵标识，不让星号占数字序号或点击热区。
- 联想与普通候选身份隔离；Tab 只有在当前联想有效时接受第一条联想，数字、Space、Enter、点击普通候选和普通翻页不接受联想。
- L3 只允许同一 `ProducedSentence`（可由多个连续自产 span 组成）内 1–2 个不重叠的单汉字到单汉字替换；不得增删字符、改标点/空白/词序/语法/风格、合并拆分句子或追加文本。macOS 只使用 `l3_auto_consent`、`probeAtomicReplaceExactUTF16Range`、`attributedSubstring` 精确回读、IMK/宿主回执和自产范围 proof，不申请 Accessibility/AX；iOS 键盘扩展 v1 固定关闭 L3 自动纠错；不能证明则保持原文。
- Rust 文件遵守 `core/CLAUDE.md` 的文件/函数规模、禁止生产 `unwrap/expect`、错误 fail-closed 和覆盖率约束；Swift 注释按项目约定，命名使用英文。
- 每条 Cargo 命令（包括 fmt）都必须经 `/tmp/lingxi-cargo.lock` 和 `/tmp/lingxi-cargo-guard.sh` 串行执行，并在内存不足时停止，不自行绕过 guard。
- 不新增模型、网络 SDK 或重型依赖；优先复用现有 Provider、Scheduler、`CommitProof`、`EditTransaction`、`UTF16RangeProof`、`OwnCommitReceipt` 和 CandidatePanel 布局设施。

## 当前实现边界

Rust Core/AI 的主要入口：

- `core/crates/ai/src/candidate.rs`：`CandidateKind`、`CandidateItem`、`CandidateSnapshot::validate_reorder`、`TrackCandidate::validate`/`into_internal`、`Utf16Span`、`FullSpanAnchor`、`FullSnapshot`；CandidateChangedV2 的 Swift wire 适配位于 `apple/macos/Sources/AIHostBridge/CloudL2PreviewBoundary.swift`。
- `core/crates/ai/src/provider.rs`、`provider_result.rs`、`types.rs`：Provider 请求/结果、`TrackBCProviderResult::validate`/`validate_retained`/`validate_reserved`、`TrackBCIdentity`、`ContextRecord`、`RankProviderRequest`、`ContinuationProviderRequest`、`ApplyDecision`、`TrackBCError`。
- `core/crates/ai/src/scheduler.rs`：`SchedulerConfig`、`SchedulerEffect`、Track B/C 的防抖、触发和取消。
- `core/crates/ai/src/runtime/mod.rs`、`runtime/track_bc.rs`、`runtime/track_bc_deliver.rs`、`runtime/track_bc_v2.rs`：`AiRuntime::process_track_bc`、`accepts_track_bc_event`、`deliver_track_bc`、`deliver_rank`、`deliver_continuation`、`deliver_rewrite`、`process_track_b_v2`、`take_track_b_v2_effects`、`track_b_v2_prepared`、`configure_v2`、`candidates_v2` 及 `TrackBCState`。
- `core/crates/ai/src/transaction.rs`：`EditTransaction::begin_suggestion`、`apply`、`apply_checked`、`cancel`、`CommitProof::validate`、`validate_against_owned`、`CPreviewTarget`、`RewritePreviewResult`、`ApplyPermit`、`RewriteSend`、`ContinuationRecord`、`ContinuationApply`。
- `core/crates/ai/src/correction.rs`、`keyboard_correction.rs`、`context.rs`、`continuation.rs`：现有纠错、上下文、Continuation 结果和事务设施。
- `core/crates/ffi/src/ai_wire/*`、`core/crates/ffi/src/ai_host/*`：Rust/Swift 间 wire 与 host 适配；必须与 Core 类型共用事实源，不能在 Swift 复制第二套身份或校验规则。

Swift/macOS 的主要入口：

- `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift`：`normalize(_ stroke: KeyStroke, hasComposition:hasCandidates:nowMs:) -> SemanticEvent`；当前 Tab、数字、Enter 的分派要改成联想优先级契约。
- `apple/macos/Sources/InputController/InputController.swift`：`handle(_ event: NSEvent!, client sender: Any!) -> Bool`、`process(_ semantic:..., nowMs:..., client:...)`、`notifyTrackB(...)`、`acceptContinuation(_:)`、`trackBShow(_:)`、`trackBHide()`、候选选择和 `displayCandidates`；句号/回车、自产 commit 登记、Track B/C 事件和最终提交在这里协调。
- `apple/macos/Sources/InputController/InputController+CloudL2.swift`、`InputController+V2Publication.swift`：当前 Cloud L2 policy、设置和候选发布接线。
- `apple/macos/Sources/InputController/TrackBCoordinator.swift`：`compositionChanged`、`committed`、`navigated`、`reset`、`updateL2Config`、`deliver`、`installPreparedOrder`、`selectV2Candidate`、`acceptContinuation`、`dismissContinuation`、`schedule`/`fire`/`installAndPublish`。
- `apple/macos/Sources/InputController/TrackCCoordinator.swift`：`prepareRewritePreview`、`confirmAndSend`、`deliver`、`requestPermit`、`apply`；需要保留底层证明与事务设施，替换旧的用户预览/手动确认入口为句界后的自动安全门。
- `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`：`show`、`update`、`layoutItems`、`dispatchSelection`、`showsCorrectionAccent`；`CandidateRowChain.swift` 负责分页，`CorrectionAccent.swift` 负责星号，`ContinuationPanelController.swift` 是要移除独立窗口语义的旧入口。
- `apple/macos/Sources/HostSupport/UTF16RangeProof.swift`、`CandidateSelectionPayload.swift`、`InputController/OwnCommitReceipt.swift`、`SemanticEvent.swift`：L3 范围、自产提交和按键契约的现有设施。
- `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`、`apple/macos/Sources/HostSupport/L2SettingsStore.swift`、`apple/macos/Sources/InputController/PreferencesWindowController.swift`：统一配置、L2 槽位设置、L3 consent、macOS probe/readback capability 和 iOS L3 v1 disabled 状态及迁移。

## 实施任务

> **前置顺序：** 任务 0 的“旧文档覆盖/失效标记”子任务必须在任务 1–6 的产品代码实施前完成；任务 0 的 README、设置说明、隐私文案和最终全仓清理在代码验收后完成。未完成旧文档同步不得创建或合并产品实现 worktree。

### Task 0 — 先同步并封闭旧行为契约

- [ ] 在任何产品代码变更前，按批准 spec §16 同步旧文档中的覆盖/继承和失效标记：根 `CLAUDE.md`、`core/CLAUDE.md`、所有列出的旧 spec/decision/settings/diagnostics 文档；将 `docs/superpowers/specs/2026-10-17-rust-cloud-l2-design.md` 整体标记为失效且不得实施，并同时标记旧实施计划 `docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md` 及其他仍可执行的旧 plan 不得按 rank/reorder/Continuation 步骤执行。保留不冲突的 Rust/Swift 边界、Generation、Scheduler、Provider、隐私/BYOK、L1 性能和事务约束。
- [ ] 用 `rg` 验证旧文档不再把“AI 重排”“独立续写窗口”“L3 仅手动触发”陈述为当前行为；代码入口的可达性检查留给后续实现任务。该任务只改文档和失效标记，不提前改产品代码，完成后才进入任务 1 的 wire/type 冻结。

### Task 1 — 固定跨 Rust/FFI/Swift 的新行为契约

- [ ] 以批准 spec 为准，先在 `core/crates/ai/src/types.rs`、`candidate.rs`、`provider_result.rs` 和 `transaction.rs` 列出当前旧 `Rank`、`Continuation`、`Rewrite` 类型实际承载的字段，区分必须保留的 wire ABI 与可以废止的旧产品语义。
- [ ] 在 `core/crates/format/src/ai_contract.rs` 定义跨 crate 的 `L2RegistrationStamp` 与 `ValidatedL2Candidate` canonical records；`ai` 只负责从内部 `L2RequestStamp`/validated result 转换，`engine` 只依赖 `format`/pinyin/reading proof，`ffi` 负责 register→overlay install→publish。为 shared records 添加版本化 round-trip、未知字段和非法 proof 测试。
- [ ] 将联想结果与 L2Candidate 分离，定义上方联想的容量、Tab 接受和 source identity；删除“独立 continuation window 可接受”的 wire 语义，或在过渡期明确其不可达状态。
- [ ] 将 L3 provider 结果固定为 `correction_kind = typo_only` 的有限 edits；wire 只允许同一自产范围内 1–2 个单汉字替换，拒绝全文 patch、绝对宿主范围和任意模型解释。
- [ ] 同步 `core/crates/ffi/src/ai_wire/*` 与 `ai_host/*` 的序列化/反序列化，确保 Swift 只消费 Rust 已验证的值；为旧字段添加明确的废弃/拒绝路径，避免旧重排结果误装成新尾槽结果。
- [ ] 在 `core/crates/ffi/tests/{ai_host,cloud_l2_wire}.rs`、`core/crates/ai/tests/provider.rs`、`cloud_l2_scheduler.rs` 和 Swift `AIProviderTests` 中先锁定 JSON schema、边界长度、未知字段/缺字段、重复、换行和非法 edit 的拒绝行为。

#### 跨层协议冻结表

任务 1 必须先形成一份 Rust canonical type → versioned FFI record → Swift adapter 的字段表，并把它作为后续实现的接口前置条件：

| 结构 | 必须字段与边界 | 所有权/拒绝规则 |
|---|---|---|
| `L2RequestStamp` | `schema_version=1`; `request_id` (local only)；session/activation/generation；config/privacy/composition revision；`raw_key_digest`、`normalized_key_digest`；`remaining_key_span`；`selected_prefix_digest`；`l1_revision`、`l1_candidate_digest`；`engine_instance`、`dictionary_epoch`、`scheme`；`association_mode` (`disabled_without_context | enabled`)；`context_revision` | Rust 生成并验证；网络 wire 移除本地 request/session/handle/generation/身份主键；任一 revision、digest、anchor、scheme、dictionary epoch、association mode 或 generation 不匹配即拒绝结果；Swift gatekeeper 保留本地真值 |
| `L2ProviderRequest` | `schema_version=1`；`scheme`；canonical lowercase ASCII space-separated `normalized_pinyin`；selected prefix；remaining key digest；`association_mode`；optional `BoundedLingxiContext`（复用 `ContextRecord::validate()` 和 `MAX_CONTEXT_SEGMENTS=64`、`MAX_CONTEXT_SEGMENT_BYTES=4096`、`MAX_CONTEXT_BYTES=4096`）；最多 5 个 bounded L1 preview | no-context uses `disabled_without_context` and omits association task/context；`words[].pinyin` must use same canonical format；Rust remaps provider output into `ParseProof` before display；不得发送全文/剪贴板/完整候选页 |
| `L2RegistrationStamp` / `ValidatedL2Candidate` | Shared canonical records in `core/crates/format/src/ai_contract.rs`: composition/generation；engine instance；dictionary epoch；scheme；raw/normalized key digests；remaining span；context revision；validated text/syllables/key span/proof digest/proof kind/source | `ai` adapts its runtime stamp/candidate；`engine` depends on `format`, never `ai`；`ffi` is the sole register→overlay→publish orchestrator；unknown/invalid proof rejected |
| `L2CandidateToken` | Engine-owned registry entry with opaque `token_id: u64`; registry retains engine instance、composition revision、generation、full key span、text、canonical syllables、proof digest、scheme、dictionary epoch、proof kind、source | Engine alone mints/consumes; FFI rejects unknown/expired ids and Engine revalidates all registry fields; `discard_l2_candidates` rolls back failed overlay publication; no second token schema and no reuse of `CorrectionToken` |
| `CandidateIdentity` / `AssociationIdentity` | Candidate has frame/id/source L1 or L2Candidate/text/key span/L1 base id/opaque L2 token id/proof digest；Association has frame/id/source/text/anchor digest | UI never fabricates identity from number/index; source and proof survive selection |
| `L2Result` | `schema_version=1`；`L2RequestStamp`；`replacement_candidates[L2Candidate]`；每项 `text`≤16 scalar/64 UTF-8、`normalized_syllables`、完整 `key_span`、`evidence{raw_key_digest,normalized_key_digest,proof_kind}`；最多 2 项；`associations` 最多 3 项；内部 owned ≤8 KiB、HTTP/BYOK response ≤64 KiB | Rust 将模型 pinyin 重新证明为 canonical syllables、做 trim/去重/截断/分页保护；Swift 只能展示已验证结果 |
| `Association` | `text`≤32 scalar/128 UTF-8；`kind=association`；`anchor{composition_revision,remaining_key_digest,context_revision}`；独立 source 和一次性 Tab accept token | 不属于 Candidate page；最多展示 3 条；数字、Space、Enter、点击和普通导航不得消费；accept 后整体失效 |
| `L3ProviderResponse` / `L3CorrectionResult` | provider wire 只含 `schema_version=1`、`correction_kind=typo_only`、`expected_utf8_digest`、`replacement_text`、`edits[1..2]`；本地包装后 `L3CorrectionResult` 再绑定 source sentence、session/activation/correction generation/config/privacy revision、expected text/anchors | 网络不得携带内部 request/session/activation/generation/handle 或宿主绝对范围；本地 validator 绑定 request stamp 后才进入 `L3CorrectionResult`；exact sentence ≤1024 scalar/4096 UTF-8；未知/缺失/越界字段和旧 rank/continuation/rewrite 形状拒绝 |
| `LocalEdit` / `ProducedSpanProof` | 每个 edit 的 `relative_utf16_start/end`（相对整句 source sentence）、`expected_text`（恰 1 个汉字）、`replacement_text`（恰 1 个汉字）；proof 包含 `sentence_id`、连续 component span ids、完整 expected text、唯一 UTF-16 range、UTF-8 digest、session/activation/correction generation、cursor/document anchor | Rust 和 Swift 共享验证结果；Swift 不能直接把 provider 全文传给 generic `apply_checked(result: &str, ...)`；validator 必须确定性地验证 `apply(edits, expected_text) == replacement_text`、edits 非空且最多 2 个，并逐 Unicode scalar 确认 edits 之外不变；验证后只允许单次 atomic replace，文档 range 只能来自 sentence ledger proof |

| `PreparedCommit` / `CommitPreviewError` / `CommitOutcome` | `PreparedCommit` captures composition revision, selected text, normalized reading, preflight digest, source `L1 | L2Candidate | Association` and optional opaque L2 token id；`CommitPreviewError` is the closed preview failure set；`CommitOutcome` carries commit receipt, new generation and learner/source event | `preview_l1_candidate()`/`preview_default_commit()`/`preview_l2_candidate(token_id: u64)`/`preview_association_commit()` are read-only；Engine registry resolves the opaque id；`confirm_commit()` is the unique one-shot state-advancing confirmation pair for all sources and consumes exactly one successful atomic receipt |
| `AssociationAcceptProof` | composition revision；generation；L1 prepared digest；`AssociationIdentity`；association text；anchor digest | Created by Rust `preview_association_commit`；Swift cannot fabricate it；host atomic two-segment commit and Rust confirm both reject stale/modified proof |
| `AtomicCommitReceipt` | committed UTF-16 range；L1 segment range；Association segment range；document/cursor anchor；commit sequence；host success flag | `atomicCommitCandidate` or the two-segment Association host API returns success only after one atomic write；failure proves no partial write and does not let Engine confirm |
| `L3ValidationContext` / `ValidatedL3Correction` | Context fixes session/activation/correction generation/config/privacy revision, current document/cursor anchors, target range and atomic capability; validated result retains source sentence, full expected/replacement text, digest, edits, canonical proof and frozen pre-write cursor/document anchors | Only Rust validator creates `ValidatedL3Correction`; Swift cannot bypass it or provide an absolute range |
| `HostReadbackWindow` / `HostRangeProof` | window：session/activation、DocumentAnchor、CursorAnchor、宿主选择的 window UTF-16 range/text/digest、capability revision；range proof：source sentence、ledger 提供的 UTF-16 range、完整 expected text/digest、pre-write anchors、capability revision | window 只用于句界选择，range proof 只在 ledger 选出 sentence 后由宿主精确回读；Rust 只验证，不调用平台 API；二者不得由 Swift 填充 ledger 状态或成为第二份 ledger；L3 正文 ≤1024 scalar/4096 UTF-8 |
| `AtomicReplaceRequest` / `L3TransactionReceipt` / `L3UndoContext` / `UndoReceipt` | request 含 source sentence、session/activation、proof UTF-16 range、完整 expected/replacement text/digest、correction generation、pre-write anchors；receipt 含 transaction/source/session/activation/generation、old/new text/digest、pre/post anchors/range、host success；transaction/undo 保存 component spans、state 和完整文本 | 所有记录使用 versioned FFI；Rust ledger 唯一拥有状态/undo；request/receipt 未知字段、缺字段、长度越界或 anchor/digest 不匹配 fail-closed；状态 `pending → applied → undone`，外部失效转 `invalid`；Swift 只能 adapter |

`ParseProof` 也必须作为 L2 的只读输入证据冻结：`scheme`、`raw_digest`、`normalized_digest`、`syllable_path`、`candidate_readings`、`remaining_key_span`、`engine_instance`、`dictionary_epoch`；Provider 回显的 pinyin 不能替代它。候选身份使用 `CandidateIdentity { frame_id, id, source: L1 | L2Candidate, text, key_span, l1_base_id, l2_token_id: Option<u64>, proof_digest }`，联想使用 `AssociationIdentity { frame_id, id, source: Association, text, anchor_digest }`；UI 不得用数字位置或数组下标伪造身份。`proof_kind` 只能是 `exact` 或 `deterministic_normalized`，网络字段和 Rust canonical record 的差异必须由 adapter 明确映射。

计划执行顺序必须是：先完成 canonical 类型、版本化 FFI encode/decode、Swift adapter 和 round-trip/非法 payload 测试，再让 Track B/C、CandidatePanel 或 Host 消费新字段。任何字段所有权、未知字段策略或上限未在表中冻结前，不进入下一阶段。

### Task 2 — 保持并验证 L1 基线

- [ ] 在 `core/crates/engine/src/correction.rs`/`engine.rs` 由 Engine canonical 定义并铸造/消费 `L2CandidateToken { token_id: u64, engine_instance, composition_revision, generation, key_span, text, normalized_syllables, proof_digest, scheme, dictionary_epoch, proof_kind, source: SegmentSource::L2Candidate }`；AI crate 只接收 `l2_token_id: u64` 和已验证 evidence，不新增 `ai → engine` 依赖。扩展 `core/crates/ffi/src/host/selection.rs` 的 `TrustedTargetKind::L2Candidate { token_id }` 和 versioned FFI record；不得复用要求 `WordId` 或非空 edit 的 `CorrectionToken`。词库外但通过当前拼音证明的文本也能走宿主 commit。
- [ ] 在 `core/crates/engine/src/engine.rs` 提供唯一铸造入口 `register_l2_candidates(candidates: &[format::ValidatedL2Candidate], stamp: &format::L2RegistrationStamp) -> Result<Vec<u64>, L2TokenError>`，并提供 `discard_l2_candidates(stamp: &format::L2RegistrationStamp) -> Result<(), L2TokenError>` 作为 overlay install/publish 失败的回滚；Engine registry 保留完整 token，FFI/Swift 只搬运 opaque ids；最多 2 条、同 stamp/text/proof digest 幂等、generation/composition revision/dictionary epoch 变化立即失效，overlay publish 前 token 不可消费。
- [ ] 在 `core/crates/engine/src/learner.rs` 增加 `SegmentSource::L2Candidate` 和受控的规范读音学习记录；L2 选择写入 source/key/context/reading，联想只登记自产上下文而不调用普通 Learner。为 static 词库词和词库外 AI 词分别增加 Engine/FFI 测试，证明不会伪造 `WordId`、不会把 L2 误记成 L1。
- [ ] 将 `apple/macos/Sources/InputController/InputController.swift` 的数字键、鼠标候选点击、Space/Enter 默认选择路径接到 `preview_l1_candidate(candidate: CandidateIdentity)` → `atomicCommitCandidate(prepared: PreparedCommit, client: Any) -> AtomicCommitReceipt` → `Engine::confirm_commit`；宿主回执失败时 Engine 不推进 composition revision、不写 `last_commit`、不调用 Learner、不登记 ProducedSpan。preview 可重复调用且幂等；同一 `PreparedCommit` 只能消费一次，重复 confirm、缺失/伪造 receipt 和 stale candidate 全部拒绝，并保持当前 L1 UI 可用。
- [ ] 在 `core/crates/engine/src/engine.rs`、`composition.rs`、`commit.rs`、`candidates/*` 检查现有查询、分页和学习链路，确保没有把 AI 请求放进同步查询或首帧提交。
- [ ] 在 `core/crates/ai/src/runtime/track_bc.rs`、`scheduler.rs` 和 `runtime/track_bc_v2.rs` 中把 L1 snapshot 作为不可变基线；L2 只消费 snapshot 并发布增量 overlay，不能改写本地排序、页容量或候选身份。
- [ ] 在 Rust `core/crates/ai/src/scheduler.rs` 和 `runtime/*` 中建立唯一 Scheduler 状态表：每个 composition 只有一个 `L2Request` owner，其一次请求可返回 `replacement_candidates` 和 `associations` 两个独立展示区域；`L3AutoCorrectionRequest` 唯一归 Track C。记录 request/effect kind、debounce、provider deadline、从 enqueue 到 request-family total deadline、cancel 条件、`now_ms` 推进方式、generation 检查和 deliver 入口。采用批准 spec 的预算：L2 Local `100ms debounce + 650ms provider deadline = 750ms total`、Cloud `300ms + 7700ms = 8000ms`；L3 Local `100ms + 1500ms = 1600ms total`、Cloud `300ms + 8000ms = 8300ms total`，只允许一次 provider dispatch，不重试、不二次派发。各请求族的 total deadline 从自己的 enqueue 时刻单独计算；两者不跨族相加。deadline 从 enqueue 登记为绝对 `deadline_ms`，debounce 在 provider deadline 前；超过自身总等待上限不发布。
- [ ] 冻结状态映射：`AiRuntime.scheduler` 是唯一 owner；一个 L2 response 可分别安装 candidate overlay 和 association overlay，但二者共享 request stamp、context revision、网络调用、取消和 stale 判定；沿用当前 `SchedulerEffect::WakeAt { generation, deadline_ms }` 和 `AiRuntime::timer_fired(generation, now_ms)` 的宿主 timer 形状，不在计划中凭空引入第二种 `WakeAt`/`TimerFired` ABI。旧 slot 按实际现状映射：candidate/correction/track_b/track_c 中只有经迁移表允许的一个 owner 可调度；`deliver_rank`/`deliver_continuation`/旧 rewrite consumer 必须删除或变成显式拒绝适配器，不能保留第二条发布路径。
- [ ] 明确旧 `schedule_candidate`、`schedule_correction`、candidate/correction/Track B/Track C slots 和新请求的替换/封闭关系；全仓只能有一个 dispatch/cancel/wake/deliver 路径。增加“第二调度入口”“取消后迟到结果产生副作用”“超过总等待上限仍发布”的拒绝测试。
- [ ] 在 `apple/macos/Sources/InputController/InputController.swift` 和 `apple/macos/Sources/InputController/TrackBCoordinator.swift` 的首帧路径建立先发布 L1、再异步 `schedule` L2 的顺序；超时、取消、网络/解析错误只清理 overlay，不得清空候选或阻塞按键。
- [ ] 为 `core/crates/ai/tests/candidate.rs`、`candidate_runtime.rs`、`scheduler.rs`、`track_bc_scheduler.rs` 和 macOS `TrackBTests`/`CloudAISafetyTests` 增加或改写首帧、AI 失败、取消和 generation 失效测试。
- [ ] 新增 `core/crates/engine/tests/l1_track_a_p99.rs` 夹具，固定至少 30 个独立满容量起点、3 轮、provider/scheduler 未启动，输出每轮端到端 p99；通过命令为 `cargo test -p engine --test l1_track_a_p99 -- --nocapture`，记录输出到验证报告，三轮均 ≤5ms。

### Task 3 — 实现 L2 准确词生成、校验和尾槽发布

- [ ] 在 `core/crates/ai/src/provider.rs`、`provider_result.rs` 和现有 provider decoder 中实现有界 `words[{text,pinyin}]` 解析：先 trim、去控制字符/换行、缺拼音丢弃、按文本去重并按响应顺序截断到 Provider 上限 2，再做本地拼音/词边界校验，最后按配置尾槽 1/2 发布；这样槽位为 1 时第 1 条非法、第 2 条合法仍可显示第 2 条。prompt 明确要求真实短词、不要解释、不要照抄当前第一页、可以返回词库已有但当前页没有的词。
- [ ] 在 Rust Core 增加当前拼音到候选文本的确定性证明：词的全拼音节数与当前 raw key/规范化 pinyin 对齐，允许项目现有明确的拼音方案/缩写规则；同时调用本地 `ReadingProof`/字符或词段读音表核对候选文本与 syllables 的对应关系。词库外文本不要求 `WordId`，但若本地读音表无法证明其汉字/词段读音则拒绝；不能以模型 confidence 或模型自报 pinyin 代替证明。证明失败的词不进入 Swift；额外拒绝空白/标点/多词整句、Markdown、解释后缀和动作指令，文本必须是短词汇并通过单段/词边界判定。
- [ ] 请求上下文必须绑定当前 composition 与 `ContextRecord`/`context_revision`，只发送有界、脱敏的 Lingxi 最近成功上屏文字；冻结 `association_mode = disabled_without_context | enabled`：没有可证明的前文时，单一 L2 请求仍可生成当前拼音的 replacement candidates，但不携带 Association 任务/字段，任何返回 associations 都由 Rust 丢弃；有 `ContextRecord` 时才设为 enabled。确保“鸟儿”+`feixiang` 的上下文可到达 provider，并保持同一 generation 下的缓存失效。
- [ ] 在 `TrackBCProviderResult::validate`、`validate_retained`、`validate_reserved` 和 `CandidateSnapshot` 相关路径实现首行末尾 overlay：默认 2、配置 1/2；不预留占位；L1 前序保持不动；L2 只在第一页；被挤出的 L1 在后续页保留且不重复 L2。
- [ ] 加入 Qingjian 式迟到保护：发布前检查 page index、highlight identity、candidate digest 和 slot capacity；已翻页或高亮落在将被挤走槽位时整批丢弃；安全本地高亮移动不自动取消，但重新发布时再次检查。
- [ ] 处理 L2 与 L1 文本相同的情况：按批准 spec 保留来源身份规则；当前页同文按 Provider 清洁规则丢弃，后续页/词库已有但当前页没有的同文可作为 L2，选择和学习事件必须保留 source。
- [ ] L2 选择必须登记并消费 Engine 侧可信 `L2CandidateToken`，再沿现有 Engine Select/Commit 管线提交实际 L2 文本；Rust 负责写入本地核验的规范读音、`source = L2Candidate` 和选择事件，Swift 不得直接 `insertText` Provider 文本。联想接受登记 Association source 和 ProducedSentence component spans，但不得调用普通 `Learner::on_commit`、增加词选择计数或改变 L1/L2 排序。
- [ ] 在 `core/crates/ai/src/runtime/track_bc_deliver.rs`、`core/crates/ai/src/runtime/track_bc_v2.rs`、`TrackBCState` 和 `apple/macos/Sources/InputController/TrackBCoordinator.swift` 的 `deliver`/`installAndPublish` 中，删除旧“rank reorder”消费路径，改为 L1 snapshot + L2 overlay + association payload；所有旧 continuation/rank 结果必须被 generation/identity 拒绝。
- [ ] 在 `core/crates/ai/tests/{candidate,candidate_runtime,cloud_l2_scheduler,provider,scheduler,track_bc_contract,track_bc_scheduler}.rs` 增加：`tishici`→“提示词”、`鸟儿`+`feixiang`→“飞向/飞翔”、首行尾槽、默认 2/设置 1、无占位、重复、拼音不匹配、分页保护、高亮保护、迟到 generation 和 L1 失败回退场景。

### Task 4 — 改造候选 UI、星号和 Tab 联想

- [ ] 在 `CandidatePanelController.swift`、`CandidateRowChain.swift`、相关 `CandidateLayout`/`ExpandedLayout` 中把 L2 overlay 和 association 分成两个渲染区域：L2 仍是普通候选首行末尾，联想在候选区上方；不创建独立 continuation panel。
- [ ] 复用 `CorrectionAccent.swift` 的 `CorrectionAccent.starPath`、`geometry`、`draw` 和颜色规则显示 L2 星号；验证星号不占数字序号、不改变 hit rect、不被文本裁剪；不要引入 Qingjian 的云朵图标。
- [ ] 修改 `KeyEventNormalizer.normalize` 与 `InputController.process/handle` 的 Tab 分支，增加显式 `AssociationAccept` 事件和宿主接口 `atomicCommitCompositionAndAssociation(composition: String, association: String, proof: AssociationAcceptProof, client: Any) -> AtomicCommitReceipt`。接口必须以一个宿主 `insertText`/等价原子提交写入拼接后的两段文本，并返回完整 `AtomicCommitReceipt { committedUTF16Range, l1SegmentRange, associationSegmentRange, documentAnchor, cursorAnchor, commitSequence, hostSucceeded }`；不能实现为两次独立写入。只在当前 composition 非空且 `preview_default_commit(composition: CompositionSnapshot)` 成功时接受 Association；先取得只读 L1 `PreparedCommit`，再以一次宿主原子提交写入两段文本；任一段失败时不消费 Tab、不写入部分文本。无当前有效联想时严格按批准的三路 fallback：若宿主/设置把 Tab 绑定候选翻页，生成 `.moveSelection(delta: 1, nowMs:)` 或等价翻页事件；否则把 Tab 传给宿主，不能吞键。
- [ ] Tab 接受必须先调用 `preview_association_commit(l1: PreparedCommit, association: AssociationIdentity) -> Result<(PreparedCommit, AssociationAcceptProof), CommitPreviewError>`；该 preview 只读，生成 proof 后才调用 `atomicCommitCompositionAndAssociation(...)`，成功 receipt 再交给唯一 `confirm_commit`。`AssociationAcceptProof` 不能由 Swift 从 UI 文本拼装，且 `CommitOutcome.learner_event` 必须为 `None`。
- [ ] 接受成功后按 receipt 分别登记 L1/Association 的 ProducedSpan，但共享一次宿主原子写入和同一 commit sequence；统一失效 composition、普通候选、L2 overlay 和 association，并递增 generation。将宿主允许 Tab、原子提交失败、两段提交回执和失败后的 generation 行为写入 `KeyEventNormalizerTests`、`NavigationTests`、`TrackBTests`。
- [ ] 将 `acceptContinuation`、`trackBShow`、`trackBHide` 和 `ContinuationPanelController` 的调用点改为 association state，禁止独立窗口、独立弹层或旧的 Space/数字接受路径；保留必要的状态清理以防旧结果泄漏。
- [ ] 在 Swift `KeyEventNormalizerTests`、`NavigationTests`、`PanelGeometryTests`、`TrackBTests` 和 Rust association/track B 测试中覆盖：L1 数字选择、L2 尾槽数字选择、Tab 联想、无联想 Tab、联想与普通候选互斥、星号 geometry/hit rect、翻页/高亮保护。

### Task 5 — 配置、隐私和 Provider 接线

- [ ] 在 `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`、`apple/macos/Sources/HostSupport/L2SettingsStore.swift`、`apple/macos/Sources/InputController/PreferencesWindowController.swift` 增加完整配置映射：`behavior_revision`、`ai_master_enabled`（缺失 false）、`l2_enabled`（缺失 false）、`l2_replacement_slots`（缺失/非法 2）、`l2_association_enabled`（`l2_enabled` 为 true 时默认 true）、`l3_auto_sentence_correction`（缺失 true，但仍需其他门）、`l3_auto_consent`（默认 absent/denied）、独立 `l2_provider`/`l3_provider`（缺失时 l3 跟随已确定的 l2 provider 类型；无法判断取 Local）和 `ai_response_speed`（默认 `fast`）。旧 `l2_reorder` 强制关闭；旧 continuation 只迁移为历史偏好；任何旧 L2/Track C/Keychain 状态不得迁移为 L3 或 BYOK L3 consent。旧 `L2ProviderMode.cloud` 已知是用户自填 endpoint/model/API Key，确定性映射为 `byok` 并保留显示配置，但旧 `cloud-l2-direct-v1` scope/consent 不迁移；只有可证明官方短 token 的配置才可映射 `official_cloud`。
- [ ] 明确 Swift 属性名与 JSON 持久化键的映射：现有 `aiEnabled`→`ai_master_enabled`、`aiResponseSpeed`→`ai_response_speed`、`continuationEnabled`→`l2_association_enabled`、`l2ProviderMode`→`l2_provider`、`correctionTailSlots`→`l2_replacement_slots`；新 wire/文档统一使用 snake_case，旧 camelCase 只作为一次性读取兼容键，保存时写入批准 spec 的新键，不破坏已交付 settings UI 的显示和默认值。
- [ ] 固定 scope/origin 常量和 provider 状态：BYOK L2 canonical scope 为 `byok-l2-v1:composition.keys,composition.candidates,context`；旧实现 `cloud-l2-direct-v1:composition.keys,composition.candidates,context` 只作为旧 scope，迁移后必须显示重新授权；自动 L3 使用独立 `cloud-l3-auto-v1:produced-sentence`/`byok-l3-auto-v1:produced-sentence`，仅在 macOS probe/readback 能力通过时启用，iOS v1 不创建 L3 请求。撤回/改变 provider/origin/字段/macOS probe/readback capability 时物理取消在途请求并使旧结果失效。旧 L2、Track C 或其他 origin 的授权不能自动迁移成这些 scope。
- [ ] 在 `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`、`apple/macos/Sources/HostSupport/L2SettingsStore.swift`、`apple/macos/Sources/InputController/PreferencesWindowController.swift` 增加迁移表和 save-before-publish 状态机：旧全局 AI 开关→`ai_master_enabled`（缺失 false）；旧 rank/reorder/SentenceScorer→强制 `l2_reorder=false` 且不再消费；旧 continuation→`l2_association_enabled` 历史偏好但不恢复窗口/Space 接受；新 `l2_enabled` 缺失时安全回退为 false，因为现有配置没有独立 L2 开关且适配器默认值不能证明用户意愿；显式 false 必须保持 false。不得依赖代码库不存在的 rank/reorder 键。旧 `L2ProviderMode.cloud` 映射为 `byok` 并标记重新授权；`l2_replacement_slots` 缺失或非法回退为 2；缺失/损坏配置按上列默认值修复，provider 无法判断时强制 Local；迁移不修改学习文件、词库或自产账本。配置保存/Keychain 保存任一步失败时保持旧运行快照、gate 关闭和 L1，只有全部成功后才递增 config/capability revision、取消旧请求并发布新快照。
- [ ] 明确 `ai_response_speed`：`fast` 默认使用批准 spec 的默认 debounce/deadline 和最小 provider 输出预算；`balanced`/`deep` 只允许提升 provider 内部输出预算，不改变 L2/L3 字符、槽位、响应、隐私和证据上限；未知 OpenAI-compatible provider 不发送未经确认的供应商专用思考参数。
- [ ] 新增/迁移 `l3_auto_consent`、macOS 自动替换能力状态（probe/readback）和独立撤回入口；iOS 显示 L3 v1 不可用。平台能力只作为本地替换门，不等价于云端同意；不申请 Accessibility/AX。没有 macOS probe/readback/IMK 回执或精确替换能力时，L3 只跳过自动纠错，不影响普通输入；iOS v1 始终跳过。
- [ ] iOS 键盘扩展的 L2 云端/BYOK 发送必须另过该平台已有的网络/Full Access capability gate；capability 不可用、用户未授权或 provider 不可达时只走本地 L1/L2，不能把 Full Access 当作文档范围/原子替换能力，也不能为 L3 v1 发送请求。macOS 的 L2/L3 和 iOS 的 L1/本地 L2 共用 Rust wire，但平台适配器分别报告能力。
- [ ] 更新 `AIHostBridge`、`CloudAI`、`AIProvider` 和 `InputController+CloudL2.swift` 的请求路由：L1 结果同步，L2/L3 异步；请求字段最小化，L2 携带有界前文和 `context_revision`，L3 在独立授权和隐私门通过后发送待纠正自产句的**精确文本**、其 digest、ProducedSpan proof 所需范围/anchor 和 correction kind，不对该已授权 span 做掩码或替换，不发送全文/剪贴板/其他 span；授权 UI 必须明示整句原文会发送、实际 provider/origin 和数据保留风险；L3 回答必须回显/绑定同一 exact text。
- [ ] 在 `AIProviderTests`、`CloudAITests`、`CloudAISafetyTests`、`HostSupportTests` 中覆盖默认/非法配置迁移、旧 `.cloud`→BYOK 映射、旧 scope 重新授权提示、未知 provider/损坏配置回退 Local、授权撤回、safe input、origin、privacy revision、BYOK、macOS probe/readback capability 缺失、iOS L3 v1 disabled 和在途结果失效。

### Task 6 — 实现 L3 句界自动纠错与原子替换

- [ ] 在 `InputController.handle/process` 和 `SemanticEvent` 句界路径中冻结纯函数句界分类器与显式 `SentenceBoundary` 事件。事件签名至少为 `SentenceBoundary { boundary_id, kind, commit_id, session_id, activation_id, generation, document_anchor, cursor_anchor, raw_ascii_context }`，唯一由宿主在成功 commit receipt 后生成；中文标点由宿主直接插入时也必须经过该事件，不依赖 `.char` 的 ASCII printable 限制。ASCII `.` 分类器采用确定性 token 扫描：若点号两侧组成数字/小数、`v1.2.3` 版本串、含 `://` 或符合 `[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+` 的网址/主机 token，则为内部点号；否则独立 `.` 才是句界。加入排除样例 `3.14`、`v1.2.3`、`example.com`、`host.local` 和触发样例 `。`、`！`、`?`、独立 `.`、Enter。
- [ ] 在 Rust canonical ledger（`core/crates/ai/src/transaction.rs`/`correction.rs`，必要时拆出 `produced_span_ledger.rs`）实现 `ProducedSpanLedger`；`record_success(receipt) -> SpanId` 登记单段回执，`find_contiguous_sentence(session, activation, cursor, window: &HostReadbackWindow) -> Option<ProducedSentence>` 只把按 commit sequence、previous span、相邻范围和同一文档连续性证明接续的 spans 组合成一个 sentence，不要求各 span 的 cursor anchor/document revision 相等。公开 `prove_exact(sentence_id, expected_utf8_digest, range_proof: &HostRangeProof) -> Result<ProducedSpanProof, LedgerError>` 和 `mark_replaced(sentence_id, correction_generation, expected_digest, replacement_text, expected_pre_write_cursor_anchor, expected_pre_write_document_anchor, receipt: &AtomicReplaceReceipt) -> Result<L3TransactionReceipt, LedgerError>`；后者是唯一的成功登记接口，且必须核对 receipt 的 host success、source sentence、session/activation、correction generation、old/new digest、pre-write anchor echo 和 new range/anchor 形态。每个 span 必须登记 text、唯一 UTF-16 range、UTF-8 digest、session/activation、commit sequence、source、previous span 和 document anchor；L1/L2/Association/RawLingxiCommit 都只能在宿主成功回执后登记。`ProducedSentence.state` 必须实现 `pending → applied → undone` 和外部失效转 `invalid`；只有 pending 接受 L3 结果。`correction_generation` 必须按 `SentenceId` 分配并保存，不能使用跨句全局计数器；句界只为新 sentence 生成新值，后续句界不使其他 sentence 的在途 L3 结果失效。当前 activation 使用最多 32 个 span 的 ring buffer，超出容量或跨 session/activation 的最老项失效；外部编辑、光标落入或跨越目标 sentence range、应用切换、撤销或回执缺失统一进入 `invalid`；光标移动到目标句范围之外且没有外部编辑时不失效。
- [ ] 在 `apple/macos/Sources/InputController/TrackCCoordinator.swift`、`core/crates/ai/src/transaction.rs` 和 `core/crates/ai/src/correction.rs` 中新增并冻结唯一 Rust validator：`validate_l3_result(result: L3CorrectionResult, proof: &ProducedSpanProof, current: &L3ValidationContext) -> Result<ValidatedL3Correction, L3ValidationError>`。validator 唯一拥有 expected text/UTF-8 digest、UTF-16 range、document/cursor anchor、按 `source_sentence_id` 查出的 correction generation、同一 ProducedSentence、1–2 个单汉字 edits 的判定；结果发布前必须要求 ledger 状态仍为 `pending`，不能直接把 generic `EditTransaction::apply_checked(result: &str, ...)` 当作 provider 全文写回入口。
- [ ] Swift Host 定义 `AtomicReplaceRequest { utf16Range, expectedText, expectedUTF8Digest, replacementText, sourceSentenceID, sessionID, activationID, correctionGeneration, preWriteCursorAnchor, preWriteDocumentAnchor }`，并提供 `probeAtomicReplaceExactUTF16Range(...) -> AtomicReplaceCapability` 与 `atomicReplaceExactUTF16Range(_ request: AtomicReplaceRequest, client: Any) -> AtomicReplaceReceipt`。`probeAtomicReplaceExactUTF16Range` 必须通过 `attributedSubstring` 精确回读并核对 expected text/digest、范围和 anchor；request 的 pre-write anchors 来自 Rust `ValidatedL3Correction` 的 current context，receipt 必须回显 session/activation/correctionGeneration 和 pre-write anchors，并另存 `newUTF16Range/newCursorAnchor/newDocumentAnchor`。`expectedText`/`replacementText` 都是整个 source sentence 的完整文本，`edits` 只作为同一长度、逐字替换的审计证明；validator 必须验证 `apply(edits, expectedText) == replacementText`，edits 非空且最多 2 个，并逐 Unicode scalar 确认 edits 之外不变；一次 atomic replace 整段写入 `replacementText`，不能按 edits 分多次写入。调用前必须有成功 preflight；调用本身只能是一次原子替换并返回新文档/cursor 回执；没有该能力时停用 L3。复用 `CommitProof::validate_against_owned`、`ApplyPermit` 等底层证明时，只能把它们作为子校验，不能跳过新 `LocalEdit`/ProducedSpanProof validator。
- [ ] `L3AutoCorrection` transaction 必须记录 `transaction_id`、session/activation、source sentence id/component span ids、correction generation、expected/replacement 完整文本与 digest、UTF-16 range、pre/post cursor/document anchor 和 `AtomicReplaceReceipt`；成功后调用 `ProducedSpanLedger.mark_replaced(sentence_id, correction_generation, expected_digest, replacement_text, expected_pre_write_cursor_anchor, expected_pre_write_document_anchor, receipt)` 并生成完整 `L3TransactionReceipt`，使该 sentence 及其 spans 不可再次触发。L3 替换不递增该 sentence 的 `correction_generation`，只生成 transaction id 并将 ledger 状态置为 `applied`。撤销只能通过 `L3AutoCorrection.undo(transaction_id, current: &L3UndoContext) -> Result<UndoReceipt, L3UndoError>` 恢复该事务原始自产句文本：current context 必须绑定同一 `source_sentence_id`，且 `current.latest_transaction_id == transaction_id`、`current.current_correction_generation == receipt.correction_generation`、receipt/anchor/digest 匹配且事务之后没有新输入覆盖 sentence range 时，才调用同一 atomic replace 逆向写回；否则拒绝撤销并保持当前文档。撤销后的 sentence/spans 保持 `undone`，不重新触发自动纠错。
- [ ] L3 undo 只由宿主原生 undo manager 的独立 undo group callback 触发，不拦截全局 Cmd+Z、不合并之前 L1/L2/Association commit；macOS 无等价 grouped undo callback 时不暴露 L3 专用撤销动作。回调只调用 `L3AutoCorrection.undo(transaction_id, current)`，成功/拒绝都按 receipt/anchor 更新 ledger，不能消费其他 undo 单元。
- [ ] L3 结果到达前若用户继续输入、移动光标、切换应用/文档、撤销自产 commit、改变 consent/macOS probe-readback capability/provider/config/privacy revision 或 generation，取消并保持原文；iOS v1 不创建该请求；成功替换生成 `L3AutoCorrection` 事务，不重复触发自身纠错循环。
- [ ] 更新 `TrackCTests`、`CloudAISafetyTests`、`HostSupportTests`、`core/crates/ai/tests/{correction,correction_transaction,keyboard_correction_contract,privacy,transaction}.rs`，覆盖中文/英文句界、ASCII 点号排除、回车、无自产 span、stale UTF-16、非法 edits、1/2 个替换、3 个替换拒绝、macOS probe/readback 缺失、iOS L3 v1 disabled、原子应用、`mark_replaced`/重复触发、事务回执和安全撤销。

### Task 7 — 文档同步与最终清理（旧契约同步先行）

- [ ] 删除或封闭旧 L2 全量重排的发布入口、旧独立 Continuation window 的用户可达入口、L3 显式预览/手动确认作为自动句界路径的依赖；保留仍被其他功能使用的底层类型，但标注 source/状态并增加拒绝测试。
- [ ] 全仓搜索旧行为关键词和入口：`validate_reorder`、`deliver_rank`、`ContinuationPanelController`、`acceptContinuation`、`prepareRewritePreview`、`confirmAndSend`、旧 `RankProviderRequest`/`ContinuationProviderRequest` 消费点，逐项证明已迁移、封闭或保留为兼容路径。
- [ ] 复核任务 0 的旧文档同步、失效标记和历史修订记录；只补齐实现过程中新增的文档引用，不重新引入旧产品语义。
- [ ] 更新受影响的 spec/README/设置说明/隐私文案，确保用户看到的是 L1、L2 尾槽、上方 Tab 联想、macOS L3 句界自动纠错与 probe/readback 能力门，以及 iOS L3 v1 不可用；不得保留“AI 重排”“独立续写窗口”“L3 仅手动触发”等过时产品描述。
- [ ] 运行全量静态搜索和 diff 审查，确认没有第二份候选来源、owner/generation、自产范围或拼音证明逻辑；确认 Swift UI 只是渲染已验证 payload，Rust Core 不调用平台/网络。

## 验收矩阵

### L1/L2

- [ ] 输入任意普通拼音时，L1 首帧先出现并按本地顺序显示；Provider 挂起、超时、空结果、非法 JSON、网络断开、macOS probe/readback capability 缺失、iOS L3 v1 disabled 或 `ai_master_enabled = false` 时仍可数字选择、Space/Enter 上屏和翻页；总开关关闭时不接受任何 L2/L3 异步结果。
- [ ] Track A 性能夹具从至少 30 个独立满容量起点运行 3 轮，记录引擎端到端 p99，每轮均 ≤5ms；同步调用栈不含 L2/L3 scheduler、网络或 JSON。
- [ ] 普通 L1 数字/鼠标/Space/Enter 选择经过 `preview_l1_candidate`、单次宿主 atomic receipt 和 `confirm_commit`；preview 可重复且不改变状态，同一 prepared 重复 confirm、缺失/伪造/stale receipt、宿主写入失败都不推进 Engine revision、不写 `last_commit`、不调用 Learner、不登记自产 span，且 L1 仍可继续选择。
- [ ] 输入 `tishici` 时，L1 顺序不变；验证通过的“提示词”出现在首行末尾并带星号，不挤走前面的 L1；后续页不重复 L2。
- [ ] 已上屏“鸟儿”后输入 `feixiang`，请求包含有界前文和 `context_revision`，返回的“飞向”“飞翔”经过拼音证明后按 L2 尾槽显示；不允许模型解释文本进入候选。
- [ ] `l2_replacement_slots` 缺失/非法取 2，设置 1 只占 1 个尾槽；不存在空灰槽；用户翻页或高亮在受影响尾槽时迟到结果丢弃。
- [ ] L2 与 L1 同文本、provider 缺 pinyin、pinyin 不匹配、超过长度/容量、generation/context revision 不匹配时，L1 保持完整。

### 联想/按键/UI

- [ ] 联想只显示在候选区上方；没有独立窗口；有联想时 Tab 接受第一条并建立独立 `Association` commit；数字、Space、Enter、点击普通候选和普通翻页不接受联想；没有可证明前文时不发送依赖上下文的 Association 请求。
- [ ] 无联想时 Tab 不吞掉现有普通候选语义；L2 数字槽仍可正常选择；星号不占编号列和 hit rect。

### L3

- [ ] `。！？.!?` 和 Enter 在正常上屏后触发异步 L3；数字、小数、版本号、网址、主机名内部的 `.` 不触发；无 Lingxi 自产 span 时不发送。
- [ ] 1 个或 2 个单汉字替换在同一 `ProducedSentence`（可由多个连续自产 span 组成）内通过 UTF-16/commit proof 后，以完整 `replacement_text` 一次原子应用；`expected_text`/digest 不匹配、`apply(edits, expected_text) != replacement_text`、edits 为空或超过 2 个、非 edit 区域变化、增删、标点/空白/词序/语法变化或跨 sentence proof 结果被拒绝；成功后 `mark_replaced` 阻止该 sentence 及其 component spans 重复触发。
- [ ] 无 macOS probe/readback/宿主回执/精确范围证明、iOS L3 v1 disabled、用户继续输入、文档/光标变化、撤回 consent 或 generation 失效时保持原文，不弹阻塞错误，不循环纠错。

## 验证命令与顺序

验证开始前先记录基线：当前 HEAD 已知 `cargo fmt --all --check` 仅在 `core/crates/ffi/tests/cloud_l2_end_to_end.rs` 有既存 use 列表换行差异，共 11 个 hunk（包括行 24、187、202、216、229、294、350、389、428、451、499）；执行者必须先提交独立的纯格式化/基线清理，或在验证报告中列出精确允许的既存失败并证明本变更未扩大失败；完成后本计划新增/修改文件不允许带格式失败。

所有 Cargo 命令均通过 `/tmp/lingxi-cargo.lock` 和 `/tmp/lingxi-cargo-guard.sh` 串行执行：

1. `cargo fmt --all --check`
2. `cargo clippy --all-targets --all-features -- -D warnings`
3. `cargo test --workspace`
4. 按变更范围运行 `cargo check -p engine --target aarch64-apple-ios`
5. `cargo test -p engine --test golden`
6. `cargo test -p dict lookup`
7. `cargo test -p lx-build --test keys`
8. SwiftPM macOS tests from `apple/macos/Package.swift` (not an Xcode-only target), using `swift test --package-path apple/macos --filter <TestTarget>` for `AIHostBridgeTests`、`AIProviderTests`、`CloudAISafetyTests`、`CloudAITests`、`HostSupportTests`、`KeyEventNormalizerTests`、`NavigationTests`、`PanelGeometryTests`、`TrackBTests`、`TrackCTests`、`BridgeTests`、`FFIBridgeTests`、`FrameGateTests`、`ClientSessionTests`；必要时再用 `--filter <TestTarget>.<testName>` 定向运行。
9. 属性测试/随机夹具覆盖随机按键、删除、导航、provider 乱序、generation 和权限切换；运行 `cargo test -p engine --test l1_track_a_p99 -- --nocapture`（30 个独立起点 × 3 轮，报告三轮 p99），再运行本文验收矩阵，并用全仓 `rg` 检查旧入口是否仍可达。

## Review Focus

- **行为一致性**：L1 永不被 L2/L3 阻塞或重排；L2 只追加首行尾槽；联想只有 Tab；L3 只做严格错别字替换。
- **证据链**：pinyin proof、context revision、candidate digest、generation、FullSpanAnchor、CommitProof、UTF-16 proof 是否从请求到最终 UI/替换保持同一事实源。
- **失败路径**：Provider 失败、迟到、重复、模型解释、分页/高亮变化、safe input、macOS probe/readback capability 缺失、iOS L3 v1 disabled、stale document/selection 是否都 fail-closed 且保留 L1/原文。
- **权限与隐私**：macOS probe/readback capability 和 iOS L3 v1 disabled 不能被误当成云端授权；L3 consent、BYOK、origin、字段最小化和撤回是否独立有效；没有 Accessibility/AX 旁路。
- **候选身份/UI**：L1/L2/Association 不共享错误 source；星号不改编号/hit rect；旧 Continuation 窗口不可从普通按键路径打开。
- **接口卫生**：Rust/FFI/Swift 不各自维护第二套 schema、owner/generation、拼音证明或自产范围规则；旧重排/手动纠错消费点没有隐式保留。
- **验证质量**：每个新增行为都有 Rust/Swift 测试；所有实际运行的命令记录真实结果，不把未运行的真机或云端验证写成通过。

## 交付顺序

1. 先由执行者在独立 worktree 检查当前基线并实现第 1–2 组契约/L1 改造。
2. 完成 L2 Core/FFI 及其测试后，再改 macOS CandidatePanel/按键/Provider 接线，避免 Swift 先消费未冻结的 wire。
3. L3 事务和句界入口在 L2 契约稳定后实现，并单独通过严格 edits、macOS probe/readback、iOS L3 v1 disabled 和 UTF-16 测试。
4. 集成清理、文档更新和全量验证完成后，提交给主 agent 做 diff、测试结果和 Review Focus 验收。

执行方式（subagent-driven 或 native）由用户在审阅本计划后选择。
