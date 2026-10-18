# Lingxi AI 引擎集成与输入后纠错设计规格

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：旧的 AI Engine 接线（L1 候选产生后异步重排）、Continuation/重排展示语义与输入后纠错调度；不得以旧接线作为新协议事实源。L2 只经当前 key proof 登记尾槽候选，联想独立显示，L3 自动纠正只做句界单字替换（1018 spec §6、§11）。
> - **继续有效**：Engine/FFI 分层、generation、错误传播和测试经验中与 1018 spec 不冲突的部分。
> - 本文历史身份与修订记录保留；不得以本文 §1 起的旧接线条款作为实现依据。

> 日期：2026-10-06
> 状态：设计稿，待用户书面审阅
> 范围：`core/` Rust 纯状态机、后续 `ffi/host façade` 组合边界
> 依赖：`2026-10-04-ai-design.md`、`2026-09-27-candidate-identity-design.md`、`2026-10-04-ffi-design.md`

## 1. 目标与问题定义

Lingxi 的 L1 确定性输入引擎负责解析按键、生成候选、上屏和学习；AI 负责在 L1 结果之上理解用户意图。本规格把两条用户可见能力连成完整契约：

1. L1 先产生候选，AI 异步重排当前候选，不参与按键同步路径，也不凭空生成候选。
2. AI 在当前输入会话内保存有界的 Lingxi 自有上下文，作为后续候选排序与纠错的依据。
3. 用户完成一段输入后，AI 可异步生成纠错建议；标点是强边界信号，但不是必要条件。
4. 纠错建议只在用户明确接受后写回，并且必须通过已有 Edit Transaction 的 generation、session、光标和目标范围校验。
5. 断网、AI 关闭、Provider 失败、Full Access 关闭或安全输入场景下，L1 仍完整工作。

本规格不改变 Engine 生成候选的确定性职责，不让 `ai` 依赖 `engine`，不把整篇宿主文档交给 Rust，不在 Rust 中联网、采音、启动线程、读取系统时钟或引入 Tokio/Rayon。

## 2. 现状与设计决策

### 2.1 已有基础设施

- `engine` 已有词库、bigram、个人 n-gram、候选生成、`Frame` 和 `Learner` 接缝。
- `Frame.candidates` 已能表达静态词、Owned 文本、覆盖键跨度和候选种类。
- `ai` 已有 `Generation`、`RequestId`、Track B/C、宿主注入时间、隐私路由、Provider request/result、Continuation、Edit Transaction 和语音会话过期隔离。
- `2026-09-27-candidate-identity-design.md` 处理的是同文本用户词的学习归属，不等同于本规格的异步候选结果身份；两者必须同时保留。

### 2.2 关键决策

| 问题 | 决策 | 原因 |
|---|---|---|
| AI 放在哪里 | 放在 `ffi/host façade` 组合层，或其对应的宿主驱动层 | `ai` 不依赖 Engine；Engine 不等待 AI；组合层才能同时看到 `Frame`、上下文和宿主光标 |
| 候选如何重排 | 只返回当前 L1 候选的合法排列 | 保证 AI 失败时可直接退回 L1，防止模型越权生成不受拼音约束的候选 |
| 候选异步结果如何匹配 | `Generation + CompositionRevision + ContextRevision + CandidateDigest` 四项共同校验 | 单独依赖 generation 不能防止同一 generation 内候选快照变化 |
| 上下文保存什么 | 只保存本输入会话中由 Lingxi 产生的有界文本段和必要统计 | 不读取整篇宿主文档，不跨应用拼接历史，不把隐私边界交给模型自行判断 |
| 无标点如何纠错 | 提交、停顿、发送、焦点变化均可产生边界；先给建议，不自动写回 | 聊天场景不依赖标点，同时避免未经确认改写用户文本 |
| 自动纠错走哪一轨 | 本地 Track B 只生成建议；云端 Track C 只由显式纠错/改写意图触发 | 维持 Track A 隔离和隐私/延迟约束 |
| 结果展示 | 候选重排属于候选区域；Continuation 和 CorrectionSuggestion 保持独立区域 | 防止 AI 续写或纠错污染普通候选选择语义 |

