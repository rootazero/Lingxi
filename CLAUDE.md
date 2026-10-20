# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# 灵犀（Lingxi）项目宪法

本文件覆盖 Lingxi 单仓库及其全部子目录，包括 Rust workspace `core/`（Rust 专用规则、命令与架构概览见 `core/CLAUDE.md`）。当前整体私有，成熟后整体公开；目录是子系统边界，不是开源边界。本文件定「为什么做、做什么、什么不能做」；`core/CLAUDE.md` 定「引擎怎么做」。两者冲突以本文件为准，但本文件不放松引擎的任何技术硬约束。

2026-09-23 按 `docs/superpowers/specs/2026-09-23-direction-revision-design.md` 修订 §1、§2、§3、§4、§5、§6、§7、§8、§9、§10、§11，新增 §6a；依据是 `docs/research/` 下两份定位分析与 `docs/decisions/2026-09-23-direction-revision.md` 的四项决定。

2026-09-24 分期 4 设计定案：§6 新增「时间由宿主注入」条款，停放项 P3 按 `docs/decisions/2026-09-24-parked-for-later-specs.md` 裁决。

2026-10-06 修订（单仓库迁移与命名收口）：按 `docs/superpowers/specs/2026-10-06-monorepo-unification-design.md` 统一仓库、`core/` 路径与短 crate / Python 模块名；当前子文件名与内部工程目录去除重复产品前缀，根产品文档与仓库名保留。取代旧 Open Core 目录边界，不改变算法、API、许可或隐私红线。
2026-10-15 修订（已被 2026-10-18 行为修订覆盖）：历史记录曾写 L2 暂以云端 Provider 为默认、本地/云端由用户设置切换；L1 即时显示、AI 异步和隐私门禁原则保留。当前 provider 缺失/未知/读取失败按 1018 spec §15 fail-closed 为 Local，`l2_enabled` 缺失为 false；用户显式开启 L2 后才按当前设置选择 Local/cloud/Cloud。旧 design/plan 的 rank/reorder 与独立 Continuation 语义整体失效。

2026-10-18 修订（L1/L2/L3 行为修订，唯一当前事实源）：按已批准的 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（以下简称「1018 spec」）同步 §1 三层定义、§5 隐私窄例外与 §6a：**L2 不再重排 L1 候选**，只把经当前输入拼音一致性证明登记的 1–2 个词汇候选放入首行末尾替换槽位（`l2_replacement_slots`，默认 2，可为 1）；原「独立续写窗口」改为候选区上方的**独立联想区**，最多 3 条、只有 Tab 接受第一条；**L3 从「仅用户显式触发」改为句界后对 Lingxi 自产句的自动错别字纠正**（1–2 处单字替换，`correction_kind = "typo_only"`），受独立 `l3_auto_consent`、macOS probe/readback 平台能力、隐私门与 `ai_master_enabled` 约束，iOS 键盘扩展 v1 固定关闭。旧 L2 rank/reorder、`SentenceScorer` 作为重排入口、独立 Continuation、以及「L3 仅手动触发」语义一律由 1018 spec 覆盖；旧 plan 不得按 rank/reorder/Continuation 步骤执行。所有旧文档的同步与失效标记见 1018 spec §16。

交流、文档、注释用中文；标识符、命令、提交类型用英文。

## 1. 定位：意图感知输入系统（2026-09-23 修订）

灵犀是**意图感知输入系统**（Intent-Aware Input System），不是「加了 AI 的输入法」，也不是「AI 取代输入法」。引擎负责「我输入了什么」，AI 负责「我想表达什么」。**AI 不取代输入引擎，而是编排输入引擎。**

断网、关闭 Full Access、AI 任何一层失败，灵犀都仍是一个完整可用的本地输入法，而不是失效的 AI 外壳。

