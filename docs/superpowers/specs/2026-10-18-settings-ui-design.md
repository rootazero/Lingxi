# 设置 UI 设计

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：AI 相关字段的「保留」语义与开关含义按 1018 spec 更新：持久化/wire key 为 `ai_master_enabled`、`ai_response_speed`、`l2_association_enabled`、`l2_provider`、`l2_replacement_slots`（默认 2，可为 1），并新增独立 `l3_auto_consent`（不得由 L2/BYOK/旧 Track C consent 迁移；iOS 键盘扩展 v1 固定关闭）；Swift 属性名可保留但不得改变上述语义。
> - **继续有效**：已落地 settings UI 的 layout、保存设施、`lx_host_current_frame` 只读入口与现有验收记录；L2 槽位/联想区的具体布局以 1018 spec §9 为准。
> - 本文历史身份与修订记录保留；与 1018 spec 冲突处以后者为准。

- 日期：2026-10-18
- 状态：builder-check 已完成；关键行为裁决已确认；已批准，实施中。
- 起点：公开仓库 `main` @ `79e3c12`（设置 UI 与 `core/` 在独立 worktree `Lingxi-settings-ui`，分支 `feat/settings-ui-r1`）。
- 2026-10-18 实施修订：`lx_host_set_scheme` / `lx_host_set_jianpin` 保持已定的 `(host, value) -> LxStatus` 签名；为让设置页在成功变更后立即取得并渲染新帧，Task 6 增加只读 `lx_host_current_frame(host, out_frame)` 入口。该入口只返回当前 `FrameStore` 指针、不会推进 generation、不会运行维护逻辑；仍遵守下一次同一 handle 调用前复制帧内容的借用契约。
- 2026-10-18 实施修订（Task 10 验收）：§13 回填 2026-10-18 实测结果；新增 E2E `apple/macos/Tests/TrackBTests/SettingsEndToEndTests.swift`（2/2 通过），不修改生产代码。全量结果中 `cargo fmt`/`clippy` 的失败与 Swift 测试的 29 个失败方法均为本工作树既存问题，已在基线上逐一复核（见 §13）。
- 主规范关系：本文是 macOS Track A 宿主与配置系统的专题规范，是「灵犀 macOS 薄宿主」子项目的设置面设计；不放松 [灵犀项目宪法](../../../../CLAUDE.md) 与 [core 硬约束](../../../../core/CLAUDE.md) 的任何一条。`core/` 内的方案目录语义以 [多双拼方案与自定义映射设计](2026-10-02-multiple-double-pinyin-custom-mapping-design.md) 为准，本文只定义「设置 UI 如何呈现与下发方案/简拼等项」，不为引擎内部语义另立新规。

> 标注约定：每条关键结论后标【已确认】（用户已拍板，实现不得偏离）、【实现者可裁决】（本 spec 给出默认方案，实现者可自选等价实现）、【需用户决定】（列为未决，等用户拍板）。

## 1. 目标

把散落在多个存储系统、单页垂直表单里的偏好设置，收敛为单一非敏感配置事实源 + 分类侧栏 UI，并让「输入方案」「简拼开关」等直接影响 L1 引擎行为的设置可经 UI 配置、经 FFI 下发、经受控的 `Engine::set_scheme` / 运行快照入口生效，同时保持「AI 关闭 / 断网时仍是完整 L1 输入法」的铁律。

具体目标：

- **G1 单一事实源**：所有**非敏感**可持久化设置统一落到 `~/Library/Application Support/Lingxi/config.json`（`LingxiConfiguration`），消除 `UserDefaults`、`CloudAISettingsStore`、`L2SettingsStore` 多源并存；API Key 作为敏感凭据单独由 Keychain 保存，不进入 JSON。【已确认方向；字段集合实现者可裁决】
- **G2 分类侧栏**：偏好窗口改为 macOS 风格分类侧栏（左侧分类列表 + 右侧内容面板），替换当前 600×560 单列 `NSStackView` 表单。【已确认采用 A 分类侧栏】
- **G3 方案目录可配**：用户可经 UI 在「全拼 / 小鹤双拼」间切换（自然码等后续扩展在 Rust 方案目录落地后接入同一目录）。【方案目录语义以 2026-10-02 规范为准；当前引擎只实现 quanpin/xiaohe】
- **G4 简拼开关**：「简拼」是现有全拼 DAG 的 `Abbrev` 候选参与开关，不新增 `InputScheme::Jianpin`。【已确认】
- **G5 应用闭环**：设置改动经单一入口（先关 gate、落盘、再推进 revision）下发生效；方案切换走明确的 `Engine::set_scheme` 宿主控制入口，简拼等运行快照设置走版本化配置应用入口，均不进入按键 Track A 的同步热路径。
- **G6 隐私与安全**：密码框/安全输入场景、云端 L2 授权、BYOK endpoint/key 门禁等既有红线在 UI 层不放松，且 UI 显式呈现「请求会关联第三方账户」等风险。

