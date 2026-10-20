# Cloud L2 与键入纠错候选设计

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：完整的 `rank`/`reorder` 结果不再作为 L2 产品输出（§1 「异步 AI 重排」失效）；「旧候选可高置信度抢首」失效；「旧 Continuation 区」改为 1018 spec §6.4 的独立联想区（仅 Tab 接受，最多 3 条）；旧 `CorrectionCandidate` 身份/整屏重排语义失效，L2 候选改用 1018 spec §6.3 的**首行末尾 1–2 个替换槽位** + §7 的 key proof + 可在词库中的词汇语义。配套实施计划 `docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md` **整体失效、不得执行**。
> - **继续有效**：当前 key 证据不可伪造、本地拼音/读音核验、Engine 受控身份与正常选择/提交/学习、L1 首帧不被阻塞、过期结果零副作用、Cloud/Local 失败只回 L1（不自动回退、不重试）、脱敏与安全 gate、星光标识。
> - 本文历史身份与修订记录保留；下文 §1–§4 中的 rank/reorder 目标描述仅作历史背景阅读，不得作为实现依据。

- 日期：2026-10-15。
- 状态：用户已确认完整设计；实施计划已编写，待审阅。工程参数与接口见 `docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md`。设计确认不代表已接通云端或通过质量、延迟、隐私验收。
- 依据：`docs/decisions/2026-10-15-track-b-cloud-l2.md`、`docs/decisions/2026-10-15-track-b-correction-candidate.md`。
- 本文定向修订 `2026-10-13-macos-track-bc-ai-design.md` §1、§3–§7、§10–§13 与 `2026-10-12-macos-track-bc-contract-design.md` §1–§6、§11、§14 中的 Provider 选择、仅排列限制和候选/学习接入。未涉及的生命周期、平台写入、隐私、Track C、ABI 校验和性能门禁沿用。

## 1. 目标与已确认行为

让用户每次键入都立即得到 L1 候选，并在输入间隔内尽可能完成异步 AI 重排和键入纠错。AI 失败时，用户仍可正常选择、上屏和学习。

已确认：

- L2 暂以 `Cloud` 为默认 Provider；用户在设置中选择 `Local` / `Cloud`。Cloud 失败只退回 L1，不自动切换 Local。
- L1 先显示；候选框绝不等待 AI。输入间隔为 AI 提供更新机会，不承诺每次都能赶在下一次键入前完成。
- 首词无前文时不调上下文 AI；从第二个词开始才允许上下文纠错/重排。
- AI 可以重排 L1；新增候选只能纠正当前键入错误，不能凭上下文自由联想或扩写。
- 通过校验的高置信度纠错可居首；其余可展示纠错占用户设置的末尾 1 或 2 槽。
- AI 纠错候选使用已确认的单色星光图形标识；Continuation 仍独立展示。
- 用户选择纠错候选视作正常上屏，由 Engine/Learner 记录纠错后的词与相应上下文。

## 2. 即时首帧与异步更新

```mermaid
sequenceDiagram
    participant U as 用户
    participant L as L1 引擎与宿主
    participant S as Rust Scheduler
    participant P as Swift Provider
    U->>L: 键入
    L->>U: 立即显示 L1 候选，允许选择
    L->>S: 输入版本与失效元数据
    Note over S: 防抖到期后才构造有界快照
    S->>P: 已授权的异步请求
    P-->>S: 完整结果
    alt 仍是当前输入且未主动导航
        S->>L: 验证后原子更新候选快照
        L->>U: 显示新顺序与星光纠错项
    else 已继续键入、选择、上屏或失效
        S->>S: 丢弃旧结果
    end
```

Track A 的同步按键路径只返回 L1，并做既定 O(1) AI 元数据失效与 wake 安排；不复制、哈希或遍历完整 AI 候选表，不启动模型，不等待网络。候选窗也不得等待 debounce timer 或 Provider availability。完整快照构造和退休 AI 容器的批量释放安排在既有非按键 wake/maintenance，继续受预算约束。

L1 首帧先发布，AI 请求仅在此后经唯一 Scheduler 派发。新键入、删除、组成变化、导航、上屏、目标或配置变化都会使相关旧请求失效；取消传输是资源回收措施，正确性仍靠 deliver 校验。迟到结果不能使旧 L1 帧复活、重复写 `Frame.commit`，也不能触发自动重试或复活旧任务。