三层（铁律）：
- **L1 确定性输入引擎**（Rust）：拼音 / 双拼解析、切分、词库、候选生成、编辑、上屏、学习。永不依赖 AI。即现有 `engine` 及其依赖。
- **L2 预测 AI**：在 L1 候选已即时显示后异步工作，**不重排 L1**：只把经当前输入拼音一致性证明（key proof）登记的 1–2 个词汇候选放入首行末尾替换槽位，并在候选区上方显示独立联想区；新配置中 `l2_enabled` 缺失为 false，provider 缺失/未知/读取失败按 1018 spec §15 fail-closed 为 Local；用户显式开启 L2 后由设置选择 Local/cloud/Cloud；失败直接丢弃并回退 L1。
- **L3 生成式 AI / Agent**：改写、翻译、回复、语音精炼、Agent 操作由用户显式意图触发；**句界自动错别字纠正**是 L3 唯一的自动入口，仅针对 Lingxi 自产账本中的完整句子，单独受 `l3_auto_consent`、平台 probe/readback 能力、隐私门与 `ai_master_enabled` 约束。（2026-10-18 修订：原写「用户显式意图——改写、纠错、翻译、回复、语音精炼、Agent 操作」，即「L3 仅显式触发」；该语义已被 1018 spec 覆盖，见 §11、§16。）

三轨延迟预算（铁律）：
- **Track A 实时**：≤ 一个输入周期，引擎单键 p99 ≤ 5ms（引擎 spec §4），完全本地、同步。**AI 永不进入 Track A 的同步路径。**
- **Track B 预测**：几十到几百毫秒，异步；结果过期即弃。
- **Track C 生成**：由用户显式意图触发，或由句界自动错别字纠正触发（2026-10-18 修订：原写「只由用户显式触发」）；允许 0.5–2s 以上。自动路径按 1018 spec §14 使用 300ms debounce + 8000ms provider = 8300ms 硬上限，单次派发、不重试。

为什么重做中文输入法：
- rime：算法与架构极强且成熟，但体验割裂——各桌面各自分支（Windows 小狼毫、macOS 鼠须管），无手机端，无 AI。
- qingjian：有 AI，算法偏弱。
- 二者都没有语音输入，而语音将是输入法最主流的输入方式。

因此五条方向，每一条都是后续 spec 的验收视角：
1. **算法参考 rime**：词级 bigram + 束搜索 Viterbi、音节 DAG、mmap 词库——只学设计，不封装 librime，不复制代码（许可见 §4）。
2. **AI 编排引擎**：统计引擎是离线毫秒级的地板，永远可用；AI 的介入点是候选区末尾的少量词汇补充、联想区、句界错别字纠正、意图理解与表达，**不是自由候选生成，也不重排 L1**（2026-10-18 修订：原写「候选排序、受键入约束的纠错候选、续写」——重排与独立续写已废止）；`P(text | phonetic, context, user)` 中 phonetic 与实际键入由引擎/宿主约束；只有能证明对应当前键入（同一 key proof、本地拼音/跨度校验通过）的词汇候选才能进入尾槽。
3. **语音是一等输入源**：与键盘、剪贴板同为 Intent 的三个输入源；识别本身由平台提供方完成，Rust 负责听写文本之后的意图与表达。
4. **苹果平台先行，macOS 是第一个宿主**：像素级复刻系统自带「简体拼音」的候选窗、内联 preedit 与快捷键。
5. **跨端统一的边界**：品牌、视觉语言、配置、数据模型、Rust 核心统一；macOS IMK 与 iOS 键盘扩展是两个独立的平台适配器，不共享 UI 与事件层。禁止像 rime 那样按平台分叉成不同产品。

三层的直接约束：
- AI 编排运行时与语音文本侧是 Rust 层子项目（`ai`，公开，不联网）；模型与识别的实现是 Swift 提供方（§6）。
- 引擎的 `Learner` 接缝（引擎 spec §8.1，分期 4 定义）是个性化的落点；`SentenceScorer` 接缝（引擎 spec §5.3）保留为引擎内部排序扩展点，**不再是 L2 重排入口**，引擎不在按键同步路径上调用它（2026-10-18 修订：原写「是 L2 重排的落点」）。两个接缝任何重构不得抹掉。
- 引擎 spec §2 列为 v2 候选的「按键级下一字概率」是 AI 动态热区（架构笔记 §二）的数据源，属战略项而非可选项。
- 设计任何新接口先问三件事：**AI 关闭时它是否仍完整可用？AI 结果是否带 generation？它属于哪一轨？**
- `ai` 的具体设计（Scheduler、Intent 数据结构、Provider 接口、端侧模型选型）尚无 spec。先 brainstorm 再立 spec，不在代码里先斩后奏。

## 2. 商业与平台

