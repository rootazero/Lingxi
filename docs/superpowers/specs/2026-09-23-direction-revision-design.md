# 灵犀方向修订设计（2026-09-23）

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：其中与旧 AI 方向、L2 重排、独立续写/Continuation、或「L3 仅手动触发」有关的产品决策，整体由 1018 spec 覆盖。
> - **继续有效**：三层三轨、Intent Bus、产品边界、隐私与输入法职责记录中与 1018 spec 不冲突的部分。
> - 本文作为 2026-09-23 历史实施记录保留；不得据其旧 AI 方向继续扩展实现。

> 2026-10-06 迁移说明：本文件保留当时实施记录，旧仓库名、机器路径和 Open Core 表述仅解释历史，不是当前操作入口。当前治理见 `CLAUDE.md` 与 `2026-10-06-monorepo-unification-design.md`；当前 Rust 路径为 `core/`。

- 日期：2026-09-23
- 状态：设计已逐节确认（brainstorm 四项决定 + A–G 七节）；2026-09-23 已实施（私有仓库 e464fa0、803eb3b、b86b34a；公开仓库 15915dd、8ff9919；记忆已更新），偏差见 §11
- 范围：私有仓库文档、公开仓库 `lingxi-core` 的 `CLAUDE.md` 与引擎 spec 的少量修订、持久记忆。**不含任何代码改动。**
- 输入文档：`docs/research/架构定位.md`（Rust/Swift 分工与 FFI）、`docs/research/AI定位.md`（三层三轨、Intent Bus、语音约束）——实施时从仓库根目录移入
- 上游：`CLAUDE.md`（项目宪法，本 spec 的修订对象）、`Lingxi_Architecture_Notes.md`、`docs/superpowers/specs/2026-09-19-core-engine-design.md`

## 1. 背景与目标

2026-09-21 的宪法把灵犀定位为「AI 为基底的输入法」：排序、预测、纠错、语音识别的主路径都是 AI，AI 与语音作为 Rust 子项目先于任何宿主。两份新的定位分析（架构定位、AI 定位）指出其中四处站不住：

1. AI 直接生成中文不是输入法的正确问题；正确问题是受拼音约束的解码 `P(text | phonetic, context, user)`，AI 的介入点是候选排序、续写与意图，不是候选生成。
2. UniFFI 的自动对象映射与「AI crate 自己联网」都会把边界做宽；输入法需要极窄、粗粒度、固定布局的 C ABI，网络与 Apple 框架留在 Swift。
3. iOS 键盘扩展没有麦克风权限，「扩展端 VAD + Opus 上云」路线不成立；iOS 只能走系统听写 + AI 精炼。
4. 苹果没有承诺过固定的扩展内存上限，「50MB」不应写进架构。

目标：把宪法、架构笔记、引擎 spec 的相关条款改到与四项决定一致，重排子项目顺序，记录决定与理由；已合入的引擎代码一行不动。

## 2. 四项决定（brainstorm 定案）

