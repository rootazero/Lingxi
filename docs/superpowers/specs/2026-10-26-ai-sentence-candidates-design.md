# AI 候选补充、上下文整句预测与智能纠错优化设计

> **状态：已批准**  
> **日期：2026-10-26**  
> **范围：L2 候选丢失修复、受约束上下文整句候选、L3 智能纠错识别与触发优化**
>
> 本文在现有 L1/L2/L3 行为契约和 2026-10-25 L2 上下文排序设计上增加本次用户确认的产品要求。用户已确认：句子候选中当前输入对应的文本必须是连续前缀，AI 只能在其后补全；L3 自动纠错继续只允许同长度的 1–2 个局部汉字替换，不允许自动增删字符。若旧文档禁止完整句子候选的条款与本文冲突，以本文审批后的条款为准；不变的安全、隐私、L1 独立工作、候选冻结和请求失效约束继续有效。

## 1. 意图

用户希望 Lingxi 在保持本地输入法稳定性的基础上，更准确地理解当前输入意图。截图场景是：用户之前已经上屏“昨晚她把”，随后输入 `tafadexinxi`，AI 已经生成了“她发的信息”，但该结果没有进入用户可选择的候选列表。

本次工作分两步：先修复候选结果在交付链路中的丢失；再允许 AI 在有充分上下文证据时做适度的上下文预测。预测必须围绕“用户已经上屏的内容 + 当前正在输入的拼音”展开，候选必须是完整、可选择、可回退的表达，不得退化成无边界的整句续写。

智能纠错继续属于 L3。它与 L2 候选补充共用 Provider 和调度基础设施，但不共用候选提交、自产句账本或平台替换逻辑。

## 2. 目标

### 2.1 第一阶段：修复候选结果丢失

- 当 AI 返回“她发的信息”且其文本与当前 `tafadexinxi` 的标准拼音一一对应时，结果必须经过完整验证并进入 L2 首行补充槽位。
- 追踪并修复从 Swift Provider 响应、`CloudCodec` 解码、AI wire、Rust 本地证明、L2 overlay 到 macOS 候选面板的任何丢失、错误分类或错误过滤。
- 完整验证所有候选后再排序和取槽位，不能因为前一个非法结果、模型原始顺序或错误的 association 映射而丢弃后续合法结果。
- L2 候选继续只追加在完整 L1 首行之后，使用统一 AI 星号，不改写 L1 顺序，不占用 L1 槽位，不绕过用户选择。
- 为“昨晚她把” + `tafadexinxi` + “她发的信息”建立 Swift、Rust 和端到端回归测试。

### 2.2 第二阶段：受约束上下文整句候选

- 当存在经过 Lingxi 验证的近期自产上屏上下文时，允许 AI 结合上下文和当前拼音提出一个或少量完整表达候选。
- 当前输入的拼音必须在候选中得到明确覆盖。AI 可以补足当前输入未表达的必要成分，但不能删除、改写或跳过用户已经输入的拼音证据。
- 候选必须在当前输入边界收束为完整表达：完整句子、完整固定短语或语义闭合的短语均可；孤立的随机词、未完成的半句、解释文字、开放式后续生成和任意段落不得展示。
- 候选必须能自然接在已上屏上下文后。模型只提供语义判断，最终是否可展示由本地确定性校验器决定。
- 没有有效的 Lingxi 上屏上下文时，只允许当前输入范围内的 exact/correction 候选，不允许上下文整句候选。
- 用户可以选择候选；未选择、继续输入、删除、翻页、上下文变化或请求过期时，候选立即失效。

本设计将“整句成句”定义为**候选在当前输入边界结束时已经是可独立理解的完整表达**。当前输入对应的文本必须是候选的连续前缀；AI 只能在这个前缀之后补足必要内容，不能插入、重排、删除或改写用户已经输入的拼音对应文本。在输入尚未提供句末标点的情况下，不能强行要求模型猜测标点；候选仍必须是语义闭合的短语或句子，不能只是任意开放式前缀。

