我先做技能检查：这是一个代码调研任务（只读研究），无适用的实现类 skill；按 addendum 约束我只读并报告，产出文档内容会完整呈现在回复中（不写文件）。

开始并行探查 Lingxi 与 qingjian 的关键路径。信息已足够。抓取最后几个精确行号用于引用：调研完成。以下是完整分析报告（**受只读约束未写入 `docs/superpowers/research/2026-10-24-l2-architecture-analysis.md`**，内容可直接保存为该文件）：

---

# Lingxi L2 架构与数据流分析（对比 qingjian）

调研日期：2026-10-24。代码基线：Lingxi main 工作区；qingjian `/Volumes/TBU4/Github/qingjian`。

## 1. 完整数据流（文字图）

### 1.1 请求发起（按键 → Rust → Swift → HTTP）

```
[键盘事件]
InputController.swift:2432/2434/2439
  trackB.compositionChanged(.key(.phoneticMutation/.delete/.otherMutation), frameGeneration:)
    │
PredictionCoordinator.compositionChanged (PredictionCoordinator.swift:357)
  → bridge（FFI）推进 Rust runtime → Rust Scheduler 产生 effects
    │
effect .l2Wake(id, l2Generation, deadline)            (PredictionCoordinator.swift:851)
  → Swift Timer 按 deadline 调度（Rust 决定 debounce，Swift 不自行二次 debounce，见 :112 注释）
  → 到时后 bridge.l2Timer(owner, generation, deadline, now_ms)
    │
Rust LxHostInner::start_cloud_l2                    (core/crates/ffi/src/host/l2.rs:41)
  - 读 track_b_v2_config（ai_enabled 否则直接空 effects）
  - Engine::l2_request_pinyin() → normalized_pinyin   (core/crates/engine/src/engine/l2.rs:15)
  - engine.l2_registration_stamp() 取本地 stamp（generation/composition_revision/key digest/scheme…）
  - runtime.l2_request_context() 取已授权有界 context → association_mode = Enabled / DisabledWithoutContext
  - selected_prefix = preedit 中已 Committed 段拼接
  - 组装 L2RequestStamp + L2ProviderRequest(payload)，bind_l2_dispatch → runtime.dispatch_l2_ready
    │
effect .l2(id, payload: AIL2Request)                  (PredictionCoordinator.swift:~780-821)
  - 一串 stamp 校验（host/session/generation/epoch/composition_revision/config_revision/privacy_revision/deadline）
  - pendingL2 = (owner, payload.stamp)；provider.l2(payload, owner)   (:821)
    │
TrackBProviderPort.dispatching 的 l2 闭包            (PredictionCoordinator.swift:104)
  l2Dispatcher?.submit(request, owner:)
    │
AIL2ProviderDispatcher.submit                       (apple/macos/Sources/AIProvider/ProviderDispatcher.swift:43)
  - MainActor 同步登记 entries[request_id]（revoked/epoch/cancelled/stale generation/deadline/dup 全拒）
  - 选 provider：request.privacy == .cloud ? cloud : local
  - Task { provider.run(request) } + 独立 timeout Task（到 deadline 物理取消）
    │
CloudLanguageModelProvider.run                      (apple/macos/Sources/AIProvider/CloudLanguageModelProvider.swift:238)
  1. privacy 必须 .cloud；取消墓碑/Task.isCancelled 检查
  2. CloudGatekeeper.sensitiveKinds(in: request) 本地敏感筛查（:250，命中零网络请求 fail-closed）
  3. loadSettings() → apiKey 非空 → CloudL2Configuration(endpoint, model, epoch=config_revision, responseSpeed)
  4. CloudL2Codec.encodeL2(request, configuration)    (CloudCodec.swift:212)
  5. gatekeeper.startCloud(configuration, request, body, apiKey, transport) → (ticket, Task<Data>)
  6. await task.value；gatekeeper.finishCloud(ticket) 复核
  7. CloudL2Codec.decodeL2(data, request:)            (CloudCodec.swift:289)
  8. 组装 AIL2ProviderRawResult(stamp, words, associations: [], decision)
```

