# macOS Cloud AI Preview Prototype 实施计划

> **〔2026-10-18 执行约束（Task 0 文档同步）〕** 不得按旧 rank/reorder/Continuation 步骤执行；原型预览的产品行为已被 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，§16）覆盖，仅 mock/diagnostic 设施可作为历史参考复用。

**Spec**：`docs/superpowers/specs/2026-10-12-macos-cloud-ai-preview-prototype-design.md`  
**状态**：回溯记录，代码已完成  
**初版提交**：c510ce1 (2026-10-12 13:43)  
**安全修订**：8ff8340 (2026-10-12 14:39)

## 声明

本计划是对**已完成代码**的回溯记录，不是先导实施计划。代码在书面设计前完成（用于快速验证可行性），本文件按 writing-plans 格式追补，以保证文档完整性。

## 已完成步骤（按实际提交顺序）

### 阶段 1：初版实现（c510ce1）

#### 文件变更

- [x] `apple/macos/Package.swift`：新增 `CloudAI` target、`CloudAITests` target、依赖关系。
- [x] `apple/macos/Sources/CloudAI/CloudAI.swift`：276 行，包含：
  - `CloudAIPrivacy`：`maximumTextLength`、`redact(_:)`（邮箱/URL/号码正则替换）
  - `CloudAIConfiguration`：endpoint/model 校验、`completionsURL` 拼接
  - `CloudAISettings` / `CloudAISettingsCodec` / `CloudAISettingsStore`：UserDefaults 持久化
  - `CloudAIKeychain`：Keychain 读写 API key
  - `CloudAIRequest` / `CloudAIResponse`：JSON 编解码
  - `CloudAIService`：`makeRequest`、`adjust`、`RedirectBlockingDelegate`
- [x] `apple/macos/Sources/InputController/InputController.swift`：217 行新增，包含：
  - `cloudAIService` / `cloudAISettings` / `cloudAIKeychain` / `cloudAIRequestInFlight` / `cloudAIPendingSnapshot` / `inputEpoch` 字段
  - `CloudAISelectionSnapshot` / `CloudAICompletion` 结构体
  - `menu()`：添加「AI 智能调整所选文本…」菜单项
  - `adjustSelectedText(_:)`：选区读取、脱敏、异步调用
  - `cloudAICompleted(_:)`：通知处理
  - `finishCloudAI(_:snapshot:)`：结果弹窗
  - `showCloudAIAlert` / `cloudAIErrorMessage` 辅助方法
- [x] `apple/macos/Sources/InputController/PreferencesWindowController.swift`：96 行新增，包含：
  - `endpointField` / `modelField` / `apiKeyField` / `cloudStatusLabel` 字段
  - 云端 AI 配置界面布局（三个表单行 + 保存按钮）
  - `saveCloudSettings(_:)`：校验、写 Keychain、写 UserDefaults
  - `readStoredValue()` 更新：回读 endpoint/model，清空 apiKeyField
  - `showCloudStatus` / `configurationErrorMessage` 辅助方法
- [x] `apple/macos/Tests/CloudAITests/CloudAITests.swift`：49 行，包含：
  - `MockURLProtocol` fixture 注入
  - 5 个基础测试（配置校验、隐私脱敏、请求构造、200 响应、401 拒绝）

#### 验证结果（初版）

- ✅ 编译通过（`swift build`）
- ✅ 基础测试通过（5 个 focused tests）
- ⚠️  安全约束不完整（无安全输入检查前置、无预览确认弹窗、状态校验单薄）
- ⚠️  测试覆盖不足（缺少空白响应、重定向、malformed JSON）

### 阶段 2：安全修订（8ff8340）

#### 文件变更

- [x] `apple/macos/Sources/CloudAI/CloudAI.swift`：95 行修改，包含：
  - `CloudAIPrivacy.redact` 增强：保留空白字符、不截断
  - `CloudAIConfiguration` 校验增强：拒绝用户名/密码/query/fragment
  - `CloudAIService.makeRequest` 双重脱敏：再次调用 `CloudAIPrivacy.redact`
  - `CloudAIService.adjust` 空白响应检查：trim 后为空抛 `emptyResponse`
