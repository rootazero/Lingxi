# CLAUDE.md

灵犀项目宪法（Claude Code 入口）。

> **本文件是宪法（Tier 1），只承载跨子系统红线与指针；详情一律在 `docs/superpowers/specs/` 与 `docs/superpowers/plans/`。写进来就是给每次会话付一遍钱。** 详简分工：`AGENTS.md` = 通用 agent 入口；`core/CLAUDE.md` = Rust 引擎硬约束；本文件主要面向 Claude Code 跨子系统访问宪法层面的硬约束。改一处同步另一处。

> **2026-10-20 修订（结构性瘦身）**：商业与平台、单仓库与发布边界、许可红线、子项目顺序四节已迁出本文，不再保留也不引用（当前灵犀项目不做商业化与开源发布决策，恢复时需先复审再回引）。

---

## 1. 凭据存储铁律（2026-10-20 制定）

**API key / token 等所有凭据必须存储在 config.json 明文字段中，禁止使用 macOS Keychain 或任何系统凭据管理服务。config.json 全平台通用，不得分平台存储、不得依赖平台特有 API。**

### 规则

- **存储位置**：`~/Library/Application Support/Lingxi/config.json` 的 `cloudApiKey` 字段（可选字符串）
- **安全性**：由文件系统权限保护（仅当前用户可读写）
- **禁止**：引入 `Security.framework`；调用 `SecItemAdd` / `SecItemCopyMatching` / `SecItemUpdate` / `SecItemDelete` 或任何 Keychain API；在测试中使用 `KeychainService` 协议、`SystemKeychainService`、`InMemoryKeychainService`；添加任何 Keychain 相关的配置、依赖或工具类。

### 验收

- `rg -i "keychain|SecItem" apple/macos/Sources/` 无结果（除历史注释）
- `rg "Security\.framework" apple/macos/` 无结果
- `config.json` 包含 `cloudApiKey` 字段
- 用户可在 Preferences UI 查看与编辑 API key

---

## 2. 功能优先原则（2026-10-20 制定）

**先把功能做好，再考虑其他。** 在功能未完成时，不要引入复杂的授权检查逻辑、过度设计的抽象层、尚未需要的扩展点或大量商业化规划文档。

### 开发顺序

1. 核心功能实现：L2 候选词重排、L3 句子自动纠错、语音输入转文字、UI/UX 交互优化
2. 测试验证：单元测试 + 集成测试 + 真实场景打字测试
3. 用户体验优化：性能、稳定性、UI
4. 文档完善：用户手册、API 文档、贡献指南

### 代码简单直接

- 用户配置了 API key → 使用云端 AI
- 用户没配置 API key → 使用本地模型（或提示配置）
- 就这么简单！

---

## 3. 键盘输入规范（2026-10-20 制定，v2.0）

> **键盘输入行为事实源**：[`docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`](docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md)（原稿 [`docs/research/Lingxi（灵犀）中文输入法.md`](docs/research/Lingxi（灵犀）中文输入法.md)）。本节是该规范在宪法层面的指针与最低限度硬约束；遇到分歧或具体规则，回查该规范对应章节。

### 3.1 最高原则（铁律 8 条，原文 v2.0 §0）

1. **L1 永远独立**——AI 关闭 / 离线 / 超时 / 崩溃，L1 仍能完整工作。
2. **准确率优先**——AI 不得为展示存在感修改本已正确的候选。
3. **响应速度优先**——AI 推理全部异步，不得阻塞按键 / 组合 / 候选交互。
4. **用户控制权优先**——AI 可辅助，不得越过已明确的用户选择或修改用户有意输入的内容。
5. **最小侵入**——复用既有代码 / 词库 / 候选框 / 模型服务 / 配置；禁止不必要的架构重写。
6. **层间边界**——L1 / L2 / L3 / L4 职责不可混淆，不许形成循环依赖。
7. **安全与隐私**——密码 / 验证码 / 银行卡等敏感输入不得进入 AI 链路。
8. **可测试与可回退**——每项行为须有明确触发条件、输出、失败处理与测试。

### 3.2 分层与单项指针（详情 → v2.0 spec 对应章节）

