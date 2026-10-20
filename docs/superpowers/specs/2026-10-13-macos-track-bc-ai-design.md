# macOS Track B / C AI 设计：Intent-Aware 输入系统的 Text Entry 与显式改写切片

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：「本地双通道重排 + 独立 Continuation + C 显式选区」产品行为；§13–§14 不再作为当前键盘行为依据；默认首选、§12.1 首版范围中与重排/续写窗口有关的语义。L2 改为尾槽候选 + 联想区，L3 增加句界自动错别字纠正这一唯一自动入口（1018 spec §6、§11）。
> - **继续有效**：Provider、Scheduler、Generation、隐私和平台边界中与 1018 spec 一致的部分。
> - 本文历史身份与修订记录保留；不得以本文旧 §3/§6/§13–§14 作为新协议依据。

> 2026-10-15 修订入口：Cloud L2 完整设计见 `docs/superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md`（完整设计已确认；实施计划见 `docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md`）；本文 §13–§14 为已确认行为。旧 §3/§6 的完整 L1 排列仍有效，但不足以承载新增纠错身份；旧 §9.1 / G3 的“B 零网络”只用于 Local 或未获 Cloud 授权的分支，Cloud 分支须按新设计授权和验证。新一轮是根工作树文档修订，下面工作树信息记录原切片实施范围，不禁止本轮文档写作；不据此授权代码、真实调用、安装或合并。

- 日期：2026-10-13。
- 2026-10-13 修订：按 `docs/research/AI定位.md` 补齐 Intent→Expression、三层三轨、Intent Bus 与 Scheduler 责任；独立复核后按用户确认采用「AI 更新自动首选、主动导航保留用户选择」，同步修订续写锚点；本次只修订设计，不扩大已批准功能范围。
- 状态：用户已批准本文件完整设计并要求继续；默认首选、§12.1 首版范围同时确认。G0 的具体 API/ABI、容量与验收参数仍须在实施计划冻结；批准设计不等于代码交付、平台实测、Wokey 正式启用或 main/install 门禁通过。
- 代码基线：`7d4db06fc8d477d77fb950bb960614c5e1488357`。
- 工作树：`/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`，当前分支 `impl/macos-native-panel-ui`；不得修改根工作树 `/Volumes/TBU4/Workspace/Lingxi`。
- 阶段：设计审阅阶段曾限定为未提交的文档修订；用户完整批准后进入 writing-plans 与隔离 worktree 实施。不得修改根工作树，不自动联网、安装或合入 main；正式云端启用仍受 §9.2 隐私兼容门禁约束。

## 1. 目标、非目标与反目标

### 1.0 产品哲学与三层职责（2026-10-13 修订）

**Lingxi 是 Intent-Aware Input System（意图感知输入系统），不是把 AI 工具箱放进输入法，也不是用 LLM 取代输入引擎。** 引擎负责「我输入了什么」，AI 负责「我想表达什么」；AI 不取代输入引擎，而是编排输入引擎。产品语义是 **输入源 → Intent → Expression**，不是孤立的「本地重排 + 菜单改写」，也不只是 next-token prediction。

| 层级 | 不可互换的职责 | 本稿覆盖 |
|---|---|---|
| **L1 Deterministic Input Engine** | Rust 确定性本地引擎负责拼音/双拼解析、分词、词库、合法候选生成、编辑、marked text/preedit、提交与学习；没有 AI 也完整可用 | 保持现有 Track A，不把任何候选生成或按键决策交给模型 |
| **L2 Local Predictive AI** | 在 L1 phonetic/候选约束之上理解上下文，对合法候选重排并产生独立 Continuation；失败即弃 | macOS 键盘 Text Entry 的本地双通道，Apple FM 提供推理 |
| **L3 Generative AI / Agent** | 响应用户显式的改写、纠错、翻译、回复、语音精炼或 Action 意图，产生表达计划；不自动接管普通输入 | 仅显式、有界文本改写的双预览与受限 Edit Transaction；Wokey 仅此路径 |

三层不是无条件串联的「Engine → 本地模型 → 云端模型」流水线：普通输入到 L1 即可完成，L2 是异步影子路径，L3 必须有独立显式意图与授权。`P(text | phonetic, context, user)` 中 phonetic 与合法候选由 L1 约束，ranking 只估计 `P(candidate | context)`，**AI 不取代候选生成**。层级描述职责，Track 描述执行时序与权限；本稿将 L1/L2/受限 L3 分别落实到 A/B/C，不把未来三层能力一并宣称完成。

### 1.1 已批准的产品选择

1. **Track B 本地 Provider 为 macOS 26 Apple Foundation Models（以下称 Apple FM）**。OS、设备、系统设置或模型状态不满足时完整退回 L1；Wokey 不作本地失败的备援。
2. **输入过程中同时启用合法候选重排与独立 AI Continuation**。重排只改变 L1 候选顺序；Continuation 有独立展示区域和明确 AI 标识，不进入候选，空格和普通数字键永不接受它。
3. **Track C 为显式选区调整**：先预览将发送的脱敏文本，用户明确确认发送；结果再次预览，只有明确点击「应用」、replacementRange 可验证且目标属于可证明的 Lingxi 自产段才尝试写回。显式选区不等于自产证明；来源或范围无法验证时只能由用户点击复制或拒绝写回。

用户另已确认默认选择策略：尚未主动导航时，合法 AI 重排更新自动首选，Space 提交 AI 首选；主动导航后保留用户选中的 ID，撤销旧预测。Continuation 绑定有效首选，详见 §5–§7。

上述产品选择之外的状态字段、容量与接受/写回细节是本稿提出的工程设计，不标为用户已经逐项批准；已有参数注明沿用，待冻结项在 G0 明列。Track A 引擎同步路径永不联网、永不等待 AI，单键 p99 ≤5ms 的既有引擎门禁不变。这个数字不等于整个 IMK 回调、FFI、布局或模型延迟已满足 5ms。AI 关闭、模型失败、离线、Keychain 不可用时仍是完整本地输入法。

### 1.2 本稿范围

在 Intent Bus 与 Intent→Expression 的统一责任模型下，定义 macOS **Keyboard 输入源 → Text Entry / 显式 Rewrite Intent** 的首个产品切片：本地 B 双通道、显式 C 改写、唯一 Scheduler、宿主身份与生命周期、候选显示与提交闭环、有限上下文、Provider 边界、事务写回与失败降级。菜单只是显式意图入口，不是独立 AI 子系统；不把两项功能当作完整 AI 架构。输入源、意图与表达结果的语义契约见 §3.3，三轨权限和路由见 §3.4。

Swift 6 严格并发，Rust `ai` 为单线程纯状态机；时间由 host 注入 `now_ms`，平台能力全部由 Swift 掌握。Voice / Clipboard 输入源与 Action Intent 仅是后续接入边界，本次不实现它们，也不为它们派发请求。

### 1.3 非目标

- 不实现 Voice 输入源（采音、识别、听写文本接入或精炼）、Clipboard 输入源（包括用户主动读取的接入）、iOS、Action Intent/Agent 工具执行、跨应用历史、自动全文纠错或全文 diff。C 的主动复制结果不是 Clipboard 输入源已实现的证明。
- 不把翻译、回复、总结、语音精炼等未来 L3 意图拆成此版已交付的按钮集合，不实现自然语言自动识别改写意图或停顿后自动升级到 C。
- 不加入其他本地模型、下载自有模型、提高 L1 的最低系统版本；不改 L1 候选生成、学习归属、词库或 SentenceScorer / Learner 接缝。
- 不重做候选面板 native parity、导航快捷键或既有性能预算；独立 Continuation 区不改变普通候选编号。
- 不制定云端商业账本、服务端存储政策或短期 session token 服务；Wokey cloud 是用户选择的显式 C Provider，不宣称等于 Lingxi Cloud 隐私架构。风险告知不是根隐私红线的豁免；供应商隐私与凭据差异仍须在实施/交付前裁决（§9.2、§12.1）。
- 不将旧规格列出的本地输入后纠错、语音 Final 自动精炼等全部一起实现。此版 B 只交付重排和 Continuation，C 只交付显式有界文本调整。

### 1.4 反目标（禁止发生）