## 3. 总体架构与数据流

```text
KeyEvent
  │
  ├─ 同步 Track A ──> Engine ──> Frame(L1 candidates)
  │                              │
  │                              └─ host façade 建 CandidateSnapshot
  │                                      │
  │                                      └─ Scheduler Track B
  │                                             │
  │                         ┌───────────────────┴──────────────────┐
  │                         │                                      │
  │                 CandidateReorder                      Context update
  │                         │                                      │
  │                         └──── identity 校验 ──> 更新候选顺序
  │
  └─ Commit / pause / punctuation / send / focus change
                │
                └─ BoundarySignal ──> ContextBuffer + Scheduler Track B
                                             │
                                      CorrectionSuggestion
                                             │
                                  用户显式接受 ──> EditTransaction

显式纠错/改写/翻译 ──> Track C ──> Provider ──> generation 校验 ──> 建议或事务结果
```

`Engine::handle()` 不调用 `ai`。宿主在收到每个 L1 `Frame` 后，若满足调度条件，再将快照交给 AI；AI 结果只能作为新的展示快照，不得回写 Engine 内部词图或学习状态。

## 4. L1 候选快照与候选重排

### 4.1 快照契约

候选快照由组合层从 Engine 的 `Frame` 构造，逻辑结构如下：

```text
CandidateSnapshot {
    generation: Generation,
    composition_revision: CompositionRevision,
    context_revision: ContextRevision,
    phonetic: String,
    candidates: Vec<CandidateItem>,
    candidate_digest: Digest,
}

CandidateItem {
    id: CandidateId,
    text: String,
    key_span: u16,
    kind: CandidateKind,
    base_rank: u16,
}
```

`CandidateSnapshot` 不是 `engine` 的新 AI 依赖。第一版可由 host façade 解析 `TextRef` 后构造；候选文本必须是当前词典快照中可解析的 UTF-8 文本。`CandidateId` 是本次快照内稳定身份，不使用裸数组下标作为唯一校验依据。它至少由 snapshot 身份和候选内容派生，且在同一快照内唯一。

`CandidateDigest` 覆盖 composition revision、候选 id、文本摘要、`key_span`、`kind` 和 base rank。摘要只用于身份校验，不作为隐私日志或诊断文本输出。

### 4.2 Provider 输入输出

AI 候选重排请求必须携带：

```text
CandidateRankingInput {
    snapshot,
    context: ContextWindow,
    privacy: RequestPrivacy,
}

CandidateReorder {
    request_id: RequestId,
    generation: Generation,
    composition_revision: CompositionRevision,
    context_revision: ContextRevision,
    candidate_digest: Digest,
    ordered_ids: Vec<CandidateId>,
    confidence: Option<Confidence>,
}
```

`ordered_ids` 必须是当前候选集合的完整排列。以下任一情况整条结果丢弃，不部分应用：

- 数量不一致；
- id 重复或未知；
- generation、composition revision、context revision、digest 任一不匹配；
- Provider 返回非法分数、非法 UTF-8 或越过容量上限；
- 当前隐私状态不允许该请求。

AI 不得：

- 添加 L1 未生成的候选；
- 删除 L1 候选；
- 修改候选文本、`key_span`、`CandidateKind` 或 Engine 的 preedit；
- 直接调用 `Engine::select` 或改变学习记录；
- 把 Continuation 当作普通候选插入。

重排成功后只生成新的展示顺序。用户选择的候选仍通过原有 Engine 选择逻辑上屏，`Learner` 记录真实选择身份；`2026-09-27-candidate-identity-design.md` 的同文本用户词规则继续有效。

### 4.3 调度与退化

键盘每次按键都可以刷新 L1 Frame，但不得每次按键都启动 Provider 请求。组合层按以下条件合并请求：

- composition revision 改变后进入 Track B debounce；
- 新快照替换旧快照时，逻辑取消旧 request；
- 同一时刻最多一个候选重排 pending request；
- 旧 Provider 即使无法物理取消，迟到结果也必须按四项身份校验丢弃；
- L1 Frame 始终先展示；AI 只更新仍然匹配的当前 Frame；
- Track B 失败、超时、隐私收紧或本地模型不可用时保持 L1 原顺序。

