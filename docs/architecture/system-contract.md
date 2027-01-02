# 系统契约：定位、架构、AI 与语音

> 2027-01-01 修订。键盘候选顺序按[候选全序与成功上屏学习设计](../superpowers/specs/2027-01-01-candidate-ranking-design.md)执行，优先于下文冲突条款。L1 基础全序隔离前次独立提交、个人热度和个人 n-gram，保留组合内静态转移。普通项默认主动成功上屏 2 次置首，0 暂停调频，未达标整列不动。新偏好不按日到期，旧 v2 仅在迁移时按快照判定。L2 禁止自动置换，已有项原位标星，新项只用空位或主动补查，首次明确成功上屏仅收录。

> `AGENTS.md` 的架构执行细则，整合原根 `CLAUDE.md` 的定位、Rust / Swift、AI、原生体验与语音规则。键盘 L1–L4 产品行为以[键盘输入系统行为规范 v2.0](../superpowers/plans/2026-10-20-keyboard-input-v2-spec.md)为唯一事实源；隐私与凭据见[隐私与云端门禁](../governance/privacy-and-cloud.md)。

## 1. 定位：意图感知输入系统

灵犀是**意图感知输入系统**，不是「加了 AI 的输入法」也不是「AI 取代输入法」。引擎负责「我输入了什么」，AI 负责「我想表达什么」。断网 / Full Access 关闭 / AI 任何一层失败时，仍是完整可用的本地输入法。

- **四层架构**：L1 确定性输入引擎（Rust，永不依赖 AI）｜ L2 预测 AI（A 候选补充 + B 首选词置换）｜ L3 生成式 AI（用户显式触发 + 句界自动错别字纠正）｜ L4 剪贴板一键回复（用户主动触发）。各层行为见键盘输入规范。
- **三轨延迟预算**：
  - **Track A 实时** — ≤ 一个输入周期；引擎 p99 ≤ 5 ms（引擎 spec §4），完全本地、同步；**AI 永不进入 Track A 同步路径。**
  - **Track B 预测** — 几十到几百毫秒，异步；过期即弃。
  - **Track C 生成** — 用户显式触发 + 句界自动纠错；允许 0.5–2 s+；自动路径 8300 ms 硬上限（1018 spec §14）。

**五条方向（验收视角，每条对应一个 spec）**：

1. **算法参考 rime**：词级 bigram + 束搜索 Viterbi、音节 DAG、mmap 词库——只学设计，不封装 librime，不复制代码。
2. **AI 编排引擎**：统计引擎是离线毫秒级地板；AI 介入点仅为 L2.A 补充、L2.B 首词置换、L3 句界自动纠错、L4 剪贴板一键回复、意图理解与表达；不是自由候选生成，也不重排 L1。
3. **语音是一等输入源**：与键盘、剪贴板同为 Intent 三个输入源；识别由平台提供方完成，Rust 负责听写文本之后的意图与表达。
4. **苹果平台先行，macOS 是第一个宿主**：像素级复刻系统自带「简体拼音」的候选窗、内联 preedit 与快捷键。
5. **跨端统一的边界**：品牌、视觉语言、配置、数据模型、Rust 核心统一；macOS IMK 与 iOS 键盘扩展是两个独立的平台适配器，不共享 UI 与事件层。

**三个直接约束**：AI 编排运行时与语音文本侧是 Rust 层子项目（`ai`，公开，不联网）；模型与识别的实现是 Swift 提供方。`Learner` / `SentenceScorer` 接缝保留并不得抹掉。`ai` 的 Scheduler、Intent 数据结构与 Provider 接口见 [AI 编排设计](../superpowers/specs/2026-10-04-ai-design.md)；端侧模型选型等未决事项须先 brainstorm 再立 spec。

## 2. Rust / Swift 边界

**Swift 掌握平台，Rust 掌握语言引擎与 AI 编排运行时。** Rust 子系统的工程硬约束另见 [`core/CLAUDE.md`](../../core/CLAUDE.md)。

- **Rust 层**（`core/`）：**全部 crate 不联网、不调系统 API**；热路径依赖白名单与 unsafe 限制覆盖所有 crate；`tokio` 不进任何 crate。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，Rust 层一行不改。
  - 库 crate：format / pinyin / dict / lm / engine / 分期 4 的 `learning`、`ai` 与 `ffi`。`cli` 与 `tools/` 是离线开发工具，同样不联网、不调系统 API，但文件 I/O 不受「只在加载与落盘入口」限制。
  - `ai`：编排运行时——Scheduler（debounce、取消、优先级、路由决策）、Generation、Intent 与 Context 状态、Edit Transaction 日志、PII 脱敏与隐私策略、`LanguageModelProvider` / `SpeechProvider` trait。不含任何模型实现，不含网络。
  - `ffi`：**唯一的 C ABI 边界**，cbindgen 导出；粗粒度（一次 `process(event)` 返回整帧；提供方结果 `deliver(generation, bytes)` 推回）、固定布局 struct、UTF-8 字节切片、opaque handle；词文本零拷贝从 mmap 基址直读（`TextRef::Static { word_id }`）。unsafe 只允许在 `format` 与 `ffi`。
