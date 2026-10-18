# macOS Track B/C AI Implementation Plan

> **〔2026-10-18 执行约束（Task 0 文档同步）〕** 不得按旧 rank/reorder/Continuation 步骤执行；B 的 L1 重排、独立续写区、C 显式选区中与重排有关的步骤已被 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，§16）覆盖；仅 generation/隐私/宿主事务等不冲突步骤可在重审后继续。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在不改变 Track A ABI、Engine 选择/学习语义或隐私边界的前提下，实现可验证的 macOS Track B 本地重排/续写与 Track C 显式改写状态机。

**Architecture:** 复用 `core/crates/ai/src/runtime/mod.rs` 的 `AiRuntime`、`Scheduler` 与 registry；键入仅提交 O(1) metadata，Timer wake 后由 ffi host 构造有界完整 snapshot。`ffi` 是唯一 Rust 组合 façade；Swift 只持有平台对象、Timer、process-wide Provider actor、geometry、Keychain 和 owned copy。成功 prepared 排序分支经过 `OrderInstall → RankInstalled → OrderPublished`；失败/跳过分支不等待不存在的 publication ack。C 只经 Scheduler-owned 一次确认发送和独立的一次性 apply 授权。

**Tech Stack:** Rust workspace (`ai`, `ffi`)、`#[repr(C)]`/cbindgen、little-endian wire codec、Swift 6 strict concurrency、SwiftPM、AppKit/IMK、Apple Foundation Models adapter、URLProtocol/内存 Keychain fake。

**Spec:** `docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md`（共享 Rust/Swift methods、DTO 和 Frame publication 精确引用已补齐的 §11.1–11.4）；产品边界：`docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md`。上位 spec 已获用户批准；本实施计划/G0 仍是 proposal，不授权开始代码。

## Global Constraints

- 本文所有命令、RED/GREEN、构建、提交均是**未来实施步骤，今天不执行**。仅在 G0 经用户批准后，于 `/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout` 的隔离工程实施；禁止修改根 `/Volumes/TBU4/Workspace/Lingxi`，禁止自动 main/install/切输入源。每任务只提交其 Files/git add 范围。
- 旧 `LxFrame` size 112、`LxHostConfig` size 48、旧 ABI/header/symbols/行为不变。frame generation 直接采样旧 `LxFrame.generation`，不新增 ABI 字段。旧 `lingxi_track_a.h` 和 `cbindgen.toml` 不改；modulemap 仅追加新 AI header，旧声明保持原样。
- `ai` 与库 crate 不联网、不调用系统 API、不读时钟、不起线程、不用 Tokio；Engine 不依赖 ai；unsafe 仅 `format`/`ffi`；非测试代码不使用 `unwrap`/`expect`。所有时间由宿主注入；`AiRuntime`/`Scheduler` 是唯一 AI 调度点，Swift 不新增 Scheduler/C state，B 不转云 fallback。
- Cargo 每条命令必须使用绝对 cwd `/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core`，并经 `bash /tmp/lingxi-cargo-dual-wrap.sh`；无 `delivery/core`。资源 guard/共享锁保持不变。Swift **每条**测试命令使用 `env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test ...`，不能依赖 shell export 或静默 fallback。
- `core/crates/ffi/Cargo.toml` 只新增依赖 `ai.workspace = true`；当前无 features，不新增 features、`ai-workspace = []`、`static_assertions`、`build.rs` 或其他依赖。`core/crates/ai/src/lib.rs` 只新增 `track_bc` mod 及必要重导出，保留全部旧 mod/exports；`constants.rs` 已存在，必须 Modify 而非 Create。
- 新 C `lx_host_ai_deliver(host, result, uint64_t now_ms, out_batch)` 与新 Rust export 的 host/result/now_ms:u64/out_batch 同序；Swift deliver 传宿主物理结果回调时刻，不能复用上个 event time。process 仍取 event.now_ms，snapshot 不推进时间，LxAiResult 仍 192 bytes，旧 ABI 不变。Result 先于 Timer 或 Timer 延迟时，到期 Result 仍必须拒绝发布。
- Native C layout 与 LE wire 分离；每个最外层 payload 为 `u32 schema=1`，嵌套 record 无重复 schema；Option absent 只有 `u8=0`。严格校验 NULL/长度/指针前置条件、padding、size/version、enum、溢出和聚合上限。`LxAiIdentity` 固定 120 bytes，不含 `handle_epoch`（仅 Swift registry 持有）；Provider Result.proof 永远为空，proof 由 runtime 本地保留。
- 内部 `CandidateItem.key_span`/`base_rank` 保持 u16；wire/domain Candidate 和 FullSpanAnchor.candidate 的 `key_span`/`base_index` 保持 u32，单 anchor 的 base_index 在 N>512 时也不缩窄、不要求 <512，不因 rank 全表超限丢弃合法 L1 full-span anchor。仅与旧 CandidateItem 互转时显式 checked conversion，失败拒绝，不能 cast 截断或扩大旧 public 类型。旧 `ProviderStatus::TimedOut` 是逻辑 Timer 终态，不能映射成物理 Cancelled/释放 slot。
- G0 数值仍为提案：B 100/750/750/1600ms、C 30000ms；input 1MiB/result 64KiB/effect 1MiB/batch 2MiB/16 effects；Rust/Swift 各 8MiB；host 增量 p99 ≤1ms；rank ≤512、context ≤64 segments/4096 bytes、C 文本 ≤4096 UTF-8 bytes 且 ≤4000 UTF-16 code units。未测不得声称达标。
- Task 4 结束重建 debug FFI，记录 archive SHA 和**全部 Swift 链接输入**（manifest、模块/header、依赖和 linker 输入清单），确认使用 debug 而非 release。保全/备份 legacy release 的路径与 SHA，不覆盖它、不把它作为 AI fallback。所有 Swift RED/GREEN 前复核 Task 4/5 的链接证据；输入变动必须重新记录 SHA。
- 共享 Rust/Swift DTO/函数签名以 spec §11.1–11.4 为唯一契约；字段逐项对应 §5.4/§6/§7，不另造或延后确定。跨 crate/module 使用的 Rust/Swift DTO 类型、成员、方法和初始化器必须具有所需 public 可见性；Rust 提供公开字段或合同公开构造入口，Swift 显式 public init，不依赖默认 internal memberwise initializer。G0 固定该版本后才执行 Task 5 bootstrap。编译 RED 记录精确 missing implemented API diagnostic，不伪称 executed >0；已执行测试的 RED 和所有 GREEN 均须计数 >0，filter 0 tests 不是证据。Native Swift 类型只由新 header 经既有 CLingxiTrackA 导入，不手写 Swift C-layout mirror。

## Review Focus

- Task 2/4 固定 O(1) key metadata 与 wake 后完整 snapshot；Provider 不进入 Track A 同步路径。
- Task 4/6 验证真实 Rust display→base 选择（Space/number/mouse/AX），不是 UI 换位。
- Task 4/6 验证 ack、nonce、真实 platform receipt，禁止旧 commit replay 和重复 Engine/Learner。
- Task 2/5 验证独立 physical ticket、timeout 不释放；销毁 host 只撤销 callback/请求 cancel，actor 等物理 return 后 release，绝不回调已销毁 host。
- Task 7 验证 Scheduler-owned C、两种 nonce 独立消费、final gate、copy-only、无真实网络/生产 Keychain。