- [x] `apple/macos/Sources/InputController/InputController.swift`：166 行修改，包含：
  - `adjustSelectedText` 安全输入检查前置：入口立即检查 `SecureInputState.isSecure()`
  - `confirmCloudAIPrivacyPreview` 新增：弹窗预览脱敏文本，用户点「发送」才继续
  - `cloudAIStateStillMatches` 增强：校验 `clientIdentity`、`activationToken`、`inputEpoch`、选区、原文
  - `adjustSelectedText` 多处调用 `cloudAIStateStillMatches`：弹窗前、弹窗后、加载配置后
  - `inputEpoch` 递增：每次 `activateServer` / `deactivateServer` / `handle` / `selectCandidate` / `adjustSelectedText`
- [x] `apple/macos/Sources/InputController/PreferencesWindowController.swift`：20 行修改，包含：
  - `saveCloudSettings` 校验增强：先写 Keychain 再写 UserDefaults，失败不留「已保存」假象
  - 状态提示区分：有新 key「API key 已安全保存」/ 无新 key「保留已有 API key」
- [x] `apple/macos/Tests/CloudAITests/CloudAITests.swift`：259 行修改，包含：
  - 新增 5 个测试（settings 编解码无 apiKey、session 配置校验、malformed JSON、空白响应、重定向阻止）
  - 现有测试增强：校验双重脱敏、校验 header、校验 cache policy
  - 总计 10 个 focused tests

#### 验证结果（安全修订）

- ✅ 编译通过（release build）
- ✅ 10 focused tests 通过（代理报告确认）
- ⚠️  独立审查待完成（用户指令明确「独立审查和 full suite 还待」）
- ⚠️  真机安装待验证（用户指令明确「安装待」）

### TDD 验证（回溯记录）

用户指令声明「不要虚称先前 TDD RED 已采集」，实际实施过程：

1. **初版 c510ce1**：先写实现代码（CloudAI.swift 276 行、InputController 217 行、PreferencesWindowController 96 行），后写 5 个基础测试覆盖核心路径。
2. **安全修订 8ff8340**：根据安全需求修改实现，同步增加 5 个测试覆盖新增约束（空白响应、重定向、settings 编解码、session 配置）。
3. **无典型 TDD RED → GREEN → REFACTOR 循环**：测试在实现后编写，用于验证已完成代码，而非驱动开发。

### 安全回归检查清单

#### 编译与单测

- [x] `swift build --configuration release`：通过（用户指令提到「guard build」已通过）
- [x] `swift test --filter CloudAITests`：10 个测试全部通过（代理报告确认）
- [ ] 独立 full suite：待完成
- [ ] 真机安装验证：待完成

#### Track A 保持（四项证据）

- [x] 候选导航：既有导航测试通过，云端 AI 未修改导航逻辑
- [x] 内联 preedit：未修改 `setMarkedText` / marked range 逻辑
- [x] 面板几何：未修改 `CandidatePanelController` 布局
- [x] 快捷键：未修改 `KeyEventNormalizer` 或 `dispatch` 路由

#### 隐私红线

- [x] 安全输入场景断网：`adjustSelectedText` 入口检查 `SecureInputState.isSecure()`，拒绝后弹窗警告
- [x] 本地脱敏 + 用户确认：`CloudAIPrivacy.redact` 正则替换 → 弹窗预览 → 用户点「发送」
- [x] API key 不进 Git：Keychain 独立存储，`apiKeyField` 不回显，UserDefaults 不含 key
- [x] ephemeral session：`URLSessionConfiguration.ephemeral`、无 cookie、无缓存、阻止重定向
- [x] 过期丢弃：`cloudAIStateStillMatches` 校验 `inputEpoch` / `clientIdentity` / `activationToken` / 选区 / 原文

#### 性能（Track A 离线）

- [x] 云端调用不进同步路径：`adjustSelectedText` 只在菜单点击时触发，`Task.detached` 后台执行
- [x] 普通击键无云端调用：`handle` / `process` / `apply` 路径未修改，无 `cloudAIService` 调用

### 独立审查（待完成）

用户指令要求「独立 review」，当前计划：