- 只支持现代苹果生态：macOS 与 iOS 16+；Swift 6 严格并发；不背历史包袱。
- 单仓库，当前整体私有、未来整体开源；Rust 代码继续 MIT OR Apache-2.0。官方签名发行、更新支持和 Lingxi Cloud 负责商业化，不以闭源 UI 或目录分界作为商业边界。
- 三档：买断版（本地引擎 + 原生 UI + 端侧 AI）；Pro 订阅（云端意图预测、知识代理、云端语音）；cloud（自带 API 密钥）。
- 买断版端侧 L2 / L3 首选 Apple Foundation Models（macOS 26 / iOS 26+），经 `LanguageModelProvider` 抽象接入；不支持的设备退化为 L1。最低系统不因 AI 提高，AI 能力按设备可用性分层（2026-09-23 修订）。
- 详见 `Lingxi_Architecture_Notes.md`。

## 3. 单仓库与发布边界（2026-10-06 修订）

```text
Lingxi/            唯一 Git 仓库；当前整体私有，未来整体公开
├── docs/           平台、Rust、方向与仓库治理的 spec、计划、决定、评测与研究文档
└── core/           平台无关 Rust workspace；Cargo.toml 不提升到根
    ├── crates/{engine,ai,format,pinyin,dict,lm,learning,cli}/
    └── tools/
```

- `core/` 是普通受 Git 跟踪的子目录，不含独立 `.git`，不使用 submodule；未来 `ffi` 落在 `core/crates/ffi/`。
- `apple/` 仅预留未来 Swift 宿主边界；没有实际实现前不创建空目录。目录分工不代表公开与私有分工。
- 公开前审核整个 Git 历史、分支、tag、文档、截图、生成物及第三方数据许可；当前也不得提交密钥、token、用户数据或不可公开的运行记录。
- 历史决定和测量记录保留原文及原始身份；过时 Open Core 表述仅解释当时决策，当前治理以本文件和单仓库设计为准。
- 英文名只有拼音 `lingxi` / `Lingxi`（2026-09-21 定案）；不得为项目另起任何英文词作名称或代号，历史代号已从全部文件中删除。

## 4. 许可红线（铁律）

| 来源 | 许可 | 允许 | 禁止 |
|---|---|---|---|
| qingjian | GPL-3.0-or-later | 学设计：crate 分层、词图、个人 n-gram、评测方法；**AI 引擎设计**（字级 LM 重打分、云联想序号与防抖、`Predictor` 接缝）（2026-09-23 修订） | 依赖、复制代码 |
| rime-ice（雾凇拼音） | GPL-3.0-only | 数据经 `lx-build import-rime` 导入为可下载的 `base.lx`，以 GPL 分发 | 进安装包；进测试固定件、样例、注释、`--report` 输出 |
| squirrel / librime | GPL-3.0 / BSD-3 | 学 schema 与 translator 设计；librime 另学拼写可信度、纠错、补全、n-best、用户词排序（2026-09-23 修订） | 封装、复制 |
| KeyboardKit | tag ≤ 8.9.0 为 MIT | 提取布局参数与色值 | 引入依赖（v11 二进制闭源） |

- 不引入任何 GPL 代码；不引入任何第三方 UI 依赖。
- 安装包只带宽松许可的 `seed.lx`；`base.lx` 首启从我方服务器下载。
- `assets/licenses/` 每个来源带 LICENSE 与来源说明，`lx-build` 生成 `NOTICE`；对外分发前逐个核对（`wikipedia/` 目前缺 GFDL-1.3 全文）。

## 5. 隐私红线（铁律，来自架构笔记 §四）