---

### Task 1: Freeze Rust domain contracts and source guard

**Files:**
- Modify: `core/crates/ai/src/lib.rs`（仅新增 `track_bc` mod/重导出，保留旧声明）
- Modify: `core/crates/ai/src/constants.rs`
- Modify: `core/crates/ai/src/scheduler.rs`（仅增加 TrackBC 包装 variant；调度实现留 Task 2）
- Modify: `core/crates/ai/src/types.rs`
- Modify: `core/crates/ai/src/candidate.rs`
- Modify: `core/crates/ai/src/transaction.rs`
- Modify: `core/crates/ai/src/runtime/mod.rs`
- Modify: `core/crates/ai/src/runtime/voice.rs`（经 `docs/decisions/2026-10-12-macos-track-bc-t1-scope-exception.md` 批准；仅为 TrackBC 增加忽略分支）
- Create: `core/crates/ai/src/track_bc.rs`
- Create: `core/crates/ai/tests/track_bc_contract.rs`

**Interfaces:** 复用 `Generation`、`RequestId`、`CandidateId`、`CandidateSnapshot`、`ProviderRequest`、`ProviderResult`、`SchedulerEffect`、`AiRuntime`、`RequestRegistry`，不改变旧 public 类型。保留原有八种 SchedulerEffect，唯一新增包装 variant `SchedulerEffect::TrackBC(TrackBCEffect)`。区分 `PublicationMode::{Continuation,Rewrite}`（ApplyDecision selector 1/2）与 `RewriteApplyMode::{OwnedApply,CopyOnly}`（wire apply_mode 1/2），不得混用一个 ApplyMode。

**完整 domain records（§5.4）：** 以下每个字段均落实为 Rust 类型；schema 由 codec 管理，ID/revision/nonce 为 u64（已有 newtype 则复用），文本为 String，Option/Vec 不以零值假装 absent；wire enum 映射 §5.5 的 typed enum，不保留任意未验证整数。
- `Utf16Span { location:u64, length:u64 }`；`ContextSegment { segment_id:u64, text:String }`；`ContextRecord { segments:Vec<ContextSegment> }`。
- `Candidate { stable_id:u64, base_index:u32, key_span:u32, kind:CandidateKind, text:String }` 为 wire 对应 domain record；进入旧 `CandidateItem` 时对 u16 显式 checked conversion。按 §11.1 显式映射 wire CandidateKind 1..5→旧 Track A Kind 0..4，不直接 cast；Completion 是旧 L1 补全，不是 AI Continuation。
- `FullSpanAnchor { candidate:Candidate, phonetic_len:u32, marked_range:Utf16Span, expected_preedit:String, expected_commit:String }`；校验 candidate.key_span == phonetic_len，expected_commit UTF-8≤4096 bytes。wake 从 host 现有 owned preedit 中所有 PreeditKind::Committed 前缀拼接+candidate.text 构造，空前缀即candidate.text；不解析显示字符串、不试选探测、不改Engine。依据 spec §4.1 的 `core/crates/engine/src/preedit.rs:11-18` / `core/crates/engine/src/engine.rs:261` / `core/crates/ffi/src/host.rs:580`；Provider前缀和continuation UI均保留完整expected_commit，仍绑定span/ID；超限anchor=None但合法rank可安装。
- `FullSnapshot { phonetic:String, candidates:Vec<Candidate>, anchor:Option<FullSpanAnchor> }`；`CandidateOrder { ids:Vec<u64>, anchor:Option<FullSpanAnchor> }`。
- `CommitProof { segment_id:u64, source:Source, range:Utf16Span, original:String, expected_replacement_range:Utf16Span }`；身份、代际、transaction、nonce 与 proof 的本地绑定按 identity/registry 合同保留，不追加 wire 字段。
- `CPreviewTarget { original:String, redacted:String, selected_range:Utf16Span, proof:Option<CommitProof>, config_revision:u64, confirm_nonce:u64 }`。
- `InstallReceipt { prepared_request_id:u64, publication_revision:u64, frame_generation:u64 }`。
- `RankProviderRequest { snapshot:FullSnapshot, context:ContextRecord }`；`ContinuationProviderRequest { anchor:FullSpanAnchor, context:ContextRecord }`。
- `RewriteSend { system:String, redacted:String, config_revision:u64 }`（仅本地 payload，网络 body 只有 model/messages）。
- `ContinuationRecord { anchor:FullSpanAnchor, suffix:String, continuation_nonce:u64 }`。
- `RewritePreviewResult { result:String, result_revision:u64, apply_nonce:u64, apply_mode:RewriteApplyMode }`；`ApplyPermit { result:String, selected_range:Utf16Span, proof:Option<CommitProof>, result_revision:u64, apply_nonce:u64, apply_mode:RewriteApplyMode }`。
- `ContinuationApply { anchor:FullSpanAnchor, suffix:String, continuation_nonce:u64 }`。
- `CancelRecord { reason:CancelKind }`、`BusyRecord { reason:Reason }`、`UnavailableRecord { reason:Reason }`、`StaleRecord { reason:Reason }`；`EmptyPayload` 仅最外层 schema，无伪造字段。
- §5.6/§11.1 的 `TrackBCProviderResult` 包含 retained identity、独立物理 status、kind、error_code 及 owned typed output：SuccessRank 完整 `order:Vec<u64>`、SuccessContinuation `suffix:String`、SuccessRewrite `result:String`、Failure/Cancelled `error_code`；Result.proof 为空，旧 ProviderResult/ProviderStatus 不被破坏。identity/kind 匹配原 request stamp；schema/status/error 按结果规则校验，而非匹配请求预先未知的状态：Success error=0，Failure 仅 1..5，Cancelled error=6，payload/native error 一致，失败/取消 output=none。