## 2. 非目标

本文不处理，也不预设字段：

- 不重新设计 `core/` 的双拼表、方案身份和切换语义；这些由 [多双拼方案与自定义映射设计](2026-10-02-multiple-double-pinyin-custom-mapping-design.md) 定义。本文允许实现该规范已明确依赖的 `Engine::set_scheme`、方案元数据目录和简拼边开关，并定义它们如何从设置 UI 经宿主/FFI 接入。
- 不实现 Custom 双拼映射的编辑 UI（自定义方案文件格式、校验、指纹持久化均不在本文范围）。
- 不改 FFI 字节协议与内存布局的既有字段（`LxHostConfig` 等），除非 §7 明确列出的 ABI 演进项。
- 不新增云服务、不实现服务端；Cloud L2 / BYOK 的网络与授权逻辑沿用当前 main 已存在的 `CloudL2Gatekeeper` 与 dispatcher。Direct BYOK 专用 gate 若由 2026-10-17 设计另行合入，则本设置页只调用其公开应用接口，不在本 spec 假设一个当前不存在的类型。
- 不改变 Track A 本地同步、单键 p99 ≤ 5ms、AI 永不进入同步路径的约束。
- 不实现 iOS 键盘扩展的设置面（macOS 宿主先行）。

## 3. 反目标

以下行为明确禁止：

- **禁止设置 UI 直接构造引擎内部状态**：UI 只读/写配置快照，任何 `Engine::set_scheme`、运行快照应用、revision 推进、gate 开关必须经 `InputController` 单一入口，UI 不得旁路调用 `lx_host_*` 或 `EngineConfig`。
- **禁止为「简拼」新增 `InputScheme::Jianpin` 或任何新方案枚举值**（§8）。【已确认】
- **禁止把「切换输入方案」绑定到每次按键的 Track A 同步路径**：方案切换只能由设置操作显式触发，经宿主控制入口串行应用；它必须保留 `last_commit` 和 Learner，并在失败时回退原方案。
- **禁止在安全输入/密码框场景触发网络类配置变更**；本地配置可以按原子写入策略保存，但不得携带或外发当前输入内容。
- **禁止「保存配置即自动授权」**：云端 L2 / BYOK 授权与配置保存分离，授权须独立确认（沿用 save-before-publish 与既有 consent 语义）。
- **禁止在设置 UI 里显示或回显明文 API Key / token**；Authorization 不进日志、环境、正文、仓库、测试输出。

## 4. 现状问题

截至 `79e3c12` 的实际状态（本 spec 的动机）：

