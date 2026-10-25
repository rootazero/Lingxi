# L2 上下文词组延伸与候选排序设计

**状态**：草案，等待用户批准
**日期**：2026-10-25
**范围**：L2 当前输入候选补充、带上下文的有界词组延伸、模糊音纠错、候选置信度排序
**相关文档**：
- `docs/superpowers/specs/2026-10-24-l2-flexible-matching-design.md`
- `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`
- `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`

## 1. 意图

用户希望把最近由 Lingxi 自己上屏的文本真正用于 L2 判断当前输入。例如用户已经上屏“ 三 国 是 一 本 ”，随后输入 `zhang hui ti`，AI 可以结合前文提出“章回体小说”这样的词组候选。这个能力必须经过上下文、当前输入和本地词典的共同约束，不能退化成开放式句子续写。

用户还希望 L2 当前输入候选和上下文词组延伸都支持中文常见模糊音纠错，例如输入的拼音与候选标准读音存在配置允许的模糊音差异时，仍可把候选提供给用户选择。

AI 返回的候选数量可以多于 UI 槽位数量。系统必须先完整解析、验证和排序候选，再取最多两个进入 L2 补充槽位。模型返回顺序不能直接决定用户看到的候选。

## 2. 目标

- 当存在合规的 Lingxi 上屏上下文时，真实启用上下文请求路径。
- 支持两类 L2 候选：
  - 当前输入范围内的 `exact` 和 `correction` 候选；
  - 当前输入后追加 1–2 个音节的 `bounded_continuation` 词组候选。
- 使用现有本地引擎和用户配置的模糊音规则验证当前输入部分；模型只能提出候选，不能自行授予读音合法性。
- 在本地验证全部候选后，按模型置信度和本地证据稳定排序，最后取最多两个候选。
- 保持 L1 完整、即时、独立工作；L2 只追加候选，不改写 L1 顺序，不占用 L1 槽位。
- 保持重复过滤范围为 L1 首行。L1 首行之外的候选不能抑制 L2 补充。
- 延续候选使用现有统一 AI 星号标记，与普通补充和纠错候选保持一致。
- 将上下文绑定到请求 generation、context revision 和 digest，避免旧上下文或旧响应污染当前输入。

## 3. 非目标与反目标

- 本次不实施 L3 已上屏句子自动纠错。L3 仍保持现有 fail-closed 框架，后续单独设计和实现。
- 不恢复独立联想区、Tab 接受路径或新的联想 UI。
- 不生成完整句子、段落或开放式续写。
- 不允许仅凭模型置信度绕过本地读音证明。
- 不放宽 promotion 的证据门；纠错和延伸先作为追加候选展示。
- 不把所有 L1 候选用于重复过滤。
- 不把宿主全文、剪贴板、用户画像或未由 Lingxi 验证的文本发送给 AI。

## 4. 现状与问题

当前 `CloudCodec.swift` 的 prompt 已要求 AI 返回 `confidence` 并按置信度降序排列，但实际 parser 和 provider 保留 AI 原始顺序。`L2ProviderResponse::validate_locally_with_extra_candidate` 也按原顺序处理，并在收集到内部上限后停止。候选置信度没有进入 Rust 的 L2 候选 wire，因此 Rust 无法在本地验证后重新排序。

现有上下文数据链已经存在：`UserHistoryContext` 只保存 receipt 验证过的 Lingxi 上屏文本，带有数量、字节数、TTL 和敏感文本过滤。Rust 请求也已有 `ContextRecord`、revision 和 digest。但 Swift cloud facts 仍将 `l2AssociationEnabled` 固定为 false，独立 association 结果在交付边界被丢弃，导致上下文没有作为生产中的词组延伸能力运行。

现有 `bounded_continuation` 校验方向可复用：候选必须以当前 L1 首行的完整候选为前缀，追加部分必须有本地引擎证明，并受追加音节数量限制。

## 5. 方案比较与已选方案

### 方案 A：只在 Swift 按模型置信度排序

Swift 在解码后按 `confidence` 排序，再把结果发送给 Rust。

优点是改动较小，不需要扩展 Rust wire。缺点是排序发生在本地证明之前，前面的候选可能随后被 Rust 丢弃；Swift 还无法充分利用模糊音证明、上下文锚点和首行去重结果。它不能可靠保证最终两个槽位是最好的两个候选。