- **Swift 层**（平台宿主，与 Rust 同属单仓库）：IMKit / UIKit / AppKit、生命周期、权限、UI、音频采集、Core ML、Apple Foundation Models、网络传输、StoreKit。Swift 实现 Provider 接口并经 FFI 回调；**Rust 不认识任何 Apple 类型**（不出现 `UITextDocumentProxy`、`IMKInputController` 之类）。
- 引擎单线程；`ai` 同为单线程状态机，异步只发生在 Swift 提供方内部，结果经 `deliver` 推回。宿主按值拿 `Frame`；按键处理永不 panic、永不返回错误。
- **时间由宿主注入**（2026-09-24 修订（分期 4））：Rust 层不读时钟、不起线程、不设定时器。引擎与学习层只认逻辑 tick（每次上屏加一）；落盘由宿主在看到 `Frame.persist_hint` 后调用唯一入口 `Engine::persist()`，停用与退出时必调。`ai` 的 Scheduler 需要毫秒级 debounce 时，由宿主把单调时间戳 `now_ms` 作为事件的一部分传入，Scheduler 是按注入时间推进的纯状态机，定时器由 Swift 持有。
- 数据两层：只读 mmap 静态基座（`seed.lx` / `base.lx`）+ 内存动态学习层防抖落盘 TSV；用户永不手动导入词库。

### 2.1 跨平台共享与 `platform-only`（2026-11-07）

- `core/` 的 Rust 引擎、词库与 C ABI 全平台共享；平台 UI、生命周期、资源装载、签名与特性适配必须留在各自 `platform-only` 边界，禁止混入共享 target。
- 词库独立构建分发，App 禁止内置基础 / 扩展 / 辅助码词库与配套词表；来源仍统一为 `core/data/out`。宿主首次启动只自动下载基础词库、官方 domain 及其依赖，其余词库（含全部辅助码表）由用户按需下载，存放于各平台配置根的 `dict/base`、`dict/extensions`、`dict/auxiliary`；键盘输入路径不得联网；Linux 由独立命令 `lingxi-dict` 下载，fcitx5 插件不联网；整体配置目录可备份迁移。执行细则见[跨平台边界](platform-boundary.md)、[独立分发设计](../superpowers/specs/2026-11-13-dictionary-distribution-design.md)与[辅助码与按需下载设计](../superpowers/specs/2026-12-22-auxiliary-code-tables-design.md)。

## 3. AI 铁律

### 2026-12-29 修订 · 拼音解码、补查与退回

按[独立解码设计](../superpowers/specs/2026-12-29-dictionary-accuracy-design.md)分阶段接入。L1 同步路径不等待推理，不重复跑完整解码，不增加诊断副本、锁、网络或文件 I/O。离线按来源去重，隔离训练、开发与封存集，分别核准词表、模型训练和权重分发许可。模型包独立可关闭，平台预先验证格式、兼容性、映射、摘要和资源上限，坏包保留上个合格版本，无合格运行时和模型则保留原路径。

候选增强获准时，Scheduler 可并行调度本地解码，无须等待 L1 缺词。平台推理只依赖引擎给出的有界合法音节路径、边界与方案，短前文可选，不依赖候选预览。自动和手动补查共用调度、请求身份与取消机制。Rust 校验完整覆盖、逐字读音、字符、长度、重复与选择身份。缺证明、截断、错音、迟到均丢弃，不混加不同模型原始分数。推理结果不得直接写入学习，明确选择按原来源和意图处理。

结果与令牌绑定会话、代次、前文版本、已选前缀、模式和配置版本。输入变化（含退格再输）、焦点变化、翻页、导航、选词、隐私或配置变化均撤销对应结果与令牌。平台网络通道遵守[目的地址与授权门禁](../governance/privacy-and-cloud.md)，本地服务不可用不得转云端。

