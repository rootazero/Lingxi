# Lingxi L1/L2/L3 行为修订设计

> **状态：已批准设计稿（2026-10-18）**
> **文档日期：2026-10-18**
> **文档性质：面向后续实现者的行为契约，不是实现代码**
> **批准记录：用户已确认本文行为与安全边界；实现必须遵守本文，并在冲突时先修订本文。**

> **2026-10-18 非行为性执行同步修订（Task 0）**：本次只把 §16 的历史文档覆盖/失效清单与已插入的文档声明对齐，不改变 L1/L2/L3 行为、安全边界、接口契约或验收条件。

> **2026-10-20 L2 追加契约同步修订**：本次只修正与用户当前明确契约和已实现代码不一致的段落，async request stamp、freeze、失效规则和 L3 契约保持不变。变更点：(a) 删除“联想区 / Tab 上屏”通道——`Association` 的 wire 与编解码仅作兼容保留，生产路径不再发布、显示或接受联想；(b) L2 结果只以**只读补充候选**追加在完整 L1 首行之后（1–2 个专属槽位），不替换、不挤出、不进入编号/命中测试/提交；(c) Tab 的二路规则是“有 composition 且宿主把 Tab 绑定候选移动 → 高亮逐个后移，否则交还应用”；(d) 竖排和展开态不绘制补充候选并立即丢弃已注入项。

> **2026-10-20 L2 残留清理**：本次只清理 §14.1、§15、§16、§17.2/17.3/17.6、§18 中残留的旧 association/联想/Tab 上屏/挤出语义，不改代码和测试，也不改变已经通过的契约。(a) `l2_association_enabled` 不再是现行开关；旧 `continuation_enabled` 只作为废弃迁移输入，不恢复任何功能；(b) 现行验收只有 append-only supplement、Tab `moveSelection`、旧 association 兼容解码不发布；(c) `promote` 是契约要求，当前实现尚未完成，本文任何位置不得把它写成已实现。

> **2026-10-20 交付审计（superseded 指针）**：本文仍是行为契约（应然）；**实现现状（实然）以 [2026-10-20-keyboard-v2-audit-and-delivery.md](2026-10-20-keyboard-v2-audit-and-delivery.md) 为唯一权威**。该审计文档区分「已实现 / 部分实现 / 未实现 / 系统能力限制 / 未验证」，并列出被本文覆盖但尚未落地的段落（promote 投产链路、首行上报接线、方案覆盖、历史清除、真实宿主矩阵）。本次只新增这条指针，不改动下文任何历史设计正文、安全边界或验收条件；若两者冲突，契约仍有效，按审计文档的「缺口」处理。

## 0. 读取方式与修订范围

本文定义 Lingxi 键盘输入路径中 L1、L2、L3 的用户可见行为、状态、输入输出边界、身份、学习、隐私和验收条件。本文是本次行为修订的唯一产品契约；旧规范的同步、覆盖和失效清单见第 16 节，实施计划必须先完成相应文档同步再宣称迁移完成。

本文使用以下规范词：

- **必须**：实现违反即不合格。
- **不得**：实现不得出现该行为。
- **可以**：实现可选，但选择后必须遵守本文的上限和门禁。
- **默认**：设置缺失、迁移无法判断或首次安装时采用的值。

本次新要求优先于旧产品语义。覆盖范围只包括：

1. L1 永远直接显示词库和本地引擎排序，不等待、不调用 AI。
2. L2 不再重排序 L1；L2 只在首行末尾的用户配置槽位提供少量、受当前拼音证明约束的候选。
3. L2 结果只作为只读补充候选追加在完整 L1 首行之后，不替换、不挤出、不进入编号/命中/提交；旧“联想区 + Tab 上屏”通道已删除，Association wire 仅作兼容解码保留。
4. L3 在句号或回车形成句界且句子已经由 Lingxi 上屏后，自动纠正该自产句并原子替换。

除上述产品语义外，未被本文明确修订的安全、隐私、平台、Rust/Swift、FFI、时间、Generation、事务和性能约束继续有效。本文不能把旧文档中未被本次新要求改变的条款一并废止。

## 1. 目标与非目标

### 1.1 目标

- 在每次合法键入后，一个输入周期内给出完整可用的 L1 候选。词库顺序和本地引擎排序是用户在 AI 未完成、失败、断网或关闭时看到的最终可用结果。
- 允许 L2 根据当前未提交拼音、当前已选前缀和 Lingxi 之前已上屏的有界上下文，生成少量准确词汇，减少翻页或重新拼词。上下文必须参与意图判断：例如用户先上屏“鸟儿”，随后输入 `feixiang` 时，L2 应优先给出“飞向”“飞翔”等符合当前拼音且符合前文语义的词，而不是只重复 L1 的机械排序。
- 让 L2 候选可以是词库中已经存在的词。L2 的价值是结合当前键入和上下文提供更有用的展示位置，不是必须创造新词。
- 把 L2 补充候选与普通 L1 候选分开显示，让用户明确知道两者身份不同：补充候选只有星号展示，没有编号、命中区和提交路径。
- 让 L3 只自动修改能够证明由 Lingxi 自己产生的最近句子，并在无法证明范围、代际、光标或文档锚点安全时保持原文。
- 保持 L1、平台宿主和 AI Provider 解耦，使 macOS IMK、iOS 键盘扩展和 CLI 可以复用 Rust 行为契约而不把 Apple 类型带入 Rust。

### 1.2 非目标

- L2 不负责完整 L1 候选集合的排序、删除、替换或重建，不负责把模型的自由联想伪装成普通候选。
- L2 不生成整句、段落、解释、理由、评分说明或独立续写窗口。
- L2 不读取宿主的全文、剪贴板内容、历史输入法文本或用户画像来凑上下文。
- L3 不对整篇文档做 diff，不根据文档中相似文字猜测替换范围，不替换其他输入法、系统听写或用户手工输入产生的文本。
- 本文不决定模型权重、网络协议实现、Swift UI 像素参数、FFI 最终 ABI 或词库数据构建方式；这些必须在本文批准后由相应实施计划冻结。
- 本文不放宽密码框、安全输入、macOS 平台自动替换能力、endpoint、授权、旧凭据存储 或第三方账户关联风险门禁；L2 仍受脱敏门约束。L3 完整自产句 exact-text 发送仅是 §13.1 和同步后的根 `CLAUDE.md` §5 明确规定的窄例外，必须同时通过独立 consent、provider/origin、平台能力、secure target 和字段范围门；iOS 键盘扩展 v1 不启用 L3 自动纠正。

## 2. 术语、层次和约束优先级

### 2.1 L1、L2、L3 与 Track A、B、C

L1/L2/L3 是能力层，Track A/B/C 是执行轨道，二者不能互换：

| 层 | 行为 | 轨道 | 同步性 | 失败结果 |
|---|---|---|---|---|
| L1 | 本地解析拼音、查词库、生成和排序候选、选择、上屏和学习 | Track A | 同步 | L1 自己处理，永不依赖 AI |
| L2 补充候选 | 依据当前键入和有界上下文生成 1–2 个词汇，追加在完整 L1 首行之后的专属只读槽位 | Track B | 异步 | 丢弃 L2 结果，当前 L1 完全不变 |
| 旧 L2 联想（仅兼容解码） | 生产不再生成、发布、显示或接受联想；结果中的 `associations` 在发布前被清空 | Track B | 异步 | 忽略联想载荷，L1 与补充候选不受影响 |
| L3 | 句界后自动纠正最近一段 Lingxi 自产句 | Track C 的自动化入口 | 异步 | 原子放弃替换，文档不变 |

Track A 的完整链路固定为 `KeyEvent → Engine → L1 Frame`。它不进入 Scheduler，不调用 Provider，不等待 debounce，不读取网络，不等待平台能力，不因 L2/L3 状态而阻塞。

### 2.2 约束优先级

发生冲突时按以下顺序处理：

1. 本文明确写出的新 L1/L2/L3 产品行为。
2. 根项目宪法和用户已经明确保留的安全、隐私、平台、Rust/Swift、FFI、性能及许可证红线。
3. 本文明确列为继续有效的旧规范条款。
4. 本文列为待同步、废止或失效的旧产品语义。
5. 实现便利、Provider 的模型输出或旧代码行为。

Provider 的自然语言解释、置信度或“建议重排”字段不能改变第 1 和第 2 层的约束。模型响应是输入数据，不是行为授权。

## 3. 全局不变量与职责边界

1. 每次 composition 状态变化都递增 `composition_generation`。输入状态包括原始按键、解析结果、删除、选择、上屏、上下文、目标、激活状态、隐私状态和相关配置。句界后 L3 使用独立的 `correction_generation`；后续输入只要没有使目标 `ProducedSentence` 的 document/cursor anchor、expected digest 或 ledger proof 失效，就不能仅凭新 composition_generation 拒绝该已上屏句子的纠错。
2. Scheduler 是唯一 AI 调度点，负责防抖、取消、优先级、路由、请求登记和结果失效。禁止每个按键自行启动 AI 任务，也禁止 Swift 业务层另建第二个 Scheduler。
3. 时间由宿主注入。Rust 不读时钟、不起线程、不创建 timer；Scheduler 输出 `WakeAt { generation, deadline_ms }`，宿主持有 timer，之后注入 `TimerFired`。
4. 所有异步结果必须带本地登记的 `generation`，并同时核对 session、activation、相应请求族的 generation、config revision、composition revision、privacy revision、cursor/doc anchor 和请求身份。L2 必须匹配当前 composition generation；L3 必须匹配 correction generation，并重新核对目标自产句的 ledger proof。任何一项不符都产生零副作用。
5. L2 不能修改 L1 候选的顺序、文本、跨度、L1 身份或学习归属。L2 只能追加在首行 L1 之后的专属只读槽位，且不得扩展成或替换任何 L1 cell。
6. L2 补充候选不进入 L1 候选列表、编号、命中测试或提交路径，不能被 Space、Enter、数字、点击、导航翻页或 Tab 接受；旧联想不接受任何按键，也不进入上下文或学习。
7. L3 只能操作自产句账本明确登记的范围。无法证明自产范围时，结果只能被丢弃，不得退化成全文 diff。
8. Rust 全部 crate 不联网、不调用系统 API、不持有密钥、不读取系统时钟、不启动线程；Swift 负责平台 API、网络、旧凭据存储、生命周期、Provider 实现和宿主 timer。
9. 密码框或安全输入状态强制禁止上云，并立即取消不符合隐私策略的在途请求。缺少 macOS 平台自动替换能力时仍必须保留完整 L1；iOS 键盘扩展 v1 固定保留 L1 但关闭 L3。
10. L1 的同步单键 p99 必须保持不超过 5ms。L2/L3 的 JSON、网络、旧凭据存储、完整快照构造和大规模文本处理不得进入该路径。

## 4. 用户可见行为总表

| 场景 | 用户看到的内容 | 可用操作 | AI 失败或关闭时 |
|---|---|---|---|
| 正在输入拼音 | L1 候选立即出现，按引擎顺序分页 | 数字、鼠标、既有候选导航、Space/Enter 等 L1 操作 | 完整 L1 继续可用 |
| L2 补充候选到达 | L1 顺序、编号和分页完全不变，完整 L1 之后追加 1 或 2 个带星标的只读补充槽位 | 无：补充槽位不接受数字、点击、Space/Enter、翻页或 Tab | 槽位消失，完整 L1 保持原样 |
| 旧联想载荷到达（仅兼容解码） | 不显示任何联想区、联想条或续写窗口 | 无 | 载荷被忽略并在发布前清空，L1 与补充候选不受影响 |
| 面板竖排或展开 | 不绘制补充候选 | 与未启用 L2 相同 | 已注入的不可见补充项立即丢弃 |
| 句号或回车形成句界 | 原句先正常上屏，之后可能自动替换为 L3 结果 | 用户可继续输入；撤销按宿主/事务规则处理 | 保留原句，不弹阻塞错误 |
| L3 结果失效 | 文档保持原样 | 用户可手工修改或撤销其他输入 | 不产生任何部分写回 |

## 5. L1 状态机

### 5.1 L1 状态

| 状态 | 进入条件 | 状态事实 | UI 表现 |
|---|---|---|---|
| `Idle` | 无未提交拼音 | 无当前 composition | 无普通候选，保留最近自产账本 |
| `Composing` | 收到合法按键或恢复未提交 composition | 有 `raw_keys`、解析快照、L1 revision 和 generation | 立即显示 L1 候选 |
| `SelectedPrefix` | 用户选中部分候选但仍有剩余拼音 | 已选前缀固定，剩余 key 重新解析 | 显示新 composition 的 L1 候选 |
| `CommitPending` | Space、Enter、数字或鼠标确认 | 等待宿主完成一次上屏回执 | 仍以已发布快照处理一次选择，不重复提交 |
| `Resetting` | Escape、目标切换、deactivate、secure 切换或配置变化 | 旧快照全部失效，generation 递增 | 清理候选和相关 AI 结果 |

### 5.2 L1 转移契约

| 事件 | 转移 | 必须动作 | 失败回退 |
|---|---|---|---|
| `KeyDown(k)` | `Idle/Composing → Composing` | 追加原始 key，更新解析和 L1，先发布 L1 Frame，再通知 Scheduler | 不 panic；无法解析的 key 按现有 Raw/占位规则处理 |
| `Backspace` | `Composing → Composing/Idle` | 从 raw key 序列删除一个事件，重算受影响范围 | 保留可验证的旧 L1，不能显示旧 AI |
| `SelectL1(id)` | `Composing → CommitPending` 或 `SelectedPrefix` | 只接受当前 Frame 的 L1 stable id | id 过期则拒绝，不提交、不学习 |
| `SelectL2(id)` | 状态不变（当前不可达） | 补充槽位没有提交路径，不产生该事件 | 即使被合成也按无选择处理，L1 仍可选 |
| `Tab` | 状态不变（不选择、不提交、不上屏） | 有 composition 且宿主把 Tab 绑定候选移动时逐个后移高亮 | 无 composition、未绑定或带修饰时一律交还应用，不吞键 |
| `Space/Enter` | `Composing → CommitPending/Idle` | 使用当前 L1 默认选择规则；L2 补充候选不参与 | 无候选时按既有原始拼音上屏规则 |
| `Escape/Reset` | 任意 → `Idle` | 使旧 AI、候选、事务和 L2 补充候选全部失效 | 只清理内存状态，不写旧结果 |
| `ConfigChanged` | 任意 → 同类新状态 | save-before-publish，递增 config revision 和 generation | 保存失败保持旧配置和 L1，不能宣称已生效 |