### 2.3 L3 智能纠错

- 保持 L3 只处理 Lingxi 自己已经上屏、且有自产句账本证明的文本。
- 优化错误识别：区分同音、近音、常见错别字和明显输入错误，拒绝仅凭语义相似度进行改写。重复字删除等需要增删字符的纠错只允许提示或拒绝自动改写，不扩大当前 L3 的变长替换契约。
- 优化触发时机：句界形成后异步触发；后续输入、光标移动、焦点或文档锚点变化使 proof 失效时立即丢弃。
- 继续执行 `l3_auto_consent`、`ai_master_enabled`、secure input、应用能力、macOS probe/readback、UTF-16 范围和撤销门禁。
- L3 失败时保留原句，不阻塞 L1，不把纠错结果伪装成 L2 候选。

## 3. 非目标与反目标

- 不恢复旧的独立联想区、联想条或 Tab 接受路径。
- 不让 AI 重排或删除 L1 候选，不让 AI 直接写入宿主文本。
- 不把模型置信度当作读音证明、上下文证明、隐私授权或候选提交授权。
- 不发送宿主全文、剪贴板内容、其他输入法文本、用户画像或未经 Lingxi receipt 验证的历史内容。
- 不把第二阶段变成持续生成聊天文本、段落扩写、自由续写或“为了展示 AI 而改变正确输入”。
- 不在第一阶段同时改写 L3 的平台替换逻辑；L3 的优化以独立请求族和测试交付。
- 不引入新的 UI 区域；第一阶段和第二阶段都复用现有首行补充候选槽位及统一星号标记。若完整表达长度超出当前候选展示/提交预算，必须拒绝或按现有长度上限降级为 L1，不增加临时 UI。

## 4. 现有实现与问题定位

当前链路由以下边界组成：

1. macOS Swift Provider 请求模型并解析 JSON。
2. `CloudCodec` 将 provider raw result 转成 L2 wire result。
3. `AIWireResultEncoder` 与 Rust L2 codec 传输候选、拼音、类型、confidence 和上下文锚点。
4. Rust `ai`/`engine` 对候选进行请求身份、文本格式、标准拼音和本地 Engine proof 验证。
5. `ffi` 将通过验证的候选交给 L2 overlay。
6. macOS 候选面板把 L2 结果追加到完整 L1 首行之后。

已知风险是 provider 结果可能被放入兼容的 `associations` 字段，或者在 Swift 解码、wire 传输、Rust 早期槽位截断、首行去重、候选类型判断和 overlay 发布之间被错误丢弃。现有 `L2Result` 具有 `replacement_candidates` 和兼容性的 `associations` 两个载荷；生产结果只能从前者发布，后者必须清空。第一阶段必须用实际结果逐边界定位，不能只修改 prompt 或仅在 UI 层补画文字。

既有 `bounded_continuation` 只能表达有限追加词组，且旧设计禁止完整句子候选。第二阶段需要在现有 L2 请求身份、上下文脱敏、候选冻结和本地 proof 基础上增加明确的句子候选类型或等价的结构化字段，不能把完整句子伪装成普通 word candidate。

## 5. 方案比较与选定方案

### 方案 A：全部塞回现有 L2 candidate

把完整句子继续编码为 `exact` 或 `bounded_continuation`，只扩大文本和追加音节上限。

优点是 wire 和 UI 改动较少。缺点是完整表达、短词补充和上下文预测的验证规则不同，最终会让旧的本地词条证明失去边界，也无法清楚统计、冻结和回退句子候选。不采用。

### 方案 B：立刻新增完整句子专用通道

第一阶段和第二阶段一起设计新的句子 wire、独立展示和提交通道。

优点是概念最完整。缺点是当前明确的候选丢失故障会与大范围协议改动混在一起，难以判断是修复成功还是新链路偶然工作；也会增加不必要的 UI 和提交风险。不作为第一步。

### 方案 C：先修复现有候选，再增加受约束句子候选（选定）