| # | 分岔 | 决定 | 理由 | 放弃的选项与代价 |
|---|---|---|---|---|
| D1 | AI 编排运行时与网络栈归属 | **Rust 编排、Swift 传输**：Scheduler、Generation、Intent 与 Context 状态、Edit Transaction、脱敏与隐私策略、模型路由决策做成 `lingxi-core` 的公开 crate；模型实现与网络传输由 Swift 闭源实现 Provider 接口经 FFI 回调 | 隐私逻辑可审计；整个 `lingxi-core` 保持不联网，宪法不用给 AI crate 开例外；云端协议私有，套壳更难 | Rust 全包含联网：协议公开、扩展里多一套异步运行时；Swift 全包 AI：AI 逻辑无法离线 CLI 评测，与「AI 是 Rust 子项目」相悖 |
| D2 | FFI 机制 | **手写 C ABI 单一边界**（cbindgen）：粗粒度 `process(event) → Frame`、固定布局 struct、UTF-8 切片、opaque handle；提供方异步结果用 `deliver(generation, bytes)` 推回 | 一种机制、边界最窄、与 Generation 机制天然匹配；`TextRef::Static { word_id }` 零拷贝本就假设裸指针 | UniFFI 混合：两套机制并存、codegen 进构建、异步 foreign trait 带运行时进边界；全 UniFFI：热路径有拷贝 |
| D3 | 语音 | **识别是平台提供方，Rust 只管文本侧**：音频采集与 ASR 走 `SpeechProvider`；Rust 拥有语音会话状态机、部分结果的 Generation、听写文本 → 意图 → 表达的精炼流水线与上屏事务 | 与 D1 同一原则；iOS 扩展无麦克风，识别必然在平台侧；macOS 用 Core ML / 系统识别比 Rust 侧对接 Neural Engine 直接 | Rust 自研 ASR：ML 依赖与模型文件进 Rust 层、两套识别路径；整体后置：语音在实施顺序上形同附属 |
| D4 | 子项目顺序 | **学习 → C ABI + macOS 薄宿主 → AI 运行时 → 性能收口 → macOS 语音 → iOS** | D1–D3 之后模型与识别提供方都在 Swift，AI 层无法脱离宿主端到端验证；引擎从未在真实宿主里跑过，C ABI 形状需要真消费者来定；AI 定位要求确定性引擎单独完整 | AI 先于宿主：Provider 接口在没碰过 Apple FM 真实 API 前定下，返工风险高；宿主先于学习：无用户词的输入法日常体验差，落盘路径要回头改 FFI |

D4 推翻 2026-09-21 的「AI + 语音先于任何宿主」；2026-09-21 的其余定案（定位为 AI 输入法、macOS 第一宿主、英文名只有 lingxi、两仓库结构）不变。

### 2.1 参考项目分工（2026-09-23 用户补充）

| 层 | 参考 | 许可 | 学什么 | 边界 |
|---|---|---|---|---|
| L1 传统语言引擎 | `/Volumes/TBU/Github/librime` | BSD-3 | schema 与 translator、拼写可信度、简拼剪枝、邻键纠错、词补全、n-best、用户词排序规则 | 只学设计，不封装、不复制 |
| L2 / L3 AI 引擎 | `/Volumes/TBU/Github/qingjian` | GPL-3.0-or-later | `qingjian-neural`：字级 Transformer 对「光标前文 + 候选文本」按字累加 log 概率给整句路径重打分（即 `SentenceScorer` 的参考实现）、单文件模型容器；`qingjian-predict`：云联想独立线程、请求带序号、防抖窗口只发最后一个、Core 丢弃过期结果（即 Generation 机制的先例）、释义兜底攒批；`qingjian-core` 的 `Predictor` / `GlossFiller` 接缝（即 Provider 抽象的先例） | 只学设计，不依赖、不复制代码 |

对 D1 的一处影响：qingjian 的神经推理在 Rust 内（candle，可选 Metal）。灵犀的 Rust 层不调系统 API，所以端侧 SLM 若放 Rust 只能是纯 CPU 计算的独立 crate 实现 `LanguageModelProvider`，否则走 Swift Core ML 提供方；二者取舍在 `lingxi-ai` spec 里定，本 spec 不定。

## 3. 宪法修订（`CLAUDE.md`）

保留现有章节编号与结构；修改处不逐句标注日期，改在文件头加一行「2026-09-23 按 `docs/superpowers/specs/2026-09-23-direction-revision-design.md` 修订 §1、§2、§5、§6、§7、§8、§9、§11，新增 §6a」。以下给出每节的目标内容；措辞可微调，条款不可增删。

### 3.1 §1 定位（重写）

标题改为「定位：意图感知输入系统（2026-09-23 修订）」。要点：