普通键入、停顿、标点、候选提交、B 超时都不得自动上云；禁止每键创建模型任务。禁止让模型增加/删除/改写候选或令模型文本直接进入 Engine。禁止静默接受 Continuation、自动应用 C、用删除键模拟回退、失效后改在当前光标插入、原文变化后搜索同文本猜位置、读取全文证明局部范围、依赖 pointer/hash/摘要单独证明客户端或文本身份。

## 2. 依据、源码事实与定向覆盖

**上位产品设计依据为 `docs/research/AI定位.md`**；本次已全文读取用户指定的 `/Volumes/TBU4/Workspace/Lingxi/docs/research/AI定位.md`。其「Intent-Aware 而非 AI-enhanced keyboard」「L1/L2/L3」「Candidate / Continuation」「Scheduler / Generation」「Edit Transaction」「Intent Bus」「Model Routing」「三轨」分别落实到 §1、§3、§5–§9 与 §11–§12。研究中的完整多模态愿景不是此次范围授权；其中云端自动升级示例、模型/平台能力推断也不覆盖根宪法的显式上云、Rust/Swift 或隐私硬约束，不作为实测事实。

规范约束仍为根 `CLAUDE.md` §1、§5、§6、§6a、§10 与 `core/CLAUDE.md`；本稿只补产品切片，不能放松它们。以下既有规格关系沿用原稿记录：

| 文件 | 基线事实 / 本稿关系 |
|---|---|
| `docs/superpowers/specs/2026-10-04-ai-design.md` | 纯 Rust AI、generation、Provider、Continuation、Edit Transaction 与宿主时间原则沿用；语音不在本次范围 |
| `docs/superpowers/specs/2026-10-06-ai-engine-integration-design.md` | 沿用完整候选排列、composition/context/digest 校验和有界上下文；本稿明确 macOS B 双通道、显示排列到真实 Engine 选择、C 双预览与平台范围证明；该稿更宽的自动纠错不因此获实施授权 |
| `docs/superpowers/specs/2026-09-27-candidate-identity-design.md` | 同文本学习归属身份继续有效；不能用 AI 显示 ID 替代 Engine 学习身份 |
| `docs/superpowers/specs/2026-10-04-ffi-design.md` | Provider process/effect/deliver 是设计接缝，不是现有 Track A ABI 能力证明 |
| `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` | D1 串行宿主上下文、平台文档写入纪律保持；新增 AI 不能绕过它 |
| `docs/superpowers/specs/2026-10-07-macos-candidate-navigation-repair-design.md` | 保留 exact slice/set_view、全表缓存、RowChain、可见槽选择、stale 不 replay；本稿补充显示排列，不沿用数组位置作为候选身份 |
| `docs/superpowers/specs/2026-10-11-macos-candidate-panel-native-parity-revision.md` | 基线高亮行 1–9、Space 高亮选择及普通候选几何继续有效；不另造快捷键语义 |
| `docs/superpowers/specs/2026-10-12-macos-cloud-ai-preview-prototype-design.md` | 原型是显式云端**只预览**试验，无正式 Scheduler/写回；本稿定义后续替代契约，不把原型当正式 runtime |

源码事实（沿用原稿核对记录；此次仅文档修订，未重新执行源码/构建验证，不据此新增已实现声明）：

- `core/crates/ai/src/types.rs` 已有 `Generation`、`RequestId`、`SessionId`、`CandidateId`、结构化 `ProviderOperation` / `ProviderOutput`。
- `core/crates/ai/src/scheduler.rs` 已有 `WakeAt`、`ProviderRequest`、`Cancel`、`CandidateReordered`、`Continuation` 等 effect，候选有独立槽；这不证明 macOS 双通道已经接通。
- `core/crates/ai/src/runtime/deliver.rs` 当前区分 Voice / Candidate / Correction；不能把新增键盘 Continuation 伪装成 Voice delivery。
- `core/crates/ai/src/continuation.rs` 当前只有 generation/text/source/visible，缺少本稿要求的请求与插入锚点绑定。
- `core/crates/ai/src/transaction.rs` 的 `Cursor` 是 line/column；`AppliedEdit` 是领域产物，不是 IMK 写回成功证明，不能把它的 column 当成 NSRange。
- `core/crates/ffi/src/abi.rs` 为冻结 Track A ABI，明确不含 Provider / AI；现有 `LxCandidate` / Swift `CandidateItem` 没有本稿的候选稳定显示 ID。既有 `lx_host_query_slice` / `lx_host_set_view` 不等于拥有 AI 排序安装或事务 deliver。
- `apple/macos/Sources/HostSupport/CandidateSelectionPayload.swift` 绑定 activation/handle/generation/candidateRevision/layoutRevision 与 absoluteIndex；新增排列还须绑定稳定 ID 与显示排序版本。
- `apple/macos/Sources/ClientSession/ClientSession.swift` 每次 activate 推进 activationToken；Swift 身份必须使用该 token，不以 sessionCounter 替代。当前 Rust 帧 session_id 不能被假定已完整贯通。
- `apple/macos/Sources/InputController/InputController.swift` 原型以 inputEpoch、client、activation、选区和原文校验，在结果完成后只弹预览；直接 `Task.detached` 调 CloudAI 不是唯一 Scheduler 路径。
- `apple/macos/Sources/CloudAI/CloudAI.swift` 已有 Wokey HTTPS endpoint、Keychain、正则脱敏、ephemeral URLSession、重定向阻止；`SecureInputPolicy` 保持安全输入关闭学习/文本面板与 Track A 永不联网。

**覆盖纪律**：本稿只定义上述 B/C 产品路径。其他 spec 的硬约束、导航性能与 main/install/native 人工 checkpoint 均不解除；历史原型报告中的测试和平台权限猜测不继承为本稿验收结果。

## 3. 责任边界与身份模型

### 3.1 Intent→Expression 架构与平台边界（2026-10-13 修订）

```text
输入源：Keyboard（本次） | Voice / Clipboard（未来，不接入）
                           ↓
               Swift 平台适配与有界输入事实
                           ↓
                 Intent Bus / Rust 意图状态
                           │
    ┌──────────────────────┼────────────────────────┐
    ↓                      ↓                        ↓
Text Entry          显式 Rewrite Intent       Action Intent
    ↓                      ↓                  （未来，拒绝派发）
Track A Engine       发送预览 + ConfirmSend
    ↓                      │
L1 Frame ─→ 有界快照 ─→ Rust Scheduler ←──────┘
    │                      │ Context / Generation / Privacy / Routing
    │                      ├→ B：Swift 本地 Apple FM（双通道）
    │                      └→ C：Swift Wokey（仅一次显式发送）
    │                      ↓
    │          宿主生命周期闸门 → deliver → Rust 验证
    │                      ↓
    │         Expression / Output Plan（并非文档写入权限）
    ↓                      ↓
立即显示/正常提交   独立预测显示 / 结果预览 / 经确认的 ApplyPermit
    └──────────────────────┬────────────────────────┘
                           ↓
             Swift 唯一文档 publisher / IMK 目标
```

Intent Bus 是输入语义与路由边界，不是网络总线、另一套 Task 队列或允许任意模型改写 Engine 的通道。Track A 正常返回从不等 Intent AI 推理；L1 快照只在其后供 B 使用。Expression / Output Plan 区分合法候选显示顺序、续写提案与改写提案，只有各自的显式接受/应用门可以授权 AI 文本写入。

Engine 不调用 AI；`ai` 不依赖 Engine；组合 façade 负责 L1 快照和选择映射。模型工作只在 Swift 异步执行上下文，不持有 IMK client、AppKit 对象、C 借用指针或可变宿主状态。宿主状态按既有 `HostExecutionContext` 串行管理，UI 与 IMK 调用按平台要求在主线程；跨域只传 Sendable owned 值。

**Rust Scheduler 是唯一 AI 调度器，不是每键 Task 的包装器**，负责 debounce、cancel、priority、context extraction policy、generation validation、model routing、privacy policy、network policy 与 cache responsibility。菜单只产生显式 Rewrite Intent，不直接调用 CloudAI；Provider 不自行重试、定时、追加请求或升级模型；Swift timer 只把 token 与 `now_ms` 回送 Scheduler。`now_ms` 必须单调；倒退时间事件拒绝且不派发，溢出以 checked/saturating 安全处理，不读 Rust 时钟。

