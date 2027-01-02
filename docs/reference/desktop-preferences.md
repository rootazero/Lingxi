# Windows 桌面偏好设置逐项对照

2027-01-01 修订。按 [设计 §3](../superpowers/specs/2027-01-01-nsh-desktop-candidate-parity-design.md) 和 [Windows 基线](../superpowers/specs/2026-11-25-windows-macos-preferences-parity-design.md) 对照 [macOS 类别](../../apple/macos/Sources/InputController/PreferencesCategories.swift) 与 [装配及动作](../../apple/macos/Sources/InputController/PreferencesWindowController.swift)。Windows 入口为 [Preferences](../../nsh/desktop/Preferences.tsx) 和 [Workbench](../../nsh/desktop/Workbench.tsx)，字段见 [Windows 配置](../../platform-only/windows/src/types.rs) 和 [AI 配置](../../platform-only/windows/src/ai.rs)。

2027-01-02 修订。输入预览失去前台捕获后仍可走基础 L1。看到「已提交」只表示预览回显。核实写入时，使用启用历史和学习的隔离宿主，核对整个组合的捕获证明、预览输出回执、历史条数和重开读回。后台回退的空白测试目录应保持零条、零活跃天。此检查不涵盖向外部应用上屏。Windows 上 NSH 0.12.0 的模拟按键可以返回成功却没有进入预览的窗口子类。验收时从可见的普通权限窗口启动，使用 `Independent` 核对独立输入和读回，用 `Verified` 复跑完整前台用例。见[复跑步骤](../../platform-only/windows/README.md#independent-delivery-and-readback-on-windows-test)及[分项实测](../eval/2027-01-02-windows-foreground.md)。

默认 820 × 600，最小 780 × 540，见 [NSH 窗口配置](../../nsh/desktop/nsh.json)。[逐页实测记录](../superpowers/verification/2027-01-01-nsh-desktop-candidate-parity.md)区分原生窗口、离屏测试与缺口。

表中默认值指新安装。除标为草稿、只读或明确操作外，开关、选择及滑块松开立即经 `applySettings` 保存。显示宿主返回值，写盘失败显示原因，离线发布失败在高级页重试。切页只挂载当前正文，草稿保留，清理、覆盖和授权确认失效。隐私和 AI 设置只作用于输入预览，Windows 系统输入法仅使用已发布的离线配置。测试名均相对 `nsh/desktop`，每页通用检查见 `Preferences.test.tsx`、`NativeUi.test.tsx`，配置重开见 `native.test.ts`。

## 1 通用

|分组与控件|值域、默认与字段|生效、反馈与验证|
|---|---|---|
|候选 · 翻页键|`pagingKeys` 默认两组，可只用 `- =`、`[ ]` 或仅方向及 Page Up/Down|组合时按启用的键组执行[横排展开、移动与翻页](../architecture/desktop-candidate-navigation.md)，见 `Workbench.test.tsx`|
|隐私与按应用控制 · 隐私模式、暂停学习|`privacyMode`、`learning_paused` 默认关|前者阻止 AI、录音和历史等，后者暂停学习，离线输入保留|
|主动选词调频次数|`selection_threshold` 关闭或 1–4 次，默认 2|下一次组合按主动选词计数，未保存有提示|
|灵犀输入预览 · 禁用 AI、禁用学习、禁用输入历史|`workbenchDisableAi`、`workbenchDisableLearning`、`workbenchDisableHistory` 默认关。禁用 AI 的 TypeScript 字段 `workbenchDisableAi` 绑定 Rust `workbench_disable_ai`，持久化 JSON 键为 `workbenchDisableAI`|仅预览，Windows 无 macOS 应用标识列表，不收集其他应用记录|
|历史记录 · 记录输入历史、保留期限、条数上限、容量上限|`workbenchHistory` 下 `enabled` 默认关，`ttlDays` 7/14/30/60/90 默认 30，`maxRecords` 100/500/1000/2000/5000 默认 1000，`maxMib` 1/5/10/25/50 默认 10|只保留允许记录的预览原始候选，隐私时提示暂停。刷新历史计数读取条数和字节，存储失败显示错误|
|清空输入历史、清除学习统计、清除个人表达|独立确认或取消，无默认破坏动作|分别调用历史清理、`clearLearningStatistics`、`clearPersonalExpressions`。切页、宿主状态变化撤销意图，见 `switchPageClearsConfirmation` 和外部刷新测试|

## 2 候选窗口

|分组与控件|值域、默认与字段|生效、反馈与验证|
|---|---|---|
|候选数量 · 本地候选数|`page_size` 5–8 默认 8|本地首行上限，独立保存，失败回退或提示重试|
|AI 补充候选数|`l2_replacement_slots` 1–2 默认 2|独立保存，不提交 AI 草稿或请求。AI 关闭仍保留值，见 `candidateCountsOnlyInPanel`|
|布局 · 排列方向、本地候选宽度|`candidateOrientation` 默认横排，可竖排。`candidateHorizontalWidth` 280–800 默认 398|预览和已发布的系统布局。竖排禁用宽度并保留原值，见 `pageDefaults` 和滑块松开测试|
|显示拼音、外观|`showPinyinInCandidates` 默认关，外观只读|候选拼音行随开关，预览跟随系统，未提供单独主题。明暗主题用 `app.setColorScheme` 测试|

## 3 中文输入

|分组与控件|值域、默认与字段|生效、反馈与验证|
|---|---|---|
|输入方案 · 输入方式、双拼方案、简拼、应用输入设置|`inputScheme` 默认全拼，双拼可选小鹤、自然码、微软、搜狗、智能 ABC、拼音加加、紫光。`jianpinEnabled` 默认开|三者为草稿，应用后进入本地解码，显示实际方案。失败保留宿主状态，见 `chinese_input_draft_applies_only_on_apply`|
|候选类型 · 英文候选、Emoji 候选|`english_candidates_enabled`、`emoji_candidates_enabled` 默认开|缺库时点「管理词库」进入词库页检查更新，其他错误保留详情，基础候选可用|
|模式与标点 · 中英文切换键|`inputModeSwitchKey` 默认 Shift，可选 Control、Caps Lock、已禁用|物理键切换，大小写由 Windows 保持，失败按返回状态显示选中项|
|中文标点、英文标点、智能标点|`chinesePunctuationMode` 默认全角，`englishPunctuationMode` 默认半角，均可切换。`smartPunctuationEnabled` 默认开|本地标点处理。Windows 未提供独立的按应用半角例外编辑器|
|输入工具与空格 · 汉字与拉丁字母、汉字与数字间空格，日期与时间候选，全拼 v 快捷入口|`spacingHanLatin`、`spacingHanDigit` 默认关，`dateTimeCandidatesEnabled`、`vShortcutsEnabled` 默认开|本地排版、日期及 v 工具，目录缺失显示原因。自动剪贴板历史仅限 macOS|
|辅助码 · 启用、显示注释、删除最后一码后保留、触发键|`auxiliary.enabled`、`showAnnotations` 默认关，`keepEmpty` 默认开，`trigger` 默认分号，另选逗号、斜杠、冒号、问号、反斜杠、减号、等号|本地过滤与注释。管理辅助词库跳转词库，缺表可主动下载笔画表，见 `OptionalDictionaries.test.tsx`|

## 4 模糊音

声母依序为 z/zh、c/ch、s/sh、n/l、f/h、r/l，韵母为 an/ang、en/eng、in/ing、ian/iang、uan/uang。每对为独立开关，默认关，分别对应 `fuzzyMask` 位 0–10 及 `fuzzy_z_zh` 至 `fuzzy_uan_uang` 的同名字段。每次立即提交，共享查询通过 `ffi_host.rs` 转换。生效状态显示开启数，无项时显示未启用，清空一次提交 0。失败按宿主返回值恢复。见十一项位映射与 `fuzzy status follows selection and clear`。

## 5 云服务

|分组与控件|值域、默认与字段|生效、反馈与验证|
|---|---|---|
|AI 与云服务 · 启用 AI、AI 响应速度|`ai_master_enabled` 默认关，`ai_response_speed` 默认极速，可选平衡、深度|草稿，保存 AI 设置后作用于已知预设。自定义服务使用通用参数|
|候选增强 · 启用 AI 候选增强、AI 模式、本地服务地址、本地模型|`l2_enabled` 默认关，`provider` 默认本地，可选云端。本地 `localEndpoint` 默认 `http://127.0.0.1:1234/v1/chat/completions`，`localModel` 默认 `local-model`|保存候选增强设置限定 L2，保留云端草稿。不可用、超时、无授权均保留本地候选|
|主动补查|固定 Ctrl + /，也可点输入预览的 AI 补查|预览聚焦且存在中文组合时调用 `manualLookup`，由宿主判定资格。显示处理中、没有新增、不可用或失败，旧代次清除。未提供 macOS 的录制和单独关闭，展开规则另由候选交互实现。见 `Workbench.test.tsx`|
|自动句界纠错 · 启用自动句界纠错|`l3_auto_consent` 默认关|保存 AI 设置，仍需原生输出证明、精确授权，失败不改原文|
|第三方服务 · 云端服务地址、云端模型、API key、清除密钥|`cloudEndpoint` 默认 `https://api.deepseek.com`、`cloudModel` 默认 `deepseek-flash`、`cloudApiKey` 默认空|仅保存 AI 设置提交草稿，密钥不回显，错误显示且不自动授权|
|测试连接、获取模型、选择模型|显式操作，地址无效或检查中禁用|校验后请求目标，显示响应或错误。选中仅改草稿，切页不发请求|
|授权云端候选增强、自动纠错、显式改写，确认、取消、撤销|`l2Consent` 默认无，按目标和用途隔离|仅对已保存地址确认，变更或撤销关闭旧授权。预览授权不授予系统输入法，见 `Preferences.test.tsx` 的授权与草稿用例|

## 6 语音输入

2027-01-02 修订。本表仅描述 Windows Workbench。macOS 使用独立的[语音输入设置](../voice-input.md)，默认 Fn/Globe，支持系统识别、本地小模型（实验）和云端识别。前两档分别记忆 AI 润色，云端识别单独配置录音授权并只用服务终稿。Windows 的 F8/F9 和手动确认流程保持不变。

|分组与控件|值域、默认与字段|生效、反馈与验证|
|---|---|---|
|启用语音输入、预览关闭延时|`voice.enabled` 默认开，`voice.overlayDismissMs` 10/15/20/30 秒，默认 15 秒|隐私或关闭时禁止开始。未确认的临时文本超时清除|
|快捷键、恢复默认、重试快捷键|`voice.windowsPreviewKey` 默认 F8，可选 F9。恢复写 F8，重试打开输入预览并聚焦拼音框|仅聚焦拼音框或按住说话控件时按下开始、松开结束，失焦取消。组合键冲突提示，系统抢占无法检测，换键或手动开始、结束。见 `voiceWorkbench.test.tsx` 与 `native.test.ts` 重开|
|识别语言、模型、录音状态、打开 Windows 麦克风设置|宿主只读，本地简体中文，模型由宿主验证，润色和云端识别不可用|拒绝、模型缺失及设置打开失败显示原因。预览可取消或确认插入，不模拟系统键入。无全局录音及 macOS Fn/Globe 注册|

## 7 词库

|分组与控件|值域、默认与字段|生效、反馈与验证|
|---|---|---|
|词库初始化与更新 · 自动检查、自动下载|更新策略 `automaticChecks` 默认开，`automaticInstall` 默认关|宿主更新服务独立保存，非按键路径。无来源、损坏、版本不兼容或下载失败显示状态|
|立即检查、下载更新、取消下载、忽略此版本、回退上一版|检查中不重复，存在新版可下载，撤回版不可忽略，可回退时启用回退|显示进度，输入结束后生效。丢表须确认或暂不更新，见 `DictionaryUpdates.test.tsx`|
|词库与方案 · 状态、路径、诊断信息|只读，默认收起原始 ID 和方案编号|显示实际生效与待应用项、来源、词条、校验值、路径。缺库时引导导入或重新检查|
|导入基础、扩展词库，选择基础、启用扩展、导出、确认覆盖或取消|宿主文件对话框，基础单选，扩展多选，生效项可导出|库清单独立保存，失败可重试，等待空闲时标明待应用。词库独立分发，见 `Workbench.test.tsx`|
|可选扩展与辅助词库 · 下载、更新、停用、许可证、删除及确认|按清单和磁盘状态提供，辅助表单选或不使用|下载不改变选择，显示许可、错误和删除确认。无授权表由用户自行导入|
|辅助词库 · 组词规则、导入辅助词库|本次导入 `rule` 默认无，可选首尾码或笔画|导入对话框提交规则。无单独的兼容模式开关，须导入宿主支持的格式，见 `OptionalDictionaries.test.tsx`|

## 8 统计

使用统计按今天、最近 7 天、累计显示汉字、中文词、英文词和上屏次数。累计概览显示折合书本数、首次记录和活跃天数。英语词汇显示见过、看熟、上屏过、直接打出及本周新见，熟悉阈值 3。CEFR 按 A1 至 C2 显示词表、见过、看熟和上屏过。本机数据显示学习目录、文件数和容量。进入和刷新统计调用 `workbenchStatistics`，只读，无记录为 0，存储或词表不可读分别提示，系统输入不采集。学习维护入口在通用页。见 `statistics distinguish zero input from unavailable storage`。

## 9 高级

系统输入法显示发布结果，失败时重试发布，已发布不代表当前应用已采纳。文件位置通过宿主打开配置文件位置或数据目录，缺文件或系统错误显示原因，不显示配置内容，无宿主时明确不可用。请求调优只读，不支持自定义参数，可在云服务改响应速度。真实打开仅由用户主动触发。`NativeUi.test.tsx` 只验证隔离文件、目录的解析结果与缺文件提示，不启动资源管理器。

## 10 关于

版本和构建号来自 `appInfo()`，许可列出 MIT、第三方词库及 CEFR 词表信息，更新只读显示当前版本无自动更新通道。无保存动作，见 `about_reads_build_version`。