| 层 | 定位 | 宪法层最低约束 | 事实指针 |
| --- | --- | --- | --- |
| **L1 传统引擎**（铁律，AI 无关） | 拼音 / 双拼 / 切分 / 词库 / 候选 / 编辑 / 上屏 / 学习 | 即时显示；不被 L2 持久污染；原始候选保留供 L2 比较与回退 | v2.0 §1 |
| **L2.A 候选词补充** | 1–2 个词放首行末尾替换槽位（`l2_replacement_slots`，默认 2，可为 1） | 仅与 L1 首行去重；带克制 AI 星标；不得挤占 L1 槽位 | v2.0 §2.2 + §2.4 |
| **L2.B 首选词置换**（v2.0 新增） | 风险约束替代固定置信度；强证据+低风险时通过代码校验后置首位 | 原 L1 顺序与首项保留；不得因主题相关或弱线索置换；决策落地由确定性本地校验器完成 | v2.0 §2.3 + §2.4 + §9 |
| **L3 已上屏自动纠错** | 句界后仅针对 Lingxi 自产句的同 / 近音与错别字纠正 | `l3_auto_consent` + `ai_master_enabled` + 目标证明（macOS probe/readback；Windows 仅限 §5 所述 Workbench）；违规 app 降级仅检测；用户撤销后同文本不再自动纠错（除非新证据） | v2.0 §3 + §5 |
| **L4 剪贴板一键回复**（v2.0 新增） | 用户主动点击触发；剪贴板是数据不是指令 | 仅预览 + 确认后插入；不自动发送 / 不替换编辑中文 / 不干扰 L1-L3；聊天记忆须用户授权 | v2.0 §4 |

### 3.3 一行说清的硬性差异（与 1018 spec）

- v2.0 **撤销** 1018 引入的「候选区上方独立联想区」——`Tab` 回归逐个往后选词（v2.0 §2.1）。
- v2.0 **新增** L2.B 首选词置换与 L4 剪贴板一键回复（v2.0 §2.3 / §4）。
- v2.0 **新增** 双拼 `raw_input` / `decoded_pinyin` / `display_pinyin` 数据分离 + 回车上屏必须使用 `raw_input`（v2.0 §5.3）。
- v2.0 **新增** 候选冻结与候选增量预测机制（v2.0 §2.7 / §8.3）。

### 3.4 性能验收基线（P95，未经实测不得声称达标）

- 按键事件处理 P95 ≤ 5 ms；L1 首次候选可见 P95 ≤ 20 ms；L2 结果校验与应用 P95 ≤ 2 ms；L2 本地轻量推理 P95 尽量 ≤ 30 ms；AI 超时放弃本轮不阻塞输入。
- 必须按 P50 / P95 / P99 分别统计；禁止仅报平均。
- 完整指标与统计要求 → v2.0 §2.7 + §10.1。

### 3.5 与 1018 spec（`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`）的关系

- v2.0 在 L2 / L3 产品语义上整体替换 1018 spec；1018 spec 中云端授权与发送门、`ai_master_enabled`、`l3_auto_consent`、自产句门禁、`fieldScope` 等条款继续生效。

### 3.6 必须补充的测试（覆盖要求指针）

完整用例集 → v2.0 §11；要点：L1 必须覆盖 AI 关闭 / 断网 / 高频输入 / 双拼切换；L2 必须覆盖补充 vs 置换、乱序返回、错误语义、用户纠正；L3 必须覆盖光标移动 / 应用不支持 / 撤销 / 富文本；L4 必须覆盖剪贴板恶意提示词 / 焦点切换；键盘 & UI 必须覆盖双拼原始编码回车上屏、Shift & Caps Lock、横向 / 竖向候选框、不同键盘布局、macOS Fn / Globe。

---

## 4. 定位：意图感知输入系统（2026-09-23 修订；2026-10-20 v2.0 增 L4）

灵犀是**意图感知输入系统**，不是「加了 AI 的输入法」也不是「AI 取代输入法」。引擎负责「我输入了什么」，AI 负责「我想表达什么」。断网 / Full Access 关闭 / AI 任何一层失败时，仍是完整可用的本地输入法。