L1 首帧发布是同步合同。任何 AI provider availability、网络状态、授权 UI、云端延迟或模型错误都不得改变这条路径。

## 6. L2 补充候选状态机

### 6.1 L2 状态

| 状态 | 说明 | UI |
|---|---|---|
| `Disabled` | AI 总开关关闭、当前 provider 不可用或隐私门不允许 | 仅 L1 |
| `Debouncing` | 已登记当前输入，等待宿主注入到达时间 | 仅 L1 |
| `Requested` | 请求已发给 Provider，等待结果 | 仅 L1 |
| `Validated` | Rust 已验证候选（结果中的 `associations` 直接忽略），但尚未发布 | 仍用上一合法快照 |
| `Published` | L2 补充候选与当前 composition 绑定有效 | 完整 L1 + 首行右侧追加的只读补充槽位 |
| `StaleDropped` | 结果身份或证据失效 | 立即恢复当前 L1 |
| `Failed` | Provider、解析、脱敏或门禁失败 | 仅 L1，记录非敏感失败类别 |

### 6.2 事件和转移

| 事件 | 转移 | UI 和副作用 |
|---|---|---|
| `L1FramePublished` | `Disabled → Debouncing` 或等待配置 | L1 已可操作；Scheduler 可在之后登记 B 请求 |
| `TimerFired` | `Debouncing → Requested` | 仅在 generation、deadline 和请求登记全匹配时派发 |
| `ProviderResult` | `Requested → Validated/Failed/StaleDropped` | 先做结构和证据校验，不能直接让 Swift 渲染 |
| `PublishL2` | `Validated → Published` | 把补充候选追加进展示快照；L1 `cells`、编号和分页不变 |
| `KeyDown/Backspace/Select/Commit/Reset` | 任意 → `StaleDropped` 后新 L1 状态 | 旧结果不得渲染、提交、学习或安排新请求 |
| `PrivacyTightened` | 任意 → `Disabled` | 取消受影响请求并清除待发布 L2，不等待回调 |
| `ProviderFailure` | `Requested → Failed` | 保留 L1，不自动改用另一 provider、不自动重试 |

### 6.3 L2 补充候选的展示规则

- L1 完整排序是基础序列 `L1[0..n)`，永远完整、原序、不截断。补充候选只追加在最后一个 L1 项之后（`append_index == L1.len()`），不与 L1 交错，也不占用任何 L1 槽位。
- `l2_replacement_slots` 默认是 **2**，可设置为 **1 或 2**。实际发布数 `published_l2_count` 只由配置槽数、通过校验的候选数和冻结条件决定，与 `page_capacity` 无关；不足时不建空槽、不显示灰色占位。
- 补充槽位是只读展示：没有数字序号、没有命中区、没有 payload、没有提交路径，也不参与 Tab 导航。L1 的 cell、编号、stable id、分页完整性和默认提交规则都不因补充候选改变。
- `page_capacity` 只是输入校验门：宿主传入的页几何值必须落在合法区间（`1..=MAX_CANDIDATE_ITEMS`），此外没有别的含义。append-only 投影后首页项数是 `L1.len() + published_l2_count`，**可以超过** `page_capacity`；宿主必须滚动或分页绘制首页，不得按 `page_capacity` 截断 L1，也不得把该值当作“分页容量”或首页容量上限。
- 迟到的 L2 结果必须同时通过完整 `L2RequestStamp`（generation、session、activation、config/privacy revision、composition revision、raw/normalized key digest、remaining key span、selected prefix digest、l1 revision、l1 candidate digest、engine instance、dictionary epoch、scheme、context revision）和发布冻结条件（候选 revision 未变、当前仍指向同一展示快照、未被新帧替换、高亮不落在会被改写的绘制位置）才可发布；任一不符整批丢弃。结果未到、为空、超时或不满足冻结条件时不预留任何占位，页面保持当前 L1。
- 只有“收起 + 横排”面板绘制补充候选。竖排或展开态不绘制，并立即丢弃（不保留）已注入的不可见补充项，保证注入集合始终等于实际可能绘制的集合；切回收起横排后必须重新通过一次完整冻结校验才可再次显示。
- 补充候选有独立的 `source = L2Candidate` 和 AI 来源标记，保留此前设计的星号。macOS 复用 `/Volumes/TBU4/Workspace/Lingxi/apple/macos/Sources/CandidatePanelController/CorrectionAccent.swift` 的原生 vector star path、颜色和 leading geometry；星号是展示来源的稳定视觉提示，表示该词由 AI 结合上下文补充；它不能占用数字序号、改变点击热区或被普通文本截断逻辑误当作候选内容。
- 相同文本不能因此合并身份。若补充候选文本与某个 L1 文本相同，仍保留 L2 的来源与证据，但它始终只是展示项，不会被误报为 L1 选择。
- 旧联想区不再是展示形态：`associations` 在发布前清空，任何平台都不得绘制联想区、联想条或独立续写窗口。
- L2 不因为置信度高而抢 L1 首位。Provider 返回的 confidence 只能用于丢弃低质量结果，不能改变 L1 顺序。

### 6.4 旧联想载荷的兼容解码（不发布）

- `Association`、`associations`、`association_mode` 等类型与 wire 字段只为旧版本编解码兼容而保留；生产路径不再生成、发布、显示或接受联想。
- 解码得到的联想必须在发布前清空：投影的 `associations()` 恒为空、`has_associations()` 恒为 false。任何“有联想才发布”“联想与候选共同发布”的分支都视为契约破坏。
- 联想不接受任何按键：Tab、Space、Enter、数字、点击、导航和翻页都不产生联想上屏、联想提交或联想上下文。旧 `AssociationAccept` 路径不得在生产路径被构造。
- 联想不进入 `ProducedSpanLedger`、不进入上下文、不进入学习统计，也不参与 L1/L2 排序或质量统计。
- 若旧 Provider、旧缓存或旧配置仍返回联想字段，按“无内容”处理：不报错、不重试、不提示用户，同一响应中通过校验的补充候选照常发布。

### 6.5 L2 状态失败回退

以下任一情况发生，L2 结果整条不发布；已合法的 L1 仍保持可选：

- Provider 超时、取消、网络失败、解析失败或返回字段越界。
- generation、session、activation、config revision、composition revision、candidate digest、privacy revision 或 engine instance 不匹配。
- 脱敏后不能保持输入证据一致。
- 候选不能通过本地拼音/跨度校验，或越过字符、容量、安全门；联想载荷一律丢弃且不作为失败原因。
- 当前不在第一页、展示快照已被新帧替换、候选 revision 或冻结条件不匹配，或面板处于竖排/展开态。用户已翻页或高亮落在会被改写的位置同样使结果失效；其他会改变输入代际的选择、删除、上屏、切换目标、进入安全输入或关闭相关能力也会使结果失效。单纯在第一页移动高亮，不自动丢弃已登记的 L2 请求，但发布时仍必须重新检查全部 stamp 和冻结条件。

失败不自动切换 Local/Cloud，不自动重试，不启动 Track C，不向用户显示模型解释或网络错误文本。

## 7. 输入拼音一致性证明

### 7.1 原始 key 序列和规范化

每个 composition 保存不可替代的原始按键记录：

```text
RawKeySequence {
    composition_revision: u64,
    scheme: "quanpin" | "xiaohe",
    events: [RawKeyEvent],
    raw_ascii: byte[],
    normalized_ascii: byte[],
    selected_prefix: [CommittedSegment],
    remaining_span: ByteSpan,
}
```

`RawKeyEvent` 至少包含宿主提供的按键字符、到达顺序、composition 内相对位置和删除/恢复标记。`raw_ascii` 是原始输入的审计证据；`normalized_ascii` 只由本地确定性规则产生：ASCII 小写化、方案允许的分隔符处理、已批准的拼音规范化。模型不能修改、补写或解释这两个字段。

引擎随后产生 `ParseProof`：

```text
ParseProof {
    scheme,
    raw_digest,
    normalized_digest,
    syllable_path: [SyllableSpan],
    candidate_readings: [ReadingSpan],
    remaining_key_span: ByteSpan,
    engine_instance,
    dictionary_epoch,
}
```

展示用的 preedit、模型回显的拼音、Provider 自己猜测的读音都不能替代 `ParseProof`。全拼和小鹤双拼必须按实际方案核验，禁止在 Swift 把双拼转成全拼后再把全拼坐标当作原始双拼坐标。

### 7.2 L2 请求证据

本地请求登记包含完整冻结证据：

```text
L2RequestStamp {
    request_id: LocalRequestId,
    session_id: SessionId,
    activation_id: ActivationId,
    generation: u64,
    config_revision: u64,
    privacy_revision: u64,
    composition_revision: u64,
    raw_key_digest: Digest,
    normalized_key_digest: Digest,
    remaining_key_span: ByteSpan,
    selected_prefix_digest: Digest,
    l1_revision: u64,
    l1_candidate_digest: Digest,
    engine_instance: EngineInstanceId,
    dictionary_epoch: u64,
    scheme: String,
    association_mode: "disabled_without_context" | "enabled",
    context_revision: u64,
}
```

网络 wire 不携带内部 `request_id`、session、handle、generation、stable id 或用户身份主键；Swift 的本地 gatekeeper 保留这些真值并在发送、回调和发布前再次检查。送出网络前只发送有必要的原始/规范化 key、候选文本、当前选定前缀和脱敏有界上下文。

### 7.3 跨 crate 类型和登记所有权

`L2RequestStamp` 是 `core/crates/ai` 的运行时类型，不能直接出现在 Engine API。跨 crate 的最小 canonical record 放在新建的轻量 `core/crates/format/src/ai_contract.rs`，由 `ai`、`engine` 和 `ffi` 依赖。跨 crate 的 canonical record 只使用 `format` 自己定义的稳定值类型：`EngineInstanceId = u64`、`ByteSpan { start: u64, end: u64 }`、`Digest = [u8; 32]`、`Syllable = String`；Engine 在边界内转换为 `pinyin::SyllableSpec` 和自己的 `SegmentSource`。

```text
L2RegistrationStamp {
    composition_revision: u64,
    generation: u64,
    engine_instance: EngineInstanceId,
    dictionary_epoch: u64,
    scheme: String,
    raw_key_digest: Digest,
    normalized_key_digest: Digest,
    remaining_key_span: ByteSpan,
    context_revision: u64,
}

ValidatedL2Candidate {
    text: String,
    normalized_syllables: [Syllable],
    key_span: ByteSpan,
    proof_digest: Digest,
    proof_kind: "exact" | "deterministic_normalized",
    source: "l2_candidate",
}
```

`ai` 将内部 `L2RequestStamp` 和 `L2Candidate` 转成这些 shared records；`engine` 只依赖 `format`、`pinyin` 和自己的 reading proof，不依赖 `ai`；`ffi` 是唯一编排者，按“AI 校验 → Engine register → overlay install → publish”顺序执行。Engine API 固定为 `Engine::register_l2_candidates(candidates: &[format::ValidatedL2Candidate], stamp: &format::L2RegistrationStamp) -> Result<Vec<u64>, L2TokenError>` 和 `Engine::discard_l2_candidates(stamp: &format::L2RegistrationStamp) -> Result<(), L2TokenError>`。Engine registry 内部保留完整 token，但 FFI 只得到并搬运 opaque token ids；最多登记 2 条；同一 stamp、text、proof digest 幂等；generation/composition revision/dictionary epoch 变化立即失效。若 overlay install 或 publish 失败，FFI 必须调用 discard；token 在 overlay 发布前不可被消费，不能留下可选择的孤儿 token。

### 7.4 何时允许发布 L2 补充候选

一个 `L2Candidate` 必须满足全部条件：
1. `key_span` 覆盖当前剩余 composition 的完整可提交范围，并从当前 `ParseProof.remaining_key_span` 得到；不得只覆盖任意中间片段，不得越过已上屏文本。
2. `normalized_syllables` 能由本地拼音表和当前方案重新编码，且重编码结果与当前剩余 key 完全相等，或只包含本文批准的确定性规范化差异；同时 Engine 的本地 `ReadingProof` 必须能把候选文本的每个汉字/已知词段映射到同一组 syllables。词库外候选可以没有 `WordId`，但不能没有本地字符/词段读音证明；无法证明文本与 syllables 的对应关系时拒绝该候选。
3. 文本是短词汇而非句子、解释、Markdown、JSON、提示语或带动作的指令。
4. 文本无控制字符、换行、制表符、隐藏方向字符、未批准的不可见格式字符和首尾空白。
5. 文本通过本地 Unicode、长度、词边界、Engine 可提交性和容量校验。它可以已存在于词库中；不能因为已在词库中就失去 L2 身份，也不能要求它必须是词库外新词。
6. 候选只在完整 L1 之后追加为只读补充槽位（最多 1–2 个）；响应中的其他候选必须按确定性规则去重、截断或丢弃，联想载荷直接丢弃。
7. 当前 engine instance、dictionary epoch、scheme、composition revision 和 generation 仍然有效。

上下文只能帮助模型在同一拼音范围内选择更合适的词。上下文来自 Lingxi 自己最近成功上屏的有限文本，必须在请求快照中绑定 `context_revision` 和 digest，不能读取宿主全文、剪贴板或用户画像。没有可证明的 Lingxi 前文时，`association_mode = "disabled_without_context"`：同一个 `L2Request` 仍可请求当前拼音的 replacement candidates，但 Provider 不得生成或发送依赖上下文的联想；有有效 bounded context 时才取 `enabled`，该字段只影响旧 wire 编码，不影响是否发布联想（联想永不发布）。例如当前 key 为 `tishici`，L1 可能给出“提示此”，L2 可以给出“提示词”；当前 key 为 `feixiang` 且前文刚上屏“鸟儿”时，L2 应优先考虑“飞向”“飞翔”。这些候选都必须仍能通过本地方案和当前拼音的读音证明。仅因为上下文中经常出现某个词而没有当前拼音证明的自由联想，必须整条丢弃：不能进入 L2 候选槽，也不能以联想形式发布。

### 7.5 明确拒绝条件

