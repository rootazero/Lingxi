# 2026-10-15 决定：Track B 的 L2 暂以云端 Provider 为默认实现

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：「对 L1 已生成的完整、合法候选做重排」「生成独立的 Continuation」「`CorrectionCandidate` 加入候选快照」这三项 L2 产品语义，由 1018 spec §6 的尾槽候选 + 独立联想区取代；L2 不得再改变 L1 顺序。
> - **继续有效**：用户显式开启 L2 后选择云端 Provider 的能力、L1 先显示且 L2 不阻塞、失败/超时/断网/隐私门禁拒绝/结果过期即丢弃并回退 L1 的调度与退化背景；新配置缺失/未知 provider 和 `l2_enabled` 缺失按 1018 spec §15 fail-closed 为 Local/false。
> - 本文历史身份与修订记录保留；上述被覆盖条款仅作历史背景。

## 决定

L2 预测能力暂时由云端 AI 提供，直到本地 AI Provider 达到产品质量门槛。L1 先显示，L2 不阻塞候选窗；L2 仍只负责：

- 对 L1 已生成的完整、合法候选做重排；
- 在能证明当前键入错误时，返回受 Rust 校验的 `CorrectionCandidate`；
- 生成独立的 Continuation；
- 失败、超时、断网、隐私门禁拒绝或结果过期时丢弃结果，回退到 L1。

云端 AI 不得自由生成、删除或修改 L1 候选，不得替代 Rust 输入引擎，也不得进入 Track A 同步按键路径。允许的 `CorrectionCandidate` 必须绑定当前键入错误证据、经 Rust 校验，并在 L1 候选已经显示后异步加入候选快照。

## 用户设置

本地 AI 与云端 AI 统一为 L2 Provider 模式，由用户在设置中切换：

- `Cloud`：用户显式选择后的云端模式；由 Swift 持有 URLSession、Keychain、网络与云端配置；新配置缺失/未知 provider 按 1018 spec §15 fail-closed 为 Local；
- `Local`：本地 Apple Foundation Models 或其他经批准的本地 Provider；
- 设置变化经 `ConfigChanged` 进入 Rust Scheduler，并递增配置 revision，使旧请求和旧结果失效。

旧版本曾把“默认云端”作为产品默认 Provider 选择；当前默认按 1018 spec §15 fail-closed 为 Local，`l2_enabled` 缺失为 false，用户显式开启 L2 后才可选择 Cloud。安全输入、缺少授权或凭据、PII 脱敏失败、endpoint 不在白名单、断网和其他策略拒绝时，Cloud 请求不得发出；失败只回退 L1，不自动切换 Local。

## 不变的架构约束

1. Track A 永远完全本地、同步、无 AI 等待，单键延迟预算不变。
2. Rust `Scheduler` 仍是唯一 AI 调度点，负责 debounce、取消、优先级、generation、stale 校验与 Provider 路由；Swift 不创建第二套 Scheduler。
3. Provider 抽象同时容纳 Local 与 Cloud 实现。Rust 只处理 owned request/result 与状态机，不联网、不保存 API key、不认识 Apple 或网络类型。
4. 云端请求只发送本地脱敏后的、有界上下文；密码框/安全输入场景强制不出设备。API key 或临时凭据只由 Swift Keychain/授权层管理，不能进入 Rust、请求 body、日志或测试报告。
5. Continuation 仍是独立对象，不进入候选列表；空格永不接受 Continuation。
6. Track C 的显式改写、纠错、翻译、回复等权限与 Edit Transaction 约束不因 L2 云端化而放松。

## 当前状态与未完成项

完整设计汇总见 `docs/superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md`（完整设计已确认）；工程接口、首版支持矩阵和验收步骤见 `docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md`。Provider 选择不等于上传授权，候选纠错身份和可信读音学习需要 Engine/FFI 的显式扩展。

这是设计方向修订，不是完成声明。当前已有 Track B Rust 调度、候选排列校验、Continuation 类型和部分本地 Provider/Track C 云端传输，但仍缺：

- Cloud L2 Rank/Correction/Continuation Provider 的正式 Swift 接线，以及 Engine 受控纠错身份与正确音节学习扩展；
- L2 Provider 模式设置 UI、持久化与 `ConfigChanged` 贯通；
- Cloud L2 专用 privacy gate、generation/cancel/stale 的端到端测试；
- 临时 session token 与服务端不落日志等云端基础设施证据；
- 本地/云端两种模式的真实设备质量与延迟验收。

在上述代码、测试和隐私门禁完成前，不得宣称“云端 AI 候选补充已可用”或“服务端符合零知识计费架构”。