**完整 `TrackBCEvent`（§6/§11.1，20 variants）：** 共同包含 identity 和 host 注入时间，native flags 与 now_ms 按表校验；以下列出 schema 后的全部 payload，不另造 schedule API。Activate 初始化允许的零 revision、非关联 request/cohort/transaction/apply 的零 ID 按 §11.1，而非一概要求非零。CandidateChanged.snapshot=Some 只允许完整真实 count≤512 且每字段cap/encoded input/预算满足，count 等于完整 snapshot 长度，外层 anchor 与 snapshot.anchor 相等；snapshot=None 允许任意真实 total_count（包括≤512），表示整体rank容量skip、无裁剪，独立checked anchor（含expected_commit）合法则可cont、非法则None。None只能由ffi wake构建前全表容量/预算检查产生，不能完整snapshot解码失败后接收部分数据。phonetic_len/key_span 同为规范化拼音按键字节单位。
1. `KeyInput { key:u32, metadata_generation:u64 }`；2. `Delete { count:u32 }`。
3. `L1Commit { kind:CommitKind, outcome:CommitOutcome, segment_id:u64, proof:Option<CommitProof> }`（Success/Failure/Unknown 为真实平台回执）。
4. `UserNavigate { display_index:u32, stable_id:Option<u64>, navigation_kind:NavKind }`。
5. `CandidateChanged { candidate_revision:u64, total_count:u32, snapshot:Option<FullSnapshot>, anchor:Option<FullSpanAnchor> }`。
6. `ContextChanged { context_revision:u64, context:ContextRecord }`。
7. `Timer { timer_kind:TimerKind, deadline_ms:u64, timer_token:u64 }`。
8. `OrderInstall { order:CandidateOrder, prepared_request_id:u64, prepared_publication_revision:u64 }`。
9. `Activate { activation_token:u64, client_token:u64, session_id:u64 }`；10. `Deactivate { activation_token:u64, reason:Reason }`。
11. `SecureChanged { secure:bool }`。
12. `ConfigChanged { config_revision:u64, provider_capability_revision:u64, local_enabled:bool, continuation_enabled:bool, cloud_policy:CloudPolicy }`。
13. `Cancel { request_id:u64, cancel_kind:CancelKind }`；14. `RewritePreview { target:CPreviewTarget }`。
15. `RewriteConfirm { transaction_id:u64, confirm_nonce:u64, confirmed_redacted:String, config_revision:u64 }`。
16. `RewriteApply { transaction_id:u64, apply_nonce:u64, result_revision:u64, intent:OrderIntent }`（显式 Apply/Copy 意图，不是 outcome）。
17. `ContinuationAccept { continuation_nonce:u64, anchor:FullSpanAnchor, suffix:String }`；18. `ContinuationDismiss { continuation_nonce:u64 }`。
19. `Reset { reason:Reason }`。
20. `OrderPublished { prepared_request_id:u64, publication_revision:u64, frame_generation:u64, geometry_revision:u64 }`。

**完整 `TrackBCEffect`（§7，15 variants）：** 每个 variant 携带原 native identity；下列字段分别对应 arg0/arg1/payload，u32 enum/计数、u64 ID/revision 保持 wire 宽度，保留值必须为零。
1. `RankWake { timer_kind:TimerKind, deadline_ms:u64, timer_token:u64 }`。
2. `RankRequest { track:u32, request_id:u64, request:RankProviderRequest }`（B=2，registry 已保留）。
3. `RankPrepared { order_count:u32, publication_revision:u64, order:CandidateOrder }`。
4. `RankInstalled { order_count:u32, publication_revision:u64, receipt:InstallReceipt }`。
5. `ContinuationRequest { track:u32, request_id:u64, request:ContinuationProviderRequest }`（B=2；成功 prepared 分支须 ack）。
6. `ContinuationReady { text_bytes:u32, anchor_revision:u64, continuation:ContinuationRecord }`。
7. `HideContinuation { reason:Reason, anchor_revision:u64 }`（empty schema）。
8. `CancelRequest { cancel_kind:CancelKind, request_id:u64, cancel:CancelRecord }`。
9. `LocalBusy { slot:u32, request_id:u64, busy:BusyRecord }`（FM=1）。
10. `LocalUnavailable { provider:u32, capability_revision:u64, unavailable:UnavailableRecord }`。
11. `StaleDropped { drop_reason:DropReason, request_id:u64, stale:StaleRecord }`。
12. `RewritePreview { transaction_id:u64, target:CPreviewTarget }`（arg0=0）。
13. `RewriteResult { transaction_id:u64, preview:RewritePreviewResult }`（arg0=0）。
14. `ApplyDecision` 为 `PublicationMode` typed union：Continuation 携带 `ContinuationApply`，arg1 对应其 nonce；Rewrite 携带 `ApplyPermit`，arg1 为 apply_nonce；selector 与 payload 一致，不把 RewriteApplyMode 当 selector。
15. `RewriteRequest { transaction_id:u64, send:RewriteSend }`（arg0=0）。

- [ ] **Step 1: Write the failing test**：覆盖以上所有 records、20 events/15 effects、旧八 effects 兼容、enum 分离、identity、完整 order、512/513、100候选中一非锚text=1025 bytes而独立anchor合法的snapshot=None/cont、invalid anchor→None、phonetic/encoded input超限整体skip（不得部分解码/裁剪）、expected_commit cap/完整前缀、N>512 合法 full-span anchor 的 u32 base_index、旧 CandidateItem u16 不扩大、UTF-16/checked conversion、nonce 和真实 L1Commit 前置条件；integration test 从 crate 外构造/访问 DTO，固定 public 成员/初始化入口。
- [ ] **Step 2: Run RED**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ai --test track_bc_contract -v`；记录具体缺失符号，编译失败不声称运行测试。
- [ ] **Step 3: Implement**：按上述 domain 合同和 wire 表逐字段实现；constants.rs 集中预算/维度常量；AI 仅返回 decisions/effects，不产生 LearnerEvent、不自选候选。
- [ ] **Step 4: Run GREEN**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ai --test track_bc_contract -v`；executed >0、零失败。
- [ ] **Step 5: Commit**：`git add core/crates/ai/src/lib.rs core/crates/ai/src/constants.rs core/crates/ai/src/scheduler.rs core/crates/ai/src/types.rs core/crates/ai/src/candidate.rs core/crates/ai/src/transaction.rs core/crates/ai/src/runtime/mod.rs core/crates/ai/src/track_bc.rs core/crates/ai/tests/track_bc_contract.rs && git commit -m "feat: freeze track bc domain contracts"`。

### Task 2: Implement the single Rust Scheduler state machine

**Files:**
- Modify: `core/crates/ai/src/scheduler.rs`
- Modify: `core/crates/ai/src/runtime/mod.rs`
- Modify: `core/crates/ai/src/track_bc.rs`
- Create: `core/crates/ai/tests/track_bc_scheduler.rs`

**Interfaces:** 精确新增 `AiRuntime::process_track_bc(&mut self, event: TrackBCEvent, now_ms: u64) -> Vec<SchedulerEffect>` 与 `AiRuntime::deliver_track_bc(&mut self, result: TrackBCProviderResult, now_ms: u64) -> Vec<SchedulerEffect>`；按 §11.1 保留旧 `AiRuntime::schedule_candidate_ranking` 和既有 deliver/voice/correction 接缝，不宣称未知的 schedule_track_b、timer_fired、deliver_track_b。TrackBCEffect 字段固定为 Task 1/合同，不在实现时重命名扩展。

- [ ] **Step 1: Write the failing test**：100ms debounce，倒退/过早/重复 Timer，单 cohort、C 优先级、失效、rank 成功/失败/跳过三分支、LocalBusy、迟到 return、nonce 产生和独立 slot/ticket 生命周期。deliver必须用物理回调now_ms：Result先到后Timer、Timer延迟导致Result已过request/cohort deadline均拒发布，禁止用上个event time；snapshot不推进时间。覆盖snapshot=None任意真实count、100候选中非锚1025 bytes+合法anchor仍可cont、invalid anchor→None、513/phonetic/encoded input超限整体skip。
- [ ] **Step 2: Run RED**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ai --test track_bc_scheduler -v`；记录精确 diagnostic。
- [ ] **Step 3: Implement**：750ms rank/continuation、1600ms cohort cap、C 30000ms；只有成功 prepared 分支等待匹配 OrderPublished，逻辑失败/容量跳过分支在合法 L1 anchor 上按合同继续，不等待不存在的 ack。Rust 在 continuation result 校验成功时生成绑定 anchor 的 nonce。Swift process-wide actor 独立 physical slot/ticket 仅物理 return 释放；逻辑 timeout 不 free，host 销毁只撤销 callback 并请求 cancel，actor 待该 Task 物理 return 才 release，且不 callback 销毁 host。LocalBusy 表示从未占槽，直接 Failure(error_code=2) 终结 registry/cohort，不派生新请求。旧 TimedOut 只经逻辑 Timer 处理。
- [ ] **Step 4: Run GREEN**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ai --test track_bc_scheduler -v`；executed >0。
- [ ] **Step 5: Commit**：`git add core/crates/ai/src/scheduler.rs core/crates/ai/src/runtime/mod.rs core/crates/ai/src/track_bc.rs core/crates/ai/tests/track_bc_scheduler.rs && git commit -m "feat: schedule track bc requests"`。

