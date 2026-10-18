# macOS Track B/C 工程契约（G0 提案）

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：B 的 L1 重排、独立 Continuation、Space/数字/Enter/Tab 旧接受规则；stable ID→base index 承载纠错候选的身份/选择/学习契约；旧 wire/ABI 中与 rank/reorder 有关的部分。它们由 1018 spec §6–§9 取代（L2 只登记首行末尾 1–2 个替换槽位，联想独立显示在上方且只有 Tab 接受第一条）。
> - **继续有效**：Track B/C 的 generation、身份、失效、宿主事件与事务边界中与 1018 spec 不冲突的部分。
> - 本文历史身份与修订记录保留；下文原 wire/ABI 提案仅作历史背景，不得作为实现依据。

> 2026-10-15 修订入口：Cloud L2 完整设计见 `docs/superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md`（完整设计已确认；实施计划见 `docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md`），已确认行为见本文 §14–§15。前文原 wire/ABI 和 stable ID→base index 仅能承载 L1 排列，不能视为已支持纠错候选；新增身份/选择/学习与版本契约以新实施计划为准。本轮授权为根工作树内的文档修订；下列旧工作树限制记录原切片范围，不限制本轮文档写作，代码仍须隔离实施。

> 状态：G0 工程契约草案，待用户审阅。上位产品设计已获批准；本文件新增的 API、ABI、wire、容量、预算和验收门仍是工程提案，不能视为设计批准、生产实施或平台实测结果。
>
> 2026-10-12 修订：补齐 typed wire/Swift/领域接缝、deliver 物理回调时间、完整 expected_commit、无环 transport、Task 5 bootstrap 归属与全表容量 skip；区分 prepared/publication 身份、发送/应用 nonce 和逻辑/物理终态；独立复核状态与覆盖边界见 `docs/superpowers/reviews/2026-10-12-track-bc-contract-review.md`，G0仍待用户审阅。
>
> 上位依据：`docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md`、仓库 `CLAUDE.md` §1/§5/§6/§6a/§10、`core/CLAUDE.md`。本文件只允许在 `/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout` 修改；根 `/Volumes/TBU4/Workspace/Lingxi`、旧 Track A ABI、既有导航预算与人工 checkpoint 均在范围外。

## 1. 目标、边界和术语

Track A 继续由现有 `LxHost`、`LxEvent`、`LxFrame` 和 Engine 同步处理。AI 关闭、断网、Full Access 关闭、Apple FM 不可用、Provider 失败或结果过期时，L1 仍是完整可用的本地输入法。Track A 单键 p99 ≤5ms 的既有门禁不被 AI 扩大解释。

Track B 是预测：Rust 现有 `ai::AiRuntime` / `Scheduler` 负责防抖、取消、generation、registry、路由和结果校验；Swift 只实现 Provider、Timer、平台对象和 owned copy。B 对 L1 已生成的完整合法候选做重排，并可在有结构化键入错误证据时增加受 Rust 校验的 `CorrectionCandidate`；同时在独立区域提供 Continuation。自由候选生成、Engine 选择、学习归属仍不属于 AI Provider。L1 必须先显示，B 只能异步更新后续候选快照。

Track C 只由用户显式发起 Rewrite Intent，经脱敏预览、一次确认发送、结果预览和一次性 ApplyPermit。无法证明目标属于灵犀自产文本时只能复制或拒绝。Wokey 仅是显式 C 的当前 mock/adapter 边界，不是 B fallback，也不解除根隐私约束。

本切片不实现 Voice、Clipboard、iOS、Action/Agent、全文 diff、自动上云、候选生成模型、独立 Swift Scheduler、独立 install ABI 或新的 Engine 算法。不存在「ProviderResult 事件」入口；Provider 结果唯一通过 `lx_host_ai_deliver` 进入。

## 2. 所有权与调用边界

`core/crates/ai` 是不读时钟、不起线程、不联网、不调用系统 API 的单线程状态机。它复用现有 `AiRuntime`、`Scheduler`、`RequestRegistry`、`Generation`、`RequestId`、`CandidateId`、`CandidateSnapshot` 等领域类型，并按需要扩展它们；Engine 不依赖 ai，ai 不依赖 Engine。ai 只校验排序、生成 decision/effect 和持有本地 registry/proof，不产生 `LearnerEvent`，不自行选择候选。

`core/crates/ffi` 是组合 façade：同一 `LxHost` 串行上下文同时维护 L1 的完整候选、stable ID→base index→display index 映射和 AI runtime。既有 `current_selection`、`query_slice`、`set_view`、`publish_frame`、number/mouse/Space 的 display→base 映射继续是实际选择路径。AI 安装只更新展示顺序，不调用 `setMarkedText`、`insertText`、`commitComposition`，不重复学习，不发布旧 `LxFrame.commit`。

Swift 持有 IMK/AppKit、`@MainActor`、Timer、Provider actor、URLSession、Keychain 和 geometry；跨 await 只传 owned `Sendable` 值，不能持有 C borrowed pointer、IMK client 或可变 UI。一个进程只有一个 Provider actor 守住本地 FM single slot，跨 host 共享此 slot；Rust 只发 scheduling effect，不保存 Task/session handle。

发布顺序固定为 `OrderInstall → RankInstalled → OrderPublished`。`OrderInstall` 携带已经完整校验的全排列和 prepared request token；Swift 在同一个无 await 的 selection 临界段完成 host 安装、geometry 发布和 frame 发布，收到 `RankInstalled` 后才发布完成 ack `OrderPublished`；只有 ack 之后才允许派发 continuation。没有独立 install ABI，只有下列三个 AI 函数。

## 3. 身份、代际和失效

以下字段独立校验，不能因为数值碰巧相等而互换：

| 字段 | 语义 |
|---|---|
| `session_id` | 当前输入目标会话，换目标或重建会话即更换 |
| `activation_token` | 每次 activate 更换，deactivate 立即使旧值失效 |
| `client_token` | Swift 本地 client registry 的 opaque 存活身份，不是裸指针 |
| `handle_epoch` | Swift handle registry 的分配 epoch；不在 `LxAiIdentity` 结构中。每次 AI 请求的 stamp 由本地 registry 先筛 handle 后生成，不能向 120-byte native identity 偷塞字段 |
| `generation` | AI 输入代际；键入、删除、L1 commit、用户导航、上下文、选区、安全状态或配置变化时递增 |
| `frame_generation` | `core/crates/ffi/src/host.rs` 的 host generation，经旧 `LxFrame.generation` 采样；不是另一个新计数器，旧 ABI 不新增字段 |
| `request_id` | 每个逻辑Provider请求唯一；未知、重复、取消和过期结果拒绝 |
| `cohort_id` | 同一输入代际的B rank→cont调度链身份，新的链重新分配，不借request_id替代 |
| `input_epoch` | Swift已有输入状态变更epoch；键入/删除/commit/选区等输入改变时推进，纯order/geometry发布不推进；与Rust generation独立 |
| `composition_revision` | 当前拼音组成身份；自动安装 order 不伪造键入 |
| `context_revision` | 有界自产上下文版本 |
| `candidate_revision` | 当前完整 snapshot-set identity；集合、候选身份或内容变化时推进，不能只看可见页 |
| `publication_revision` | 当前已发布 order/anchor/frame 的版本；与 snapshot-set identity 分开，不能拿 prepared stamp 直接当 advanced stamp 比较 |
| `anchor_revision` | Continuation 当前锚点版本，锚点改变即撤销旧结果 |
| `transaction_id` / `apply_nonce` | C 或 Continuation 的一次性消费凭证，终态不可复活 |

自动安装可以更新 order、candidate publication、anchor 和 frame metadata，同时保持输入 `generation`。候选 revision 必须区分「完整集合 identity」和「当前发布 revision」；自动安装不因顺序变化把输入变旧，用户主动导航则推进 AI generation、取消旧 cohort，并保存用户选择。当前组成内不重新自动 ranking，但可为新的用户锚点调度 continuation。`frame_generation` 由 host 观察旧 Frame 的既有字段，不能与 AI generation 或 prepared stamp 混用。

`UserNavigate.stable_id` 为 `Option<u64>`：可以映射到一个当前 visible order 的合法 stable ID 时为 `Some`，不提供时为 `None`；`None` 不代表隐含主选，与 `display_index` 实际选择路径一起校验。`stable_id` 由 ffi 本地懒分配：单调递增的 u64 counter，初始为 1、不为 0、不为 position hash、不复用；在同一 `candidate_revision` 内不重复，跨 revision 允许重新分配（与候选集身份绑定）。wake 后只有完整集合通过全部容量/预算检查、可构造 `snapshot=Some` 时才一次性为完整集合分配 ID；`snapshot=None`（包括 `N ≤ 512`）时只为 `anchor` 需要的候选分配，其余 L1 分页项保持 base identity；默认 `display_index → base_index` 是恒等映射，不为 O(N) 候选增加 AI 附加键。

## 4. Track B/C 状态和真实行为

### 4.1 Track B

按键同步路径只做 metadata ingest、generation 失效和 wake；不得复制/哈希/遍历完整候选表，不得同步调用Provider。旧snapshot/order的失效先以O(1)标记，批量释放/重新分配推迟到非按键wake/maintenance并纳入owned预算；不得把drop完整Vec藏进metadata ingest。安全态/销毁仍立即撤销可访问敏感状态和回调。防抖Timer wake后，host在有界串行上下文构造完整snapshot，再交给既有AiRuntime/Scheduler。Engine不依赖ai。