- 候选需要改变原始 key、猜测漏键/错键、添加未输入的音节，且没有本文另行批准的确定性纠错证据。
- 候选覆盖范围不是当前剩余 composition 的完整可提交范围，或需要读取已经提交的宿主正文才能成立。
- Provider 只返回“这是更好的排序”而没有可验证的 key/readings 证据。
- 返回文本中含多个词、整句、标点组合或解释性后缀，超过短词汇限制。
- 不能确定候选来自当前 engine instance，或只比较了可能相同的数值 revision。
- L2 候选的发布会改变任何 L1 候选的原序、stable id、编号、完整可达性或默认提交规则。

拒绝一条候选不等于拒绝整条 L2 响应：结构完整而某条候选越界时，只丢弃该条，保留其他通过校验的候选；联想载荷一律丢弃，不参与响应级判定。结构损坏、证据共同失效或隐私门失败时整条响应丢弃。

## 8. L2 输出 schema

### 8.1 内部结果 schema

实现应提供等价于下列结构的有界类型。字段名可以因 Rust/Swift/FFI 命名规范调整，但语义和上限不能改变：

```text
L2Result {
    schema_version: 1,
    request: L2RequestStamp,
    replacement_candidates: [L2Candidate],
    associations: [Association],   // 仅兼容解码；发布前必须清空
}

L2Candidate {
    text: String,
    normalized_syllables: [Syllable],
    key_span: ByteSpan,
    evidence: {
        raw_key_digest: Digest,
        normalized_key_digest: Digest,
        proof_kind: "exact" | "deterministic_normalized",
    },
}

Association {
    text: String,
    anchor: {
        composition_revision: u64,
        remaining_key_digest: Digest,
        context_revision: u64,
    },
}
L2ProviderRequest {
    schema_version: 1,
    scheme: String,
    normalized_pinyin: String,       // lowercase ASCII, space-separated syllables; no tone marks or tone digits
    selected_prefix: String,
    remaining_key_digest: Digest,
    association_mode: "disabled_without_context" | "enabled",
    context: Option<BoundedLingxiContext>,
    l1_preview: [BoundedLocalCandidate],
}
```

出站 Provider wire 只能使用上述规范化 pinyin 表示；Provider 返回的 `words[].pinyin` 必须使用相同的 scheme 和 lowercase ASCII space-separated syllables，Rust 再从原始 key/ParseProof 重新编码核验。`association_mode=disabled_without_context` 时不发送联想任务或上下文字段，即使模型返回 associations 也必须在发布前丢弃并清空。

`Association`、`L2Result.associations` 和 `L2ProviderRequest.association_mode` 只为 wire 兼容保留：生产路径不发布、不显示、不接受联想，验证后的结果在生成展示快照前清空 `associations`。不得因为它们仍在类型中而恢复联想区、Tab 上屏或联想提交。

`L2Result` 不含解释、reason、prompt、自由 markdown、工具调用、URL、模型思考文本或未经登记的置信度。若 Provider 协议必须传递 confidence，Rust 只把它当作有界过滤输入，不能把它渲染给用户或用于抢占 L1 首位。

`BoundedLocalCandidate` 是本契约新增的有界 wire record，不是声称当前已有类型：

```text
BoundedLocalCandidate {
    text: String,                 // ≤16 Unicode scalar / ≤64 UTF-8 bytes
    normalized_syllables: Vec<String>,
    key_span: KeySpan,
    source_digest: Digest,
}
```

`BoundedLingxiContext` 不是新的自由结构：它直接是经过 `ContextRecord::validate()` 的 `ContextRecord`，复用当前 Core 常量 `MAX_CONTEXT_SEGMENTS = 64`、`MAX_CONTEXT_SEGMENT_BYTES = 4096`、`MAX_CONTEXT_BYTES = 4096`，并额外受内部 owned 8 KiB/HTTP 64 KiB 总上限；`l1_preview` 固定最多 8 个当前 L1 候选，即一整行首行候选（页大小 5...8，不足则全量；2026-12-16 由 5 调至 8，让 provider 能避开首行所有可见词），每项使用上述 `BoundedLocalCandidate` 的边界。L2 出站不含完整候选页、历史全文或剪贴板。

L3 的出站请求形状也必须冻结为有界 `L3ProviderRequest { schema_version: 1, correction_kind: "typo_only", expected_text: String, expected_utf8_digest, sentence_length_scalars, provider_scope: "cloud-l3-auto-v1:produced-sentence" | "cloud-l3-auto-v1:produced-sentence" }`。网络 wire 不携带内部 `request_id`、session、activation、handle 或 generation；这些只留在本地 request stamp，用于绑定返回结果。`expected_text` 是已证明的整句原文，长度受上表 1024 scalar/4096 UTF-8 限制；除该整句、digest、必要的 schema/request scope 外不得附加历史、剪贴板、其他 span、全文或 UI 解释。Provider 返回的 `L3ProviderResponse` 必须由本地 request stamp 绑定回同一 sentence/session/activation/generation，不能由网络字段自行指定宿主绝对范围。

### 8.2 默认上限

| 项目 | 默认上限 | 配置范围和规则 |
|---|---:|---|
| L2 补充槽 | 2 | 用户可设 1 或 2；只追加在完整 L1 之后，不占用 L1 槽位 |
| Provider 返回的候选 | 2 | 超出后按响应顺序截断，再做本地校验；不改变 L1 顺序 |
| 每个候选文本 | 16 个 Unicode scalar、64 个 UTF-8 字节 | 必须非空、无空白和控制字符 |
| 联想条数 | 0 | 生产发布恒为 0；旧 wire 上限 3 仅用于兼容解码的有界性，解码后立即清空 |
| 每个联想文本 | 旧 wire 32 个 Unicode scalar、128 个 UTF-8 字节 | 仅用于兼容解码的有界性；不显示、不接受 |
| L1 preview 候选 | 8 | 只取当前首行前 8 个 L1 候选（一整行）；不足则全量；每项最多 16 scalar/64 UTF-8；不发送完整候选页或后续页 |
| `page_capacity` | 宿主布局 | 只是输入校验门（`1..=MAX_CANDIDATE_ITEMS`）；不截断 L1，也不是首页容量上限 |
| ContextRecord 段数 | 64 | 直接复用 `MAX_CONTEXT_SEGMENTS`；重复 id/空 id 拒绝 |
| ContextRecord 单段 | 4096 UTF-8 字节 | 直接复用 `MAX_CONTEXT_SEGMENT_BYTES` |
| ContextRecord 总文本 | 4096 UTF-8 字节 | 直接复用 `MAX_CONTEXT_BYTES`；另受 owned/HTTP 总上限 |
| L3 exact sentence | 1024 Unicode scalar、4096 UTF-8 字节 | 只发送当前已证明的完整 ProducedSentence；超限整条不发送，不附加历史或其他 span |
| 内部 L2 结果 | 8 KiB owned | 超限整条丢弃；不进入 Track A |
| cloud/HTTP 响应 | 64 KiB | 沿用既有流式累计上限，超限取消并回退 L1 |

“短、干净”是行为约束：没有说明文字、前后空白、编号、引号、省略号包装或“建议使用”等前缀。UI 可根据平台排版截断显示，但不得截断实际提交文本；实际文本越界时结果在 Rust 校验阶段被拒绝。

### 8.3 去重和可用性

- 先按 Unicode 标量序列去重，再按 `text + key_span + normalized_syllables` 做身份判定。
- 同文本但不同来源不能合并为一个可选择身份。
- 补充候选与 L1 可以同文本，但仍是两个不同身份；联想不参与展示，因此不存在“候选区与联想区重名”的处理。
- 只有本地证明通过且冻结条件成立的候选进入补充槽；结果为空、全部被拒或不满足冻结条件时不显示空槽。

### 8.4 Provider wire 与 Qingjian 参考边界

Provider 的 compose 响应必须是有界 JSON，不接受 Markdown、自然语言前后缀、代码围栏或模型思考文本。推荐 wire 形状为：

```json
{
  "words": [{"text": "提示词", "pinyin": "ti shi ci"}]
}
```

`associations`（旧字段）只为兼容解码而允许出现：解析器必须接受它、限制其有界，并在发布前清空；新 Provider 不应发送它。

`words` 中每一项必须带模型声称的拼音，解析器先 trim、删除换行和空项、拒绝缺拼音项、按文本去重并截断到 `max_items`；随后 Rust 必须用当前输入方案重新证明拼音，模型的拼音字段不能单独放行。当前第一页已经显示的同文 L1 候选直接丢弃，避免重复；只要不在当前展示快照中重复，词库中已存在的词仍可作为 L2 候选。Provider 返回顺序只用于确定性截断，不能改变 L1 排序。

Qingjian 的 `/Volumes/TBU4/Github/qingjian/docs/design/candidate-ui.md:224-271`、`/Volumes/TBU4/Github/qingjian/crates/qingjian-predict/src/prompt.rs` 和 `/Volumes/TBU4/Github/qingjian/apps/macos/src/host/cloud/mod.rs` 提供了本节采用的参考原则：第一页末尾补充、默认 2 个槽位、不预留占位、用户已翻页或高亮落入受影响槽位时丢弃、干净 JSON、拼音字段、去重和迟到结果保护。Lingxi 保留自己的星号 AI 标识，不照搬 Qingjian 的云朵图标。

两处行为是有意差异：Lingxi L2 请求必须携带 Lingxi 自己最近成功上屏的有界文本和 `context_revision`，不能因为 Qingjian 的旧实现不发送本地历史就省略上下文；Lingxi 不复制 Qingjian“首行末尾替换本地候选”的提示方法，也不保留任何联想区或 Tab 接受通路（见 §6.3、§6.4、§10）。Qingjian 参考实现没有 Lingxi 所要求的句界后自动 L3 纠错；L3 的自动替换、macOS probe/readback capability、iOS v1 关闭状态、自产句账本和 UTF-16 proof 仍完全按本文第 11 节执行。

## 9. 候选身份、分页、选择、提交与学习

### 9.1 身份模型

```text
CandidateIdentity {
    frame_id: u64,
    id: StableId,
    source: L1 | L2Candidate,
    text: String,
    key_span: ByteSpan,
    l1_base_id: Option<WordId>,
    l2_token_id: Option<u64>,
    proof_digest: Digest,
}

AssociationIdentity {   // 仅历史兼容类型，不参与展示、导航或提交
    frame_id: u64,
    id: StableId,
    source: Association,
    text: String,
    anchor_digest: Digest,
}

L2CandidateToken {
    token_id: u64,
    engine_instance: EngineInstanceId,
    composition_revision: u64,
    generation: u64,
    key_span: ByteSpan,
    text: String,
    normalized_syllables: [Syllable],
    proof_digest: Digest,
    scheme: String,
    dictionary_epoch: u64,
    proof_kind: "exact" | "deterministic_normalized",
    source: SegmentSource::L2Candidate,
}
```

`L2CandidateToken` 的 canonical 铸造和消费权属于 Engine；AI/FFI 只保存和搬运 opaque `token_id: u64`，不复制完整 token 的 text/syllables/engine 证明。Engine registry 在消费时重新核对 engine instance、composition revision、generation、key span、scheme、dictionary epoch、proof kind 和 digest；Swift 只渲染已验证的 CandidateIdentity。

`Engine::register_l2_candidates(candidates: &[format::ValidatedL2Candidate], stamp: &format::L2RegistrationStamp) -> Result<Vec<u64>, L2TokenError>` 是唯一铸造入口；`Engine::discard_l2_candidates(stamp: &format::L2RegistrationStamp) -> Result<(), L2TokenError>` 是 overlay 安装/发布失败时的回滚入口。输入必须是 Rust 已完成本地拼音/ParseProof 校验的候选，最多登记响应上限 2 条；同一 stamp、text、proof digest 重复登记幂等返回同一 token ids，generation/composition revision/dictionary epoch 变化立即使旧 token 失效。登记和 Candidate overlay 发布由 FFI 编排为“register → install → publish”，token 在 overlay 发布前不可消费；任一步失败都 discard，不能出现 UI 可见候选没有可消费 token 或留下孤儿 token 的中间状态。

`frame_id` 只在当前发布快照内有效。UI 不得把数字位置当作稳定身份，不得自己拼装 L2 token，不得用 L1 数组下标伪造 L2 身份。Engine 登记 L2 token 时必须绑定 engine instance、composition revision、key proof、读音、文本和 generation。`AssociationIdentity` 只为旧 wire/bridge 编解码保留，不得进入发布快照、Tab 判定或任何提交路径。

### 9.2 分页和普通选择

- 首行投影为完整 `L1[0..n)` 加上附加的 `published_l2_count` 个补充槽，共 `n + published_l2_count` 项；`published_l2_count` 只由 `min(validated_l2_count, l2_replacement_slots)` 决定（最多 1–2），与 `page_capacity` 无关。该总数可以超过 `page_capacity`，宿主必须滚动或分页绘制，不得按 `page_capacity` 截断 L1。后续页从完整 `L1` 序列中未显示项继续分页。当前第一页已经显示的同文 L1 不重复放入补充槽；静态词库中存在但当前快照未显示的同文词仍可作为 L2。
- L1 的编号只覆盖 `L1[0..n)`，补充槽位没有序号、没有命中区、没有 payload；补充候选不重复出现在第二页，不改变 L1 的完整可达性，不创建虚假 L1 index。
- L1 选择沿现有 Engine Select、Commit、Learner 管线。
- L2 只有 supplement 与 promote：supplement 不可选择、不可提交；promote 后的提交必须先消费当前可信 `token_id`，Engine registry 根据 opaque id 取回并消费完整 `L2CandidateToken`，AI 只携带 token id 和 proof digest，然后沿同一 Engine Select/Commit 管线提交实际 L2 文本；该 token 由 Engine 基于当前 `ParseProof`、`L2Candidate.evidence` 和 engine instance 生成，不要求候选已有 `WordId`，因此可以提交词库中不存在但通过当前拼音证明的文本。Engine/FFI 的 trusted target 增加 `L2Candidate { token_id: u64 }`；提交结果使用独立 `source = L2Candidate`，记录本地核验读音、当前 key 和有界上下文。不能让 Swift 直接向宿主写 Provider 文本。
- 任何选择、Space、Enter、删除、Reset、目标切换或新 key 都使旧 L2 快照失效（旧联想快照不再存在）。
- 同一帧同一身份最多提交一次；重复点击、迟到回调或重复数字事件不得重复上屏。

