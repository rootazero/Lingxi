# macOS Track A 宿主收口与原生简体拼音对齐设计

- 日期：2026-10-07
- 状态：书面设计待用户审阅。五节会话设计已确认，不等于本文已获书面批准；基线、数据及新增 ABI 的冻结关卡仍未完成，不具备产品实施条件。
- 基于：`77d7886eb0ccc57e945a7f9fa08fa3b17439645e`。
- 文档分支：`docs/macos-native-ui-design`。
- 范围：现有 macOS Track A、宿主契约、完整原生快捷键功能、候选窗和内联 preedit；不接 AI、云端或语音。

## 1. 目标与用户问题

本轮不是给候选窗换皮，而是让已有 **Rust → FFI → Swift → IMK → 真实文档客户端** 成为可靠、完整、原生的输入闭环。用户应能沿用 macOS 系统「简体拼音」的快捷键和编辑习惯，不因候选导航、当前页数字选择、组成光标、错误恢复或输入源切换出现行为断连。

当前问题是：基础链路已经存在，但部分能力只在局部模块成立，跨层没有贯彻；现有布局与快捷键有自己的规则，却未证明与系统一致；文档的旧现状描述与实际代码不一致；安全策略、会话身份和持久化时序还可能削弱可靠性。先连线现有设施、修复契约，再补齐必要能力，最后以原生对照和真实输入法端到端证明结果。

成功不是“编译通过”或“窗口看起来相似”，而是：

1. 本机原生基线中每个快捷键的功能结果和未消费边界都一致；功能未完成或证据不足时不能宣称全面兼容。
2. 候选窗、内联 preedit、字体排版、动效、鼠标和辅助功能符合冻结后的原生基线。
3. 安全输入先关闭真实 Rust 学习；旧会话、旧帧、旧点击不能写入新 client。
4. 失败不盲目覆盖文档、不重复上屏，落盘不进入当前按键处理，排队竞争另有测量。
5. Rust 保持独立、确定、离线；AI 关闭或完全不存在仍是完整 L1。

### 1.1 本轮允许与排除

允许为快捷键及组成编辑增加必要 Rust 状态、动作、合法数据和 FFI 字段；不重写候选核心算法，不重新实现词图、束搜索、语言模型或学习算法。保留 `Learner` 与 `SentenceScorer` 接缝。

排除 AI Provider、任何云端请求、异步 `deliver`、Continuation、语音、iOS、完整设置窗口、商业发行流程及无关重构。本轮不使用会话中曾暴露的凭据，不把凭据写入文档、源码、日志、固定件或子任务。

Rust 不联网、不读取时钟、不起线程、不设定时器、不引入 `tokio`；宿主注入时间，Swift 持有平台生命周期和定时器。不能以用户最初提出的 Tokio/Rayon 超越性能作为放松项目硬约束的理由。不得复制 GPL 参考代码或引入第三方 UI 库。

## 2. 规格承接、覆盖与事实边界

### 2.1 2026-10-07 修订关系

本文是本轮对齐设计的规范入口。书面批准后，仅对下表条款作定向覆盖；未列出的既有约束继续有效，根 `CLAUDE.md` 与 `core/CLAUDE.md` 的硬约束不变。本文处于待审状态时，不撤销旧 ABI 冻结，不得据此提前实现。