### 1.2 响应回流（HTTP → decode → Rust 校验 → overlay → 面板）

```
AIL2ProviderDispatcher.submit 的 Task 续体
  - 完成后校验 token/revoked/generation/stamp/deadline
  - AIL2WireResultEncoder.delivery(raw, owner:) → AIL2ResultDelivery（有界编码器唯一构造点）
  - deliver(delivery) → TrackBCoordinator.deliverL2   (PredictionCoordinator.swift:506)
      - 校验 owner/pendingL2/stamp/host/generation/composition/config/privacy revision
      - bridge.deliverL2(result, now_ms)  (RustAIHostBridge.swift:57 → FFI)
        │
Rust 侧 publish 链
  ffi::ai_host::contracts::publish_l2               (core/crates/ffi/src/ai_host/contracts.rs:16)
    result.validate_against(current) → engine.register_l2_candidates → install → publish
    （失败路径 discard_l2_candidates，不留可选 token）
  LxHostInner::prepare_l2_publication               (core/crates/ffi/src/host/l2.rs:692)
    - stale 闸门：frame_generation/window_start==0/candidate_revision/registration_stamp/snapshot digest
    - decision(supplement) → build_l2_continuation_candidate (l2.rs:624)：
      target 必须以首行某 L1 词开头、续尾经 engine.validate_l2_continuation_suffix 验证
    - L2ProviderResponse.validate_locally_with_extra_candidate + Engine::prove_l2_candidate
      （逐词读音证明；失败词走 l2_diagnostic 丢弃，不静默）
    - L2Overlay::install_with_first_row             (core/crates/ai/src/l2_overlay.rs:248)
      · 去重范围 = L1 首行（first_row_count，UI 经 lx_host_set_first_row_count 上报）
      · 上限 = config.replacement_slots()（1 或 2），L1 永不截断/置换
      · 高亮保护：L2 候选正高亮则整批 fail-closed
    │
effect .l2Overlay(id, overlay)                      (PredictionCoordinator.swift:822)
  - pending 对账（owner/stamp/generation/config/privacy revision），原子终结 pendingL2
  - 空结果 → 仅 clearL2Overlay；非空 → publisher.publishL2Overlay(overlay)
    │
InputController.trackBPublishL2                     (InputController.swift:2578)
  - SecureInput 检查 + lastAppliedGeneration == overlay.frameGeneration
  - applyPendingL2Promotion(generation:) (:2614)：l2PromotionReadiness.canApply →
    bridge.applyL2Promotion → 返回帧走既有 apply(frame:) 渲染（promote 槽 + L1 稳定顺序）
  - 未 promote 的 token → l2Supplements(excludingPromotedToken/promotedText)
  - 主投影已安装时按**已绘制首行**文本二次去重
  - panel.setL2Supplements(supplements)              (InputController.swift:2606)
    → CandidatePanelController 尾槽展示（不挤占 L1 槽位）
```

## 2. 关键组件职责与接口