第一阶段保留现有 L2 补充候选语义，修复“已生成但未成为候选”的交付缺陷，并用完整回归测试锁定行为。第二阶段新增明确的 `sentence_candidate` 语义，复用现有 L2 调度、上下文隐私、generation、候选冻结和统一星号，但使用独立的本地验证和候选排序规则。L3 继续作为独立请求族优化。

选择方案 C，因为它先解决已观察到的确定性故障，再为上下文整句预测建立不污染词条补充和 L3 的边界。每个阶段都能独立回退：第二阶段关闭时，第一阶段的 exact/correction 候选仍然可用；L3 失败时不影响 L2 和 L1。

## 6. 生产行为

### 6.1 当前输入候选

候选按以下顺序处理：

1. 校验完整请求 stamp，包括 generation、composition revision、raw/normalized key digest、selected prefix、L1 revision、context revision 和 engine/dictionary identity。
2. 解析全部 raw candidates，保留 provider 类型、文本、标准拼音、typed syllables、confidence 和原始索引。
3. 对每一项执行本地确定性证明：候选文本的标准拼音必须与本地读音一致；当前输入必须 exact 覆盖或通过已配置的有限 fuzzy 规则；候选类型和长度必须符合预算。
4. 丢弃非法项后，对剩余合法项按本地证明质量、上下文证据、模型 confidence 和稳定 tie-breaker 排序。
5. 只在最终阶段执行首行去重和 `l2_replacement_slots` 限制，最多发布 1–2 项。

“她发的信息”属于当前输入完整覆盖的候选：`tafadexinxi` 与该文本的标准读音完整对应时，必须进入 `replacement_candidates`，不能作为 standalone association 被交付边界丢弃。

### 6.2 上下文来源与发送

- 上下文只来自 `UserHistoryContext` 中已经由 receipt 验证的 Lingxi 自产上屏记录。
- 发送前继续执行敏感输入、secure target、用户授权、云端 endpoint 和脱敏门禁。
- 请求携带 generation、composition revision、context revision 和 digest；上下文变化使旧结果失效。
- 无有效上下文时，request mode 为 `DisabledWithoutContext`，不得生成 `sentence_candidate`。
- 有效上下文时，request mode 为 `Enabled`；Provider 需要同时看到有限的上下文和当前输入证据，但不得看到宿主全文。

### 6.3 `sentence_candidate` 语义

第二阶段的 Provider 输出使用结构化字段，至少包括：

- `kind`: `sentence_candidate`；
- `text`: 候选完整表达；
- `typed_syllables`: 当前用户输入对应的拼音覆盖；
- `canonical_syllables`: 候选文本的标准本地读音；
- `context_anchor`: 候选依赖的已上屏上下文片段和摘要化接续证据；
- `confidence`: 仅用于已通过本地验证后的排序；
- `source_span`: 候选中由当前输入直接证明的文本范围；
- `completion_span`: AI 预测补足的文本范围；
- `terminal`: 候选是否在当前输入边界收束为完整表达的结构化声明。

本地校验器必须验证：

- `typed_syllables` 与当前真实 raw/decoded input 相符；
- `canonical_syllables` 与候选文本的本地读音证明相符；
- `source_span` 覆盖当前输入证据，不能只靠 context 生成文本；
- `completion_span` 受 UTF-8、UTF-16、字符数、音节数和总 wire budget 限制；
- `context_anchor` 与当前 context revision/digest 一致；
- 候选可以接在已上屏上下文后，且不重复吞并已经上屏的文字；
- `terminal` 通过本地规则和固定质量样例，不能只信 Provider 的布尔字段；
- 候选不是解释、引号、列表、提示词注入、未完成开放式前缀或与当前输入无关的联想。

句子候选通过验证后进入同一首行补充槽位，统一使用 AI 星号。候选显示文本可以是当前输入应上屏的完整表达；已上屏上下文只作为验证锚点，不重复显示或重复提交。句子候选与 L1、普通 L2 候选一样必须由用户明确选择，不能自动写入。