### Task 3: Define native AI ABI, wire codec, and generated header

**Files:**
- Create: `core/crates/ffi/src/ai_abi.rs`
- Create: `core/crates/ffi/src/ai_wire.rs`（types codec 与 `encode_track_bc_effect`）
- Create: `core/crates/ffi/cbindgen-ai.toml`
- Create: `core/crates/ffi/include/lingxi_track_b_ai.h`
- Modify: `core/crates/ffi/src/lib.rs`
- Modify: `core/crates/ffi/Cargo.toml`（只新增 `ai.workspace = true` 依赖）
- Modify: `core/Cargo.lock`（仅既有workspace ai新增到ffi依赖边所需变化，不引入第三方依赖）
- Create: `core/crates/ffi/tests/ai_layout.rs`
- Create: `core/crates/ffi/tests/ai_wire.rs`

**Interfaces:** 精确 `#[repr(C)]` LxAiIdentity(120)、LxAiEvent(176)、LxAiResult(192)、LxAiEffect(160)、LxAiBatch(152) 与 §5 offsets。只实现 ABI/types codec、tag 常量和三 export 声明占位，真实函数体在 Task 4 实现；不得用 no-op export 冒充完成。新 header include 旧 `lingxi_track_a.h`，复用 `struct lx_host`/LxBytes/LxStatus，不重复定义。三个 C signatures 原样取 §5.1：

```c
LxStatus lx_host_ai_process(
    struct lx_host *host, const struct LxAiEvent *event, const struct LxAiBatch **out_batch);
LxStatus lx_host_ai_deliver(
    struct lx_host *host, const struct LxAiResult *result, uint64_t now_ms, const struct LxAiBatch **out_batch);
LxStatus lx_host_ai_snapshot(
    struct lx_host *host, const struct LxAiBatch **out_batch);
```

旧 header/ABI 不改；RankRequest payload 精确为 RankProviderRequest，不是旧泛化 ProviderRequest。

- [ ] **Step 1: Write the failing tests**：Rust/C 原生 offset/size asserts（无需新依赖）、旧 ABI 回归，20 events，`encode_track_bc_effect` 对 15 tags **逐 tag** fixtures，特别区分 RankPrepared 与 RankInstalled（receipt 非空），不得把已有 CandidateReordered 直接视为 Install。覆盖 kind/status/error、NULL/零长度、聚合、schema/Option/UTF-8/padding/trailing/checked conversion，FullSpanAnchor.expected_commit同序及≤4096 bytes；CandidateChanged Some仅真实完整≤512/全cap满足，正式None任意真实count、100候选含非锚1025 bytes+合法独立anchor、invalid anchor→None、513/phonetic/encoded input超限（构建前cap失败而非接收部分解码数据）；Swift 同等 layout asserts 在 Task 5 的已注册 bridge tests 固定。
- [ ] **Step 2: Run RED separately**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ffi --test ai_layout -v`；`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ffi --test ai_wire -v`。各记录具体失败，不使用省略命令或多 target 错误 filter。
- [ ] **Step 3: Implement**：native 校验/LE codec/domain 映射；nativeBatch.effects 为 effect_count*160 的 repr(C) 数组而非 wire；Result.proof 必须空；严格 input/result/effect/batch/count 上限及 caller-valid-pointer unsafe 前置条件。生成独立 header 的未来命令：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && cbindgen --config crates/ffi/cbindgen-ai.toml --crate ffi --output crates/ffi/include/lingxi_track_b_ai.h`；不新增 deps，不修改旧生成配置/header。
- [ ] **Step 4: Run GREEN separately**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ffi --test ai_layout -v`；`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ffi --test ai_wire -v`；两者 executed >0。可运行 debug build：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo build --offline -p ffi`，但这不是 Task 4 的真实 export 重建/链接证据，不能供 Swift 功能验收替代 Task 4。
- [ ] **Step 5: Commit**：`git add core/Cargo.lock core/crates/ffi/Cargo.toml core/crates/ffi/src/lib.rs core/crates/ffi/src/ai_abi.rs core/crates/ffi/src/ai_wire.rs core/crates/ffi/cbindgen-ai.toml core/crates/ffi/include/lingxi_track_b_ai.h core/crates/ffi/tests/ai_layout.rs core/crates/ffi/tests/ai_wire.rs && git commit -m "feat: add track bc abi and wire codec"`。

### Task 4: Compose FFI host install, publication ack, and Engine bridge

**Files:**
- Modify: `core/crates/ffi/src/host.rs`
- Create: `core/crates/ffi/src/ai_host.rs`
- Modify: `core/crates/ffi/src/lib.rs`
- Create: `core/crates/ffi/tests/ai_host.rs`

**Interfaces:** 实现三个已声明 AI exports 的真实函数体，复用既有 ffi_guard/panic containment；out_batch=NULL 返回 InvalidArgument，有效可写 out 指针才先置 *out_batch=NULL，失败不暴露旧借用。内部 OrderInstall/RankInstalled/OrderPublished 与 `ApplyDecision` typed union 按 Task 1/§11.3；无独立 install ABI、无 AI batch Frame pointer。复用 `current_selection`、`query_slice`、`set_view`、`publish_frame` 与旧 Engine 选择入口，Frame 获取/publication 严格遵守 §11.3，不另造 clone-frame ABI。

