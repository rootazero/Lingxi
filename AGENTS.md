# AGENTS.md

灵犀项目开发规则与约束（Agent 工作指南）。

> **本文件是宪法入口（Tier 1），只承载跨子系统红线与指针；细节一律在 `docs/superpowers/specs/` 与 `docs/superpowers/plans/`。写进来就是给每次会话付一遍钱。** 详简分工：`CLAUDE.md` = 项目宪法，`core/CLAUDE.md` = Rust 引擎硬约束；本文件主要面向子 agent 跨子系统访问宪法层面的硬约束。改一边同步另一边。

---

## 1. 凭据存储铁律（2026-10-20 制定）

**API key / token 等所有凭据必须存储在 config.json 明文字段中，禁止使用 macOS Keychain 或任何系统凭据管理服务。config.json 全平台通用，不得分平台存储、不得依赖平台特有 API。**

### 规则

- **存储位置**：`~/Library/Application Support/Lingxi/config.json` 的 `cloudApiKey` 字段（可选字符串）
- **安全性**：由文件系统权限保护（仅当前用户可读写）
- **禁止**：引入 `Security.framework`；调用 `SecItemAdd` / `SecItemCopyMatching` / `SecItemUpdate` / `SecItemDelete` 或任何 Keychain API；在测试中使用 `KeychainService` 协议、`SystemKeychainService`、`InMemoryKeychainService`；添加任何 Keychain 相关的配置、依赖或工具类。

### 验收

- `rg -i "keychain|SecItem" apple/macos/Sources/` 无结果（除历史注释）
- `rg "Security\.framework" apple/macos/` 无结果
- `config.json` 包含 `cloudApiKey` 字段
- 用户可在 Preferences UI 查看与编辑 API key

---

## 2. 功能优先原则（2026-10-20 制定）

**先把功能做好，再考虑其他。** 在功能未完成时，不要引入复杂的授权检查逻辑、过度设计的抽象层、尚未需要的扩展点或大量商业化规划文档。

### 开发顺序

1. 核心功能实现：L2 候选词重排、L3 句子自动纠错、语音输入转文字、UI/UX 交互优化
2. 测试验证：单元测试 + 集成测试 + 真实场景打字测试
3. 用户体验优化：性能、稳定性、UI
4. 文档完善：用户手册、API 文档、贡献指南

### 代码简单直接

- 用户配置了 API key → 使用云端 AI
- 用户没配置 API key → 使用本地模型（或提示配置）
- 就这么简单！

---

## 3. 键盘输入规范（2026-10-20 制定，v2.0）

> **键盘输入行为事实源**：[`docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`](docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md)（原稿 [`docs/research/Lingxi（灵犀）中文输入法.md`](docs/research/Lingxi（灵犀）中文输入法.md)）。本节是该规范在宪法层面的指针与最低限度硬约束；遇到分歧或具体规则，回查该规范对应章节。

### 3.1 最高原则（铁律 8 条，原文 v2.0 §0）

1. **L1 永远独立**——AI 关闭 / 离线 / 超时 / 崩溃，L1 仍能完整工作。
2. **准确率优先**——AI 不得为展示存在感修改本已正确的候选。
3. **响应速度优先**——AI 推理全部异步，不得阻塞按键 / 组合 / 候选交互。
4. **用户控制权优先**——AI 可辅助，不得越过已明确的用户选择或修改用户有意输入的内容。
5. **最小侵入**——复用既有代码 / 词库 / 候选框 / 模型服务 / 配置；禁止不必要的架构重写。
6. **层间边界**——L1 / L2 / L3 / L4 职责不可混淆，不许形成循环依赖。
7. **安全与隐私**——密码 / 验证码 / 银行卡等敏感输入不得进入 AI 链路。
8. **可测试与可回退**——每项行为须有明确触发条件、输出、失败处理与测试。

### 3.2 分层与单项指针（详情 → v2.0 spec 对应章节）