第一版句子候选默认最多发布一个，避免多个整句同时争夺有限的首行补充槽位；如后续质量数据证明需要，再通过配置扩大到两个。第一版不允许句子候选与普通 L2 候选互相挤出 L1，且所有 L2 槽位仍受 `l2_replacement_slots` 限制。

### 6.4 L3 智能纠错

L3 继续使用已有的自产句账本和独立 correction generation：

- 先确认目标文本完全来自 Lingxi，并保存 UTF-16 range、文本 digest、document/cursor anchor 和原始拼音/输入证据。
- Provider 只返回结构化纠错，至少包括原文范围、替换文本、错误类别、标准读音证据和置信度。替换必须保持与原文相同的字符/UTF-16 长度，并限制为 1–2 个局部汉字替换；插入、删除、词组替换或多个不相邻修改一律拒绝。
- Rust/Swift 确定性校验器优先验证范围、同/近音关系、错别字候选、长度和修改次数；语义更自然不能单独构成通过理由。
- macOS 平台在写回前执行 probe/readback 和 exact UTF-16 校验；任一门禁失败就保留原文。
- 用户撤销后的同一文本和同一证据不得再次自动纠错，除非出现新的输入证据或新的明确上下文。

## 7. 协议和模块边界

### 第一阶段可能修改

- `apple/macos/Sources/CloudAI/CloudCodec.swift`
- `apple/macos/Sources/AIHostBridge/AIProviderRawResult.swift`
- `apple/macos/Sources/AIHostBridge/AIWireResultEncoder.swift`
- `core/crates/format/src/ai_contract.rs`
- `core/crates/ai/src/l2_contract.rs`
- `core/crates/ffi/src/ai_wire/l2_codec.rs`
- `core/crates/engine/src/engine/l2.rs`
- `core/crates/ffi/src/host/l2.rs`
- L2 wire、cloud envelope、provider 和 overlay 相关测试。

### 第二阶段可能修改

- 上述 L2 provider request/result 类型，增加显式 `sentence_candidate` kind 和 bounded spans；
- `CloudCodec` 的 prompt/decoder；
- Rust `ai` 本地句子候选验证、排序和 stale 处理；
- `ffi` 发布和 macOS 候选面板的候选来源映射；
- 上下文质量、句末闭合、当前输入覆盖和完整表达的测试夹具。

第二阶段不得通过修改 Engine 的普通 L1 词库算法来实现。L1 仍是候选和读音的本地事实来源；AI 只能提出候选。

### L3 可能修改

- 现有 L3 请求构造、纠错结果解析、自产句账本接缝、平台 probe/readback 和撤销记忆；
- L3 相关 Swift/Rust 测试和真实宿主回归测试。

不得把 L3 的 correction result 复用为 L2 `sentence_candidate`，也不得将 L2 上下文结果写入自产句账本。

## 8. 实施顺序和验收

### 阶段 1：候选丢失修复

1. 使用截图场景构造真实 provider response：context `昨晚她把`，input `tafadexinxi`，candidate `她发的信息`。
2. 在 Swift codec、wire、Rust local proof、overlay 和 candidate panel 每个边界记录结果类别和拒绝原因，不记录原始敏感文本到生产日志。
3. 修复错误分类、过早截断、association 丢弃、首行去重或 overlay 发布中的实际问题。
4. 验证 `replacement_candidates` 中最终存在合法候选，并且候选面板显示统一 AI 星号。
5. 验证 L1 顺序、编号、提交和学习行为不变。

验收至少包括：

- exact candidate `她发的信息` 可以成为 L2 候选；
- provider 返回多个候选时，非法早期项不能阻塞后面的合法项；
- L1 首行重复会过滤，L1 第二行重复不会错误过滤；
- AI 关闭、超时、取消、无网络或 stale 时，L1 仍完整可用；
- 双拼 raw/decoded/display 规则不回归；
- Swift/Rust wire 对旧版本和 malformed payload fail-closed。

### 阶段 2：上下文整句候选

