# macOS Cloud AI Preview Prototype 设计记录

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：本原型预览所定义的 L2/L3 产品行为（重排、续写预览、手动触发）不再定义当前行为；不得据此恢复 rank/reorder 或独立 Continuation。
> - **继续有效**：仅保留可复用的 mock/diagnostic 设施与历史试验记录。
> - 本文历史身份与修订记录保留；下文仅作历史背景。

**状态**：临时试验记录，追补书面设计  
**初版提交**：c510ce1 (2026-10-12 13:43)  
**安全修订**：8ff8340 (2026-10-12 14:39)  
**记录日期**：2026-10-12

## 声明

本文件是对**已完成临时试验代码**的事后追补记录，不是正式 AI runtime 设计的先导 spec。

- 初版 c510ce1 **先于书面设计**实现，用于快速验证云端调用可行性。
- 8ff8340 强化了安全约束与隐私预览，是在初版基础上的必要修订。
- **本文件不代表正式 ai runtime 的架构批准**；正式 ai runtime（Scheduler、Intent 数据结构、Provider 接口）仍须按 CLAUDE.md §1 先 brainstorm 再立 spec。
- 当前实现不合入 main，不解除 formal proof 门禁，仅作预览原型保留在分支。

## 定位与边界

### 用户确认的约束（来自用户指令）

1. **临时显式云端调整**：用户右键菜单选择「AI 智能调整所选文本…」显式触发，仅预览结果不替换。
2. **普通击键不上云**：Track A 引擎路径完全本地，无任何云端调用。
3. **安全输入强制断网**：密码框 / 安全输入场景（`SecureInputState.isSecure()`）禁止任何云端 AI 操作。
4. **本地 PII 脱敏 + 用户确认**：发送前本地正则（邮箱、URL、长号码）脱敏，弹窗预览脱敏文本，用户明确点击「发送」才上传。
5. **PII 不完整性声明**：正则只识别邮箱、链接、号码；姓名、地址等无法保证识别，提示用户「请勿发送敏感内容」。
6. **过期丢弃**：输入状态、选区、客户端激活任何变化，旧云端结果立即丢弃不渲染。
7. **Keychain API key**：API key 不进 Git 仓库、不进日志、不进提交历史，只在 macOS Keychain 中存储（`CloudAIKeychain`，service `com.lingxi.inputmethod.cloud-ai`，account `wokey`）。
8. **默认 endpoint/model**：`https://api.wokey.ai/v1` + `gpt-6-luna`（`CloudAIConfiguration.defaultEndpoint` / `defaultModel`）；不代表当前 key 已保存（需用户在偏好设置中填写）。
9. **Track A 离线铁律保持**：引擎单键 p99 ≤ 5ms 的本地同步路径不受影响；四项 UI 证据（候选导航、preedit、面板几何、快捷键）已通过验证，不因云端 AI 退化。

### 架构边界

- **不是正式 L3 生成层**：CLAUDE.md §1 定义三层（L1 引擎、L2 本地预测、L3 生成/Agent），当前实现只是 L3 的一个临时端点，不代表最终 ai runtime 设计。
- **不进 Track A / Track B**：云端调用只在 Track C（用户显式触发，允许 0.5–2s 以上延迟），永不进入引擎同步路径或异步重排路径。
- **不替代文本**：弹窗只展示「云端 AI 调整结果预览」，用户关闭后无任何副作用；正式「纠错与改写」功能需要 CLAUDE.md §6a 定义的 Edit Transaction（回退本输入法产生的文本段、校验 generation、写回）。

## 实现概览

### 模块结构

```
apple/macos/Sources/CloudAI/CloudAI.swift          — 云端 AI 服务、隐私、配置、Keychain
apple/macos/Tests/CloudAITests/CloudAITests.swift   — 10 个 focused tests
apple/macos/Sources/InputController/
  InputController.swift                             — 菜单、选区快照、异步调用、完成通知
  PreferencesWindowController.swift                 — endpoint/model/apiKey 配置界面
```

### 关键类型

#### `CloudAIPrivacy`

- `maximumTextLength = 4_000`：单次请求字符上限。
- `redact(_ text: String) -> String`：本地正则替换邮箱 → `[已脱敏邮箱]`、URL → `[已脱敏链接]`、长号码 → `[已脱敏号码]`。
- 不截断、不改变文本长度，只替换匹配项。

#### `CloudAIConfiguration`

- `endpoint: String`（必须 https）、`model: String`（非空）。
- `completionsURL: URL`：拼接 `/chat/completions`（OpenAI 兼容 API）。
- 校验：拒绝 http、拒绝用户名/密码/query/fragment、拒绝空 model。