`snapshot=Some` 只允许真实完整候选集合 `N ≤ 512` 且每字段 cap、encoded input 和总 owned 预算均满足，排序结果是该集合 stable ID 的完整双射。`snapshot=None` 允许任意真实 `total_count`（包括 `N ≤ 512`），表示整体 ranking 容量跳过，不是空集合或裁剪；保留现有全表分页、query/view、翻页和 display→base 选择，独立合法的 L1 full-span anchor 仍可生成 continuation。ffi wake 必须在构建完整 snapshot 前检查全表容量/预算：count=513、某非锚 candidate.text=1025 bytes、phonetic 超限或 encoded input 超限任一成立即生成正式 None 事件，不能在完整 snapshot 解码失败后接收部分数据。anchor（含 expected_commit）单独 checked，非法则 anchor=None；合法 rank 不因 anchor 无效而被阻断。Continuation suffix 不进候选列表，Space、数字、Enter、Tab 和普通候选鼠标永不接受。

`FullSpanAnchor.expected_commit` 是 wake 时 host 现有 owned preedit 中所有 `PreeditKind::Committed` 前缀按序拼接，再加所绑定 `candidate.text` 的完整预期上屏文本；空前缀时等于 candidate.text，UTF-8 ≤4096 bytes。依据：`core/crates/engine/src/preedit.rs:11-18` 的前缀映射、`core/crates/engine/src/engine.rs:261` 的 `commit=self.composition.committed_text()+text` 与 `core/crates/ffi/src/host.rs:580` 已缓存 preedit。不得解析显示字符串、先选择一次探测前缀或修改 Engine。超过 expected_commit cap 时 anchor=None，完整合法 rank 仍可安装。Provider 续写前缀与独立 continuation UI 保留完整 expected_commit，不是仅剩余 candidate.text；候选 span、stable ID 与 anchor identity 仍全部绑定。

Ranking 成功后 Rust 产生 `RankPrepared`，Swift 据此发送 `OrderInstall`，完成 geometry 和同步 host install，收到 `RankInstalled` 后发布 `OrderPublished`；Rust 只有消费该 ack 后才产生当前锚点的 ContinuationRequest。失败、逻辑超时、容量跳过或 LocalBusy 也必须结束 ranking 阶段，按规则处理 continuation：ranking failure / capacity skip / unavailable / LocalBusy 终态没有待安装 order，以当前已发布 L1 full-span anchor 是否合法决定能否派发 continuation（`LocalBusy` 物理 slot 持续占用的本 cohort 不重试，continuation 同步降级）；只有 prepared 成功 branch 必须先 `OrderPublished` ack 才请求 continuation。`ack` 与 `deliver` 必须区分 `prepared stamp`（`prepared_request_id` + `prepared_publication_revision`）与 `advanced publication stamp`（host 实际发布的 `publication_revision` + `frame_generation`），结果比较始终用 retained registry 原 stamp；publication pending 命令必须用 prepared token 与新 revision 核对，不能以旧 `Frame.commit` replay；新 `frame_generation` 与旧 `LxFrame.generation` 由 host 在同一同步段采样。自动安装后的Space仍调用Rust正常Select和Learner；用户已主动选择A后，迟到的B结果不得覆盖A。成功install须满足publication_revision=prepared_publication_revision+1（checked，不回绕），identity.generation保持原输入代际；OrderPublished携带该advanced revision和实际set_view frame_generation。RankPrepared.identity.request_id是prepared_request_id，arg1是prepared_publication_revision，不能用advanced值再比较旧request stamp。

`continuation_nonce` 只在 Rust 收到并完整校验成功 continuation 结果、确认当前 anchor 仍有效时生成，放入 `ContinuationReady`。不能在 `RankInstalled` 提前生成；ranking 失败/跳过后的合法 L1 anchor 分支同样适用。`ContinuationAccept` / `ContinuationDismiss` 只消费该 nonce；未知、重复、失活、stale、marked-range proof 不完整或 anchor 已被替代的 nonce 一律拒绝，不 retry、不 replay、不二次学习。

`ContinuationAccept` 在 ffi façade 中先消费 nonce，再调用现有 Engine 正常选择恰一次并 owned-copy 实际 Engine commit；必须逐字节精确等于 retained anchor.expected_commit 才产生 `ApplyDecision(mode=continuation)`。该 decision 的 anchor.expected_commit 是已校验的实际 owned Engine commit 副本，唯一 publisher 只提交这个实际 commit + suffix，绝不是 candidate.text + suffix，不发布旧 Frame.commit。Mismatch 时零平台写、不重新选择、不二次学习，不 retry/replay；suffix 不进 Learner。测试覆盖先部分选词、再接受剩余 full-span 续写，以及实际 commit mismatch 的以上零副作用。未知 nonce、重复 nonce、失活、stale 或 proof 不完整均在选择前拒绝。

### 4.2 Track C

C 目标 proof 是已提交的目标 selected UTF-16 range；不能一概写成原始 marked range。Swift 只做有界读取，Rust 保留 segment ownership、范围和 identity proof。`TextEdit` 的真实 Apply 在 G4 实测前 disabled，其他应用 copy-only；未知不自动重试。

真正 `URLSessionDataTask.resume()` 前必须在同一 `@MainActor` 无 await 段执行最后 gate：secure、client、activation、selection、generation、config、preview consent、一次性 permit、Keychain 和 endpoint。只允许 Keychain + Authorization header；URLSession 必须 ephemeral、无 cookie/cache、拒绝 redirect。当前 `CloudAIRequest(model:messages:)` shape 保持不变。`RewriteRequest` effect 只含固定 system、confirmed redacted text、`config_revision`，内部 identity、proof、context、原文和 key 不进网络。旧 CloudAI 旁路必须替换为同一 Scheduler-owned C state，不能增设 Swift Scheduler/C state。

## 5. AI FFI：旧 ABI 不变，新 ABI 完整定义

### 5.1 旧 ABI 与三个入口

`core/crates/ffi/src/abi.rs` 的 `LX_ABI_VERSION=1`、现有 9 个 `LxStatus`、`LxBytes` size 16/align 8、`LxCandidate` size 32、旧 `LxFrame` size 112、`LxHostConfig` size 48、旧 header 和旧 symbols 均保持不变。尤其旧 `LxFrame` 没有 `frame_generation`，不得添加。

新 AI header 独立为 `core/crates/ffi/include/lingxi_track_b_ai.h`，由独立 `core/crates/ffi/cbindgen-ai.toml` 生成；旧 `cbindgen.toml`、旧头文件和旧 modulemap 声明不能重复改写。唯一入口：

```c
/* 新 header include 既有 lingxi_track_a.h，复用其 struct lx_host / LxBytes / LxStatus */
LxStatus lx_host_ai_process(
    struct lx_host *host, const struct LxAiEvent *event, const struct LxAiBatch **out_batch);
LxStatus lx_host_ai_deliver(
    struct lx_host *host, const struct LxAiResult *result, uint64_t now_ms, const struct LxAiBatch **out_batch);
LxStatus lx_host_ai_snapshot(
    struct lx_host *host, const struct LxAiBatch **out_batch);
```

新 Rust export `lx_host_ai_deliver` 参数同序为 host、result、`now_ms: u64`、out_batch；不把时间塞入 192-byte LxAiResult，不改变旧 ABI。Swift deliver 必须传宿主物理结果回调时刻的单调 now_ms，禁止沿用上个 event 的 time；runtime 在结果发布校验前用该时刻检查 request/cohort deadline，即使 Result 先于 Timer 到达或 Timer 延迟，到期结果也拒绝发布（物理 slot 仍按 return 释放）。process 时间仍只取 event.now_ms；snapshot 不推进时间。

三函数复用现有 `ffi_guard` 和 panic containment；`out_batch` 本身是 NULL 时返回 InvalidArgument，只有 caller 提供有效可写 out 指针时才先写 `*out_batch = NULL`。成功返回 Ok 与本次 borrowed batch，失败不得重新暴露旧借用。batch 及其嵌套 effects/payload 的寿命自返回起至下一次任何同 host 调用开始为止，包含旧 Track A process/query_slice/set_view/persist/maintain、三个 AI 入口、失败调用及 destroy。所有入口统一使上一 AI 借用失效，不改变旧 ABI/已有 Track A 借用规则。Swift 在返回的同步 closure 内完成 owned copy；跨 await 或下一次同 host 调用前不可保留 borrowed pointer。返回区由 host owned store 持有至该失效点。

### 5.2 Native `repr(C)` layout

Native 结构不是 little-endian wire。所有 `size/version/flags/reserved/_pad` 检查严格执行；输入 pointer 与 `len` 的有效性由调用者保证，Rust unsafe 契约要求 caller 提供仍存活且可读/可写的完整结构和聚合区，Rust 仍做 NULL、溢出、size、上限和指针关系检查。

