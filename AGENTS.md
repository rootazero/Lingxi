# AGENTS.md

灵犀项目开发规则与约束（Agent 工作指南）

本文件记录所有 AI agent 在开发灵犀项目时必须遵守的技术规则、架构决策和禁令。与 `CLAUDE.md`（项目宪法）配合使用。

## 1. 凭据存储铁律（2026-10-20 制定）

**API key / token 等所有凭据必须存储在 config.json 明文字段中，禁止使用 macOS Keychain 或任何系统凭据管理服务。config.json 全平台通用，不得分平台存储、不得依赖平台特有 API。**

### 规则

- **存储位置**：`~/Library/Application Support/Lingxi/config.json` 的 `cloudApiKey` 字段（可选字符串）
- **安全性**：由文件系统权限保护（仅当前用户可读写）
- **禁止**：
  - 引入 `Security.framework`
  - 调用 `SecItemAdd`、`SecItemCopyMatching`、`SecItemUpdate`、`SecItemDelete` 或任何 Keychain API
  - 在测试中使用 `KeychainService` 协议、`SystemKeychainService`、`InMemoryKeychain` 或类似抽象
  - 任何形式的系统凭据管理服务（包括但不限于 Keychain）

### 理由

1. **简化架构**：单一配置文件，无需维护 Keychain 同步逻辑
2. **跨平台一致**：config.json 可跨设备备份和迁移，不依赖 macOS 特有的 Keychain
3. **用户可控**：用户可直接编辑配置文件查看和修改 API key
4. **开源透明**：避免 Keychain 的黑盒特性，所有配置管理代码都在仓库中可审计

### 历史背景

- `b320eed`: 最初移除 Keychain，存储在 UserDefaults
- `fab82c5` (2026-10-17): **正确设计** - API key 存储在 config.json
- `fe2661d` (2026-10-18): **错误回退** - 又改回 Keychain（违反决定）
- `df60390`、`12a1181`、`1666dd3` (2026-10-19): 继续错误的 Keychain 方向
- `c2156c8` (2026-10-20): 在 CLAUDE.md 中明确禁止 Keychain

### 当前状态与待办

**当前代码状态**：HEAD 仍使用 Keychain（错误状态）

**必须执行**：
1. 回退 `1666dd3`、`12a1181`、`df60390`（错误的 Keychain 迁移提交）
2. 恢复 `fab82c5` 的正确实现（API key 在 config.json）
3. 移除所有 Keychain 相关代码：
   - `KeychainService` 协议
   - `SystemKeychainService` 实现
   - `InMemoryKeychain` 测试替身
   - 所有 `Security.framework` 导入
   - 所有 `apiKeyAccount`、`saveApiKey`、`loadApiKey`、`deleteApiKey` 方法
4. 更新 `LingxiConfiguration` 结构：
   - 保留 `cloudApiKey: String?` 字段
   - 移除所有 `pendingUserDefaultsAPIKeyMigration` 相关逻辑
5. 更新测试：移除所有 Keychain 相关测试用例
6. 实现正确的 UserDefaults → config.json 迁移（不经过 Keychain）

### 实现参考

参考 `fab82c5` 提交的正确实现：
```swift
// LingxiConfiguration.swift
public struct LingxiConfiguration: Codable {
    // ...
    public var cloudApiKey: String?  // 直接存储在 config.json
    // ...
}

// 迁移逻辑（如果需要从 UserDefaults 迁移）
if let legacyKey = UserDefaults.standard.string(forKey: "com.lingxi.inputmethod.cloud-ai.apikey") {
    config.cloudApiKey = legacyKey
    // 保存到 config.json 后删除 UserDefaults
    UserDefaults.standard.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.apikey")
}
```

### 验收标准

- [ ] `rg -i "keychain|SecItem" apple/macos/Sources/` 无结果（除注释说明历史）
- [ ] `rg "Security\.framework" apple/macos/` 无结果
- [ ] `config.json` 包含 `cloudApiKey` 字段
- [ ] 所有测试通过
- [ ] UserDefaults → config.json 迁移正常工作
- [ ] 用户可在 Preferences UI 中查看和编辑 API key

---

## 2. 其他开发规则

（待补充：引擎约束、AI 铁律、测试要求等）

参考 `CLAUDE.md` 获取完整的项目宪法和架构约束。