| 既有文档与条款 | 本轮定向修订 | 不变部分 |
|---|---|---|
| `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §0、§4 的“尚无 apple/ffi”现状 | 按本文 §2.2 的基准提交事实阅读；旧描述是立项时快照，不是当前仓库事实 | macOS 薄宿主、Swift 6 严格并发、离线 Track A |
| 同文 §3.3、§6、§14.1(9) 与兼容性裁决 | 由本文 §4–§5 的快捷键/候选语义及新增契约关卡替代“只有旧事件集即可完成对齐”的范围判断 | `KeyEvent::Select(u16)` 的绝对下标语义可保留；绝对身份不等于 Swift 可以推导选词全局下标；已有 ABI 数值在新冻结前不变 |
| 同文 §5、§7.3 | 由本文 §6 的激活 epoch、策略先于事件处理、真实学习控制补强 | 同 handle 串行、密码场景不出设备、不学习 |
| 同文 §7.1–§7.2、§9.1 的恢复规则 | 由本文 §7 的可验证范围、结构化光标、不自动再次上屏规则替代不可靠的重试推断 | commit 为唯一上屏通道，Committed 不再进入 marked text |
| 同文 §8、§10–§11 | 本文 §8–§10 增加本机原生基线、视觉关卡和分段时延；§10 把 persist 与 maintain 严格分开 | Rust 单键/FFI 的 5ms 门槛、真实输入法 E2E、隐私要求 |
| `docs/superpowers/specs/2026-10-07-macos-track-a-candidate-panel-design.md` §1、§3、§5 | `420pt`、固定展开行数、Tab 移动高亮、`[`/`]` 收展改为历史实现基线，不再自动充当原生标准；原生实测冻结后替换相关规则 | 复用布局模块、纯值偏好快照、不重排候选 |
| 同文 §4.3、§7 的绝对 `.select` 点击契约 | 由本文 §5 的帧绑定、可见槽/候选身份验证替代，更新相应测试 | 绘制/命中/辅助功能共用几何；绝对身份仍可用于内部展示 |
| `docs/superpowers/specs/2026-10-04-ffi-design.md` §2–§5、§7、§9 | 本文 §5–§7 补充本轮所需能力；数值布局、版本与错误码须通过 §11 的公开契约关卡，不能静默修改旧 struct | 唯一 C ABI、opaque handle、固定布局、借用帧时效、错误边界 |

通用 FFI spec 中语音/Provider 定义属于后续能力，不因本文引用而进入本轮。架构笔记中的 mmap 零拷贝是方向，不是基准提交已实现的能力；本轮不以全面零拷贝迁移为前置。

本轮仅新增本文，不批量改写历史规格；上述覆盖表明确消除本轮解释上的两份真相。实施前冻结记录必须同时列出受影响的旧条款和替代条款，不能由实现者自行挑选方便的版本。

### 2.2 已核验的仓库事实

下列为基准提交的事实，不是拟新增 API：

| 位置 | 已有事实 | 本轮缺口 |
|---|---|---|
| `apple/macos/Package.swift` | 已有 Swift Package，最低 macOS 26，纯逻辑目标与 `RustHostBridgeFFI` 分离 | 不是从零搭建宿主 |
| `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift` | 有 `normalize`，Tab 映射 `moveSelection`，方括号为面板指令，Option 组合大多透传 | 完整特殊快捷键尚未连线，左右组成编辑未见对应动作 |
| `apple/macos/Sources/RustHostBridge/RustHostBridge.swift` | `HostBackend` 有 process/persist/maintain/setLearningEnabled/destroy，已有专用队列串行门面 | 学习方法无失败返回契约；不能直接认为已控制 Rust 学习 |
| `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift` | 真实 C ABI 后端，复制帧字节；Swift 维护学习许可并抑制落盘 | 当前学习标志未下传 `Engine::set_learning` |
| `apple/macos/Sources/InputController/InputController.swift` | `apply(frame:client:)` 更新 commit、marked text、面板 | 学习策略在拿到帧后设置；persistHint 路径同步 persist；marked 插入点固定在末尾 |
| `apple/macos/Sources/ClientSession/ClientSession.swift` | 已有客户端会话和 marked range 管理 | Swift 会话身份未通过当前创建配置贯通 Rust |
| `apple/macos/Sources/RustHostBridge/FrameSnapshot.swift` | 拥有型快照，含 generation/sessionId/windowStart/highlight，分段含 committed/pending/raw | 无组成内部光标数据；不能从 preedit 文本重建权威编辑状态 |
| `core/crates/ffi/src/host.rs` | `LxHostInner` 持有 generation/session_id/window_start/highlight；session_id 初始化为 0；导航在 FFI Rust 状态处理 | 当前 Space 直接转为 `KeyEvent::Space`，Select 为传入绝对下标；不能保证当前高亮/实际显示槽语义 |
| `core/crates/ffi/src/host.rs`、`core/crates/ffi/src/lib.rs` | 导出 `lx_host_create`、`lx_host_process`、`lx_host_persist`、`lx_host_maintain`、`lx_host_destroy` | 无本轮新增学习/激活/可见槽契约；不得假称已存在 |
| `core/crates/engine/src/types.rs` | `KeyEvent` 只有 Char/Backspace/Space/Enter/Select/Escape；Frame 含结构段、候选、commit、persist_hint | 现有公开类型未提供声调、结构候选、标点模式或组成光标能力 |
| `core/crates/engine/src/engine/learning.rs` | `pub fn set_learning(&mut self, enabled: bool)`；`pub fn persist(&mut self) -> Result<(), Error>`；`pub fn maintain(&mut self) -> Result<MaintainOutcome, Error>` | 需连线；maintain 不替代 persist，非空组成时维护延后 |

`core/crates/ffi/src/host.rs` 的 maintain 当前忽略注入的 `now_ms`，合并用户词快照时可能递增 generation；它不是现成毫秒 debounce 调度器。现有生产 Swift 入口未见维护驱动，必须明确触发、失效和测量规则。

仓库 `graphify-out/` 当前不存在，不可声称使用了图谱；本轮按明确路径核验，而非重新开展参考项目大范围扫描。实存目录为 `/Volumes/TBU4/Workspace/Lingxi`，不采用已失效的 `/Volumes/TBU/Workspace/Lingxi`。

### 2.3 参考项目映射摘要

| 来源 | 采用的设计机制 | 不采用 |
|---|---|---|
| qingjian | Host/Session/候选展示边界，非激活面板，系统组合键交还，安全状态优先，旧结果失效，核心/协议/真实宿主分层测试 | GPL 源码、依赖及未经本机核验的快捷键规则；panic 恢复也不能证明文档写入成功 |
| KeyboardKit | 视觉角色、状态、几何、辅助功能分离的研究方法；仅对许可允许版本提取参数 | 引入依赖、将 iOS 布局参数或气泡照搬到 macOS |
| TastyImitationKeyboard | 统一事件入口，持久状态与瞬态交互分离，绘制/命中使用同份几何 | 手机固定尺寸、触摸所有权或直接写代理文本的逻辑 |
| Lingxi 已有模块 | Rust 帧为语义源、已有串行队列、纯值布局与快照、真实 IMK 入口优先复用 | 新建第二候选排序器、第二组成状态机或第二提交旁路 |

## 3. 架构与唯一数据流

```text
平台事件及 client / 安全状态
  → KeyStroke / KeyEventNormalizer（纯决策）
  → InputController / ClientSession（策略、会话、消费边界）
  → RustHostBridge / RustFFIBackend（同 handle 串行、校验、复制）
  → C ABI / Rust 宿主状态 / Engine（语义动作）
  → 拥有型 FrameSnapshot
  → 校验 session + generation
  ├─ 唯一 IMK commit / marked text 管线
  ├─ CandidateTheme / Layout / Geometry / Panel
  └─ persist_hint 登记 → Swift 空闲维护（非当前按键调用）