```c
struct LxAiIdentity {                 // size 120, align 8
    uint64_t session_id;              // 0
    uint64_t generation;              // 8
    uint64_t request_id;              // 16
    uint64_t cohort_id;               // 24
    uint64_t client_token;            // 32
    uint64_t activation_token;        // 40
    uint64_t input_epoch;             // 48
    uint64_t composition_revision;    // 56
    uint64_t context_revision;        // 64
    uint64_t candidate_revision;      // 72
    uint64_t publication_revision;    // 80
    uint64_t anchor_revision;         // 88
    uint64_t frame_generation;        // 96
    uint64_t transaction_id;          // 104
    uint64_t apply_nonce;             // 112
};

struct LxAiEvent {                    // size 176, align 8
    uint32_t size;                    // 0
    uint32_t version;                 // 4, schema ABI version = 1
    LxAiIdentity identity;            // 8..128
    uint32_t kind;                    // 128
    uint32_t flags;                   // 132
    uint64_t now_ms;                  // 136, injected monotonic time
    LxBytes payload;                  // 144..160
    uint64_t reserved0;               // 160, must be 0
    uint64_t reserved1;               // 168, must be 0
};

struct LxAiResult {                   // size 192, align 8
    uint32_t size;                    // 0
    uint32_t version;                 // 4, = 1
    LxAiIdentity identity;            // 8..128
    uint32_t status;                  // 128: 0 Success, 1 Failure, 2 Cancelled
    uint32_t kind;                    // 132: 1 Rank, 2 Continuation, 3 Rewrite
    uint64_t error_code;              // 136, local diagnostic only
    LxBytes payload;                  // 144..160
    LxBytes proof;                    // 160..176, must be empty
    uint64_t reserved0;               // 176, must be 0
    uint64_t reserved1;               // 184, must be 0
};

struct LxAiEffect {                   // size 160, align 8
    uint32_t size;                    // 0
    uint32_t version;                 // 4, = 1
    LxAiIdentity identity;            // 8..128
    uint32_t kind;                    // 128
    uint32_t arg0;                    // 132
    uint64_t arg1;                    // 136
    LxBytes payload;                  // 144..160
};

struct LxAiBatch {                    // size 152, align 8
    uint32_t size;                    // 0
    uint32_t version;                 // 4, = 1
    LxAiIdentity identity;            // 8..128
    uint32_t effect_count;            // 128, <= 16
    uint32_t reserved0;               // 132, must be 0
    LxBytes effects;                  // 136..152, repr(C) LxAiEffect array
};
```

`nativeBatch.effects` 是 native `repr(C)` 的 `LxAiEffect[effect_count]`,不是 LE wire;`effects.len == effect_count * 160` 必须精确,`effect_count == 0` 时 `ptr == NULL && len == 0`,所有 effect pad/reserved 为零。Native input payload、result payload、effect payload 和 batch aggregate 分别受 input 1 MiB、result 64 KiB、effect 1 MiB、batch 2 MiB/16 effects 限制;NULL+非零 len、非 NULL+零 len 的关系按字段契约拒绝。Rust 返回区由 host owned store 持有至下一次任何同 host 调用开始。

Provider envelope 的 identity 必须与本地 retained registry stamp 完全匹配；内部 identity、client token、proof 和 nonce 不发送网络。Provider 不能证明 ownership，所以 `LxAiResult.proof` 必须始终为空；proof 只由 runtime 本地保留和验证。结果 status/kind 使用上表数值，未知值拒绝。

### 5.3 Wire 基础

每个 payload 最外层第一个字段都是 `u32 schema = 1`；嵌套 record 不重复 schema，按列出的字段顺序串联。Wire 使用 little-endian `u8/u32/u64`；`str` 是 `u32 byte_len + UTF-8 bytes + (4-byte_len%4)%4 个零字节`；`vec<T>` 是 `u32 count + 逐项 T`；`Option<T>` 是 absent `u8=0` 或 present `u8=1 + T`，absent 只结束该字段，继续解码后续字段，不能跟随伪造的 T。bool 只接受 0/1。除字符串自己的 padding 外没有对齐填充，包含 u8/Option 的 record、vec 和总 payload 不要求 4 对齐。decoder 必须全消费、拒绝 trailing、未知/reserved tag、非法 UTF-8、非零字符串 padding、整数溢出、超过分项/总量上限、count 溢出、pointer/length 不一致及所有未知 enum 数值。Native LxBytes 与 wire 解析完全分离；不使用 LEB128、压缩或 CRC。

### 5.4 完整 wire 记录表

每条记录列出 wire 字段、类型、必填/可选 与上下界;`schema` 仅出现在最外层 payload。所有 ID 为 u64；由分配器生成的 ID 单调非 0，字段明确可缺省时才允许 0；`Utf16Span` 用 UTF-16 code unit 坐标,不与 `key_span` 混用。`key_span == phonetic_len` 是 `FullSpanAnchor` 必须满足的硬约束,缺一即拒绝。内部领域类型 `CandidateItem.key_span` 与 `CandidateItem.base_rank` 保持 u16 表达;wire `Candidate.key_span` / `base_index` 是 u32；key_span 转内部 u16 必须 checked、溢出拒绝，不饱和截断。rank 集合内 base_rank ≤511；N>512 的独立 anchor.base_index 仍是 L1 u32 index，不把它强转为 u16 base_rank；本切片不引入也不扩大现有 public 类型签名。

```text
Utf16Span = {
  location: u64,         // UTF-16 code unit offset
  length: u64,           // UTF-16 code unit length
}

ContextSegment = {
  segment_id: u64,
  text: str,             // UTF-8, total context ≤ 4096 bytes
}

ContextRecord = {
  segments: vec<ContextSegment>,   // count ≤ 64, total bytes ≤ 4096
}

Candidate = {
  stable_id: u64,        // ffi lazily allocated, monotonic, non-zero
  base_index: u32,       // L1 base index; not used as AI key
  key_span: u32,         // phonetic coverage (wire); never UTF-16
  kind: u32,             // CandidateKind enum (see §5.5)
  text: str,             // UTF-8, ≤ 1024 bytes
}

FullSpanAnchor = {
  candidate: Candidate,          // full-span selected candidate
  phonetic_len: u32,             // must equal candidate.key_span
  marked_range: Utf16Span,       // current owned composition range
  expected_preedit: str,         // UTF-8, ≤ 4096 bytes
  expected_commit: str,          // committed preedit prefix + candidate.text, UTF-8 ≤ 4096 bytes
}

FullSnapshot = {
  phonetic: str,                 // UTF-8, ≤ 4096 bytes
  candidates: vec<Candidate>,    // count ≤ 512
  anchor: Option<FullSpanAnchor>,
}

CandidateOrder = {
  ids: vec<u64>,                 // complete permutation of stable IDs
  anchor: Option<FullSpanAnchor>,// new preferred and full-span; None allowed when no legal anchor exists, does not block rank
}

CommitProof = {                  // 本地自产 registry 验证，文本 hash 不能证明 ownership
  segment_id: u64,
  source: u32,                   // 1 = OwnCommit (Source enum, §5.5)
  range: Utf16Span,              // full segment range in UTF-16
  original: str,                 // UTF-8 substring of the segment at expected_replacement_range
                                //   (not the full segment); local ≤ 4096 bytes, UTF-16 ≤ 4000 code units
  expected_replacement_range: Utf16Span, // sub-range inside `range`; target.original
                                //   must equal the substring of the segment at this sub-range
}

CPreviewTarget = {
  original: str,                 // UTF-8, ≤ 4096; UTF-16 ≤ 4000
  redacted: str,                 // UTF-8, ≤ 4096; UTF-16 ≤ 4000
  selected_range: Utf16Span,     // proof covers this range
  proof: Option<CommitProof>,    // absent allowed → copy-only mode
  config_revision: u64,
  confirm_nonce: u64,            // one-shot confirm authorization
}

InstallReceipt = {
  prepared_request_id: u64,
  publication_revision: u64,
  frame_generation: u64,         // after atomic order/view install, old LxFrame.generation
}
// Successful automatic OrderInstall atomically fixes the host view tuple to (0,0).
// The same-segment follow-up old set_view uses start=0/highlight=0 and this generation.

RankProviderRequest = {
  snapshot: FullSnapshot,
  context: ContextRecord,
}

ContinuationProviderRequest = {
  anchor: FullSpanAnchor,
  context: ContextRecord,
}

RewriteSend = {                  // local wire only; must NOT be serialized as Wokey body
                                //   (only model + messages reach the network)
  system: str,                   // fixed per product spec natural-rewrite goal
  redacted: str,                 // UTF-8, ≤ 4096; UTF-16 ≤ 4000
  config_revision: u64,
}

ContinuationRecord = {
  anchor: FullSpanAnchor,
  suffix: str,                   // UTF-8, ≤ 4096
  continuation_nonce: u64,       // bound to anchor at Rust generation; unique Accept/Close
}

RewritePreviewResult = {
  result: str,                   // UTF-8, ≤ 4096; UTF-16 ≤ 4000
  result_revision: u64,
  apply_nonce: u64,              // generated only after successful preview
  apply_mode: u32,               // 1 = ownedApply, 2 = CopyOnly （RewriteApplyMode enum, §5.5）
}

ApplyPermit = {
  result: str,                   // UTF-8, ≤ 4096; UTF-16 ≤ 4000
  selected_range: Utf16Span,
  proof: Option<CommitProof>,
  result_revision: u64,
  apply_nonce: u64,              // must match RewritePreviewResult.apply_nonce
  apply_mode: u32,               // 1 = ownedApply, 2 = CopyOnly
}

ContinuationApply = {
  anchor: FullSpanAnchor,        // expected_commit = 已owned-copy且精确核对的实际Engine commit
  suffix: str,
  continuation_nonce: u64,       // must match ContinuationAccept nonce
}

CancelRecord   = { reason: u32 } // CancelKind enum (§5.5)
BusyRecord    = { reason: u32 } // Reason enum (§5.5)
UnavailableRecord = { reason: u32 }
StaleRecord   = { reason: u32 }

EmptyPayload  = {}               // record 本身无字段；外层仍有 schema=1
                                // 仅 HideContinuation 使用；其他 effect/result 依各自 record
```

Full snapshot 的候选表最多 512 条且必须真实完整；phonetic ≤4096 bytes；context ≤4096 bytes、最多 64 segments。CandidateOrder 必须包含完整 stable ID 列表；只有新首选是合法 full-span 且 expected_commit ≤4096 bytes 时才附 anchor（内含 marked-range proof），否则 anchor=None，排序仍可安装但不请求续写；不含完整集合时不能称为 order。任一全表字段/encoded input/预算超限（即使 count≤512）均以 snapshot=None 整体跳过 ranking，不裁剪全表；continuation 只能使用独立 checked 的合法 L1 full-span anchor（包括 expected_commit cap）。Continuation suffix ≤4096 UTF-8 bytes。C 的 `original`、`redacted`、`result` 各自 ≤4096 UTF-8 bytes 且 ≤4000 UTF-16 code units。