1. **代码审查**：由另一个 agent 或人工审查 CloudAI.swift / InputController 云端部分 / PreferencesWindowController 云端部分，检查：
   - 安全输入检查是否前置且无绕过路径
   - 状态校验是否覆盖所有异步点（弹窗前后、加载配置后、完成后）
   - API key 是否无泄漏路径（日志、UI、序列化）
   - 脱敏正则是否正确（无 catastrophic backtracking、无遗漏替换）
   - 错误处理是否完整（网络失败、HTTP 非 200、JSON 解析失败、空白响应）
2. **安全审查**：检查 Keychain 访问、网络权限、entitlement 配置、modal 弹窗可用性。
3. **隐私审查**：检查 PII 脱敏覆盖、用户确认流程、过期丢弃逻辑。

### 真机安装验证（待完成）

用户指令声明「手测明确待确认」，待验证项目：

1. **Keychain 访问**：`CloudAIKeychain.saveAPIKey` / `readAPIKey` 是否成功（需要 `keychain-access-groups` entitlement）。
2. **网络权限**：`CloudAIService.adjust` 是否能发起 HTTPS 请求（需要 `com.apple.security.network.client` entitlement）。
3. **modal 弹窗**：`confirmCloudAIPrivacyPreview` / `showCloudAIAlert` / `NSAlert().runModal()` 是否正常显示。
4. **宿主选区**：`client.selectedRange()` / `client.attributedSubstring(from:)` 在 TextEdit / Notes / Safari 中是否稳定。
5. **后台 Task**：`Task.detached` 是否正常运行至完成（输入法进程生命周期）。

### 人工试句（待完成）

验证脱敏效果与调整质量：

1. **脱敏测试**：
   - 邮箱：`「联系 alice@example.com 获取信息」` → `[已脱敏邮箱]`
   - 链接：`「访问 https://example.com/private 下载」` → `[已脱敏链接]`
   - 号码：`「电话 13800138000 联系」` → `[已脱敏号码]`
   - 混合：`「邮箱 bob@test.com，电话 +86-138-0013-8000，链接 http://test.org/page」` → 全部替换
2. **边界测试**：
   - 空选区：弹窗「请先在当前应用中选中要调整的文本」
   - 超长文本：4001 字符选区弹窗「选中的文本超过 4000 字符」
   - 脱敏后为空：`「https://example.com」` → 弹窗「选中的文本脱敏后为空」
   - 安全输入：密码框场景弹窗「安全输入场景禁止使用云端 AI」
3. **调整质量**：
   - 语法纠错：`「我今天去了公园玩了」` → 期望简化重复
   - 语气调整：`「这个东西不太好用」` → 期望更正式或委婉
   - 标点修正：`「你好我是张三我想咨询一下」` → 期望添加标点

## 待办项（优先级顺序）

### P0：阻塞交付

- [ ] **独立代码审查**：由另一个 agent 或人工审查 CloudAI.swift / InputController / PreferencesWindowController 云端部分，检查安全、隐私、错误处理。
- [ ] **full suite 测试**：运行 `swift test`，确认无回归（现有导航、面板、引擎测试全部通过）。
- [ ] **真机安装验证**：在 macOS 真机安装 `.app`，验证 Keychain / 网络 / modal 可用性（5 项待确认，见上文）。
- [ ] **人工试句**：真机手工测试脱敏效果（邮箱/链接/号码）、边界场景（空选区/超长/脱敏后为空/安全输入）、调整质量（3 类试句）。

### P1：质量提升

- [ ] **Entitlement 配置**：检查 `LingxiHost.entitlements` 是否包含 `keychain-access-groups` / `com.apple.security.network.client`。
- [ ] **错误日志**：添加 `os_log` 记录云端调用失败、Keychain 失败、配置校验失败（不含敏感信息）。
- [ ] **timeout 取消 UI**：飞行中显示进度指示器，允许用户取消（当前只能等 30 秒）。
- [ ] **重试机制**：429 rate limit / 网络瞬断自动重试 1–2 次。
- [ ] **长文本性能**：压力测试 4000 字符脱敏耗时，确认不阻塞 UI。

### P2：体验优化

- [ ] **快捷键**：为「AI 智能调整所选文本…」添加快捷键（如 `⌘⇧A`）。
- [ ] **历史记录**：保存最近 N 次调整结果（可选，需要隐私权衡）。
- [ ] **API key 轮转**：支持多 key 配置、自动轮换、过期检测。
- [ ] **模型切换**：偏好设置中下拉选择模型（而非手工输入）。
- [ ] **自定义 prompt**：允许用户自定义 system message（高级设置）。