#### `CloudAIKeychain`

- `readAPIKey() throws -> String?`：从 Keychain 读取，`errSecItemNotFound` 返回 `nil`。
- `saveAPIKey(_ key: String) throws`：存入 Keychain（更新或新增），失败抛 `CloudAIKeychainError.unavailable(OSStatus)`。
- **密钥永不回显到 UI**：`PreferencesWindowController` 的 `apiKeyField` 只写入不读出，`readStoredValue()` 明确置空。

#### `CloudAIService`

- `session: URLSession`：ephemeral、无 cookie、无缓存、阻止重定向（`RedirectBlockingDelegate`）。
- `makeRequest(configuration:apiKey:redactedText:) throws -> URLRequest`：构造 POST 请求，header `Authorization: Bearer <key>`，body 包含两条消息：
  - system: `"只返回调整后的文本，不要解释；输入内容已在本地脱敏"`
  - user: 脱敏后的文本（再次 `CloudAIPrivacy.redact` 保证双重脱敏）
- `adjust(configuration:apiKey:redactedText:) async throws -> String`：发送请求、解析 JSON、提取 `choices[0].message.content`、拒绝空白结果。

#### `InputController` 云端部分

- `cloudAIService: CloudAIService`、`cloudAISettings: CloudAISettingsStore`、`cloudAIKeychain: CloudAIKeychain`：服务实例。
- `cloudAIRequestInFlight: Bool`、`cloudAIPendingSnapshot: CloudAISelectionSnapshot?`、`inputEpoch: UInt64`：飞行状态与身份校验。
- `CloudAISelectionSnapshot`：冻结选区快照（`clientIdentity`、`activationToken`、`range`、`originalText`、`inputEpoch`）。
- `menu() -> NSMenu!`：菜单项「AI 智能调整所选文本…」，处理中时禁用并显示「AI 智能调整处理中…」。
- `@objc adjustSelectedText(_:)`：
  1. 安全输入检查（`SecureInputState.isSecure()`，拒绝）
  2. 飞行中检查（拒绝）
  3. 读选区（`client.selectedRange()`、`client.attributedSubstring(from:)`）
  4. 长度检查（超过 4000 字符拒绝）
  5. 本地脱敏（`CloudAIPrivacy.redact`）
  6. 脱敏后为空检查（拒绝）
  7. 弹窗预览脱敏文本（`confirmCloudAIPrivacyPreview`），用户点「取消」则终止
  8. 快照身份再确认（`cloudAIStateStillMatches`，防止弹窗期间状态变化）
  9. 加载配置与 API key（失败则弹错误提示）
  10. 最后一次身份确认
  11. 置 `cloudAIRequestInFlight = true`，记录快照
  12. `Task.detached` 后台调用 `cloudAIService.adjust`
  13. 完成后经 `NotificationCenter` 推回主线程（`cloudAICompleted`）
- `cloudAIStateStillMatches(_:)`：校验快照的 `clientIdentity`、`activationToken`、`inputEpoch`、选区、原文是否仍匹配当前状态；任何不符返回 `false`，结果被丢弃。
- `finishCloudAI(_ result:snapshot:)`：成功则弹「云端 AI 调整结果预览」，失败则弹错误；清 `cloudAIRequestInFlight` / `cloudAIPendingSnapshot`。

#### `PreferencesWindowController` 云端部分

- `endpointField`、`modelField`、`apiKeyField: NSSecureTextField`、`cloudStatusLabel`。
- `saveCloudSettings(_:)`：
  1. 构造 `CloudAISettings`，调 `configuration()` 校验（抛错则弹提示）
  2. 读 `apiKeyField`，trim 后非空为新 key
  3. 若无新 key 且 Keychain 中无已有 key → 拒绝（`missingAPIKey`）
  4. 有新 key 则先写 Keychain（失败拒绝）
  5. 再写 `CloudAISettingsStore`（endpoint/model 进 UserDefaults，不含 key）
  6. 清空 `apiKeyField`，显示成功提示
- `readStoredValue()`：每次打开窗口回读持久值，但 `apiKeyField` **永远置空**（不从 Keychain 读回）。

### 测试覆盖（CloudAITests.swift，10 个 focused tests）