初始 debounce 采用已有规格的 Track B 范围 50–150ms，具体值由宿主配置和后续可复现测量确定。AI 重排不得阻塞 `Engine::handle()`。

## 5. 有界输入上下文

### 5.1 ContextBuffer

`ContextBuffer` 属于 `ai` 编排状态，由组合层在输入边界事件发生时更新：

```text
ContextBuffer {
    session_id: InputSessionId,
    revision: ContextRevision,
    segments: Vec<ContextSegment>,
    bytes: usize,
    last_boundary: BoundaryKind,
}

ContextSegment {
    text: String,
    source: Source,
    generation: Generation,
}
```

第一版只保存最近有限窗口，建议上限 4096 UTF-8 字节、最多 64 段；超过上限按完整段淘汰，不截断单段。上限必须集中在 `ai/src/constants.rs`，并通过容量测试锁定。

Provider 不直接持有或修改 `ContextBuffer`。每次请求从当前 Buffer 生成只读、已按容量裁剪的快照：

```text
ContextWindow {
    revision: ContextRevision,
    segments: Vec<ContextSegment>,
    bytes: usize,
}
```

`ContextWindow` 只随具体 request 传递；请求建立后 Buffer 的变化不会修改已发出的快照，Provider 结果必须匹配快照对应的 `ContextRevision`。

上下文可以包含：

- Lingxi 本次输入会话产生并确认上屏的文本段；
- 当前未提交候选对应的有限 preedit 摘要；
- 必要的输入源和边界元数据。

上下文不包含：

- 整篇宿主文档；
- 密码框或安全输入文本；
- 跨应用拼接的输入历史；
- 云端响应原文日志；
- 未经用户操作读取的剪贴板内容。

### 5.2 生命周期

以下事件递增 `ContextRevision`，并使旧的候选排序和纠错结果失效：

- 新的 Lingxi 上屏段加入上下文；
- 用户清空或重置输入；
- 应用/输入框焦点改变；
- 安全输入开启；
- 宿主结束当前输入会话；
- 明确替换或删除目标文本。

上下文只在设备内存在，默认不落盘。用户学习数据仍由 `Learner` 的既有持久化契约负责，不把 `ContextBuffer` 混入学习 TSV。

## 6. 输入边界与无标点纠错

### 6.1 BoundarySignal

宿主向组合层报告结构化边界，不要求 Rust 猜测宿主全文：

```text
BoundarySignal {
    kind: BoundaryKind,
    now_ms: u64,
    target: TextTarget,
    explicit: bool,
}

BoundaryKind:
    CandidateCommit
    Punctuation
    QuietPeriod
    SendAction
    FocusChange
    ExplicitCorrection
```

`Punctuation` 是强信号；`CandidateCommit` 后的 QuietPeriod 是聊天无标点场景的主要信号。QuietPeriod 由宿主持有 timer，Rust 只接收注入的 `now_ms` 和事件，不创建 timer。

同一目标的多个边界事件应合并，避免连续标点或快速输入发出多个请求。目标改变、generation 改变或上下文 revision 改变时，旧建议失效。

### 6.2 CorrectionSuggestion

纠错建议是独立对象，不是 Candidate，也不是 Continuation：

```text
CorrectionSuggestion {
    suggestion_id: SuggestionId,
    generation: Generation,
    context_revision: ContextRevision,
    target: TextTarget,
    original_digest: Digest,
    replacement: String,
    confidence: Confidence,
    origin: CorrectionOrigin,
}
```

`TextTarget` 只允许指向本输入法记录的最近文本段或明确的有界组合段；第一版不读取整篇宿主文档做 diff。`replacement` 受单条文本和总请求容量限制。

本地 Track B 只生成建议，不自动应用。宿主可按置信度展示轻量提示；低于阈值的建议直接丢弃。用户不接受时建议自然过期，不产生 Engine 或 Learner 副作用。

### 6.3 事务应用

用户显式接受后，组合层创建或完成一个 `EditTransaction`，应用前必须验证：