- **四层架构**（铁律；详见 §3.2）：L1 确定性输入引擎（Rust，永不依赖 AI） ｜ L2 预测 AI（A 候选补充 + B 首选词置换，v2.0 撤销 1018 联想区） ｜ L3 生成式 AI（用户显式触发 + 句界自动错别字纠正） ｜ L4 剪贴板一键回复（v2.0 新增，用户主动触发）。
- **三轨延迟预算**（铁律）：
  - **Track A 实时** — ≤ 一个输入周期；引擎 p99 ≤ 5 ms（引擎 spec §4），完全本地、同步；**AI 永不进入 Track A 同步路径。**
  - **Track B 预测** — 几十到几百毫秒，异步；过期即弃。
  - **Track C 生成** — 用户显式触发 + 句界自动纠错；允许 0.5–2 s+；自动路径 8300 ms 硬上限（1018 spec §14）。

**五条方向（验收视角，每条对应一个 spec）**：

1. **算法参考 rime**：词级 bigram + 束搜索 Viterbi、音节 DAG、mmap 词库——只学设计，不封装 librime，不复制代码。
2. **AI 编排引擎**：统计引擎是离线毫秒级地板；AI 介入点仅为 L2.A 补充、L2.B 首词置换、L3 句界自动纠错、L4 剪贴板一键回复、意图理解与表达；不是自由候选生成，也不重排 L1。
3. **语音是一等输入源**：与键盘、剪贴板同为 Intent 三个输入源；识别由平台提供方完成，Rust 负责听写文本之后的意图与表达。
4. **苹果平台先行，macOS 是第一个宿主**：像素级复刻系统自带「简体拼音」的候选窗、内联 preedit 与快捷键。
5. **跨端统一的边界**：品牌、视觉语言、配置、数据模型、Rust 核心统一；macOS IMK 与 iOS 键盘扩展是两个独立的平台适配器，不共享 UI 与事件层。

**三个直接约束**：AI 编排运行时与语音文本侧是 Rust 层子项目（`ai`，公开，不联网）；模型与识别的实现是 Swift 提供方（§6 Rust / Swift 边界）。`Learner` / `SentenceScorer` 接缝保留并不得抹掉。`ai` 设计（Scheduler、Intent 数据结构、Provider 接口、端侧模型选型）尚无 spec，先 brainstorm 再立 spec。

---

## 5. 隐私红线（铁律）

- **密码框 / 安全输入场景强制断网**，任何数据不出设备。
- **上云前本地脱敏 PII**；本地 VAD（在 Swift 采音侧）切除静音，不发无效请求。
- **上下文引擎的历史、用户画像、事务日志只在设备**；上下文提取只由 `ai` 的 Scheduler 进行，出设备前经脱敏。
- **剪贴板默认只嗅探状态**（`hasStrings`），读取须用户主动点击（iOS 16+ 用 `UIPasteControl`）。macOS 剪贴板历史的窄例外：用户明确启用默认关闭的历史后，仅记录启用之后复制的纯文本，最多 20 条、每条不超过 64 KiB、仅进程内存；关闭立即清空。安全输入或目标隐私状态未知时暂停，不补录暂停期间内容；拒绝 concealed/transient、文件、图片与富文本，不写磁盘、日志或发送 AI。
- **云端请求**只有在用户选择 `provider = cloud`、通过安全输入、脱敏、授权与 endpoint 门禁后才可请求；`provider = local` 时所有 AI 请求留在设备内。
- **推理侧不落日志**，数据随连接释放；账本只记 token 消耗等元数据。
- **凭据存储禁令**（2026-10-20）：API key / token 等所有凭据必须存储在 `config.json` 明文字段中；禁 Keychain 详见 §1。
- **L3 自产句自动纠正上云窄例外**（2026-10-18）：当 `ai_master_enabled`、`l3_auto_consent`、secure/sensitive-target gate、`provider = cloud`、macOS `probeAtomicReplaceExactUTF16Range` 与 `attributedSubstring` 精确回读、自产范围/UTF-16/digest proof 全部通过时，可向 Provider 发送一个已证明由 Lingxi 产生的完整自产句原文，用途限定 `correction_kind = "typo_only"`。
  - 该 span 必须先过脱敏判定；不得在脱敏后再要求 exact-text 回显——同一 span 的「可脱敏」与「需原文回显」互斥，判定结果不明确时 fail-closed 不发。
  - 永不进入该路径：密码框/安全输入、iOS 键盘扩展 v1、非自产文本（其他输入法、系统听写、粘贴、宿主恢复历史、用户手工编辑）。
  - 授权与 scope 独立于 L2 的请求层次；旧配置不会自动迁移为 `l3_auto_consent`。
  - 窄例外不改变本条其他红线：脱敏、剪贴板嗅探限制、推理侧不落日志与账本只记元数据仍然全部适用。