1. `configurationRequiresHTTPSAndBuildsCompletionsURL`：校验 endpoint 必须 https、拼接 URL 正确、拒绝 http 和非法 URL。
2. `privacyRedactsSensitiveValuesWithoutTruncation`：校验邮箱/电话/链接脱敏、不截断、空白保留。
3. `requestRedactsContentAndRejectsOverLimit`：请求 body 二次脱敏、model/messages 正确、超 4000 字符拒绝。
4. `settingsRoundTripDoesNotContainAnAPIKeyField`：Settings 编解码不含 apiKey 字段。
5. `sessionIsEphemeralWithNoCookiesAndNoCache`：session 配置无 cookie、无缓存、阻止重定向。
6. `serviceAcceptsValidResponse`：200 + 正确 JSON 返回调整文本。
7. `serviceRejects401`：401 抛 `httpStatus(401)`。
8. `serviceRejectsMalformedJSON`：200 + 非法 JSON 抛 `invalidResponse`。
9. `serviceRejectsEmptyAndWhitespaceContent`：空字符串 / 纯空白抛 `emptyResponse`。
10. `redirectDelegateRejectsProductionCallbackAnd302IsNotDecoded`：重定向被 delegate 阻止，302 不进解析路径。

**测试策略**：`MockURLProtocol` 拦截 `https://cloud-ai.invalid/v1/chat/completions` 请求，注入固定 fixture 响应；无真实网络调用。

### 安全措施（8ff8340 强化）

1. **安全输入检查前置**：`adjustSelectedText` 入口立即检查 `SecureInputState.isSecure()`，拒绝后弹窗警告「安全输入场景禁止使用云端 AI」。
2. **双重脱敏**：UI 层 `CloudAIPrivacy.redact` 一次，`makeRequest` 内再脱敏一次（防御性编程）。
3. **预览确认**：弹窗展示脱敏文本，用户必须点「发送」才继续；「取消」则终止。
4. **状态校验多处**：弹窗前、弹窗后、加载配置后各校验一次 `cloudAIStateStillMatches`，任何变化立即终止。
5. **inputEpoch 递增**：每次用户输入、菜单操作、activate/deactivate 递增 `inputEpoch`，快照带 epoch；完成时 epoch 不符立即丢弃。
6. **Keychain 隔离**：API key 只在 Keychain 中存储，不进 UserDefaults、不进界面、不进 Git。
7. **ephemeral session**：无 cookie、无缓存、阻止重定向，连接结束数据释放。
8. **错误弹窗不暴露内部状态**：错误信息只显示用户可理解的提示（「Endpoint 必须是 https URL」「服务返回 HTTP 401」），不暴露完整堆栈或敏感配置。

## 菜单与操作路径

### 菜单入口

- **位置**：输入法菜单（菜单栏右侧输入法图标点击后弹出）。
- **菜单项**：
  - 「AI 智能调整所选文本…」（飞行中时显示「AI 智能调整处理中…」并禁用）
  - 分隔线
  - 「偏好设置…」

### 用户操作流程

1. 在任意应用（如 TextEdit、Notes）中选中一段文本。
2. 点击输入法菜单 → 「AI 智能调整所选文本…」。
3. 弹窗「发送前确认脱敏文本」，展示脱敏后的文本，警告「姓名、地址等无法保证识别，请勿发送敏感内容」。
4. 点击「发送」→ 后台请求云端 API。
5. 完成后弹窗「云端 AI 调整结果预览」，展示调整后的文本，点「好」关闭。
6. **用户手动复制粘贴调整后的文本**（或不采纳），输入法无任何自动替换。

### 偏好设置界面

- **窗口**：「灵犀偏好设置」，标题栏 close 按钮，不可 resize。
- **布局**：
  - 上半部分：「在候选窗显示拼音」复选框 +「内联拼音仍显示；当前输入结束后生效」说明。
  - 下半部分：「云端 AI」标题（粗体），三个表单行：
    - Endpoint：文本框，默认 `https://api.wokey.ai/v1`
    - Model：文本框，默认 `gpt-6-luna`
    - API key：安全文本框（`NSSecureTextField`），placeholder「留空则保留已保存的 key」
  - 「保存云端 AI 设置」按钮
  - 状态标签（灰色或红色，显示成功/失败信息）
- **行为**：
  - 重复打开只前置同一窗口（`PreferencesWindowController.shared` 单例）。
  - 每次展示回读 UserDefaults 的 endpoint/model，API key 字段**永远置空**（不回显）。
  - 点「保存」：校验 endpoint（必须 https）、model（非空）；若 key 字段非空则写 Keychain；最后写 UserDefaults；成功显示「云端 AI 设置已保存。API key 已安全保存。」或「保留已有 API key。」
  - 失败显示红色错误提示：「Endpoint 必须是 https URL。」「Model 不能为空。」「API key 不能为空。」「Keychain 不可用或系统拒绝了操作。」

### 快捷键

- 当前无快捷键（`keyEquivalent: ""`）；菜单项只能通过鼠标点击触发。