**实现状态（2026-10-20）**：`promote` 是契约要求、**当前实现尚未完成**。已落地的只有 supplement 只读展示；`L2Candidate { token_id }` 的 FFI/宿主提交与学习路径尚未接线。在 promote 按 §17 验收通过前，不得声称 L2 提交、L2 学习或“补充候选可选”已实现。

### 9.3 学习

L1 选择记录现有文本、规范读音、上下文和选择来源。L2 只有两种产品行为：**supplement**（只读展示，不可选择、不可提交，因此不产生学习）和 **promote**（把一条已通过校验的补充候选提升为可提交候选；契约要求、当前尚未实现，见 §9.2“实现状态”）。只有 promote 后的提交进入学习，并记录：

- 实际被用户 promote 并提交的 L2 文本；
- 当前 key 经过本地核验的规范读音，而不是模型声称的读音；
- 当前已选前缀和 Lingxi 自产的有界上下文；
- `source = L2Candidate` 和 L2 提交事件。

L2 的文本即使原本已在静态词库中，也按一次实际选择进入既有学习语义；Engine 的 `SegmentSource` 增加 `L2Candidate`，FFI 的 trusted target 增加 `L2Candidate { token_id: u64 }`，Engine registry 根据 token id 取回本地核验读音；词库外文本使用 registry 中的本地核验读音进入受控学习记录，不要求伪造 `WordId`。如果文本与 L1 文本相同，来源仍保留为 L2。L2 失败、仅展示而未 promote、Provider confidence 和旧联想载荷都不学习。

联想不再有“接受”语义：它不能进入后续上下文或自产句账本，调用普通候选学习接口、增加词选择计数、改变词库排序权重或计入任何质量统计。

## 10. Tab 优先级与候选翻页冲突

Tab **没有**联想优先路径，也不存在“Tab 提交文本”分支。固定规则只有两条，按顺序判断：

1. 当前 composition 非空，且宿主或设置把 Tab 绑定为候选移动（默认绑定）：高亮在已发布候选页内逐个后移，越到末项后停在末项或交回宿主既有行为；不提交任何文本，不生成或接受 L2 补充候选。
2. 否则（无 composition，或宿主未把 Tab 绑定给候选移动）：Tab 传给宿主，不由 Lingxi 伪造提交。

L2 补充候选不参与 Tab 导航：Tab 不因末尾存在补充槽位而改变步数或终点，也不能选择或提交补充候选。旧 `AssociationAccept` 路径不得从 Tab 或其他任何按键构造；如果仍有兼容解码得到的联想，它们在发布前已被清空，因此不会影响 Tab 判定。

### 10.1 Engine/宿主提交契约

跨 Engine、FFI 和宿主的提交类型固定如下；实现可以按语言命名规范调整字段名，但不得改变语义：

```text
PreparedCommit {
    prepared_id: PreparedCommitId,
    composition_revision: u64,
    selected_text: String,
    normalized_reading: Reading,
    preflight_digest: Digest,
    source: L1 | L2Candidate | Association,   // Association 仅历史兼容，生产路径不得构造
    l2_token_id: Option<u64>,
}

AssociationAcceptProof {   // 仅历史兼容类型，生产路径不产生
    composition_revision: u64,
    generation: u64,
    l1_prepared_digest: Digest,
    association_identity: AssociationIdentity,
    association_text: String,
    anchor_digest: Digest,
}

CommitPreviewError = NoComposition | NoDefaultCandidate | InvalidParseProof | StaleComposition

AtomicCommitReceipt {
    prepared_id: PreparedCommitId,
    source: L1 | L2Candidate | Association,   // Association 仅历史兼容
    preflight_digest: Digest,
    committed_text_digest: Digest,
    committed_utf16_range: Utf16Range,
    l1_segment_range: Utf16Range,
    association_segment_range: Option<Utf16Range>,   // 生产路径恒为 None
    document_anchor: DocumentAnchor,
    cursor_anchor: CursorAnchor,
    commit_sequence: u64,
    host_succeeded: bool,
}

CommitOutcome {
    receipt: AtomicCommitReceipt,
    new_generation: u64,
    learner_event: Option<LearnerEvent>,
    source: L1 | L2Candidate | Association,
}
```

`Engine::preview_l1_candidate(candidate: CandidateIdentity) -> Result<PreparedCommit, CommitPreviewError>`、`Engine::preview_default_commit(composition: CompositionSnapshot) -> Result<PreparedCommit, CommitPreviewError>` 和 `Engine::preview_l2_candidate(token_id: u64) -> Result<PreparedCommit, CommitPreviewError>` 都只读，不推进 revision、不写 `last_commit`、不调用 Learner。Engine registry 根据 opaque token id 取回完整 token；FFI/Swift 不持有或复制完整 token。Engine::confirm_commit(prepared, receipt) -> Result<CommitOutcome, CommitError>` 只有在 receipt 的 `prepared_id`、source、preflight digest、committed text digest、范围和 document/cursor anchor 与 prepared 完全匹配时才成功；它原子消费 prepared id，重复 confirm、错序 receipt、缺失/伪造 receipt 或 stale candidate 全部拒绝。宿主原子写入失败必须证明没有部分文本，Engine 和 ProducedSpanLedger 都不得登记成功。`preview_l2_candidate` 只服务于 supplement 通过 **promote** 后的提交：未 promote 的补充候选没有 `l2_token_id`，也没有任何提交入口。`Engine::preview_association_commit` 与 `AssociationAccept` 是为旧测试和旧 bridge 镜像（`apple/macos/Sources/AIHostBridge/AssociationContract.swift`）保留的兼容面：生产 input 路径不得调用它们，不得构造 `AssociationAcceptProof`，也不得产生 `association_segment_range`；若被错误调用必须按拒绝处理，不能写入部分文本。

## 11. 句界触发和 Lingxi 自产句账本

### 11.1 触发条件

L3 自动纠正只在以下事件序列成立时触发：

1. Lingxi 通过 L1 或 L2（promote 后的 `L2Candidate`）向宿主成功上屏一段文本，并收到宿主回执或平台适配器的等价成功确认。句界事件只能为该 commit sequence 创建一次新的 pending sentence；已处于 applied、undone 或 invalid 的 sentence 不得被再次纳入组合。
2. 随后用户输入下列句界事件之一：中文或英文句号、问号、叹号（`。！？.!?`），或按回车形成句界；ASCII 点号只有在不属于数字、小数、版本号、网址或主机名内部时才算句界。句界事件必须能与刚刚的 Lingxi commit 关联。
3. 句界前的目标文本已在 Lingxi 自产账本中登记，且当前会话、目标、文档锚点和光标仍可验证。
4. macOS 的宿主自动替换能力（`probeAtomicReplaceExactUTF16Range`、`attributedSubstring` 精确回读、自产范围/UTF-16/digest proof）、L3 自动纠正开关、Provider、隐私授权和发送门全部允许；macOS 不存在可检查的 Full Access 开关，不申请 Accessibility/AX。iOS 键盘扩展在 v1 固定关闭 L3 自动纠正。

句号或回车本身若只是上屏原始按键、没有可验证的 Lingxi 句子前缀，不触发 L3。其他输入法、系统听写、粘贴、宿主恢复的历史文本和用户手工编辑不能自动获得自产资格。句号或回车本身若只是上屏原始按键、没有可验证的 Lingxi 句子前缀，不触发 L3。其他输入法、系统听写、粘贴、宿主恢复的历史文本和用户手工编辑不能自动获得自产资格。句号或回车本身若只是上屏原始按键、没有可验证的 Lingxi 句子前缀，不触发 L3。其他输入法、系统听写、粘贴、宿主恢复的历史文本和用户手工编辑不能自动获得自产资格。`find_contiguous_sentence` 只能从最后一个未 finalized 的 suffix 组成 sentence；遇到已 `applied`、`undone` 或 `invalid` 的 span 就截断，不把它作为后续句子的 `previous_span` 继续组合。句界重复事件由 `boundary_id` 去重；没有新未 finalized span 的连续回车/句号只完成普通宿主行为，不创建或发送新的 L3 请求。

### 11.2 账本结构

```text
ProducedSpan {
    span_id: SpanId,
    session_id: SessionId,
    activation_id: ActivationId,
    generation_start: u64,
    generation_end: u64,
    commit_sequence: u64,
    document_anchor: DocumentAnchor,
    utf16_range: { start: u64, end: u64 },
    exact_text: String,
    utf8_digest: Digest,
    source: L1 | L2Candidate | Association | RawLingxiCommit,   // Association 仅历史兼容，新账本条目不得使用
    previous_span: Option<SpanId>,
    valid: bool,
}

ProducedSentence {
    sentence_id: SentenceId,
    component_span_ids: [SpanId],
    session_id: SessionId,
    activation_id: ActivationId,
    commit_sequence_start: u64,
    commit_sequence_end: u64,
    document_anchor: DocumentAnchor,
    cursor_anchor: CursorAnchor,
    utf16_range: Utf16Range,
    expected_text: String,
    expected_utf8_digest: Digest,
    correction_generation: u64,
    state: pending | applied | undone | invalid,
}

ProducedSpanProof {
    sentence_id: SentenceId,
    component_span_ids: [SpanId],
    session_id: SessionId,
    activation_id: ActivationId,
    correction_generation: u64,
    expected_text: String,
    expected_utf8_digest: Digest,
    utf16_range: Utf16Range,
    document_anchor: DocumentAnchor,
    cursor_anchor: CursorAnchor,
}
```

`ProducedSentence` 是按相同 session/activation、连续 commit sequence、`previous_span`、相邻 UTF-16 范围和同一文档的**连续性证明**从多个 `ProducedSpan` 组合出的可验证句子单位；不要求各 span 的 cursor anchor 或 document revision 相等。连续性证明要求没有外部编辑事件，后一个 span 的 commit sequence/previous_span 接续前一个 span，范围相邻，且相邻 digest/文档标识能按 `DocumentAnchor` 的兼容关系连接。`ProducedSentence.cursor_anchor`/`document_anchor` 是 `find_contiguous_sentence` 或 `prove_exact` 读取当前宿主状态后冻结的句子级 proof，不是 component spans 的共同旧锚点。它的完整文本和范围只来自 component spans，不能覆盖未登记文本。`ProducedSpanProof` 是 ledger 生成的不可伪造只读证明，不能由 Provider 或 Swift 创建。账本状态转移为 `pending`（句界后等待结果）→ `applied`（成功 atomic replace）或 `undone`（成功安全撤销）；外部编辑、范围/锚点失效、session/activation 变化、超出 ring 容量或能力/授权撤回转为 `invalid`。只有 `pending` 可以接受 L3 结果，只有 `applied` 且满足最新事务条件可以 undo，`undone`/`invalid` 永不重新触发。`correction_generation` 属于 `source_sentence_id` 对应的句子事务，而不是跨句全局计数器；`ledger.next_correction_generation(sentence_id)` 只为该 sentence 分配下一个值。新句界只为新 sentence 分配自己的值，不使其他 sentence 的在途 L3 请求失效。`current.correction_generation_for(sentence_id)` 是 §14.2 的比较值。账本只记录 Lingxi 自己成功写入的确切文本、范围、代际、会话和宿主锚点。它不是宿主全文缓存，也不能用于推断未记录的范围。默认只保留当前目标、当前 activation 下最近的有限句段，容量上限由平台计划冻结；超出容量的最老账本条目失效，不回收为可写范围。

### 11.3 代际、撤销、失效和跨宿主边界

- 新 key、删除、选择、上屏、目标切换、deactivate、secure、配置或隐私变化推进 `composition_generation` 并使 L2 状态失效。`correction_generation` 只在目标自产句的 ledger proof、document anchor、expected digest、目标范围或授权/平台能力失效时推进；句界后用户继续输入不会仅凭新的 composition generation 杀死仍精确可证明、且目标范围外未被修改的 L3 请求。
- 用户撤销一次 Lingxi commit、外部编辑覆盖目标范围、光标落入或跨越目标 sentence range、目标 sentence 内部锚点 digest 变化、回执缺失或会话结束时，对应账本条目立即标记 `invalid`；目标 sentence 之后新增文本、document_revision 单独变化或光标移动到目标句范围之外且没有外部编辑，不使该 sentence proof 失效。
- 句界后的 L3 替换本身只生成新的 `transaction_id` 并把目标 sentence 标记为 `applied`，不得把替换文本伪装成一次新的普通输入，也不得重复触发自身纠正循环；它不推进该 sentence 的 `correction_generation`。只有外部编辑、目标证明失效、会话/授权/平台能力失效等非 Lingxi 自身写回事件才推进 `correction_generation`。替换事务的生成来源必须标记为 `L3AutoCorrection`。
- 每个宿主拥有独立 `session_id` 和 `activation_id`。macOS IMK 的范围不能跨到另一个应用或另一个控制器；iOS 键盘扩展不能把主 App 的文本证明当作自己的范围。跨宿主、跨目标、跨 activation 默认全部失效。
- 账本失效只阻止 L3 写回，不删除用户已经看到的原文，不触发全文重扫，不自动重试。

### 11.4 自动纠正的行为范围

L3 自动纠正的产品含义严格限定为**已上屏自产句中的错别字替换**。首版每次自动纠正最多允许 **1–2 个局部替换**，每个 edit 的源文本和 replacement 都必须各是一个汉字；必须保持自产句的字符数量、标点、空白布局、词序和句子含义。不得增删字符、替换词组、合并或拆分句子、调整语法、润色风格、改写语气、改变标点、移动文本或追加新句。所有 edit 必须完全落在同一个 `ProducedSentence` 的 proof 内，按原文顺序不重叠。

Provider 请求和结果必须声明 `correction_kind = "typo_only"`。Rust/宿主校验至少拒绝空 replacement、非汉字替换、标点/空白变化、字符数量变化、跨 sentence proof edit、超过 2 个 edit、非局部改写和无法保持句界的结果。无法用确定性规则证明“只改错别字”的结果整条丢弃，不能因为模型声称“语法更好”而自动替换。

## 12. L3 精确替换、Unicode 和失效安全

### 12.1 L3 结果 schema

L3 的纠错目标是一个已完成的 `ProducedSentence`，可以由多个连续、相邻、同一 activation 的 Lingxi 产出 span 组成；不能把“最近一次 commit”误当成完整句子，也不能把不相邻的 span 拼成句子。Rust canonical ledger 生成并保存：

Provider wire 只允许以下响应；它不携带本地身份、宿主范围或 generation：

```text
L3ProviderResponse {
    schema_version: 1,
    correction_kind: "typo_only",
    expected_utf8_digest: Digest,
    replacement_text: String,
    edits: [LocalEdit],
}
```

Rust 收到并验证 `L3ProviderResponse` 后，才把本地 request stamp、`source_sentence_id`、session/activation、correction generation、config/privacy revision、expected text 和 current host snapshot 绑定成内部 `L3CorrectionResult`；Swift 不直接构造内部结果。

```text
L3CorrectionResult {
    schema_version: 1,
    correction_kind: "typo_only",
    source_sentence_id: SentenceId,
    session_id: SessionId,
    activation_id: ActivationId,
    correction_generation: u64,
    config_revision: u64,
    privacy_revision: u64,
    cursor_anchor: CursorAnchor,
    document_anchor: DocumentAnchor,
    expected_utf8_digest: Digest,
    expected_text: String,
    replacement_text: String,
    edits: [LocalEdit],
}

