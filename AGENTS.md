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

## 2. 商业授权开发禁令（2026-10-20 制定）

**在核心功能（L2 重排、L3 纠错、语音输入等）稳定并完成测试之前，禁止开发任何商业授权、许可证验证、付费墙或访问控制相关代码。**

### 当前状态

本项目定位为开源软件，尚处于早期开发阶段。所有核心功能应该在开发和测试阶段完全可用，不应被商业授权逻辑阻挡。

### 禁止行为

在产品负责人明确要求之前，**禁止**：

1. **授权检查代码**
   - `targetConfigured`、`currentClientToken`、`byokReauthRequired` 等商业授权标志的检查
   - 许可证验证、试用期限制、功能解锁逻辑
   - "Professional"、"Enterprise"、"Trial" 等 SKU/tier 检查

2. **付费墙 UI**
   - "升级到 Pro" 按钮
   - "试用已过期" 警告
   - 功能禁用提示（"此功能需要 Pro 版本"）

3. **授权服务端点**
   - 许可证激活/验证 API
   - 订阅状态检查接口
   - DRM 或反盗版机制

4. **授权相关配置字段**
   - `licenseKey`、`activationToken`、`subscriptionId` 等字段
   - 授权服务器 URL 配置

### 允许的必要检查

以下**基础配置检查**是允许的（这些是功能正常工作的前提，不是商业限制）：

```swift
// ✅ 允许：功能开关检查
guard config.aiMasterEnabled else { return }
guard config.l2Enabled else { return }

// ✅ 允许：API key 存在性检查
guard !config.cloudApiKey.isEmpty else { return }

// ✅ 允许：用户隐私同意检查
guard config.l3AutoConsent?.granted == true else { return }

// ✅ 允许：安全输入检查（系统安全要求）
guard !secureInputActive else { return }

// ❌ 禁止：商业授权检查
guard !byokReauthRequired else { return }  // 删除
guard targetConfigured else { return }      // 删除
guard hasValidLicense else { return }       // 禁止添加
```

### 例外情况

唯一可以开始商业授权开发的条件：

- 产品负责人在当前会话中**明确要求**开发商业授权功能
- 并且已经确认核心功能（L2/L3/语音）已经稳定、测试通过、可以正常使用

### 理由

在功能尚未完成的情况下，过早引入商业授权逻辑会：

1. **阻碍开发和测试** - 开发者无法测试 L2/L3 功能，因为被授权检查拦住
2. **浪费开发时间** - 功能都没做好，先做授权系统是本末倒置
3. **增加架构复杂度** - 授权逻辑与业务逻辑耦合，后期难以调整
4. **限制开源贡献** - 商业授权代码与开源定位冲突

**正确的开发顺序**：
1. 先把功能做好（L2 重排、L3 纠错、语音输入、UI 体验）
2. 测试验证功能正常工作
3. 在用户真实场景中验证产品价值
4. **然后**（且仅在产品负责人要求时）再考虑商业化策略和授权系统

---

## 3. 其他开发规则

（待补充：引擎约束、AI 铁律、测试要求等）

参考 `CLAUDE.md` 获取完整的项目宪法和架构约束。