本地 proof 至少包含 `segment_id`、source ownership（`source=1 OwnCommit`）、`Utf16Span { location:u64, length:u64 }`、original text、expected replacement range、session/activation/client identity、generation、transaction id 和一次性 nonce。`CommitProof.range` 是 caller-owned 完整 segment 的 UTF-16 范围；`expected_replacement_range` 是该 segment 内的目标子范围；`target.original` 必须匹配该 segment 在 `expected_replacement_range` 处的子串，而非整段；这条规则同时禁止把 `key_span` 当作 UTF-16 坐标。普通 L1/continuation 上屏长度超过 4096 UTF-8 / 4000 UTF-16 时，灵犀仍正常提交/学习恰一次，但不保留可改写 proof/context（自动降级为 copy-only）；这一 cap 不得把已准备写入误判为失败，也不允许二次重试。

### 5.5 通用枚举数值表

所有 enum 数值固定，未列出的数值在 decoder 阶段直接拒绝，不视为 0、不自动回退、不重试。本版不定义任何 flags 位，所有 native flags 一律为 0；`reserved` 字段必须为 0；任何未知 / 保留位一旦出现即拒。Identity generation / request / token 计数器 0 仅在事件/字段明确规定为「absent」时合法；其他情况视为非法，溢出立即使 AI runtime 失效而不回绕。

| 枚举 | 数值 | 名称 | 用途 |
|---|---:|---|---|
| `NavKind` | 1 | Keyboard | 用户键盘导航 |
|  | 2 | Mouse | 鼠标选择 |
|  | 3 | Accessibility | 辅助功能路径 |
| `KeyMutationKind` | 1 | PhoneticMutation | 拼音键面变化 |
|  | 2 | SeparatorMutation | 分隔符变化 |
|  | 3 | OtherMutation | 其它键面变化 |
| `TimerKind` | 1 | Debounce | B 防抖唤醒 |
|  | 2 | RankDeadline | rank 逻辑 deadline |
|  | 3 | ContDeadline | continuation 逻辑 deadline |
|  | 4 | CDeadline | C 逻辑 deadline |
| `CancelKind` | 1 | Generation | 输入代际变化 |
|  | 2 | User | 用户主动取消 |
|  | 3 | Deadline | 逻辑 timeout |
|  | 4 | Deactivate | 宿主失活 |
|  | 5 | Secure | 安全态变化 |
|  | 6 | Config | 配置变化 |
| `Reason` | 1 | Stale | 结果过期 |
|  | 2 | Dismiss | 用户关闭 |
|  | 3 | Reset | 整体重置 |
|  | 4 | Deactivate | 宿主失活 |
|  | 5 | Secure | 安全态 |
|  | 6 | Config | 配置变化 |
|  | 7 | InvalidProof | proof 缺失或不合法 |
|  | 8 | ProviderFailure | Provider 错误 |
|  | 9 | Capacity | 容量跳过 |
|  | 10 | Busy | LocalBusy（未占 slot） |
|  | 11 | Unavailable | 本地能力不可用 |
|  | 12 | PublicationFailed | publication ack 缺失或版本不符 |
| `CandidateKind` | 1 | Sentence | 句级候选 |
|  | 2 | Word | 词级候选 |
|  | 3 | Char | 字级候选 |
|  | 4 | Raw | 直送候选 |
|  | 5 | Completion | L1 拼音补全候选；不是 AI Continuation |
| `CommitKind` (L1Commit) | 1 | OwnCommit | 宿主自有提交 |
|  | 2 | ContinuationPublication | continuation 上屏 |
|  | 3 | CPublication | C 写回 |
| `CommitOutcome` | 0 | Success | 平台 outcome 成功 |
|  | 1 | Failure | 平台 outcome 失败 |
|  | 2 | Unknown | 平台 outcome 未知 |
| `OrderIntent` (RewriteApply) | 1 | Apply | 显式改写 Apply |
|  | 2 | Copy | 复制回执 |
| `RewriteApplyMode` | 1 | OwnedApply | 灵犀自产且平台验证门通过时可写回 |
|  | 2 | CopyOnly | 仅复制 |
| `PublicationMode` | 1 | Continuation | 已owned且等于anchor.expected_commit的实际Engine commit+suffix 上屏 decision |
|  | 2 | Rewrite | C ApplyPermit decision |
| `CloudPolicy` (ConfigChanged) | 0 | Disabled | 不允许 |
|  | 1 | MockOnly | 仅 mock |
|  | 2 | Cloud | 用户授权的正式云端（2026-10-13 修订，见 §13） |
| `Source` (CommitProof) | 1 | OwnCommit | 灵犀自产 |
| `DropReason` (StaleDropped) | 1..12 | 复用 `Reason` 数值 |  |

### 5.6 Provider Result schema

`LxAiResult.status` 与 `kind` 字段数值固定:`status 0 Success / 1 Failure / 2 Cancelled`;`kind 1 Rank / 2 Continuation / 3 Rewrite`。`LxAiResult.proof` 必须为空(`NULL + len=0`)。identity、kind 必须匹配 retained registry 的原 request stamp；schema/status/error_code 按下述结果规则验证，而非要求失败结果等于请求预先未知的状态。Success 要求 error_code=0；Failure 仅接受 1..5；Cancelled 要求 error_code=6。payload 的同名 error_code 必须与 native header 相等。internal identity / client token / proof / nonce / 上下文 / 原文 / key 任何字段不得由网络结果回填。

```text
SuccessRank = {                       // status = 0, kind = 1
  schema: u32 = 1,
  order: vec<u64>,                    // legal stable IDs 的完整排列；缺失、重复、外来ID拒绝，合法换序正是ranking
}

SuccessContinuation = {              // status = 0, kind = 2
  schema: u32 = 1,
  suffix: str,                        // 不与 anchor 重复前缀；超容/非法 UTF-8 拒绝
}

SuccessRewrite = {                    // status = 0, kind = 3
  schema: u32 = 1,
  result: str,                        // UTF-8 ≤ 4096；UTF-16 ≤ 4000
}

Failure = {                           // status = 1
  schema: u32 = 1,
  error_code: u64,                    // 必须为 §5.7 中合法数值
}

Cancelled = {                         // status = 2
  schema: u32 = 1,
  error_code: u64,                    // ErrorCode 6 (Cancelled)
}
```

TimedOut 是逻辑事件,不通过物理 `LxAiResult` 返回;物理 Task 被取消时 host 仍按外部 `status = 2 Cancelled` 走 `Cancelled`。旧 ProviderStatus 和其既有处理不改；新 TrackBCProviderResult 使用独立三值物理 status，不把旧 TimedOut 映射为物理 Cancelled。逻辑 deadline 到期只使 registry 中相应 request 进入 stale / timed-out 并由 runtime 终态化;物理 single-FM slot 由 `processProvider` actor 的独立 ticket 控制,只在正常 return 或已 cancelled request 的物理 return 时释放,host 销毁只撤销 callback 并请求 cancel，不能提前 release；actor 仍待该 Task 物理 return 才 release，且不得向已销毁 handle 投递。`LocalBusy` 表示该 cohort 自始未占到本地 slot,runtime 直接以 `Failure { error_code = 2 }` 终结当前 request 的 registry 项,不再为该 cohort 派生新请求;同 cohort 的 continuation 也会随之降级。`Stale` 与未知 nonce 拒绝时返回 `StaleResult` / `StaleDropped`,不谎报为 `LocalBusy`。

### 5.7 ErrorCode 表

`LxAiResult.error_code` 与本地 diagnostic 字段共用下表数值。逻辑 timeout 不通过 Result 物理返回（见 §5.6），因此 `7 Timeout` 仅在 diagnostic log / 内部错误路径使用。

| 数值 | 名称 | 含义 |
|---:|---|---|
| 0 | None | 成功 / 无错误 |
| 1 | ProviderFailure | Provider 主动失败 |
| 2 | LocalBusy | 未占到本地 FM slot |
| 3 | LocalUnavailable | 本地能力不可用，fallback L1 |
| 4 | Transport | 网络/传输层错误 |
| 5 | GateRejected | 最终 gate 拒绝（secure / client / 权限 / preview consent / 一次性 permit / key 缺失 / endpoint） |
| 6 | Cancelled | 物理 Task 被取消 |
| 7 | Timeout | 逻辑 deadline（仅 diagnostic） |

## 6. Event tags：数值、权限和字段

`LxAiEvent` 没有 `arg0/arg1`；每个 event 只有 native header 的 `kind/flags/now_ms/payload`。每个 payload 首字段均为 `schema=1`。本版所有 flags 必须为 0；未定义 kind、reserved bits、无权限 caller 或 wire 字段不全均拒绝。所有未知/保留 tag 拒绝，不当作 Noop 或 retry。