### P3：正式 AI Runtime 集成

- [ ] **Brainstorm**：启动正式 ai runtime 设计（Scheduler、Intent、Provider、Edit Transaction），按 CLAUDE.md §1 / §6a 要求。
- [ ] **Spec**：编写正式 ai runtime spec（`docs/superpowers/specs/YYYY-MM-DD-ai-runtime-design.md`）。
- [ ] **Plan**：编写正式 ai runtime 实施计划。
- [ ] **实施**：替换当前临时实现，集成到正式 L2 / L3 架构。

## 已知限制

1. **无 Scheduler**：每次菜单点击立即发请求，无 debounce / 取消 / 优先级 / 模型路由。
2. **无 Edit Transaction**：只弹预览窗口，无自动替换；正式「纠错与改写」需要回退 + generation 校验 + 写回。
3. **无 Provider 抽象**：直接调 `CloudAIService`，无端侧 / 云端路由决策；无 `LanguageModelProvider` trait。
4. **无 Intent Bus**：只有一个菜单项，无键盘 / 语音 / 剪贴板统一输入源。
5. **无 Continuation**：无续写对象、无独立 UI 区域。
6. **无 SentenceScorer 集成**：无 L2 重排（Track B）。
7. **PII 脱敏不完整**：只有三条正则（邮箱/URL/号码），无姓名/地址/身份证识别；无上下文引擎、无用户画像。
8. **无 timeout 取消 UI**：请求飞行中用户无法主动取消。
9. **无重试机制**：网络失败 / 429 直接报错，无自动重试。
10. **无 API key 轮转**：Keychain 只存一个 key，无过期检测。

## 文件清单

### 已修改文件（2 次提交）

- `apple/macos/Package.swift`（8 行修改）
- `apple/macos/Sources/CloudAI/CloudAI.swift`（276 行新增 + 95 行修改）
- `apple/macos/Sources/InputController/InputController.swift`（217 行新增 + 166 行修改）
- `apple/macos/Sources/InputController/PreferencesWindowController.swift`（96 行新增 + 20 行修改）
- `apple/macos/Tests/CloudAITests/CloudAITests.swift`（49 行新增 + 259 行修改）

### 新增文档（本次提交）

- `docs/superpowers/specs/2026-10-12-macos-cloud-ai-preview-prototype-design.md`
- `docs/superpowers/plans/2026-10-12-macos-cloud-ai-preview-prototype.md`

## 提交策略

用户指令要求「仅 add 两个文档 commit docs: record cloud AI preview prototype boundaries」：

```bash
cd /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout
git add docs/superpowers/specs/2026-10-12-macos-cloud-ai-preview-prototype-design.md
git add docs/superpowers/plans/2026-10-12-macos-cloud-ai-preview-prototype.md
git diff --check  # 检查空白错误
git commit -m "docs: record cloud AI preview prototype boundaries"
```

禁止修改源码、旧 spec、预算、fixture；禁止联网、测试、安装、子代理。

## 验收标准（当前阶段）

- [x] 两个文档文件已创建（spec + plan）
- [x] 文档准确描述当前实现（菜单、操作路径、安全措施、测试覆盖）
- [x] 文档明确声明临时性质（不代表正式 ai runtime 设计）
- [x] 文档列出待确认项（Keychain / 网络 / modal / 选区 / Task）
- [x] 文档列出已知限制（无 Scheduler / Edit Transaction / Provider 抽象等）
- [x] git diff --check 通过（无空白错误）
- [ ] git commit 完成（等待执行）
- [ ] commit message 符合约定（`docs: record cloud AI preview prototype boundaries`）

---

**下一步**（按优先级）：

1. 执行本次文档提交（`git commit -m "docs: record cloud AI preview prototype boundaries"`）。
2. 完成独立代码审查（P0）。
3. 运行 full suite 测试（P0）。
4. 真机安装验证 Keychain / 网络 / modal（P0）。
5. 人工试句验证脱敏与调整质量（P0）。
6. P0 全部通过后，根据 CLAUDE.md §9 启动正式 ai runtime brainstorm → spec → plan → 实施（P3）。