1. transaction generation 等于当前 generation；
2. session 与当前输入会话一致；
3. anchor/head 与宿主当前目标一致；
4. original digest 与目标原文一致；
5. suggestion 尚未应用、取消或过期。

任一检查失败，事务进入 `Stale` 或 `Rejected`，不部分写回。成功应用只替换目标段，并产生一个新的 generation；后续旧候选、旧纠错和旧 Provider 结果全部失效。

## 7. Track C 与显式意图

Track C 只接受用户明确触发的纠错、改写、翻译、回复或 Agent 操作。普通键盘输入、候选提交、语音 partial、标点和 QuietPeriod 都不能直接进入云端 Track C。

显式 Track C 请求可以携带同一 `ContextWindow`，但隐私路由必须先执行：安全输入、Full Access 不可用、用户未允许云端或脱敏失败时，不生成云端请求。云端请求保存原始目标段只用于失败回退，并在请求结束后释放；Provider 输入使用脱敏后的文本。

现有语音路径中“每个 Final 自动触发 `dispatch_voice_final`”与此规则冲突，后续实施必须改为：语音 Final 先完成本地结果；只有用户显式要求语音精炼时才发 Track C。

Track C 成功结果也不能直接覆盖宿主全文。它必须转换成带 generation、目标范围和原文摘要的建议或 Edit Transaction 结果。

## 8. Provider 与公共结果统一

现有 `ProviderRequest` 只有单个 `input`，需要扩展为结构化的 operation payload，至少区分：

```text
ProviderOperation:
    CandidateRanking(CandidateRankingInput)
    Correction(CorrectionInput)
    Rewrite(RewriteInput)
    Action(ActionInput)
```

`ProviderRequest` 需要携带 operation 对应的只读输入快照，以及受限的结构化输出或文本，并保留 `request_id`、`generation`、`track`、usage 和状态。业务层只依赖 `LanguageModelProvider`，不写死 Apple Foundation Models 或具体云端模型。

`ProviderCapabilities` 必须能表达 Provider 支持的 operation 和 Track；不支持的请求在发出前被拒绝或退回 L1，不等到 Provider 返回未知错误。

候选重排、纠错建议、Continuation 和显式 Track C 结果统一进入宿主可消费的结果集合，但仍保留不同的领域类型和展示语义。禁止通过 `String` 状态或自由字符串错误码承载全部语义。

## 9. Generation、身份和隐私不变量

所有异步结果必须同时满足：

- request_id 存在且未被回收；
- generation 与 request 记录一致；
- operation 与当前目标类型一致；
- candidate ranking 额外匹配 composition revision、context revision、digest；
- correction 额外匹配 target、original digest、transaction 状态；
- session（适用时）仍是当前会话或合法墓碑；
- 当前隐私状态仍允许结果产生副作用。

不满足时结果必须零副作用：不能更新 UI、Engine、宿主文档、学习数据、ContextBuffer 或创建新请求。

任何请求都必须受容量上限保护。错误、统计、日志和诊断不能包含用户文本、完整上下文、完整 Provider 输出或剪贴板内容。

## 10. 模块边界与清理

建议新增或调整以下模块，实际文件以实施计划为准：

```text
core/crates/ai/src/
├── candidate.rs       候选快照、CandidateId、重排结果校验
├── context.rs         ContextBuffer、边界和容量
├── correction.rs      CorrectionSuggestion、纠错结果生命周期
├── scheduler.rs       统一 Track B/C、防抖、取消和优先级
├── provider.rs        结构化 operation 与 capability
├── transaction.rs     复用并扩展已有 Edit Transaction
└── runtime/           统一记录 request、generation 和结果
```

组合层负责：

- 将 Engine Frame 转成 CandidateSnapshot；
- 解析 `TextRef`；
- 记录宿主光标和 Lingxi 产生的文本范围；
- 将用户接受动作转成事务操作；
- 持有宿主 timer；
- 通过未来的 `ffi` 暴露固定布局结果。

清理要求：

