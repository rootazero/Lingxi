# AGENTS.md

灵犀项目跨子系统 Agent 守则。本文件只保留每次任务必须遵守的红线；执行细则按需读取链接文档。`CLAUDE.md` 仅通过 `@AGENTS.md` 引入本文件，Rust 子系统另遵守 [`core/CLAUDE.md`](core/CLAUDE.md)。

## 1. 工作与变更

- **功能优先、最小侵入**：先完成核心功能并验证，再优化体验与文档；复用现有实现，不引入尚未需要的复杂授权、抽象层、扩展点或商业化规划。
- **规范先行**：领域行为以对应 spec 为事实源；设计变更先改 spec 并标注「YYYY-MM-DD 修订」，再改代码。测试、提交、决策记录与技能路由见[开发工作流](docs/governance/development-workflow.md)。

## 2. 输入与 AI

- **L1 永远独立**：AI 关闭、离线、超时或崩溃时，L1 仍能完整工作；AI 不得污染 L1 的持久状态。
- **准确与响应优先**：AI 不得修改本已正确的候选，不得越过用户明确选择；所有 AI 推理异步执行，不得阻塞按键、组合或候选交互。
- **层间边界清晰**：L1 / L2 / L3 / L4 职责不得混淆或形成循环依赖；AI 任务统一经 Scheduler 调度，过期 generation 的结果必须丢弃，L2 决策落地须经确定性本地校验。
- **安全、可测试、可回退**：敏感输入不得进入 AI 链路；每项行为须有明确触发条件、输出、失败处理与测试，失败时保留完整 L1。

键盘行为以[键盘输入系统行为规范 v2.0](docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md)为唯一事实源；架构与 AI 细则见[系统契约](docs/architecture/system-contract.md)。

## 3. 凭据与隐私

- **凭据存储**：API key / token 等所有凭据必须存于全平台通用的 `config.json` 明文字段；禁止 macOS Keychain、其他系统凭据服务及平台特有凭据 API。细则与验收见[凭据存储](docs/governance/credentials.md)。
- **云端门禁**：密码框、安全输入等场景禁止数据出设备；只有 `provider = cloud` 且安全输入、脱敏、授权和 endpoint 门禁全部通过时才可上云，`provider = local` 时所有 AI 请求留在设备内。
- **剪贴板限制**：默认只读取状态，内容读取须由用户主动触发。macOS 历史仅限用户显式启用的内存窄例外；安全或隐私状态未知时暂停且不补录，不落盘、不写日志、不进入 AI。

完整隐私、L3 原文窄例外与云端配置细则见[隐私与云端门禁](docs/governance/privacy-and-cloud.md)。

## 4. 共享与平台边界

- `core/` 的 Rust 引擎、词库格式与 C ABI 全平台共享；所有 Rust crate 不联网、不调系统 API，平台类型不得进入 Rust。平台 UI、生命周期、资源装载、签名与特性适配必须留在各自 `platform-only` 边界。
- 词库独立构建分发，App 禁止内置基础、扩展、辅助码词库及配套词表；键盘输入路径不得联网。

执行细则见[跨平台边界](docs/architecture/platform-boundary.md)、[词库独立分发设计](docs/superpowers/specs/2026-11-13-dictionary-distribution-design.md)与 [`core/CLAUDE.md`](core/CLAUDE.md)。

## 5. Worktree 与构建产物

- 开发分支的 worktree 只能建在本项目根目录的 `.worktrees/` 下，禁止建在用户目录、系统临时目录或其他位置。
- 构建缓存与生成物留在所属 worktree 内，不得指向系统盘；测试临时目录须在测试结束时删除，分支用完后清理其 worktree 与构建产物。