1. **配置多源**：`showPinyinInCandidates` 存 `UserDefaults`（`CandidateLayoutPreferences.showPinyinKey`）；Cloud 设置走 `CloudAISettingsStore`；L2 走 `L2SettingsStore`（适配器）；统一结构 `LingxiConfiguration` 已存在但未被所有项一致使用。
2. **API Key 双路径未收口**：`LingxiConfiguration.cloudApiKey`（config.json 字段）与 `LingxiConfigurationStore.saveApiKey/loadApiKey/deleteApiKey`（Keychain）并存，读写入口不一致，易漏。
3. **偏好窗口是单列表单**：`PreferencesWindowController`（`apple/macos/Sources/InputController/PreferencesWindowController.swift`）一个 600×560 窗口里用垂直 `NSStackView` 堆「拼音 / L2 / Cloud AI」三块，无分类导航，新增设置只能继续加长表单。
4. **输入方案不可配**：Swift 侧 `HostConfig`（`apple/macos/Sources/RustHostBridge/HostConfig.swift`）`scheme` 默认硬编码为 `schemeQuanpin`（=0），无 UI 入口；`LxHostConfig.scheme` 只认识 `0=quanpin`、`1=xiaohe`（`core/crates/ffi/src/host.rs:609-616`），且引擎在 `lx_host_create` 时一次性按 scheme 构造，无运行时切换入口。
5. **简拼无开关**：全拼 DAG 的 `Abbrev`（声母简拼）/`Partial`（半音节）边始终参与（`core/crates/pinyin/src/quanpin.rs`），只有 `abbrev_penalty=-3.5`、`abbrev_span_candidates=20` 两个调参项（`core/crates/engine/src/config.rs`、`constants.rs`），没有「关闭简拼候选」的布尔开关。
6. **设置项与引擎行为映射分散**：`EngineConfig::set(name, value)`（`TUNABLES` 列表）是唯一下发通道，但 Swift 侧没有把它接到偏好 UI；开关项（`correction_enabled`、`fuzzy_*`）与计数/分数项混在同一字符串接口里。

## 5. 配置单一事实源

- **唯一非敏感配置文件**：`~/Library/Application Support/Lingxi/config.json`，结构 `LingxiConfiguration: Codable`，`version: Int` 用于未来迁移；API Key 不属于此文件，由 Keychain 单独保存。【已确认方向】
- **读写入口**：非敏感配置统一经 `LingxiConfigurationStore.shared`（`load()` / `save(_:)`，`NSLock` 串行）；API Key 统一经同一 Keychain 凭据服务。其余 store 一律降级为视图/适配器，不得再持有独立持久化。
- **拟纳入 config.json 的字段**（在现有字段基础上补齐，字段名实现者可裁决）：

| 分组 | 字段（拟） | 现有对应 | 状态 |
|---|---|---|---|
| 基础输入 | `inputScheme`（字符串 id，如 `quanpin`/`xiaohe`） | 无（Swift 硬编码） | 新增 |
| 基础输入 | `jianpinEnabled`（简拼开关，见 §8） | 无（引擎恒开） | 新增 |
| 基础输入 | `showPinyinInCandidates` | `UserDefaults` | 迁入 |
| 基础输入 | `inputModeSwitchKey` | 已有 | 保留 |
| 中英标点 | `chinesePunctuationMode` / `englishPunctuationMode` | 部分实现 | 补齐 |
| L2 | `aiEnabled` / `continuationEnabled` / `l2ProviderMode` / `correctionTailSlots` / `aiResponseSpeed` | 已有 | 保留 |
| Cloud | `cloudEndpoint` / `cloudModel` | 已有 `cloudEndpoint/cloudModel/cloudApiKey` | Endpoint/Model 写入 config；API Key 只入 Keychain，`apiKeyConfigured` 从 Keychain 运行时派生 |
| Consent | `l2Consent`（含 BYOK origin/scope/policyRevision） | 已有 | 保留 |

- **API Key 落点**：按项目宪法 §5（2026-10-17 BYOK 修订），Keychain 是 API Key 的唯一敏感凭据来源；`LingxiConfiguration` 不再包含可编码的 `cloudApiKey` 或持久化的 `cloudApiKeyConfigured` 字段，配置页的已配置状态由 Keychain 读取结果即时派生。`CloudAISettingsStore.load/save` 必须改为通过统一凭据服务读写 Keychain；保存/删除失败时保持云端 gate 关闭并报告失败。
- **配置来源优先级**：非敏感设置读取 `config.json`；API Key 和已配置状态读取 Keychain。`UserDefaults` 里的旧键只在首次迁移时读取一次后删除（§12）。
- **revision 语义**：沿用既有 `config_revision` / `capability_revision`，任何「影响运行快照」的变更（方案、简拼、L2 mode、endpoint/model/key）都推进 revision 并触发运行快照重建（§9）。

## 6. 输入方案目录