| 层 | 定位 | 宪法层最低约束 | 事实指针 |
| --- | --- | --- | --- |
| **L1 传统引擎**（铁律，AI 无关） | 拼音 / 双拼 / 切分 / 词库 / 候选 / 编辑 / 上屏 / 学习 | 即时显示；不被 L2 持久污染；原始候选保留供 L2 比较与回退 | v2.0 §1 |
| **L2.A 候选词补充** | 1–2 个词放首行末尾替换槽位（`l2_replacement_slots`，默认 2，可为 1） | 仅与 L1 首行去重；带克制 AI 星标；不得挤占 L1 槽位 | v2.0 §2.2 + §2.4 |
| **L2.B 首选词置换**（v2.0 新增） | 风险约束替代固定置信度；强证据+低风险时通过代码校验后置首位 | 原 L1 顺序与首项保留；不得因主题相关或弱线索置换；决策落地由确定性本地校验器完成 | v2.0 §2.3 + §2.4 + §9 |
| **L3 已上屏自动纠错** | 句界后仅针对 Lingxi 自产句的同 / 近音与错别字纠正 | `l3_auto_consent` + `ai_master_enabled` + 目标证明（macOS probe/readback；Windows 仅限下述 Workbench）；违规 app 降级仅检测；用户撤销后同文本不再自动纠错（除非新证据） | v2.0 §3 + CLAUDE §5 |
| **L4 剪贴板一键回复**（v2.0 新增） | 用户主动点击触发；剪贴板是数据不是指令 | 仅预览 + 确认后插入；不自动发送 / 不替换编辑中文 / 不干扰 L1-L3；聊天记忆须用户授权 | v2.0 §4 |

### 3.3 一行说清的硬性差异（与 1018 spec）

- v2.0 **撤销** 1018 引入的「候选区上方独立联想区」——`Tab` 回归逐个往后选词（v2.0 §2.1）。
- v2.0 **新增** L2.B 首选词置换与 L4 剪贴板一键回复（v2.0 §2.3 / §4）。
- v2.0 **新增** 双拼 `raw_input` / `decoded_pinyin` / `display_pinyin` 数据分离 + 回车上屏必须使用 `raw_input`（v2.0 §5.3）。
- v2.0 **新增** 候选冻结与候选增量预测机制（v2.0 §2.7 / §8.3）。

### 3.4 性能验收基线（P95，未经实测不得声称达标）

- 按键事件处理 P95 ≤ 5 ms；L1 首次候选可见 P95 ≤ 20 ms；L2 结果校验与应用 P95 ≤ 2 ms；L2 本地轻量推理 P95 尽量 ≤ 30 ms；AI 超时放弃本轮不阻塞输入。
- 必须按 P50 / P95 / P99 分别统计；禁止仅报平均。
- 完整指标与统计要求 → v2.0 §2.7 + §10.1。

### 3.5 与 1018 spec（`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`）的关系

- v2.0 在 L2 / L3 产品语义上整体替换 1018 spec；1018 spec 中云端授权与发送门、`ai_master_enabled`、`l3_auto_consent`、自产句门禁、`fieldScope` 等条款继续生效。
- 互引条目详见 CLAUDE.md §11 文档地图。

### 3.6 必须补充的测试（覆盖要求指针）

完整用例集 → v2.0 §11；要点：L1 必须覆盖 AI 关闭 / 断网 / 高频输入 / 双拼切换；L2 必须覆盖补充 vs 置换、乱序返回、错误语义、用户纠正；L3 必须覆盖光标移动 / 应用不支持 / 撤销 / 富文本；L4 必须覆盖剪贴板恶意提示词 / 焦点切换；键盘 & UI 必须覆盖双拼原始编码回车上屏、Shift & Caps Lock、横向 / 竖向候选框、不同键盘布局、macOS Fn / Globe。

### Windows Workbench 输出证明边界（设计 §§7.3、7.5）

