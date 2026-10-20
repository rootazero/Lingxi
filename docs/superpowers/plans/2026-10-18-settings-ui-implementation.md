# 设置 UI 实施记录

> 状态：本文的旧实施计划已完成并被统一 Provider 架构覆盖；当前源码和测试是唯一执行依据。

## 当前实现边界

偏好窗口只有一个 AI 分类。实现文件按职责命名，例如 `SettingsStore.swift`、`ProviderPolicy.swift`、`CloudLanguageModelProvider.swift`、`CloudGatekeeper.swift`、`PredictionCoordinator.swift` 和 `GenerationCoordinator.swift`。Provider 通道只有 `local` 与 `cloud`。

`config.json` 是设置和 `cloudApiKey` 的唯一持久化来源。保存动作先校验并关闭 cloud admission，持久化成功后才发布新配置；失败时保持旧快照、关闭 gate 并继续 L1。旧分层配置键仅用于一次性 decode 迁移，不能成为新的写入字段或授权状态。

## 已保留的工程要求

- Rust/Swift 边界、FFI 帧处理、generation 校验、脱敏、secure-input 和 Full Access 门禁保持不变。
- 一个 `CloudLanguageModelProvider` 同时服务现有 V2、L2 和 L3 请求合同；一个 `CloudGatekeeper` 负责共享 cloud admission、取消和失效。
- L2/L3 wire 协议标签可以保留在边界文件；实现文件和用户 UI 不使用层次或轨道名称。
- API key 不进入日志、环境变量、Rust、FFI、请求正文或测试输出。

历史计划中的 Keychain、Direct Provider、分层 Provider、旧文件名和旧测试路径均已废止，不应按本文重新实现。
