# 下一阶段实施 Prompt：FFI Host 接入 Catalog Snapshot Adoption

你正在继续 Lingxi Rust core 的下一阶段工作。当前仓库是 `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul`，分支为 `engine-overhaul`，基线为 `origin/main` 的 `9b0e3cd`，上一阶段最终提交为 `a0fe802`。不要直接修改 `main`，不要创建新的实现 worktree，除非发现当前 worktree 已被占用。

## 目标

把已经完成并经过测试的

`LexiconCatalog → LexiconSnapshot → Base → Engine`

能力接入实际 FFI host 生命周期，让宿主能够在运行中的 `LxHost` 上刷新 catalog 词库，并正确发布新的 frame、清除所有旧候选/AI/导航投影状态、更新词库信息，同时保持失败原子性。

当前唯一明确未完成的连接点是：

- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/engine/src/engine.rs` 已有 `Engine::reload_snapshot`，上一阶段也已验证 catalog snapshot adoption。
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/ffi/src/host.rs:990-1060` 仍通过 `dict_path` 和 domain paths 直接构造 `Base`。
- FFI host 当前没有 catalog refresh API，也没有生产 caller 使用 snapshot adoption。

## 推荐范围

本轮默认只实现已有 host 的 catalog refresh：

1. 保留 `LxHostConfig` v1–v5、`lx_host_create` 和 `lx_host_create_with_domain` 的布局、版本语义和行为不变。
2. 新增一个 additive 的 catalog refresh FFI 入口，接收独立的 catalog root 路径；绝不把旧 `dict_path` 偷换成 catalog root。
3. 在 Engine 增加一个薄的 `reload_catalog(root: &Path)` convenience wrapper，内部打开 `LexiconCatalog`、取得 snapshot，再调用已有的原子 `reload_snapshot`。保留已有显式 snapshot API，不删除或改写它。
4. 本轮不实现 `lx_host_create_with_catalog`。如果实现过程中发现初始创建必须支持 catalog root，先停止在 ABI/design gate，记录需要单独的 additive create API；不要改变旧 create 函数。

## 必须先读取

- `/Volumes/TBU/Workspace/Lingxi/AGENTS.md`
- `/Volumes/TBU/Workspace/Lingxi/core/CLAUDE.md`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/docs/superpowers/specs/2026-10-30-core-engine-connection-refactor-design.md`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/docs/superpowers/plans/2026-10-30-core-engine-connection-refactor.md`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/engine/src/engine.rs`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/engine/src/base.rs`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/engine/src/error.rs`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/dict/src/catalog.rs`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/ffi/src/abi.rs`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/ffi/src/host.rs`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/ffi/include/lingxi_track_a.h`
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/ffi/tests/{host.rs,host_domain.rs,layout.rs}`

还要读取当前的执行规范和测试技能：

- `/Users/zouguojun/.pi/agent/git/github.com/obra/superpowers/skills/brainstorming/SKILL.md`
- `/Users/zouguojun/.pi/agent/git/github.com/obra/superpowers/skills/writing-plans/SKILL.md`
- `/Users/zouguojun/.pi/agent/git/github.com/obra/superpowers/skills/executing-plans/SKILL.md`
- `/Users/zouguojun/.pi/agent/git/github.com/obra/superpowers/skills/verification-before-completion/SKILL.md`

## 硬约束