- **目录语义以 2026-10-02 规范为准**：`InputScheme` 将演进为 `QuanPin | DoublePinyin(DoublePinyinScheme)`，内置双拼含 `Xiaohe / Ziranma / Microsoft / Sogou`，另支持 Custom。**当前 `main` 尚未实施该规范**；P2 必须显式依赖并先完成该规范中方案元数据、`canonical_name()`/`protocol_key()` 及 `Engine::set_scheme` 的核心任务，再接入 Swift 设置页。
- **UI 目录项**（初版）：
  1. 全拼（`quanpin`）——默认。
  2. 小鹤双拼（`xiaohe`）。
  3. 自然码（`ziranma`）——占位灰显，标注「待引擎支持」，切换时提示不可用。【实现者可裁决】
  4. 后续扩展（微软、搜狗、自定义）——预留槽位，不渲染空入口。
- **目录项的唯一 id 是 Rust 方案元数据的 `canonical_name()` / `protocol_key()`**（内建方案使用公开协议键，如 `quanpin`、`xiaohe`、`ziranma`），UI 不硬编码数字编码；数字编码只属于 FFI 边界。
- **每项展示**：中文名 + 可选说明（如「小鹤：两键一音，vi 键位」）。方案名称与说明文案实现者可裁决，但不得引入新英文产品名（宪法 §3）。
- **方案与简拼的关系**：简拼（Abbrev）是全拼 DAG 的概念；双拼方案的末尾单键也有 `Abbrev` 边（`pinyin/src/shuangpin/mod.rs`）。本 spec 已确认开关只影响全拼声母 `Abbrev`，不影响双拼末尾单键；该语义不得在实现中扩大。

## 7. Rust / Swift / FFI 边界与 ABI 演进

分层不变：Swift 掌握平台与 UI，Rust 掌握引擎与编排；唯一 C ABI 边界在 `core/crates/ffi`，`cbindgen` 导出。设置相关的落点：

- **Swift → Rust 下发与方案切换**：初次创建 host 时仍通过 `LxHostConfig.scheme` 传入方案；运行中的方案切换必须新增宿主控制入口（例如 `lx_host_set_scheme(handle, scheme)`），由 Rust 调用 2026-10-02 规范 §8 定义的 `Engine::set_scheme(&mut self, scheme: InputScheme) -> Frame` API。该 API 当前尚未在 `main` 实现，P2 必须先完成其核心实现及测试，再接入 Swift。切换保留 `last_commit`、Learner、学习数据和词典，只清空未上屏 composition 及其派生 lattice/preedit/candidates；同一行为方案必须是真正 no-op。方案切换不得通过销毁/重建 host 实现，也不得丢失首词上下文。成功变更入口只返回状态码时，Swift 随后调用只读 `lx_host_current_frame(host, out_frame)` 获取已发布帧；该读取不推进 generation、不调用 `maintain`，Swift 在同一 handle 的下一次调用前完成深拷贝。
- **简拼开关下发机制固定为独立语义**：`EngineConfig` 持有 `jianpin_enabled`（或同义命名），`EdgeOptions` 增加 `abbrev` 位；二者由 FFI 的版本化尾部字段传入。不得复用 `abbrev_span_candidates` 或 `abbrev_penalty` 表达关闭简拼，因为它们会影响 `Partial` 候选或只改变排序而不移除 `Abbrev` 边。
- **ABI 演进规则**：`LX_ABI_VERSION` 继续服务于现有 `LxEvent`、`LxFrame`、`LxSliceRequest` 等公共结构；新增 `LxHostConfig` 专属的 `LX_HOST_CONFIG_VERSION`，旧 version 1/size 48 调用方仍可用，新 version 2/size 56 在尾部增加 `jianpin_enabled: u32`（偏移 48，0/1）。`read_config` 必须按声明 size 逐字段读取，接受 48 或 56，禁止读取声明边界外的字段；未知版本、过小 size、字段未完整包含时返回结构化错误。Swift `HostConfig` 与 Rust 镜像同步升级，但旧宿主缺字段时默认简拼开启。方案数字编码只在 Rust `scheme_from` 一处定义。
- **Rust 不读时钟、不起线程、不联网**：设置本身不含任何网络或定时语义；debounce/取消/重试属于 AI Scheduler 与 Swift 提供方，不在本文。
- **Swift 不持有引擎内部状态**：UI 不缓存 `EngineConfig`，只持有「待应用配置快照」；生效以 `InputController` 回读的 `config_revision` 为准。

## 8. 简拼语义

