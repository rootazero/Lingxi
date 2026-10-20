# 云端 Provider 决定记录

> 状态：历史决定已由统一 Provider 架构收口；本文件保留决定原因和仍有效的安全约束。

当时需要让已配置的云端模型能够通过 Swift 网络层工作。最终架构统一为两个 Provider 通道：`local` 和 `cloud`。L2/L3 共享同一个云端 Provider、Gatekeeper、配置字段和发送门；它们只在请求合同和结果校验上区分。

当前 `provider = cloud` 才允许云端请求。请求必须通过用户授权、secure input、宿主能力、endpoint、脱敏、generation 和取消门禁。缺少任何条件时保持 L1。配置和 API key 保存到 `config.json`，不得写入 Rust、FFI、日志、环境变量、正文或测试报告。旧授权和旧分层字段不会自动扩大权限。

保留的工程结论：网络失败不触发本地 Provider 之外的隐式重试；保存失败不发布新运行快照；取消必须先使旧登记失效并物理取消在途任务；真实冒烟只发送合成样例并显式 opt-in。旧实现名称与旧双轨设计不再是当前接口事实。