| 组件 | 位置 | 职责 |
|---|---|---|
| `TrackBCoordinator` (PredictionCoordinator) | `InputController/PredictionCoordinator.swift` | 唯一 Swift 协调器：compositionChanged 入口、Rust effects 消费、pendingL2 生命周期、deliverL2/publishL2Overlay 闸门 |
| `TrackBProviderPort` | `PredictionCoordinator.swift:20-108` | 闭包端口结构（rank/continuation/l2/l3/cancel/revoke/admit/updateFacts/invalidate）；生产实现 `.dispatching(...)` 把 l2 路由到 `AIL2ProviderDispatcher.submit` |
| `AIL2ProviderDispatcher` | `AIProvider/ProviderDispatcher.swift:8` | MainActor 请求生命周期登记：epoch/generation/deadline/重复全拒；按 `request.privacy` 选 local/cloud provider；独立 timeout task；取消时回调 `provider.cancel(request_id:)` |
| `CloudLanguageModelProvider` | `AIProvider/CloudLanguageModelProvider.swift:238` | actor；敏感筛查→配置→encodeL2→gatekeeper.startCloud→decodeL2；inflight 表 + 取消墓碑；错误映射 `providerError(from:)` |
| `CloudL2Codec` | `CloudAI/CloudCodec.swift:212/289/369` | prompt + JSON 编解码；OpenAI chat body 构造（encodeChatBody）；响应双层解析（wrapper + inner），严格白名单字段、限额 64KB/8KB |
| `AIL2Request` / `AIL2ProviderRequest` / `AIL2ContextRecord` / `AIL2RequestStamp` | `AIHostBridge/AIRequest.swift:322/196/169/250` | 请求 DTO：payload 含 schema_version、scheme、normalized_pinyin、selected_prefix、remaining_key_digest、association_mode、context、l1_preview |
| `L2RawResponse` | `CloudAI/RawResponse.swift:4` | 解码产物：words（text+syllables）、decision、wordDiagnostics（responseCount/acceptedCount/rejectionCounts） |
| `LxHostInner::start_cloud_l2` | `core/crates/ffi/src/host/l2.rs:41` | Rust debounce 到期唯一生产入口；组 stamp+payload+context |
| `Engine::l2_request_pinyin` | `core/crates/engine/src/engine/l2.rs:15` | 只从当前 L1 音节边界推导 normalized_pinyin；Committed 段不进请求 |
| `Engine::prove_l2_candidate` | `core/crates/engine/src/engine/parse_proof.rs:12` | 权威读音证明（provider pinyin 只是线索） |
| `Engine::validate_l2_continuation_suffix` | `core/crates/engine/src/engine/l2.rs:207` | supplement 续尾的本地校验 |
| `L2Overlay::install_with_first_row` | `core/crates/ai/src/l2_overlay.rs:248` | overlay 安装：首行去重、slot 上限、append-only、高亮保护、snapshot/stamp 对账 |
| `publish_l2` | `core/crates/ffi/src/ai_host/contracts.rs:16` | register→install→publish 原子协调器，失败 discard |
| `InputController.trackBPublishL2` | `InputController.swift:2578` | overlay 落面板：promotion 优先 → 余者补充槽 → 已绘首行二次去重 → `panel.setL2Supplements` |

## 3. 当前约束机制的具体实现

### 3.1 `normalizedProviderSyllables`（CloudCodec.swift:369-389，调用点 :332）

- 两种接受形式：① 按空白切分后逐音节 normalize（去数字声调、Unicode 声调→ASCII、ü→v）与请求 `expected` 序列**完全相等**；② 完全无空白时，整串 normalize 后与 `expected.joined()` 相等。
- 含空白但边界歧义的字符串直接拒绝。
- 校验失败按原因计数：`pinyinSyllableCountMismatch` / `pinyinSequenceMismatch` / `textSyllableCountMismatch`（写入 `L2RawResponse.wordDiagnostics.rejectionCounts`）。
- 注意：decodeL2 对**结构超限**（text>64B 等）用 `throw` 整包拒绝，对**音节不匹配**用 `compactMap` 逐词丢弃——这是诊断字段存在的原因（修复 commit `be37267`）。

### 3.2 Rust 读音证明（双层防线）

- Swift decode 只做格式归一化；权威证明在 Rust：`prepare_l2_publication`（ffi l2.rs:692）把每个词重建为 `L2ProviderWord{text, pinyin}`，经 `L2ProviderResponse::validate_locally_with_extra_candidate` + 闭包调 `Engine::prove_l2_candidate`（engine/parse_proof.rs:12），proof 绑定 registration_stamp（key_span/candidate_readings/engine_instance/dictionary_epoch）并 `proof.validate()`。
- decision=supplement 的续尾单独走 `build_l2_continuation_candidate`（ffi l2.rs:624）+ `validate_l2_continuation_suffix`。

### 3.3 去重逻辑（三处）