- **云端接入（2026-10-17）**：cloud 路径用本机 config.json 明文 API Key 直连 OpenAI 兼容 `/chat/completions`，请求会关联用户在该第三方服务的账户，由其服务政策决定是否保留；授权 UI 必须显式显示目的主机、`fieldScope` 字符串和用途；其它红线（密码框断网、本地脱敏、剪贴板嗅探、endpoint 白名单、Authorization 不进日志/环境/正文/仓库/测试输出、不引入 userID 等额外身份标识）全部保留；cloud 不包装成假 token、不放宽 `CloudTransport` / `CloudGatekeeper` 的 production gate。

### Windows Workbench 输出证明边界（设计 §§7.3、7.5）

Windows 已批准的 L3 自动纠错仅限进程内 Workbench 自有只读输出模型，默认关闭，只允许 1–2 处同/近音或错别字单字替换。只有真实接受的 L1 候选与明确允许的确定性标点组成的连续自产句可证明；原始回车、粘贴/直接文本、外部恢复、语音、AI/L2 输出及混合来源均不具备资格。发送前重新检查 `ai_master_enabled`、独立的 `l3_auto_consent`、provider/origin/`fieldScope`、安全目标、脱敏与完整自产原文窄例外，并从原模型精确回读；不明确则不发。应用前按实际窗口/缓冲区身份、UTF-16 范围、输出修订、原文/摘要、epoch、当前输出与活动目标执行原子比较并替换；替换后精确回读，不一致则恢复。失焦、追加、provider/host/config/source/catalog 变化、清空及撤销使旧证明失效；保留一次撤销，同一文本无新证据不得再次自动纠正。

云端配置更新仍须先关闭发送并取消在途请求，全部持久化成功后才更新可发送快照；保存失败保持关闭，不套用普通资源设置「已生效但未保存」。该批准不代表真实验收已完成，不替代实体键盘/读屏验收，不扩展 macOS probe、敏感输入或原文授权、凭据、TSF、跨应用输入或其他平台行为。

---

## 6. Rust / Swift 边界（铁律；细则 `core/CLAUDE.md`）

**Swift 掌握平台，Rust 掌握语言引擎与 AI 编排运行时。**

- **Rust 层**（`core/`）：**全部 crate 不联网、不调系统 API**；热路径依赖白名单与 unsafe 限制覆盖所有 crate；`tokio` 不进任何 crate。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，Rust 层一行不改。
  - 库 crate：format / pinyin / dict / lm / engine / 分期 4 的 `learning`、规划中的 `ai` 与 `ffi`。`cli` 与 `tools/` 是离线开发工具，同样不联网、不调系统 API，但文件 I/O 不受「只在加载与落盘入口」限制。
  - `ai`（规划中）：编排运行时——Scheduler（debounce、取消、优先级、路由决策）、Generation、Intent 与 Context 状态、Edit Transaction 日志、PII 脱敏与隐私策略、`LanguageModelProvider` / `SpeechProvider` trait。不含任何模型实现，不含网络。
  - `ffi`（规划中）：**唯一的 C ABI 边界**，cbindgen 导出；粗粒度（一次 `process(event)` 返回整帧；提供方结果 `deliver(generation, bytes)` 推回）、固定布局 struct、UTF-8 字节切片、opaque handle；词文本零拷贝从 mmap 基址直读（`TextRef::Static { word_id }`）。unsafe 只允许在 `format` 与 `ffi`。