1. **Generation**：每次输入状态变化递增 generation；所有 L2 / L3 结果带 generation，不等于当前值的一律丢弃、永不渲染。
2. **Scheduler 是唯一的 AI 调度点**：负责 debounce（Track B 约 50–150 ms、Track C 约 200–500 ms 或显式触发）、取消、优先级、模型路由。禁止「每次击键起一个 AI 任务」。
3. **候选、补充与置换三种对象**（2026-10-20 v2.0 修订）：L1 Candidate 按引擎顺序独占基础序列 `L1[0..n)`；L2.A 候选补充仅占首行末尾 1–2 替换槽位（`l2_replacement_slots`，默认 2），L2.B 风险约束首词置换置首位且原 L1 顺序与首项保留；**v2.0 撤销** 1018 spec 候选区上方独立联想区（`Tab` 回归逐个往后选词）；AI 仅返回 `promote` / `supplement` / `none` 结构化决策对象，决策落地由确定性本地校验器完成。候选稳定性、星标规范、上下文冻结、撤销路径与代码校验清单详情见键盘规范 §2.2 + §2.3 + §2.4 + §2.5 + §8.3。
4. **Edit Transaction**：纠错与改写只回退本输入法产生的文本段，校验 generation 与光标后写回；禁止读整篇文档做 diff 重写。
5. **Provider 抽象**：业务层只认 `LanguageModelProvider` 与 `SpeechProvider`；不写死 Apple FM，不依赖任何模型版本；Apple 系统模型随 OS 变化，prompt 带回归测试。
6. **模型路由**：L2（A 候选词补充 + B 首选词置换）、L3 自动错别字纠正、L4 剪贴板一键回复都使用统一 `provider` 设置；`provider = local` 时留在设备内，`provider = cloud` 时共同通过安全输入、脱敏、授权、endpoint 与 generation 门禁。L3 另要求独立 `l3_auto_consent`，不得由旧配置迁移；L4 另要求独立的剪贴板读取授权与聊天记忆授权。新配置缺失/未知 provider 按 fail-closed 为 Local，`l2_enabled` 缺失为 false；用户显式开启 L2 后才允许云端请求。快速连续输入仍由 Scheduler 防抖且不阻塞 L1。
7. **退化**：iOS 关闭 Full Access 或任何平台断网时，至少仍是完整的 L1 输入法；端侧 L2 / L3 可用则照常。
8. **Intent Bus**：键盘、语音、剪贴板统一为 Intent 的输入源，路由到 Text Entry / Rewrite / Action；AI 功能不做成按钮集合。`/润色` 类快捷指令保留为显式意图入口之一。
9. **云端授权与发送门**（2026-12-29 修订）：`provider = cloud` 的许可绑定用户明确确认的规范化目的地址（协议、主机、端口、服务路径与查询参数）、用途和精确字段范围。远程须 HTTPS，仅本机回环允许 HTTP。沿用既有 consent 文件，L2 的 `fieldScope = "cloud-l2-v1:composition.keys,composition.candidates,context"` 不授权其他用途。独立 MainActor `CloudGatekeeper` 守住发送门，共享 Provider/dispatcher 的唯一 cloud slot。Cloud Endpoint/Model/Key 保存前先关闭 admission 并物理取消在途请求，`config.json` 与偏好全部成功后才推进配置/能力 revision 并重建运行快照。部分失败保持 gate 关闭与 L1 可用。目的地址变化立即撤销旧授权，禁止自动转发旧密钥。地址、用途或字段范围改变，或升级时无法证明授权仍匹配，须重新授权。保存配置不自动授权。

## 4. 原生体验

- **复刻对象**（2026-09-21 确认）：macOS 系统自带「简体拼音」的**候选窗、内联 preedit、快捷键**；iOS 复刻系统键盘的布局、触控与气泡。
- **方法**：截图叠加半透明像素比对（`screenshot/` 有 iPhone / iPad 原生键盘参考图），手工调到肉眼不可分。
- **不用系统 UI 控件堆叠，不引第三方 UI 库**；iOS 键盘是一块画布 + 轻量 `struct` 按键 + 自管触控路由 + 二级热区补偿 + `CAShapeLayer` 气泡对象池。
- **AI 动态热区**：底层预测放大高概率按键的感知热区，视觉保持克制。
- **iOS 扩展内存上限**因设备而异，苹果无固定承诺；以真机 `phys_footprint` 控峰值，iOS 子项目的 jetsam spike 给出本项目自己的预算。

## 5. 语音路由

2027-01-02 修订。macOS [三档语音设计](../superpowers/specs/2027-01-02-macos-voice-tier-routing-design.md)取代旧 Whisper 设想。每次由 VoicePipeline 选择提供方。VoiceHost 复用单一采音和输出，Rust 只处理会话、期限、调度、文字和发布判定。macOS 运行时只请求麦克风权限。iOS 的方案不代表已接入 macOS 三档。

| 端 | 方案 | 理由 |
|---|---|---|
| macOS | Swift 采音。SpeechAnalyzer 选择 SpeechTranscriber 或 DictationTranscriber，本地小模型走独立助手，云端通过本机检查后整段转录 | 仅小模型隔离进程，系统与小模型可独立润色，云端直接采用服务终稿 |
| iOS 键盘扩展 | 无麦克风权限：系统听写按钮 → 文本变化检测 → AI 精炼（Track C） | Apple 明确限制，且 HIG 不建议重复系统听写 |
| iOS 主 App | 规划为独立语音体验 | 主 App 无扩展限制 |
| 云端语音 | 只是 `SpeechProvider` 的一种实现，由 Swift 传输；扩展端不录音、不编码 | 与 Rust / Swift 边界一致 |

作废：Rust 内集成端侧识别、iOS 键盘扩展内借用系统识别器、iOS Pro 扩展端 VAD + 音频编码上云。
