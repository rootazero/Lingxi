# 2026-10-17 Cloud L2 直接 BYOK 决定

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：「L2 异步重排与续写」用途、对官方 `/v1/l2/rank`、`/v1/l2/continuation` 的假设，以及 byok L2 的 rank/continuation 字段语义。BYOK 的 L2 用途改为 1018 spec §8 的尾槽候选 + 联想；L3 自动纠正另需独立 `l3_auto_consent`、macOS `probeAtomicReplaceExactUTF16Range` / `attributedSubstring` 精确回读与自产句 proof（§11–§13），iOS 键盘扩展 v1 不启用。
> - **继续有效**：官方 Cloud 与 BYOK 分离、本机 Keychain 长期 API Key、第三方账户关联风险披露、精确 `fieldScope = "byok-l2-v1:composition.keys,composition.candidates,context"`、不自动开启/授权/迁移旧 consent、endpoint 白名单、`CloudL2Transport`/`CloudL2SendGate` 生产 gate 不放宽、密钥不进 Rust/FFI/日志/环境/正文/仓库/测试输出。
> - 本文历史身份与修订记录保留；L3 整句外发必须遵守根 `CLAUDE.md` §5 新窄例外与独立 scope。

日期：2026-10-17。状态：用户已确认。配套设计：`docs/superpowers/specs/2026-10-17-cloud-l2-direct-byok-design.md`。配套实施计划：`docs/superpowers/plans/2026-10-17-cloud-l2-direct-byok.md`（已确认，进入实施）。

## 决定

1. **采用直接 BYOK 模式**接入 L2 异步重排与续写，使用本机 Keychain 长期 API Key 直连 OpenAI 兼容 `/chat/completions`，**不**等待尚未接通、无就绪证据的官方 `/v1/l2/rank`、`/v1/l2/continuation` 专用服务。
2. **官方 Cloud 与 BYOK 分离**：官方托管 Cloud 继续要求短生命周期 session token 与服务端不落日志/释放证据；缺证据继续默认拒绝，**不**为 BYOK 凭据包装成假短 token，**不**放宽既有 `CloudL2Transport` / `CloudL2SendGate` 的生产 gate。BYOK 走独立的 Swift adapter，以实际 HTTPS origin 和精确 `fieldScope = "byok-l2-v1:composition.keys,composition.candidates,context"` 区分许可，沿用既有 `L2Consent` 文件与结构；注入现有 `L2ProviderRouter` 唯一 cloud slot，不新增第三个 slot。
3. **不自动开启 AI、不自动授权、不自动迁移旧 consent**：缺 AI 开关、Cloud 模式、BYOK 专属授权、Keychain 凭据、合法 HTTPS endpoint 任一项均保持 L1。旧 `cloud-l2-v1` 授权不迁移为 `byok-l2-v1` 授权。
4. **端到端默认拒绝**：`CloudL2Provider` 既有 production gate 在无短 token / 服务端证据时拒绝；新 BYOK 路径在缺授权或 Keychain 凭据时拒绝；二者均不触发本地回退、不自动重试、不触发 Track C。
5. **不猜测、不静默**：双拼模型返回非原始字节坐标时只丢该纠错、保留合法 rank；不把全拼坐标伪装成原双拼坐标；不因此整条禁用双拼 L2。`ModelIdentity` 在 BYOK 路径恒为 `nil`、禁止抢首、仅 tail-only。pinyin 静态表按 Rust `pinyin::SYLLABLES` 实际字符串数组生成，编号为 0 基索引；自动测试逐项核对，运行时不读 Rust 源。
6. **隐私口径修订**：BYOK 长期 Key 走的是用户在该第三方 OpenAI 兼容服务上的账户，客户端**不能**继续宣称"无身份关联/服务端不落日志"。授权 UI 必须显式提示目的主机、字段范围、用途与第三方账户关联风险。Keychain 读取的密钥与 HTTP `Authorization: Bearer <key>` 不写入日志/环境/正文/仓库/测试输出；解码失败仅可输出不含响应原文的错误类别。不引入 userID 或任何额外身份标识，其它隐私红线不变。
7. **不替用户开启设置、不替用户点击授权**：设置 UI 提供入口，授权操作由用户主动完成；不监视外部直接改设置 / Keychain 的进程。
8. **真实冒烟须显式 opt-in**：仅在 `LINGXI_RUN_REAL_SMOKE=1` 显式启用时跑，从生产 `CloudAIKeyProviding` 读取本机既有 Keychain 凭据，不使用密钥环境变量；测试只发合成样例，不传用户输入、不读用户文档、不读历史、不读剪贴板；测试输出只保留 `status / latency_ms / model / host / error_category`，不打印 Authorization header、key、body。

## 不在本决定内

- 旧 Cloud 短 token 服务实现、token exchange、第三方无日志保证。
- 模型准确率、抢首标定、独立分词/读音来源设计。
- 端侧 Apple Foundation Models 走 BYOK 路径（本决定只影响 Track B L2 Cloud）。
- 合并 / 推送 / 默认开启 BYOK / 扩 endpoint 白名单。

## 配套

- 实施计划：`docs/superpowers/plans/2026-10-17-cloud-l2-direct-byok.md`（已确认；4 个独立可验收任务）。
- 治理修订：根 `CLAUDE.md` §5 与 §6a（2026-10-17 修订）增 BYOK 专属条款；旧专用 Cloud 的门禁保持不变，本修订明确独立 BYOK 边界，不改写历史决定原文。
- 验证与风险：实施计划 Task 4 将写入 `docs/eval/2026-10-17-cloud-l2-byok-validation.md`，与原 Task11 风险账本互相引用，分别报告真实调用、延迟、质量与未验证项。