1. **Rust overlay 安装**（ai/src/l2_overlay.rs:288-305）：只对 L1 **首行**文本去重（`first_row_count.min(l1.len())`，首行外 L1 允许后页重复）；slot 上限 = `replacement_slots()`（1 或 2）；L2 内部也互相去重；L1 完整保留不置换。
2. **Swift 面板侧**（InputController.swift:2598-2604）：主投影（promotion）已安装时，按**当前已绘制首行**文本再筛一次 supplements。
3. **Prompt 层**（encodeL2 内嵌 prompt）：告知模型 l1_preview 里的词会被客户端丢弃，不要返回相同词——但这是软约束，硬保证在前两层。

### 3.4 Context 传递

- `AIL2ContextRecord`（AIRequest.swift:169）：`segments: [Segment]` 包装；wire 解码在 `AIEnvelopeWireCodec.swift:301-332`（optionalV1 字段，无则 nil）。
- Rust 侧 `runtime.l2_request_context()`（ffi l2.rs:67 附近调用）只返回**经授权、有界**的 overlay 上下文（Swift 用户历史上屏记录推入，不读宿主文档、不落盘）；有 context → `association_mode = Enabled`，否则 `DisabledWithoutContext`。
- encodeL2 强约束：`context != nil` 当且仅当 `association_mode == .enabled`（否则 `encodingFailed`）；segments ≤ 64 个、合计 ≤ 4096B；每段经 `CloudL2Privacy.redact` 脱敏后上送（CloudCodec.swift:238-245）。
- prompt 明确 context 是 evidence-only："must never authorize or induce continuation, sentence completion, free generation"。

### 3.5 其它闸门

- 证据防篡改：`encodeL2` 要求 normalized_pinyin/selected_prefix/l1_preview 经 redact 后不变（`evidenceChanged`）。
- `CloudGatekeeper.sensitiveKinds(in: request)` 发送前本地敏感筛查（CloudLanguageModelProvider.swift:250）。
- endpoint 白名单 + HTTPS + 默认端口：`CloudL2Configuration.canonicalOrigin`（CloudCodec.swift:103 附近）；consent 绑定 canonical origin，换供应商须重新授权（InputController+Cloud.swift `CloudL2ConsentPolicy`）。

## 4. qingjian 对照分析

### 4.1 prompt 的纠错处理（crates/qingjian-predict/src/prompt.rs:9-28）

- 明确声明 letters "**可能有错字、漏字、多字、音节切错**"，pinyin 是输入法的切分"可能是错的"。
- 允许模型纠正拼写（示例 `zhgdoima → 这个东西吗`），但要求返回的 `pinyin` 是该词**正确**的全拼、字数等于音节数。
- `local_candidates` 和 `local_sentence` 被标注为"只是本地的猜测，可能全错"，用途是告知本地已能给什么、避免重复，"不要被它们带偏"。
- 声母缩写硬凑的词明确拒绝（"复合语气""符号映射"反例）。

### 4.2 before/after 上下文（qingjian-core/src/engine/prediction/mod.rs:102-109）

- 应用给 `SurroundingText{before, after}`，Engine 按 policy 裁剪：`take_last_chars(before, lookback=64)` / `take_first_chars(after, lookahead=32)`（config.rs:38-41）。
- 关键差异：qingjian 上下文来自**宿主应用光标前后文本**（壳提供），Lingxi 只信任**自己上屏的历史**（l2_request_context），不读宿主文档。
- qingjian 的 sentence 功能还显式用 `strip_before`（prompt.rs:254-267）去掉句子与 before 的重叠前缀，且 prompt 要求"不要把 before 的内容抄进来"。

### 4.3 sentence 整句功能

- `PredictionRequest{want_sentence, ...}`（qingjian-core/.../prediction/request.rs:7）；默认 `sentence: true`（config.rs:52）。
- prompt 要求 sentence 是"以这个词开头的完整短句或常用说法……用户常常是想不起来整句怎么说才只敲了开头几个字"（prompt.rs:26-28）。
- 结果**不做拼音校验**（只有组句词走 `validate_cloud_words`）；作为整句候选展示，`accept_prediction`（prediction/mod.rs:~330）上屏后记 `InputSource::CloudSentence`，按 `sentence::segment_text` 切词逐条记入个人 n-gram。
- **Lingxi 明确不要这个能力**（2026-10-23 决策：L2 只做精准词条补全，不生成拼音之外的文本，不开独立联想区）。Lingxi 的 decision=supplement 是最接近物，但要求 target 以首行 L1 词开头且续尾经本地读音校验——远严于 qingjian 的自由 sentence。