- **定义（已确认）**：「简拼」＝现有全拼 DAG 的 `Abbrev` 候选参与开关，**不新增 `InputScheme::Jianpin`**，不新增方案枚举。
- **现状**：全拼 `quanpin::edges_at` 对每个起键产出 `Exact` / `Abbrev`（声母简拼，如 `h`、`zh`）/ `Partial`（半音节，如 `ha`）边；`Abbrev`/`Partial` 边恒参与，受 `abbrev_penalty`、`abbrev_span_candidates` 调节，但无可关闭入口。
- **开关语义**：开启时与现状一致；关闭时只禁止全拼 DAG 生成 `Abbrev`（声母简拼）边，保留 `Partial`（末尾半音节）边，双拼末尾单键行为也不受此开关影响。该作用域已确认，不能在实现时扩大。
- **实现落点**：见 §7 固定的独立语义机制。验收必须只针对 `Abbrev` 的独有边：关闭后全拼的声母简拼边消失，`Partial` 边仍存在，双拼末尾单键回归保持；开启后恢复 `main` 基线。
- **不改变**：`abbrev_penalty`、`abbrev_span_candidates` 仍作为独立调参项保留（`--tune` 路径），设置 UI 的「简拼开关」只做二值开关，不暴露调参滑杆（初版）。

## 9. 应用策略

- **单一应用入口**：所有「影响运行快照」的设置在 `InputController` 内走同一 `applySettings(_:)`：① 关闭 admission/gate 并物理取消在途（Cloud 侧沿用既有 gatekeeper / dispatcher 语义）；② 写 `config.json` 与必要的 Keychain 凭据；③ 全部持久化成功后才推进 revision 并应用运行快照；④ 部分失败保持 gate 关闭 + L1，UI 提示失败，不假称跨存储原子回滚。
- **分级应用**：
  - **纯 UI 项**（`showPinyinInCandidates`、`aiResponseSpeed` 展示位）：落盘即生效，无需重建引擎。
  - **需经方案切换入口应用的项**（`inputScheme`）：通过宿主控制入口调用 `Engine::set_scheme`，保留 `last_commit`/Learner，只清理未上屏组合；不销毁 host，不重新加载词典。`jianpinEnabled` 通过同一运行快照应用入口更新 `EngineConfig`，其 ABI 缺省值为开启。
  - **L2/Cloud 项**（`l2ProviderMode`、endpoint/model/key、consent）：沿用 save-before-publish 与既有 gatekeeper / dispatcher 闭环，本文不新增门禁。
- **失败回退**：`Engine::set_scheme` 或运行快照应用失败时回退上一有效快照并提示；字典、学习路径和 `last_commit` 不应因方案切换丢失；`LxHostConfig` 版本/大小不匹配走结构化错误（`LXStatusCode`），不 panic。
- **学习数据不因方案切换丢失**：学习以文本为键，方案切换不影响 `FileLearner` 落盘；原 host 保留同一 `learnDir` 与 `last_commit`。
- **持久化提示**：引擎 `persist()` 仍由宿主在 `Frame.persist_hint` / 停用 / 退出时驱动，设置 UI 不直接调 `persist`。

## 10. 分类侧栏页面

采用「A 分类侧栏」：左侧 `NSSourceList`（或 `NSTableView` + sidebar 风格）+ 右侧内容 `NSView` 切换。分类与各页项如下（分类名与项归属实现者可裁决，侧栏结构本身【已确认】）：

| 分类 | 页面项 | 说明 |
|---|---|---|
| 通用 | 输入方案（全拼/小鹤/自然码灰显/…） | §6 目录 |
| 通用 | 简拼开关（默认开） | §8 |
| 通用 | 在候选窗显示拼音 | 迁自 `UserDefaults` |
| 中英文 | 中英切换键（Shift/Ctrl/CapsLock/禁用） | `InputModeSwitchKey` |
| 中英文 | 中文标点全角/半角、英文标点全角/半角 | `PunctuationMode` 两份 |
| AI（L2） | AI 总开关、续写开关、L2 模式（本地/云端）、纠错尾槽 | 现有 L2 控件 |
| AI（Cloud） | Endpoint / Model / API Key / 响应速度 | 响应速度与 Cloud 设置共用保存入口，避免跨页保存语义不一致 |
| 隐私与授权 | consent 状态行 + 授权/撤回（BYOK origin、fieldScope、风险提示） | 现有 consent 控件 |