AI 未到达时，数字、Space、鼠标和正常导航照常工作。AI 更新只有在 `selection_origin` 仍为自动、目标与版本全部有效时才可改变首选；用户主动导航后保留所选身份，本组成内不重新自动重排。导航后如按既有策略允许新的锚点续写，它必须是新请求，不能复用旧结果。

原子切换覆盖候选文本、稳定身份、编号、显示顺序、点击区域、布局版本和选择映射。准备期间继续使用上一完整快照；发布失败保留上一合法快照。新组成一律先显示新的 L1，不能沿用旧组成的 AI 排序或纠错项。

## 3. 上下文资格与模式设置

工程建议：用已验证的 Lingxi 自产前文段，或当前组成内已选定的 committed 前缀，作为“已有前词”的可证明依据；目标应用中由其他输入法/历史会话产生的既有文本不自动取得资格，不主动采集它们。首词的未确认拼音切分本身不产生上下文资格。可用前文为空时不派发本设计的 B 请求，包括 ranking、correction 与依赖该前文的 Continuation。沿用既有 ContextBuffer 的硬边界、目标与生命周期清除规则；换目标、重激活、secure 或上下文清空后重新判定，不把标点前后残留文本自行拼回，不读取全文来凑足“第二词”。这项保守的首版判定已随完整设计确认，不声称等于自然语言分词计数。

设置包含 Provider 模式与低置信度纠错槽数（1 / 2）。具体默认槽数、配置键、UI 控件和持久化 schema 由实施计划冻结；默认槽数建议为 1。已有 AI 开关继续允许禁用 L2，模式设置不取代总开关，Continuation 的独立开关继续有效。切换模式不能重新启用用户已关闭的能力；旧 `local_enabled` 等字段的语义与持久化迁移须明确，不能要求先启用本地模型才能使用 Cloud。迁移时缺少模式字段可取 Cloud 默认，但缺少 Cloud 上传授权始终只运行 L1，不能把历史本地 AI 同意迁成上云同意。

Swift 持久化设置，通过 `ConfigChanged` 将模式和槽数送入 Rust Scheduler，推进 config revision / generation，撤销旧请求、prepared publication、纠错项和 Continuation。新 L1 无须等待配置写盘。持久化失败不得让 UI 宣称已成功保存；恢复和错误提示沿宿主设置机制处理。

Cloud 为产品默认路由，不等于默认取得上传授权。工程建议：首次启用 Cloud B 时明确显示目的 origin、会发送的脱敏拼音/候选/有界上下文及用途，由用户主动同意后持久化授权范围与策略版本；拒绝或撤回即只用 L1。授权不是每键弹窗，也不能复用 Track C 的单次发送许可。改变 origin、扩大字段范围或失去授权时撤销在途请求并重新取得同意。缺少授权、Keychain 凭据、端点许可或隐私条件时不发请求，L1 完整可用；只有用户选择 Local 才改用本地 Provider。本地不可用同样退回 L1，不自动上云。

不可用状态的首版工程建议：设置页显示 `Cloud` 当前模式、未授权/缺凭据/端点或隐私门未通过的具体原因及相应配置入口，不能伪装成已启用。普通候选窗继续显示 L1，不加逐键弹窗或阻塞引导；后台单次失败只更新非敏感状态，用户主动配置失败则在设置页反馈。

## 4. 三种输出与确定性边界

| 对象 | 来源与验证 | 选择和学习 |
|---|---|---|
| L1 Candidate | Engine 生成；ranking 结果仍须为完整原集合的排列 | 保留 Engine 原身份、跨度和学习归属 |
| CorrectionCandidate | 绑定当前键入的结构化纠错提案，经 Rust 确定性校验后才能成为候选 | Engine 登记并按普通选择提交；只学习实际接受的纠正文本与正确读音 |
| Continuation | 绑定有效全跨度锚点的独立续写 | 独立区域与显式接受；不占候选槽，Space/数字永不接受，suffix 不进 Learner |