- **上下文**：Scheduler 决定何时采集、允许哪些自产段、容量、失效和目标绑定；Swift 只提供受该策略限制的平台事实/有界选区，不自主嗅探文档、剪贴板或跨应用历史。ContextWindow、用户画像和事务记录只在设备，本次不新增画像能力。显式 C 只用确认的选区，不借 B context 扩大发送范围。
- **隐私与网络**：Rust `ai` 持有脱敏与授权策略及冻结 payload 身份，Swift 提供安全目标/能力事实、Keychain 与实际传输，并在出设备前作防御闸门；adapter 的原型正则不能取代统一策略。privacy/route 不合格即拒绝，不让 Provider 自选上云。
- **缓存**：缓存命中也必须走同一 registry、generation/target/privacy/输出校验，不能把旧结果换 generation 复活。文本缓存最多局限本会话且有界、仅内存；换目标、重激活、secure、AI关闭或状态销毁必须清除，禁止磁盘/跨应用缓存及 Provider 自建聊天历史。缓存开关、键/容量/TTL 尚待 G0 冻结；冻结前不得实施文本结果复用，不以缓存命中代替 C 的一次发送/应用授权。

### 3.2 身份（不同字段不能混用）

| 字段 | 含义与失效规则 |
|---|---|
| `session_id` | 输入目标的本次有界会话；换 client/输入框或重新建会话换 ID，不跨应用复用上下文 |
| `activation` | 每次 activate 都换，包括同 client 重激活；deactivate 立即失效，不等下一次 activate |
| `handle_epoch` | host handle 的分配身份，重建换值；不是裸地址的永久身份 |
| `client_token` | 宿主登记的存活 client/目标身份；opaque 且不出设备，不能只比较可复用内存地址 |
| `generation` | 本稿 AI 输入状态代际：键入、删除、提交、取消、导航/高亮变化、context 改变、目标/选区改变、安全/配置变化均推进；所有 B/C 结果必须等于当前值 |
| `frame_generation` | 现有 Rust Track A 帧代际；nav-only 也可能推进。独立保留，不把 Swift activation 或 AI generation 强转成它 |
| `request_id` | Scheduler 为每个逻辑请求分配唯一 ID，绑定 track/operation/provider 与冻结身份；重复/未知/已取消终态 result 拒绝 |
| `composition_revision` | 输入键、剩余键/已选段等组成变化；nav-only 不冒充组成变化 |
| `context_revision` | 有界自产上下文变化，含清空与替换；与 ContextWindow 一致 |
| `l1_candidate_revision` + `candidate_digest` | 完整 L1 集合的身份；生成/学习维护等候选 mutator 使其失效，不能只比较可见 45 项 |
| `candidateRevision` / `order_revision` | Swift 显示候选版本与完整排列版本；成功安装新排列推进，清 RowChain/旧可见载荷 |
| `layoutRevision` | 字体、宽度、方向、缩放与布局参数；只验证几何，不替代候选身份 |
| `transaction_id` / `apply_nonce` | C 单次应用与 Continuation 单次接受的消费凭证；终态不能复活或复用 |

AI generation 与 Track A frame_generation 的关系由组合层显式记录，禁止以“两个数碰巧相等”判定有效。AI 成功安装排列是**展示变化**，不伪造键入、不推进 AI 输入 generation；它推进 order/candidateRevision。`selection_origin` 区分自动首选与用户主动选择，`anchor_revision` 记录当前续写前缀身份。自动首选可随一次合法排列更新；锚点改变时撤销旧 Continuation，生成新的 request_id/anchor_revision，不能把旧结果改绑新首选。用户主动改变高亮则推进 generation，使旧 cohort 结果失效，保存选中的 CandidateId。本组成内不再次派发自动 ranking，允许对新用户锚点防抖续写；新组成建立自动选择状态。计数器不得 wrap 后复用身份；耗尽则取消 AI 并重建 epoch，L1 不受影响。

### 3.3 输入源、Intent 与 Expression 的语义契约（2026-10-13 修订）

以下是领域责任，不是已冻结的 Rust 类型、Swift target 或 FFI 字节布局；实施前必须与既有 Intent 类型核对并在 G0 冻结，不能创建旁路 runtime。

| 抽象 | 本稿必须保留的语义 |
|---|---|
| Input Source | Keyboard 是本次源，带当前 session/generation 与有界输入事实；显式选区由宿主按用户动作读取，是 Rewrite 的目标，不冒充 Clipboard 来源 |
| Intent | 区分 Text Entry 与显式 Rewrite，记录来源、意图操作、目标证明、授权阶段及身份；「输入源」「操作意图」「ProviderOperation」不能混为一个菜单枚举 |
| Intent Bus | Keyboard Text Entry 保持确定性 Engine 通路；有界快照进入 L2；明确改写动作产生 L3 Intent，但只有 ConfirmSend 后才可派发 Wokey |
| Context / Transaction | 上下文只在设备、按目标与 generation 失效；自产提交记录构成 Edit Transaction 的来源证明，显式选择本身不产生自产证明 |
| Expression Result / Output Plan | 排序只表达现有 CandidateId 的完整排列；Continuation 是独立生成对象；Rewrite 是待预览的表达结果，均不直接授权文档写入 |
| 未来边界 | Voice 是另一输入源（识别由 Swift SpeechProvider），Clipboard 只在主动读取后成为输入源，Action 是意图路由而非第四种文本源；本次未知/未支持 source 或 intent 拒绝派发，不自动降级成自由文本请求 |

未来 Voice / Clipboard / Action 应复用这套 provenance、generation、privacy、routing 与接受/事务门，而不是各加一个按钮绕过 Scheduler。本稿不承诺已定义它们的 API 或交付功能；将来单独立 spec。剪贴板只可嗅探 `hasStrings`，内容只能由用户主动读取（iOS 用 `UIPasteControl`）；iOS 扩展不得直接采音，识别与模型实现仍在 Swift。这些边界不能因未来统一 Intent Bus 而放宽。

### 3.4 三轨 latency、权限与 Model Routing（2026-10-13 修订）

| Track | 时序与延迟语义 | 权限 / 路由 / 失败 |
|---|---|---|
| **A Real-time** | ≤ 一个输入周期，本地同步；既有 **Engine 单键 p99 ≤5ms** | L1 拼音/双拼、候选生成、编辑与提交；无 AI、无网络，不等待 B/C |
| **B Predictive** | 几十到几百毫秒的异步预测；debounce 50–150ms（本稿初值100ms）不是端到端完成承诺 | 普通 Text Entry 重排与续写只走本地 Apple FM；无显式云端权限；缺模型/失败退回 L1，过期即弃 |
| **C Generative** | 仅显式意图，允许0.5–2s以上；具体 deadline 待冻结，不借“允许更慢”取消超时 | 此版仅显式 Rewrite，经发送确认走 Wokey、经结果确认和自产/范围证明才应用；取消/失败不写回 |

Model Routing 由 Scheduler 按意图和能力决定，业务层只认 `LanguageModelProvider`，不写死模型版本。**Wokey 永不成为 B 的自动后备**；无本地模型时 Text Entry 仍是完整 L1，用户可以另外发起显式 C，但那是新意图和新授权，不是原 B 请求迁移。断网时至少 L1；本地 FM 可用则 B 仍可用。Future iOS 无 Full Access 时亦须保持 L1，绝不是失效的 AI 外壳。

A 的5ms仅属现有 Engine spec，不能偷换成整宿主 IMK/FFI/布局延迟或 AI 延迟承诺；B/C 的研究区间是交互轨道定位，不是已测量的SLO。宿主新增 owned copy、队列、布局、缓存与模型耗时须独立预冻结和观测（G5），不篡改既有 scope/baseline/budget。意图显式触发、发送同意、结果应用同意是三个不同权限，不因时间停顿互相转换。

## 4. 事件 / effect / deliver 契约

本节是**逻辑契约**，不是既有 C ABI 布局或函数已实施声明。后续计划需先冻结扩展 API、版本、size、tag、payload 编码、容量与 cbindgen 头，不能借 Track A reserved 位偷偷加 AI。