- **隐私与授权页**（对照宪法 §6a.9 / 2026-10-17 BYOK 修订）必须显式显示：目的主机（HTTPS origin）、精确 `fieldScope` 字符串、用途、以及「请求会关联你的第三方账户」风险；撤回许可、模型/endpoint/凭据变更立即取消旧请求。【已确认红线】
- **2026-10-18 实施修订**：响应速度控件归入 AI（Cloud）页，与现有 `saveCloudSettings` 共享同一持久化入口；AI（L2）页只保留 L2 路由与运行快照设置。
- **LSUIElement 焦点**：沿用 `PreferencesWindow.canBecomeKey/canBecomeMain` 与激活策略切换逻辑（现有实现），侧栏化后不回归文本框焦点与粘贴。

## 11. 安全 / 隐私

- 密码框/安全输入：设置窗口打开期间禁止下发任何网络类变更；本地非敏感配置仍可按原子写入策略保存，不能携带当前输入内容。
- API Key：不回显（空占位）、不进日志/正文/环境/仓库/测试输出；Keychain 是唯一实际凭据来源，`config.json` 只保存非秘密配置状态。
- BYOK/Cloud：授权与保存分离；endpoint 白名单与 `fieldScope` 精确匹配沿用当前 main 的 `CloudL2Gatekeeper` 及实际已合入的传输/发送门接口；Direct BYOK 的专用 gate 以其实际合入类型为准，origin 或 scope 变化须重新授权。
- 本地脱敏：设置 UI 不收集、不上传用户画像；config.json 只在设备。
- 剪贴板：粘贴 API Key 属用户主动操作，不受「只嗅探状态」限制，但不得写入任何日志。

## 12. 迁移与回滚

- **首次迁移**：读到 `UserDefaults` 旧键（定义于 `CandidateLayoutPreferences.showPinyinKey`，读取点在 `CandidateLayout.swift`）时写入 config.json 一次并删除旧键；`CandidateLayoutPreferences` 的读路径以及 `PreferencesWindowController` 的写/回填路径都必须改从 `LingxiConfigurationStore` 读取和保存。`CloudAI.swift` 中 `CloudAISettingsStore.load/save` 对 `config.cloudApiKey` 的读写点也必须改为统一 Keychain 凭据服务。旧 JSON 中的 API Key 只允许一次性迁入 Keychain，成功后原子删除秘密字段。迁移完成后所有运行路径都只读新的来源。
- **版本化**：`LingxiConfiguration.version` 递增触发结构化迁移；未知字段 `decodeIfPresent` 容忍缺省，未知枚举回落默认。
- **回滚**：保存失败不产生半写（`Data.write(.atomic)` 原子写）；「应用」失败回退上一有效配置快照；跨存储无假原子回滚（§9）。
- **config.json 校验失败**：加载失败回落 `LingxiConfiguration.default`，不阻塞输入法启动（L1 照常）。

## 13. 测试与验收指标

- **单元**（Swift `apple/macos/Tests/`）：
  - `LingxiConfiguration` 编解码往返 + 缺省回落 + 版本迁移；旧 JSON 明文 API Key 迁入 Keychain 后不再写回 JSON。
  - `HostConfig`/`LxHostConfig` 构造：方案协议键、版本化 size 前缀、新增简拼字段缺省值与超界拒绝。
  - 候选窗 `CandidateLayoutPreferences` 与 `PreferencesWindowController` 的迁移回归：`showPinyinInCandidates` 只从 config.json 读写，旧 UserDefaults 键删除后仍能正确显示/隐藏。
  - 分类侧栏页面项与目录项 id 映射（`quanpin`/`xiaohe`/占位灰显）。
  - 简拼开关 → `EdgeOptions`/`EngineConfig` 的映射（Rust 侧 `engine`/`pinyin` 测试）。
- **Rust 回归**（`core/`）：
  - `pinyin`：简拼关闭后全拼 `edges_at` 不产出 `Abbrev` 边，但仍产出 `Partial`；双拼末尾单键行为不变；开启后恢复。
  - `engine`：`Engine::set_scheme(&mut self, scheme: InputScheme) -> Frame` 在方案行为变化时清空未上屏组合但保留 `last_commit`、Learner 和 tick，在行为相同方案间是真正 no-op。
  - `ffi`：`scheme_from`、方案切换宿主入口与 version 1/2 size 前缀兼容测试。