`CorrectionCandidate` 是设计中的新语义，不代表现有 `validate_reorder` 或 Engine `Select` 已经支持新增文本。不能用虚假 L1 index、改写某个 L1 文本或把 Continuation 塞进候选来模拟。

### 4.1 请求与证据

Scheduler 本地 registry 绑定 request_id、provider/config revision、session/activation/handle、generation、composition revision、完整 L1 candidate revision/digest、context revision 和输入法 schema。键入证据还包括原始按键范围及其单位、当前剩余组成、原始音节解释和已有选定前缀。精确 wire 类型、offset 单位和容量在计划中统一冻结，禁止跨 byte/字符/音节坐标强转。

Provider 仅返回有界纠错提案：候选文本、纠正后的音节/读音、原始输入范围、有限编辑操作、建议置信度。Provider 回显的 generation、原文或 context 不能覆盖 registry 真值；本地校验只以冻结请求为准。不把本地生命周期 token、整份历史或用户身份发送到网络。

### 4.2 不能只凭模型声称“这是纠错”

Rust 校验必须独立完成：

1. 请求仍存活，身份、时限、组成、上下文、模式及隐私状态匹配；结构、UTF-8 和所有字段容量合法。
2. 编辑确实作用于冻结的当前未提交键入范围，至少有一个可验证编辑；不能改已上屏文本、重写已选前缀或越过范围。
3. 重放受支持的有限编辑后得到所声明的纠正键串；经当前拼音/双拼 schema 解析后与纠正音节一致。
4. 纠正音节与输出文字的读音关系能由本地词典/读音证据核验；不能只验证拼音合法却放行任意文本。没有本地核验能力的读音或生词先拒绝，不能让模型自证。
5. 纠错操作、编辑数/比例及输出跨度在实施前冻结的界限内。错键、漏键、近邻键和音节边界修正是候选范围；双拼须按实际 schema 核验，未支持的类型拒绝。

这些校验证明“候选来自受限键入变换”，不能证明“用户一定打错了”或语义一定正确；后者依靠离线质量门槛和用户选择。上下文合理但没有键入编辑证据的自由联想、同音表达润色或新增意图，均不作为本设计的纠错候选。

纠正文本可不在静态词库中，但仍必须满足独立读音核验与 Engine 候选/学习容量限制；缺少该能力时降级为不显示此提案。新增核验能力的规模与首版支持矩阵在计划冻结，不假定现有引擎已经具备。

## 5. 重排、置信度与展示

rank 子结果与 correction 子结果分别校验：合法的 L1 完整排列可独立采用；无纠错证据只丢弃纠错提案，不误伤合法排序。非法结构或共同身份失效则拒绝整个响应。任何结果都不能删改 L1 候选文本、跨度或学习身份。

基础集合身份与展示版本必须分开：request 绑定原 L1 revision/digest，纠错插入只推进本地 display/publication revision，不冒充新的键入、不修改 L1 digest，也不让当前合法结果因自己的安装而 stale。Engine 的临时纠错登记不写词库、不触发学习；真实键入或 L1 集合变化则使两类身份失效，重新回到新的 L1 首帧。

高置信度不是直接信任模型给出的数值。工程建议：本地证据门先通过，再以许可干净的原创/合成离线固定件标定高置信度策略；禁止复制 GPL 参考项目代码、词条或测试数据。冻结之前禁用纠错抢首位，只可展示通过最低门槛的末尾纠错项。最低展示门槛以下全部丢弃。计划必须冻结分数含义、阈值、支持的纠错类型、样本与验收指标，不能用一个未经标定的 `0.9` 宣称高置信度。普通 mock 只验证门槛分支，不证明模型准确率。

展示规则：

- 高置信度分支可把纠错候选放第一位；其余 L1 按本次已接受的完整 rank 顺序顺延，无 rank 时按 L1 原序。
- 低置信度分支只使用候选首页末尾的 1 或 2 个可见槽，不在每页重复插入；被挤出的 L1 项在后续完整顺序中保留。槽指当前布局候选项，不是数字编号行，也不另加一行。页容量或返回数量不足时只用实际可用槽，不造空位；具体布局算法在计划冻结。
- 工程建议：新增纠错项总数最多等于配置槽数；只有最优的一项可晋升首位，其余仍使用末尾可用槽，总候选数有独立上限。排序、去重与数量上限由 Rust 统一处理，不能 Swift 临时截取后假装完整集合。
- 若纠错文本、跨度与学习身份已经匹配某个 L1 项，优先复用它的真实 ID；不同跨度/身份不可仅凭同文本合并。匹配来源与星光 provenance 在本地保留，不制造重复上屏身份。