- 所有修改只发生在当前 `engine-overhaul` worktree。
- 旧 `LxHostConfig` 的 size/version/offset 和 v1–v5 解码必须保持兼容。
- 旧 `lx_host_create` 与 `lx_host_create_with_domain` 的 `dict_path` 仍表示基础词库文件路径。
- 不修改 `.lx` 格式、学习文件格式、L2/L3 语义、候选排序或 AI identity 规则。
- 不新增线程、Tokio、Rayon、网络、时钟或后台同步。
- FFI 输入必须在边界校验 absolute UTF-8 non-NUL catalog root；不得把不可信路径传入内部。
- catalog open、snapshot materialization、Base 构建失败时，Engine、host generation、preedit、candidate cache、AI/projection/navigation 状态和 active source path 都保持原值。
- 成功刷新后复用现有 `LxHostInner::invalidate_candidates()` 生命周期，不遗漏 L2、AI candidate revision、display order、mixed view、navigation/trusted targets、slice store 和 promotion state。
- 任何新增生产 API 都必须有对应 ABI layout、错误映射和 end-to-end host 测试。
- 不凭名称删除公开导出或死代码；只有调用图、编译器和测试提供证据时才清理。

## 推荐 API 形状

实现者应先核对现有命名和 ABI 风格；默认方向如下：

- `Engine::reload_catalog(root: &Path) -> Result<Frame, engine::Error>`：在 Engine 内调用 `LexiconCatalog::new(root)`，把 catalog 错误映射为 typed Engine error，再调用已有 `reload_snapshot`。
- 新增 additive 的 `lx_host_reload_catalog(host: *mut LxHost, catalog_root: LxBytes) -> LxStatus`，或与当前 FFI 风格等价的函数签名。
- 成功后由 host 生成新的 frame；调用方可以通过已有 `lx_host_current_frame` 读取结果。不要为了这个 refresh 改变现有 frame 结构。
- `LxDictionaryInfo.dict_path` 在 catalog mode 下必须有明确且稳定的含义。推荐为当前 active source path：legacy mode 返回基础词库文件路径，catalog mode 返回 catalog root；如果现有产品契约不允许扩展该含义，则新增内部 source-path 状态并在 plan 中明确替代方案，不能静默返回旧路径。

## 实施顺序

1. 先做 ABI/API contract baseline 和设计判断；如果需要 v6 config 或初始 catalog create，停在 design gate，不隐式扩大范围。
2. 添加 Engine catalog wrapper 和 typed catalog error，先写失败测试再实现。
3. 添加 FFI path decoding、错误映射和 additive refresh entry point。
4. 连接 host 生命周期：成功路径调用 Engine → invalidate caches → 更新 preedit/truncated/source path → 推进 host generation → publish；失败路径不执行这些状态变更。
5. 增加 ABI layout、invalid path、failure atomicity、successful refresh、same-content no-op、changed snapshot、domain disable/re-enable、English/Emoji preservation、L2/AI/navigation invalidation 和 dictionary-info tests。
6. 重新生成 `core/crates/ffi/include/lingxi_track_a.h`（如仓库的 cbindgen 流程要求），检查只产生预期 additive symbol。
7. 跑 focused tests，再跑完整 fmt、Clippy、workspace tests 和 diff check。
8. 进行一次独立只读 review，重点检查旧 ABI 兼容性、失败原子性和 host cache invalidation。

## 验收标准

- 旧 v1–v5 ABI layout tests 全部通过，旧 create API 行为无变化。
- 新 refresh API 能从真实 catalog root 读取 enabled base/domain，并让现有 host 候选立即反映变更。
- 相同 catalog 内容不改变 Engine revision 或 host generation；内容变化只发生一次有效刷新。
- refresh 成功后旧 composition、last commit、correction/L2 registration、AI candidate snapshot、display order、mixed view、navigation/trusted targets 和 slice pointers 全部失效。
- refresh 失败后旧 frame、generation、preedit、candidate snapshot、source path 和 AI/projection state 仍可用。
- English/Emoji resources、learner/config、dictionary info 和 frame publication 行为符合既有契约。
- 所有新 C ABI symbol 都出现在生成头文件中，参数和借用生命周期有文档。
- 最终交付必须报告实际修改、提交、测试结果、ignored tests、独立 review 结果和任何明确保留的限制。

不要在本轮开始实现前自行把 catalog root 加入旧 `LxHostConfig`，也不要直接把 `dict_path` 当成目录解释。
