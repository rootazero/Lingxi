# 云端 Provider 验证记录

> 状态：历史验证报告。它记录过渡期的验证范围；当前架构验收以现有源码和定向测试为准。

## 当前可复用结论

- 云端传输必须限制 HTTPS endpoint，拒绝重定向和非成功 HTTP 状态。
- 请求不得自动重试；响应和内存占用必须有上限。
- API key 只从 `config.json` 的 `cloudApiKey` 读取并放入 Authorization header，不进入日志、环境、正文、Rust、FFI 或测试输出。
- Gatekeeper 在 secure input、缺授权、配置失效、generation 过期和请求取消时 fail-closed。
- 云端失败保留 L1 行为，不伪造本地成功结果。

## 当前验收方式

实现文件使用职责名称；`AIL2`/`AIL3` 仅保留在冻结请求和 wire 合同中。L2 与 L3 共用 `CloudLanguageModelProvider` 和 `CloudGatekeeper`。配置只写 `provider = local|cloud`，旧分层字段仅用于迁移。

历史报告中的旧 Provider 名称、旧文件名、旧测试数量、历史分支引用和过渡期设置路径均不再作为当前事实。新的 Swift build、定向测试和 Rust 检查结果应以执行日志和当前工作树为准。