| tag | 名称 | payload（schema=1 后） | caller 与权限 |
|---:|---|---|---|
| 1 | `KeyInput` | `key:u32`（KeyMutationKind）、`metadata_generation:u64`（须等于header.generation） | Host serial；L1已处理后仅O(1)失效/wake，不带snapshot |
| 2 | `Delete` | `count:u32`（1..4096个逻辑删除动作，非UTF-16跨度） | Host serial；L1已处理后的O(1)失效通知，不按count循环执行删除 |
| 3 | `L1Commit` | `kind:u32`（1 OwnCommit、2 ContinuationPublication、3 CPublication）、`outcome:u32`（0 Success、1 Failure、2 Unknown）、`segment_id:u64`、`proof:Option<CommitProof>` | Host publisher；只有前置的真实 platform outcome 才可 Success，Rust 预测不可伪造成功 |
| 4 | `UserNavigate` | `display_index:u32`、`stable_id:Option<u64>`、`navigation_kind:u32` | Host；`display_index` 是实际选择路径，缺 rank ID 时 `stable_id = None`；必须映射到当前 visible order 的真实用户动作 |
| 5 | `CandidateChanged` | `candidate_revision:u64`、`total_count:u32`、`snapshot:Option<FullSnapshot>`、`anchor:Option<FullSpanAnchor>` | host timer wake 后；不在 key sync path 构造；`snapshot=Some` 仅允许真实完整 `total_count≤512` 且全部字段/encoded input/预算满足；`snapshot=None` 允许任意真实 total_count（包括≤512），整体 rank 容量 skip、保留 L1 全表分页、无裁剪；独立 checked 的 `anchor`（含 expected_commit）合法则可 cont，否则 None |
| 6 | `ContextChanged` | `context_revision:u64`、`context:ContextRecord` | Host bounded context provider；≤4096/64 |
| 7 | `Timer` | `timer_kind:u32`、`deadline_ms:u64`、`timer_token:u64` | Swift Timer；只接受已注册 token 和绝对注入时间 |
| 8 | `OrderInstall` | `order:CandidateOrder`、`prepared_request_id:u64`、`prepared_publication_revision:u64` | Host/Swift selection gate；完整排列、prepared token 必须来自本 runtime；不是 Provider result |
| 9 | `Activate` | `activation_token:u64`、`client_token:u64`、`session_id:u64` | host lifecycle；建立本地 registry |
| 10 | `Deactivate` | `activation_token:u64`、`reason:u32` | host lifecycle；立即撤销 callbacks/timers/requests |
| 11 | `SecureChanged` | `secure:u8` | host security observer；secure=true 清敏感 state、禁止 AI/network |
| 12 | `ConfigChanged` | `config_revision:u64`、`provider_capability_revision:u64`、`local_enabled:u8`、`continuation_enabled:u8`、`cloud_policy:u32` | host config；使旧 config/C preview 失效；`cloud_policy` 复用 §5.5（0 Disabled / 1 MockOnly；本切片不允许正式云） |
| 13 | `Cancel` | `request_id:u64`、`cancel_kind:u32` | scheduler/host；只能取消 retained request，不重试 |
| 14 | `RewritePreview` | `CPreviewTarget` | MainActor预览；输入confirm_nonce须为0，由Rust分配transaction/confirm_nonce并返回预览effect，不授权发送 |
| 15 | `RewriteConfirm` | `transaction_id:u64`、`confirm_nonce:u64`、`confirmed_redacted:str`、`config_revision:u64` | 用户确认；本字段为一次 send 独立授权消费凭证；payload 必须与展示的脱敏 bytes 精确相等；成功预览后才生成新的 `apply_nonce`，`confirm_nonce` 与 `apply_nonce` 不共用 |
| 16 | `RewriteApply` | `transaction_id:u64`、`apply_nonce:u64`、`result_revision:u64`、`intent:u32` | 用户显式 Apply/复制回执；`intent:u32` 复用 §5.5 OrderIntent（1 Apply、2 Copy）；一次性、不可自动重试；本身不是平台 outcome |
| 17 | `ContinuationAccept` | `continuation_nonce:u64`、`anchor:FullSpanAnchor`、`suffix:str` | 独立 Accept 控件；不由 Space/数字/Enter/Tab 触发 |
| 18 | `ContinuationDismiss` | `continuation_nonce:u64` | 独立 Close/失焦；清除显示，不产生 commit |
| 19 | `Reset` | `reason:u32` | host serial；清 AI 临时状态，保留 L1 reset 语义 |
| 20 | `OrderPublished` | `prepared_request_id:u64`、`publication_revision:u64`、`frame_generation:u64`、`geometry_revision:u64` | Swift MainActor publish-complete ack；只有匹配已安装 order 才允许，ack 后才发 continuation |

`L1Commit` 的 outcome/proof 是实际平台回执。复制操作不是文档上屏，不发送 L1Commit。Success且proof=None（超容或平台范围未知）仍是正常提交，但不创建可改写ownership；Failure/Unknown清相应proof，不重放。Rewrite/Continuation的receipt须带已消费transaction/nonce的header stamp匹配本地pending publication，不把prepared commit当作已上屏自产证明。`OrderInstall` 和 `OrderPublished` 共同覆盖 host 安装、geometry 发布、frame 发布和 ack 的可调用路径；没有 duplicate no-op/retry 入口。

## 7. Effect tags：数值、参数和字段

`LxAiEffect` 的字段顺序固定为 `size/version/identity/kind/arg0/arg1/payload`。每个 effect payload 首字段 `schema=1`；表中的“0”是必须为零的保留值。`RankWake` 的 `arg0` 是 TimerKind：`1=B debounce`、`2=rank deadline`、`3=continuation deadline`、`4=C deadline`；`arg1` 是绝对注入 deadline 毫秒。

| tag | 名称 | arg0 | arg1 | payload | 必填/保留 |
|---:|---|---|---|---|---|
| 1 | `RankWake` | TimerKind 1..4 | absolute deadline ms | `timer_token:u64` | token 必填；其余无保留字节 |
| 2 | `RankRequest` | `track:u32`（B=2） | `request_id:u64` | `RankProviderRequest` | registry 必须已有；payload 为完整snapshot+context，不是anchor-only |
| 3 | `RankPrepared` | `order_count:u32` | `publication_revision:u64`（prepared） | `CandidateOrder` | count等于ids.len；anchor允许None；full-span proof内嵌anchor；未安装前不派发cont |
| 4 | `RankInstalled` | `order_count:u32` | `publication_revision:u64` | `InstallReceipt` | host 同步安装成功 receipt；payload 不可为空 |
| 5 | `ContinuationRequest` | `track:u32`（B=2） | `request_id:u64` | `ContinuationProviderRequest` | 成功ranking须OrderPublished ack；失败/跳过分支直接用已发布L1anchor；无排序payload |
| 6 | `ContinuationReady` | `text_bytes:u32` | `anchor_revision:u64` | `ContinuationRecord` | suffix≤4096；独立显示，不能进入 candidates |
| 7 | `HideContinuation` | `reason:u32` | `anchor_revision:u64` | empty schema payload | reason 必填；payload 之外为零 |
| 8 | `CancelRequest` | `cancel_kind:u32` | `request_id:u64` | `CancelRecord` | 只取消 registry request；不产生 retry |
| 9 | `LocalBusy` | `slot:u32`（FM=1） | `request_id:u64` | `BusyRecord` | 逻辑 timeout 不释放 slot；仅物理 return release |
| 10 | `LocalUnavailable` | `provider:u32`（FM=1） | `capability_revision:u64` | `UnavailableRecord`（reason=11） | fallback L1，不转cloud |
| 11 | `StaleDropped` | `drop_reason:u32` | `request_id:u64` | `StaleRecord` | 诊断 only；无 UI/学习/新请求副作用 |
| 12 | `RewritePreview` | `0` | `transaction_id:u64` | `CPreviewTarget` | 本地预览含本地proof，不发送网络；config_revision/confirm_nonce均u64，不截u32 |
| 13 | `RewriteResult` | `0`（必须为 0） | `transaction_id:u64` | `RewritePreviewResult`（`result/result_revision/apply_nonce/apply_mode`） | `apply_nonce` 仅在成功预览后生成；不隐含 Apply 权限 |
| 14 | `ApplyDecision` | `PublicationMode`（continuation=1、rewrite=2） | consumed nonce:u64 | typed union：mode=1→ContinuationApply，mode=2→ApplyPermit | arg1须等于payload对应continuation_nonce/apply_nonce；RewriteApplyMode为另一枚举；不隐含平台成功 |
| 15 | `RewriteRequest` | `0`（必须为 0） | `transaction_id:u64` | `RewriteSend`（`system/redacted/config_revision`） | 唯一显式 C 发送 effect；不携带 identity/proof/context/原文/key；`system` 固定为产品 spec 自然改写目标 |

所有未使用 arg/payload 字段必须按表为零或 empty；unknown/reserved tag reject。Provider result 不生成 Event，而由唯一 `lx_host_ai_deliver` 解析为 runtime transition。Swift 不得自行产生 `RewriteRequest`、RankRequest 或第二套 timer 状态。

## 8. Provider、slot 和结果校验

Result `status` 数值固定为 `Success=0`、`Failure=1`、`Cancelled=2`；`kind` 固定 `Rank=1`、`Continuation=2`、`Rewrite=3`。Result proof 永远为空。Provider envelope 必须逐字段匹配 registry 中 retained request 的原 stamp；identity 不得由网络结果回填。内部 identity 只留本地。

逻辑 deadline 到期只使 request 进入 timed-out/stale 状态，不释放本地 single FM slot；只有正常 return 或已取消 request 的物理 return 才释放。迟到物理 return 可以释放一个仍被其占用的 slot,但永远不能发布结果。Failure/Cancelled 的物理 return 同样遵循 registry,一次消费后终态不可复活。

普通输入的 B Provider 只允许本地 Apple FM；不可用/失败即 L1 fallback。C 只有用户确认后才允许 Wokey。Swift 最后 URLSession gate 必须在 `MainActor` 同段 `resume` 前完成，Key 只经 Keychain 读出后写 Authorization，不进 Rust、body、query、日志或报告。Wokey 服务端隐私尚未形成根约束兼容证据，不能宣称正式 C 可交付。

## 9. G0 容量、延迟、质量和资源预算

以下是待批准提案，不能写成实测通过：

