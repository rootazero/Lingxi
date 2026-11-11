# iOS L2 隐私版本接缝澄清

**2026-11-09 修订。** 本文落实已批准的「Local 留在设备、不依赖 Cloud 授权」边界，澄清 Swift 配置到现有 Rust L2 stamp 的映射；不新增许可、不放宽门禁、不改变 Rust ABI 或 wire 布局。行为事实源仍为 `../plans/2026-10-20-keyboard-input-v2-spec.md` 与仓库宪法。

## 问题与权威

Rust `L2RequestStamp::validate` 要求 `privacy_revision` 非零，适用于 Local 和 Cloud。当前 `host/l2.rs` 从既有 `L2RequestConfigV2.consent_revision` 填入该字段。这里的历史字段名不意味着 Local 需要一份 Cloud consent。

iOS 初始接线在两条路径都使用 `l2Consent?.policyRevision ?? 0`，导致正常的 Local、未配置 Cloud 授权时无法生成请求。这是宿主版本绑定缺陷，不是本地模型的平台限制，也不得靠创建/复用一份云端授权来规避。

## 唯一映射

`IOSConfiguration.l2PrivacyRevision` 为计算属性，不新增持久化字段：

| provider | native consent_revision / request privacy_revision |
| --- | --- |
| Local | `max(behaviorRevision, 1)`：本机有效配置/隐私策略版本，与 Cloud consent 无关 |
| Cloud | `l2Consent?.policyRevision ?? 0`：实际云端授权记录的版本，缺失保持 0 / fail-closed |

配置 wire 写入与 Swift provider 最终 admission 必须消费同一计算属性。不得在拿到 Rust request 后修改 stamp、补签 revision 或伪造证明。

Cloud 的非零版本**不是授权本身**：仍要求明确 Cloud provider、AI/L2 开启、有效的 granted/origin/exact fieldScope、Full Access、非隐私/安全输入、实时身份/版本/截止时间及发送门。Local 的版本永不转换成 Cloud 许可；Local 失败不能自动切换 Cloud。L3 独立授权与 iOS 自动替换禁令不变。

## 必须证明

- 启用 Local 且无 `l2Consent`、无 Cloud key、无 Full Access 时，使用真实 Rust 请求和注入的本地 backend 可发布/选择候选；Cloud 传输与凭据 getter 均不得调用。
- Local 不受残留/撤销/零版本 Cloud consent 影响；仍拒绝不匹配的本机隐私版本、陈旧身份、隐私模式和安全输入。
- Cloud 缺失/撤销/错误 origin/scope/版本的授权仍 fail-closed，零凭据访问/零请求。
- 不修改 Rust 的非零校验，不落盘/自动授予 consent，不编造选择 token，保留全部 L1 退化路径。