星光使用已确认 mockup 的单色强调色矢量图形，放在候选文字左侧，不占编号、不增行高、不缩小选择区域；图形不是依赖字体覆盖的普通 `✦` 文本字符。提供无障碍说明“AI 纠错候选”，并保留正常候选读法与序号。选中态颜色需保证对比度。星光表示受控键入纠错，不将普通重排项或 Continuation 错标为纠错。

## 6. 统一选择、提交与学习

现有 L1 选择为 stable ID → base index → Engine Select。新增纠错项需要明确的候选注册/解析边界：由 Rust 组合层将已经验证的纠错对象交给 Engine 登记为当前组成的可选身份，UI 只携带这个身份，随后进入同一选择、commit、Learner 管线。具体类型/API 和静态 ABI 是否可复用由实施计划核对后冻结；这是必要扩展，不能声称既有数组索引选择已支持。

Engine 必须在登记前重新检查组成绑定、剩余跨度、文本与读音，不信任 Swift 或模型输入；完整编辑/读音核验在非按键准备阶段完成，普通选择只消费当前可信身份，不能将 AI 验证搬进同步按键路径。首版工程建议只接受覆盖当前剩余组成的完整纠错，不扩展部分纠错选择与任意已提交文本替换。消费的是原始剩余键入范围，学习的是纠正后的规范音节，两者长度可能不同，禁止混用跨度坐标。已选定前缀保留，最终 commit = 实际 Engine 前缀 + 被接受的纠正文本；不能用 Provider 拼接结果代替 Engine 实际输出。

2026-10-15 修订（实施身份补充）：可信 prepared 还绑定签发的 Engine 实例，不能只比较可能在不同实例相同的 revision、方案、词典 epoch 与键串。Engine 用私有 `Arc<()>` 标记实例，prepare 克隆、install 以 `Arc::ptr_eq` 做常量时间核对；不在安装/选择阶段重新运行读音 DP。私有 `CorrectionToken(u64)` 的数值由进程内 checked 原子计数器分配，跨 Engine 不重复；耗尽后停止新增纠错，L1 仍可用。只提供 `id(self) -> u64` 读取，不提供公开数值构造器；FFI 将数值映射回本地保存的真实 token。代价是每实例一个小分配和安装阶段的原子发号，不增加按键核验工作。

当前 `core/crates/engine/src/commit.rs::candidate_segments` 会将没有对应句子记录的 owned 文本退为 Raw，`core/crates/learning/src/tables/mod.rs::learn_segment` 会跳过 Raw。实施必须补受控纠错段的可信来源、规范音节与分词记录，命中已有词时复用真实词身份；不能伪造 `User(word_id)` 或把纠正文本一律塞进 Raw 后宣称已学习。容量耗尽时沿既有正常选择策略处理上屏与学习降级，不重选、不重复 commit；学习失败不得伪报成功。

用户选择后只 commit 一次，并按正常学习策略记录：

- 纠正后的实际词/文本、核验后的正确音节及真实本地学习身份；
- 实际 commit 后更新的本地上下文与已有有界前文关系；
- 学习开关、安全输入、容量、逻辑 tick 与落盘纪律继续有效。

原始错键不能成为该词的标准读音键，不能因 AI 输出把错误拼音写进个人词典。若未来要学习错键映射，须单独设计，不在本次隐式加入。AI 不直接产生 `LearnerEvent`，未选择、取消、过期、仅显示或被拒绝的结果不学习；不保存原始回复、prompt 或额外云端诊断文本。

Continuation 仍沿既有 full-span anchor、expected_commit 与 nonce 校验。工程建议首版仅以真实 L1 身份作续写锚点；纠错候选成为首选时撤销旧 Continuation，不为新增纠错项假造 L1 base index。纠错候选可用作续写锚点的扩展留待独立冻结，不能显示绑定旧首选的 suffix。

