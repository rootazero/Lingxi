# 隐私与云端门禁

> `AGENTS.md` 的隐私与云端执行细则。键盘产品行为以[键盘输入系统行为规范 v2.0](../superpowers/plans/2026-10-20-keyboard-input-v2-spec.md)为准；L3 与云端授权的补充设计见 [1018 spec](../superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md)和[云端 Provider 设计](../superpowers/specs/2026-10-17-cloud-provider-design.md)。

## 2026-12-29 修订 · OpenAI 兼容服务与目的地址授权

按[已批准设计 §7](../superpowers/specs/2026-12-29-dictionary-accuracy-design.md)逐宿主接入。候选、改写、翻译、语音文本处理、快捷回复及设置使用同一目的地址校验。供应商预设仅便于填写，取消供应商名单。各用途和字段范围分别明确授权，L2 不能授权 L3 原文。自动和主动补查均不得发送个人词表。敏感或安全状态未知时不进 AI。未具备云能力的宿主不自动联网。

- 结构化解析用户确认的域名、IP、IPv6、端口和路径，规范主机及默认端口，保留路径大小写、非凭据查询参数和原编码。根地址追加 `/v1/chat/completions`，版本前缀追加 `/chat/completions`，完整路径不重复追加。拒绝无效地址、内嵌凭据、片段和控制字符。远程须 HTTPS，只有本机回环允许 HTTP。正常验证证书，不跟随重定向。查询和密钥不进日志或诊断，密钥只存 `config.json`。
- 主机、协议、端口、服务路径或查询变化立即停发、取消旧请求并撤销旧授权，旧密钥不自动带到新地址。保存失败保持关闭，升级无法证明同一目的地址和授权范围时重新确认。密钥或模型变化作废旧结果。通过相应授权、安全与脱敏门禁后才由异步平台通道发送。
- 用户主动获取模型只访问同一确认服务，唯一聊天模型可预填，多项由用户选择，无法列出允许手填。测试连接用固定无个人内容的最小请求并提示可能计费。通用请求用 Bearer、`model`、`messages` 和非流式 Chat Completions，不能依模型名猜测私有参数。保留超时、取消、响应大小上限、严格内层解析与本地校验。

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
- **云端接入**（2026-10-17）：cloud 路径用本机 `config.json` 明文 API Key 直连 OpenAI 兼容 `/chat/completions`，请求会关联用户在该第三方服务的账户，由其服务政策决定是否保留；授权 UI 必须显式显示目的主机、`fieldScope` 字符串和用途；其它红线（密码框断网、本地脱敏、剪贴板嗅探、下述目的地址授权门禁、Authorization 不进日志/环境/正文/仓库/测试输出、不引入 userID 等额外身份标识）全部保留；cloud 不包装成假 token、不放宽 `CloudTransport` / `CloudGatekeeper` 的 production gate。

## Windows Workbench 输出证明边界

Windows 已批准的 L3 自动纠错仅限进程内 Workbench 自有只读输出模型，默认关闭，只允许 1–2 处同/近音或错别字单字替换。只有真实接受的 L1 候选与明确允许的确定性标点组成的连续自产句可证明；原始回车、粘贴/直接文本、外部恢复、语音、AI/L2 输出及混合来源均不具备资格。发送前重新检查 `ai_master_enabled`、独立的 `l3_auto_consent`、provider、规范化目的地址、用途和 `fieldScope`、安全目标、脱敏与完整自产原文窄例外，并从原模型精确回读；不明确则不发。应用前按实际窗口/缓冲区身份、UTF-16 范围、输出修订、原文/摘要、epoch、当前输出与活动目标执行原子比较并替换；替换后精确回读，不一致则恢复。失焦、追加、provider/host/config/source/catalog 变化、清空及撤销使旧证明失效；保留一次撤销，同一文本无新证据不得再次自动纠正。

云端配置更新仍须先关闭发送并取消在途请求，全部持久化成功后才更新可发送快照；保存失败保持关闭，不套用普通资源设置「已生效但未保存」。该批准不代表真实验收已完成，不替代实体键盘/读屏验收，不扩展 macOS probe、敏感输入或原文授权、凭据、TSF、跨应用输入或其他平台行为。