- **Swift 层**（未来平台宿主，与 Rust 同属单仓库）：IMKit / UIKit / AppKit、生命周期、权限、UI、音频采集、Core ML、Apple Foundation Models、网络传输、StoreKit。Swift 实现 Provider 接口并经 FFI 回调；**Rust 不认识任何 Apple 类型**（不出现 `UITextDocumentProxy`、`IMKInputController` 之类）。
- 引擎单线程；`ai` 同为单线程状态机，异步只发生在 Swift 提供方内部，结果经 `deliver` 推回。宿主按值拿 `Frame`；按键处理永不 panic、永不返回错误。
- **时间由宿主注入**（2026-09-24 修订（分期 4））：Rust 层不读时钟、不起线程、不设定时器。引擎与学习层只认逻辑 tick（每次上屏加一）；落盘由宿主在看到 `Frame.persist_hint` 后调用唯一入口 `Engine::persist()`，停用与退出时必调。`ai` 的 Scheduler 需要毫秒级 debounce 时，由宿主把单调时间戳 `now_ms` 作为事件的一部分传入，Scheduler 是按注入时间推进的纯状态机，定时器由 Swift 持有。
- 数据两层：只读 mmap 静态基座（`seed.lx` / `base.lx`）+ 内存动态学习层防抖落盘 TSV；用户永不手动导入词库。

### 6.1 跨平台共享与 `platform-only`（2026-11-07）

- `core/` 的 Rust 引擎、词库与 C ABI 全平台共享；平台 UI、生命周期、资源装载、签名与特性适配必须留在各自 `platform-only` 边界，禁止混入共享 target。
- 词库独立构建分发，App 禁止内置基础 / 扩展 / 辅助码词库与配套词表；来源仍统一为 `core/data/out`。宿主首次启动下载到各平台配置根的 `dict/base`、`dict/extensions`、`dict/auxiliary`，键盘输入路径不得联网；整体配置目录可备份迁移。执行细则见 [`docs/architecture/platform-boundary.md`](docs/architecture/platform-boundary.md) 与 [独立分发设计](docs/superpowers/specs/2026-11-13-dictionary-distribution-design.md)。

---

## 7. AI 铁律（2026-09-23 新增）

1. **Generation**：每次输入状态变化递增 generation；所有 L2 / L3 结果带 generation，不等于当前值的一律丢弃、永不渲染。
2. **Scheduler 是唯一的 AI 调度点**：负责 debounce（Track B 约 50–150 ms、Track C 约 200–500 ms 或显式触发）、取消、优先级、模型路由。禁止「每次击键起一个 AI 任务」。
3. **候选、补充与置换三种对象**（2026-10-20 v2.0 修订：原 2026-10-18 写「候选与联想是两种对象」）：L1 Candidate 按引擎顺序独占基础序列 `L1[0..n)`；L2.A 候选补充仅占首行末尾 1–2 替换槽位（`l2_replacement_slots`，默认 2），L2.B 风险约束首词置换置首位且原 L1 顺序与首项保留；**v2.0 撤销** 1018 spec 候选区上方独立联想区（`Tab` 回归逐个往后选词）；AI 仅返回 `promote` / `supplement` / `none` 结构化决策对象，决策落地由确定性本地校验器完成。候选稳定性、星标规范、上下文冻结、撤销路径与代码校验清单详情 → v2.0 规范 §2.2 + §2.3 + §2.4 + §2.5 + §8.3。
4. **Edit Transaction**：纠错与改写只回退本输入法产生的文本段，校验 generation 与光标后写回；禁止读整篇文档做 diff 重写。
5. **Provider 抽象**：业务层只认 `LanguageModelProvider` 与 `SpeechProvider`；不写死 Apple FM，不依赖任何模型版本；Apple 系统模型随 OS 变化，prompt 带回归测试。
6. **模型路由**：L2（A 候选词补充 + B 首选词置换）、L3 自动错别字纠正、L4 剪贴板一键回复都使用统一 `provider` 设置；`provider = local` 时留在设备内，`provider = cloud` 时共同通过安全输入、脱敏、授权、endpoint 与 generation 门禁。L3 另要求独立 `l3_auto_consent`，不得由旧配置迁移；L4 另要求独立的剪贴板读取授权与聊天记忆授权。新配置缺失/未知 provider 按 fail-closed 为 Local，`l2_enabled` 缺失为 false；用户显式开启 L2 后才允许云端请求。快速连续输入仍由 Scheduler 防抖且不阻塞 L1。
7. **退化**：iOS 关闭 Full Access 或任何平台断网时，至少仍是完整的 L1 输入法；端侧 L2 / L3 可用则照常。
8. **Intent Bus**：键盘、语音、剪贴板统一为 Intent 的输入源，路由到 Text Entry / Rewrite / Action；AI 功能不做成按钮集合。`/润色` 类快捷指令保留为显式意图入口之一。
9. **2026-10-17 修订（云端授权与发送门）**：统一 `provider = cloud` 使用既有 consent 文件与结构，以实际 HTTPS origin 和精确 `fieldScope = "cloud-l2-v1:composition.keys,composition.candidates,context"` 区分许可。独立 MainActor `CloudGatekeeper` 守住发送门，共享 Provider/dispatcher 的唯一 cloud slot。Cloud Endpoint/Model/Key 保存前先关闭 admission 并物理取消在途，config.json 与偏好全部成功后才推进配置/能力 revision 并重建运行快照；部分失败保持 gate 关闭与 L1。改变 origin、扩大字段范围需重新授权；不因保存配置自动授权。