### 4.1 process 事件

- `Activate / Deactivate / TargetChanged / PrivacyChanged / ProviderAvailabilityChanged`：host 注入生命周期与能力，推进/撤销身份，清上下文或缓存。
- `L1SnapshotChanged`：正常 Track A 返回后交入 owned 完整候选/组成/有界 context、锚点与身份，不含全文。
- `NavigationChanged / ContextChanged / CancelAI`：推进输入 generation，失效在途请求；导航不改候选集合。
- `TimerFired(now_ms, wake_token)`：仅匹配当前 timer 才派发；重复、提前、过期 timer 无副作用。
- `BeginTrackC(selection_snapshot)`：承载 Keyboard 路径的显式 Rewrite Intent，包含有界目标与来源证明状态；仅创建发送预览，不含网络或写回授权。菜单/未来其他入口必须映射到同一语义，不直接调用 Provider。
- `ConfirmSend(preview_id, payload_digest, configuration_revision)`：验证用户实际确认的冻结脱敏 payload 后允许 C 调度。
- `AcceptContinuation(continuation_id, visible_identity)`、`ConfirmApply(transaction_id, result_revision)`、`CopyResult / Dismiss`：三个互不混用的显式操作。
- `ApplyAcknowledged(apply_nonce, outcome)`：宿主报告成功/拒绝/未知；不伪造第二次重试。

### 4.2 effects

`WakeAt`、`Cancel(request_id)`、`ProviderRequest`、`InstallOrder`、`Show/HideContinuation`、`ShowSendPreview`、`ShowResultPreview`、`ApplyPermit`、`ClearSensitiveState`、非敏感 `Failure`。普通 AI display effect 永远没有 Track A commit，不调用 setMarkedText / insertText，不 replay 旧 commit。复制 effect 只在用户点击后由 Swift 写剪贴板，不能自动读取剪贴板。

`ProviderRequest` 至少包含 schema version、request_id、generation、session/activation/handle_epoch、track、operation、provider capability revision、privacy、只读 payload 与 payload 摘要；ranking/continuation 加 composition/context/L1 candidate 身份，C 加 preview/target/transaction 身份。opaque client token 只在设备登记，不进网络 body。请求 text/id/context 都有容量限制，并在本地 registry 绑定 source/intent/目标来源和授权阶段；这些本地元数据不因此成为网络 body。未知 source/intent/operation 不能退化成自由文本请求。

### 4.3 deliver

Swift 将 Provider 终态封装为 `request_id + generation + operation + provider + status + bounded output + usage`，连同原冻结身份回送；先过宿主存活/activation/privacy 闸门，再由 Rust registry 与对应通道复验。Provider 返回的字段不能覆盖 registry 真值。

检查顺序：输入结构/容量/UTF-8 → 活 request 与 operation/provider 匹配 → session/activation/handle/generation → composition/context/L1 snapshot 或 C target/preview → 当前 privacy/capability → 输出语义。全部通过才消费一次结果并发 effects；非法、迟到、重复、未知、已取消结果零副作用，不触发 UI、文档、学习或新请求。成功输出、失败、超时都回收槽位；超时由 host timer 注入，迟到成功不复活请求。

FFI 输出借用只活到下一次同 handle 调用开始；Swift 必须在串行上下文复制完再 await/nextcall。扩展入口保留固定布局整数/UTF-8/opaque handle，非法长度、size/version/tag、NULL+len、整数溢出、panic containment 均按既有 FFI 纪律处理。旧 staticlib/header/Swift 必须同 bundle 配套；扩展缺失应构建/打包拒绝而非安装后崩溃。禁止将旧 Track A 查询接口假称 AI 安装接口。

## 5. Track B 双通道状态机与 Apple FM

### 5.1 调度状态

每个输入目标只有一个 B cohort，含 Ranking、Continuation 两个逻辑槽；不是“两套 Scheduler”。每槽最多一个 pending/in-flight 请求，两个 ID 不相同，结果不互相覆盖。

| 状态 / 事件 | 转移与行为 |
|---|---|
| Disabled / 不支持、AI关闭、secure | 不取 AI 文本快照，不发请求；L1 完整工作 |
| Idle + 合法当前组成 | 建冻结 cohort，自动首选路径先 Ranking 防抖；Continuation 等待首选确定，不持有未授权的 Provider 任务 |
| Debouncing + 新输入/高亮变化 | 取消旧 cohort，替换快照并重启同一个 debounce timer，不每键建 Task；用户主动高亮路径跳过自动 ranking |
| Debouncing + 匹配到期 | 经能力/privacy 再验，自动路径先派发 Ranking；用户路径或 ranking 被容量规则跳过时，对有效全跨度锚点派发 Continuation |
| InFlight + Ranking 合法成功 | 原子安装排序与 AI 自动首选；随后冻结新 anchor_revision，派发绑定该首选的 Continuation |
| InFlight + Continuation 合法成功 | 只展示仍匹配当前锚点的独立续写，不更改排列或高亮 |
| InFlight/Ready + 新输入或失效 | 隐藏续写，取消旧请求；L1 新帧先显示，再按新快照防抖 |
| 任意 + 超时/模型失败 | 对应槽释放；ranking 失败保留 L1 首选，若仍有效则调度其 Continuation；续写失败不显示；不转云、不自动重试循环 |
| 任意 + 显式 C 发送 | C 优先，撤销 B cohort；C 终态后仅按重新验证的当前输入调度，不恢复旧结果 |

沿用现有 B debounce 初值 100ms（既有范围 50–150ms），不是模型完成时限。两类能力同时启用，Provider 执行先 ranking 后 continuation；这属于首版工程调度提案，双通道不表示必须并发发起两个推理。每 cohort ranking 至多一次终态，Continuation 只针对确定后的当前锚点发一次；旧 cohort 取消后不启动其排队任务。ranking 成功/失败/超时/容量跳过均须释放等待续写的状态，不能永久阻塞另一通道。自动排序安装不能重启 ranking 防抖或形成循环；总完成期限需计入串行两阶段并在 G0 冻结。Provider 内没有独立调度器，资源队列仅执行 Scheduler 已批准的效果。

### 5.2 Apple FM Provider 边界

Swift adapter 以 `#available(macOS 26, *)` 和系统模型运行时 availability 双重检查；硬件不支持、系统功能未启用、资源未就绪、请求失败/拒绝/上下文窗口超限都视为不可用或单请求失败。OS ≥26 不代表必有模型。调用框架类型与 Apple session 仅在 Swift 层，Rust 不认识 Apple 类型，不依赖模型版本。

adapter 对外满足 LanguageModelProvider operation/capability 契约，B 永远 `LocalOnly`，无 URLSession/Wokey fallback、无工具调用。Apple 会话限制在本次输入目标，不跨 client/activation 累积聊天记录；过期取消后清本地会话。只传本次当前 L1 集合与有界 Lingxi 自产 ContextWindow，不偷读选区或全文补上下文。已有 ContextBuffer 上限为 4096 UTF-8 bytes / 64 段；按完整段淘汰，单段超限拒绝。

ranking 请求返回结构化有序 CandidateId 列表；continuation 返回受限文本和锚点绑定。结构化生成能力不能替代本地校验。输出不得流式进入候选或文档；只在完整终态验证后显示。模型拒答/格式不合法视为失败，不用网络补全。

Prompt 有 schema/prompt revision 和许可干净的回归固定件；系统模型随 OS 变化，在不同可用性/语言状态下记录非敏感结果与构建身份。缺真实可用设备只能验证 mock 状态机，不能声称 Apple FM 实测可用或质量达标。

### 5.3 容量与可预测失败

沿用 `core/crates/ai/src/constants.rs`：完整候选最多 512 项、每候选 1024 UTF-8 bytes、phonetic 4096 bytes；若完整 L1 集合超过任一 AI 上限，**整个 ranking 退回 L1**，不取前 512 项伪造完整集合，不按 45 项页分别重排。Continuation 可用合法全跨度锚点与有界 context 单独预测，不以裁剪候选集合的摘要冒充重排。