- 密码框 / 安全输入场景强制断网，任何数据不出设备。
- 上云前本地脱敏 PII；本地 VAD（在 Swift 采音侧）切除静音，不发无效请求。
- 上下文引擎的历史、用户画像、事务日志只在设备；上下文提取只由 `ai` 的 Scheduler 进行，出设备前经脱敏（2026-09-23 修订）。
- 剪贴板只嗅探状态（`hasStrings`），不读内容；读取只经用户主动点击（iOS 16+ 用 `UIPasteControl`）。
- 云端请求只有在用户选择 `provider = cloud`、通过安全输入、脱敏、授权与 endpoint 门禁后才可请求；`provider = local` 时所有 AI 请求留在设备内。
- 推理侧不落日志，数据随连接释放；账本只记 token 消耗等元数据。
- **2026-10-17 修订（云端接入）**：cloud 路径用本机 **config.json 明文 API Key** 直连 OpenAI 兼容 `/chat/completions`，**不能**继续声称"无身份关联/服务端不落日志"——请求会关联用户在该第三方服务的账户，由其服务政策决定是否保留。授权 UI 必须显式显示目的主机、`fieldScope` 字符串和用途。其它红线（密码框断网、本地脱敏、剪贴板嗅探、endpoint 白名单、Authorization 不进日志/环境/正文/仓库/测试输出、不引入 userID 等额外身份标识）全部保留；cloud 不包装成假 token、不放宽 `CloudTransport` / `CloudGatekeeper` 的 production gate。云端配套设计与计划见 `docs/superpowers/specs/2026-10-17-cloud-provider-design.md`、`docs/superpowers/plans/2026-10-17-cloud-provider.md`、`docs/decisions/2026-10-17-cloud-provider.md`。〔2026-10-18 已覆盖旧的 L2 rank/reorder 与独立续写产品语义；当前 L2 只做尾槽候选与联想区，L3 自动化入口另受 probe/readback 与自产句门约束。〕
- **2026-10-20 铁律（凭据存储禁令）**：**API key / token 等所有凭据必须存储在 config.json 明文字段中，禁止使用 macOS Keychain 或任何系统凭据管理服务**。**config.json 全平台通用，不得分平台存储、不得依赖平台特有 API**。理由：简化架构、跨平台一致、用户可直接编辑配置文件、开源项目透明性。config.json 的安全性由文件系统权限保护（`~/Library/Application Support/Lingxi/config.json` 仅当前用户可读写）。任何代码不得引入 `Security.framework`、`SecItemAdd`、`SecItemCopyMatching` 或类似 Keychain API；测试不得使用 `KeychainService` 协议或 `InMemoryKeychain`。历史上曾错误引入 Keychain 的代码必须完全移除。
- **2026-10-18 窄例外（L3 自产句自动纠正上云）**：当 `ai_master_enabled`、独立 `l3_auto_consent`、secure/sensitive-target gate、`provider = cloud`、macOS `probeAtomicReplaceExactUTF16Range` 与 `attributedSubstring` 精确回读、自产范围/UTF-16/digest proof 全部通过时，可向 Provider 发送一个已证明由 Lingxi 产生的完整自产句原文，用途限定 `correction_kind = "typo_only"`。
  - 该 span 必须先过脱敏判定；**不得在脱敏后再要求 exact-text 回显**——同一 span 的「可脱敏」与「需原文回显」互斥，判定结果不明确时 fail-closed 不发。
  - 永不进入该路径：密码框/安全输入、iOS 键盘扩展 v1、非自产文本（其他输入法、系统听写、粘贴、宿主恢复历史、用户手工编辑）。
  - 授权与 scope 独立于 L2 的请求层次；旧配置不会自动迁移为 `l3_auto_consent`。
  - 窄例外不改变本条其他红线：脱敏、剪贴板嗅探限制、推理侧不落日志与账本只记元数据仍然全部适用。

## 6. Rust / Swift 边界（铁律，细则在 `core/CLAUDE.md`；2026-09-23 修订）

**Swift 掌握平台，Rust 掌握语言引擎与 AI 编排运行时。**

- **Rust 层**（`core/`）：**全部 crate 不联网、不调系统 API**；热路径依赖白名单与 unsafe 限制覆盖所有 crate；`tokio` 不进任何 crate。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，Rust 层一行不改。
  - 库 crate：现有 format / pinyin / dict / lm / engine 加分期 4 的 `learning`，以及下面两个规划中的 crate；`cli` 与 `tools/` 是离线开发工具，同样不联网、不调系统 API，但文件 I/O 不受「只在加载与落盘入口」限制。
  - `ai`（规划中）：编排运行时——Scheduler（debounce、取消、优先级、路由决策）、Generation、Intent 与 Context 状态、Edit Transaction 日志、PII 脱敏与隐私策略、`LanguageModelProvider` / `SpeechProvider` trait。不含任何模型实现，不含网络。
  - `ffi`（规划中）：**唯一的 C ABI 边界**，cbindgen 导出；粗粒度（一次 `process(event)` 返回整帧；提供方结果 `deliver(generation, bytes)` 推回）、固定布局 struct、UTF-8 字节切片、opaque handle；词文本零拷贝从 mmap 基址直读（`TextRef::Static { word_id }`）。unsafe 只允许在 `format` 与 `ffi`。