- 灵犀是**意图感知输入系统**（Intent-Aware Input System），不是「加了 AI 的输入法」，也不是「AI 取代输入法」。引擎负责「我输入了什么」，AI 负责「我想表达什么」。**AI 不取代输入引擎，而是编排输入引擎。**
- 断网、关闭 Full Access、AI 任何一层失败，灵犀都仍是一个完整可用的本地输入法，而不是失效的 AI 外壳。
- 三层（铁律）：
  - **L1 确定性输入引擎**（Rust）：拼音 / 双拼解析、切分、词库、候选生成、编辑、上屏、学习。永不依赖 AI。就是现有 `lingxi-engine` 及其依赖。
  - **L2 本地预测 AI**：对 L1 的输出做上下文重排与续写（落点：`SentenceScorer` 接缝与 `Continuation` 对象）。失败直接丢弃。
  - **L3 生成式 AI / Agent**：用户显式意图——改写、纠错、翻译、回复、语音精炼、Agent 操作。
- 三轨延迟预算（铁律）：
  - **Track A 实时**：≤ 一个输入周期，引擎单键 p99 ≤ 5ms（spec §4），完全本地、同步。**AI 永不进入 Track A 的同步路径。**
  - **Track B 预测**：几十到几百毫秒，异步；结果过期即弃。
  - **Track C 生成**：只由用户显式触发；允许 0.5–2s 以上。
- 为什么重做中文输入法：rime / qingjian / 二者皆无语音——三段保留原文。
- 五条方向修订为：
  1. 算法参考 rime（原文不变）。
  2. **AI 编排引擎**：统计引擎是离线毫秒级的地板且永远可用；AI 的介入点是候选排序、续写、意图理解与表达，**不是候选生成**——`P(text | phonetic, context, user)` 中 phonetic 由引擎约束，AI 给出 `P(candidate | context)`。
  3. **语音是一等输入源**：与键盘、剪贴板同为 Intent 的三个输入源；识别本身由平台提供方完成，Rust 负责听写文本之后的意图与表达。
  4. 苹果平台先行，macOS 是第一个宿主（原文不变）。
  5. **跨端统一的边界**：品牌、视觉语言、配置、数据模型、Rust 核心统一；macOS IMK 与 iOS 键盘扩展是两个独立的平台适配器，不共享 UI 与事件层。禁止像 rime 那样按平台分叉成不同产品。
- 「AI 为基底」的直接约束一段改为「三层的直接约束」：
  - AI 编排运行时与语音文本侧是 Rust 层子项目（`lingxi-ai`，公开，不联网），模型与识别的实现是 Swift 提供方（§6）。
  - `SentenceScorer` 与 `Learner` 接缝（引擎 spec §5.3、§8.1）是 L2 的落点，任何重构不得抹掉。
  - 「按键级下一字概率」（引擎 spec §2 v2 候选）是 AI 动态热区的数据源，属战略项。
  - 设计任何新接口先问三件事：**AI 关闭时它是否仍完整可用？AI 结果是否带 generation？它属于哪一轨？**
  - `lingxi-ai` 的具体设计（Scheduler、Intent 数据结构、Provider 接口、端侧模型选型）尚无 spec，先 brainstorm 再立 spec，不在代码里先斩后奏。

### 3.2 §2 商业与平台（增一条）

- 增：买断版端侧 L2/L3 首选 Apple Foundation Models（macOS 26 / iOS 26+），经 `LanguageModelProvider` 抽象接入；不支持的设备退化为 L1。最低系统仍是 iOS 16+ / 对应 macOS，AI 能力按设备可用性分层，不因 AI 提高最低系统。

### 3.3 §3 仓库结构（增两处）

- 目录树加 `Lingxi/docs/`：`superpowers/{specs,plans}/`（私有子项目 spec 与计划）、`decisions/`（方向决定记录）、`research/`（外部分析文档）。
- Swift 宿主目录仍未定，候选 `apple/`。

### 3.3a §4 许可红线（改一处）

- qingjian 行的「允许」列扩为「学设计：crate 分层、词图、个人 n-gram、评测方法；**AI 引擎设计**（字级 LM 重打分、云联想序号与防抖、`Predictor` 接缝）」；「禁止」列不变。librime 行的「允许」列补「拼写可信度、纠错、补全、n-best、用户词排序」，与引擎 spec §14 对齐。