Continuation 文本初版采用 4096 UTF-8 bytes 上限（与现有纠错文本容量对齐），C input/result 各采用 4096 UTF-8 bytes，同时保留原型 4000 UTF-16 code units 上限，两个条件都须满足；超限拒绝，不截断或 silently 分片上传。总 payload 还须在后续 ABI/API 评审中冻结编码上限，冻结前不可实施；模型窗口不足按失败处理。

B 完成超时与双通道性能数值需在实施计划前预冻结，再以真实设备测量；此稿不捏造 p95/p99 模型质量或延迟通过证据。当前 Track A 宿主 spec 已锁定最低 macOS 26，本稿不提高该门槛，也不授权支持更旧系统；`#available` 是 adapter 防御边界，不证明现有 bundle 能在 macOS <26 启动。

## 6. 稳定候选身份、原子排序与提交一致性

### 6.1 稳定 ID 与完整排列

组合 façade 在完整 L1 snapshot 内分配唯一 CandidateId，绑定 `l1_candidate_revision + base_index + 候选语义`。相同文本但不同 kind/key_span/学习身份仍为不同 ID；ID 不按文字去重，不跨集合长期有效。保存 `CandidateId → base_index` 的双射，并保留原 Engine 候选用于真实选择和学习。

`candidate_digest` 覆盖全部 ID、文本、跨度、种类、base rank、组成版本；摘要仅为非密码学快速身份检查，精确集合和字段校验不能省略。Provider ordered_ids 必须等长、唯一、已知、完整，所有身份匹配才接受；缺少、重复、多出或部分排序一律丢弃，文本/跨度/种类不可改变。

### 6.2 原子安装显示顺序

**已确认的产品行为（2026-10-13）**：尚未主动导航时，合法 AI 重排更新自动首选；Space 选择这个高亮 CandidateId。用户主动导航后保留其选择，撤销旧预测；当前组成不再发起自动 ranking。该决定改善普通「键入→空格」路径，同时保留用户已经明确选中的候选。

显示快照含完整 `display_order: [CandidateId]`，未重排时为 L1 原序。安装合法排列前再次确认当前身份、`selection_origin` 仍为自动、没有选择提交正在执行；创建 owned 新顺序、新 order_revision、candidateRevision、对应 highlight ID 和布局，清 RowChain/slice/旧 visible payload。自动高亮取新 display rank 0 的 CandidateId；不得保留旧裸 index 或遗漏 Select 映射。新 L1 组成或候选集合更新时撤销过期身份，再按新快照建立自动首选，不把原组成的用户选择 ID 套到新集合。

新 geometry、编号行、可见集合、highlight 与顺序作为一个不可变展示快照切换；准备期间仍使用旧完整快照。只有 UI 已接收且唯一 selection gate 切到同一版本后才允许选择，不能先画新词再保留旧数字映射。中间 FFI/view 帧只构建，不写文档，不重新消费 frame.commit。失败则保留上一合法显示快照；新 L1 集合产生时先显示 L1，不把旧顺序套在新集合上。

### 6.3 query / view / 数字 / Space / 鼠标

AI 开启后的 façade 所有 slice/view 均在同一**显示 rank 空间**工作，完整缓存有 ID 与 base_index 映射。不能 Swift 排可见一页、Rust query 仍按旧 L1 顺序；旧底层 query 若保留 L1 base 空间，必须仅在 façade 内部使用并显式命名，普通 UI caller 不得混用。

- 分页、实际行导航、收展按当前 display_order 前向装箱，沿用既有完整行与容量/编号规则；新 order_revision 清行链，从合法边界重建。
- 数字 1–9 选择当前可见高亮行对应 slot（竖排为当前页），不足项消费但不提交，不能跨行或落到 Continuation。
- Space 选择当前可见高亮 CandidateId，永不接受 Continuation；Enter 保持原有 L1 语义，不增加续写接受。
- 鼠标/AX 从按下时 visible snapshot 生成带身份、order_revision、CandidateId、display rank 的载荷。鼠标按下后重排使旧载荷 stale，不按新 rank 重解释。
- 所有来源共用唯一选择 gate：校验 client/session/activation/handle、AI与帧代际、候选/布局/顺序版本、可见集合和 ID-rank 一致性，解析 ID → base_index，在同一宿主事务内调用正常 Engine Select。
- stale 一律消费/拒绝、不写文档、不 replay。正常 Select 仍走原 commit/Learner 管线，AI 不直接 insert 候选文本，不改变同文本学习身份。

安装排序只改变显示版本，不改变 Engine 的基准数组；真实 selection mapping 是必需接缝，而非“UI 重排后把 display index 直接传 Select”。导航期间推进输入 generation，既有排序可作为同一 L1 集合的已安装展示保留，但在途旧 B 结果必须失效，不能靠修改其 generation 重放。

## 7. Continuation：独立对象与明确接受

Continuation envelope 至少含 continuation_id、request_id、generation、session/activation/handle、composition/context/L1 candidate 身份、anchor_candidate_id 或已提交自产段 ID、原锚点摘要、文本、一次性 acceptance nonce。不能只用当前 `Continuation.generation` 字段替代这些绑定。

输入过程中，以排序完成后或用户主动选择的当前高亮、能够覆盖完整剩余组成的合法 L1 候选作为续写前缀锚点；Provider 只返回该前缀后的 suffix，不替代候选本身。ranking 失败/超时/容量跳过时可使用仍有效的 L1 首选。无全跨度锚点或锚点无法验证则不显示，不猜一个词级候选把残余拼音丢弃。

Continuation envelope 还须绑定 `anchor_revision`。新首选 ID 与旧锚点不同时，必须撤销旧锚点的排队/在途/可见 Continuation，再由唯一 Scheduler 对新锚点调度本地续写；不得把旧后缀贴到新首选上，也不得替换旧请求身份复活结果。正常首版调度在 ranking 终态后才请求续写，避免预先生成旧首选的结果。自动首选更新只推进显示/锚点版本；用户改变高亮/组成/上下文则推进 generation，旧结果立即过期。续写完成不触发再排序，无循环预测。

UI 在候选列表之外显示「AI 续写」与明确「接受续写」/关闭控件，无普通候选编号；不作为 inline marked text，不进入 ordinary candidate AX tree 或 hit/number mapping。此版仅显式点击独立接受控件，不新增未经用户选择的 Tab/数字/Space 快捷键。正常继续输入、Escape、切焦点、安全输入隐藏续写。

接受时再次检查所有身份、当前锚点 ID 与原文、目标 marked range / 光标和一次性 nonce。组成中接受是一项完整的宿主接受事务：先证明锚点全跨度与精确 marked replacementRange，预留并消费 nonce；正常 Engine Select 产生锚点 commit，但此显式接受动作先收集其 owned 值，不先执行普通 insertText。唯一文档 publisher 在确认 commit 与冻结锚点一致后，以 `anchor_commit + suffix` 对已验证 marked range 做**一次**平台写入；原 commit 被该接受事务消费，不能再走普通提交或另做第二次追加。正常候选 Select 与 Learner 归属保留，suffix 不成为候选。若任何前置条件不能证明，禁用接受；不得先写半个候选再猜位置追加。平台写入结果未知按 §8 的 Unknown 规则处理，不重试、不宣称跨进程原子成功。宿主不支持可信插入范围时只隐藏/拒绝接受，L1 仍可正常选词。

若针对已提交自产段显示续写，只能在记录的段尾、当前 selection 为零长度、原段仍可验证时追加；不替换任意应用文本。接受动作推进 generation/context，取消旧 B/C，记录新增自产段；重复点击不产生第二次追加。生成文本不是拼音候选，不冒充候选学习记录。后续计划须为 Engine commit 与平台写入的单次消费补集成测试，不能把逻辑效果当成跨进程原子写入保证。

## 8. Track C：双预览、UTF-16 范围与一次性事务

### 8.1 状态机