LocalEdit {
    relative_utf16_start: u64,
    relative_utf16_end: u64,
    expected_text: String,
    replacement_text: String,
}

L3ValidationContext {
    session_id: SessionId,
    activation_id: ActivationId,
    correction_generation: u64,
    config_revision: u64,
    privacy_revision: u64,
    current_document_anchor: DocumentAnchor,
    current_cursor_anchor: CursorAnchor,
    target_range: Utf16Range,
    platform_atomic_replace_ready: bool,
}

ValidatedL3Correction {
    source_sentence_id: SentenceId,
    session_id: SessionId,
    activation_id: ActivationId,
    correction_generation: u64,
    expected_text: String,
    replacement_text: String,
    expected_utf8_digest: Digest,
    edits: [LocalEdit],
    proof: ProducedSpanProof,
    pre_write_cursor_anchor: CursorAnchor,
    pre_write_document_anchor: DocumentAnchor,
}

AtomicReplaceRequest {
    source_sentence_id: SentenceId,
    session_id: SessionId,
    activation_id: ActivationId,
    utf16_range: Utf16Range,
    expected_text: String,
    expected_utf8_digest: Digest,
    replacement_text: String,
    correction_generation: u64,
    pre_write_cursor_anchor: CursorAnchor,
    pre_write_document_anchor: DocumentAnchor,
}

AtomicReplaceReceipt {
    transaction_id: TransactionId,
    source_sentence_id: SentenceId,
    session_id: SessionId,
    activation_id: ActivationId,
    correction_generation: u64,
    host_succeeded: bool,
    pre_write_cursor_anchor: CursorAnchor,
    pre_write_document_anchor: DocumentAnchor,
    new_utf16_range: Utf16Range,
    new_cursor_anchor: CursorAnchor,
    new_document_anchor: DocumentAnchor,
    old_text: String,
    new_text: String,
    old_utf8_digest: Digest,
    new_utf8_digest: Digest,
}
```

首版只允许一个 `ProducedSentence` 对应一个原子替换事务；`expected_text` 和 `replacement_text` 都表示同一个 `source_sentence_id` 的完整句子文本，必须通过 expected UTF-8 digest、UTF-16 range 和当前文档回读证明。`edits` 只是对两段完整文本之间差异的确定性审计证明，必须包含 1–2 个局部 edit；每个 edit 的 UTF-16 范围对应一个汉字且 replacement 也恰好是一个汉字。所有 edit 必须落在同一 `ProducedSentence` proof 的范围内、按顺序不重叠，且完整 `replacement_text` 与 `expected_text` 保持相同字符/UTF-16 长度；不能表达全文外 patch、增删字符、词组替换或多个互不相邻文档修改。Provider 不能返回宿主全文或任意绝对范围。validator 必须确定性地从 `expected_text` 按 relative edits 重建 `replacement_text`：`apply(edits, expected_text) == replacement_text`，并逐 Unicode scalar 断言所有非 edit 区域完全相同；`edits` 为空或超过 2 个时必须拒绝；任何 edits 之外的差异、edit 顺序/重叠或重建失败都整条拒绝。

宿主执行的是一次 `atomic_replace_exact_utf16_range(request: AtomicReplaceRequest) -> AtomicReplaceReceipt`；`AtomicReplaceRequest` 由 Rust validator/ledger proof 组装，包含 `source_sentence_id`、session/activation、proof 提供的 `utf16_range`、`expected_text`、`expected_utf8_digest`、完整 `replacement_text`、correction generation，以及 validator 从 `L3ValidationContext` 冻结的 `pre_write_cursor_anchor`/`pre_write_document_anchor`。宿主必须在写入瞬间通过 `attributedSubstring` 和当前宿主状态再次验证 request 的 pre-write anchor、session、document、范围和 expected digest；任一不符就返回 `host_succeeded=false` 且不写入。receipt 必须回显这两个 pre-write anchor，并另存写入后的 `new_cursor_anchor`/`new_document_anchor`/`new_utf16_range`；宿主整段写入 `replacement_text`，不得按 edits 逐项执行，也不得“先删后写”。

### 12.2 原子替换流程

Canonical validation and ledger APIs are fixed as follows: `ProducedSpanLedger::prove_exact(sentence_id: SentenceId, expected_utf8_digest: Digest, range_proof: &HostRangeProof) -> Result<ProducedSpanProof, LedgerError>` is the sole source of the document UTF-16 range and full contiguous sentence proof; `validate_l3_result(result: L3CorrectionResult, proof: &ProducedSpanProof, current: &L3ValidationContext) -> Result<ValidatedL3Correction, L3ValidationError>` returns a verified full-sentence replacement and copies the pre-write cursor/document anchors from the validated `HostRangeProof` into `pre_write_cursor_anchor/pre_write_document_anchor`; after the single host write, `ProducedSpanLedger::mark_replaced(sentence_id: SentenceId, correction_generation: u64, expected_digest: Digest, replacement_text: String, expected_pre_write_cursor_anchor: CursorAnchor, expected_pre_write_document_anchor: DocumentAnchor, receipt: &AtomicReplaceReceipt) -> Result<L3TransactionReceipt, LedgerError>` makes every component span ineligible for another automatic correction. No result field may provide an independent absolute document range. `L3TransactionReceipt` contains transaction id, session/activation, component span ids, sentence id, old/new full text and digests, old/new UTF-16 range, correction generation, document/cursor anchors and the successful `AtomicReplaceReceipt`.

`mark_replaced` 只有在 receipt 的 `host_succeeded`、source sentence、session/activation、correction generation、old digest、new digest 以及 receipt 回显的 **pre-write** document/cursor anchor 全部与 validated request 匹配，并且 `new_utf16_range` 长度等于 `replacement_text` 的 UTF-16 长度、`new_document_anchor` 属于同一文档、`new_cursor_anchor` 位于合法的新范围边界时，才将该 sentence 及其 component spans 置为不可再次自动纠正；receipt 的 `new_*` anchor 和新范围写入 `L3TransactionReceipt`，供后续 undo 做 post-write 校验。缺失或伪造 receipt 必须拒绝。`L3TransactionReceipt` 必须保留 expected/replacement 两份完整句子文本，供安全 undo 进行整句原子恢复。

`ProducedSpanLedger` 的 canonical 所有权属于 Rust Core；Swift 的 `OwnCommitReceipt` 只是宿主 receipt adapter，通过 versioned FFI 上报成功的 text/range/anchor/sequence，不持有第二份可判定 ledger。Rust ledger 接收外部编辑、光标、应用切换和撤销失效事件，并是唯一生成 `ProducedSpanProof` 的事实源。

```text
L3TransactionReceipt {
    transaction_id: TransactionId,
    session_id: SessionId,
    activation_id: ActivationId,
    component_span_ids: [SpanId],
    source_sentence_id: SentenceId,
    expected_text: String,
    replacement_text: String,
    expected_utf8_digest: Digest,
    replacement_utf8_digest: Digest,
    expected_utf16_range: Utf16Range,
    replacement_utf16_range: Utf16Range,
    correction_generation: u64,
    document_anchor: DocumentAnchor,
    cursor_anchor: CursorAnchor,
    atomic_receipt: AtomicReplaceReceipt,
    state: applied | undone,
}

CursorAnchor {
    document_id: Digest,
    utf16_offset: u64,
    selection_empty: bool,
    surrounding_utf8_digest: Digest,
}

DocumentAnchor {
    document_id: Digest,
    document_revision: u64, // ordering/diagnostic only; never an equality gate
    target_prefix_utf8_digest: Digest, // bounded bytes inside target sentence at its start
    target_suffix_utf8_digest: Digest, // bounded bytes inside target sentence at its end
}

`document_revision` 只用于排序、诊断和发现宿主重排；它不能因为用户在目标 sentence 之后继续输入就单独使 L3 失效。两个 target digest 只覆盖目标 sentence 内部边界窗口，不覆盖 sentence 之后的可增长文本。L3 是否仍可写回以 `document_id`、ledger sentence id、ProducedSentence 的完整 expected digest、精确 UTF-16 range、当前 HostRangeProof 和目标范围未被外部编辑破坏为准。

`HostReadbackWindow` 由 Swift/宿主在句界前后以 attributedSubstring/readback 生成，包含 `session_id`、`activation_id`、当前 `DocumentAnchor`、`CursorAnchor`、一个由宿主选择的 `window_range`、`window_text`、window UTF-8 digest 和 capability revision；window 只围绕当前光标，不能冒充目标 sentence range。`HostRangeProof` 由 Rust ledger 根据 ProducedSentence 的唯一 range 请求宿主再次精确回读后生成，包含 `source_sentence_id`、目标 `Utf16Range`、完整 expected text/digest、pre-write anchors 和 capability revision。二者都是一次性只读输入证据，不是第二份 ledger。Rust 不读取宿主 API，只验证这些 snapshot 与自己的 ProducedSpanLedger/ProducedSentence 是否一致。

`find_contiguous_sentence(session, activation, cursor, window: &HostReadbackWindow)` 只用宿主窗口确认当前 cursor/document continuity，sentence 的 range/text 仍只能来自 component spans；`prove_exact(sentence_id, expected_utf8_digest, range_proof: &HostRangeProof) -> Result<ProducedSpanProof, LedgerError>` 只接受宿主回读与 ledger range/text/digest 完全匹配的 range proof。`L3ValidationContext` 的 ledger 状态、sentence id、correction generation、transaction id 由 Rust 提供；window/range proof 中的文档/光标/范围/能力字段由宿主提供，二者在 Rust validator 边界合并，Swift 不得填充 ledger 状态。`L3UndoContext` 同样把 `latest_transaction_id`/state/generation 视为 Rust ledger view，把 current text/digest/range/anchors 视为本次 `HostRangeProof`。

L3UndoContext {
    session_id: SessionId,
    activation_id: ActivationId,
    source_sentence_id: SentenceId,
    latest_transaction_id: Option<TransactionId>,
    current_correction_generation: u64,
    current_text: String,
    current_utf8_digest: Digest,
    current_utf16_range: Utf16Range,
    current_cursor: CursorAnchor,
    current_document: DocumentAnchor,
}

UndoReceipt { transaction_id: TransactionId, restored_text: String, restored_utf8_digest: Digest, restored_utf16_range: Utf16Range, atomic_receipt: AtomicReplaceReceipt, ledger_state: "undone", restored_correction_generation: u64 }
L3UndoError = NotLatest | NewInputOverlaps | StaleAnchor | DigestMismatch | AlreadyUndone | HostFailure
```

`L3AutoCorrection::undo(transaction_id: TransactionId, current: &L3UndoContext) -> Result<UndoReceipt, L3UndoError>` 是唯一的 Lingxi 自动纠错撤销入口。它必须要求 `current.latest_transaction_id == receipt.transaction_id`、`current.current_correction_generation == receipt.correction_generation`，并匹配 receipt 的 post-write document/cursor anchor、当前完整 replacement text 和 new digest；成功后只把该 sentence/组件状态置为 `undone`，不推进 correction generation，不重启 L3。

`L3AutoCorrection::undo` 不自行拦截所有 Cmd+Z，也不创建独立的全局快捷键；macOS 由宿主 undo manager 将一次 L3 atomic replace 注册为一个独立 undo group，用户通过宿主原生撤销触发该 transaction 的 undo callback，callback 再调用上述 `L3AutoCorrection::undo(transaction_id, current)`。iOS/其他宿主只有在能提供等价的单事务 undo callback 时才启用该入口；否则不暴露 L3 专用撤销动作。L3 undo 不能与之前的 L1/L2/Association commit 合并，成功或拒绝都必须让 ledger 按回执和当前 anchor 更新，且拒绝时不能消费其他宿主 undo 单元。

伪代码行为契约如下，伪代码不规定具体实现语言：

```text
on_sentence_boundary(event):
    if ledger.boundary_already_processed(event.boundary_id): return
    if not event.commit_ack.is_lingxi_owned: return
    sentence = ledger.find_contiguous_sentence(event.session, event.activation, event.cursor, event.host_readback_window)
    if sentence is absent or sentence.state != pending:
        return
    if not ledger.has_new_unfinalized_spans_since_last_boundary(sentence.sentence_id):
        return
    if not privacy_gate.allows_l3_auto_correction:
        return
    if not current_config.l3_auto_consent.is_granted:
        return
    if not platform_capability_gate.ready:
        return
    correction_generation = ledger.next_correction_generation(sentence.sentence_id)
    ledger.mark_pending(sentence.sentence_id, event.boundary_id, correction_generation)
    scheduler.enqueue_l3(sentence, correction_generation, host_now_ms)