| 项目 | G0 值 |
|---|---:|
| B debounce | 100ms |
| rank deadline | 750ms |
| continuation deadline | 750ms |
| 一个 cohort 总期限 | 1600ms |
| C deadline | 30000ms |
| input payload | 1MiB |
| result payload | 64KiB |
| effect payload | 1MiB |
| batch | 2MiB，最多16 effects |
| Rust AI 增量 owned memory | 8MiB |
| Swift AI 增量 owned memory | 8MiB |
| host AI-on 相对 AI-off 增量 p99 | ≤1ms |

B debounce从当前generation最后一次合格输入metadata的now_ms起100ms；该generation/cohort总deadline为该时刻+1600ms。rank/cont各自从逻辑派发时计750ms，其有效deadline取自身deadline与cohort总deadline的较小者，已到期不派发。C 30000ms从确认后的逻辑派发时计，不把用户读预览的时间当timeout。当前generation任何失效即撤销原cohort，用户navigation的新generation只可cont、同组成不再rank。now_ms须单调；process取event.now_ms，deliver取宿主物理回调时刻的独立now_ms，snapshot不推进时间。deliver发布前检查有效deadline：Result先于Timer或Timer延迟时的到期结果均拒绝发布，不能复用上个事件time；测试必须覆盖这两种竞态。倒退/过早/未知token/重复Timer拒绝，checked加法溢出禁用该AI请求而不影响L1。Swift只能按RankWake设置/撤销平台Timer，不能自己决定二次debounce或retry。

AI 预算与 Engine 5ms、既有导航 baseline 分开记账。功耗只冻结 structural cap：每 cohort 最多一个 rank 和一个 continuation、一个本地 FM task、一次显式 C request、无自动 retry；不把 runtime cap 写成 Watts/W·h 测量。30 条原创 quality cases 必须在首次测量前冻结；Top1 不低于同 case L1 baseline；Continuation 逐 case 按预定义 criteria 至少 27/30，且无重复 PII。FM unavailable 属 fallback，不算 quality pass。

## 10. 验收门与不得声称

G0 审阅必须逐项确认：旧 Track A ABI 未变；`ai::Scheduler` 是唯一调度点；A path 是 O(1) metadata；full snapshot 在 wake 后有界构造；完整 order 能映射到 Rust 真正 Select；成功ranking经OrderInstall/RankInstalled/OrderPublished才发continuation，失败/跳过用已发布合法L1anchor；AI install 不 replay commit/学习；Continuation 只能独立 Accept；C proof 是真实自产 selected range；Result proof 为空；FM slot 只由 physical return 释放；无云 fallback；网络最后 gate 和 key 约束有效；所有预算仍标提案。

`.local` / SDD 证据路径不要求强制 tracked；tracked 报告只能汇总计数、版本和路径，不含用户文本、真实 key 或用户数据。未来实施必须按任务注册测试、真实 RED、同命令 GREEN，不能以 filtered 0 tests 或历史 release build 冒充通过。

本文件不能声称代码已实现、真实 FM/Wokey/IMK 已通过、质量或性能预算已通过、任意应用可写回、G4 TextEdit Apply 已启用、生产安装/切输入源/main checkpoint 已完成。未解决的供应商隐私兼容、真实平台范围和人工交付门禁仍是后续阻塞项。

## 11. 领域与 Swift 跨任务共享契约

### 11.1 Rust：保留旧接缝，明确新增映射

旧 SchedulerEffect 的既有变体、AiRuntime::schedule_candidate_ranking 和旧 deliver/voice/correction 接缝继续工作；新增 `SchedulerEffect::TrackBC(TrackBCEffect)`，不将已有 CandidateReordered 当作安装成功。TrackBCEvent 的20个变体逐一对应§6，每个payload字段按同节及§5.4 typed record定义；共同包含 identity 和 host注入时间。TrackBCEffect 的15个变体逐一对应§7，持有identity、表中typed arg/payload。`ai_wire::encode_track_bc_effect`做显式15分支映射，未知值拒绝，计数/重复字段一致性按表验证。

新增方法固定为：

```rust
AiRuntime::process_track_bc(&mut self, event: TrackBCEvent, now_ms: u64) -> Vec<SchedulerEffect>
AiRuntime::deliver_track_bc(&mut self, result: TrackBCProviderResult, now_ms: u64) -> Vec<SchedulerEffect>
```

TrackBCProviderResult含retained identity、物理status、kind、error_code、§5.6对应owned输出。TrackBC状态属于既有runtime/Scheduler；request/transaction/confirmation/continuation nonce均由该runtime分配。配置修订与Timer token均u64非0。非请求事件未关联request/cohort时其identity.request_id/cohort_id=0；非C事件未关联transaction/apply时其transaction_id/apply_nonce=0；无合法anchor时anchor_revision=0；其他字段在Activate建立后来自当前host/runtime identity，不由Provider编造。Activate初始化时未建立的composition/context/candidate/publication/anchor/frame revision可以0。针对retained request的Result与Cancel/Timer必须匹配原stamp；OrderInstall匹配prepared stamp，OrderPublished匹配pending安装与advanced frame/publication，而非逐字段要求新publication等于旧request。

所有 wire CandidateKind 1..5 到旧 Track A Kind 0..4 显式映射，不能直接cast。`CandidateChanged.snapshot=Some`时count精确等于真实完整candidates.len且≤512，每字段cap与encoded input/预算均满足；phonetic_len按规范化拼音按键字节数计算，candidate.key_span同单位；其外层anchor须与snapshot.anchor相同，避免双锚歧义。snapshot=None允许任意真实total_count（包括≤512），由ffi wake构建前全表容量/预算检查产生，整体rank skip而非部分解码/裁剪；anchor含expected_commit独立checked，合法则可cont、非法则None。domain/Scheduler/ffi/Swift codec测试均包含100候选中一条非锚text=1025 bytes但独立anchor合法，以及invalid anchor→None；另覆盖count513、phonetic/encoded input超限。proof的identity/nonce来自本地registry与envelope，不重复序列化进CommitProof，不接受仅caller声明OwnCommit或文本hash作为充分证明。已有 Cursor{line,column} 不充当 NSRange。

### 11.2 Swift owned DTO 与 native mirror

native结构只从新header经既有CLingxiTrackA module导入，不手工用Swift struct模拟C布局。Native `MemoryLayout.size/stride/alignment` 和字段偏移测试按§5.2逐字段列出的数值；C编译期assert与Rust offset_of测试三方对应。全部结构只支持当前arm64/x86_64的64位布局。

底层无环 transport 接缝固定在 `apple/macos/Sources/HostSupport/AITransport.swift`，HostSupport 只依赖 Foundation 与 owned 原始类型，不 import 上层 AIHostBridge 或 C。下列 transport 类型与成员全部 public、immutable、Sendable，并为每个 record 提供同字段同顺序的显式 public memberwise init：

```swift
public struct AITransportIdentity: Equatable, Sendable {
    public let session_id, generation, request_id, cohort_id: UInt64
    public let client_token, activation_token, input_epoch: UInt64
    public let composition_revision, context_revision, candidate_revision: UInt64
    public let publication_revision, anchor_revision, frame_generation: UInt64
    public let transaction_id, apply_nonce: UInt64
}
public struct AITransportEvent: Sendable {
    public let tag: UInt32
    public let flags: UInt32
    public let identity: AITransportIdentity
    public let payload: Data
}
public struct AITransportResult: Sendable {
    public let status: UInt32
    public let kind: UInt32
    public let flags: UInt32
    public let identity: AITransportIdentity
    public let error_code: UInt64
    public let payload: Data
    public let proof: Data // 必须 empty
}
public struct AITransportEffect: Sendable {
    public let kind: UInt32 // 与 native LxAiEffect 对应，无 flags 字段
    public let identity: AITransportIdentity
    public let arg0: UInt32
    public let arg1: UInt64
    public let payload: Data
}
public struct AITransportBatch: Sendable {
    public let identity: AITransportIdentity
    public let effects: [AITransportEffect]
}
```

AITransportIdentity 的 15 个 UInt64 字段与 AIIdentity 同名同序，不含 handle_epoch。Data 仅为已经 owned-copy 的 wire payload（Result.proof 必须 empty），不是 native 内存镜像；Event/Result.flags 必须为 0，Result.flags 不映射为新的 native 字段。底层仍逐字段/聚合严格限量校验，不因上层 typed codec 而跳过 native 校验。

已有 `HostBackend` 协议实际在 `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`，不另建 HostBackend.swift；在该协议新增以下 requirements，并在同文件默认 extension 为每个方法提供抛出既有 `BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)` 的实现，旧 fakes 无需实现新方法即可继续符合协议：

```swift
func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch
func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch
func aiSnapshot() throws -> AITransportBatch
```

复用现有 `RustHostBridge.withBackendTransaction` 串行队列与同一个 private backend/handle，不能创建新 host 或外露 handle。`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift` 必须在 Task 5 覆写三个方法，只有它构造/调用 C ABI，并在返回前 copy 全部借用 batch/effects/payload。aiProcess 把 nowMs 写入 event.now_ms，aiDeliver 将宿主物理回调时刻 nowMs 传到四参 C deliver，aiSnapshot 不推进时间。AIHostBridge 在上层做 typed↔transport codec，通过该串行 transaction 调用同 backend，不直接调 C、不让底层 import AIHostBridge。Task 6 可以后续 Modify，但 Task 5 不能欠下这些真实实现。