| 状态 | 事件与下一状态 |
|---|---|
| Idle | 用户显式选择「调整所选文本」，检查非安全目标、非空有界 selection、无 composition，捕获本地原文与目标 → SendPreview |
| SendPreview | 展示实际脱敏 payload、意图、目标 endpoint/model 与敏感信息警告；取消→Cancelled；明确点击发送且重新验身份/配置→Scheduled |
| Scheduled | Scheduler C 优先，取消 B，经最终 privacy 闸门产生唯一 ProviderRequest → InFlight；不以 300ms 防抖代替用户授权 |
| InFlight | 取消/目标或隐私改变→Cancelled/Stale；超时/错误→Failed；匹配且合法成功→ResultPreview |
| ResultPreview | 显示原目标与结果、可写回/仅复制原因；取消→Cancelled；明确点击复制只写剪贴板；明确点击应用且可证明范围→ApplyReserved |
| ApplyReserved | 消费 apply_nonce，再做平台最后一刻验证；成功调用一次精确替换→AwaitAck；校验失败→Rejected（零写入） |
| AwaitAck | 确认目标写回→Applied；结果未知→Unknown；均为终态，不自动重试或回退删除 |
| Applied/Cancelled/Stale/Rejected/Failed/Unknown | 不可再应用；释放文本/授权/请求；继续 L1；需重新操作才建立新事务 |

请求配置或意图、payload 发生变化必须回到新的发送预览重新确认，不沿用旧授权；无透明自动重试。`ConfirmSend` 只授权本次脱敏 payload 的一次发送，不授权结果应用或后续云端请求。C 提交后继续键入会推进 generation，旧结果必须丢弃，不能“因为是菜单操作”忽略 generation。

### 8.2 选区 / 自产范围的权限

**Edit Transaction 是 Intent→Expression 的受限应用凭证，不是对宿主文档的编辑所有权。** 仅记录灵犀本会话自产且可证明范围的提交及来源，改写只回退/替换这个范围，验证 generation、光标/选区、原文、目标与一次性权限；不得读整篇文档做 diff 重写。无法证明的文本仍可成为显式 Rewrite 的发送/预览目标，但不能因此获得写回权。

**两道门**：replacementRange 可验证是必要条件；根宪法的「只修改本输入法产生的文本段」仍是额外必要条件。显式选区允许读取这段有界文本并做预览/发送，不自动证明它由 Lingxi 产生。

- `OwnedSegmentTarget`：仅在本会话中记录且仍可证明的自产段，或选区完全落在可证明自产段内。写回最多该显式选区，不跨出自产边界、不跨段拼接猜测。
- `ExplicitSelectionTarget`：用户主动选择但无法证明来源的文本，可在双预览后复制结果；即使 NSRange 可读，也不授予写回权限。
- 丢失自产记录、client 无法读回精确子串、存在 composition、选区越界/来源未知时禁用「应用」并显示原因。将来若要允许任意来源的可验证选区写回，需另行修改根约束并获批准，本稿不作该扩大。

自产段记录只含当前会话的有界原文、UTF-16 range、session/activation/client/handle、提交序号与 revision；无法取得提交前插入范围或写后验证则不记录为可写回。普通 Engine commit 能成功不等于宿主范围已得到证明。外部编辑、光标/选区变化、失焦、重激活、reset/security、记录容量淘汰一律撤销该范围，不通过扫描全文恢复。

### 8.3 UTF-16 replacementRange

宿主唯一坐标是 IMK 文档中的 `NSRange(location, length)`，单位明确为 **UTF-16 code units**，不是 Swift String.count、UTF-8 bytes、Rust 字符数或 line/column。逻辑 Rust payload 用固定宽度 offset/length 标量及 target revision，不出现 NSRange/Apple 类型；旧 `Cursor` 不可未经映射直接复用。

捕获与应用均需：

1. location != NSNotFound，length > 0，checked location+length 无溢出，可转换到平台整数范围。
2. 当前 client/session/activation/handle 存活且匹配，输入 generation 与 target/transaction revision 未变；宿主 selectedRange 精确等于冻结范围，不能仅检查光标仍在同一文档。
3. 只对该 range 请求 attributedSubstring；返回字符串的 utf16.count 必须等于 length，且 Unicode 边界合法。代理项、组合音标、emoji ZWJ 等不能被切半；范围无法证明边界则拒绝，不读全文补证明。
4. 目标仍在已验证自产段内，原文与冻结原文精确相同；摘要只是快速检查，不替代逐值比较。模型输出的 range/digest 不能作为证明。
5. secure input 关闭、无未提交 marked text、平台能力属于已验证可精确 replacementRange 的应用/控件组合；预览关闭引发的焦点变化也须重新验，不自动重绑定新 activation。

最终只调用一次 `insertText(result, replacementRange: frozenRange)` 的等价 IMK 精确替换，绝不使用 NSNotFound 或“当前选择”隐式目标作 fallback。验证和调用间不得 await、泵嵌套 modal run loop 或让其他宿主动作穿插。平台客户端本身仍可能在进程外修改文档；IMK 无通用 compare-and-swap，故不能宣称任意应用的线性化写入。

只在 mock 与受控真实应用确认其范围语义后启用该组合的应用按钮；不能能力探测失败仍尝试写入。调用前消费 nonce 防重复；成功后有界读回新范围与预期文本以记成功。IMK 调用不提供可靠成功回执或读回失败时标记 Unknown，提示核对，撤销自产证明、不重试、不自动反向回滚。未应用前失败原文保持不变；已尝试而状态未知不能声称“已原子回退”。

### 8.4 结果与隐私

结果预览有明确「应用」「复制」「取消」，默认取消；不得将 Enter/关闭窗口解释为应用。未验证来源或范围时只有复制/取消。空白/超限/非法编码结果拒绝；相同原文可视为无变化，不发替换。应用只替换用户看到且确认的完整 result_revision；流式结果、迟到另一个结果不更新已确认文本。

脱敏占位符保留在结果中，不自动将邮箱/号码等原秘密反填进模型文本；用户在结果预览看到真实将应用的内容。文本目标变化后结果必须撤销，不能把 stale 渲染成仍可应用；复制允许的也必须是当前有效预览，secure input 立即清除。

## 9. Wokey、脱敏、配置与安全输入

### 9.1 仅显式 C 的网络边界（原切片；2026-10-15 Cloud B 例外见 §13 和完整设计）

Swift Wokey adapter 仅接受 registry 已授权的 `Track C + ConfirmSend`；B/普通 TextEntry/缺预览授权一律拒绝，route 的默认分支不得上云。云端 body 仅用户确认的脱敏选区与固定意图指令，不含 ContextBuffer、宿主全文、应用/用户主键、client/activation、原文或 Keychain 信息。

原型默认 `https://api.wokey.ai/v1` / `gpt-6-luna` 仅为可配置初值，不保证模型存在、支持或质量。endpoint/model 是非秘密配置，key 仅存 Keychain（现有 service `com.lingxi.inputmethod.cloud-ai`、account `wokey`）；key 不进 Rust、UserDefaults、UI 回显、日志、Git 或报告。endpoint 改变必须重新确认并避免把 Wokey key 发到任意新 host；初版只允许已确认的 Wokey HTTPS origin，其他服务配置需要独立凭据绑定与批准，不借原型自由 endpoint 扩大 Provider 范围。

HTTPS + 系统 TLS 校验，拒绝 http/URL 用户名密码/query/fragment 与任何重定向，Authorization 不可跨 host。沿用 ephemeral URLSession、无 cookie/缓存，不持久化请求/响应/原文；只保留必要非敏感状态码、耗时、usage 元数据。原型 30s request timeout 是既有配置，不代表新验收预算；新 deadline 必须由 Scheduler 与 host timer 管理并在计划冻结。401/429/5xx/TLS/网络/JSON 错误可诊断但不能日志输出 response body 或密钥；重试只能新一次显式发送预览。

### 9.2 发送的精确授权

本地遮蔽邮箱、链接与长号码，PII 规则后续经测试维护；姓名/地址/语义敏感信息无法保证识别。发送预览明确告知这一局限和“请求会离开设备”。两次脱敏不能偷偷改变用户已确认内容：第二次防御校验若产生不同 payload，返回预览重新确认；wire user text 必须与已确认冻结文本精确一致，所有额外指令字段必须为固定已审阅内容。脱敏失败、空白或容量超限拒绝发送，不以原文 fallback。