### 3.4 §5 隐私红线（增一条）

- 上下文引擎的历史、用户画像、事务日志只在设备；上下文提取只由 `lingxi-ai` 的 Scheduler 进行，出设备前经脱敏。剪贴板条款不变（已与 AI 定位 §九一致）。

### 3.5 §6 边界（重写）

标题改为「6. Rust / Swift 边界（铁律，细则在 `lingxi-core/CLAUDE.md`）」。口号：**Swift 掌握平台，Rust 掌握语言引擎与 AI 编排运行时。**

- Rust 层（`lingxi-core`，全部公开）：**全部 crate 不联网、不调系统 API**，热路径依赖白名单与 unsafe 限制扩展到所有 crate；`tokio` 不进任何 crate。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，Rust 层一行不改。
  - 引擎 crate（现有六个 + 分期 4 的 `lingxi-learning`）。
  - `lingxi-ai`（规划中）：编排运行时——Scheduler（debounce、取消、优先级、路由决策）、Generation、Intent 与 Context 状态、Edit Transaction 日志、PII 脱敏与隐私策略、`LanguageModelProvider` / `SpeechProvider` trait。不含任何模型实现，不含网络。
  - `lingxi-ffi`（规划中）：**唯一的 C ABI 边界**，cbindgen 导出；粗粒度（一次 `process(event)` 返回整帧；提供方结果 `deliver(generation, bytes)` 推回）、固定布局 struct、UTF-8 字节切片、opaque handle；词文本零拷贝从 mmap 基址直读（`TextRef::Static { word_id }`）。unsafe 只允许在 `lingxi-format` 与 `lingxi-ffi`。
- Swift 层（私有，闭源）：IMKit / UIKit / AppKit、生命周期、权限、UI、音频采集、Core ML、Apple Foundation Models、网络传输、StoreKit、Keychain。Swift 实现 Provider 接口并经 FFI 回调；**Rust 不认识任何 Apple 类型**（不出现 `UITextDocumentProxy`、`IMKInputController` 之类）。
- 引擎单线程；`lingxi-ai` 同为单线程状态机，异步只发生在 Swift 提供方内部，结果经 `deliver` 推回。宿主按值拿 `Frame`；按键处理永不 panic、永不返回错误。
- 数据两层（不变）：只读 mmap 静态基座 + 内存动态学习层防抖落盘 TSV；用户永不手动导入词库。
- 删除：UniFFI 相关全部条款。

### 3.6 新增 §6a AI 铁律（八条）

1. **Generation**：每次输入状态变化递增 generation；所有 L2 / L3 结果带 generation，不等于当前值的一律丢弃、永不渲染。
2. **Scheduler 是唯一的 AI 调度点**：负责 debounce（Track B 约 50–150ms、Track C 约 200–500ms 或显式触发）、取消、优先级、模型路由。禁止「每次击键起一个 AI 任务」。
3. **Candidate 与 Continuation 是两种对象**：Continuation 不进候选列表，UI 上有独立区域与明显的 AI 标识；空格永不接受 Continuation。
4. **Edit Transaction**：纠错与改写只回退本输入法产生的文本段，校验 generation 与光标后写回；禁止读整篇文档做 diff 重写。
5. **Provider 抽象**：业务层只认 `LanguageModelProvider` 与 `SpeechProvider`；不写死 Apple FM，不依赖任何模型版本；Apple 系统模型随 OS 变化，prompt 带回归测试。
6. **模型路由**：普通输入与续写走本地；改写、纠错、翻译、回复、语音精炼、Agent 只在用户显式触发后才可上云；快速连续输入不调云端。
7. **退化**：iOS 关闭 Full Access 或任何平台断网时，至少仍是完整的 L1 输入法；端侧 L2 / L3 可用则照常。
8. **Intent Bus**：键盘、语音、剪贴板统一为 Intent 的输入源，路由到 Text Entry / Rewrite / Action；AI 功能不做成按钮集合。`/润色` 类快捷指令保留为显式意图入口之一。