on_l3_result(result):
    target_generation = current.correction_generation_for(result.source_sentence_id)
    if not stamps_match(result, current_session, current_activation,
                        target_generation, current_document):
        drop_without_side_effect()
        return
    proof = ledger.prove_exact(result.source_sentence_id,
                               result.expected_utf8_digest,
                               current.host_range_proof)
    if proof is error or ledger.status(result.source_sentence_id) != pending:
        drop_without_side_effect()
        return
    validated = validate_l3_result(result, proof, current_l3_validation_context)
    if validated is error:
        drop_without_side_effect()
        return
    if validated.edits.is_empty() or validated.edits.count > 2:
        drop_without_side_effect()
        return
    if validated.rebuild(validated.expected_text, validated.edits) != validated.replacement_text:
        drop_without_side_effect()
        return
    if validated.replacement_text == validated.expected_text:
        record_noop_and_invalidate_request()
        return
    receipt = host.atomic_replace_exact_utf16_range(AtomicReplaceRequest {
        source_sentence_id: validated.source_sentence_id,
        session_id: validated.session_id,
        activation_id: validated.activation_id,
        utf16_range: proof.utf16_range,
        expected_text: validated.expected_text,
        expected_utf8_digest: validated.expected_utf8_digest,
        replacement_text: validated.replacement_text,
        correction_generation: validated.correction_generation,
        pre_write_cursor_anchor: validated.pre_write_cursor_anchor,
        pre_write_document_anchor: validated.pre_write_document_anchor,
    })
    if receipt is error:
        drop_without_side_effect()
        return
    mark_result = ledger.mark_replaced(validated.source_sentence_id, validated.correction_generation,
                                       validated.expected_utf8_digest, validated.replacement_text,
                                       validated.pre_write_cursor_anchor,
                                       validated.pre_write_document_anchor, receipt)
    if mark_result is error:
        quarantine_failed_receipt_and_stop()
        return