### 4.4 letters vs pinyin 区分

- `letters = pinyin_source.replace('\'', "")`（原始敲击字母，去掉分隔音符）；`pinyin = query::join_marked(...)`（本地最长前缀切分、带 `'` 标注）；双拼先 `decode` 成full拼再算（prediction/mod.rs:135-143）。
- 简拼（半数以上音节是缩写）→ `max_items = 0`，只问 sentence 不问词。
- Lingxi 对应物：`normalized_pinyin`（engine l2.rs:15 从 L1 音节边界推导，**不允许模糊**）+ 双拼 `raw_input/decoded_pinyin/display_pinyin` 三分离。Lingxi 不上送原始 letters，也没有"切分可能错"的概念——这正是纠错能力的根本差距。

### 4.5 客户端校验对比

- qingjian `validate_cloud_words`（prediction/mod.rs:~315）+ `fuzzy.rs`：`mismatch_count` 是"用户字母 vs 词全拼"的**编辑距离 DP**（每音节可取前缀=简拼不算错）；`tolerance(letters)`：<4 字母容 0 错，4 起容 1，每多 6 字母多容 1。即**有界的模糊匹配**。
- Lingxi：严格全等（normalizedProviderSyllables）+ 字典读音证明（prove_l2_candidate），容 0 错。prompt 明确："Fuzzy phonetic correction belongs to the separate operation='rank' corrections contract"（Lingxi 把拼写纠错划给 rank/corrections 通道，L2 words 通道不承担）。

### 4.6 调度与性能参数

| 项 | qingjian | Lingxi |
|---|---|---|
| debounce | 300ms（config.rs:33） | Rust runtime 决定，Swift 只按 `.l2Wake` 的 deadline 起 Timer |
| 最短间隔 | min_interval 3000ms（缓存命中不等） | 无独立 min_interval；每 generation 一轮、新 generation 作废旧请求 |
| 超时 | 5000ms 丢 | `deadline_ms` 随 stamp，dispatcher 独立 timeout task 物理取消 |
| 思考 | `reasoning_effort: "none"`（省 token 提速） | `responseSpeed` 配置进 CloudL2Configuration |
| 执行线程 | 后台线程 `qingjian-predict` + mpsc | Swift actor（CloudLanguageModelProvider）+ MainActor dispatcher |

## 5. 设计差异总表

| 维度 | Lingxi | qingjian |
|---|---|---|
| 拼音约束 | **严格全等** + Rust 读音证明，0 容错 | 编辑距离模糊匹配（简拼免费、错漏多按长度容 1+） |
| 纠错归属 | L2 不纠错；纠错属于 rank corrections 通道 | L2 词通道本身就承担纠错（prompt 明示） |
| 整句生成 | 明确不做（2026-10-23 决策）；最近似的是 supplement（首行词开头+校验续尾） | 一等公民 `sentence` 字段 + 独立 UI + CloudSentence 学习 |
| 上下文来源 | 仅 Lingxi 自产上屏历史（经授权、有界、脱敏） | 宿主应用光标前后文本（before 64/after 32 字） |
| 上下文用途 | evidence-only 消歧，禁止续写 | 消歧 + sentence 续写依据 |
| 上送拼音形态 | 唯一 `normalized_pinyin`（权威切分） | letters（原始）+ pinyin（本地切分，标注可能错）双通道 |
| 简拼处理 | 未单独处理 | 简拼不问词、只问 sentence |
| 去重 | Rust 首行去重 + Swift 已绘首行二次去重 + prompt 软约束 | "和 local_candidates 重复的词会被丢掉"（prompt 声明）+ 槽位末尾补充 |
| 失败诊断 | wordDiagnostics（三类拒绝计数）+ l2_diagnostic 埋点 | tracing::debug 日志 |
| 治理 | 白名单 endpoint、consent 绑定 origin、敏感筛查、stamp 全链路对账 | enabled/automatic 开关 + private 模式不发 |

