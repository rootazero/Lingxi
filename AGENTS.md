# AGENTS.md

灵犀项目开发规则与约束（Agent 工作指南）

本文件记录所有 AI agent 在开发灵犀项目时必须遵守的技术规则、架构决策和禁令。

---

## 1. 凭据存储铁律（2026-10-20 制定）

**API key / token 等所有凭据必须存储在 config.json 明文字段中，禁止使用 macOS Keychain 或任何系统凭据管理服务。config.json 全平台通用，不得分平台存储、不得依赖平台特有 API。**

### 规则

- **存储位置**：`~/Library/Application Support/Lingxi/config.json` 的 `cloudApiKey` 字段（可选字符串）
- **安全性**：由文件系统权限保护（仅当前用户可读写）
- **禁止**：
  - 引入 `Security.framework`
  - 调用 `SecItemAdd`、`SecItemCopyMatching`、`SecItemUpdate`、`SecItemDelete` 或任何 Keychain API
  - 在测试中使用 `KeychainService` 协议、`SystemKeychainService`、`InMemoryKeychainService`
  - 添加任何 Keychain 相关的配置、依赖或工具类

### 代码示例

```swift
// ✅ 正确：直接从 config.json 读取
public struct LingxiConfiguration: Codable {
    // ...
    public var cloudApiKey: String?  // 直接存储在 config.json
    // ...
}

// ❌ 错误：不要使用 Keychain
// let key = try keychain.get("apiKey")  // 禁止！
```

### 验收标准

- `rg -i "keychain|SecItem" apple/macos/Sources/` 无结果（除历史注释）
- `rg "Security\.framework" apple/macos/` 无结果
- `config.json` 包含 `cloudApiKey` 字段
- 所有测试通过
- 用户可在 Preferences UI 中查看和编辑 API key

---

## 2. 功能优先原则（2026-10-20 制定）

**先把功能做好，再考虑其他。**

### 开发顺序

1. **核心功能实现**
   - L2 候选词重排（AI 生成相关词）
   - L3 句子自动纠错
   - 语音输入转文字
   - UI/UX 交互优化

2. **测试验证**
   - 单元测试覆盖核心逻辑
   - 集成测试验证端到端流程
   - 真实场景验证（实际打字测试）

3. **用户体验优化**
   - 性能优化（响应速度、内存占用）
   - 稳定性提升（错误处理、边界情况）
   - UI 完善（候选窗、设置界面）

4. **文档完善**
   - 用户手册（如何安装、配置、使用）
   - API 文档（供开发者集成）
   - 贡献指南（如何参与开发）

### 避免过度设计

在功能未完成时，**不要**：
- 引入复杂的授权检查逻辑
- 添加过度设计的抽象层
- 实现尚未需要的扩展点
- 编写大量商业化规划文档

**代码应该简单直接**：
- 用户配置了 API key → 使用云端 AI
- 用户没配置 API key → 使用本地模型（或提示配置）
- 就这么简单！

---

## 3. 其他开发规则

（待补充：测试要求、代码规范等）

参考项目根目录的其他文档（README、CONTRIBUTING 等）获取更多开发指南。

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