```

### 12.3 Unicode、UTF-16 和 UTF-8 规则

- Swift/宿主文档 API 的范围使用 UTF-16 code unit；Rust 内部文本和摘要使用 UTF-8 字节。二者只能通过宿主提供的确定性映射转换，禁止把 byte offset、Unicode scalar index、grapheme cluster index 和 UTF-16 offset 直接强转。
- `utf16_start` 和 `utf16_end` 必须落在宿主字符串的合法 UTF-16 边界，不能落在 surrogate pair 中间。对应 UTF-8 范围必须落在完整 UTF-8 code point 边界，不能切开多字节序列。
- 读取 expected text 时必须得到与账本完全一致的 UTF-8 字节摘要和字符串；只比较字符数、NFC 后文本或显示文本不够。
- replacement text 不能含 NUL、未批准控制符、孤立 surrogate 或无效 UTF-8；组合字符可以保留，但不得因此改变目标范围。
- 先验证所有边界、范围、代际和锚点，再调用宿主的单次原子替换接口。任何一项验证失败，文档完全不变。宿主若不提供可证明的原子替换，L3 自动纠正必须停用或只报告不可应用状态，不得执行“先删后写”的两步操作。

### 12.4 撤销和失败

L3 替换必须登记为独立事务，包含 `transaction_id`、source sentence、component span ids、correction generation、expected/replacement 完整文本与 digest、UTF-16 range、session、cursor 和 document anchor。宿主支持事务撤销时，撤销只能恢复该事务的原始自产句文本，不得覆盖事务之后用户的新输入；若无法安全恢复，则拒绝撤销而保持当前文档。

以下任一条件导致事务失效并且文档不变：Provider 失败、超时、解析失败、macOS 平台自动替换能力缺失、iOS 键盘扩展 v1、密码框、安全输入、用户光标落入或跨越目标 sentence range、外部文档变化、session/activation 不同、correction_generation 过期、sentence 已被使用或回执未证明成功。不能部分写回，不能用旧结果补偿新文档。

## 13. 隐私、授权和 Provider 区分

### 13.1 公共门禁

- 密码框、安全输入、敏感目标或隐私策略禁止时，不发送任何 L2/L3 云请求；已经在途的请求物理取消，迟到结果零副作用。
- 出设备前由 Swift 对 L2 请求做本地脱敏。L2 脱敏后若不能维持当前 key、候选或上下文绑定，则跳过本次请求。
- L3 是经过独立 `l3_auto_consent` 的窄例外：为让 provider 返回与 ledger `expected_text` 完全一致的纠错结果，允许发送**刚刚由 Lingxi 产生的完整自产句原文**，不对该自产 span 做掩码或替换；不得发送全文、剪贴板、用户画像、其他 span 或未授权上下文。授权 UI 必须明确显示实际 provider、origin、整句原文会被发送和数据保留风险。密码框、安全输入、敏感目标、平台能力门或隐私策略任一禁止时直接不发送。
- 目标上下文、历史、用户画像和事务日志留在设备。L2 只发送当前必要 key、有限候选和经脱敏的有界 Lingxi 上下文；L3 只发送上述已明确授权的单个自产句原文，不发送全文或其他 span。
- L3 自动纠正必须有 macOS 的平台自动替换能力和明确的平台适配器能力。通过条件是 `l3_auto_consent`、`probeAtomicReplaceExactUTF16Range` 能力探测、`attributedSubstring` 精确回读，以及自产文本的 UTF-16/UTF-8/digest/anchor proof 全部通过；macOS 不使用不存在的 Full Access 开关，也不申请 Accessibility/AX。iOS 键盘扩展 v1 固定关闭 L3 自动纠正。无法提供 macOS 能力的宿主关闭 L3，保持原文。平台能力门不是用户已经同意云端上传的替代物；有能力门仍需独立 provider 和授权门。
- 保存配置不等于授权。保存 endpoint、模型或 Key 不能自动开启 AI、不能自动创建 consent、不能自动发送首个请求。
- API Key、session token 和任何凭据不得进入 Rust、FFI、日志、环境变量、URL、请求正文、测试固定件、错误文本或仓库。

### 13.2 cloud

cloud 仍是 Lingxi 托管服务路径：

- 使用短生命周期 session token；不得把用户身份主键放入请求。
- L3 cloud 请求适用 §13.1 的自产句窄例外：为满足 exact-text 回显，发送已获独立授权且刚由 Lingxi 产生的完整 `ProducedSentence` 原文，不做 L2 请求那种掩码或替换；只发送单个有界句子，不发送全文、其他 span 或额外历史。cloud 的服务端不落日志/请求释放证据、目的 endpoint 白名单、安全输入、独立授权和最终发送门仍全部必须通过。
- 没有服务端不落日志/请求释放的可验证证据时，cloud gate 保持关闭；不能用安装成功、mock、HTTP 探活或 cloud 配置替代证据。
- cloud 失败只回退当前 L1，不自动切换 Local，不自动启动 L3。

### 13.3 直接 cloud

cloud 是独立的 Swift Provider adapter，不是cloud 的假 token 模式：

- 长期 API Key 只从本机 旧凭据存储 由 Swift 读取，并只用于已批准的实际 HTTPS origin 的 Authorization header；Rust、FFI、日志和正文永远看不到它。
- 请求会关联用户在第三方服务的账户。授权 UI 必须明确显示目的主机、发送字段、用途和第三方账户关联/数据保留风险；不能声称 Lingxi 能保证第三方不落日志。
- L2 cloud 专属 `fieldScope` 必须精确为：`cloud-l2-v1:composition.keys,composition.candidates,context`。当前 macOS 旧实现中的 `cloud-v1:composition.keys,composition.candidates,context` 只作为旧 scope 识别；迁移不得把它当作新 scope 的授权，用户必须看到一次重新授权提示。
- 改变 origin、扩大 fieldScope、撤回许可、改变 endpoint 或失去隐私门时，立即关闭 admission、物理取消旧请求并要求相应重新授权。模型或 Key 更新也必须使旧在途配置失效，但同 origin/同 scope 的配置更新不自动抹掉已明确的授权。
- 保存偏好和 旧凭据存储 的流程必须 save-before-publish。部分写入失败保持 gate 关闭和 L1，不假称跨存储原子回滚成功。
- cloud 不能绕过唯一 dispatcher、唯一 Scheduler、Rust 候选校验或 L3 自产范围门。网络返回的 lifecycle id 不是本地真值。

### 13.4 自动 L3 的独立授权

自动修改已上屏文本是独立的高影响行为，必须有独立的 `l3_auto_consent`；既有 Track C 显式改写/纠错授权、L2 授权、macOS 平台能力或 旧凭据存储 中存在凭据都不能替代它。iOS 键盘扩展 v1 不启用该行为。用户必须在授权 UI 中看到“Lingxi 将在句界后检查并可能自动替换由 Lingxi 产生的句子”，并看到实际 provider、目的 origin、发送字段和撤回入口。

默认授权策略如下：

- Local Provider：仍需 `l3_auto_consent`，但授权范围只允许本机处理，不形成云发送许可。
- cloud L3 使用上述自产句窄例外，不做 L2 式脱敏；必须通过目的 endpoint 白名单、安全输入、用户授权、精确文本授权文案、服务端不落日志/请求释放证据和最终发送门。L2 仍按本节的脱敏规则处理。
- cloud：需独立的 `cloud-l3-auto-v1:produced-sentence` scope，并同时显示实际 HTTPS origin、第三方账户关联和数据保留风险；不得用 L2 的 `cloud-l2-v1:composition.keys,composition.candidates,context` scope 代替。

撤回 `l3_auto_consent`、改变 provider/origin、扩大发送字段、macOS 能力探测/回读失败或收紧隐私门时，立即取消在途 L3 请求并使旧结果失效。iOS 键盘扩展 v1 不创建 L3 请求。旧配置迁移不得自动创建该授权；没有该授权时，句界仍可完成普通上屏，但不创建 L3 发送请求。

## 14. 调度、预算和 Generation

### 14.1 请求类型和默认预算

默认值用于首版行为验收，宿主以 `now_ms` 注入，不由 Rust 自行计时：

| 请求 | Local debounce / deadline | Cloud debounce / deadline |
|---|---:|---:|
| L2 补充候选请求（只读尾槽；不含联想任务） | 100ms / 650ms | 300ms / 7700ms |
| L3 自动纠正 | 100ms / 1500ms | 300ms / 8000ms |
| 同一请求族的总等待上限 | L2 从每个 composition enqueue 起单独计算 750ms；L3 从句界 enqueue 起单独计算 1600ms（含 100ms debounce） | L2 与 L3 不跨族相加；L2 Cloud 的 8000ms 与 L3 Cloud 的 8300ms 是各自独立的单次请求族 hard cap，不重试、不二次派发、不延迟到 hard cap 后再处理 |

这些预算以请求进入 Scheduler 的 `enqueue` 时刻为起点：`deadline_ms` 是由宿主 `now_ms` 计算出的绝对时间。每个 provider deadline 必须不晚于对应请求族的 total hard cap：L2 Local 为 100ms debounce + 650ms provider = 750ms，L2 Cloud 为 300ms + 7700ms = 8000ms；L3 Local 为 100ms + 1500ms = 1600ms；L3 Cloud 为 300ms + 8000ms = 8300ms。L3 Cloud 只有一次 provider dispatch，8000ms 是该次 dispatch 的执行上限，8300ms 是包含 debounce 的请求族 hard cap；没有第二次派发或重试。L2 的 composition 等待和 L3 的句界等待分别计时，不跨请求族相加；debounce 在 provider deadline 前发生，不在网络派发时重新起算。超过自身 hard cap 不发布。`aiResponseSpeed` 默认 `fast`；`balanced`/`deep` 可以提高模型输出预算，但不得提高本文字符、项目、槽位、隐私和证据上限。未知 OpenAI 兼容供应商不得收到未经确认的供应商专用思考参数。

### 14.2 Generation 检查

结果要产生任何 UI、提交、学习、账本或新请求副作用，必须同时满足：

```text
result.request.generation == current.composition_generation // L2 only; request stamp field is `generation`
result.correction_generation == current.correction_generation_for(result.source_sentence_id) // L3 only
result.session_id == current.session_id
result.activation_id == current.activation_id
result.config_revision == current.config_revision
result.privacy_revision == current.privacy_revision
result.composition_revision == current.composition_revision   // L2
result.source_sentence_id is valid in ledger                  // L3
result.cursor_anchor is compatible with the proven sentence range // L3; cursor may move after it
result.document_id == current.document_anchor.document_id
result.source_sentence_id == proof.sentence_id
result.expected_utf8_digest == proof.expected_utf8_digest
current.host_range_proof.target_utf16_range == proof.utf16_range
current.host_range_proof.expected_text == proof.expected_text
current.host_range_proof.expected_utf8_digest == proof.expected_utf8_digest
// document_revision is ordering-only; target boundary digests and exact range/text are checked by proof
result.engine_instance == current.engine_instance             // L2
```

任一项不符就是 `StaleDropped`，必须零副作用：不渲染、不提交、不学习、不写账本、不安排自动重试。物理取消是资源回收，不替代上述正确性检查。

## 15. 设置迁移和默认取舍

### 15.1 新设置

```text
behavior_revision: "2026-10-18-l1-l2-l3"
ai_master_enabled: Bool                  // 既有 AI 总开关；默认保留旧值，无旧值时 false
l2_enabled: Bool                         // L2 补充候选功能开关；新键缺失时安全默认 false
l2_replacement_slots: 1 | 2               // 默认 2
l3_auto_sentence_correction: Bool         // 默认 true，但必须过总开关、平台能力、consent/provider/privacy 门；iOS v1 固定 false-effective
l3_auto_consent: ConsentState             // 默认 absent/denied，必须由用户明确授予
provider: "local" | "cloud"             // 统一 Provider 通道；缺失/未知/读取失败取 local
ai_response_speed: "fast" | "balanced" | "deep"  // 默认 fast
```

现行设置里没有联想开关：联想在生产路径永不生成、永不发布、永不显示、永不接受，因此不存在“开启联想”或“关闭联想”的配置面。`l2_association_enabled` 不再是现行键，见 §15.2 的废弃迁移规则。

实现约定：Swift 属性名可以继续使用现有 `aiEnabled`、`aiResponseSpeed`、`correctionTailSlots`；持久化 JSON 和 Rust/FFI wire 使用批准的 snake_case 键。旧 `continuationEnabled` 不再有现行语义，只能作为 §15.2 描述的废弃 decode 输入。旧 `l2_provider`、`l3_provider` 和 `l2ProviderMode` 只作为一次性 decode 迁移输入，保存时统一写入 `provider`，不创建分层 Provider 状态。

`ai_master_enabled` 是总 admission 门：为 false 时，L2 和 L3 都不调度、不发送、不接受异步结果；L1 不受影响。`l2_enabled` 只控制 L2 补充候选，不控制 L3。`l3_auto_sentence_correction` 只控制 L3 自动行为；在 macOS 它必须同时满足总开关、独立 `l3_auto_consent`、probe/readback 平台能力、统一 provider 和隐私门；iOS 键盘扩展 v1 固定关闭 L3。这样用户可以关闭 L2 而保留已明确授权的 macOS L3，也可以关闭所有 AI 而始终保留 L1。

默认选择的理由：两个 L2 尾槽与用户要求的“最后 1–2 个词汇”一致，也与 Qingjian 的默认槽位经验一致；用户仍可改为一个以保留更多本地候选。开启 L2 只增加只读补充槽位，不产生联想通道，也不会因此取得云端授权；L3 默认开启产品选项以表达本设计的自动纠错行为，但默认没有 consent，因此不会静默读取、上传或修改文本；没有既有明确 AI 总开关时采用关闭，避免静默上云。

### 15.2 旧配置迁移

- 旧的全局 AI 开关迁移为 `ai_master_enabled`，保留其原值；缺少旧值时取 false。`ai_master_enabled = false` 时，L2 和 L3 均停用，但 L1 不受影响。
- 旧的 L2 `rank`/`reorder`/`SentenceScorer` 选项不再驱动候选排序。迁移后强制 `l2_reorder = false`，不删除原字段时也不得继续读取其产品语义。
- 新 `l2_enabled` 键缺失时安全默认 `false`；显式值 false 必须保持 false，不得被总开关或旧 continuation 值覆盖。任何旧授权状态不能迁移成 cloud 请求授权或 `l3_auto_consent`。
- 旧的 `continuation_enabled`（Swift 侧 `continuationEnabled`）若存在，只是**废弃迁移输入**：迁移时可以读取它以避免解码失败，但不得用它启用、恢复或暗示任何通道，也不得写入 `l2_enabled`、`l2_replacement_slots` 或任何其他现行开关。它不能恢复独立续写窗口、联想区、Space/Enter/Tab 联想上屏或普通候选身份；迁移后不得再持久化为可生效字段。
- 旧的 `l2_association_enabled` 若出现在旧 JSON 中，同样只作废弃字段解码：不映射到任何现行设置，不启用联想通道，保存时不再写回。迁移不得因为读到 `true` 就恢复联想 UI、联想发布或联想提交。
- 旧的 `l2ProviderMode.cloud`、`l2_provider = "cloud"` 或 `l3_provider = "cloud"` 都确定性迁移为 `provider = "cloud"`，保留 endpoint/model/key 以便设置页显示，但旧 scope/consent 不迁移；新的云端授权必须由用户重新明确授予，迁移 UI 必须显示“需要重新授权”，未重新授权前保持 L1/Local，不静默发送。
- 任何配置读取失败、provider 数值未知或 provider 无法判断时，安全默认是 `provider = "local"`；不得沿用旧设置的 fail-open 默认。`l2_replacement_slots` 缺失/非法仍取 2。
- 旧配置缺少 `l3_auto_sentence_correction` 时取 true，但没有 macOS probe/readback/宿主能力、统一 provider 或授权时只显示关闭原因或静默保持 L1，不产生请求；iOS 键盘扩展 v1 固定保持 L3 关闭。
- 迁移采用 save-before-publish。配置和授权保存成功后才递增 config/capability revision、取消旧请求并重建运行快照；保存失败保持旧运行快照和 L1。
- 迁移不得修改学习文件、改写词库、回填历史自产账本或把外部文本认作 Lingxi 自产文本。

## 16. 旧规范同步、覆盖和失效清单

本文件批准后，Task 0 已在下列历史文档中插入 2026-10-18 覆盖/失效声明；历史正文保留供审计，不得将未改写的旧段落当作当前行为契约：

| 旧文档 | 被本草案覆盖/废止的条款 | 继续有效的条款 |
|---|---|---|
| 根 `CLAUDE.md` 三层定义与 §6a AI 铁律 | L2“异步重排”改为“不重排、append-only 尾槽候选”；Continuation 产品语义（含独立续写窗口与联想区）整体废止；L3 从用户显式触发的已提交纠错改为句界后的自动纠正 | L1 永不依赖 AI、Track A、本地退化、Generation、唯一 Scheduler、Candidate/Continuation 身份隔离原则、Edit Transaction、Provider 抽象、隐私和 cloud 门禁；§5 需增加一个窄例外：在 `l3_auto_consent`、secure/sensitive-target gate 和 platform capability 通过时，可发送一个已证明由 Lingxi 产生的完整自产句原文，不能对该 span 脱敏后再要求 exact-text 回显 |
| `core/CLAUDE.md` Rust 边界与 AI 概览 | “L2 重排”“CorrectionCandidate/Continuation 的旧 UI 语义”按本文替换；`SentenceScorer` 不得再作为 L2 同步/异步重排入口 | Rust 不联网/不调用系统 API/不持密钥/不读时钟/不起线程，Swift Provider 和宿主 timer，L1 先显示，学习与安全边界 |
| `docs/superpowers/specs/2026-09-19-core-engine-design.md` | 任何把 L2 重排当作产品行为、或把 AI 结果当作普通 L1 排序的说明失效；L2 只能经当前 key proof 登记尾槽 | 拼音解析、词库、L1 候选、Engine Select/Commit、Learner、`SentenceScorer` 接缝的存在、Track A p99≤5ms、宿主注入时间和文件 I/O 边界 |
| `docs/superpowers/specs/2026-10-04-ai-design.md` | 键盘 L2 的独立 Continuation 窗口和 L3 必须显式触发的旧产品语义由本文覆盖；键盘 L2 新 schema 以本文为准 | Scheduler、Generation、request/session 联合校验、Provider、脱敏、Edit Transaction、自产生文本范围、语音会话及 Rust 不联网边界 |
| `docs/superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md` | 完整 rank/reorder 结果不再作为 L2 产品输出；旧“候选可高置信度抢首”失效；旧 Continuation 区（含联想区）废止，L2 结果只作为 append-only 只读补充槽位追加在完整 L1 之后；L2 候选改用本文补充槽位和可在词库中的词汇语义 | 当前 key 证据、本地读音核验、Engine 受控身份、正常选择/提交/学习、L1 首帧、过期零副作用、Cloud/Local 失败回 L1、脱敏和安全 gate |
| `docs/superpowers/specs/2026-10-17-cloud-provider-design.md` | rank 响应与 L2 重排字段按本文 L2 schema 失效；cloud 的 L2 候选用途改为尾槽；L3 自动化入口仍需另过本文 macOS probe/readback、自产句 gate；iOS v1 不启用 L3 | 统一 cloud Provider、config.json 明文 API key、第三方账户关联风险、精确 `fieldScope = "cloud-l2-v1:composition.keys,composition.candidates,context"`、save-before-publish、物理取消、最终 gate、密钥不进 Rust/FFI/日志/正文；L3 整句外发必须遵守新 root §5 窄例外和独立 scope |
| `docs/superpowers/specs/2026-10-15-cloud-l2-wire-contract.md` | `Order`/`Change`/`RankPreparedV2`/`DisplayOrder`/旧重排选择 wire 不再是 L2 产品契约；仅保留与版本编码兼容有关的历史资料，DTO 语义全部按本文替换 | 通用 wire 编码原则、版本化和 fail-closed 经验 |
| `docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md` | B 的 L1 重排、独立 Continuation、Space/数字/Enter/Tab 旧联想接受规则由本文覆盖；现行 Tab 只做候选高亮移动（`moveSelection`），没有联想接受分支 | Track B/C 的 generation、身份、失效、宿主事件和事务边界中与本文不冲突的部分 |
| `docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md` | 本文明确覆盖其“本地双通道重排 + 独立 Continuation + C 显式选区”产品行为；其 §13–§14 不再作为当前键盘行为依据 | Provider、Scheduler、Generation、隐私和平台边界中与本文一致的部分 |
| `docs/superpowers/specs/2026-10-06-ai-engine-integration-design.md` | 其旧的 AI Engine 接线、Continuation 或重排展示语义按本文 L1/L2/L3 统一替换；不得以旧接线作为新协议事实源 | 与本文不冲突的 Engine/FFI 分层、generation、错误传播和测试经验 |
| `docs/decisions/2026-10-15-track-b-cloud-l2.md` | “对 L1 完整候选重排”“独立 Continuation”整体由本文 L2 append-only 补充槽位覆盖；`Association` 只剩兼容解码，不再有产品行为 | 仅保留与 scheduler/generation/失败回退不冲突的历史背景 |
| `docs/decisions/2026-10-15-track-b-correction-candidate.md` | 原子更新候选顺序、高置信度候选进入第一位和旧纠错/重排调度由本文覆盖 | 仅保留与候选证明、失效和测试不冲突的事实 |
| `docs/decisions/2026-10-17-cloud-provider.md` | L2 异步重排与独立续写由本文覆盖；cloud L2/L3 scope 按本文重新核验 | 统一 cloud Provider和账户风险记录中不冲突部分 |
| `docs/superpowers/specs/2026-10-18-settings-ui-design.md` | 字段“保留”语义按本文 snake_case 配置映射、L2 槽位、废弃联想字段和 L3 consent 更新；`l2_association_enabled` 不再作为现行开关 | 已落地 settings UI 的 layout/保存设施继续复用 |
| `docs/superpowers/specs/2026-10-12-macos-cloud-ai-preview-prototype-design.md` | 原型预览不再定义当前 L2/L3 产品行为 | 仅保留可复用的 mock/diagnostic 设施 |
| `docs/superpowers/specs/2026-10-14-fm-continuation-diagnostics-design.md` | 独立续写诊断结果不再定义任何联想 UI 或 Tab 上屏行为；现行只有只读补充槽位与 Tab `moveSelection` | 仅保留 provider 可观测性和失败分类经验 |
| `docs/superpowers/specs/2026-10-14-fm-continuation-quality-design.md` | 独立 Continuation/续写质量路径不再作为候选区行为依据；其结果必须按本文 append-only 补充槽位、Tab `moveSelection` 和“旧 association 兼容解码但不发布”规则重审 | Provider 输出清洁、质量指标和失败回退经验中与本文一致的部分 |
| `docs/superpowers/specs/2026-09-23-direction-revision-design.md` | 其中与旧 AI 方向、重排、独立续写或手动 L3 触发有关的产品决策整体由本文覆盖 | 与本文不冲突的产品边界、隐私和输入法职责记录 |
| `docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md` | **整体标记为历史旧计划，不得执行**：其中的 rank/reorder、独立 Continuation 和旧纠错候选步骤由本文替换 | 仅保留任务拆解格式经验，不保留任何实现顺序或接口事实 |
| `docs/superpowers/specs/2026-10-17-rust-cloud-l2-design.md` | **整体标记失效，不得实施**：其中把网络、Provider、worker/thread、tokio/reqwest、缓存或 API key 放进 Rust 的架构违反根宪法和本文职责边界；其 L2 rank/continuation 类型也不再是本产品契约 | 仅可把其中与 Provider 输出有界性、错误分类或迁移风险相容的观察作为历史背景，不能作为架构依据 |
| `Lingxi_Architecture_Notes.md` | 三层/三轨中的 L2 重排、独立 Continuation、L3 仅显式触发语义由本文覆盖 | Rust/Swift 边界、隐私和输入法职责中不冲突的部分 |
| `docs/decisions/2026-10-12-macos-track-bc-design-approval.md` | 旧 Track B/C 批准中的本地重排、独立 Continuation、手动 Track C 行为由本文覆盖 | 历史批准记录及不冲突的权限、事务和 Scheduler 边界 |
| `docs/decisions/2026-10-14-track-b-integrity-hardening.md` | 旧候选排序和独立生成式续写语义由本文覆盖 | latest-wins、失败回退、资源上限和安全审计事实 |
| `docs/superpowers/plans/2026-10-04-ai-implementation.md` | 历史实现计划中的 Continuation、旧 rank/reorder 和旧 L3 手动步骤不得执行 | 仅保留历史任务组织和不冲突的 Rust/Scheduler 参考 |
| `docs/superpowers/plans/2026-10-06-ai-engine-integration.md` | 旧 AI 接线中的重排/Continuation 步骤不得执行 | 不冲突的 Engine/FFI 分层和测试经验 |
| `docs/superpowers/plans/2026-10-12-macos-cloud-ai-preview-prototype.md` | 原型中的旧预览/续写产品语义不得作为当前行为 | 可复用的 mock/诊断设施 |
| `docs/superpowers/plans/2026-10-12-macos-track-bc-ai.md` | 旧 Track B/C 重排、独立 Continuation 和手动 L3 步骤不得执行 | 不冲突的任务组织和边界记录 |
| `docs/superpowers/plans/2026-10-14-fm-continuation-diagnostics.md` | 旧独立 Continuation 诊断路径不得作为当前 UI 契约 | provider 可观测性和失败分类经验 |
| `docs/superpowers/plans/2026-10-14-fm-continuation-quality.md` | 旧独立 Continuation/重排步骤不得执行 | 输出清洁、质量指标和失败回退经验 |
| `docs/superpowers/plans/2026-10-17-cloud-provider.md` | 旧 L2 重排/续写步骤不得执行；cloud scope 按本文重新核验 | 不冲突的 旧凭据存储、fieldScope 和 save-before-publish 约束 |
| `docs/superpowers/plans/2026-09-23-core-phase-3-5.md` | 旧计划中与 AI 重排/候选补全相关的步骤不得作为当前行为依据 | 本地拼音可信度、词库、性能和测试原则中不冲突的部分 |
| `docs/decisions/2026-10-12-macos-track-bc-t4-scope-exception.md` | 旧 Track B/C 候选/Continuation 语义由本文覆盖 | 文件拆分、ABI 稳定性和测试范围裁决中不冲突的部分 |

同步时必须保留旧文档的历史身份和修订记录，不得把“标记失效”改写成旧文档从未存在。任何实施计划若与本文冲突，必须先修订并重新批准本文或明确的后续 spec。

上表只记录历史事实：这些旧文档确实曾经定义过“联想区 / 联想条 / 续写窗口 / Tab 上屏 / 首行末尾替换挤出”。保留这段历史说明不等于恢复该行为。现行契约只承认三条：(1) L2 结果以 **append-only supplement** 追加在完整 L1 之后，不替换、不挤出、不进入编号/命中/提交；(2) Tab 只做候选高亮移动（`moveSelection`），有 composition 且宿主把 Tab 绑定候选移动时逐个后移，否则交还应用；(3) 旧 `Association` 只保留**兼容解码且不发布**，解码后必须在发布前清空。

## 17. 验证清单和验收场景

### 17.1 L1/Track A

1. 输入任意合法 key 时，L1 Frame 在一个输入周期内发布；Provider 未启动、网络断开、macOS probe/readback capability 缺失、iOS L3 v1 关闭、AI 开关关闭时仍可选择、上屏和学习。
2. 记录至少 30 个独立满容量起点、3 轮测量的引擎端到端 p99；每轮必须不超过 5ms。L2/L3 线程、网络和 JSON 不能出现在同步调用栈。
3. 任意包含 `Select`、`Space`、`Enter`、`Backspace`、`Escape` 和重复事件的输入流不 panic、不重复提交、不使用过期候选。
4. L1 Frame 的发布和数字/Space/Enter/翻页路径不创建、不等待、不取消 Scheduler owner；L2 只能作为异步 overlay 追加，不能抢 L1 首位或阻塞 Track A。

### 17.2 L2 证据和展示

5. 对 `tishici`，若本地读音校验能证明“提示词”，它可以作为带星号 AI 标识的 L2 尾槽显示，即使“提示词”已在词库；对前文为“鸟儿”、当前 key 为 `feixiang` 的场景，至少验证“飞向”“飞翔”这类上下文准确候选；L1 顺序保持，L2 不抢首。
6. Provider 只产出带当前拼音证明的短词候选；`association_mode` 只影响旧 wire 编码，不触发联想生成、不发布联想。无上下文时不发送联想任务或上下文字段，响应中的 `associations` 在发布前清空。禁止解释、整句和自由续写。
7. `l2_replacement_slots = 1` 时最多显示一个尾槽；设为 2 时最多显示两个；短首页、重复文本、越界文本和空槽均按本文上限处理。
8. L2 结果到达前，数字、Space、鼠标、翻页和删除均按 L1 正常工作；结果到达后不改变既有 L1 stable id 和完整分页。
9. 新 key、删除、选择、上屏、reset、目标切换、config/privacy 变化后，旧 L2 结果零 UI/提交/学习副作用。

### 17.3 append-only 补充候选、Tab moveSelection 与旧联想兼容

10. 补充候选是 append-only：L2 结果只以 1–2 个只读槽位追加在完整 L1 之后；L1 的顺序、编号、stable id、分页和默认提交规则完全不变，任何 L1 候选都不被替换、删除、挤出或抢占首位，补充候选也不得升格为首行或普通候选。
11. 补充候选没有提交入口：没有数字序号、命中区、payload、选中态，Space、Enter、数字、点击、翻页和 Tab 都不提交补充候选。`promote`（把一条已校验补充候选提升为可提交的 `L2Candidate { token_id }`）是本契约要求、**当前实现尚未实现**；在 promote 落地并通过本节验收前，补充候选严格只读，不得出现任何提交或学习入口。
12. Tab 只做候选高亮移动：当前 composition 非空且宿主或设置把 Tab 绑定为候选移动（默认绑定）时，走既有 `moveSelection(delta: 1)` 逐个后移高亮，不选择、不提交、不上屏，也不因末尾存在补充槽位而改变步数或终点；否则一律交还应用，不得吞键。旧联想不接受任何按键：兼容解码得到的联想在发布前已被清空，因此不存在联想上屏、联想提交、联想进入上下文或自产账本的路径。

### 17.4 L3 自产账本和精确替换

13. Lingxi 上屏文本后按句号或回车，且 macOS 平台自动替换能力门（probe/readback/proof）、provider、独立 `l3_auto_consent`、cursor 和 document anchor 均有效时，L3 可以异步提交一次 `correction_kind = "typo_only"` 自动纠正；iOS 键盘扩展 v1 不提交 L3；原文先成功上屏。
14. L3 只能执行 1–2 个汉字对汉字的局部替换：每个 edit 恰好替换一个汉字，且不得改语法、风格、标点、空白、词序、句界或增删内容；必须满足 `apply(edits, expected_text) == replacement_text` 且 edits 之外的 Unicode scalar 完全不变；任何无法通过该确定性限制的结果都不能写回。
15. 其他输入法、粘贴、系统听写、外部编辑和跨宿主文本没有自产证明时，即使模型返回“纠正结果”也不能写回。
16. 结果 correction generation、session、activation、cursor、document anchor、UTF-8 digest 或 UTF-16 range 任一不符时，文档字节完全不变，且不产生部分替换。
17. UTF-16 range 不切 surrogate，UTF-8 range 不切多字节 code point；replacement 包含非法 Unicode、控制字符或越界范围时整条拒绝。
18. L3 替换成功后，不会再次触发自身自动纠正循环；撤销只作用于对应自产事务，不能覆盖事务之后的新输入。
19. 缺失或重复消费 `AtomicCommitReceipt`、`AtomicReplaceReceipt`、`mark_replaced` 回执或 `confirm_commit` 必须 fail-closed；重复 confirm 不产生第二次上屏、学习、账本记录或纠错触发。

### 17.5 隐私、配置和 Provider

20. 密码框、安全输入和隐私门收紧时，不产生云请求；在途请求物理取消，迟到结果零副作用，L1 仍可用。
21. cloud 请求中不存在 API Key、stable id、generation、session、用户身份主键或全文；Key 只在 Swift 旧凭据存储/Authorization header 生命周期内可见。
22. UI 显示 cloud 的实际 origin、精确 fieldScope、用途和第三方账户关联风险；保存 endpoint/model/key 不自动授权、不自动发请求。
23. cloud 缺少短 token或服务端不落日志证据时保持关闭；cloud 的第三方策略不能替代cloud 证据，也不能反过来放宽 cloud 的专属 consent。
24. 配置部分保存失败时保持 gate 关闭和 L1，不显示“已启用”；旧授权不会被静默迁移成 cloud 授权。
25. `ai_master_enabled = false` 时，L2 和 L3 均不发送、不接受异步结果，但 L1 仍然立即显示、可选择、可上屏和可学习；重新开启总开关不会恢复已经过期的结果。

### 17.6 测试层次

| 层次 | 必测内容 | 通过标准 |
|---|---|---|
| 纯函数/类型 | key normalization、reading proof、Unicode 边界、长度/字符集、去重、分页映射 | 非法输入均拒绝；合法输入不改变 L1 顺序 |
| 状态转移 | L1/L2/L3 状态表、Timer、取消、重复回调、隐私收紧、config 变化 | 每个转移的下一状态、generation、effects 与 UI 快照可断言 |
| Engine 集成 | supplement 只读展示、promote 后的 `L2Candidate { token_id }` 提交、Learner、旧 Association 兼容拒绝 | 补充候选没有提交入口；`promote` 是契约要求、目前尚未实现，落地后 L2 学习正确音节；旧联想不进入提交/学习/账本；过期 token 不提交 |
| Scheduler 集成 | 宿主 now_ms、WakeAt、debounce、deadline、stale result | 不读时钟、不起线程；过期结果零副作用 |
| 宿主/FFI | UTF-16/UTF-8 映射、macOS probe/readback 能力、iOS L3 v1 disabled、cursor/document anchor、原子替换 | 任何验证失败文档不变；跨宿主 proof 不可用 |
| Provider/隐私 | cloud/cloud 分支、origin、fieldScope、旧凭据存储、脱敏和取消 | 密钥不进 Rust/FFI/日志/正文；安全态无网络发送 |
| 属性测试 | 随机按键、删除、导航、provider 乱序、generation 和权限切换 | 不 panic、无重复提交、无 stale 副作用、账本有界 |
| UI/E2E | L1 首帧、append-only 补充槽位、分页、Tab `moveSelection`、无联想区、句界自动纠正 | 按本文 17.1–17.5 的场景逐项通过 |

## 18. 实施顺序

1. 本文已批准；先同步旧文档中的覆盖/继承和失效标记，再进入实现。
2. 冻结 Rust 纯类型和状态转移：`L2RequestStamp`、`ParseProof`、L2/L3 result schema、Candidate identity、Generation 和 ledger proof；`AssociationIdentity` 及其 wire 只作为兼容解码，不进入发布快照、Tab 判定或提交路径。
3. 在不改变 Track A 的前提下实现 L2 补充候选验证、append-only 展示和分页快照；先使用离线 Mock Provider。
4. 实现 Tab `moveSelection` 路由，完成与普通候选分页的宿主契约。旧联想区和联想上屏不得实现；兼容解码得到的联想在发布前清空。
5. promote 是契约要求、**当前尚未实现**：`L2Candidate { token_id }` 的 FFI/宿主提交与学习路径必须作为独立的后续步骤落地，并按 §17.2/§17.3 验收后才能宣称 L2 提交可用。
6. 实现宿主自产账本、macOS probe/readback capability gate、iOS L3 v1 disabled gate、UTF-16/UTF-8 映射和原子 L3 transaction，再接本地 Provider。
7. 最后接cloud/cloud adapter 和授权 UI；真实网络/模型测量必须经过独立隐私与发布门禁。
8. 按第 17 节验证，未通过任何一项时保持 L1 可用并停止扩展范围。

本文已批准。不得按“旧 L2 重排”继续扩展实现，也不得把 `2026-10-17-rust-cloud-l2-design.md` 的 Rust 网络架构作为捷径。

### 18.1 2026-10-19 修订：合作宿主能力边界

公开 macOS `IMKTextInput` 没有目标应用文档 revision、atomic success/failure 或目标应用 `NSUndoManager` 的公开契约。输入法不得用 client token 哈希、本地序号或输入法自有 UndoManager 填充 `document identity`、`revision`、成功回执或 native undo 事实；不得把 `insertText(replacementRange:)` 后回读称为 atomic replacement。

因此 L3 只在目标应用显式提供并通过验证的 `Cooperating Host Capability` 上启用。合作宿主必须提供可信 document identity/revision 与 cursor/document anchors、UTF-16 精确回读、expected text/digest/anchors 匹配时的一次整句替换、失败零 mutation 结果，以及原生 undo group 和 undo callback。Swift/provider 只能传递这些宿主事实；Rust `ProducedSpanLedger`、`ProducedSpanProof`、`validate_l3_result` 和 `mark_replaced` 仍是唯一 proof authority。

普通 IMK 客户端继续提供 L1 与已授权 cloud L2；能力 probe、回读、替换确认或 undo callback 任一缺失时，L3 admission 关闭且原文保持不变。iOS 键盘扩展 v1 不创建 L3 request。机构自有应用可实现 Host Capability SDK/协议，由宿主适配器把真实事实传入；该协议不引入 AX、不引入第二 scheduler/provider/ledger。验收必须包含至少一个真实 AppKit text system adapter 集成测试，以及无能力普通 IMK 的 fail-closed 测试。

### 18.2 2026-11-17 修订：Core 公共 L2 输入身份边界

本次修订只定义 Windows 等宿主在成功复制实际 L1 frame 后进入 Core 的窄公共入口，不改变 Track A 的同步路径、既有 `LxAiIdentity`/`LxAiEvent` 布局、schema4 请求/结果 codec 或旧 `lx_host_ai_process` 调用者。Core 暂定公开 `LxAiInput` 与 `lx_host_ai_process_input`；版本 1 只接受 `KeyInput` 和 `Delete`，字段为固定 `size/version/kind/arg0/session_id/client_token/activation_token/input_epoch/observed_frame_generation/now_ms`，没有额外 reserved 或 candidate_revision 字段。宿主提供当前 scope、单调时间和已成功复制的 L1 frame generation；Core 不读时钟、不从 host frame 猜测 `generation + 1`，也不把 host generation 或 Engine revision 直接当作 AI generation。

Core 在同一串行 handle 内校验 scope 与 observed frame。输入 generation 只由 TrackBC 已接收的 current state checked 推进，不读取 `AiHostState::last_identity`；后者继续仅为旧 process/deliver 的回显。Core 内部 `prepare_track_bc_input` 复用领域 schema 与 admission guard，先校验 kind/count、当前 active scope/input epoch 与单调时间，再生成下一 TrackBC idle input。L1 frame generation、Engine registration revision、TrackBC generation 与 scheduler generation 是独立计数，不能假定数值相等。request 构造时仍由现有 Engine registration stamp 提供其自己的 revisions。`request_id/cohort_id/composition_revision/context_revision/publication_revision/anchor_revision/frame_generation/transaction_id/apply_nonce` 在 idle input 中可以为零；`candidate_revision` 由现有 `AiHostState::stamp_ingest` 注入当前值。Core 随后复用既有 `run_event`、batch borrow、wake/request/publication、stale delivery、learning 和 one-commit guards。

新入口只有实际接收且完整 batch 发布成功后才记录 L1 replay frame 和更新回显。Delete count 0 或大于 4096 为 `InvalidArgument`；倒退时间、inactive/wrong scope、过期/重复 frame 为 `StaleResult`；generation 耗尽为 `Internal`。拒绝不消费 replay frame，修正后允许同 frame 重试。成功输入即使 AI disabled 或 secure 导致空 effects 也消费该 frame，且重复提交拒绝。batch header 为本次新 RankWake 的 identity，若没有新 wake 则为已接收 idle input 的 identity；旧 cancellation effects 保持各自 retained identity。publish 失败不更新新 replay/echo bookkeeping，但不回滚既有 runtime 转移。下一次同 handle 调用使上一 borrowed batch 失效。

Windows 普通按键/导航只清理 adapter 的 copied wake/request/overlay，不推进 scope epoch、不逐键 Activate。FocusLost 更新 epoch 并立即用既有 Deactivate 关闭旧 scope；下一次输入只在真实 scope 变化时 Activate 一次，activation generation 为 1 而非 L1 frame generation。后续 input generation 均由 Core 内部 accepted-state helper 派生。Windows 不导入 Core-private 类型。

此入口不替 legacy-v1 配置合成完整 request stamp；idle input 中允许为零的 request-only revisions 不得凭空填充。因此 legacy-v1 配置下得到 wake 不等于可派发 `RankRequest`。Windows 正式派发使用既有配置事件 21 与 versioned Engine registration 路径。旧 `lx_host_ai_process` 的 identity、payload 和回显语义保持不变。

该入口的身份是 L1-to-AI admission identity，而不是完整当前身份 getter：request/publication-only revisions 只有在对应事件产生时才有效。scope 不匹配、时间倒退、frame 过期/重复或非法 kind/arg 均 fail closed；`InvalidArgument` 与 `StaleResult` 按现有 FFI 语义返回。生命周期、配置、导航、timer、delivery 仍使用既有入口，焦点/源/目录/handle 失效继续通过既有 invalidation 机制。新增 C 声明必须由现有 cbindgen 配置生成。
