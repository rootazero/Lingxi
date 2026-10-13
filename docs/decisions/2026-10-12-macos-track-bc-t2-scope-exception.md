# macOS Track B/C T2 文件范围裁决

日期：2026-10-12

## 裁决

批准 T2 新建：

`core/crates/ai/src/runtime/track_bc.rs`

用于承载 Track B/C Scheduler 状态机。`core/crates/ai/src/runtime/mod.rs` 仅增加模块声明与入口转发，不承载大段状态机实现；现有 `track_bc.rs` 继续承载领域合同与效果类型。

## 边界

- T2 允许修改 `core/crates/ai/src/scheduler.rs`、`core/crates/ai/src/runtime/mod.rs`、`core/crates/ai/src/track_bc.rs`，以及新建 `core/crates/ai/src/runtime/track_bc.rs` 和 `core/crates/ai/tests/track_bc_scheduler.rs`。
- 本轮不修改 `core/crates/ai/src/candidate.rs`；`CandidateChanged::from_wake` 的严格 Some/None 与 invalid anchor 主路径由 T4 FFI wake 处理。
- 不新增 `schedule_track_b`、`timer_fired` 等未批准 API；只实现 task-2 brief 规定的 `AiRuntime::process_track_bc` 与 `AiRuntime::deliver_track_bc`。
- 不改 FFI、Swift、网络、Provider 实现；不改变旧 voice/旧 SchedulerEffect 语义。
- 继续遵守 Rust 无时钟、线程、系统 API、Tokio、unsafe、新依赖和 `unwrap/expect` 生产禁令。

## 补充：constants.rs 最小增补（2026-10-12）

T2 实施在 RED 后发现 `core/crates/ai/src/constants.rs` 缺少合同规定的时限常量；`core/CLAUDE.md` 要求常量集中在该文件。「改 constants.rs 先停下」是 Lead 自设的派发护栏，并非用户约束；Lead 依据 core/CLAUDE.md 常量集中规则自行裁决（未另询用户，在此记录假设），允许 T2 仅在 `constants.rs` 增加三个 crate 内常量：

- `TRACK_BC_REQUEST_TIMEOUT_MS: u64 = 750`（rank/continuation 共用）
- `TRACK_BC_COHORT_TIMEOUT_MS: u64 = 1600`
- `TRACK_BC_REWRITE_TIMEOUT_MS: u64 = 30000`

100ms debounce 复用既有 `DEFAULT_TRACK_B_DEBOUNCE_MS`。不得借此修改其他常量或新增公开 API。

状态：新建文件范围已获用户批准；constants.rs 增补为 Lead 裁决。T2 可开始，但尚未完成验收。

## 补充（Lead 裁决，未询问用户，记为假设）：结果交付拆分文件

实现后 `runtime/track_bc.rs` fmt 为 890 行，超过 `core/CLAUDE.md` 800 行上限。允许新建同级 `core/crates/ai/src/runtime/track_bc_deliver.rs`，仅承载 `deliver_track_bc` 的结果校验/发布/nonce 分配逻辑（纯机械搬移，`pub(super)` 可见性），两文件均须 ≤800 行。不改行为、不改测试、不新增公开 API，`runtime/mod.rs` 仅再加一行 `mod` 声明。理由：拆分是满足既有硬上限的最小变更，依据与已批准的新建 `runtime/track_bc.rs` 同一职责边界；若用户否决，可合并回单文件并另议上限。

## 补充（Lead 裁决，未询问用户，记为假设）：RewriteApply.intent 语义

独立复核 I-2 指出 `apply_rewrite` 忽略 `intent`。依 contract §5.5 与表 16（OrderIntent 1 Apply / 2 Copy；RewriteApplyMode 1 ownedApply / 2 CopyOnly；复制不是文档上屏）裁决：Apply+ownedApply 发 ownedApply 许可；Apply+CopyOnly 拒绝且消费 nonce、清 rewrite 状态；Copy（任一 mode）发 apply_mode=CopyOnly 许可并消费 nonce。若用户否决可调整。runtime/mod.rs 831 行为 T2 前既有 827 行基线 +4 行，不在 T2 重构。