```

Swift 掌握 IMK、AppKit、修饰键解释、字体测量、屏幕坐标、系统服务与原生窗口；Rust 掌握语言引擎、候选逻辑顺序、高亮/页/过滤/组成编辑状态。已有 Rust FFI 宿主状态可继续承接展示逻辑，不要求把全部导航塞进引擎 `KeyEvent`。

横排装箱和“哪一行”属于 Swift 几何，但移动到哪个候选、能否提交属于 Rust。不能为避免跨层接口就在 Rust 复制 AppKit 字体测量，也不能让 Swift 再计算一套语义候选下标。

面板、鼠标、键盘、辅助功能统一回到同一个语义选择与帧消费入口。所有借用帧在下一同 handle 调用之前完成校验与深拷贝；`FrameSnapshot` 不保留跨调用原始指针。

## 4. 完整快捷键的功能及证据契约

### 4.1 三类动作与优先级

- 系统动作：输入源切换、系统可配置 Caps Lock/Fn/Globe、系统服务。目标是保持原生系统行为，不在 Lingxi 仿造另一套输入源管理。
- 宿主动作：原生颜文字/符号、输入码查询、帮助、安全替换撤销的文档写入部分。必须实际实现功能或产生可诊断失败；没有结果不能算成功。
- Rust 语义动作：候选导航、选择、取消、组成编辑、声调/结构候选模式、标点宽度等。Swift 不复制其状态。

处理顺序：先验证活跃 client 和安全策略；尊重系统已消费的事件；识别明确支持且当前状态允许的 Lingxi 语义/宿主动作；其余修饰键或未知动作交还系统/应用。不能在特殊 Option/Shift 快捷键之前执行“全部 Option/Shift 透传”的宽泛规则。

区分真实修饰意图与 AppKit 对方向/翻页键附带的 `.function`、`.numericPad` 分类标志。单独 Shift 必须识别完整按下/释放手势及取消条件，不把携带 Shift 的普通字符当成切换。键码、键盘布局、字符和 key repeat 均记录在原生基线中；不假定 ANSI 键码等于所有布局。

没有组成/候选/有效事务时，不得吞掉数字、空格、Return、删除或导航键；有状态也不能仅凭“Rust 返回 OK”认定已消费。冻结的消费契约必须区分已执行、有意无操作和不可消费，边界行为以原生实测为准。

### 4.2 证据等级与测试缩写

证据必须分别记录 **官**（Apple 官方定义）、**原**（本机系统简体拼音实测）、**灵**（已注册 Lingxi 实测）、**码**（代码推断）、**缺**（尚未验证）。官网定义不等于本机已收到该组合键；代码推断不等于运行通过。

会话已检索的 Apple 官方来源：[简体中文快捷键](https://support.apple.com/zh-cn/guide/chinese-input-method/cimkeys36647/mac)、[候选字窗口](https://support.apple.com/zh-cn/guide/chinese-input-method/cim12992/mac)、[输入源切换](https://support.apple.com/zh-cn/guide/chinese-input-method/cim119a8d473/mac)。原生采集时记录页面所选系统版本与访问日期，并保存各条功能的出处定位；滚动更新网页不替代本机证据。

下表是完整矩阵的初始条目，不是通过清单。当前“原”证据均待采集；历史“灵”只证明指定状态，不证明原生一致。每行后续必须附系统设置快照、可公开人工样例、精确输入状态、时间及证据定位。合并书写的多个按键/前置状态必须在冻结表逐键、逐组合、逐状态拆行，例如 P/S/W/H 与四个方向键不能共用一个通过结论；默认系统设置和用户改动设置分别记录。测试列：`R`=Rust/FFI 契约，`N`=归一化/路由，`H`=Swift 宿主/文档，`G`=几何与辅助功能；所有条目另需真实 E2E。

### 4.3 系统及宿主快捷键矩阵

| 快捷键 | 前置状态与须记录设置 | 原生预期/本轮目标 | 责任层 | 当前证据状态 | 自动测试 | 失败/未消费边界 |
|---|---|---|---|---|---|---|
| Control-Space | 输入源列表、系统快捷键设置；无组成与有组成分别测 | 切换系统规定的输入源，组成收尾按原生 | 系统；Swift 生命周期 | 官；原缺、灵缺 | N/H：不抢占、失活收尾 | 交还；不伪造切换成功 |
| Control-Option-Space | 同上、循环方向设置 | 按系统配置切换下一输入源 | 系统 | 官；原缺、灵缺 | N/H | 同上 |
| Control-Shift-P/S/W/H | 已启用的拼音/双拼/五笔/笔画输入源及快捷键设置 | 按官方定义请求对应输入源；本机是否可用须实测 | 系统/平台路由 | 官；原缺、灵缺 | N/H：各组合不误入 Engine | 不新增五笔/笔画引擎，不伪装系统输入源；功能不可用单列缺口 |
| Control-Shift-Command-C | 选中文本、系统简繁转换服务是否可用 | 调用转换为繁体中文服务，不另写整篇文档 | 系统服务 | 官；原缺、灵缺 | N/H：服务可用/不可用 | 不可用可诊断、保持文档，不盲替换 |
| Caps Lock | 系统输入源中 Caps Lock 切换开关 | 遵循系统中英切换配置 | 系统；Swift 边界 | 官；原缺、灵缺 | N/H：开关两态 | 不覆盖系统设置 |
| Fn / Globe | 系统键盘设置、硬件种类 | 遵循系统输入源/表情设置 | 系统；Swift 边界 | 官；原缺、灵缺 | N：组合/分类标志区别 | 不把方向键附带标志当切换 |
| 单独 Shift | 活跃组成态与空态、原生切换设置 | 是否中英切换、何时收尾由本机确认 | Swift 手势，必要 Rust 模式动作 | 原缺、灵缺 | N/H：tap、repeat、带字符、取消 | 未证实配置不自行吞键或强制切换 |
| Option-Shift-B | 输入源激活、系统符号入口可用性 | 打开原生颜文字与符号功能，不用空窗口充数 | Swift/AppKit 或已证实系统入口 | 官；原缺、灵缺 | N/H：入口结果、失败 | 失败诊断，不消费成“成功” |
| Option-Shift-L | 当前字符/选区及输入方案 | 展示真实可查证的输入码 | Swift 窗口；Rust 查询/合法数据 | 官；原缺、灵缺 | N/H/R：多音、无码、无选区 | 无结果不得编造；读取仅限操作所需范围 |
| Option-Shift-E | 输入源激活、帮助资源可用 | 打开有效输入法帮助 | Swift 平台入口 | 官；原缺、灵缺 | N/H：打开、失败 | 缺资源可诊断，不吞键冒充 |
| Option-Shift-H | 标点模式、组成与空态 | 使用半角标点；切换方向/后续反向操作按原生采集 | Swift 识别，Rust 模式 | 官；原缺、灵缺 | N/R：只影响后续标点 | 不修改已上屏文本；不假定原生是任意双向 toggle |
| Shift-Delete | 同 client、最近可验证替换、光标未变化 | 撤销最近替换，不等同任意“删最近提交” | Swift 事务与写入；Rust 必要状态 | 官；原缺、灵缺 | N/H/R：安全成立与拒绝 | 任一校验失败交还，绝不盲删 |
| 未列出的 Cmd/Ctrl/Option 组合 | 各组成态、各布局 | 保持系统/应用行为；不误选词或改组成 | Swift 路由 | 码；原缺、灵缺 | N：负矩阵 | 交还应用 |

系统不给 Lingxi 的事件，以系统实际结果与 Lingxi 不拦截验收；不能仅在测试 fake 中产生事件后宣称系统兼容。宿主专属功能若没有公开且可用的系统入口，需在契约关卡审阅独立实现及数据范围，不能调用未经确认的私有 API。

### 4.4 候选和组成快捷键矩阵

| 快捷键 | 前置状态与须记录设置 | 原生预期/本轮目标 | 责任层 | 当前证据状态 | 自动测试 | 失败/未消费边界 |
|---|---|---|---|---|---|---|
| 数字 1…9（含小键盘） | 有候选；第一页/后续页、横竖/收展分别测 | 选择屏幕上相应编号候选，不是旧页或全局同编号 | Swift 可见槽；Rust 校验/提交 | 官；灵：旧第一页有限证据；原缺 | N/R/G/H：页偏移、空槽 | 无对应可见槽交还；不越界提交 |
| 数字 0 | 同上，编号约定 | 是否参与选择或输入数字由原生明确 | Swift/Rust | 原缺、灵缺 | N/R：正负两态 | 未定义不映射第十候选 |
| Space | 非首位高亮、不同页及无候选 | 提交当前高亮；无组成时保留空格 | Rust | 官；灵：旧单例有限证据；原缺 | R/H：highlight 非零、部分提交 | 无可提交对象交还；不能默选全局第零项 |
| Option-数字 | 有候选和空态；数字布局 | 输入数字而非选择候选；组成如何收尾按原生 | Swift/Rust/IMK | 官；原缺、灵缺 | N/R/H：不误 Select | 只透传并不证明组成结果一致 |
| ↑ / ↓ / ← / → | 候选是否展开、光标位置、横竖排 | 按原生在候选移动/行移动/组成编辑之间分流 | Swift 几何/路由，Rust 逻辑 | 官；码仅上下导航；原缺、灵缺 | N/R/G/H：跨行、边界、分类标志 | 无可消费对象交还；左右不能无条件字符化 |
| PageUp / PageDown | 多页、边界、布局 | 原生翻页及高亮规则 | Rust 逻辑，Swift 几何 | 码；原缺、灵缺 | N/R/G：第一页/末页 | 边界是否消费按冻结规则，不靠 OK 推断 |
| `=` / `-` / `[` / `]` | 候选、行列、收展、键盘布局 | 官方前后行导航定义与本机具体结果对照；不预设方括号必须收展 | Swift 几何/路由，Rust 逻辑 | 官；灵：旧方括号收展有限证据；原缺 | N/R/G：无组成、Shift、页/行边界 | 新规则替代旧映射；空态不吞字符 |
| Tab | 组织/排序选项是否存在、候选模式 | 有选项时切换候选组织方式；其他状态依原生 | Rust 模式，Swift 呈现 | 官；灵：旧移动高亮有限证据；原缺 | N/R/H：不无条件 next | 不能把旧 Tab next 直接标原生兼容 |
| Shift-Tab | 同上 | 是否反向组织/导航/交还以实測冻结 | Swift/Rust | 原缺、灵缺 | N/R：带修饰分支 | 未证实不自创反向选择 |
| Option-Tab | 可声调过滤组成、已知读音数据 | 未过滤→一声→二声→三声→四声→未过滤 | Rust 过滤；Swift 识别/展示 | 官；原缺、灵缺 | N/R：完整循环、空结果 | 不提交替代文本、不伪造数据；缺数据记未通过 |
| Shift-Space | 有效组成、结构数据可用 | 显示结构性/拆字候选，非普通 Space 提交 | Rust 模式/数据 | 官；原缺、灵缺 | N/R：进入退出、普通候选区分 | 无数据记未通过，不能普通候选冒充 |
| Return / 小键盘 Enter | 全句/部分选词/Raw、各客户端 | 提交/原码处理及换行消费按原生冻结 | Rust + 唯一 IMK 写入 | 灵：有未解决异常，不通过；原缺 | N/R/H：剩余 marked、重复回调 | 无组成交还；失败不自动二次上屏 |
| Esc | 普通/过滤/结构候选、部分组成 | 原生取消/退出模式/清 marked 的顺序 | Rust + Swift | 灵：旧清空有限证据；原缺 | N/R/H：各模式、空态 | 不回写已提交文本 |
| Backspace / Delete 键 | 内部光标、音节边界、选区、部分选词 | 删除组成单元，与 AppKit UTF-16 光标一致 | Rust 编辑 | 灵：旧末尾删除有限证据；原缺 | N/R/H：混合 Unicode、起点终点 | 空态交还；不删除非 Lingxi 文本 |
| Fn-Delete / 前向删除 | 组成内部光标及硬件分类 | 是否编辑组成或交还以原生核验 | Swift/Rust | 原缺、灵缺 | N/R/H | 不把 Fn 组合无条件等同 Backspace |
| Home / End、修饰方向/删除 | 原生支持范围、组成/空态 | 补充采集其组成编辑或系统行为 | Swift/Rust | 原缺、灵缺 | N/R/H：负矩阵 | 没有证据不新增吞键规则 |
| 拼音字符、分隔符、标点 | 方案、中英状态、宽度、Shift/Caps、布局 | 正常拼音编辑、标点及混输与原生一致 | Swift 解析，Rust 输入 | 码；原缺、完整灵缺 | N/R/H：大小写、重复、标点切换 | 不可消费字符交还，保留 L1 Raw 正常路径 |

“所有快捷键”还要求在原生采集时检查帮助页、输入法菜单、候选组织/展开控件、替代键与组合修饰键；发现新条目必须追加矩阵并审阅，不以本表长度宣称穷尽。鼠标及 AX 动作另按 §8 验收。

## 5. Rust 候选逻辑与 FFI 扩展

### 5.1 拟定语义，不是假称已有接口

下列名称仅用于沟通能力，**不是基准提交的函数/枚举/tag，也不冻结 ABI 数值**：

- MoveCandidate / MoveCandidateRow / MovePage。
- SelectVisibleCandidate / CommitHighlightedCandidate。
- CancelComposition / DeleteCompositionUnit / 移动组成光标。
- CycleToneFilter / ShowStructuralCandidates。
- 设置或切换标点宽度、受控撤销最近替换。
- 显式学习策略同步、开始激活会话、帧绑定可见布局契约。

正式参数、布局、事件标签、版本策略及消费/过期结果表示由 §11 的契约关卡冻结。不能隐藏在 Reset 字段中，不能先写产品代码再回填规格。

### 5.2 当前页选择、高亮与可见几何

1. Rust 持有候选顺序、逻辑页、高亮、过滤与组成模式；默认高亮必须属于当前有效候选集合。
2. Space 语义动作由 Rust 宿主状态解析成当前高亮候选；可继续向 Engine 发送绝对 Select，而不是改变引擎 Space/Select 的既有算法。
3. 数字、鼠标和 AX 只指向当前实际展示的可见槽或帧绑定候选身份。Swift 可从布局命中得到槽和身份，但不做 `windowStart + 数字` 的选词决策。
4. Swift 生成的行列/可见槽映射必须有帧绑定校验，Rust 只接受当前发布窗口内、同 session/generation 的候选，拒绝任意全局下标与旧几何；不许裸 `UInt32` 通知跨帧提交。
5. 横竖切换、窗口缩放、收展可能不改变 Rust 候选 generation，却改变几何。因此可见映射需独立布局修订身份或等价失效机制；具体 wire 表示进入契约关卡，不臆定已有 layout API。
6. 行移动由 Swift 几何提供当前行/目标槽信息，Rust 验证身份并改变逻辑选择。翻页与可见视口不能靠同一个硬编码“9/45”互相猜测。
7. 选词后只根据新帧更新文档与面板，不再次应用旧 commit；旧 click/AX action 必须确定性拒绝。

绝对下标可继续用于内部候选身份和布局关联，但语义选词在 Rust 完成。既有 `CandidateClick.absoluteIndex`、绝对 index 通知和按页大小推导数字标签的路径属于须替换的契约，不可保留为第二入口。

### 5.3 声调、结构候选、输入码与数据

声调状态按完整五态循环；切换不破坏现有组成，空结果是稳定无候选状态，不自动提交普通候选。结构模式与普通拼音候选明确区分，有进入、退出、取消及后续编辑规则。输入码查询必须返回与当前方案及字符相符的真实数据，多音/无结果均有确定行为。

基准公开类型未提供这些能力；不能推断现有 `.lx` 或 `Candidate` 已含所需声调/结构信息。允许扩展能力，不等于已批准具体数据来源、磁盘格式或新 crate。§11 数据关卡必须完成：逐项确认已有可复用字段、来源与许可、最小宽松许可固定件、加载/内存/性能及缺数据行为，审阅是否需要修订 format/dict/engine spec。

不得将 rime-ice 内容写入安装包、测试固定件、样例、注释或报告，也不得复制 qingjian 的 GPL 实现。数据缺失、许可未定或语义未定时，这些功能维持“未通过”；不能降低“完整功能”目标来绕过阻塞。

## 6. 安全策略、会话与维护

### 6.1 策略先于所有可能上屏/学习的事件

顺序必须为：

```text
验证活跃 client / 安全状态
  → 在宿主串行上下文同步 Rust 学习许可并确认结果
  → process（含候选点击、AX、Return、模式动作）
  → 校验/复制 Frame
  → 文档与窗口更新