## 7. Provider、隐私与失败

Rust 仍单线程、不读时钟、不联网、不持凭据；唯一 Scheduler 决定 debounce、取消、优先级、路由与上下文策略。Swift 执行模型、Keychain、URLSession 和宿主 timer，不加第二套 Scheduler。沿用 B debounce 初值 100ms，新的总 deadline、payload 和总 owned 预算由计划预冻结。

Cloud adapter 可扩展 rank 请求以返回结构化纠错提案，Continuation 仍为独立 operation/结果；Provider capability 必须显式声明支持项。Local adapter 只运行其已支持的能力，不支持纠错不代表自动改走 Cloud。

Swift 出设备前执行安全输入、当前目标/activation/generation/config、授权、脱敏、凭据和 endpoint 最终闸门；实际发送与最终 gate 无可插入异步窗口。仅发送脱敏后的有界必要文本，ephemeral URLSession、无 cookie/cache、拒绝 redirect；不得记录文本、凭据或用户身份。Rust 的隐私策略与 Swift 最终闸门都不可省略。

脱敏若破坏了键入与上下文的可验证绑定，则跳过该次请求；不为获得更好候选绕过脱敏。安全输入即使被异步开启，也必须取消在途任务、撤销待发布内容，迟到结果不得渲染或学习。

短期 session token 与服务端推理日志/数据释放证据仍是未完成项，也是正式 Cloud L2 的交付阻断门。缺少证据时允许设计、离线 mock 与受门控的 adapter 实施，但禁止真实 Cloud L2 请求、默认激活云端传输或作为已可用 Cloud L2 功能发布；不能用用户知情、cloud 配好或客户端测试通过豁免。真实模型测量的单独授权也不能代替该隐私门。现有 cloud/Track C 传输可以提供 adapter 设计参考，不能当作 Cloud L2 正式隐私验收通过。Cloud 所有失败只保持/恢复当前 L1；不自动重试、不自动切 Local、不发起 Track C。

## 8. 五个实施模块与依赖

| 模块 | 交付边界 | 主要依赖与验证 |
|---|---|---|
| 1. Cloud L2 Provider | Swift rank/correction、独立 Continuation、typed bounded 解析、能力声明 | 先冻结 Rust 候选证据/Engine 注册/FFI 契约；mock transport |
| 2. 设置 UI 与持久化 | Local/Cloud、末尾 1/2 槽、已有禁用状态、错误反馈 | 共享配置契约；重启恢复与写盘失败 |
| 3. ConfigChanged 贯通 | Swift → FFI → Rust Scheduler，取消和 revision 失效 | 旧结果、旧模式 capability、prepared publication 均失效 |
| 4. 隐私与异步失效验证 | 脱敏、Keychain 边界、endpoint、generation、cancel/stale | mock/no-network；安全输入发生在发送前/发送中/发布前 |
| 5. 候选端到端接线 | L1 首帧、统一排序/纠错快照、星光、Engine Select/Learner | 前四项及 Engine 候选身份扩展；UI 与选择映射一致 |

模块 1 的前置契约包含必要的 Rust/FFI/Engine 扩展，不能把它隐藏为只有网络 adapter 的工作。设置与 Provider 可在契约稳定后并行；模块 5 在集成后验收。实施计划采用 writing-plans 格式，代码在独立 worktree 依任务实施；本阶段不写产品代码、不安装、不调用真实模型。

## 9. 验收与交付状态

确定性 mock 验收必须能够暂停 Provider 返回，在同一测试中证明：

1. Provider 尚未完成时，L1 候选已显示、数字/Space/鼠标可选择，且只提交一次。
2. 同一输入的合法结果在下一键之前到达时，快照原子更新，首选/编号/点击选择一致。
3. 下一键、删除、导航、上屏、deactivate、secure 或模式切换后，旧结果零显示、提交、学习和自动新请求副作用。
4. 首词无前文不派发，已有前文后才派发；上下文清空后重新禁用。
5. 合法重排与纠错分支独立；纠错没有编辑、越界、错 schema、伪读音、生词无法核验、自由联想、超限时均拒绝；L1 完整保留。
6. 高置信度首位、最低门槛、末尾 1/2 槽、短列表、重排后插入、去重与翻页均可复现；尚无质量证据时不得激活抢首位。
7. 星光布局/无障碍成立；选择纠错后实际 commit、正确音节与本地上下文仅学习一次，原始错键不污染词典。
8. Cloud/Local 失败退 L1，切换只由设置触发；Cloud 不可用时不自动请求本地，Local 不可用时不自动联网。
9. Continuation 独立，旧锚点立即撤销；Space 不接受 suffix；正常 L1 续写回归保持。