- **验收指标**（可复现）：
  1. 关闭简拼后，专门针对声母单键 `Abbrev` 的 golden case 不再生成该边；同一输入的 `Partial` 仍存在，双拼末尾单键回归与 `main` 一致；开启后恢复。
  2. 全拼↔小鹤切换：切换经 `Engine::set_scheme` 后，未上屏组合清空、`last_commit` 与 Learner 保留，后续首词上下文与切换前一致；行为相同方案切换返回真正 no-op。
  3. 非敏感设置只存 config.json：`defaults read` / 各旧 store 文件不再出现设置值；API Key 只存在 Keychain，日志/测试输出不出现秘密；候选窗显示拼音设置在迁移后仍然生效。
  4. `cargo fmt --check` / `clippy -D warnings` / `test` 全绿；Swift 编译通过、既有 Track B/C 测试不回归。
  5. AI 关闭 / 断网时 L1 候选与设置 UI 均完整可用。

### 2026-10-18 实施实测结果（Task 10）

实施产物：新增 `apple/macos/Tests/TrackBTests/SettingsEndToEndTests.swift`，全部使用 `ConfigTestSupport` 临时 `config.json` + 内存 Keychain + 隔离 `UserDefaults` suite；面板 `readPreferences` 也显式注入隔离来源。`swift test --filter SettingsEndToEndTests`：2 passed / 0 failed。

1. **简拼关闭（指标 1）——通过（Rust 自动化）**：`cargo test --workspace` 全绿，其中 `quanpin::tests::jianpin_disabled_suppresses_abbrev_keeps_partial`、`engine::tests::jianpin_disabled_suppresses_abbrev_edges_through_the_engine`、`engine::tests::jianpin_disabled_keeps_full_pinyin_and_partial_edges`、`shuangpin::tests::trailing_key_stays_abbrev_when_quanpin_jianpin_is_off` 通过；`host::tests::host_config_v1_default_jianpin_on` 与 `set_jianpin_ffi_roundtrip` 通过。真实候选窗人工观察未做。
2. **全拼↔小鹤（指标 2）——通过（Rust 自动化 + E2E）**：`engine::tests::set_scheme_clears_composition_keeps_context`、`engine::tests::set_scheme_noop_same_scheme`、`host::tests::set_scheme_ffi_roundtrip` 通过。E2E 另验证默认配置 → `applySettings(scheme: "xiaohe", jianpin: false)` 的磁盘字段、setter 顺序 `[setScheme(xiaohe), setJianpin(false)]`、先落盘后下发、setter 调用期间运行镜像仍为旧值、成功返回后才发布新镜像，以及下一次 HostConfig 初始化/激活读取路径。
3. **单一事实源（指标 3）——部分通过**：E2E 证明 `showPinyinInCandidates` 的旧 `UserDefaults` 键只从注入 suite 迁移、迁移后删除旧键、之后读写只经临时 `config.json`，且不改其它字段；`HostSupportTests` 覆盖 API Key 只在 Keychain 的编码/迁移路径。未执行真实机器的 `defaults read` 与安装副本检查。
4. **工程门禁（指标 4）——部分通过**：`cargo test --workspace` 1258 passed / 0 failed / 3 ignored；`swift build --build-tests` 通过（0 warning）。`cargo fmt --all --check` 失败，剩余 11 个 diff 全部在未被本分支修改的 `core/crates/ffi/tests/cloud_l2_end_to_end.rs`；Task 4 导出排序所在的 `core/crates/ffi/src/lib.rs` 已在最终修复中格式化。`cargo clippy --all-targets --all-features -- -D warnings` 失败于既存 `core/crates/engine/tests/navigation_perf.rs:420/421/424/428/432`（5 处 `needless_borrow`）。`swift test` 共 692 tests、6 skipped、29 个失败方法（55 个断言失败）；移除新增 E2E 文件后基线为 690 个 tests、同样 29 个失败方法（TrackB 124 vs 126 tests，同为 35 个断言失败），失败集合完全一致：`AIHostBridgeFFITests`（5）、`CloudL2DirectIntegrationTests`（6）、`CloudL2DirectOwnCommitTests`（1）、`CloudL2DirectSettingsTests`（2）、`InputControllerV2UITests`（10）、`CloudL2SafetyTests`（1）、`L2SettingsStoreTests`（1）、`KeyEventNormalizerTests`（4）。
5. **AI 关闭 / 断网（指标 5）——未验证（GUI/真机）**：本环境无 IMK/GUI 运行夹具，未做真实输入法进程、断网与安全输入场景的手工验收。