```

安全输入及密码场景实际调用 `Engine::set_learning(false)`；离开后按策略恢复。关闭学习使 `on_commit` 与逻辑 tick 不推进，不是仅“不写盘”。策略同步失败时，不继续处理可能学习的事件，交还按键并作不含用户文本的诊断；不能用 void Swift 标志掩盖失败。

策略检测只取必要平台状态，不为判定密码框读取文档内容。安全场景隐藏组成/候选相关泄漏展示，禁用非必要查询和事务记录；本轮无网络，后续也不得放松强制离线要求。

### 6.2 激活 epoch 与帧门控

`session_id` 表示一次激活，而非用户主键。每次 client 切换或重新激活建立新身份，原子清除旧组成、选择、页、过滤/瞬态状态并建立 generation 基线；不可把 Rust 固定 0 session 用 Swift 本地重写伪装成贯通。

帧、点击、AX、维护返回及延迟任务校验 `(session_id, generation)`。generation 由 Rust 在输入状态变化时推进，不能依赖“帧文本恰好相同”作为唯一变化判断；组成光标/过滤/模式等状态也应计入。无变化和展示几何变化分别按冻结契约处理，不混淆全局唯一性。

会话结束先使旧回调失效、隐藏面板、保守收尾同 client 的 marked text，再请求落盘；释放前停止计时/回调并串行销毁。不能把旧 client 的 preedit、失败恢复或维护 commit 写入新 client。

### 6.3 persist 与 maintain 不是一件事

`persist_hint` 只登记待落盘请求，由 Swift 在空闲点合并调用唯一 `Engine::persist()` 对应 FFI；停用及退出必调，失败留待后续处理并诊断。不得在 `apply(frame:client:)` 的当前按键回调内同步落盘。

所有同 handle 操作仍串行，不能为隐藏延迟并发调用同一 Engine。将 persist 投递到队列后，下一键仍可能等待已开始的落盘；测试必须包含这段等待。不能“异步提交任务”就宣称零阻塞，也不能故意不测竞争样本。

maintain 单独调度、单独测成本，非空组成延后；当前实现不消费毫秒时间，只合并学习快照。Swift 的空闲驱动以宿主单调时间与任务身份推进，不能在 Rust 新增时钟/线程。其返回帧不得重放上一 commit，失效会话不得更新 UI。若刷新需要更明确的非提交帧语义，进入 ABI 关卡冻结。

重试不得形成每帧/每键持久化风暴。具体空闲条件、合并规则、停用/退出顺序和排队上限进入基线/契约关卡；不擅自规定未经测量的毫秒常量。

## 7. 文档编辑、Unicode 与保守故障恢复

### 7.1 唯一提交与 marked 更新

Rust 结构化 preedit 中 committed 不再进入 `setMarkedText`；仅当前帧 commit 上屏，pending/raw 构成剩余 marked。部分选词先应用该次 commit，再根据新帧更新剩余 marked，顺序必须通过真实客户端核验，不能把已上屏段重复标记或提交。

组成内部光标、选择范围和分段来源由 Rust 给出；现有帧不足时扩展，不在 Swift 保存第二权威编辑状态。Swift 只转换表示。

FFI 的组成光标与选择范围统一使用 UTF-8 字节偏移，必须位于同帧文本的合法 Unicode scalar 边界；Swift 按同一帧的确切字符串建立 UTF-8 到 UTF-16 范围映射后调用 AppKit。字段布局、边界校验和错误表示在契约关卡冻结，不允许各层自行改用字符数或 UTF-16 下标。检验 ASCII、汉字、增补平面字符、组合字符、emoji 序列、空段、段间边界和部分提交；无效范围作为帧错误拒绝，不越界写入。

### 7.2 客户端写入不能假定成功

`IMKTextInput.insertText`、`setMarkedText` 没有成功返回值。函数返回不证明客户端接受，Swift `do/catch` 也不保证捕获 Objective-C 异常。不能以两者为基础承诺“自动重试仍绝不重复”。

保留本输入法最近产生的 preedit 与必要写入元数据，不读取整篇文档。恢复分类为桥接失败、帧无效、客户端写入无法确认：

- 桥接/帧失败：不消费不可信帧、使候选与旧回调失效；不自动上屏 preedit 原文。
- 同 client 且相关 marked/事务范围可验证：才允许针对本输入法产生范围恢复或清理；不做全文 diff。
- client 已换、范围/光标不可验证或写入结果不明：保留保守故障状态，不重试提交、不盲覆、不向新 client 补写旧文本。
- 平台异常捕获仅描述实际可处理边界；不能宣称恢复所有系统异常。诊断只有阶段、代码及非敏感元数据。

原生快捷键消费仍须兼顾非破坏性：Rust 可能已推进状态而文档写入无法确认时，不能通过重复上屏“补偿”。故障样例必须证明不重复和不跨 client，而非只证明窗口消失。

### 7.3 Shift-Delete 的受控替换事务

仅为最近一次 **可验证的 Lingxi 替换** 保存同 client/session、相关 generation、原文/替换文本的最小范围、光标与有效性；不能把任意上屏当作替换，不能扩展为 AI Edit Transaction 运行时。

执行前验证仍在同一客户端、光标/选择未被应用或用户改变、限定范围内容匹配且 API 能安全定位。新输入、client 切换、未知文档改动或不可确认写入使资格失效。缺少验证能力时拒绝动作并交还，不无条件删除一个字符或最近字符串。

撤销的 Rust 学习/组成状态后果也须在契约关卡明确；不声称文档撤销自然撤销了已有学习。为证明原生一致需要原生替换行为样例与拒绝场景，而不是测试一个假 client 永远返回可验证结果。

## 8. 原生候选窗、preedit 与辅助功能

### 8.1 复用的职责

| 文件 | 本轮职责 |
|---|---|
| `apple/macos/Sources/CandidatePanelController/CandidateTheme.swift` | 集中字体、字重、颜色角色、材质、圆角、阴影、系统外观与辅助功能偏好 |
| `apple/macos/Sources/CandidatePanelController/CandidateLayout.swift` | 纯值偏好、实际宽度装箱、可见视口；不排序、不生成候选 |
| `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` | 单元格/行列、命中与屏幕定位；候选身份映射遵循新契约 |
| `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift` | 非激活 NSPanel、显示隐藏、帧绑定展示、鼠标/AX 返回统一动作 |
| `apple/macos/Sources/RustHostBridge/FrameSnapshot.swift` | 已校验、已复制的值快照及必要组成光标信息 |
| `apple/macos/Sources/InputController/InputController.swift`、`apple/macos/Sources/ClientSession/ClientSession.swift` | 唯一文档写入与会话生命周期 |

### 8.2 视觉与动态基线

固定本机 OS/build、显示缩放、原生输入法设置、字体/辅助功能设置、窗口/光标位置和可公开人工输入。分别采集浅深色、横竖、收展、不同候选长度及边界状态。

逐项量化字体/字重/字号、中文和编号基线、行高、内外边距、候选间距、高亮尺寸、圆角、边框、阴影、背景材质、caret 间距、展开大小，以及显示/隐藏/选择/收展的时序与动效。

现有 `420pt`、`280...800` 宽度限制、五行展开、九行竖排、45 项窗口及主题常量只是历史实现/配置，不作为原生标准，也不在本稿凭空换成另一组“标准”。偏好 key 与持久化兼容性仍需维护；基线冻结后若需修改配置语义，另记迁移裁决。

使用同环境截图的半透明叠加和几何测量。静态截图不证明动效；原生不存在的动画不新增，Reduce Motion 时按系统行为。自绘面板不以堆叠系统控件代替复刻，也不依赖第三方 UI 库。

### 8.3 焦点、位置与确定回退

非激活窗口不抢客户端焦点。验证全屏/多 Space、多显示器/不同缩放、菜单栏/Dock 避让、四边屏幕边缘与超宽候选；目标屏幕使用 client 锚点而不是任意鼠标位置。

caret 回退按可信度确定：当前 client 的有效行矩形或 firstRect → 同 client/session 的最近有效锚点且屏幕仍存在 → 可验证的当前 client 窗口区域内受限定位。每一步验证有限坐标、尺寸、屏幕归属和时效；均无可信定位时隐藏面板并诊断，保留内联输入，不任意跳到主屏原点。具体原生优先位置、gap 与超大面板尺寸进入视觉关卡。

### 8.4 鼠标与辅助功能

单击、双击、hover、滚轮、展开控件的功能按原生实測，不预设“mouseDown 就提交”。显示、命中、AX frame 共用一次布局结果；鼠标/AX 动作携带当时帧/布局身份，回到统一 Rust 选择入口。旧元素不可操作新帧。

VoiceOver 提供候选名称、编号、选择状态、操作与必要通知；焦点顺序按可见几何，不能暴露失效候选。验证增加对比度、减少透明度、减少动态效果及配置运行时变化；颜色不能作为唯一状态提示。辅助功能不得绕过 session/generation 校验。

## 9. 清理边界与兼容策略

先连线再替换，替换后删除被确认过期的实现与对应旧假设测试，不保留旁路来伪装兼容：

| 位置 | 清理目标 |
|---|---|
| `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift` | 原生矩阵取代的 Tab/方括号规则；挡在特殊组合前的 blanket modifier 判定；重复键码分流 |
| `apple/macos/Sources/HostSupport/SemanticEvent.swift` | 被正式语义契约取代的旧动作及重复编码假设 |
| `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` | 旧 click 绝对下标算术旁路、重复布局/命中推导 |
| `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift` | 裸 index 旧通知、重复布局、失效点击、未经基线支持的鼠标提交规则 |
| `apple/macos/Sources/CandidatePanelController/CandidateTheme.swift`、`apple/macos/Sources/CandidatePanelController/CandidateLayout.swift` | 被证据取代的硬编码视觉值；保留有效纯函数、偏好和迁移兼容 |
| `apple/macos/Sources/InputController/InputController.swift` | 策略后置、按键内 persist、重复提交/错误原文重试与旧点击通道 |
| `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`、`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift` | 仅 Swift 学习标志、不报告策略失败、吞错误导致误判成功的路径 |
| `core/crates/ffi/src/host.rs` 及相关 ABI 编解码 | 新契约替代的 Space 直通、未绑定会话/帧的选择假设；不修改合法 Engine 绝对选择算法 |
| `apple/macos/Tests/`、`core/crates/ffi/tests/` 与 crate 单测 | 更新已被修订的行为断言；保留生命周期、L1 和格式安全回归 |

仍有明确后续用途但尚未生产连线的接口不能误判为死代码。每项删除需有替代路径和回归证据；不连带删除 AI/Learner 接缝或重构无关模块。

## 10. 验收及原生基线冻结关卡

### 10.1 已有证据不能挪作完整验收

`docs/eval/macos-track-a/candidate-layout/README.md` 是历史真实 Lingxi/TextEdit 证据，记录 macOS 27.0.1、Build 26A434、M3 Max 与安装输入法；这些是记录中的环境声明，新的实测仍需重新读取环境，不推断版本一致。

该记录覆盖部分横排装箱、方括号收展、第一页数字、单例 Space/Tab、末尾 Backspace、Esc，不含系统简体拼音同条件对照。Return 曾出现面板隐藏但 marked 留存，尚未解决；多屏、Space、深浅色、安全输入、竖排、AX/点击以及其他客户端也未通过。其用户会话后来锁定，剩余采集外部阻塞；不能绕过登录/安全边界或用失败捕获替代证据。

本文不复制 GPL 来源候选内容或用户数据到样例。后续自动固定件及可提交证据使用可公开人工样例和许可允许数据，分发材料按项目许可审核。

### 10.2 三层测试

| 层 | 必须覆盖 |
|---|---|
| Rust/FFI | 高亮与当前可见槽、非首/非第一页选词、行/页边界、过滤/结构候选实际数据、组成光标、session/generation/布局失效、学习关闭、consume 契约、参数/Unicode/帧生命周期、panic containment、persist/maintain 语义 |
| Swift 自动 | 全快捷键正负矩阵、系统设置分流、策略先于 process、激活切换、UTF-8→UTF-16、部分 commit 顺序、旧帧/点击/AX、写入不可确认不重试、几何/定位/命中同源、维护返回不重复 commit |
| 真实 E2E | 已注册安装输入法在 TextEdit 完成逐键流程，与系统简体拼音同条件对照；再在 Terminal、Xcode、浏览器等真实客户端检验焦点、preedit、部分选词、切源/停用、错误退化及受限能力 |

demo 面板、fake client、独立 Swift 测试不可代替真实输入法 E2E。横竖/收展、长组成、中英混输、重复按键、跨 client、全屏/多 Space、多显示器、无效 caret、浅深色及全部辅助功能设置均有矩阵行。无所需硬件或权限是未验证/阻塞，不是通过。

安全输入使用人工测试文本，不采集密码，不打印实际用户词；用可观察学习器/许可允许数据验证内存学习和 tick 均未推进，真实平台另核验安全策略时序，不能只验证落盘未变。

### 10.3 性能拆分

保持引擎单键 p99 ≤ 5ms 的硬约束；既有宿主 spec 的 Rust handle/FFI p99 ≤ 5ms 也保留。分别统计：Engine 纯处理、FFI 转换/发布、Swift 队列等待、归一化/策略/复制、IMK 文档应用、面板刷新、从事件到可见结果的端到端响应。

词库加载、persist、maintain 单独测量；但下一键等待在途 persist 的排队时间必须计入宿主端到端竞争分布。含竞争与无竞争两组报告 p50/p95/p99/max、样本数、输入语料与环境；不可扣除竞争样本后声称 UI 响应通过。

若空闲串行落盘仍超出冻结的宿主预算，必须停止相关验收，先修订持久化设计并获得批准，不能擅自开启 Rust 线程或并发 handle，也不能降低门槛迁就实现。

### 10.4 关卡 B：先测原生，再冻结数值

现有资料不足以给出原生字号、像素容差、动效时间或宿主完整时延预算。本稿不编造数值，也不使用占位词假装已定案。以下是明确的 **实施前依赖**，不能边写产品边补：

1. 在已解锁、已授权真实会话固定 OS/build、硬件、缩放、原生输入源设置、测试客户端与可公开人工输入；另记录权限/硬件阻塞。
2. 按 §4 矩阵采集原生功能；补齐菜单/帮助中发现的遗漏，厘清 Tab、方括号、方向、结构/声调、替换撤销与系统消费边界。逐行记录结果，不能凭代码推断。
3. 同状态重复采集原生静态图和动态序列，分别测几何/时序以及平台抖动；与旧 Lingxi 证据分开。
4. 分段测现有宿主和持久化竞争，形成基线而非反向定义“现有实现就是标准”。
5. 提交用户审阅的冻结表：每个视觉指标的单位/标准值/容差/测法/证据、每条动态行为的标准与误差、宿主及竞争时延门槛/样本规则、每条快捷键确定结果。
6. 用户批准并在本文记录带日期修订后，关卡 B 才完成。数值若改变必须重新审阅，不能完工后放宽。

**当前 B 未完成。** 在此之前只能继续只读调查及经批准的证据采集，不允许相关产品实施；本文不得称为“written spec 已定案”。人工视觉审核不能替代上述冻结表。

## 11. 数据与公开契约的实施前关卡

以下关卡与 B 并列，均有明确产物和停止条件；它们是规格冻结，不是本文件暗含的实施计划。

| 关卡 | 必须审阅的产物 | 当前状态与停止条件 |
|---|---|---|
| D：能力与数据 | 声调/结构候选/输入码/组织方式的数据与行为映射；已有字段复用证据、许可、最小数据固定件、格式兼容/加载/内存/性能影响 | 尚未冻结；需要新格式/crate/候选核心改动时先请求范围裁决，不自作主张；缺数据不得删除目标 |
| C：跨层契约 | 显式学习入口及错误确认、会话开始/结束、可见槽/行/布局身份、组成光标与 offset 单位、消费与过期语义、maintenance 非提交帧、撤销学习后果；完整 ABI 标签/布局/版本/错误码/生成流程与旧条款迁移 | 尚未冻结；不分配虚构现有 tag，不静默改 ABI v1，不复用 Reset 隐藏字段 |
| S：书面 spec | 本文、B/D/C 的记录及覆盖关系，由用户书面审阅批准 | 待审；会话逐节确认不替代书面批准 |
| P：后续实施授权 | S 完成后使用 writing-plans；用户审阅计划并选择执行方式 | 尚未进入；本轮文档任务不写计划、不实施 |

允许为 C/D 作只读可行性核验；如需试验实现，先单独提出 probe 并获批准，不把试验产物自动纳入产品。系统窗口/输入码入口不可复用时的本机能力边界、数据来源许可及新增磁盘结构尤其需要明确裁决。

通过标准是每个门槛有可验证冻结记录；“先兼容，后续优化”不是跳过这些关卡的理由。

## 12. 双线隔离与构建治理边界

本节仅定义所有权/集成规则，不含任务拆解或实施命令。

- 线 1 拥有 `apple/` 的 Swift 宿主、路由、会话、preedit、候选窗、AX 及 Swift 测试；不自行改 Rust 动作或手改生成头文件。
- 线 2 拥有 `core/` 的必要状态、数据、语义、FFI 与 Rust 测试，及 `core/crates/ffi/include/lingxi_track_a.h` 生成产物与其 Rust/cbindgen 输入；不改 AppKit 布局和文档写入。
- 先冻结 C，双方在独立 worktree 消费同版契约。Swift 侧 C 模块适配/引用属于线 1，Rust 生成头唯一由线 2 产出；头文件与静态库一致性必须验证，不靠临时 shim 掩盖漂移。
- 线 2 每次启动 Cargo 前按 `core/CLAUDE.md` 的共享排他机制检查内存，检查在取得锁后进行。macOS 采用 `core/CLAUDE.md` 已规定的 `(free + inactive + speculative) × page_size` 估算、解析 `vm_stat` 实际页大小，阈值为 **4GiB**；不声称 Linux `MemAvailable` 字段存在，不误把 free 单项当可用总量。低于阈值不启动，下一轮重查。
- 重型 Cargo 构建不并发，不与另一重型构建争资源；普通同契约改动可合并 2–3 项后构建，但不跳过 TDD 行为验证，ABI 变化立即做跨层兼容检查。
- 线 2 完成一组后先进入隔离 integration 分支供线 1 接入，再开始下一组；未经完整验收不合 main。最后验证提交树包含全部修复、工作区无遗漏、自动/真实原生验收通过，才 `--ff-only` 合回 main。
- 具体编码、测试和批量修改由 subagent 执行，父 agent 负责澄清、派发、文件所有权和实际结果验收。派发前验证可用模型并记录替代；不将最初模型偏好硬编码为本机一定可用。

## 13. 文档自审与当前待审事项

已检查：目标不缩水、仅 Track A；现有与拟定接口明确分开；旧规则的修订入口明确；无 AI/网络/线程偷跑；无固定件中的第三方受限内容；未把官方定义、代码推断或局部旧截图写成原生通过；persist/maintain、UTF 单位、几何/逻辑及系统/输入法责任区分。

交付给用户的审阅问题是：本文是否准确承接五节会话设计及全快捷键目标，以及是否接受按 B/D/C 先冻结缺失证据、数据和契约。并非请求用户降低目标，也不是声称这些关卡已经完成。

需要父 agent 重点验收的冲突：旧 spec 固定 Tab/方括号与绝对点击规则、本轮原生对齐目标之间的替代关系；旧 Space 裁决与当前实现之间的断连；旧文档把 persist_hint 空闲落盘写作 maintain 的歧义。本文已给出修订方向，不擅自裁决尚未实测的原生语义或新增 ABI 数值。

本稿写入后只待文档验收和书面审阅；不提交产品改动，不进入 writing-plans，不声称完整快捷键已实现或 E2E 已通过。
