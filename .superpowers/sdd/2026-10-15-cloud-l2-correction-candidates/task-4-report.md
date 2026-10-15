# Task4 report

Task4 状态：已完成，已提交 `feat: route cloud l2 through versioned scheduler`。

本报告取代此前「受阻（BLOCKED）」结论：V2 host contract 已随本次实现定案并落地，不再需要额外批准。

## 实现内容

### ai crate：V2 Scheduler 状态机与合并

- `core/crates/ai/src/runtime/track_bc_v2.rs`（新）：`VersionedState` 包装既有 B/C 调度状态，不引入第二套请求配额、不联网、不读时钟。
  - `process_track_b_v2`：V2 宿主事件入口，沿用旧 runtime 的目标身份与注入时间闸门；`ConfigChangedV2` 单调 revision 检查，enable/mode/槽数/授权/capability 变化经 `invalidate` 撤销在途与 prepared/continuation；revision 溢出（`u64::MAX`）关闭请求。
  - 上下文资格：只认已验证自产 commit（`L1Commit` 成功且 proof 非空）或 witness 的 Engine committed 前缀；Activate/Deactivate/Reset/secure/导航/外部 ContextChanged 任一清除边界撤资格；ContextChanged 使在途与 prepared 失效。
  - `normalize_v2_result`：云端 `RankWithCorrections` 结果核验 witness 原键串后拆分为完整 L1 rank + 有界纠错提案；correction 属 Rank 的子结果，不新建 operation。
  - `version_effects`：把旧 RankRequest/ContinuationRequest/RankPrepared 提升为带冻结 mode/config/capability revision 的 V2 owned effects，旧 effect 1–15 编码不变。
- `core/crates/ai/src/runtime/track_bc_retired.rs`（新）：单槽退休版本容器；键入只推进失效戳（移动所有权，不 clone），wake/Timer/配置维护才释放；`track_b_v2_resource_usage` 报告请求数、版本容器数与保守 owned 字节。
- `core/crates/ai/src/keyboard_correction.rs`：新增 `merge_display_order` 与 `merge_calibrated_display_order`。完整 L1 排列恒保留；末尾槽 1/2；去重按 stable_id 与 target；高置信抢首只走本地标定参数（≥`CORRECTION_TOP1_BPS`=9900），最多一项，Provider `confidence_bps` 不授予首位；抢首参数不进 wire，生产宿主在 Task10 有效 profile 之前只用末尾合并入口。
- `track_bc_deliver.rs`：V2 下 result 的注入时间不得倒退，与既有迟到 timer/result 拒绝语义一致。
- `constants.rs`：`CORRECTION_TOP1_BPS`、`V2_VERSION_BYTES`（每版本输入预算 = `TRACK_BC_INPUT_BYTES/2`）。

### ffi crate：host 可信登记表与原子发布

- `core/crates/ffi/src/ai_host/versioned.rs`（新）：`install_v2` 事务——prepared 预检、frozen L1 快照克隆、Engine `prepare_correction`、batch 预编码（占位 token 过全部结构及容量门）全部完成后，才调用 `Engine::install_corrections` 签发真实 token、回写 batch（只替换有界 u64，长度不变）、推进 runtime install、一次性 `commit_v2_view`；任一失败零可见状态变更，无部分发布。
- `host/selection.rs`：`keyboard_witness` 只取当前 Engine 键串与 committed preedit；`commit_v2_view` 一次性写入 cached snapshot、display_to_base 与 `trusted_targets`（mixed view 与 Engine 登记表原子一致）；`revoke_v2_view` 在生命周期撤销时同时清空可信选择表。
- `ai_host/batch.rs`：`publish_mixed` 让 V2 与旧 effects 共用同一 ≤16 effects / 2MiB payload 容量门；invalidate 只撤销借用头。
- `ai_host/exports.rs`：kind 21–24 路由到 V2 decode/dispatch；`deliver` 支持 result kind 4 `RankWithCorrections`；`select_candidate_v2` 校验 selection identity 等于已发布的 V2 identity 后才进 `select_trusted`；Reset/Deactivate/Activate/导航/secure/ContextChanged 同步撤销 V2 视图。
- `ai_host/wake.rs`：V2 配置存在时 wake 构造 `CandidateChangedV2` + Engine witness 走 `process_track_b_v2`；`record_wake` 冻结 V2 快照。

## 验证结果（真实执行）

全部经 `/tmp/lingxi-cargo-dual-wrap.sh` 执行（未用裸 cargo）：

| 门 | 结果 |
|---|---|
| `cargo fmt --all -- --check` | 通过（初次发现新测试文件 6 处 diff，已格式化后复检通过） |
| `cargo test -p ai --test cloud_l2_scheduler` | 17 passed, 0 failed |
| `cargo test -p ai --test track_bc_scheduler` | 29 passed, 0 failed（既有调度全部通过） |
| `cargo test -p ai`（全 crate） | 28 个套件全部通过，0 failed |
| `cargo test -p ffi`（全 crate） | 14 个套件全部通过，0 failed；含 selection 9 项（其中 versioned 3 项新测试）与 ai_host 26 项 |
| `cargo clippy -p ai --all-targets` | 0 warning / 0 error |
| `cargo clippy -p ffi --all-targets` | 仅 `crates/ffi/tests/navigation_perf.rs` 5 条既有警告（未改动文件，列为残余风险，未越界修复） |

关键测试覆盖 brief 全部 Step 1 用例：`no_own_context_means_zero_b_requests`、`every_config_boundary_drops_prepared_and_inflight`、`late_result_before_timer_still_expires`、`short_empty_duplicate_and_invalid_permutation`、`navigation_wins_over_ai`、`tail_slots_preserve_complete_l1_after_rank`、`calibrated_high_confidence_moves_only_one_correction_to_front`、`retired_version_is_bounded_and_released_only_at_maintenance`、`large_versions_retire_without_growth_across_32_wakes` 等。FFI 侧 `v2_publishes_real_token_selects_and_learns_once` 验证真实 Engine token 发布→选择→只学习一次；`v2_failed_publication_keeps_l1_snapshot_mapping_and_registry` 验证失败原子回滚；`v2_invalid_engine_reading_drops_only_correction_and_l1_remains_selectable` 验证纠错证据错只丢纠错。

## 残余风险与未覆盖项

1. `navigation_perf.rs` 的 5 条既有 clippy 警告未处理（属既有基线，超出 Task4 边界）。
2. 精确时间边界（100/750/1600ms）在 `every_config_boundary_drops_prepared_and_inflight`、`late_result_before_timer_still_expires` 等测试中按注入 now_ms 模拟验证；未做墙钟测量（Rust 层本就不读时钟）。
3. 8MiB 总预算由 `track_b_v2_resource_usage` 的保守字节核算与退休槽单容器测试保证；真实宿主端到端内存测量归后续真机验证。
4. 真实 Cloud Provider、离线标定（Task10）、端到端生产路径（Task11）不在本任务范围；生产抢首在有效 `CalibrationProfile` 之前不可用（设计使然）。
5. 未做：网络、真实模型、安装、merge、push；Task5 Swift 已由 37bee87 单独提交，本提交不含任何 Swift 文件。