### 3.7 §7 原生体验（改一处）

- 删「50MB」：改为「iOS 扩展内存上限因设备而异，苹果无固定承诺；以真机 `phys_footprint` 控峰值，iOS 子项目的 jetsam spike 给出本项目自己的预算」。其余不变。

### 3.8 §8 语音路由（重写）

| 端 | 方案 | 理由 |
|---|---|---|
| macOS | Lingxi Voice 完整体验：Swift 采音 + `SpeechProvider`（Core ML whisper 或系统识别）→ Rust 精炼流水线（听写文本 → 意图 → 表达） | 无扩展沙盒限制，是完整 AI 语音的实验场 |
| iOS 键盘扩展 | 无麦克风权限：系统听写按钮 → 文本变化检测 → AI 精炼（Track C） | Apple 明确限制，且 HIG 不建议重复系统听写 |
| iOS 主 App | 同 macOS 完整体验 | 主 App 无扩展限制 |
| 云端语音 | 只是 `SpeechProvider` 的一种实现，由 Swift 传输；扩展端不录音、不编码 | 与 D1 一致 |

作废：whisper.cpp 端侧集成于 Rust、iOS 免费版 SFSpeechRecognizer、iOS Pro 扩展端 VAD + Opus 上云。

### 3.9 §9 子项目顺序（重写）

```
1. 引擎分期 4：学习与落盘（lingxi-learning、Learner）
   写 spec 时先裁决停放项：§7.3 整句按 exact_keys 分层缺陷、补全进不了首页、librime 两条排序规则
2. lingxi-ffi + macOS 薄宿主（只接 Track A）
   交付：能日常使用、像素级复刻系统简体拼音候选窗 / 内联 preedit / 快捷键的离线输入法
   spec：公开 ffi spec（lingxi-core）+ 私有宿主 spec（本仓库）
3. lingxi-ai 编排运行时 + macOS 第一个 Provider（Apple Foundation Models）
   交付：Track B 重排（SentenceScorer）、Continuation、Track C 改写 / 纠错（Edit Transaction）
   spec：公开 lingxi-ai spec + 私有 provider spec
4. 引擎分期 5 性能收口（SpanCache、bench、λ / backoff 调参）；可与 3 穿插；真机数字回填引擎 spec §4
5. macOS 语音：SpeechProvider + 精炼流水线
6. iOS：键盘扩展（内存 spike、听写 + 精炼）、主 App
```

- 2026-09-21 的「AI + 语音先于任何宿主」作废，理由见本 spec §2 D4。
- 每个子项目各自 brainstorm 立 spec；不跨子项目偷跑。

### 3.10 §11 文档地图（增行）

| 文件 | 内容 |
|---|---|
| `docs/superpowers/specs/2026-09-23-direction-revision-design.md` | 本次方向修订 |
| `docs/decisions/2026-09-23-direction-revision.md` | 四项决定与理由（短版） |
| `docs/research/架构定位.md` | Rust / Swift 分工与 FFI 的外部分析 |
| `docs/research/AI定位.md` | 三层三轨、Intent Bus、语音约束的外部分析 |

## 4. 架构笔记修订（`Lingxi_Architecture_Notes.md`）

文件头加修订记录行。逐节：

- §一：不变。
- §二：首句「在 iOS 输入法 50MB 内存沙盒限制下」改为「iOS 扩展内存上限因设备而异且苹果无固定承诺，以真机 profiling 控峰值；在此约束下……」。
- §三：标题改「高性能双层词库与 C ABI 桥接」。「UniFFI 混合通信策略」一条替换为「单一 C ABI 边界」：cbindgen 导出、粗粒度、固定布局、opaque handle、`deliver(generation, bytes)`；「Zero-Copy 热路径」保留；「动态增量层」中 `DashMap` / SQLite 措辞改为引擎 spec 已定的「引擎单线程；落盘线程收不可变快照；TSV 原子写」。
- §四：标题改「AI 编排与隐私合规架构」。开头加三层三轨与 Intent Bus 摘要（各一段），并注明「Rust 编排、Swift 传输」；「零弹窗上下文回复」「快捷指令模式」「数据隔离与零知识计费」三条保留，快捷指令条注明「是显式意图入口之一，不是按钮集合」。
- §五：整节替换为本 spec §3.8 的四行表与作废清单。
- §六：不变。