1. 先冻结至少 30 条原创质量样例，覆盖上下文接续、当前拼音覆盖、完整表达、相似但错误表达、无上下文、敏感输入和继续输入失效。
2. 增加 `sentence_candidate` codec 和本地验证，先用固定 provider fixture，不接真实开放式模型。
3. 接入有限上下文和请求 stamp，验证 context revision/digest、generation、composition revision 变化时旧候选丢弃。
4. 接入首行补充槽位和用户选择路径，确保句子候选不自动提交、不重复提交已上屏前文。
5. 在固定样例上评估完整表达率、当前输入覆盖率、上下文接续率、误联想率和候选发布率；未达到质量门时保持该功能关闭，不通过放宽验证来追求展示率。

建议质量门由实施计划冻结，至少要求：

- 所有发布候选 100% 通过当前输入和本地读音 proof；
- 无上下文样例不得发布句子候选；
- stale/继续输入/上下文变化样例 100% 不产生副作用；
- 误联想和开放式半句样例 100% 拒绝；
- 质量样例中候选必须明显优于仅按 L1 机械排序的结果，具体阈值由 Builder 根据现有测试框架落地。

### 阶段 3：L3 智能纠错

1. 盘点当前纠错结果在识别、触发、平台能力、读回校验和撤销状态上的失败样例。
2. 为同音、近音、常见错别字、重复字、用户有意改写、非自产文本、光标移动和富文本分别建立固定样例。
3. 优先修复确定性门禁和误触发，再调整模型 prompt/排序。
4. 完成真实宿主测试后，才能宣称 L3 行为改善；没有实测不得声称达到性能或准确率基线。

## 9. 测试与验证命令

实现阶段必须遵守仓库测试规则：Rust 测试不得从仓库根目录执行，使用受保护的 cargo guard 和受影响 package；Swift 使用 `apple/macos` 现有测试命令。完成跨 Swift/Rust public wire 修改后，按项目要求运行相应生成命令（若 `packages/client` 的 Protocol/Server HttpApi 未变化，则不触发无关生成）。最终至少执行：

- 相关 `ai`、`engine`、`ffi` Rust 单元/集成测试；
- `CloudCodec`、AI wire、provider envelope、真实 URLProtocol L2 回调测试；
- 句子候选固定 fixture 和 stale/privacy/secure-input 测试；
- L3 correction、probe/readback、撤销和真实宿主测试；
- `git diff --check`；
- 与改动范围匹配的 `bun run check`、Swift build/install 或项目规定的完整检查。

不得把未运行的测试写成通过，也不得把固定 fixture 的通过写成真实模型质量已经达标。

## 10. 仍由实现者决定的细节

以下细节不改变本设计的产品边界，由实施计划和代码根据现有契约决定：

- 第一阶段实际丢失点及最小修复位置；不得只做 UI 补画。
- `sentence_candidate` 的 wire 版本策略、span 表示、向后兼容和总预算。
- 完整表达的本地确定性判断组合、长度上限、候选排序 tie-breaker 和模型 confidence 的归一化。
- 第一版使用现有首行 L2 槽位还是对句子候选采用独立的一个槽位；不得新增独立联想区。
- L3 错误类别的具体枚举、阈值和模型 prompt；不得放宽自产句、secure input、probe/readback 或撤销门禁。
- 质量样例的具体文本和自动化夹具形式；必须覆盖本文 §8 的场景。

## 11. 风险和回退

- 如果第一阶段定位到 provider 生成内容本身错误，仍先修复“合法结果不能进候选”的链路，再单独调整 prompt；两类问题不能混为一谈。
- 如果第二阶段的完整表达判断无法在本地可靠证明，默认关闭 `sentence_candidate`，保留第一阶段 exact/correction 候选和 L1。
- 如果 L3 误触发或平台 readback 不稳定，关闭自动纠错入口，保留 L1 和用户手工修改；不把结果降级为自动 L2 候选。
- 任一阶段失败、超时、旧结果或预算超限都必须 fail-closed，不能影响按键响应、候选选择和普通上屏。