- [ ] **Step 1: Write the failing tests**：O(1) key ingest、wake 后 snapshot、完整 display→base、600 条 L1 分页不裁剪、旧view tuple非零时成功自动install原子设(0,0)/view_limit=45后用同tuple取帧不再推进generation、stale/user导航时不安装也不重置tuple、成功 prepared ack gate、失败/跳过无 ack gate、真实 Space、nonce-before-selection、platform receipt/no-replay。覆盖构建前整体cap/预算skip：513条、100候选中一非锚1025 bytes+独立合法anchor、phonetic/encoded input超限；snapshot=None真实count≤512也合法、invalid anchor→None、不接受部分snapshot。expected_commit超限只禁anchor、不禁合法rank；先部分选词再接受剩余full-span续写，以实际owned Engine commit（含已选前缀）+suffix上屏；Mismatch零平台写/不重选/不二次learn。四参deliver物理回调time、Result先于Timer或Timer延迟的到期结果拒发布。
- [ ] **Step 2: Run RED**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ffi --test ai_host -v`；记录精确 missing implemented API diagnostic。
- [ ] **Step 3: Implement**：任意同 host 下一调用开始（含旧 API、失败调用、destroy）使 borrowed AI batch 失效；先 owned-copy 再 next call。通过automatic/current identity/prepared gate后原子安装真实Rust display→base，同时设置host window_start=0、highlight=0、view_limit=45，在返回receipt前采样安装后的旧LxFrame.generation；用户主动导航/stale则不安装、不重置tuple。OrderInstall后立刻owned-copy RankInstalled batch，再以旧lx_host_set_view固定start=0、highlight=0、expected_generation=receipt.frame_generation取得同tuple纯展示Frame，不猜private host状态，generation不再推进、commit恒空。owned-copy frame，发布 geometry/VisibleCandidateSnapshot 后 OrderPublished 使用该真实 frame_generation；只匹配成功 installed publication 的 ack 派生成功分支 continuation。geometry 预构建失败在 install 前退出；install 后 unexpected 发布失败终态关闭 cohort、回当前合法 L1 视图，不重试。wake构建前全表cap/encoded input/预算检查失败即正式snapshot=None，任何真实total_count都保留；anchor与expected_commit独立checked，非法则None，合法仍可cont，不裁剪、不接受部分解码。expected_commit从host已owned preedit的Committed前缀+candidate.text构造（空前缀等于candidate.text），≤4096 bytes，不试选/不解析显示字符串/不改Engine。ContinuationAccept 前 MainActor 校验 marked range，在同一无 await 段先消费 nonce、正常 Engine Select/Learner 恰一次并owned-copy实际Engine commit；逐字节等于retained expected_commit才发布ApplyDecision，其anchor.expected_commit承载这个已核对的实际commit副本；唯一 publisher 只插入实际Engine commit+suffix一次，绝不是candidate.text+suffix。Mismatch零平台写、不重选、不二次learn；suffix不进Learner。旧 set_view 的组成结束空 commit Frame 仅清 UI/preedit，不再发布 commit/anchor。真实平台提交后统一 L1Commit 回执，失败/unknown 不重做选择或插入、不伪造自产 proof。
- [ ] **Step 4: Run GREEN and rebuild**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ffi --test ai_host -v`；executed >0。旧 ABI 回归：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo test --offline -p ffi --test ai_layout -v`。随后必须重建：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core && bash /tmp/lingxi-cargo-dual-wrap.sh cargo build --offline -p ffi`。结束记录 `/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a` SHA、真实路径、构建退出码/版本及所有 Swift 链接输入 SHA/清单，确认不是 release；将 legacy release 原件与 SHA 保全到隔离证据备份，禁止覆盖/fallback。Task 5 manifest 变化后更新全清单，首个 Swift RED 前再次核对。
- [ ] **Step 5: Commit**：`git add core/crates/ffi/src/host.rs core/crates/ffi/src/ai_host.rs core/crates/ffi/src/lib.rs core/crates/ffi/tests/ai_host.rs && git commit -m "feat: bridge track bc through ffi host"`。

### Task 5: Register Swift targets and build the owned bridge/provider boundary

**Files:**
- Modify: `apple/macos/Package.swift`
- Modify: `apple/macos/Sources/CLingxiTrackA/include/module.modulemap`（只追加新 header）
- Create: `apple/macos/Sources/HostSupport/AITransport.swift`
- Modify: `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`（已有HostBackend协议/默认extension/串行transaction）
- Modify: `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`（三个AI方法真实实现、返回前copy全部借用）
- Create: `apple/macos/Sources/AIHostBridge/AIHostBridge.swift`
- Create: `apple/macos/Sources/AIProvider/AppleFoundationModelsProvider.swift`
- Create: `apple/macos/Sources/AIProvider/MockCloudProvider.swift`
- Create: `apple/macos/Tests/AIHostBridgeTests/AIHostBridgeTests.swift`
- Create: `apple/macos/Tests/AIProviderTests/AIProviderTests.swift`
- Create: `apple/macos/Tests/TrackBTests/BootstrapTests.swift`
- Create: `apple/macos/Tests/FrameGateTests/BootstrapTests.swift`
- Create: `apple/macos/Tests/TrackCTests/BootstrapTests.swift`
- Create: `apple/macos/Tests/CloudAISafetyTests/BootstrapTests.swift`

**一次性 target/dependency 注册表（全部在本 Task 的 Package.swift bootstrap）：**

| target | dependencies |
|---|---|
| AIHostBridge（独立 module） | RustHostBridge, RustHostBridgeFFI, CLingxiTrackA, HostSupport |
| AIProvider | AIHostBridge, CloudAI |
| InputController（保留旧依赖，追加） | AIHostBridge, AIProvider |
| AIHostBridgeTests | AIHostBridge, RustHostBridge, RustHostBridgeFFI, CLingxiTrackA, HostSupport |
| AIProviderTests | AIProvider, AIHostBridge, CloudAI |
| TrackBTests | InputController, AIHostBridge, AIProvider, RustHostBridge, RustHostBridgeFFI, CandidatePanelController, HostSupport |
| FrameGateTests | InputController, AIHostBridge, RustHostBridge, RustHostBridgeFFI, CandidatePanelController, HostSupport |
| TrackCTests | InputController, AIHostBridge, AIProvider, CloudAI, HostSupport |
| CloudAISafetyTests | CloudAI, AIProvider, AIHostBridge, InputController, HostSupport |

后四 test targets 的上述 BootstrapTests.swift 全部在 Task 5 创建并提交，各只含独立 bootstrap smoke 以使包可构建，不作为功能证据；可在新 worktree 从 Task 5 冻结提交重建。功能测试分别在 Task 6/7 Create对应Tests.swift，可不改scaffold；功能filter固定下文命令中的具体test class `TrackBTests.TrackBTests` / `FrameGateTests.FrameGateTests` / `TrackCTests.TrackCTests` / `CloudAISafetyTests.CloudAISafetyTests`，不是模块宽匹配。功能class未被发现/零功能测试不能用BootstrapTests计数替代；不能依赖不存在目录或零测试冒充RED。`ContinuationQualityTests` 是 Task 8 在既有 TrackBTests 内的 test class，不注册新 target。

**Interfaces:** 直接引用 spec §11.2 全部 immutable Sendable DTO/record fields，集中放在独立 AIHostBridge.swift：AIIdentity、AIRequestStamp、OwnedAIBatch、OwnedAIEffect、OwnedRankRequest、OwnedContinuationRequest、OwnedRewriteRequest、OwnedPreparedOrder、InstallResult、ContinuationAcceptResult、AIProviderOutput、**AIProviderResult** 及 Track C 共用值。§5.4 镜像统一 AI-prefixed 名称、保留 snake_case 字段和 UInt8/UInt32/UInt64/String/array/optional 类型；不另发明 ProviderResult 或手写 C mirror。AIEvent 精确为 §6 的 20 typed cases，各带 AIIdentity、flags=0，now_ms 单独传桥接方法；桥接使用既有 BridgeError/LxStatus。AIHostBridgeProtocol 的 process/deliver/snapshot/install/acceptContinuation 与 LocalLanguageModelProvider 的 rank/continueText/cancel 签名逐字取 §11.2；Result.proof 永远空，失败/取消 AIProviderOutput.none。Provider actor 仅接收 owned 请求/physical ticket，不捕获原文、IMK 或可变 coordinator。AIFullSpanAnchor的Swift镜像/显式public memberwise init包含同序expected_commit:String（UTF-8≤4096 bytes）。Task 6/7 不重定义共享 DTO。