新增上层 Swift DTO 全部是不可变 Sendable 值，放在 `apple/macos/Sources/AIHostBridge/AIHostBridge.swift`。§5.4每条record有同字段、同顺序的Swift镜像，以 `AI` 加原record名称命名（例如 AIUtf16Span / AIFullSpanAnchor / AICandidateOrder / AICPreviewTarget / AIApplyPermit）；字段名保留表中的snake_case，u8/u32/u64→UInt8/UInt32/UInt64，str→String，vec<T>→[AIT]，Option<T>→AIT?。该规则穷尽所有record字段，不留“实施时再定义”。FullSpanAnchor 的镜像与 memberwise 初始化器显式固定如下；expected_commit 与 expected_preedit 各自 UTF-8≤4096 bytes：

```swift
public struct AIFullSpanAnchor: Sendable {
    public let candidate: AICandidate
    public let phonetic_len: UInt32
    public let marked_range: AIUtf16Span
    public let expected_preedit: String
    public let expected_commit: String
    public init(candidate: AICandidate, phonetic_len: UInt32, marked_range: AIUtf16Span,
                expected_preedit: String, expected_commit: String) {
        self.candidate = candidate
        self.phonetic_len = phonetic_len
        self.marked_range = marked_range
        self.expected_preedit = expected_preedit
        self.expected_commit = expected_commit
    }
}
```

EmptyPayload无stored property。Swift枚举值按§5.5/5.6严格解码。

公共 DTO 的完整 stored properties：

```swift
struct AIIdentity: Equatable, Sendable {
    let session_id, generation, request_id, cohort_id: UInt64
    let client_token, activation_token, input_epoch: UInt64
    let composition_revision, context_revision, candidate_revision: UInt64
    let publication_revision, anchor_revision, frame_generation: UInt64
    let transaction_id, apply_nonce: UInt64
}
struct AIRequestStamp: Equatable, Sendable {
    let handle_epoch: UInt64
    let identity: AIIdentity
}
struct OwnedAIBatch: Sendable {
    let identity: AIIdentity
    let effects: [OwnedAIEffect]
}
struct OwnedRankRequest: Sendable {
    let stamp: AIRequestStamp
    let payload: AIRankProviderRequest
}
struct OwnedContinuationRequest: Sendable {
    let stamp: AIRequestStamp
    let payload: AIContinuationProviderRequest
}
struct OwnedRewriteRequest: Sendable {
    let stamp: AIRequestStamp
    let payload: AIRewriteSend
}
struct OwnedPreparedOrder: Sendable {
    let prepared_stamp: AIRequestStamp
    let order: AICandidateOrder
}
struct InstallResult: Sendable {
    let receipt: AIInstallReceipt
    let frame: FrameSnapshot
    let batch: OwnedAIBatch
}
struct ContinuationAcceptResult: Sendable {
    let stamp: AIRequestStamp
    let publication: AIContinuationApply
    let frame: FrameSnapshot
    let batch: OwnedAIBatch
}
enum AIProviderOutput: Sendable {
    case rank([UInt64])
    case continuation(String)
    case rewrite(String)
    case none
}
struct AIProviderResult: Sendable {
    let stamp: AIRequestStamp
    let status: AIProviderStatus
    let kind: AIRequestKind
    let error_code: UInt64
    let output: AIProviderOutput
}
```

AIProviderStatus=Success0/Failure1/Cancelled2，AIRequestKind=Rank1/Continuation2/Rewrite3。代码块与表中Swift跨模块类型及成员均采用public访问（初始化器同样public）；结构体按表memberwise初始化，禁止public DTO内暴露private或非Sendable字段。OwnedAIEffect为§7的15种typed associated-value变体：每一case带AIIdentity、该行arg0/arg1对应UInt32/UInt64，以及该行唯一AI-prefixed payload；ApplyDecision根据PublicationMode拆成continuation/rewrite两个Swiftcase但wire仍同tag14，禁止字典/未typed Data替代领域值。Provider输出只能在§5.6成功对应case，失败/取消必须none。

Track C共用 DTO：`RewritePreview { stamp:AIRequestStamp, target:AICPreviewTarget }`、`RewriteResult { stamp:AIRequestStamp, preview:AIRewritePreviewResult }`、`ApplyPermit { stamp:AIRequestStamp, payload:AIApplyPermit }`、`ApplyResult { stamp:AIRequestStamp, outcome:AICommitOutcome, proof:AICommitProof? }`。这些只是owned传输/显示值，不建立第二套Swift C状态机。原文/IMK client/Keychain只留MainActor受限上下文；异步Provider任务不得捕获原文、可变coordinator或IMK对象，slot actor仅接收owned请求及物理ticket。

```swift
@MainActor protocol AIHostBridgeProtocol: AnyObject {
    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch
    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch
    func snapshot() throws -> OwnedAIBatch
    func install(_ prepared: OwnedPreparedOrder) throws -> InstallResult
    func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> ContinuationAcceptResult
}
protocol LocalLanguageModelProvider: Sendable {
    func rank(_ request: OwnedRankRequest) async -> AIProviderResult
    func continueText(_ request: OwnedContinuationRequest) async -> AIProviderResult
    func cancel(_ stamp: AIRequestStamp) async
}
```

AIEvent逐§6的20个事件对应typed case并持有AIIdentity，flags固定0；now_ms单独传桥接方法。现有BridgeError负责FFI返回status；不新增LxStatus。Task6 `@MainActor TrackBCoordinator`固定方法 `ingestKeyMetadata(_ event:AIEvent, now_ms:UInt64) -> Void`、`installPreparedOrder(_ prepared:OwnedPreparedOrder) throws -> InstallResult`、`acceptContinuation(_ ready:AIContinuationRecord, stamp:AIRequestStamp) throws -> ContinuationAcceptResult`；Task7 `prepareRewritePreview(_ target:AICPreviewTarget, stamp:AIRequestStamp, now_ms:UInt64) throws -> RewritePreview`、`confirmAndSend(_ preview:RewritePreview, now_ms:UInt64) throws -> Void`、`apply(_ result:RewriteResult, permit:ApplyPermit, now_ms:UInt64) throws -> ApplyResult`。confirmAndSend是同步授权/启动段，不声明async；网络完成另经deliver进入Rust。

### 11.3 安装/上屏的既有 Frame 获取与唯一 publisher

AI batch不新增Frame pointer。Swift在同一无await host串行/MainActor selection临界段中调用OrderInstall并立即owned-copy RankInstalled batch，随后用旧 `lx_host_set_view` 获取纯展示Frame：expected_generation=receipt.frame_generation，成功的自动OrderInstall在返回receipt前原子设置host的window_start=0、highlight=0、view_limit=45，采样安装后的frame_generation；该操作仍须通过automatic/current identity/prepared gate，不覆盖用户主动导航。Swift随后固定用start=0、highlight=0取得同tuple展示Frame，不猜测或读取private host状态。旧set_view同tuple不再推进generation且commit恒空。覆盖旧tuple非零时安装完成后取帧generation与receipt一致，以及stale/user导航时不安装也不重置tuple。owned-copy frame后构建/发布geometry和VisibleCandidateSnapshot，最后发OrderPublished；ack中的frame_generation来自该真实frame。新候选文本/几何可从已retained完整snapshot与order预构建，不依赖borrowed AI bytes。geometry准备失败须在install之前退出；install后的unexpected发布失败终态关闭cohort，回到当前L1合法视图，无自动重试或旧commit重放。

ContinuationAccept的ffi action先消费nonce，再正常Engine Select/Learner恰一次，立即owned-copy实际Engine commit，逐字节核对其等于retained anchor.expected_commit（§4.1定义的已选Committed前缀+剩余full-span候选）。不等则拒绝publication，零平台写、不重选、不二次learn；相等才返回ApplyDecision，ContinuationApply.anchor.expected_commit承载该已核对的实际owned commit副本与suffix，不是重新拼candidate.text。唯一Swift publisher一次插入这个实际Engine commit+suffix，采样平台outcome后通知L1Commit；suffix不进入Learner。旧set_view可取得不带commit的组成结束Frame，ContinuationAcceptResult.frame仅清UI/preedit，不能再发布commit/anchor。平台失败/unknown不重做选择、不重放插入、不声明ownership；marked range须在consume/select之前由MainActor检查，同一无await段完成选择/写入。Provider前缀与continuation UI都保留完整expected_commit；测试覆盖先部分选词后接受剩余full-span及Mismatch零平台写/不重选/不二次learn。

### 11.4 跨任务文件、预算与 mock 门

已有 `core/crates/ai/src/constants.rs` 只增补本切片常量，保留旧voice/context/candidate常量。ffi Cargo只加现有workspace依赖 `ai.workspace = true`，不加features/第三方依赖。`ai/src/lib.rs`只注册新增track_bc模块，保留旧模块与public接缝。

Swift只创建一套AIHostBridge模块、一套AIProvider模块；TrackBC/CCoordinator在InputController，ContinuationPanelController只在CandidatePanelController目录。Package.swift的archive选择由已有Foundation的ProcessInfo.processInfo.environment读取绝对LINGXI_FFI_ARCHIVE；AI测试必设debug文件并验证link输入SHA，不能在运行时navigation协调器读文件来假装验证链接。未设置环境时仅旧TrackA维持release默认；隔离AI测试命令不允许该回退。新增targets/dependencies与测试注册在第一轮Swift RED之前bootstrap；Task 5 必须创建并提交 `apple/macos/Tests/TrackBTests/BootstrapTests.swift`、`apple/macos/Tests/FrameGateTests/BootstrapTests.swift`、`apple/macos/Tests/TrackCTests/BootstrapTests.swift`、`apple/macos/Tests/CloudAISafetyTests/BootstrapTests.swift`，各只含独立 bootstrap smoke，使包可构建，不作为功能证据。在新 worktree 可从 Task 5 冻结提交重建 bootstrap。Task 6/7 再创建相应功能 Tests.swift，不必改 scaffold；功能 filter 必须明确具体 test class、排除 bootstrap 假 GREEN。功能缺失的精确compiler diagnostic可作RED，缺target/零过滤不算RED。