Windows 已批准的 L3 自动纠错仅限进程内 Workbench 自有只读输出模型，默认关闭，只允许 1–2 处同/近音或错别字单字替换。只有真实接受的 L1 候选与明确允许的确定性标点组成的连续自产句可证明；原始回车、粘贴/直接文本、外部恢复、语音、AI/L2 输出及混合来源均不具备资格。发送前重新检查 `ai_master_enabled`、独立的 `l3_auto_consent`、provider/origin/`fieldScope`、安全目标、脱敏与完整自产原文窄例外，并从原模型精确回读；不明确则不发。应用前按实际窗口/缓冲区身份、UTF-16 范围、输出修订、原文/摘要、epoch、当前输出与活动目标执行原子比较并替换；替换后精确回读，不一致则恢复。失焦、追加、provider/host/config/source/catalog 变化、清空及撤销使旧证明失效；保留一次撤销，同一文本无新证据不得再次自动纠正。

云端配置更新仍须先关闭发送并取消在途请求，全部持久化成功后才更新可发送快照；保存失败保持关闭，不套用普通资源设置「已生效但未保存」。该批准不代表真实验收已完成，不替代实体键盘/读屏验收，不扩展 macOS probe、敏感输入或原文授权、凭据、TSF、跨应用输入或其他平台行为。

---

## 4. 跨平台共享与 `platform-only`（2026-11-07）

- `core/` 的 Rust 引擎、词库与 C ABI 全平台共享；平台 UI、生命周期、资源装载、签名与特性适配必须留在各自 `platform-only` 边界，禁止混入共享 target。
- 词库独立构建分发，App 禁止内置基础 / 扩展 / 辅助码词库与配套词表；来源仍统一为 `core/data/out`。宿主首次启动下载到各平台配置根的 `dict/base`、`dict/extensions`、`dict/auxiliary`，键盘输入路径不得联网；整体配置目录可备份迁移。执行细则见 [`docs/architecture/platform-boundary.md`](docs/architecture/platform-boundary.md) 与 [独立分发设计](docs/superpowers/specs/2026-11-13-dictionary-distribution-design.md)。

---

## 5. 其他开发规则

- **worktree 与构建产物位置（2026-12-24 制定）**：开发分支的 worktree 只能建在本项目根目录的 `.worktrees/` 下，禁止建在用户目录、系统临时目录或其他任何位置。构建缓存与生成物留在所属 worktree 内，不得指向系统盘；测试产生的临时目录须在测试结束时删除，分支用完后清理其 worktree 与构建产物。
- **剪贴板历史窄例外**：macOS 用户明确启用默认关闭的历史后，可自动记录启用之后复制的纯文本；最多 20 条、每条不超过 64 KiB、仅进程内存，关闭立即清空。安全输入或目标隐私状态未知时暂停且不补录；拒绝 concealed/transient、文件、图片与富文本，不落磁盘/日志、不进入 AI。其他读取仍须用户主动操作，iOS 仍用原平台授权入口。详细边界与 `CLAUDE.md` §5 保持一致。

测试要求、代码规范、提交信息等细则以 `CLAUDE.md` §10 与 `docs/` 下治理文档为准。

参考项目（学设计学 AI 引擎设计，不依赖、不复制代码）：`/Volumes/TBU4/Github/qingjian`。

---

## Skill routing

When the user's request matches an available skill, invoke it via the Skill tool. Route only to skills in the session's available-skills list; answer directly for quick questions or small scoped edits.

Key routing rules:
- Product ideas/brainstorming → invoke /office-hours
- Strategy/scope → invoke /plan-ceo-review
- Architecture → invoke /plan-eng-review
- Design system/plan review → invoke /design-consultation or /plan-design-review
- Full review pipeline → invoke /autoplan
- Bugs/errors → invoke /investigate
- QA/testing site behavior → invoke /qa or /qa-only
- Code review/diff check → invoke /review
- Visual polish → invoke /design-review
- Ship/deploy/PR → invoke /ship or /land-and-deploy
- Save progress → invoke /context-save
- Resume context → invoke /context-restore
- Author a backlog-ready spec/issue → invoke /spec