**底层transport（Task 5必须完成，不延后Task 6）：** 精确取spec §11.2；HostSupport/AITransport.swift只import Foundation/owned原始类型，不能import AIHostBridge或C。public immutable Sendable的AITransportIdentity为与AIIdentity同名同序15个UInt64字段；AITransportEvent { tag:UInt32, flags:UInt32, identity:AITransportIdentity, payload:Data }；AITransportResult { status:UInt32, kind:UInt32, flags:UInt32, identity:AITransportIdentity, error_code:UInt64, payload:Data, proof:Data }（proof必须empty）；AITransportEffect { kind:UInt32, identity:AITransportIdentity, arg0:UInt32, arg1:UInt64, payload:Data }（无flags）；AITransportBatch { identity:AITransportIdentity, effects:[AITransportEffect] }；各有显式public memberwise init。Data只为owned wire payload，不是native内存镜像，底层仍严格分项/聚合限量校验；Event/Result.flags=0，Result.flags不新增native字段。

实际HostBackend位于RustHostBridge/RustHostBridge.swift，不另造HostBackend.swift；新增 `aiProcess(_ event:AITransportEvent,nowMs:UInt64)throws->AITransportBatch` / `aiDeliver(_ result:AITransportResult,nowMs:UInt64)throws->AITransportBatch` / `aiSnapshot()throws->AITransportBatch` requirements，同文件default extension三方法均抛既有 `BridgeError.from(status:BridgeStatus.internalError,stage:BridgeStage.abi)`，旧fakes不因新requirements破坏。复用RustHostBridge.withBackendTransaction串行队列、同private backend/handle；不新建host/不外露handle。真正RustFFIBackend覆写三方法，返回前copy所有借用；aiProcess填event.now_ms，aiDeliver传物理回调nowMs到四参C，aiSnapshot不推进时间。AIHostBridge上层负责typed↔transport codec且不直接C调用，低层不import AIHostBridge。

- [ ] **Bootstrap（首次 Swift RED 前，非功能 RED）**：独立完成 manifest、modulemap 追加、上述 targets/test-source scaffold、附录共享 DTO/接口声明和 link inputs 注册。`rustStaticLibrary` 用已导入 Foundation 的 `ProcessInfo.processInfo.environment["LINGXI_FFI_ARCHIVE"]`：变量存在时必须非空、绝对路径、存在且 regular file，否则 manifest 拒绝；仅未设置变量的 legacy Track A 保留原默认 release。AI 测试始终显式设置 debug，缺失或无效时硬失败。记录 manifest/header/modulemap/archive 以及完整 linker 输入路径/SHA，证实为 Task 4 debug archive，无 release fallback；Rust/C/Swift offset asserts 无新增依赖。
- [ ] **Step 1: Write the failing tests**：注册后的测试引用附录中尚未实现的 bridge/provider API；验证跨 module public DTO/transport 成员和显式 public initializer（包括expected_commit）、HostSupport无上层/C依赖、旧fakes默认方法internalError+abi、真实RustFFIBackend同host/无handle外露/三AI方法、借用在返回前全部owned-copy、120/176/192/160/152 layouts/offsets、identity/generation、FM unavailable、cancel/timeout slot retention、physical return，以及 host destruction 撤销 callback/cancel 后仍待物理 return release/no callback。codec覆盖100候选含非锚1025 bytes+合法anchor的正式snapshot=None、invalid anchor→None/无部分解码。deliver传宿主物理回调time、Timer迟到不使过期结果发布。
- [ ] **Step 2: Run RED**：`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter AIHostBridgeTests`；`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter AIProviderTests`。必须为 missing implemented API 或真实断言失败；missing target/filter 0 tests 不是功能 RED。
- [ ] **Step 3: Implement**：完成HostSupport transport、已有HostBackend requirements及兼容旧fakes的default extension、真实RustFFIBackend三AI方法，与AIHostBridge上层typed↔transport codec；复用同private backend/handle的withBackendTransaction队列，无新host/handle外露/上层直接C调用/低层反向依赖，不能欠实现到Task 6。Swift 6 Sendable owned copy，底层返回前复制全部 borrowed 数据；物理结果回调采样宿主now_ms并实际传入deliver，不沿用旧event time。process-wide actor 的 physical slot/ticket 与 Rust 逻辑 registry 分离。用 `SystemLanguageModel.default` 的真实 availability，不调用不存在的 session.cancel()，B 不走 URLSession fallback。MockCloudProvider 不访问真实网络。
- [ ] **Step 4: Run GREEN**：`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter AIHostBridgeTests`；`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter AIProviderTests`；各 executed >0，复核 debug SHA/全链接输入。
- [ ] **Step 5: Commit**：`git add apple/macos/Package.swift apple/macos/Sources/CLingxiTrackA/include/module.modulemap apple/macos/Sources/HostSupport/AITransport.swift apple/macos/Sources/RustHostBridge/RustHostBridge.swift apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift apple/macos/Sources/AIHostBridge apple/macos/Sources/AIProvider apple/macos/Tests/AIHostBridgeTests apple/macos/Tests/AIProviderTests apple/macos/Tests/TrackBTests/BootstrapTests.swift apple/macos/Tests/FrameGateTests/BootstrapTests.swift apple/macos/Tests/TrackCTests/BootstrapTests.swift apple/macos/Tests/CloudAISafetyTests/BootstrapTests.swift && git commit -m "feat: register track bc swift providers"`。四个bootstrap scaffold随Task 5提交，不留到Task 6/7。

### Task 6: Implement Track B coordinator, geometry gate, and continuation UI

**Files:**
- Create: `apple/macos/Sources/InputController/TrackBCoordinator.swift`（唯一 TrackBCoordinator）
- Create: `apple/macos/Sources/CandidatePanelController/ContinuationPanelController.swift`（唯一 ContinuationPanelController）
- Modify: `apple/macos/Sources/InputController/InputController.swift`
- Modify: `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`
- Modify: `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`
- Modify: `apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift`
- Create: `apple/macos/Tests/TrackBTests/TrackBTests.swift`
- Create: `apple/macos/Tests/FrameGateTests/FrameGateTests.swift`

**Interfaces:** 直接引用 §11.2 DTO 全字段；`@MainActor TrackBCoordinator` 精确方法为 `ingestKeyMetadata(_ event: AIEvent, now_ms: UInt64) -> Void`、`installPreparedOrder(_ prepared: OwnedPreparedOrder) throws -> InstallResult`、`acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> ContinuationAcceptResult`。复用现有 `FrameSnapshot`/`SelectionPayload` 与导航错误；不创建 `InputController/AIHostBridge.swift` 或第二个 continuation controller。Package 主注册已在 Task 5。