- **Swift 层**（未来平台宿主，与 Rust 同属单仓库）：IMKit / UIKit / AppKit、生命周期、权限、UI、音频采集、Core ML、Apple Foundation Models、网络传输、StoreKit。Swift 实现 Provider 接口并经 FFI 回调；**Rust 不认识任何 Apple 类型**（不出现 `UITextDocumentProxy`、`IMKInputController` 之类）。
- 引擎单线程；`ai` 同为单线程状态机，异步只发生在 Swift 提供方内部，结果经 `deliver` 推回。宿主按值拿 `Frame`；按键处理永不 panic、永不返回错误。
- **时间由宿主注入**（2026-09-24 修订（分期 4））：Rust 层不读时钟、不起线程、不设定时器。引擎与学习层只认逻辑 tick（每次上屏加一）；落盘由宿主在看到 `Frame.persist_hint` 后调用唯一入口 `Engine::persist()`，停用与退出时必调。`ai` 的 Scheduler 需要毫秒级 debounce 时，由宿主把单调时间戳 `now_ms` 作为事件的一部分传入，Scheduler 是按注入时间推进的纯状态机，定时器由 Swift 持有。
- 数据两层：只读 mmap 静态基座（`seed.lx` / `base.lx`）+ 内存动态学习层防抖落盘 TSV；用户永不手动导入词库。

## 6a. AI 铁律（2026-09-23 新增）

1. **Generation**：每次输入状态变化递增 generation；所有 L2 / L3 结果带 generation，不等于当前值的一律丢弃、永不渲染。
2. **Scheduler 是唯一的 AI 调度点**：负责 debounce（Track B 约 50–150ms、Track C 约 200–500ms 或显式触发）、取消、优先级、模型路由。禁止「每次击键起一个 AI 任务」。
3. **候选与联想是两种对象**（2026-10-18 修订：原写「Candidate 与 Continuation 是两种对象」）：L1 Candidate 按引擎顺序独占基础序列 `L1[0..n)`；经当前 key proof 验证的 L2 词汇只能占用首行末尾 1–2 个替换槽位，不得改变 L1 顺序、不得因置信度高而抢首位、不得使 L1 项丢失（被挤出的项沿原顺序后移）。联想（原 Continuation）不进候选页，显示在候选区上方独立区域，最多 3 条；只有 Tab 接受第一条，Space / Enter / 数字 / 点击 / 普通翻页永不接受联想；接受联想不调 `Learner::on_commit`、不增加候选选择计数。L2 候选使用已确认的单色星光标识，不显示“纠错建议”文字。
4. **Edit Transaction**：纠错与改写只回退本输入法产生的文本段，校验 generation 与光标后写回；禁止读整篇文档做 diff 重写。
5. **Provider 抽象**：业务层只认 `LanguageModelProvider` 与 `SpeechProvider`；不写死 Apple FM，不依赖任何模型版本；Apple 系统模型随 OS 变化，prompt 带回归测试。
6. **模型路由**：L2 尾槽候选与联想、L3 自动错别字纠正都使用统一 `provider` 设置；`provider = local` 时留在设备内，`provider = cloud` 时共同通过安全输入、脱敏、授权、endpoint 与 generation 门禁。L3 另要求独立 `l3_auto_consent`，不得由旧配置迁移。新配置缺失/未知 provider 按 fail-closed 为 Local，`l2_enabled` 缺失为 false；用户显式开启 L2 后才允许云端请求。快速连续输入仍由 Scheduler 防抖且不阻塞 L1。改写、翻译、回复、语音精炼、Agent 仍只由用户显式触发。
7. **退化**：iOS 关闭 Full Access 或任何平台断网时，至少仍是完整的 L1 输入法；端侧 L2 / L3 可用则照常。
8. **Intent Bus**：键盘、语音、剪贴板统一为 Intent 的输入源，路由到 Text Entry / Rewrite / Action；AI 功能不做成按钮集合。`/润色` 类快捷指令保留为显式意图入口之一。
9. **2026-10-17 修订（云端授权与发送门）**：统一 `provider = cloud` 使用既有 consent 文件与结构，以实际 HTTPS origin 和精确 `fieldScope = "cloud-l2-v1:composition.keys,composition.candidates,context"` 区分许可。独立 MainActor `CloudGatekeeper` 守住发送门，共享 Provider/dispatcher 的唯一 cloud slot。Cloud Endpoint/Model/Key 保存前先关闭 admission 并物理取消在途，config.json 与偏好全部成功后才推进配置/能力 revision 并重建运行快照；部分失败保持 gate 关闭与 L1。改变 origin、扩大字段范围需重新授权；不因保存配置自动授权。

