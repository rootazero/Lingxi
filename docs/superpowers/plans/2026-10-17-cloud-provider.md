# 云端 Provider 实施记录

> 状态：已被统一 Provider 架构覆盖。本文不再作为执行计划；当前实现以源码、2026-10-18 行为规范和测试为准。

## 当前实现边界

- Provider 通道只有 `local` 与 `cloud`。
- L2/L3 请求分别遵守自己的 wire 合同，但共用 `CloudLanguageModelProvider` 和 `CloudGatekeeper`。
- 配置只有 `provider`；旧 `l2_provider`、`l3_provider`、`l2ProviderMode` 仅用于 decode 迁移，保存时统一写回 `provider`。
- API key 保存在 `~/Library/Application Support/Lingxi/config.json` 的 `cloudApiKey` 字段。
- 云端门禁失败时丢弃请求并回到 L1，不自动切换 Provider、不重试、不把过期结果送回 UI。

## 保留的安全约束

云端传输使用受限 HTTPS endpoint、短生命周期请求、无重定向、无自动重试和响应大小上限。Authorization、API key、用户全文、剪贴板内容和未脱敏上下文不得进入日志、环境、测试输出或 Rust/FFI。配置更新先关闭 admission 并取消在途请求，持久化成功后才发布新运行快照。

## 不再执行

本文件旧版中按 L2/L3 或 Direct 命名的文件、Provider、router、gatekeeper、独立授权和测试任务均已废止。实现文件使用职责名称；只有冻结的 wire/协议边界可以保留层次标签。