- [ ] **Step 1: Write the failing tests**：功能class固定TrackBTests、FrameGateTests（不含BootstrapTests）；order B/C/A 的实际 Rust Space→B、用户 A 导航不被 stale B 覆盖、number/mouse/AX display→base、旧 Frame generation、close-gate 不吞 Space/number、独立 Accept/Close；测试真实选择而非仅panel顺序。覆盖旧tuple非零时自动install固定(0,0)/view_limit=45及同tuple取帧不再推进generation、用户导航/stale不能被重置tuple。覆盖先部分选词、再剩余full-span接受续写，Provider前缀/UI保留完整expected_commit，唯一publisher上屏已owned且精确匹配expected_commit的实际Engine commit+suffix、Select/Learner恰一次；Mismatch零平台写/不重选/不二次learn，expected_commit超限anchor=None但合法rank可安装。
- [ ] **Step 2: Run RED**：`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter 'TrackBTests.TrackBTests'`；`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter 'FrameGateTests.FrameGateTests'`；只过滤具体功能class、排除bootstrap，记录精确实现 API/断言失败。
- [ ] **Step 3: Implement**：metadata-only key path、wake 后有界 snapshot；selection 临界段无 await，导航全部调用真实 Rust display→base。按 §11.3 先预构建 geometry，在 OrderInstall 后立即 owned-copy AIBatch，成功自动install已原子设window_start=0/highlight=0/view_limit=45，随后旧lx_host_set_view固定start=0/highlight=0、expected_generation=receipt.frame_generation取同tuple空commit展示Frame且generation不再推进；不猜private状态，用户导航/stale不安装、不重置tuple；owned-copy Frame 后发布 geometry/VisibleCandidateSnapshot，最后 OrderPublished。不得以 clone 旧 Frame/旧 commit 代替该真实同 tuple Frame；失败处置同 Task 4，不重试。导航唯一文件为 `apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift`。续写独立标识区保留完整expected_commit前缀+suffix、全文/wrap/Accept/Close；Provider前缀也是完整expected_commit而非仅剩余candidate.text，仍绑定候选span/ID。Space/number/Enter/Tab 不接受 suffix。独立 Accept 先检查 marked range，同段先消费 Rust valid continuation result 生成的 nonce，经正常 Engine Select/Learner 恰一次；owned-copy实际Engine commit并逐字节核对expected_commit，匹配才由ApplyDecision.anchor.expected_commit承载实际commit副本，唯一publisher仅提交实际Engine commit+suffix，不拼candidate.text+suffix。Mismatch零平台写、不重选、不二次learn；suffix不学习。ContinuationAcceptResult.frame只清UI/preedit，不拿frame再发布commit/anchor。AI order install 不调用 setMarkedText/insertText/commitComposition；真实 publication 后 L1Commit 回执，failure/unknown 不重做选择/插入。
- [ ] **Step 4: Run GREEN**：`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter 'TrackBTests.TrackBTests'`；`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter 'FrameGateTests.FrameGateTests'`；各功能class executed >0、不含bootstrap，复核 debug/link SHA。
- [ ] **Step 5: Commit**：`git add apple/macos/Sources/InputController/TrackBCoordinator.swift apple/macos/Sources/CandidatePanelController/ContinuationPanelController.swift apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift apple/macos/Sources/InputController/InputController.swift apple/macos/Sources/RustHostBridge/RustHostBridge.swift apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift apple/macos/Tests/TrackBTests apple/macos/Tests/FrameGateTests && git commit -m "feat: publish track b candidate order"`。

### Task 7: Replace the CloudAI bypass with Scheduler-owned Track C

**Files:**
- Modify: `apple/macos/Sources/CloudAI/CloudAI.swift`
- Modify: `apple/macos/Sources/InputController/InputController.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`
- Create: `apple/macos/Sources/InputController/TrackCCoordinator.swift`
- Create: `apple/macos/Sources/HostSupport/UTF16RangeProof.swift`
- Create: `apple/macos/Tests/TrackCTests/TrackCTests.swift`
- Create: `apple/macos/Tests/CloudAISafetyTests/CloudAISafetyTests.swift`

**Interfaces:** RewritePreview/ApplyPermit/RewriteResult/ApplyResult 精确使用 §11.2 已定义 owned DTO。MainActor functions 原样为 `prepareRewritePreview(_ target: AICPreviewTarget, stamp: AIRequestStamp, now_ms: UInt64) throws -> RewritePreview`、`confirmAndSend(_ preview: RewritePreview, now_ms: UInt64) throws -> Void`、`apply(_ result: RewriteResult, permit: ApplyPermit, now_ms: UInt64) throws -> ApplyResult`；confirmAndSend 是同步授权/启动段，非 async，网络完成另经 deliver 进入 Rust。不新增第二 Swift C state/scheduler。复用 `CloudAIRequest(model:messages:)`；原文/IMK/key 只在 MainActor 受限上下文，不进入异步 Provider 捕获。

- [ ] **Step 1: Write the failing tests**：功能class固定TrackCTests、CloudAISafetyTests（不含BootstrapTests）；固定 system/redacted-only body、4096 UTF-8/4000 UTF-16、选区/config 变化、secure/inactive/缺 key、redirect、无 key body/log、stale result、confirm_nonce/apply_nonce 独立单次消费、copy-only、surrogate/ZWJ 边界与真实平台回执。未来 Cloud 测试必须使用 URLProtocol stub、`cloud-ai.invalid` fake endpoint，完全无 DNS/真实网络；测试 key 只用 memory fake，禁止生产 Keychain。
- [ ] **Step 2: Run RED**：`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter 'TrackCTests.TrackCTests'`；`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter 'CloudAISafetyTests.CloudAISafetyTests'`；具体功能class排除bootstrap，缺失实现 API 或真实断言失败，不以缺 target 冒充 RED。
- [ ] **Step 3: Implement**：CloudPolicy 仅 Disabled/MockOnly，正式 Wokey 另需用户批准，不开真实 send。唯一 RewriteRequest 由 Scheduler 产生；confirm_nonce 在 send 授权消费，成功结果另生成 apply_nonce，Apply 再独立消费。RewriteApply 是显式 Apply/Copy intent；真实平台 outcome 统一用 L1Commit，不把 Rust ApplyDecision 当成功上屏。最终 MainActor gate 到 `URLSessionDataTask.resume()`（实际 `dataTask.resume()`）同段无 await，核验所有 stale/secure/client/config/consent/permit/endpoint/key 条件；ephemeral/no cookie/no cache/拒 redirect。生产适配器 key 仅 Keychain→Authorization，测试替换 memory fake；不进 Rust/body/query/log。TextEdit Apply 在 G4 实测前 disabled，其他应用 copy-only；不自动重试/不读全文重写。
- [ ] **Step 4: Run GREEN**：`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter 'TrackCTests.TrackCTests'`；`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter 'CloudAISafetyTests.CloudAISafetyTests'`；各功能class executed >0、不含bootstrap，无真实网络/key，复核 debug/link SHA。
- [ ] **Step 5: Commit**：`git add apple/macos/Sources/CloudAI/CloudAI.swift apple/macos/Sources/InputController/InputController.swift apple/macos/Sources/InputController/PreferencesWindowController.swift apple/macos/Sources/InputController/TrackCCoordinator.swift apple/macos/Sources/HostSupport/UTF16RangeProof.swift apple/macos/Tests/TrackCTests apple/macos/Tests/CloudAISafetyTests && git commit -m "feat: gate explicit track c rewrite"`。