Wokey cloud API key 可能长期有效，不是短期匿名 session token；仅 HTTPS/ephemeral 客户端不能证明服务端不留存、不训练、不关联账号，也不能保证取消后服务器已停止处理。**根宪法「极短生命周期 session token、不携带用户身份主键、推理侧不落日志、数据随连接释放」仍有效**；用户选择 Wokey 仅确定显式 C 路由，不批准绕过这些红线。cloud 与该凭据/服务端要求的兼容方式仍待用户裁决与独立核验；未解决不得以风险告知或客户端实现宣布正式 C 可交付。相关供应商政策未取得可核验证据前，界面与交付说明不得声称这些能力。禁止提供方原始错误/响应作为遥测上传；只允许既定非敏感 usage 等元数据。

### 9.3 安全输入

沿用既有 SecureInputState / SecureInputPolicy，并把未知敏感目标按禁止 AI 处理。进入密码/secure 时：立即撤销 generation 与全部 B/C、请求/预览/Continuation/apply nonce，清上下文和自产文本记录；不采集文本、不发模型、不读 key、不联网、不展示文本/AX。保留本地 Track A，学习与文本候选面板按既有安全策略关闭。

检查在采集前、调度前、实际 URLSession resume 前、deliver、显示、复制/应用前都执行。隐私变更事件进入唯一串行状态机，并由 Swift 对 queued network task 再闸门；取消只保证本地后续不消费，不宣称撤回已经上网的请求。退出 secure 不恢复旧请求/旧预览，只从新非敏感输入建立新会话。平台无法可靠判断目标是否敏感时禁用 AI；安全检测实测不足不能声称全应用密码保护已覆盖。

## 10. 失败降级矩阵

| 情况 | 行为 |
|---|---|
| 设备无 FM / 系统模型不可用 | 完整 L1；B 双通道禁用；不会自动 Wokey；非安全环境显式 C 仍可单独使用 |
| B 拒答/格式错/超时/全表超限 | ranking 保留 L1 或当前已验证显示序；失败 Continuation 不显示；不创建云端请求 |
| 新组成/维护使集合变更 | 丢旧排列/ID/续写，先 L1，再新 B debounce |
| stale / duplicate / cancelled deliver | 零副作用，metadata 计数，不渲染 |
| Keychain/网络/配置/脱敏不可用 | C 失败或停在发送前，不泄露原文，正常 L1 |
| 用户取消发送/结果 | 零网络或零写回；回收授权与文本 |
| 选区不是自产/范围不能证明/客户端不支持 | 当前有效结果只允许明确复制/取消，绝不插到当前光标 |
| 应用前目标/generation/secure 不匹配 | 拒绝或撤销预览，零写回 |
| 一次写入已尝试但回执未知 | Unknown，提示核对，禁止自动重试/回滚，不报告已成功 |
| 焦点切换、重复 activate、handle 销毁 | 所有旧 callback/计时器/载荷失效，清临时数据；不提交遗留 AI 文本 |

## 11. 测试与验收门

此节为未来实施必须提供的证据，**不是此次文档修订已运行的测试**。固定件不得用 GPL 数据、用户选区、真实 key 或生产响应。

### G0：契约/API 与实施授权

逐节审阅本稿；批准后另写 writing-plans/TDD 计划。首先验收产品语义：Intent-Aware 三层职责、Keyboard→Intent Bus→Text Entry/Rewrite→Expression 切片、未来 Voice/Clipboard/Action 非目标、A/B/C 权限路由与完整 L1 退化，不能只验收「重排成功 + 菜单有结果」便宣布完整 AI 架构成立。

冻结 Intent/source/output-plan 到既有领域类型和 AI 扩展 ABI/API 的映射、身份转换、payload 总容量、context/cache 策略、Continuation 接受 commit 管线与 C ApplyPermit/Ack；冻结 B/C timeout 与资源/延迟预算。裁决 §12.1 产品问题及 Wokey 凭据/供应商隐私与根约束的兼容性。未冻结不得由实现者猜 tag/size 或宣布可交付。不得修改旧导航预算或解除 main/install/native checkpoint。

### G1：Rust 纯状态机与属性测试

- Intent/source/operation 分离；菜单映射同一显式 Rewrite 状态机，Text Entry 不隐式升级 C；未支持 Voice/Clipboard/Action 拒绝派发，Expression result 不自带写入权限。
- B 双槽同 cohort、防抖合并、不每键请求；C 优先；倒退/提前/重复 timer；成功/失败/超时/取消槽位释放，有界 registry。
- Context/cache 的 session/generation/target/privacy 隔离、容量与清除；未批准的缓存不复用结果，cache hit 不绕过校验或云端授权。
- request_id/generation/session/activation/handle/operation/provider/context/composition/候选/target 任一不匹配零副作用；重复成功、取消后成功、销毁迟到均不能复活。
- 全排列、同文本异 ID、未知/重复/缺失 ID、非法编码/容量、512/513 全表边界；模型不能修改 text/span/kind。
- Continuation 不进入候选或候选统计，锚点改变失效；自动重排先确定 AI 首选，再生成该锚点续写；ranking 失败/超时/容量跳过可对合法 L1 锚点续写；旧锚点结果乱序到达不得显示，nonce 重复拒绝。
- L1 候选 A/B/C、AI 排列 B/C/A：自动高亮 B、Space 正常 Select(B)、Learner 归属 B；用户主动选 A 后旧 ranking 不安装，Space 仍 Select(A)。自动排序/续写终态不循环派发 ranking，主动导航后同组成不自动排序。
- C 两次授权、一次性 apply、Cancelled/Stale/Unknown 不重试；自产来源与精确范围证明不可略过。
- source/dependency guard 证明 Rust 没有网络、系统 API、线程、时钟/Tokio，Engine Track A 不调用 Provider；遵守 `core/CLAUDE.md` 热路径依赖白名单、unsafe 仅 format/ffi、非测试 unwrap/expect 禁令与既有 I/O 边界，SentenceScorer/Learner 接缝不被移除。

### G2：FFI / Swift / 竞态闭环

- byte 所有权、nextcall 借用、size/version/tag/NULL/溢出、panic containment，staticlib/header/bundle 身份一致。
- Ranking 安装、slice、set_view、RowChain、geometry、visible snapshot 同一排列版本；按显示 ID 提交真实 base candidate，学习归属不变。
- 重排前后：翻行/分页/收展/方向/Tab、数字1–9、缺槽数字、Space、鼠标/AX提交一致；鼠标按下→重排→回调拒绝，单个用户动作只有一次正常 commit。
- 同客户端重激活、client 指针复用、handle 重建、预览 modal 期间焦点改变、timer 与 completion 竞态、导航后迟到 B、C 中继续输入全部失效。
- Continuation 独立展示/AX/hit；Space、普通数字、Enter、Tab不能接受；显式接受验证全跨度锚点、无残余拼音丢失、重复点击不追加。
- Mock IMK：中文/ASCII/emoji（代理对、ZWJ）/组合音标/换行，证明 UTF-16 坐标；NSNotFound/溢出/子串长度不符/边界不合法/外部编辑/非自产/无回执均按规定降级。
- 严格并发编译；后台任务不访问 IMK/主线程对象，不持 C 指针跨 await；应用最后验证到 insertText 无 await/no nested modal。

### G3：隐私与网络否证

2026-10-15 修订：下列 B 零网络断言适用于 Local/AI 关闭/无可用前文/未授权 Cloud/隐私拒绝等分支。已获授权且通过全部 gate 的 Cloud B 可按唯一 Scheduler 每 cohort 的 operation 配额发请求；请求带脱敏后的有界必要字段，取消/超时/无效结果不能自动补发、切 Provider 或变成 C。最终网络计数与隐私验收须区分这两个模式，详见完整设计 §7、§9。

MockURLProtocol/注入 Provider 覆盖：普通输入、候选提交、停顿、B 不可用/超时、secure 进入、用户取消发送，**在上述零网络分支中网络请求数全部为零**。显式 C 仅一次确认 payload；再次脱敏变化必重新预览；401/429/5xx/302/TLS/非法 JSON/超限响应与取消均无原文泄露、不自动重试。key 不进 settings/日志/UI/Rust；endpoint换 host 不复用旧授权或泄漏 key。

### G4：真实平台和退化验证