### 方案 B：Rust 权威排序，并启用有界上下文延伸（选定）

Swift 保留所有合法 raw 候选及其置信度，Rust 验证全部候选，计算确定性的排序键，过滤首行重复后取最多两个候选。上下文延伸作为同一 L2 补充管线中的一种候选类型，不新增 UI。

这个方案符合“本地引擎最终裁决”和“AI 只负责提出候选”的边界，也能避免非法早期候选挤掉后续高质量候选。

### 方案 C：只用本地规则排序，忽略模型置信度

Rust 只根据 exact、模糊纠错、延伸类型和本地证据排序。

它最确定，但会丢失模型对词义、上下文和候选自然度的判断。模型置信度不能作为安全门，但可以作为已经通过本地证明的候选的排序信号，因此不采用纯本地排序。

## 6. 生产行为

### 6.1 上下文启用

- `UserHistoryContext` 继续作为唯一上下文来源。
- 当前 generation 有有效的 bounded context 时，L2 request 使用 `AssociationMode::Enabled`，并发送脱敏后的上下文记录；没有上下文时使用 `DisabledWithoutContext`，仍可请求当前输入的 exact/correction 候选。
- 移除 Swift 配置层对生产上下文路径的固定 `l2AssociationEnabled = false` 阻断；该字段若因 wire 兼容保留，不能再关闭 Rust 已判断合规的上下文请求。
- 上下文仍受 AI 总开关、云端 consent、secure input、字段范围和敏感文本过滤约束。
- 上下文 revision、digest、generation 和 composition revision 必须进入请求 stamp；上下文变化使旧响应失效。

### 6.2 候选模式

`exact`：候选标准拼音与当前输入一致。

`correction`：候选文本有合法标准拼音，当前输入与该拼音存在配置允许的模糊音差异或有限输入错误。候选必须提供实际输入拼音和标准候选拼音，供本地引擎验证。模型 prompt 中的 Levenshtein 距离只能作为提示，不能代替本地 fuzzy mask 证明。

`bounded_continuation`：候选文本由当前输入对应的完整 L1 首行词条开头，并在其后追加 1–2 个音节形成短词或固定词组。例如当前输入对应“章回体”，候选可以是“章回体小说”。追加部分必须通过本地词典/引擎证明；候选不能是完整句子或任意生成文本。

上下文可以帮助选择和排序延伸候选，但上下文中出现过某个词本身不能证明该词适合当前输入。没有当前输入前缀证明或追加部分本地证明时，整条候选丢弃。

### 6.3 模糊音纠错

- 复用现有 `HostConfig.fuzzy_mask` 和本地 Engine 的读音证明能力。
- 当前输入部分允许使用配置启用的模糊音映射；未启用的音节差异不能仅凭模型 confidence 放行。
- 候选自身的标准拼音必须与候选文本的本地读音证明一致。
- 延伸候选的当前输入前缀可以使用已启用的模糊音证明，追加的 1–2 个音节必须有独立本地词条/短语证明。
- 模糊替换次数、跨度和证据强度进入排序键；证据不足的候选直接拒绝。
- 双拼使用已经解码的 `decoded_pinyin` 参与证明，回车上屏仍使用既有 `raw_input` 规则。

### 6.4 候选排序和槽位选择

provider response 的现有候选上限先保持为 wire 能承受的 proposal 上限；最终 UI 槽位仍由 `l2_replacement_slots` 限制为 1 或 2。实现必须在内部 proposal 上限内验证全部候选，不能在本地证明之前取前两个。

候选排序分为两层：

1. **硬过滤**：请求身份、文本格式、候选类型、当前输入范围、上下文锚点、标准拼音、本地 Engine proof、首行去重资格。
2. **软排序**：只对通过硬过滤的候选排序。

排序键采用稳定的确定性 tuple，具体字段由 builder 在实现时落地，但必须包含：

