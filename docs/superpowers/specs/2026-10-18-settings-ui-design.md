# 设置 UI 设计记录

> 状态：本文的旧实现方案已被 2026-10-20 统一 Provider 与配置架构覆盖。当前行为以 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`、`CLAUDE.md` 和源码为准。

## 当前结论

偏好设置将所有 AI 相关选项放在一个用户可见的“AI”分类中，界面不显示实现层次或调度轨道名称。用户只选择统一的 Provider 通道：`local` 或 `cloud`。L2/L3 只用于内部请求合同和能力边界，不能成为设置页中的 Provider 选项。

配置统一保存到 `~/Library/Application Support/Lingxi/config.json`。API key 使用 `cloudApiKey` 字段；新的保存只写一个 `provider` 字段，不创建分层 Provider 或独立云端授权。旧 `l2_provider`、`l3_provider`、`l2ProviderMode` 只作为 decode 迁移输入，未知值按 Local fail-closed，保存时不会写回旧字段。

云端 endpoint、model、API key 和授权状态的保存仍遵循 save-before-publish：保存或校验失败时保持 gate 关闭和 L1；成功后才更新运行快照并取消旧请求。API key 不进入 Rust、FFI、日志、环境变量、请求正文或测试输出。

## 保留的 UI 约束

- AI 总开关、联想/候选选项、响应速度和云端配置在同一 AI 分类内分组显示。
- API key 不回显，保存后只显示已配置状态。
- secure input、Full Access、授权和 endpoint 状态以用户可理解的提示呈现。
- AI 关闭、断网或 cloud gate 失败时，L1 输入继续完整可用。
- wire 合同中的 `AIL2`/`AIL3` 名称可以保留在内部测试和边界文件，不出现在用户设置文案中。