使用许可干净合成文本分别测试 macOS 26+ FM 可用和不可用设备/配置、AI关闭、断网、secure；记录设备/OS/模型 availability、build commit/prompt revision，不保存输入内容。实测候选重排、独立续写、本地执行与 L1退化。C 在受控应用/控件矩阵逐项验证选区读回、UTF-16替换、原文边界不越界、Keychain/网络权限与 UI焦点；只有验证过的组合才可启用应用，其他复制-only。不能将 TextEdit 一次通过推导 Notes/Safari/Xcode/任意应用通过。

### G5：性能、质量与交付声明

AI 开关对照测 Track A engine p99≤5ms，另测 FFI/Swift owned copy、队列、布局、双通道取消/内存峰值与请求完成时间；遵守既有导航 frozen scope/baseline，不混入新数值偷换旧证据。模型排序质量与续写质量按预先登记的合成样例及 OS 回归矩阵评估；无预冻结预算只报观测值，不能声称达标、不退化或 ship-ready。

按实际变更运行 `cargo fmt --all --check`、相关 ai/ffi/engine tests 与 clippy、Swift focused/full suite、mock transport 与平台手测；Cargo 每条命令遵守共享锁、串行与≥4GiB资源门禁。不把原型10项 focused tests或历史 release build报告算作新 runtime 通过。安装/main合并必须另过既有人工checkpoint，本次仅未提交的文档修订，不执行这些步骤。

## 12. 不能声称的能力与后续边界

- 不能声称候选重排与菜单改写等于完整 AI 架构，或 Keyboard 切片已实现 Voice/Clipboard/Action/Agent、通用意图理解、翻译/回复/语音精炼；统一 Intent→Expression 责任模型不等于全功能实施。
- 不能声称 Apple FM 在所有 macOS 26 设备都可用、无模型设备也有 B、系统模型输出总合法或 OS 更新不需回归。
- 不能声称普通输入可安全自动上云；本稿明确禁止，包括 B 失败 fallback。
- 不能声称正则完整脱敏、HTTPS 等于服务端不留存、不训练、匿名；长期 cloud 也不是短期 session token。
- 不能声称任意应用可读选区/原子写回，或 Rust EditTransaction 就证明 IMK 范围正确；没有宿主证明只有复制/拒绝。
- 不能声称明确选区等于自产文本，不能以本稿授权任意来源写回；不能读全文、跨应用历史、用辅助功能绕开范围验证。
- 不能声称 Continuation 是普通候选、能通过 Space/数字接受，或重排只改 UI 无需同步真实 Select。
- 不能声称本文件意味着代码已实现、真实模型/平台测试已通过、性能预算已通过、main/install/native门禁已解除。

### 12.1 已确认行为、首版工程提案与实施前冻结项

- **默认首选已裁决**：采用 AI 更新自动首选、用户主动导航后保留其选择；旧「高亮始终跟原 ID、仅展示排序」方案撤回。此项不再请求用户确认，§3.2/§5–§7/G1–G2 同步生效。

- **C 改写意图的首版工程提案**：只提供固定的「保持原意、修正明显表达问题并使文字自然」目标，不增加风格菜单或用户自定义指令。固定完整指令随发送预览可见，并与确认 payload 一起冻结；不据此新增翻译/回复功能。这是主 Agent 的范围建议，随整份设计确认，不标为用户先前已选。
- **Continuation 首版工程提案**：先交付组成中的全跨度锚点续写，使用独立区域、完整文本换行与显式接受/关闭控件；拒绝超过 §5.3 容量的结果，不截断后自动接受。已提交自产段后的续写只保留 §7 的领域边界，首版不派发该类请求；后续独立扩展。Space/普通数字不接受的铁律保持。
- **C 应用覆盖的首版工程提案**：先以受控 TextEdit 普通文本控件作为真实范围验证目标，其他应用默认复制-only；受控目标仍须逐项证明自产范围、UTF-16 边界与写后读回，测试失败即保持复制-only。Unknown 明确提示用户核对实际文档，不提供自动重试。未测试前不启用应用。
- **Wokey 与根隐私约束兼容**：长期 cloud 与极短生命周期 session token、供应商推理不落日志/连接释放要求须在正式 C 启用前解决与核验。该项不阻止隔离 mock 的状态机、FFI 和 Provider 接缝设计/测试，但阻止将临时直连原型升级为正式云端可交付能力；不能用风险告知替代，也不自动修改根宪法或更换已选路由。
- **工程冻结项**：API/ABI、总 payload 容量、B 双阶段与 C timeout、内存/功耗、宿主附加延迟和质量验收值在设计确认后形成明确提案并于实施计划冻结；首版文本结果缓存关闭，不进行跨请求文本复用。研究延迟区间不作为已达标数字，既有导航预算不变。

后续顺序：逐节确认设计 → 裁决产品问题与隐私兼容 → 冻结未定 API/总容量/context/cache/timeout/性能预算 → writing-plans → 经批准的独立 worktree TDD实施 → 独立审查与可复现门禁 → 人工checkpoint。未经这条链不得把文档承诺提前变成生产行为。此次仅文档修订，仍未提交，不运行上述实施测试。

## 13. 2026-10-15 修订：Track B L2 暂以云端 Provider 为默认实现

用户决定：在本地 AI 达到产品质量门槛前，Track B 的 L2 暂时使用云端 AI；本地 AI 与云端 AI 通过设置切换。该决定取代本文件之前「Track B 本地 Provider」及「普通输入不上云」的产品选择，但不改变三轨边界与隐私红线。

- `Cloud` 是当前暂时默认的 L2 Provider 模式，`Local` 是用户可选模式；模式由设置持久化，并经 `ConfigChanged` 和递增的 config revision 进入 Rust `Scheduler`。旧请求和旧结果必须按 generation/config revision 丢弃。
- Cloud L2 只能对 L1 已生成的完整合法候选重排，或在有当前键入错误证据时返回受 Rust 校验的 `CorrectionCandidate`，并可生成独立 Continuation；不得自由生成、删除或修改 L1 候选，不得让模型文本直接进入 Engine。Continuation 不进候选列表，空格永不接受。
- Cloud L2 仍是 Track B 异步请求，不进入 Track A 同步按键路径；Scheduler 仍是唯一 debounce、取消、优先级、隐私判断与 Provider 路由点，Swift 不创建第二套调度状态机。
- 安全输入、授权/Keychain 缺失、PII 脱敏失败、endpoint 不在白名单、断网、超时和 Provider 失败都禁止发出或安装结果；只回退到 L1，不自动切换 Local。只有用户在设置中选择 Local 才切换本地 Provider。
- 当前文档修订不代表 Cloud L2 已接通。Cloud Rank/Continuation Provider、设置 UI、Swift→Rust 配置事件、临时 session token、服务端日志策略与端到端验收仍是后续实施项。

## 14. 2026-10-15 修订：L1 立即显示，AI 异步补充纠错候选

用户补充确认：用户键入瞬间先显示 L1 候选，不能等待 AI 重排；AI 在后续输入间隔内异步完成重排或键入纠错候选补充。候选框的流畅性和 Track A 即时性优先于等待更优排序。

- 每次合法键入先同步返回并显示 L1 `Frame`；Track A 不复制候选表、不等待 Provider、不联网，也不因 AI 尚未完成而延迟候选窗。
- 第二个词形成可用前文后，Scheduler 才按 debounce 调度 Track B；Cloud/Local Provider 只处理已经显示的 L1 快照及有界上下文。
- AI 成功时以完整、原子、带 generation/composition/candidate revision 的显示快照更新顺序，或插入通过键入错误证据校验的 `CorrectionCandidate`；失败、超时、过期保留当前 L1。rank 与 correction 子结果分别校验，无纠错证据只拒绝纠错项，合法 L1 重排仍可独立采用。
- AI 结果到达前用户已经导航、选择或上屏时，用户动作优先；迟到结果零 UI、提交和学习副作用。未主动导航时，仍可按既定策略把合法 AI 首选更新为高亮首位。
- AI 更新不重新执行 Engine commit，不重放旧 `Frame.commit`，不改变普通候选编号和选择映射；显示更新与映射必须同一快照切换。

这项修订不改变 Track A、Scheduler 唯一调度点、generation/stale 校验、Candidate/Continuation 隔离或 L1 始终可用的约束。