## 5. 公开仓库 `lingxi-core` 修订

### 5.1 `lingxi-core/CLAUDE.md`

- 硬约束第一条改为「**全部** crate（引擎、以及规划中的 lingxi-ai / lingxi-ffi）不调用系统 API、不联网」；unsafe 条加「与 lingxi-ffi」；tokio 条加「不进任何 crate」。
- 架构概览的 crate 图末尾加两行（标「规划中」）：`lingxi-ai`（编排运行时，依赖 engine）、`lingxi-ffi`（C ABI，依赖 engine 与 ai）。
- 顶部「计划」行加：「子项目顺序（2026-09-23 修订）：分期 4 → ffi + macOS 薄宿主 → lingxi-ai → 分期 5 → 语音 → iOS；见父目录 `../CLAUDE.md` §9」。
- 不写任何私有信息（商业、Swift 细节）。

### 5.2 引擎 spec `2026-09-19-core-engine-design.md`

标「2026-09-23 修订（方向）」：

- 状态行追加本次修订记录。
- §1 首段：「AI 中文输入法——键盘与语音都以 AI 为基底」改为「意图感知输入系统——本引擎是 L1 确定性层，AI 编排引擎而不取代引擎」。
- §2「v1 不包含」加一行：「Continuation（AI 续写）对象与 AI 调度属 `lingxi-ai`，不属引擎；引擎只暴露 `SentenceScorer` 接缝」。
- §3 子项目顺序行改为 D4 的顺序。
- §5.3 crate 图末尾加 `lingxi-ai`、`lingxi-ffi` 两行（规划中，各自另立 spec）。
- §13 加一条：「`SentenceScorer` 的调用是否放在 Track A 同步路径内——不放；L2 重排结果经 generation 异步回填，接缝签名在 lingxi-ai spec 定」。
- §5.2 三条硬约束与 `lingxi-core/CLAUDE.md` 同步：全部库 crate 不调系统 API、不联网；unsafe 只在 `lingxi-format` 与 `lingxi-ffi`；`tokio` 不进任何 crate。
- 首段第 6 行（子项目清单）与 §5.3 `SentenceScorer` 说明、§7.2 输出说明改为：`SentenceScorer` 接缝签名在 lingxi-ai spec 定，分期 4 只定义 `Learner`。

不改代码、不改 §4 门槛、不改附录。

## 6. 新文档与文件移动

- 新建 `docs/decisions/2026-09-23-direction-revision.md`：本 spec §2 的表 + 一句「详见 spec」。决定记录只追加不改写。
- `git mv 架构定位.md AI定位.md → docs/research/`。
- 本 spec 落在 `docs/superpowers/specs/`；将来私有计划落 `docs/superpowers/plans/`。

## 7. 持久记忆

- `project-lingxi-ime-decisions.md`：子项目顺序行更新为 D4；加 D1–D3 一句话各一条；标日期。
- `project-lingxi-plan1-status.md`：「How to apply」加「分期 4 spec 先裁决三项停放项」（已有内容不动）。
- `MEMORY.md` 索引行同步。

## 8. 不做的事

- 不改任何 Rust 代码、测试、数据、评测。
- 不写 `lingxi-ai`、`lingxi-ffi`、macOS 宿主、语音的 spec；各自另 brainstorm。
- 不定端侧 SLM 选型、Intent 数据结构、Provider 接口签名、C ABI 函数清单。
- 不改许可红线的禁止项（§4 只扩「允许」列的学习范围）、命名铁律、两仓库结构。
- 不改最低系统版本。

## 9. 验收（实施后自检）