### Task 8: Freeze quality cases and collect isolated evidence

**Files:**
- Create: `core/tools/experiments/track_b_cases.json`
- Create: `core/tools/experiments/track_b_bench.py`
- Create: `core/tools/experiments/test_track_b_bench.py`
- Create: `apple/macos/Tests/TrackBTests/ContinuationQualityTests.swift`（existing TrackBTests 内 test class/filter，无新 target）
- Reuse: `.local/track-bc/` evidence outputs（复用现有目录，不要求 tracked）

- [ ] **Step 1: Write the failing test/bench registration**：首测前冻结 30 原创 cases、每例 Top1/Continuation 标准及 27/30 质量门槛，不含用户/GPL 数据、key 或原始 Apple SDK source。mock 测试验证报告器成功/失败/fallback 分类，不伪造 native FM 质量结果。
- [ ] **Step 2: Run RED**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout && bash /tmp/lingxi-cargo-guard.sh python3 -m unittest discover -s core/tools/experiments -p test_track_b_bench.py -v`；`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter ContinuationQualityTests`。Python/Swift 实际断言 RED 计数 >0；编译缺失 API RED 单独记录 diagnostic，不把 skip/filter 0 tests 当 RED。
- [ ] **Step 3: Implement**：report cases_run=30、L1 comparison、预冻结 continuation ≥27/30、fallback distribution、B/C deadlines、内存账本、host p99 增量和 structural power cap。按 §11.4 分配前 checked 预留 Rust/Swift 各 8MiB 总预算，累计 retained snapshot/context/requests/proof/owned 队列/native store/geometry/DTO copies 并记 peak，不只统计单 payload；OS/FM 模型占用独立报告。FM unavailable/failure 是 fallback，不是 qualityPass；默认 mock 只验证 reporting。native FM 必须另获用户授权的平台 checkpoint 才可测量，不在默认 GREEN 自动运行；未授权保持 native quality/performance pending。
- [ ] **Step 4: Run GREEN**：`cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout && bash /tmp/lingxi-cargo-guard.sh python3 -m unittest discover -s core/tools/experiments -p test_track_b_bench.py -v`；`env LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/core/target/debug/libffi.a bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter ContinuationQualityTests`；各计数 >0。记录原命令、exit code、counts、build/prompt/spec/fixture revision、debug/link SHA 和证据路径，不含输入文本；mock GREEN 不宣称 native quality 达标。
- [ ] **Step 5: Commit**：`git add core/tools/experiments/track_b_cases.json core/tools/experiments/track_b_bench.py core/tools/experiments/test_track_b_bench.py apple/macos/Tests/TrackBTests/ContinuationQualityTests.swift && git commit -m "test: freeze track bc quality evidence"`；仅提交这些 tracked fixture/bench/test 文件。

### Task 9: Independent review and delivery authorization checkpoint

**Files:**
- Create: `.superpowers/sdd/2026-10-12-macos-track-bc-ai/progress.md`
- Create: `.superpowers/sdd/2026-10-12-macos-track-bc-ai/decision.md`
- Create: `.superpowers/sdd/2026-10-12-macos-track-bc-ai/evidence.json`
- Create: `.superpowers/sdd/2026-10-12-macos-track-bc-ai/handoff.md`

- [ ] **Step 1: Write the review checklist（文档审查，不伪装功能 TDD RED）**：旧 ABI diff、唯一 Scheduler、20/15 domain/codec、真实全序映射、publication race、重复学习、C proof/双 nonce、physical slot、销毁回调、privacy、guards、链接 SHA、零测试/skip、mock 与 native 证据隔离。
- [ ] **Step 2: Run independent review**：未来独立只读 reviewer 对精确 task commits/已暂存树、spec/plan/附录版本、test 原命令/日志/exit/counts、header/layout/link SHA 和 evidence 作检查；记录 reviewer 身份/版本/审查输入 tree 或 commit SHA。无独立审查证据不得预写 APPROVE，旧版本批准不迁移到新版本，未解决项保持 open。今天 doc-only 禁止执行本 Task 的未来生产验收（task commit/staged tree/test/build/平台/交付 review），不 spawn、不运行测试；这不阻止当前 G0 设计的只读复核或文档一致性搜索，不把该复核冒充生产验收或批准。
- [ ] **Step 3: Implement only reviewed documentation evidence**：真实记录通过/失败/pending/未授权项；文档修正不能伪称功能 GREEN。`.local`/SDD 不要求 tracked；若 SDD ignored，仅保留本地证据/路径，不强制 git add、不用 git add -f。
- [ ] **Step 4: Repeat review/evidence verification**：以同一实际审查程序核对最终版本和 staged tree，记录真实 exit code/test counts/版本证据；代码变化后旧 review 失效须复审，doc-only 核对不冒充测试或交付批准。
- [ ] **Step 5: Commit（仅适用已获准且非 ignored 的四个证据文件）**：`git add .superpowers/sdd/2026-10-12-macos-track-bc-ai/progress.md .superpowers/sdd/2026-10-12-macos-track-bc-ai/decision.md .superpowers/sdd/2026-10-12-macos-track-bc-ai/evidence.json .superpowers/sdd/2026-10-12-macos-track-bc-ai/handoff.md && git commit -m "docs: record track bc review evidence"`。若 ignored，不执行该 add/commit，以本地证据交接，不能为满足文档步骤强制跟踪。

## Handoff

保留九个任务；上位 spec 已批准，但本计划/G0 仍待批准，今天不 commit、不 code。G0 获用户批准后，**先冻结并提交用户实际审阅的 product spec、contract、plan 及实际 approval/review 文档**，记录逐文件 SHA、批准版本与冻结 commit SHA；实施只从该版本开始。冻结对象包括 `docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md`、`docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md`、`docs/superpowers/plans/2026-10-12-macos-track-bc-ai.md` 和实际审阅批准记录，不用旧批准冒充当前版本；核对隔离 worktree 能从冻结 commit 读取全部合同，不能依赖原工作区 untracked 文档。冻结是获准实施前置，不新增任务或扩大 Task 1–9 的代码提交范围；ignored SDD 仍不强制跟踪，批准记录须在用户获准的可追踪文档范围保全。

保留既有 root/proof-boundary 指纹检查与全部隔离约束：以既有基线核对根 `/Volumes/TBU4/Workspace/Lingxi` 和 proof boundary 未变，记录前后 SHA/差异及真实检查证据，不把本文修改冒充已完成指纹验收；今天不扫描或修改其他 root/production。现有 A/B/C/D once 证据保持原封存/版本身份，不重跑、不覆盖、不将既有证据套用为本切片验收。资源 guard/共享锁、隐私边界与独立 checkpoint 均不放松。

仅 G0 批准且审阅文档已冻结后，Task 4/5 的隔离工程范围包含 debug FFI rebuild、manifest/link/bootstrap 和显式 debug archive 的 mock 测试；不因另一个真实交付门禁而误禁这些获准工程步骤。真实 release rebuild、install、main、输入源切换、宿主启动/停止、native FM 平台测量和真实 Wokey 仍各需另行用户 checkpoint。没有测试、构建、平台、质量、隐私或交付结果可由本文预先宣称通过。
