# 隐私与云端门禁

> `AGENTS.md` 的隐私与云端执行细则。键盘产品行为以[键盘输入系统行为规范 v2.0](../superpowers/plans/2026-10-20-keyboard-input-v2-spec.md)为准；L3 与云端授权的补充设计见 [1018 spec](../superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md)和[云端 Provider 设计](../superpowers/specs/2026-10-17-cloud-provider-design.md)。

## 隐私红线

- **密码框 / 安全输入场景强制断网**，任何数据不出设备。
- **上云前本地脱敏 PII**；本地 VAD（在 Swift 采音侧）切除静音，不发无效请求。
- **上下文引擎的历史、用户画像、事务日志只在设备**；上下文提取只由 `ai` 的 Scheduler 进行，出设备前经脱敏。
- **剪贴板默认只嗅探状态**（`hasStrings`），读取须用户主动点击（iOS 16+ 用 `UIPasteControl`）。macOS 剪贴板历史的窄例外：用户明确启用默认关闭的历史后，仅记录启用之后复制的纯文本，最多 20 条、每条不超过 64 KiB、仅进程内存；关闭立即清空。安全输入或目标隐私状态未知时暂停，不补录暂停期间内容；拒绝 concealed/transient、文件、图片与富文本，不写磁盘、日志或发送 AI。其他读取仍须用户主动操作，iOS 仍用原平台授权入口。
- **云端请求**只有在用户选择 `provider = cloud`、通过安全输入、脱敏、授权与 endpoint 门禁后才可请求；`provider = local` 时所有 AI 请求留在设备内。
- **推理侧不落日志**，数据随连接释放；账本只记 token 消耗等元数据。
- **凭据存储禁令**：API key / token 等所有凭据必须存储在 `config.json` 明文字段中；禁止 Keychain 的细则与验收见[凭据存储](credentials.md)。
- **L3 自产句自动纠正上云窄例外**（2026-10-18）：当 `ai_master_enabled`、`l3_auto_consent`、secure/sensitive-target gate、`provider = cloud`、macOS `probeAtomicReplaceExactUTF16Range` 与 `attributedSubstring` 精确回读、自产范围/UTF-16/digest proof 全部通过时，可向 Provider 发送一个已证明由 Lingxi 产生的完整自产句原文，用途限定 `correction_kind = "typo_only"`。
  - 该 span 必须先过脱敏判定；不得在脱敏后再要求 exact-text 回显——同一 span 的「可脱敏」与「需原文回显」互斥，判定结果不明确时 fail-closed 不发。
  - 永不进入该路径：密码框/安全输入、iOS 键盘扩展 v1、非自产文本（其他输入法、系统听写、粘贴、宿主恢复历史、用户手工编辑）。
  - 授权与 scope 独立于 L2 的请求层次；旧配置不会自动迁移为 `l3_auto_consent`。
  - 窄例外不改变本条其他红线：脱敏、剪贴板嗅探限制、推理侧不落日志与账本只记元数据仍然全部适用。
- **云端接入**（2026-10-17）：cloud 路径用本机 `config.json` 明文 API Key 直连 OpenAI 兼容 `/chat/completions`，请求会关联用户在该第三方服务的账户，由其服务政策决定是否保留；授权 UI 必须显式显示目的主机、`fieldScope` 字符串和用途；其它红线（密码框断网、本地脱敏、剪贴板嗅探、endpoint 白名单、Authorization 不进日志/环境/正文/仓库/测试输出、不引入 userID 等额外身份标识）全部保留；cloud 不包装成假 token、不放宽 `CloudTransport` / `CloudGatekeeper` 的 production gate。

## Windows Workbench 输出证明边界

Windows 已批准的 L3 自动纠错仅限进程内 Workbench 自有只读输出模型，默认关闭，只允许 1–2 处同/近音或错别字单字替换。只有真实接受的 L1 候选与明确允许的确定性标点组成的连续自产句可证明；原始回车、粘贴/直接文本、外部恢复、语音、AI/L2 输出及混合来源均不具备资格。发送前重新检查 `ai_master_enabled`、独立的 `l3_auto_consent`、provider/origin/`fieldScope`、安全目标、脱敏与完整自产原文窄例外，并从原模型精确回读；不明确则不发。应用前按实际窗口/缓冲区身份、UTF-16 范围、输出修订、原文/摘要、epoch、当前输出与活动目标执行原子比较并替换；替换后精确回读，不一致则恢复。失焦、追加、provider/host/config/source/catalog 变化、清空及撤销使旧证明失效；保留一次撤销，同一文本无新证据不得再次自动纠正。

云端配置更新仍须先关闭发送并取消在途请求，全部持久化成功后才更新可发送快照；保存失败保持关闭，不套用普通资源设置「已生效但未保存」。该批准不代表真实验收已完成，不替代实体键盘/读屏验收，不扩展 macOS probe、敏感输入或原文授权、凭据、TSF、跨应用输入或其他平台行为。