- `model_confidence_bps` 降序：模型置信度只用于已验证候选的排序，不是安全门；
- 本地证明质量降序：标准 exact 证明优先于模糊纠错，证据更短、更直接者优先；
- 上下文支持质量降序：有效 quote、前缀匹配和追加词条证明更完整者优先；
- 模糊差异代价升序：需要的模糊替换越少越优先；
- 候选类型和规范化文本的固定 tie-breaker；
- provider 原始 index 只作为最后的稳定排序项，不能作为主要质量依据。

排序后的候选再执行只针对 L1 首行的重复过滤和 L2 内部去重，最后取配置允许的前 1–2 个。这样首行中的同文候选不会占据槽位，首行之外的同文 L1 候选也不会错误压制 L2。

`model_confidence_bps` 必须从 Swift raw provider output 传入 Rust；wire schema 需要增加字段并进行版本化或明确兼容处理。非法、非有限或越界 confidence 必须拒绝或归一化，不能让异常数值影响排序。

### 6.5 UI 和用户控制

- L1 保持原始顺序和首位权威。
- L2 只追加在完整 L1 之后，不占用 L1 槽位。
- 普通补充、模糊纠错和有界词组延伸统一使用原有 AI 星号。
- L2 候选仍由用户选择后才上屏；本次不自动改写已输入文本。
- 用户翻页或继续输入时沿用现有冻结、generation 和 token 失效规则。

## 7. 数据契约变化

- 扩展 L2 raw word 的类型、标准拼音、typed syllables 和 `confidence_bps` 传输，使 Rust 能完成验证后排序。
- 保留 `association` 作为兼容输入时，将其规范化为 `bounded_continuation`，不再作为独立 association UI 数据发布。
- Rust 的 validated result 只保留最终可发布的 L2 candidate；standalone association 列表继续为空。
- 为 wire schema 增加版本兼容测试，确保旧响应不会绕过新验证，也不会破坏 L1。
- 保持请求 stamp 对 context revision/digest、generation、composition revision 和 L1 revision 的绑定。

## 8. 实施边界

建议按以下顺序实施：

1. 先让 Swift 与 Rust 传递并保存 candidate confidence，补充“验证全部候选后排序再取两个”的 Rust 测试。
2. 再把 `l2AssociationEnabled` 的固定 false 与真正的 bounded context gate 对齐，确保有上下文才发送上下文。
3. 实现 exact/correction 的 fuzzy proof 和确定性排序。
4. 实现 bounded continuation 的 1–2 音节追加证明，并接入同一排序管线。
5. 完成 Swift codec、Rust contract、FFI、上下文隐私和端到端测试。

L3 自动纠错保留在后续独立任务，不与本次 L2 wire 和候选行为混合交付。

## 9. 验证标准

- AI 返回低置信度非法候选、较高置信度合法候选时，合法候选仍能进入前两个槽位。
- AI 返回超过槽位数的多个合法候选时，最终只发布排序后的前 1–2 个。
- L1 首行重复会被过滤；L1 第二行或更后行重复不会被过滤。
- 模糊音配置允许时，合法 correction 可以出现；未配置的差异不能只靠 AI confidence 通过。
- 有有效上下文时，`zhang hui ti` 可以产生经过本地证明的“章回体小说”类 bounded continuation；没有上下文时，不能产生依赖上下文的延伸。
- 延伸超过 2 个追加音节、无法证明为词条/短语或退化为完整句子时被拒绝。
- 敏感字段、AI 关闭、云端未授权、超时、旧 generation 和上下文 revision 不匹配时，L1 继续工作且不显示 L2。
- `cargo test -p ffi --lib`、相关 `ai`/`engine` 测试、Swift codec/provider 测试和端到端 L2 测试覆盖上述行为。
- 需要记录候选返回数、各模式拒绝数、通过本地证明数、排序后发布数和用户选择结果，便于后续调整模糊音和排序策略。

## 10. 仍由实现者决定的细节

- `confidence_bps` 的 wire 版本号和向后兼容方式。
- proposal raw 候选上限是否从当前 4 提升；第一版至少必须验证现有上限内的全部候选。
- 模糊音替换次数和追加文本长度的具体常量，必须与现有 Engine 能力和基准测试对齐。
- 排序 tuple 中各本地证据字段的具体表示；实现者必须保持稳定、可测试，并不能把模型 confidence 变成硬门。
- provider 原始候选中缺失 confidence 时的默认值和兼容策略。