## 7. 原生体验（铁律，来自架构笔记 §二、§六）

- 复刻对象（2026-09-21 确认）：macOS 系统自带「简体拼音」的**候选窗、内联 preedit、快捷键**；iOS 复刻系统键盘的布局、触控与气泡。
- 方法：截图叠加半透明像素比对（`screenshot/` 有 iPhone / iPad 原生键盘参考图），手工调到肉眼不可分。
- 不用系统 UI 控件堆叠，不引第三方 UI 库；iOS 键盘是一块画布 + 轻量 `struct` 按键 + 自管触控路由 + 二级热区补偿 + `CAShapeLayer` 气泡对象池（细节见笔记 §二）。
- AI 动态热区：底层预测放大高概率按键的感知热区，视觉保持克制。
- iOS 扩展内存上限因设备而异，苹果无固定承诺；以真机 `phys_footprint` 控峰值，iOS 子项目的 jetsam spike 给出本项目自己的预算（2026-09-23 修订）。

## 8. 语音路由（2026-09-23 修订）

| 端 | 方案 | 理由 |
|---|---|---|
| macOS | Lingxi Voice 完整体验：Swift 采音 + `SpeechProvider`（Core ML whisper 或系统识别）→ Rust 精炼流水线（听写文本 → 意图 → 表达） | 无扩展沙盒限制，是完整 AI 语音的实验场 |
| iOS 键盘扩展 | 无麦克风权限：系统听写按钮 → 文本变化检测 → AI 精炼（Track C） | Apple 明确限制，且 HIG 不建议重复系统听写 |
| iOS 主 App | 同 macOS 完整体验 | 主 App 无扩展限制 |
| 云端语音 | 只是 `SpeechProvider` 的一种实现，由 Swift 传输；扩展端不录音、不编码 | 与 §6 一致 |

作废：Rust 内集成端侧识别、iOS 键盘扩展内借用系统识别器、iOS Pro 扩展端 VAD + 音频编码上云。

## 9. 子项目顺序（2026-09-23 修订）

```
现状：引擎分期 0–3.5 已合入 main
1. 引擎分期 4：学习与落盘（learning、Learner）
   写 spec 时先裁决停放项：§7.3 整句按 exact_keys 分层缺陷、补全进不了首页、librime 两条排序规则
2. ffi + macOS 薄宿主（只接 Track A）
   交付：能日常使用、像素级复刻系统简体拼音候选窗 / 内联 preedit / 快捷键的离线输入法
   spec：Rust ffi spec（docs/superpowers/specs/）+ 平台宿主 spec（docs/superpowers/specs/）
3. ai 编排运行时 + macOS 第一个 Provider（Apple Foundation Models）
   交付：Track B 尾槽候选与联想区、句界 L3 自动错别字纠正、显式 Track C 改写（Edit Transaction）（2026-10-18 修订：原写「Track B 重排（SentenceScorer）、Continuation、Track C 改写 / 纠错」；重排与独立 Continuation 已废止，见 1018 spec）
   spec：Rust ai spec + 平台 provider spec
4. 引擎分期 5 性能收口（SpanCache、bench、λ / backoff 调参）；可与 3 穿插；真机数字回填引擎 spec §4
5. macOS 语音：SpeechProvider + 精炼流水线
6. iOS：键盘扩展（内存 spike、听写 + 精炼）、主 App
```

- 2026-09-21 的「AI + 语音先于任何宿主」作废，理由见 `docs/decisions/2026-09-23-direction-revision.md` D4。
- 每个子项目各自 brainstorm 立 spec；不跨子项目偷跑。

## 10. 工作流（铁律）