## 待确认项（手工测试后才能断言）

用户指令声明「手测明确待确认」，以下项目需在真机安装后人工验证：

1. **宿主选区可用性**：`client.selectedRange()` 与 `client.attributedSubstring(from:)` 在不同应用（TextEdit、Notes、Safari、Xcode）中是否稳定返回选区。
2. **modal 弹窗可用性**：`NSAlert().runModal()` 在输入法进程中是否正常显示（macOS 输入法扩展有特殊权限限制）。
3. **Keychain 访问权限**：输入法进程是否有 Keychain 读写权限（需要 App Sandbox entitlement `keychain-access-groups`）。
4. **网络权限**：输入法扩展是否有网络访问权限（需要 `com.apple.security.network.client` entitlement）。
5. **后台 Task 生命周期**：`Task.detached` 在输入法进程中是否正常运行至完成（输入法可能有特殊生命周期限制）。

## 正式 AI Runtime 的差距

当前实现**不代表**正式 ai runtime 的设计，缺少以下核心能力（CLAUDE.md §1 / §6a 要求）：

1. **Scheduler**：无 debounce、无取消、无优先级、无模型路由；每次菜单点击立即发请求，无 Track B / Track C 调度策略。
2. **Generation**：无 generation 标记、无过期检查（除了 `inputEpoch` 粗粒度校验）。
3. **Intent Bus**：无键盘/语音/剪贴板统一输入源，只有一个菜单项。
4. **Edit Transaction**：无回退本输入法产生的文本段、无 generation 校验写回；当前只弹预览窗口，无任何文档修改。
5. **Provider 抽象**：直接调 `CloudAIService`，无 `LanguageModelProvider` trait；无端侧 / 云端路由决策。
6. **Continuation**：无续写对象、无独立 UI 区域；只有改写预览。
7. **SentenceScorer 接缝**：无 L2 重排（Track B）集成。
8. **PII 脱敏策略**：只有三条正则，无上下文引擎、无用户画像、无事务日志脱敏（CLAUDE.md §5 / 架构笔记 §四）。

## 已完成证据（来自用户指令与代理报告）

- **10 focused tests**：`CloudAITests.swift` 通过（配置校验、隐私脱敏、请求构造、响应解析、错误处理、重定向阻止）。
- **release build**：可编译通过（用户指令提到「guard build」已通过）。
- **独立审查与 full suite**：待完成（用户指令明确「独立审查和 full suite 还待」）。
- **安装验证**：待完成（用户指令明确「安装待」）。

## 版本历史

- **c510ce1** (2026-10-12 13:43)：初版「feat: add explicit cloud AI adjustment prototype」，640 行新增（CloudAI.swift 276 行、InputController 217 行、PreferencesWindowController 96 行、CloudAITests 49 行）。
- **8ff8340** (2026-10-12 14:39)：安全修订「fix: enforce cloud AI privacy preview」，433 行修改（CloudAI 95 行、InputController 166 行、PreferencesWindowController 20 行、CloudAITests 259 行）；强化安全输入检查、双重脱敏、预览确认、状态校验。

## 遗留风险

1. **Keychain 权限未实测**：Entitlement 配置可能缺失，导致运行时 `errSecMissingEntitlement`。
2. **网络权限未实测**：输入法扩展可能需要额外 entitlement 或用户授权。
3. **modal 弹窗可能被阻止**：输入法进程可能无法弹系统级 alert。
4. **长文本卡顿**：4000 字符上限未经压力测试，脱敏正则在极长文本下可能超时。
5. **无 timeout 取消 UI**：请求飞行中用户无法取消（只能等待 30 秒 timeout），体验不佳。
6. **无重试机制**：网络失败、429 rate limit 无自动重试，直接弹错误。
7. **API key 轮转缺失**：Keychain 只存一个 key，无多 key 轮换、无过期检测。

## 合规声明

- **不合入 main**：当前分支 `impl/macos-nav-bundle-closeout` 不 merge 回 main，等待正式 ai runtime 设计。
- **不解除 formal proof 门禁**：Track A 引擎性能门禁、UI 像素级复刻验证保持，不因云端 AI 放松。
- **不代表产品交付**：用户指令明确「安装待」，当前不视为可交付版本。

---

**下一步**（按 CLAUDE.md §9）：

1. 完成独立审查与 full suite 测试。
2. 真机安装验证 Keychain / 网络 / modal 可用性。
3. 人工试句验证脱敏效果与调整质量。
4. 正式 ai runtime brainstorm → spec → plan → 实施（Scheduler、Intent、Provider、Edit Transaction）。
