# 云端 Provider 设计记录

> 状态：已被 2026-10-20 统一 Provider 架构覆盖。本文保留历史背景，不是当前实现契约。

## 当前结论

灵犀只有两个 Provider 通道：`local` 与 `cloud`。L2/L3 是 AI 辅助层次和请求协议，不是 Provider 类型。L2 与 L3 共享 `CloudLanguageModelProvider`、`CloudGatekeeper`、传输层、配置和授权状态。

云端请求必须经过 `provider = cloud`、AI 总开关、secure input、Full Access/宿主能力、脱敏、endpoint、授权、generation 和请求登记门禁；任一条件不满足时保持 L1。API key 存在 `config.json` 的 `cloudApiKey` 字段，不能进入 Rust、FFI、日志、环境变量、请求正文或测试输出。

旧版本的分层 Provider、双轨云端实现、旧授权和旧字段只允许作为一次性迁移输入。保存时只写统一 `provider`，不会创建独立的 L2/L3 Provider 或授权状态。

## 历史背景

2026-10-17 的原始方案曾讨论一种直接调用 OpenAI 兼容接口的云端路径。该方案的网络、脱敏、endpoint 白名单、无重试、响应上限、物理取消和 fail-closed 约束仍然有效；其 Provider、文件名和双轨配置设计已经废止。

当前 wire 合同仍可使用 `AIL2`/`AIL3` 标签，因为它们描述跨 Rust/Swift 的请求形状，不代表 Provider 分裂。