- **spec 是唯一真相**。先 brainstorm 再立 spec，spec 逐节确认后写计划，计划按任务 TDD 实施。设计变更先改 spec 并标「YYYY-MM-DD 修订」，再改代码。
- Rust 子系统、平台宿主、云端、方向与仓库治理的 spec / 计划统一放在 `docs/superpowers/{specs,plans}/`；这是文档集中位置，不再按仓库拆分。
- 计划用 superpowers `writing-plans` 格式，实施用 `subagent-driven-development` 或 `executing-plans`，代码改动在 git worktree 里做，`--ff-only` 合回 main。
- 代码之外的决定（取舍、停放的发现、数据状态）记入 Claude 持久记忆、`docs/decisions/` 或 spec，不靠对话记忆。
- 提交 `<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci；不加署名行。
- 每个子项目的验收指标写进 spec 并可复现测量（引擎的样板：spec §4 + `lingxi eval`）。

## 11. 文档地图

| 文件 | 内容 |
|---|---|
| `Lingxi_Architecture_Notes.md` | 全项目架构笔记（商业、Swift 渲染与触控、C ABI、AI 编排与隐私、语音、UI 复刻） |
| `docs/superpowers/specs/2026-09-23-direction-revision-design.md` | 2026-09-23 方向修订（本文件当前版本的依据） |
| `docs/decisions/2026-09-23-direction-revision.md` | 四项决定与理由（短版） |
| `docs/decisions/2026-09-24-parked-for-later-specs.md` | 停放给后续 spec 的裁决项 P1–P3（iOS 动态热区与 Track A、公开术语表、Scheduler 时间来源；分期 4 落盘防抖的时间裁决是 P3 的先例） |
| `docs/decisions/2026-09-24-phase-4-open-items.md` | 引擎分期 4 合入 main 后的 11 项开放裁决（句首学习、加载隔离、满容量建词耗时、内存上限、门槛 1 容差等）与 25 条实施裁决原文 |
| `docs/research/架构定位.md` | Rust / Swift 分工与 FFI 的外部分析 |
| `docs/research/AI定位.md` | 三层三轨、Intent Bus、语音约束的外部分析 |
| `core/CLAUDE.md` | 引擎硬约束、架构概览、命令 |
| `docs/superpowers/specs/2026-09-19-core-engine-design.md` | 引擎 v1 设计（状态行记录已合入的计划与逐处修订） |
| `docs/superpowers/plans/` | Rust 与平台实施计划 |
| `docs/eval/` | 评测基线与剪枝对比 |
| `docs/data/` | `base.lx` 构建配方与构建报告 |
| `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md` | **当前唯一行为事实源**（已批准）：L1/L2/L3 行为修订、L2 尾槽与联想区、句界 L3 自动纠正、设置迁移与旧规范失效清单（§16） |
| `docs/superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md` | 〔2026-10-18 部分失效〕Cloud L2、即时 L1、受控纠错候选、星光、选择学习与五模块依赖；其中 rank/reorder、高置信抢首与独立 Continuation 被 1018 spec 覆盖；保留当前 key 证据、本地读音核验、Engine 受控身份、失败回 L1、脱敏与安全 gate；配套 plan 整体失效不得执行 |
| `docs/decisions/2026-10-15-track-b-cloud-l2.md` | 〔2026-10-18 部分失效〕历史决定曾把 Cloud 写为默认；当前 provider 缺失/未知/读取失败取 Local，`l2_enabled` 缺失取 false，用户显式开启后才可选 Local/cloud/Cloud；重排/续写语义由本文覆盖，仅保留设置切换、失败只退 L1 和隐私门禁 |
| `docs/decisions/2026-10-15-track-b-correction-candidate.md` | 〔2026-10-18 部分失效〕键入纠错边界、异步显示、星光与选择后学习；「完整候选重排」「高置信抢首」「独立 Continuation」被 1018 spec 覆盖，仅保留候选证明/失效/测试事实 |
| `screenshot/` | iPhone / iPad 原生键盘参考截图 |

## Skill routing

When the user's request matches an available skill, invoke it via the Skill tool. Route only to skills in the session's available-skills list; answer directly for quick questions or small scoped edits.

Key routing rules:
- Product ideas/brainstorming → invoke /office-hours
- Strategy/scope → invoke /plan-ceo-review
- Architecture → invoke /plan-eng-review
- Design system/plan review → invoke /design-consultation or /plan-design-review
- Full review pipeline → invoke /autoplan
- Bugs/errors → invoke /investigate
- QA/testing site behavior → invoke /qa or /qa-only
- Code review/diff check → invoke /review
- Visual polish → invoke /design-review
- Ship/deploy/PR → invoke /ship or /land-and-deploy
- Save progress → invoke /context-save
- Resume context → invoke /context-restore
- Author a backlog-ready spec/issue → invoke /spec