1. `CLAUDE.md` 与 `Lingxi_Architecture_Notes.md` 全文 grep：`UniFFI`、`50MB`、`whisper.cpp`、`SFSpeechRecognizer`、`Opus`、`DashMap`、`主路径是 AI` 零命中；`lingxi-core/` 内 grep `UniFFI` 零命中（`docs/eval/`、`docs/data/` 除外，若有则记录不改）。
2. 宪法 §1、§6、§6a、§8、§9 与本 spec §3 逐条对应，无增删。
3. 引擎 spec 状态行含「2026-09-23 修订（方向）」；`lingxi-core` 的 `cargo test --workspace` 不受影响（未动代码，只做一次确认）。
4. 私有仓库：基线已提交 ef81e0a，修订按计划任务分若干 `docs:` 提交；公开仓库一个 `docs:` 提交，message 不含私有信息。
5. 记忆文件更新，`MEMORY.md` 索引一致。

## 10. 风险

- Apple Foundation Models 的可用性与 API 形状随 OS 变化；本 spec 只把它列为首选提供方，不承诺行为，Provider 抽象是缓冲。
- 「Rust 编排、Swift 传输」意味着传输层不在开源审计范围内；Open Core 的隐私自证靠 Rust 侧的脱敏与策略代码，需在 `lingxi-ai` spec 里把「什么数据能出 FFI」写成可测试的规则。
- 手写 C ABI 没有代码生成兜底，内存所有权约定要在 `lingxi-ffi` spec 里逐函数写明；这是 D2 的已知代价。
- D4 把 AI 可见成果推后到第 3 步；若 macOS 薄宿主拖长，AI 层验证随之推迟。缓冲：第 2 步只接 Track A，范围硬限。

## 11. 实施偏差记录（2026-09-23）

实施计划（`../plans/2026-09-23-direction-revision.md`）携带的全文在下列各处超出 §3 / §4 的字面授权；总验收与终审逐条核对后裁定保留或已修，理由如下。它们都是 D1–D4 的必然后果，不是新增条款。

| # | 位置 | 偏差 | 裁定 |
|---|---|---|---|
| 1 | `CLAUDE.md` §2 三档 | 买断版「端侧语音」改为「端侧 AI」，§3.2 只写了「增一条」 | 保留：D3 之后识别归平台提供方，买断版的端侧能力是 Apple FM 等端侧 AI，「端侧语音」已不准确 |
| 2 | `CLAUDE.md` §10 | 私有 spec 路径改为 `docs/superpowers/{specs,plans}/`、加 `docs/decisions/`、「在 worktree 里做」限定为代码改动；§3 无 §10 小节 | 保留：§3.3 新建 `docs/` 目录树的必然后果；文件头修订清单已列 §10 |
| 3 | `CLAUDE.md` §1 | 「`SentenceScorer` 与 `Learner` 接缝是 L2 与个性化的落点」多了「与个性化」 | 保留：`Learner` 即个性化，属措辞微调 |
| 4 | `CLAUDE.md` §9 | 代码块首行多一句「引擎分期 0–3.5 已合入 main」 | 保留：现状说明，不是条款 |
| 5 | `Lingxi_Architecture_Notes.md` §五 | 用条目而非 §3.8 的四行表 | 保留：笔记全文为条目体，内容与 §3.8 逐行一致 |
| 6 | `Lingxi_Architecture_Notes.md` §一 | 「网络通信」改「AI 编排」，买断版加「端侧 AI」；§4 写「§一：不变」 | 保留：D1 之后 Rust 核心不含网络；与宪法 §2 一致 |
| 7 | `Lingxi_Architecture_Notes.md` §四 | 删去原引言「将输入工具升维为系统级知识接口（无缝接入外部后端情报 / 知识库）」 | 保留：原句含已退役代号，违反宪法 §3 命名铁律；「知识代理」仍在宪法 §2 Pro 档 |
| 8 | `CLAUDE.md` §8 作废清单 | 三项作废措辞改写以通过 grep 门禁 | 保留：语义不变 |
| 9 | 终审修补（本轮） | I1–I8、M1–M3、M6 的文本修正，见台账 | 已修 |