---

## 8. 原生体验（铁律，来自架构笔记 §二、§六）

- **复刻对象**（2026-09-21 确认）：macOS 系统自带「简体拼音」的**候选窗、内联 preedit、快捷键**；iOS 复刻系统键盘的布局、触控与气泡。
- **方法**：截图叠加半透明像素比对（`screenshot/` 有 iPhone / iPad 原生键盘参考图），手工调到肉眼不可分。
- **不用系统 UI 控件堆叠，不引第三方 UI 库**；iOS 键盘是一块画布 + 轻量 `struct` 按键 + 自管触控路由 + 二级热区补偿 + `CAShapeLayer` 气泡对象池。
- **AI 动态热区**：底层预测放大高概率按键的感知热区，视觉保持克制。
- **iOS 扩展内存上限**因设备而异，苹果无固定承诺；以真机 `phys_footprint` 控峰值，iOS 子项目的 jetsam spike 给出本项目自己的预算。

---

## 9. 语音路由（2026-09-23 修订）

| 端 | 方案 | 理由 |
|---|---|---|
| macOS | Lingxi Voice 完整体验：Swift 采音 + `SpeechProvider`（Core ML whisper 或系统识别）→ Rust 精炼流水线（听写文本 → 意图 → 表达） | 无扩展沙盒限制，是完整 AI 语音的实验场 |
| iOS 键盘扩展 | 无麦克风权限：系统听写按钮 → 文本变化检测 → AI 精炼（Track C） | Apple 明确限制，且 HIG 不建议重复系统听写 |
| iOS 主 App | 同 macOS 完整体验 | 主 App 无扩展限制 |
| 云端语音 | 只是 `SpeechProvider` 的一种实现，由 Swift 传输；扩展端不录音、不编码 | 与 §6 一致 |

作废：Rust 内集成端侧识别、iOS 键盘扩展内借用系统识别器、iOS Pro 扩展端 VAD + 音频编码上云。

---

## 10. 工作流（铁律）