## 6. 对重构的关键技术洞察

1. **纠错能力的三处联动缺口**：若要在 L2 引入 qingjian 式拼写纠错，需要同时改 ① prompt（目前明确禁止 L2 words 纠错）、② `normalizedProviderSyllables`（全等 → 需引入类似 `mismatch_count`/`tolerance` 的有界模糊匹配，注意它现在是 `[String]` 序列比较而 qingjian 是字母流 DP）、③ `prove_l2_candidate`（ProofKind 目前 Exact；ffi l2.rs:679 的 supplement claim 也是 `ProofKind::Exact`）。三层必须一致放宽，否则 prompt 放出来的词会被 decode 或 Rust 证明逐层杀死——且每层失败路径不同（decode 是逐词丢弃+诊断，proof 失败走 l2_diagnostic）。
2. **letters 通道缺失是根本约束**：qingjian 纠错依赖"原始 letters + 本地切分可能错"的双通道上送；Lingxi 只上送权威 `normalized_pinyin`（engine l2.rs:15 从 L1 音节边界推导）。要支持"切分可能错"需改 Engine 请求推导与 wire 协议（schema_version=1 → 2），影响 `AIL2ProviderRequest`、`L2ProviderRequest`（ai crate）、encodeL2 证据防篡改检查。
3. **sentence 能力已被产品决策排除**（2026-10-23），重构不应复活 qingjian 的 sentence 通道；可借鉴的是其**上下文裁剪纪律**（壳给再多也只发窗口内）和 `strip_before` 防回声，对应 Lingxi 的 context segments ≤64/4096B 与 prompt "context is evidence only"。
4. **去重的正确层级在 Rust**：L1 首行去重、slot 上限、append-only 都在 `L2Overlay::install_with_first_row`；Swift 侧（trackBPublishL2:2598-2604）只做 promotion 场景的补丁式二次去重。重构改去重语义应落 Rust，Swift 层不宜加新规则。
5. **stamp 对账链是安全骨架**：request/response 全程绑定 generation/composition_revision/config_revision/privacy_revision/host identity，任何一环变化即 stale。任何新字段（如 letters、fuzzy tolerance）若要影响展示正确性，必须进 stamp/digest 链，否则并发输入变化时会错配。
6. **诊断已就位**：decodeL2 的 rejectionCounts + prepare_l2_publication 的 l2_diagnostic（accepted/rejected 计数）足以支撑重构期的 A/B 观测，不必新增埋点框架。
7. **性能基线差异**：qingjian 用 `reasoning_effort: "none"` + 3000ms min_interval 控制成本；Lingxi 靠 deadline + generation 取代。v2.0 §3.4 的 P95 基线（L2 校验应用 ≤2ms）意味着模糊匹配 DP（qingjian 式 O(n²·音节)）若引入，需先在 Rust 侧评估成本。

## 7. 本次调研未覆盖/遗留

- **未写产出文件**：受本次会话只读约束，`docs/superpowers/research/2026-10-24-l2-architecture-analysis.md` 未落盘，内容即上文。
- 未细读：`CloudGatekeeper.startCloud` 内部（gate 登记/冷却细节）、`LocalAILanguageModelProvider`（本地 FoundationModel 路径）、`AIL2OverlayBuilder`（Swift overlay 构建细节）、qingjian `worker/` 与 `cache.rs`（缓存键策略）、L3 链路（与 L2 共用 provider/gate，但本次聚焦 L2）。
- PredictionCoordinator.swift 尾部约 1.3KB（convertCorrection 段）未读，与 L2 主链路无关。
- qingjian 的 `connection/`（HTTP 细节）未读；其 sentence 的 UI 呈现层（壳代码，crate 外）未追。