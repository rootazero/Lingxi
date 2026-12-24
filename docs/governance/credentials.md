# 凭据存储规则

> `AGENTS.md` 的凭据细则。跨平台配置与隐私门禁同时见[隐私与云端门禁](privacy-and-cloud.md)。

## 铁律（2026-10-20 制定）

**API key / token 等所有凭据必须存储在 `config.json` 明文字段中，禁止使用 macOS Keychain 或任何系统凭据管理服务。`config.json` 全平台通用，不得分平台存储、不得依赖平台特有 API。**

## 规则

- **存储位置**：`~/Library/Application Support/Lingxi/config.json` 的 `cloudApiKey` 字段（可选字符串）。
- **安全性**：由文件系统权限保护（仅当前用户可读写）。
- **禁止**：引入 `Security.framework`；调用 `SecItemAdd` / `SecItemCopyMatching` / `SecItemUpdate` / `SecItemDelete` 或任何 Keychain API；在测试中使用 `KeychainService` 协议、`SystemKeychainService`、`InMemoryKeychainService`；添加任何 Keychain 相关的配置、依赖或工具类。

## 验收

- `rg -i "keychain|SecItem" apple/macos/Sources/` 无结果（除历史注释）。
- `rg "Security\.framework" apple/macos/` 无结果。
- `config.json` 包含 `cloudApiKey` 字段。
- 用户可在 Preferences UI 查看与编辑 API key。