- 删除或改造只支持字符串 `FinalReady` 的键盘/纠错用法；
- 不保留一套绕过 Scheduler 的候选 AI 调用；
- 不保留自动语音 Final 到 Track C 的隐式路径；
- 清理未使用的 Provider capability、旧的自由字符串错误和重复结果通道；
- 不为兼容旧设计而保留死字段或无法验证的影子状态。

## 11. 错误与退化

| 情况 | 行为 |
|---|---|
| L1 候选生成失败或无候选 | 正常返回 L1 Frame；不发 AI request |
| AI Provider 不可用 | 保持 L1 排序；纠错建议不显示 |
| AI 结果过期 | 丢弃并计数，不改变任何状态 |
| 候选排列非法 | 整条结果丢弃，保持原顺序 |
| 上下文超限 | 淘汰最旧完整段，不截断当前段 |
| 无标点但有停顿 | 生成本地建议，不自动写回 |
| 用户拒绝建议 | 回收 suggestion，无 Engine/Learner 副作用 |
| 事务目标变化 | `Stale` 或 `Rejected`，不写回 |
| 安全输入/隐私收紧 | 取消云端请求，保留 L1；必要时清理上下文 |
| Provider 超时 | Track B 静默退化；Track C 按原文建议/事务回退规则处理 |

## 12. 测试与验收

### 12.1 候选重排

- L1 Frame 在没有 AI 时与现有结果逐值相同。
- 合法完整排列可以更新顺序，文本、跨度、种类不变。
- 缺 id、重复 id、未知 id、部分排列、digest 不匹配均零副作用。
- 快速输入产生多个 request 时，只有最新快照能应用结果。
- Provider 失败、超时、取消、隐私收紧都回退 L1。
- Continuation 不进入候选列表。

### 12.2 上下文

- 每次确认上屏都推进 ContextRevision。
- 上下文达到上限时按完整段淘汰，容器有界。
- 焦点切换、重置、安全输入清理或隔离上下文。
- 跨应用文本不会自动进入上下文。
- 上下文变化后旧候选结果和纠错结果全部失效。

### 12.3 无标点纠错

- 标点、CandidateCommit、QuietPeriod、SendAction、FocusChange 都能形成边界。
- 无标点聊天输入可以生成建议。
- 建议生成不自动改变宿主文本。
- 接受建议时正确创建并校验 Edit Transaction。
- 光标、generation、session、原文摘要任一变化都会阻止写回。
- 连续接受、重复应用和迟到结果不产生第二次副作用。

### 12.4 全局不变量

- Track A 不创建 Provider request，不等待 AI，不依赖网络。
- generation 单调递增；所有 stale 结果零副作用。
- 活动 request、context、suggestion 都有界。
- `cargo fmt --all --check`、`cargo clippy -p ai --all-targets --all-features -- -D warnings`、`cargo test -p ai`、目标平台 check 和依赖树门禁通过。
- 每条 Cargo 命令前按项目约束检查可用内存不少于 4 GiB，串行执行并持有共享排他锁；不把 macOS `vm_stat` 的 free pages 单独当作可用内存。

## 13. 实施分期

本规格批准后再调用 writing-plans，实施顺序如下：

1. 先锁定 candidate/context/correction/provider 的纯数据类型和校验函数，补纯函数测试。
2. 将候选快照从组合层接入统一 Scheduler，保持 Engine 与 AI 解耦。
3. 实现本地 Track B 候选重排和过期结果隔离。
4. 实现 ContextBuffer 与 BoundarySignal，并接入 composition revision。
5. 实现 CorrectionSuggestion 与无标点 QuietPeriod 流程。
6. 将纠错建议连接到 EditTransaction，补宿主目标变化和重复应用测试。
7. 统一 Track C 显式触发和 Provider capability，修正语音 Final 的隐式路径。
8. 对照 `2026-10-04-ffi-design.md` 冻结后续 ABI 所需的粗粒度结果，不在本阶段提前实现 Apple 宿主。
9. 删除旧结果通道和死抽象，运行完整门禁并在独立 worktree 合并。

本阶段不实现 Swift UI、macOS/iOS 宿主、C ABI 具体 tag、模型实现、网络、音频、ASR 或自动全文 diff。