导航 bundle 门禁：brief 中的 `bash apple/macos/Scripts/verify-navigation-bundle.sh --require-signature` 缺必填 `--bundle`，实测退出码 2（`用法错误: 缺少 --bundle`）；本 worktree 无 `Lingxi.app`，且 `core/data/out/seed.lx` 与 `NOTICE-seed.txt` 缺失，无法构建 bundle。可独立执行的子检查均通过：`--check-executable apple/macos/.build/debug/LingxiHost` PASS（含头文件声明的全部 `lx_*` 符号）；`--check-archive --archive core/target/release/libffi.a` PASS。完整 bundle/签名验收**未运行**。

## 14. 阶段拆分与未决事项

### 阶段拆分（建议，实现者可裁决顺序）

1. **P0 单一事实源 + 迁移**：统一 config.json，清 `UserDefaults`/旧 store，补 `inputScheme`/`jianpinEnabled` 字段。
2. **P1 分类侧栏 UI 骨架**：`NSSplitView` 侧栏 + 内容面板，迁移现有三块控件到对应页。
3. **P2 方案目录与切换**：全拼/小鹤可切换，复用 `Engine::set_scheme` 的保上下文路径；自然码灰显占位。
4. **P3 简拼开关**：`EngineConfig`/`EdgeOptions`/版本化 FFI 最小侵入改动 + UI 开关 + 回归。
5. **P4 中英文与标点补齐**：切换键 UI、中文全角标点、数字后自动半角。规则已确认：中文模式的中文标点默认全角；ASCII 字母和数字始终半角；英文模式标点半角；`Ctrl+.` 继续切换当前标点宽度。

### 未决事项（需用户决定）

无。P4 的中英文与标点规则已在阶段拆分中明确。

### 实现者可裁决

- 简拼下发的具体机制（`EngineConfig` 布尔开关 + `EdgeOptions.abbrev` 位的等价实现），但不得改变已确认的作用域。
- 分类名、页面项归属、目录项文案（§6、§10）。
- 迁移严格度与旧 store 清理时机（§12），但最终来源必须符合 Keychain/API 配置分离规则。
- 阶段顺序与灰度（§14）。

## 15. 完成定义（Done）

- config.json 成为唯一非敏感持久事实源，迁移完成且旧非敏感源无残留；API Key 单独由 Keychain 保存。
- 分类侧栏可切换全部页面，LSUIElement 焦点/粘贴不回归。
- 全拼↔小鹤切换经 `Engine::set_scheme` / FFI 宿主控制入口生效，保留首词上下文和 Learner；自然码等未落地项灰显且不误下发。
- 简拼开关经引擎生效，关闭后 `Abbrev` 候选不参与、开启后与基线一致，且未新增任何 `InputScheme` 变体。
- 隐私/授权页显式展示 BYOK 风险，授权与保存分离，安全输入场景不触发网络类变更。
- P4 按已确认的内容类型规则处理中文标点、ASCII 字母/数字和英文标点，`Ctrl+.` 保留为当前标点宽度切换入口。
- §13 的 Rust/Swift 测试全绿，验收指标 1–5 可复现测量。

## 16. 交付状态说明（State the Negative）

本文**未做**：

- 未修改任何产品代码（`core/` 与 `apple/` 均只读调研）；未运行实现。
- 未落地简拼开关的引擎/FFI 改动（待实施）；未落地输入方案目录的 Rust 侧 `DoublePinyinScheme` 扩展（依赖 2026-10-02 规范另行实施）；未落地 `Engine::set_scheme` 的 FFI 宿主控制入口；
- 未验证 Swift 侧既有 Track B/C 测试在侧栏化后的回归情况（未运行）；
