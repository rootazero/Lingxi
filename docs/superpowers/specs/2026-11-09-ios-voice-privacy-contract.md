# iOS 语音隐私事件合同

**2026-11-09 修订。** 将已完成的设置差异/ABI 审计所冻结的最小增量事件落为工程合同，供 iOS 主 App 语音宿主使用。Rust 仍离线、不采音、不识别、不调用系统 API；Swift 负责权限、采音、识别、网络与物理取消。键盘扩展不得录音，iOS v1 自动 L3 范围/回读禁令不变。

## 入口与请求

使用现有 `lx_voice_process`，不新增构造函数、C struct 或平行调度器。`LxVoiceEnvelope.api_version=1`、`flags=0` 与既有布局保持不变。新增一种顶层 JSON kind：

```json
{
  "kind": "voice_privacy",
  "allow_cloud": false,
  "secure_input": true,
  "full_access": false
}
```

三个标志都是必需 JSON Boolean。缺失、null、非 Boolean、未知 kind、畸形 JSON、错误 envelope 版本/flags 均返回既有 `invalid_request` 错误形状，旧隐私上下文保持不变；先完整解码再应用，禁止部分更新导致放宽。

该事件只调用既有 `inner.runtime.update_privacy(PrivacyContext { ... })`，不携带 session/sequence/timestamp/route/endpoint/model/key/text。语音路由与实际 provider 仍是 Swift 决策，不得把路由字段当隐私授权。

## 响应与取消

返回既有借用 `LxVoiceEnvelope`：JSON `version=1`、`flags=0`、`status="ok"`、`target="voice"`、当前 runtime `generation` 和 `effects` 数组。保持既有单次借用寿命；调用方必须在后续同 handle 调用前完成复制。

将 `SchedulerEffect::Cancel` 使用现有 voice wire 形状序列化：

```json
{"type":"cancel_request","request_id":1,"generation":1}
```

数值必须来自实际 Rust effect，不是示例常量。隐私更新不得制造 provider_request。后续正常语音事件观察已有取消终态；迟到投递不能恢复已取消请求。放宽只影响新工作，不能复活旧 take/request。

Swift 在 start 前、每次隐私收紧/放宽时以及安全输入开始时同步提交有效快照；收紧时还必须物理取消自己的 URLSession/录音/识别工作。Rust 的取消 effect 不替代 Swift 停止采音。

`lx_voice_create` 的既有兼容默认行为不在本次增量中静默修改。新 iOS Swift bridge 必须在暴露可启动宿主前成功提交关闭快照；提交失败则不允许启动。无论 Swift 选择何种 provider，Local-only 或其他隐私门关闭时不得产生云端请求。

## 6c0 后续本机精炼修订（2026-11-09）

6a 在当时只有 CloudAllowed producer 的前提下，以后续 refine 没有任何 provider_request 代理“无云请求”。6c0 起按 `2026-11-09-voice-local-refinement-contract.md` 细化：更新事件自身仍不产生任何请求；后续受允许的本机精炼可产生显式 LocalOnly 请求，但永不产生/升级为 CloudAllowed。secure_input 的禁止/取消、严格解码、借用和真实身份不变。下面第1/4类后续 refine 的“无请求”断言在实施6c0时改为验证真实 privacy 类别及零云调用；其余取消/不复活语义保持。

## 真实 C ABI 验收

在 `core/crates/ffi/tests/voice_abi.rs` 通过真实 create/process/deliver 验证：

1. `voice_privacy_local_only_emits_no_cloud_request`：更新事件无请求；Local-only / Full Access 关闭后显式 refine 仅可发真实 `privacy = local_only` / 非零请求 ID 并投递本机结果，不能发 CloudAllowed；secure-input 下不发任何语音精炼请求（6c0 修订）。
2. `voice_privacy_secure_input_cancels_preparing_and_finalizing_sessions`：准备中或 finish 后收紧到 secure，generation 推进；旧 ready/timer_fired 观察 cancelled/after_terminal。
3. `voice_privacy_secure_input_cancels_issued_cloud_refinement_and_rejects_late_delivery`：真实发出 refinement request 后收紧，返回准确匹配的 cancel_request 且无替代请求；旧成功投递得到既有找不到请求错误，不发布精炼文本。
4. `voice_privacy_rejects_malformed_update_without_weakening_existing_context`：逐字段缺失/非 Boolean、错误 envelope version/flags 拒绝；畸形宽松更新不能使后续 refine 发 CloudAllowed；原快照允许本机时实际请求仍只能是 LocalOnly（6c0 修订）。
5. `voice_privacy_loosening_is_explicit_and_does_not_resurrect_cancelled_work`：安全输入取消后显式放宽，旧工作仍终态；只有新 session/refine 可按新策略发新请求/generation。

复用 `ai/tests/voice_privacy.rs` 已验证的 runtime 语义和现有 voice_abi 测试帧，不联网、不采音、不加依赖、不修改 Track A/B 或凭据边界。