所有C adapter/safety测试只用注入URLProtocol的保留invalid域名与内存Keychain fake，禁止真实DNS、网络和生产Keychain。Wokey供应商隐私兼容未裁决前CloudPolicy只Disabled/MockOnly；真实端侧FM质量/IMK Apply/安装门需独立用户授权，mockGREEN只证明协议/退化，不证明这些门。Rust/Swift预算8MiB分别累计retained snapshot、context、requests、proof、owned队列、native store、几何与DTO复制，必须在分配前checked预留并计peak，不能只统计单个payload；OS/FM模型占用独立报告。

## 12. 2026-10-13 修订（实施回写）

以下为 Task 1–8 实施期间经独立复核的裁决，回写为契约正文；原决策与理由见 `docs/decisions/2026-10-12-macos-track-bc-t{1..8}-scope-exception.md`。本节是事后回写，不改变 G0 已批准的行为边界；与前文冲突处以本节为准，交付前须经用户确认。

- **candidate_revision 由 ffi 持有**（用户裁决 A）：初值 1，`invalidate_candidates` checked 加一，耗尽后注入 0 使 AI 请求被拒而不影响 L1。Swift 在 `KeyInput`/`Delete` 的 identity 中必须送 0，非 0 拒绝；其余事件回显 retained identity。外部送入的 `CandidateChanged` 一律 `InvalidArgument`，该事件只由 host 在 Debounce wake 后构造。
- **安装锚点与 generation**：成功 install 后 cohort 锚点换为新首选的 anchor（续写只锚定已发布首选）；install 不推进 host frame generation，receipt 的 `frame_generation` 即安装后真实 generation。
- **geometry_revision**：由 Swift 协调器为每次成功发布自持（从 1 递增，非零），不取面板布局 revision（首次组成/竖排为 0）。
- **时间采样**：install/accept 的协议签名不带时间，桥接注入宿主单调时钟在调用时刻采样；同一同步段内的后续事件（如闸门失败后的 Cancel）沿用本段 `now_ms`。
- **落盘时机**（改变 Track A 行为）：组成中收到的 `persist_hint` 延迟到组成结束或停用时落盘，避免 persist 推进 host generation 使已发出的 Track B frame_generation 过期。
- **平台回执**：IMK `insertText` 无平台结果，OwnCommit 与续写上屏 `L1Commit` 报 `Unknown`、proof=None。
- **Track C**：云端策略仅 Disabled/MockOnly；无自产 `CommitProof` 时恒 copy-only，复制不发 `L1Commit`；C 预览依赖 `local_enabled`（T2 runtime 既有语义）。
- **计划文本**：`docs/superpowers/plans/2026-10-12-macos-track-bc-ai.md` 在 G0 批准后为 T1 加注 voice 最小例外（SHA 由 `9cde0ca1…` 变为 `4521fc79…`），其余未改；该加注需用户确认。

## 13. 2026-10-13 修订：正式云端 Track C（Wokey）

本节取代 §5.5、§6（tag 12）、§8、§11.4 与 §12 中「云端仅 Disabled/MockOnly、本切片不允许正式云」的表述；其余约束不变。

- 用户提供 Wokey endpoint/key/model 并要求接通，Lead 记为用户裁决：接受「脱敏文本经第三方中转、服务端是否留存日志未经验证」的隐私前提（理由与风险见 `docs/decisions/2026-10-13-macos-track-c-wokey-cloud.md`）。
- `CloudPolicy` 新增 `Cloud = 2`（Rust `ai::CloudPolicy`、ffi wire、Swift `AICloudPolicy`）；3 起仍拒绝。缺省仍 Disabled，宿主以 `LingxiAITrackCPolicy=cloud` 显式开启；C 预览仍依赖 `local_enabled`。
- 发送出口：`TrackCCloudSender` → `CloudRewriteTransport`（ephemeral、无 cookie/cache、拒 redirect、key 只从 Keychain 读入 Authorization、body 仅 model+固定 system+确认脱敏文本、文本 cap、`gate()` 与 resume 同段）。失败统一 `Failure{error_code=4 Transport}`，不重试；取消即 cancel 在途任务。确认弹窗写明发送目的地主机。
- 主机白名单：key 只发往已确认的 `api.wokey.ai`（产品稿「初版只允许已确认的 Wokey HTTPS origin」），白名单外在读取 key 前拒绝；确认弹窗展示的目的地配置在确认时冻结、单次使用，发送不重读偏好。单次请求总时长上限 30s。
- 确认发送后的失败（网络/HTTP/超时）向用户提示一次；云端不可用（配置无效、主机不在白名单、缺 key）在确认前给出具体原因。
- 结果仍 copy-only；不改变 §4.2 其余约束。服务端隐私合规证据仍缺，不声明符合宪法 §5「推理侧不落日志」。

## 14. 2026-10-15 修订：Track B Provider 模式可切换，Cloud 暂为默认

用户决定：L2 预测暂时改为云端 AI；本地 AI 与云端 AI 后续通过设置切换。此节取代前文「普通输入的 B Provider 只允许本地 Apple FM」的 Provider 选择，但不取代 Track A 本地性、L1 候选生成归属、Candidate/Continuation 隔离或隐私门禁。

- `Cloud` 暂为默认的 B Provider 模式，`Local` 为设置中的可选模式。模式改变经 `ConfigChanged` 进入 Rust `ai::Scheduler`，递增 config revision，并使旧请求、旧结果和旧 Provider capability 失效。
- Cloud B 仍只接收 L1 完整合法候选快照和有界上下文；只能返回合法重排、绑定当前键入错误证据且经 Rust 校验的 `CorrectionCandidate`，或独立 Continuation；不得自由生成、删除或修改 L1 候选，不得直接写入 Engine。Provider 结果仍只能经唯一 `lx_host_ai_deliver` 进入。
- Swift 实现 Local/Cloud Provider adapter；URLSession、endpoint、Keychain、脱敏和网络策略仍归 Swift。Rust 不联网、不保存凭据、不持有平台类型。不得新增独立 Swift Scheduler。
- Cloud B 需要通过安全输入、授权、脱敏、endpoint allowlist、generation/config revision、取消和 stale 校验；任何失败或拒绝只回退 L1，不自动切换 Local。用户只有在设置中选择 Local 时才切换。
- 本修订仅更新设计，不表示 Cloud B Rank/Continuation、设置 UI、ConfigChanged 贯通、临时 session token 或服务端无日志策略已实现。此前 G0 的 mock、native FM、安装与服务端隐私门禁仍分别验收。

## 15. 2026-10-15 修订：L1 先显示与键入纠错候选

本节取代本文件中「B 只对 L1 候选做排列、不得增加候选」的旧产品表述，但不放宽 L1、Rust 校验、唯一 Scheduler、Candidate/Continuation 隔离、学习归属或隐私约束。

### 15.1 即时首帧与异步后续

- 每次合法键入先同步完成 Track A 并显示 L1 候选；按键路径不得复制完整候选表、等待 Provider、联网或等待 AI 排序。
- 第二个词形成可用前文后，Scheduler 才可在用户后续键入间隔内 debounce 并派发 Track B。AI 完成时间不应阻塞候选窗出现、普通数字/鼠标选择或 Space 的 L1 选择路径。
- AI 返回后，只有在 generation、composition、context、candidate revision、provider mode 和当前选择状态均仍匹配时，才能原子切换完整显示快照。用户已主动导航、选择或上屏时，迟到结果零 UI、提交、学习和新请求副作用。
- 快照切换必须同时更新候选编号、点击区域和 display→base/CorrectionCandidate 映射；不得先展示模型文本再补选择映射，不得重放旧 `Frame.commit`。

### 15.2 CorrectionCandidate

`CorrectionCandidate` 是候选通道中的受控纠错对象，不是自由生成候选，也不是 Continuation。Provider 必须以当前键入片段、音节/双拼组成和有限纠错操作给出可验证证据；Rust 校验 generation、composition、candidate/context revision、输入绑定、文本容量和身份后，才允许将其纳入显示快照。无法证明是当前键入错误的文本丢弃，即使上下文语义合理也不得显示。

- 初始首词没有可用前文时不请求上下文纠错；从第二个词开始才允许 Track B 纠错/重排。
- 高置信度纠错候选可排在第一位，L1 按本次合法重排后的顺序向后顺延，无重排时保留原序；不能直接信任模型自评分作为高置信度门槛。
- 不能抢占首位的纠错候选只能使用设置指定的末尾 1 个或 2 个展示槽；被替换的 L1 候选不删除，而是在完整顺序中继续向后顺延。
- 纠错候选左侧显示已确认的单色星光矢量标识（当前视觉方向为 `✦`），不占候选编号、不显示“纠错建议”文字；无障碍标签可读为“AI 纠错候选”。该标识不用于 Continuation。
- 用户选择纠错候选时，需先由 Engine 登记为受控候选身份，再复用真实选择→commit/Learner 收尾恰一次；现有 L1 base index 不能承载新增文本。学习层记录纠错后的词/文本、本地核验的正确音节和实际有界上下文；不能把原始错键写成该词读音。AI Scheduler 不直接发学习事件，未选择、stale 或拒绝的结果不学习，原始云端回复不落盘。

完整设计 §3–§9 进一步定义上下文资格、独立证据核验、基础集合与展示版本、授权、候选身份和验收。原 §5.5 的完整排列仍约束 rank 子结果；它不是新增纠错文本的 wire，禁止将纠错打包为未知 ID 或偷偷扩大 schema=1。后续扩展须独立冻结与校验。

本修订是产品/工程契约更新，不表示 Cloud Rank/Correction Provider、FFI 扩展、设置 UI 或端到端云端验收已经完成。