以上测试证明控制流和边界，不证明真实模型准确率或“多数输入间隔内完成”。真实质量、网络完成率/延迟与 Track A engine p99≤5ms、FFI/布局附加耗时分开测量；AI 路由变化不得扩大既有预算。真实云端或本地模型测量仍须用户单独授权，当前不执行。

工程参数已在 `docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md` 冻结：支持的键入错误矩阵、独立读音核验来源、编辑界限、置信度标定与质量指标、完整 payload/内存/时限、候选注册及 ABI、设置键与存储、末尾槽布局、学习容量失败策略。逐字段 wire 工程补充合同作为计划 Task 3 的交付，必须在编码与跨语言实现前完成；现有 schema=1 不因此增加纠错能力。工程细节不得扩大本文产品范围；若需改变已确认行为，先回到设计修订。

本文提交状态以 Git 实际状态为准；写入设计并不表示实现、真实模型测试、安装、合入 main 或远端发布已完成。

## 10. qingjian 参考与审查结论

参考用户指定的 `/Volumes/TBU4/Github/qingjian` 本地检出，记录其 HEAD 为 `4a3e963dfe299126574bfe3c370ff70a3f85ee77`。以下为定向设计核对，不是完整代码审计，也未运行该项目；只学习机制，不复制 GPL 源码、词条或测试数据。

| 已核对位置 | 观察到的机制与本设计落点 |
|---|---|
| `/Volumes/TBU4/Github/qingjian/apps/windows/server/src/dispatch/composed/mod.rs:13`、`/Volumes/TBU4/Github/qingjian/apps/windows/server/src/dispatch/composed/mod.rs:66` | 先建立本地候选布局，再派发预测；后续轮询时合入结果。借鉴本地候选可先用、异步补充的时序 |
| `/Volumes/TBU4/Github/qingjian/crates/qingjian-core/src/candidate/layout/candidate_layout.rs:42` | 云端项有首页容量，去掉已有同文项后占末尾槽。借鉴有界末尾槽；Lingxi 的去重还须保留跨度与学习身份，不能照搬按文本去重 |
| `/Volumes/TBU4/Github/qingjian/crates/qingjian-predict/src/worker.rs:93` | 防抖窗口只保留最新请求。Lingxi 由 Rust Scheduler 接收宿主时间推进，线程、运行时和网络执行不迁入 Rust |
| `/Volumes/TBU4/Github/qingjian/crates/qingjian-core/src/engine/prediction/mod.rs:180` | 请求序号变化使旧结果失效；Lingxi 继续核对完整 registry、generation、组成、模式、上下文与候选身份。此次未核实参考项目可物理中止已发网络请求，不能把序号失效宣称为传输取消 |
| `/Volumes/TBU4/Github/qingjian/crates/qingjian-core/src/engine/commit/mod.rs:134` | 云端词选中时取得学习音节并进入选择记录。Lingxi 需要显式补 Engine 纠错身份/可信学习段，只记正确规范音节；不将原错键自动记为词的标准读音 |

未从上述异步传输机制推导参考项目已经实现 Lingxi 的 Continuation 对象/Space 隔离、隐私或学习保证。参考项目的自由生成、日志/缓存和网络执行策略不作为本项目授权。

独立只读复核提出的主要缺口已在本设计定位：证据不能由模型自证（§4）；Engine 下标选择与 Raw 不学习需扩展（§6）；前文资格、模式不可用反馈和授权（§3）；基础/展示版本、置信度标定与槽位（§5）；隐私证据缺失时仅离线实施、不能正式启用（§7）。已确认设计中的工程边界由实施计划具体冻结，API/wire/容量等不留给实现者自行猜测。
