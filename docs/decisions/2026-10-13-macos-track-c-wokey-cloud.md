# 2026-10-13 Track C 接通 Wokey 正式云端（用户裁决 + Lead 假设）

- 触发：用户在被告知隐私前提（第三方中转、服务端日志留存未验证）后，粘贴 Wokey endpoint、key 与模型。Lead 将其理解为要求接通，并记为用户接受该隐私前提；若用户否认，将策略回退为 Disabled/MockOnly。
- 宪法 §5 张力：「推理侧不落日志」「云端请求用极短生命周期 session token、不携带用户身份主键」——当前为个人静态 API key 直连第三方 OpenAI 兼容服务，无 session token 机制，服务端留存未知。本实现不宣称合规，只做本地可控部分：显式触发、本地脱敏、用户确认目的地与文本、最后闸门、无重试、copy-only。
- key 处理：Lead 不把 key 写入任何文件、命令或日志；由用户在偏好设置中存入 Keychain（`com.lingxi.inputmethod.cloud-ai`/`wokey`）。该 key 已多次出现在对话中，建议先在 Wokey 后台轮换。
- endpoint：用户给出 `https://api.wokey.ai/`；代码默认 `https://api.wokey.ai/v1`（请求 `…/v1/chat/completions`，OpenAI 兼容约定）。若服务路径不同，在偏好设置修改 Endpoint。
- 验证：只用 URLProtocol stub（`cloud-ai.invalid`、内存 key）；未做任何真实 Wokey 请求，真实调用由用户在本机手动触发。
