# 开发工作流与文档地图

> `AGENTS.md` 的开发流程、技能路由与文档导航。跨子系统红线只在根 `AGENTS.md` 维护；本文不复制这些规则。

## 1. 功能优先原则（2026-10-20 制定）

**先把功能做好，再考虑其他。** 在功能未完成时，不要引入复杂的授权检查逻辑、过度设计的抽象层、尚未需要的扩展点或大量商业化规划文档。

### 开发顺序

1. 核心功能实现：L2 候选补充与首选词置换、L3 句子自动纠错、语音输入转文字、UI/UX 交互优化。
2. 测试验证：单元测试 + 集成测试 + 真实场景打字测试。
3. 用户体验优化：性能、稳定性、UI。
4. 文档完善：用户手册、API 文档、贡献指南。

### 代码简单直接

- 用户配置了 API key → 使用云端 AI。
- 用户没配置 API key → 使用本地模型（或提示配置）。

## 2. 工作流

- **spec 是唯一真相**。先 brainstorm 再立 spec，spec 逐节确认后写计划，计划按任务 TDD 实施。设计变更先改 spec 并标「YYYY-MM-DD 修订」，再改代码。
- Rust 子系统、平台宿主、云端、方向与仓库治理的 spec / 计划统一放在 `docs/superpowers/{specs,plans}/`；这是文档集中位置，不再按仓库拆分。
- 计划用 superpowers `writing-plans` 格式，实施用 `subagent-driven-development` 或 `executing-plans`，代码改动在 git worktree 里做，`--ff-only` 合回 main。worktree、构建缓存和临时目录的位置与清理要求由根 [`AGENTS.md`](../../AGENTS.md) 统一约束。
- 代码之外的决定（取舍、停放的发现、数据状态）记入持久记忆、`docs/decisions/` 或 spec，不靠对话记忆。
- 提交 `<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci；不加署名行。
- 每个子项目的验收指标写进 spec 并可复现测量（引擎的样板：spec §4 + `lingxi eval`）。

参考项目（学设计学 AI 引擎设计，不依赖、不复制代码）：`/Volumes/TBU4/Github/qingjian`。

## 3. Skill routing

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

## 4. 文档地图

| 文件 | 内容 |
|---|---|
| [`AGENTS.md`](../../AGENTS.md) | 通用 agent 宪法入口，只保留跨子系统红线与指针 |
| [`CLAUDE.md`](../../CLAUDE.md) | Claude Code 通用入口，仅通过 `@AGENTS.md` 引入守则 |
| [`core/CLAUDE.md`](../../core/CLAUDE.md) | 引擎硬约束、架构概览、命令 |
| [引擎 v1 设计](../superpowers/specs/2026-09-19-core-engine-design.md) | 状态行记录已合入的计划与逐处修订 |
| [`docs/superpowers/plans/`](../superpowers/plans/) | Rust 与平台实施计划 |
| [方向修订设计](../superpowers/specs/2026-09-23-direction-revision-design.md) | 2026-09-23 方向修订的设计依据 |
| [`docs/superpowers/specs/`](../superpowers/specs/) | 所有已批准 spec（含历史失效标记） |
| [键盘输入系统行为规范 v2.0](../superpowers/plans/2026-10-20-keyboard-input-v2-spec.md) | **键盘输入领域当前唯一事实源**；L1–L4、双拼数据分离、候选框 UI、异步竞态、隐私、性能与测试体系 |
| [1018 L1/L2/L3 行为修订](../superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md) | 〔2026-10-20 部分覆盖〕候选区上方联想区已被 v2.0 撤销；L3 平台能力、`l3_auto_consent`、cloud 授权与发送门等不冲突条款仍生效 |
| [Cloud L2 设计](../superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md) | 〔2026-10-18 部分失效〕保留 key 证据、本地读音核验、Engine 受控身份、失败回 L1、脱敏与安全 gate；配套 plan 整体失效不得执行 |
| [Track B Cloud L2 决定](../decisions/2026-10-15-track-b-cloud-l2.md) | 〔2026-10-18 部分失效〕当前 provider 缺失/未知/读取失败取 Local，`l2_enabled` 缺失取 false；仅保留不冲突条款 |
| [Track B 纠错候选决定](../decisions/2026-10-15-track-b-correction-candidate.md) | 〔2026-10-18 部分失效〕完整候选重排、高置信抢首与独立 Continuation 被 v2.0 覆盖，仅保留候选证明、失效与测试事实 |
| [系统契约](../architecture/system-contract.md) | 产品定位、Rust / Swift、AI、原生体验与语音规则 |
| [凭据存储](credentials.md) | 全平台明文 `config.json` 凭据规则与验收 |
| [隐私与云端门禁](privacy-and-cloud.md) | 隐私红线、剪贴板、L3 原文窄例外与云端配置规则 |
| [跨平台边界](../architecture/platform-boundary.md) | 共享引擎、`platform-only`、资源与构建契约 |
| [`docs/eval/`](../eval/) | 评测基线与剪枝对比 |
| [`docs/data/`](../data/) | 词库构建配方、构建报告与数据许可调查 |
| [架构定位研究](../research/架构定位.md) | Rust / Swift 分工与 FFI 的外部分析 |
| [AI 定位研究](../research/AI定位.md) | 三层三轨、Intent Bus、语音约束的外部分析 |
| [方向修订决定](../decisions/2026-09-23-direction-revision.md) | 四项决定与理由（短版） |
| [词库分层与数据准入决定](../decisions/2026-10-21-dictionary-tier-architecture.md) | 基础 ⊂ 类别 ⊂ 大而全、裁剪名额、许可子集、词频/读音来源与治理方式 |
| [停放裁决项](../decisions/2026-09-24-parked-for-later-specs.md) | 停放给后续 spec 的裁决项 P1–P3 |
| [引擎分期 4 开放项](../decisions/2026-09-24-phase-4-open-items.md) | 引擎分期 4 合入 main 后的开放裁决 |
| [App 标准构建流程](../../distribution/app-release.md) | 在 GitHub 上构建、核对和合入各平台安装包，以及失败时的处理 |
| [`docs/governance/`](./) | 开发流程、词库管理与数据许可红线 |
| [`screenshot/`](../../screenshot/) | iPhone / iPad 原生键盘参考截图 |