- **spec 是唯一真相**。先 brainstorm 再立 spec，spec 逐节确认后写计划，计划按任务 TDD 实施。设计变更先改 spec 并标「YYYY-MM-DD 修订」，再改代码。
- Rust 子系统、平台宿主、云端、方向与仓库治理的 spec / 计划统一放在 `docs/superpowers/{specs,plans}/`；这是文档集中位置，不再按仓库拆分。
- 计划用 superpowers `writing-plans` 格式，实施用 `subagent-driven-development` 或 `executing-plans`，代码改动在 git worktree 里做，`--ff-only` 合回 main。
- **worktree 与构建产物位置（2026-12-24 制定）**：开发分支的 worktree 只能建在本项目根目录的 `.worktrees/` 下，禁止建在用户目录、系统临时目录或其他任何位置。构建缓存与生成物留在所属 worktree 内，不得指向系统盘；测试产生的临时目录须在测试结束时删除，分支用完后清理其 worktree 与构建产物。
- 代码之外的决定（取舍、停放的发现、数据状态）记入 Claude 持久记忆、`docs/decisions/` 或 spec，不靠对话记忆。
- 提交 `<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci；不加署名行。
- 每个子项目的验收指标写进 spec 并可复现测量（引擎的样板：spec §4 + `lingxi eval`）。

---

## 11. 文档地图

| 文件 | 内容 |
|---|---|
| `AGENTS.md` | 通用 agent 宪法入口；与本文 §1 / §2 / §3 完全同步 |
| `core/CLAUDE.md` | 引擎硬约束、架构概览、命令 |
| `docs/superpowers/specs/2026-09-19-core-engine-design.md` | 引擎 v1 设计（状态行记录已合入的计划与逐处修订） |
| `docs/superpowers/plans/` | Rust 与平台实施计划 |
| `docs/superpowers/specs/2026-09-23-direction-revision-design.md` | 2026-09-23 方向修订（本文当前架构版本的设计依据） |
| `docs/superpowers/specs/` | 所有已批准 spec（含历史失效标记） |
| `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md` | **键盘输入领域当前唯一事实源**（已批准，原稿 `docs/research/Lingxi（灵犀）中文输入法.md`）；L1–L4 四层架构、最高原则 8 条、L2.A 候选补充 + L2.B 首选词置换、L3 自动安全纠错、L4 剪贴板一键回复、双拼数据分离、智能半角、候选框 UI、异步竞态、上下文与历史、隐私、性能基线、测试体系、阶段验收；本文 §3 与 §7 第 3 条以此为准 |
| `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md` | 〔2026-10-20 部分覆盖〕L1/L2/L3 行为修订；1018 引入的候选区上方联想区已被 v2.0 撤销；句界 L3 自动纠正平台能力与 `l3_auto_consent` 门禁条款仍生效；与 v2.0 规范并存时凡涉及 L2 / L3 产品语义以 v2.0 为准；cloud 接入、`fieldScope` 与云端授权与发送门见本文 §7 第 9 条 |
| `docs/superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md` | 〔2026-10-18 部分失效〕Cloud L2、即时 L1、受控纠错候选、星光、选择学习与五模块依赖；其中 rank/reorder、高置信抢首与独立 Continuation 被 1018 spec 覆盖；保留当前 key 证据、本地读音核验、Engine 受控身份、失败回 L1、脱敏与安全 gate；配套 plan 整体失效不得执行 |
| `docs/decisions/2026-10-15-track-b-cloud-l2.md` | 〔2026-10-18 部分失效〕历史决定曾把 Cloud 写为默认；当前 provider 缺失/未知/读取失败取 Local，`l2_enabled` 缺失取 false，用户显式开启后才可选 Local/cloud/Cloud；重排/续写语义由 v2.0 覆盖，仅保留设置切换、失败只退 L1 和隐私门禁 |
| `docs/decisions/2026-10-15-track-b-correction-candidate.md` | 〔2026-10-18 部分失效〕键入纠错边界、异步显示、星光与选择后学习；「完整候选重排」「高置信抢首」「独立 Continuation」被 v2.0 覆盖，仅保留候选证明/失效/测试事实 |
| `docs/eval/` | 评测基线与剪枝对比 |
| `docs/data/` | 三本词库（基础 / 类别 / 大而全）构建配方、构建报告与数据许可调查（`reports/`） |
| `docs/research/架构定位.md` | Rust / Swift 分工与 FFI 的外部分析 |
| `docs/research/AI定位.md` | 三层三轨、Intent Bus、语音约束的外部分析 |
| `docs/decisions/2026-09-23-direction-revision.md` | 四项决定与理由（短版） |
| `docs/decisions/2026-10-21-dictionary-tier-architecture.md` | 〔2026-10-21〕词库分层与数据准入决定：基础 ⊂ 类别 ⊂ 大而全的嵌套架构、裁剪预留名额、宽松许可子集范围、词频/读音来源、注册表 + 策略检查器的治理方式（流程见 `docs/governance/dictionary-management.md`） |
| `docs/decisions/2026-09-24-parked-for-later-specs.md` | 停放给后续 spec 的裁决项 P1–P3 |
| `docs/decisions/2026-09-24-phase-4-open-items.md` | 引擎分期 4 合入 main 后的开放裁决 |
| `docs/governance/` | 词库管理标准流程（`dictionary-management.md`）与数据许可红线（`licensing-redlines.md`） |
| `screenshot/` | iPhone / iPad 原生键盘参考截图 |

---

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
