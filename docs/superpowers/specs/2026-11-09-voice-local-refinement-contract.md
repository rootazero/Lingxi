# 本机语音精炼隐私合同

**2026-11-09 修订，实施阶段 6c0。6b 复审通过后才改产品代码。** 本文落实 Local 留在设备、不得依赖 Cloud 许可的既有产品边界；不新增用户功能范围，不赋予云端授权，不改变 C envelope/layout/version 或 Rust 离线边界。

## 已验证的缺口

`AiRuntime::dispatch_voice_final` 已通过 `route_privacy` 获得真实 `RequestPrivacy`，但目前只允许 CloudAllowed（runtime/mod.rs:173–175），把合法 LocalOnly 也丢掉。`route_privacy` 已能产生 LocalProcessing/LocalOnly；`Scheduler::issue_voice_track_c` 已保存任意传入的 RequestPrivacy。当前 voice provider_request wire 又未携带此隐私类别。故仅有本机模型实现仍不能在正确的 Local-only 快照下完成精炼。

不得通过给 Local 设置 allow_cloud=true、伪造 consent、构造假 L2 请求或在 Swift 绕过 Rust 调度器来规避。

## 原生调度与不可升级的隐私类别

允许既有隐私策略明确放行的 LocalOnly 语音精炼使用现有即时 Track C 请求/registry/取消/投递流程；CloudAllowed 仍必须通过原有策略。secure_input 或其他拒绝条件不因该修订被放宽。

新 voice `provider_request` effect 增加字段：

```json
{"type":"provider_request","privacy":"local_only"}
```

这是部分示意，现有 request_id/generation/target/locale/text 保持；privacy 从实际 Rust ProviderRequest 读取，只能是 `local_only` 或 `cloud_allowed`，不能由 Swift 猜测或重写。沿用原有请求/取消/结果身份，不制造第二调度器。

Shared Swift contract 添加对应的不可变 privacy 值并在各 native→public 映射中保留。缺失字段的旧消息只可按历史 CloudAllowed 解释（旧 producer 原本只产生这一类），不得默认 Local；未知/null/非 String 类别拒绝。新 producer 总是显式发类别。保持 macOS 既有公开调用兼容；更新所有实际消费者和黄金 wire 用例，不能让旧消费者把新 Local 请求升级为云请求。

## Swift provider 发送门

LocalOnly 输入只能交给整个实例生命周期保证本机处理的 provider。现有 `VoiceRefining` 增加明确的 known-local 能力（例如 `isLocalOnly`）；未声明/未知/可变路由器保守视为可能出网。真实 FoundationModels-only 实现可声明本机；云实现不能。

在任何 lifecycle.begin、refine、凭据读取或传输启动之前检查该能力。Mac 的既有 VoiceEffectExecutor 也必须做检查：这是被新原生请求触及的消费者，不能只修 iOS。Local 请求交到可能出网的 provider 时失败关闭/保留原始终稿，零 backend/key/network 调用。不能只改类型却遗漏调用点。

CloudAllowed 是允许的隐私等级，不强制出网；但 iOS 用户明确选择 Cloud 时，不得因它不能处理一个 LocalOnly 请求而静默换成本地模型。保留原始听写并解释未精炼即可。iOS 明确选择 Local 时，只走真实本机 backend，缺模型/失败保留原文，不上云。

云端正文仍要独立的实际 origin/scope/grant/安全输入/脱敏/当前 take+generation/最终实时发送门；L2 组合授权不覆盖语音文本。本文不实现云端传输/权限/音频，也不授予它们许可。

## 与 6a 的关系

`voice_privacy` 更新事件自身仍永不产生 provider_request；严格 Boolean、原子更新、当前 generation、真实取消和不复活规则完全不变。

6a 的后续 refine 验收原先把“没有 provider_request”用作“没有云请求”的代理，这是本机 provider 可用前的过度限制。实施6c0时将该断言细化为“没有 CloudAllowed 请求/没有云端调用；若允许本机处理，实际请求必须显式 LocalOnly”。更新相关 runtime/ABI 用例与原6a文档交叉引用，不把 Local 请求伪装成 Cloud。secure_input 场景仍不能发任何禁止的请求。

## 验收

1. 真实 Runtime+C ABI：Local-only、无 Cloud consent/key/Full Access，final→refine 发真实 LocalOnly 请求，注入本机结果可投递为同一 take 的精炼终稿；身份/一次性/取消/迟到结果保持。
2. Cloud 许可/安全/脱敏原有矩阵仍严格；secure 更新没有新请求，已发 Cloud 取消准确；Local 数据绝不升级 Cloud。
3. Shared codec/两端 bridge 完整保留 privacy；旧缺失只解为 CloudAllowed，未知值拒绝；无 fake generation/token。
4. Mac executor 对 LocalOnly+may-network/未知 refiner 在 begin/refine 之前拒绝，零调用；known-local 注入实现成功。原有默认 CloudAllowed 兼容用例保持。
5. 原生/Swift/共享/定向 macOS 回归通过；不调用真实模型/网络/录音，不以硬件忽略项或已知安全输入基线失败声称全绿。完整主 App 音频/模型/UI仍是6c后续任务。
