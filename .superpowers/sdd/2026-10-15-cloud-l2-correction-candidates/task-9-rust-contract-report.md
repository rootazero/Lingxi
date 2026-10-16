# Task 9 Rust 合约报告：preview/finalize 显式分两阶段、不消费 prepared 的展示预演

## 状态与范围

- 工作树：`/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl`，分支 `feat/cloud-l2`，起点 `d040045`（即上一轮 Swift Task 9 `feat: publish selectable correction candidates with starlight`，其报告 task-9-report.md 中明确指出 A 类 blocker「缺少不消费 prepared 的 Rust 合并预览」）。
- 本提交 **只** 修复上述 A 类 blocker 的 Rust 侧合约：**新增 host-only `preview_v2` / `finalize_v2` 显式分两阶段、`Engine::stage_corrections` 借用型 guard、`AiRuntime::with_track_b_v2_install` 借用型闭包事务**。Swift `lx_host_*_display_candidate` 入口、OrderInstallV2 → RankInstalledV2 → OrderPublished 真正拥有 publication 的 producer、本轮 commit 后 Swift 端真正接通不在本次范围（见「未完成 Swift publication 缺口」）。
- 未修改 Swift、ABI/wire（除 spec 文档 2026-10-16 修订章节）、原 `LX_ABI_VERSION=1`、Track A、旧 `install_v2` 同帧安装路径仍可用。无 merge/push、依赖安装、真实 Cloud/FM/网络、时钟、线程、tokio、`as any` 风格扩散。
- 全部 Cargo 命令经 `/tmp/lingxi-cargo-dual-wrap.sh` 串行执行（资源门独立计算，非测试失败）。

## 接口（已落代码）

### 1. `Engine::stage_corrections` — 借用型未登记 guard

`core/crates/engine/src/engine.rs:167-199`

- 入参 `Vec<PreparedCorrection>`，出参 `Result<CorrectionInstall<'_>, CorrectionError>`。
- 校验顺序：长度 ≤ `CORRECTION_MAX_PROPOSALS` → `origin_matches(&correction_identity)`（私有 Arc 戳，B 类）→ `is_fresh(revision, scheme.name(), user_epoch)`（Stale）→ `reclaim_corrections` 回收失效项 → `len() + prepared.len() > CORRECTION_MAX_PROPOSALS` 容量 → `try_reserve` 注册表容量 → `try_reserve_exact` token 缓冲 → `issue_correction_token` 逐一签发（耗尽回 `Capacity`）。
- 返回的 `CorrectionInstall<'a>` `#[must_use]`：持有 `&mut Engine` + 准备数组 + 真实 token。`commit(self)` 仅做 `extend` + `zip`，**无分配、无 Result、无校验**，因为所有失败分支已在前置 stage 排除；返回真实 token 供 FFI 写入 `DisplayTarget::Correction`。
- `Drop` 不调用 `commit`，**未登记 token 序列号允许有空洞、永不复用**（与既有 `install_corrections` 序号规则一致），任何过早 drop 不在 Engine 注册表留下「invisible」条目。
- 既有 `install_corrections` 改为 `stage_corrections(prepared)?.commit()`，**契约、序号、回收、stale/Binding/Capacity 语义全部保持**。
- `CorrectionInstall::exclude_token_ids(&[u64])` 允许在 commit 前对单个 token 重新签发以避开显示 stable ID；用尽回 `Capacity`，仍不会登记。

### 2. `AiRuntime::with_track_b_v2_install` — 借用型闭包事务

`core/crates/ai/src/runtime/track_bc_v2.rs:105-142`

- 入参：`id: TrackBCIdentity`、`install: &OrderInstallV2`、`now: u64`、`prepare: FnOnce() -> Result<T, E>`。
- 门禁：构造 `TrackBCEvent { payload: OrderInstall { … } }` 走同一身份门 `track_b_v2_prepared(id, install, now) && accepts_track_bc_event(&event, now)`；**任一不过即返回 `None`（区分准备期 stale 与闭包期错误，宿主必须 StaleResult 化）**。
- `prepare()` 闭包：
  - `Ok(value)` → `inspect` 块无分配地更新 `state.installed = Some(new_id)`、`state.cohort.identity.publication_revision = publication`、`state.cohort.anchor`、`state.prepared = None`、`state.v2.prepared = None`、`state.last_now_ms = now`。
  - `Err(_)` → `inspect` 不运行，runtime `prepared` 与 `installed` 状态完全不变；与 `inspect` 移动语义保持「Ok 才生效」。
- `publication_revision = id.publication_revision.checked_add(1)?`；溢出直接 `None`，没有 wrap。
- 借用阻止检查与提交之间的状态漂移：`&mut self` 一直持有到 `prepare` 完结。

### 3. `versioned::preview_v2` — host-only 测量、显式不消费 prepared

`core/crates/ffi/src/ai_host/versioned.rs:142-187`

- 入参 `id, install, now`；出参 `Result<ai::DisplayOrderV2, LxStatus>`。
- 步骤：
  1. `let previous = inner.ai.staged_v2.take();` 抢占唯一槽的旧 staging（防止旧 add 与新 prepared 共存造成 stable ID 错配）。
  2. `fresh(inner, id, install, now)` 复检：`id.validate() && frame_generation == id.frame_generation && ai.candidate_revision == Some(id.candidate_revision) && runtime.track_b_v2_prepared(...) && preview_fits_budget(inner)`。任一不过即 `Err(StaleResult)`，**previous 直接被 take 后的 drop 释放，无副作用**。
  3. 取 `runtime.track_b_v2_config().cloned()`，避免后续 mutate 时借用错误。
  4. `display_bases(candidate_revision, &ids)` 与 `prepare_v2_l1(&bases)` 快照化（这些是已有 host 工具，未改语义）。
  5. `additions` 决策：
     - `previous.matches_source(inner, id, install, &config)` 且 `now >= stage.now_ms` 且 `install.geometry_revision >= stage.install.geometry_revision` → **复用 `previous.additions`**，因此同 source 多次 preview 的 correction stable ID 不变；这是 brief Step 3「最多 3 轮 Rust 合并 → Swift 测量 → 回传 P」的关键支撑。
     - 其余（previous 不存在、不匹配、回拨 now/geometry 倒退）→ `prepare_additions(inner, &sorted_proposals(&install.prepared.corrections), config.tail_slots as usize)?` 重新计算。`now < stage.now_ms` 与 `install.geometry_revision < stage.install.geometry_revision` 任一被识别为倒退直接 `Err(StaleResult)`。
  6. `merge_order(inner, install, &additions, config.tail_slots)?`（既有 host 合并函数，未改语义）。
  7. 把 `DisplayPreviewV2 { valid: true, now_ms, owner: preview_owner.clone(), identity, config, install, order, additions, bases, l1 }` 写回 `inner.ai.staged_v2`。
- 不动 `runtime.track_bc.prepared`、不写 `Engine.corrections`、不签发 `CorrectionToken`、不发 `SchedulerEffect`。返回值是 owned `DisplayOrderV2`（含已绑定 stable_id 但 token = 0 的占位），供 Swift 测量几何后回传 `P`。

### 4. `versioned::finalize_v2` / `finalize_v2_with_batch` — 显式二阶段提交

`core/crates/ffi/src/ai_host/versioned.rs:189-260`

- 入参 `id, install, order, now`（`order` 必为最近一次 `preview_v2` 的返回值，与 staged 内部 `validate` 比对）；出参 `Result<(), LxStatus>`。
- 步骤：
  1. `let stage = inner.ai.staged_v2.take().ok_or(StaleResult)?;` 抢占；**抢占后无 staging 可回退到「旧 prepared 仍有效」的状态**——即 `with_track_b_v2_install` 失败必然导致本批次不可补救，必须重新走 preview。
  2. `stage.validate(inner, id, install, order, now)` 8 项重核：matches_source（含 owner Arc、identity、config、prepared）→ `&self.install != install`（完整 OrderInstallV2 比对，包括 first_page_count / order.ids）→ `&self.order != order`（display 完整相等）→ `runtime.track_b_v2_config() != Some(&self.config)` → `now < self.now_ms` → `fresh`（含预算）→ `display_bases(...) != self.bases` → `prepare_v2_l1(...) != self.l1` → `merge_order(... self.additions ...) != self.order`。任一不等即 `Err(StaleResult)`，**此分支不进入 `with_track_b_v2_install` 临界区**。
  3. 计算 `installed_id = TrackBCIdentity { publication_revision: stage.order.display_revision, ..id }` 和 `InstallReceipt { prepared_request_id, publication_revision, frame_generation }`。
  4. 提取 `order.candidates.iter().map(|c| c.stable_id).collect::<Vec<_>>()`（这是 preview 阶段写入的稳定身份，**preview 不登记 token、不写表**）。
  5. `inner.register_v2_install(id, install, now, stage.additions.prepared, |transaction| { … })` 走 §5 路径。
  6. 闭包返回 `Ok((batch, view))` 后才执行 `inner.commit_v2_view(view)`（仅移动 `l1/bases/trusted_targets`，无编码/分配）、`inner.ai.batch = batch`、`prebuilt_v2 = true`、`published_v2 = Some(installed_id)`、`set_last_identity(to_lx_identity(installed_id))`。**无任何 Result、无任何 panic 风险。**
  7. 闭包任一 `Err`（`exclude_token_ids` Capacity、`bind_tokens` 内部 Internal/InvalidArgument、writer 拒绝）：runtime `installed` 不变，Engine `corrections` 不变（`transaction` drop 时 `commit` 不会被调用），旧 view/prepared 完整保留。
- `finalize_v2_with_batch` 与 `finalize_v2` 行为完全一致，区别仅是测试可注入一个 `encode: FnOnce(TrackBCIdentity, InstallReceipt, &DisplayOrderV2) -> Result<AiBatchStore, LxStatus>`，用于 §6 「writer 失败无 invisible token」单测。
- `bind_tokens`：用 `transaction.tokens()` 的真实 Engine token 替换 `DisplayOrderV2.candidates` 中所有 `DisplayTarget::Correction { token: 0 }` 占位；任何配对错位立即 `Internal`，最后用 `order.validate()` 自检。

### 5. `LxHostInner::register_v2_install` — runtime 与 Engine 借用的临界区

`core/crates/ffi/src/host/selection.rs:183-204`

- 桥接 `with_track_b_v2_install`（`&mut self.ai.runtime`）与 `engine.stage_corrections`（`&mut self.engine`）。由于两者都需要独占 `&mut self`，**先取 `let engine = &mut self.engine;`**，闭包内 `self.ai.runtime.with_track_b_v2_install(...)`；闭包返回的 `Result<Result<T, LxStatus>, _>` 被外层 `.ok_or(StaleResult)?` 合并：
  - `None`（门禁不通过）→ `Err(StaleResult)`，**staged_v2 已被 take、runtime 状态不变、Engine 未动**。
  - `Some(Err(_))`（`stage_corrections` 返回 Stale/Capacity/Binding/Edit/Schema/Reading，或闭包 writer 拒绝）→ `Err(StaleResult)`，**transaction 被 drop → token 全部丢弃，runtime prepared 不变**。
  - `Some(Ok(value))` → 返回 `Ok(value)` 给 `finalize_v2` 做 §4.6 后续移动。
- 闭包体（顺序决定错误保留 prepared 能力）：
  1. `engine.stage_corrections(prepared).map_err(|_| StaleResult)?` —— 此步只 `try_reserve` 注册表容量、签发 token。`try_reserve` 失败会留下 `self.corrections.capacity` 已被推高（无害，Vec 复用），`issue_correction_token` 用尽回 `Capacity`，**已签发的 token 序号保留为空洞**。
  2. `let output = prepare(&mut transaction)?` —— 写者可以做编码、容量评估、目标分配；任一失败 → 闭包返回 `Err`，transaction drop。
  3. `transaction.commit();` —— 不返回 Result、无分配。
  4. `Ok(output)` —— 闭包 `Ok` 后 `with_track_b_v2_install` 才执行 `inspect`，无 prepared 残留。
- `install_v2_tokens` 改为 `#[cfg(test)]`：wire 数字不再走此入口，唯一的生产入口是 `register_v2_install`（满足 brief「wire 数字不能走此入口」）。

### 6. `LxHostInner::commit_v2_view` / `revoke_v2_view`

- `commit_v2_view(view: PreparedV2View)`：替换 `cached_candidate_snapshot = view.l1`、`display_to_base = view.bases`、`trusted_targets = view.targets`、`slicestore.clear()`、`window_start = 0`、`highlight = 0`、`view_limit = EXACT_VIEW_LIMIT`。**没有 Result**。
- `revoke_v2_view()`：先 `ai.invalidate_v2_preview()`（把 `staged_v2.valid` 翻为 `false`，不丢内存），再 `trusted_targets.clear()`、`discard_installed_order()`。preview 路径上 `take()` 后旧 staging 已被释放；这里只覆盖 stale 残留或重新唤醒场景。

## 不变量（已通过 8/8 + 4 既有 + 3 engine 测试验证）

1. **预览不消费 prepared、不签发 Engine token、不写 trusted_targets、不发 SchedulerEffect**：仅有 `AiHostState.staged_v2` 一个 host-owned 槽位赋值。
2. **登记前完成全部可失败工作**：`register_v2_install` 闭包返回 `Ok` 之后只有 owned 数据移动，没有 `Result`、没有 `Vec::push`、没有 `try_reserve`、没有 writer 调用。
3. **失败回滚完全**：stage_corrections / writer / bind_tokens 任一失败 → transaction drop → token 全部丢弃（序号变空洞但不进 registry）→ runtime `installed`/`prepared` 不变 → 旧 view/prepared 完整保留。`finalize_v2` 8 项 `validate` 任一不等即在进入 runtime 闭包前 `Err`，不污染 runtime。
4. **预算**：runtime + frozen + batch + 4 MiB staging reserve ≤ 8 MiB；`versions <= 1`（活跃 + 退休容器合计），运行时一旦保留 2 个版本就拒绝 preview；`record_wake` 在新 frozen 写入前先 `staged_v2 = None` 释放旧 staging；`bump_candidate_revision` 主动 `invalidate_v2_preview`。
5. **稳定身份**：同 source（同 identity/config/install.prepared）多次 preview 复用 `previous.additions`，因此 correction stable_id 跨 preview 不变；这是 brief Step 3「3 轮 Rust 合并 → Swift 测量 → 回传 P」的安全前提。
6. **几何单调**：`install.geometry_revision < stage.install.geometry_revision` 与 `now < stage.now_ms` 都直接 `Err(StaleResult)`；回拨时间/几何不会污染新 preview。
7. **Arc 身份门**：`DisplayPreviewV2.owner: Arc<()>` 在 `AiHostState::new` 时建一份，preview 阶段 clone 一份塞进 staging，validate 阶段 `Arc::ptr_eq(&self.owner, &inner.ai.preview_owner)`；两个 host 实例即使数字完全一致也不能共享 staging（见测试 `same_numeric_identity_cannot_transfer_staging_between_hosts`）。
8. **ABI 不变**：原 `LX_ABI_VERSION=1`、`LxAiEvent`/`LxAiEffect`/`LxFrame` 大小与字段不变；新增的 `preview_v2` / `finalize_v2` 仍是 host-internal Rust 路径，wire/ABI 不暴露；旧 `process(...)` 内 `OrderInstall` 同帧安装分支保留。
9. **热路径依赖**：未新增 `tokio`、未读取时钟、未起线程、未联网；unsafe 仍只允许 `format`/`ffi`，新 `stage_corrections` 与 `with_track_b_v2_install` 都是 safe Rust。
10. **DisplayPreviewV2 不可见**：除 `staged_v2` 字段与 `preview_owner` 外，没有任何 host state 持有 staging 引用；`record_wake`/`bump_candidate_revision`/`revoke_v2_view`/stale 失败时 `take` → 立即回收内存。

## 真实测试结果

所有命令在 `/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl/core` 通过 `bash /tmp/lingxi-cargo-dual-wrap.sh cargo <args>` 执行。

| 检查 | 结果 |
| --- | --- |
| `cargo fmt --check` | exit 0 |
| `cargo check -p engine -p ai -p ffi --all-targets` | exit 0（三个 crate 全部通过） |
| `cargo test -p engine --test correction_staging` | **3 passed; 0 failed**（新增 `dropped_stage_has_no_selectable_token_and_keeps_full_capacity`、`exclude_display_id_before_commit_keeps_old_unregistered_token_unselectable`、`stage_retains_instance_arc_and_revision_guards`） |
| `cargo test -p ffi --lib host::selection::tests` | **16 passed; 0 failed**（8 新 staging + 4 既有 versioned + 4 既有 selection），含 `preview_keeps_engine_view_and_prepared_without_occupying_token_capacity`、`three_different_p_remerges_keep_prepared_and_stable_ids_then_install_once`、`preview_rejects_forged_identity_p_geometry_and_order_source_without_installing`（9 cases：generation/frame_generation/candidate_revision/prepared_request_id/prepared_publication_revision/first_page_count=0/first_page_count=515/geometry_revision=0/ids.reverse）、`same_numeric_identity_cannot_transfer_staging_between_hosts`、`newer_geometry_invalidates_old_preview_and_backwards_geometry_is_rejected`、`finalize_rechecks_identity_p_geometry_order_and_source_before_registering`（8 cases）、`finalize_writer_failure_after_token_issuance_has_no_invisible_registered_token`、`finalize_rejects_runtime_config_host_revision_and_clock_changes`（6 cases：config_changed/bump_candidate_revision/generation+1/invalidate_v2_preview/Backspace/now=101） |
| `cargo test -p engine -p ai -p ffi` 聚合 | **782 passed; 0 failed; 2 ignored**（2 ignored 是 `navigation_perf` 平台/release 守卫，未参与 staging 路径） |
| `cargo clippy -p engine -p ai -p ffi --all-targets` | 12 warnings，**全部** 位于 `crates/engine/tests/navigation_perf.rs` 与 `crates/ffi/tests/navigation_perf.rs`（既有、未在本提交修改）；修改的源文件 **未引入新 warning** |
| `git diff --check` | exit 0（工作树与缓存均通过） |

`finalize_writer_failure_after_token_issuance_has_no_invisible_registered_token` 显式注入 `encode` 失败：闭包运行到 `bind_tokens` 之后、`encode` 之前 token 已签发并替换为真实 id；`encode` 失败使 `finalize_v2_with_batch` 返回 `Err`，闭包返回 `Err`，`transaction.commit()` 不被调用，token 在 drop 中销毁。测试断言 `select_correction(...)` 全部不上屏、不学习，**实测与断言一致**（这是任务最关键的「失败无 invisible token」保险）。

## 资源预算核对

| 项 | 预算 | 当前实现 |
| --- | --- | --- |
| `TRACK_BC_INPUT_BYTES` | 1 MiB | 1_048_576 |
| `TRACK_BC_OWNED_BYTES` | 8 MiB | 8_388_608 |
| `preview_fits_budget` reserved | 4 MiB | `4 * TRACK_BC_INPUT_BYTES` = 4 MiB |
| `versions` 上限（活跃+退休） | 1 | `versions <= 1` |
| `record_wake` | 必须先清 staging | 写新 frozen 前 `self.staged_v2 = None` |
| `bump_candidate_revision` | 必须失效 staging | 调用 `invalidate_v2_preview` |
| `staging` 槽数 | 1 | `AiHostState.staged_v2: Option<DisplayPreviewV2>` |

4 MiB reserve 已覆盖：完整 `DisplayOrderV2` 副本（≤514 项 ≈ 1 MiB）、L1 副本（≤512 项 ≈ 1 MiB）、prepared 证据（≤2 提案 ≈ <1 KiB）、`merge_order` 测量表与 `encode` 暂存。

## 未完成 Swift publication 缺口（明确不属于本提交范围）

1. **没有 `lx_host_preview_v2` / `lx_host_finalize_v2` C 入口**：目前 `preview_v2` / `finalize_v2` 仅在 Rust host-internal 使用，Swift `TrackBCoordinator` 还不能调用。下次提交需经 cbindgen 导出，签名按 `Engine::process(event)` 的「一次 process 返回整帧」规格加 `with_batch: *const LxAiBatch`，由 Swift 在非按键阶段调 `preview_v2` 拿 owned `DisplayOrderV2`（含 stable_id 但 token=0）→ 测量几何 → 回传 `first_page_count` P（最多 3 轮）→ `finalize_v2`。
2. **没有 owned V2 publication producer**：`OrderInstallV2 → RankInstalledV2 → 原 OrderPublished` 的真正拥有 publication 的发布链未接通；当前 `InputController.accepts(visible:)` 对 V2 路径仍 fail-closed，与上一轮 Swift 报告 A 类 block 同源。
3. **几何迭代尚未在 host 主路径启用**：Rust 侧已能稳定同 source 多次 preview 不动 prepared、不动 token；Swift 侧尚未真正接 3 轮收敛、震荡/超限/身份变化退合法 rank-only。
4. **尾槽替换的 L1 翻页、AX 编号保留、星光绘制**：Swift 侧已通过 Task 9 既有 `CorrectionSelectionTests`/`CorrectionAccentTests`（上一轮），但生产路径依赖 `lx_host_finalize_v2` 真正返回的 V2 视图，目前未端到端验证。
5. **真实端到端学习验证（spec §2.2、Task 11）**：仍需在 Task 11 阶段对真 FFI/Engine + 假模型/传输跑 `select_correction` 一次学习断言；本提交不包含。

## 残余风险

- **pre-publish `try_reserve` 残留容量**：`stage_corrections` 失败后 `self.engine.corrections.capacity` 已被推高，但不影响 `len` 与 `revision` 门禁；下次 stage 复用容量。这是 Rust 标准 Vec 行为，不算泄漏，但若有外部 `cap` 监控需要明白这是 `alloc` 而不是 `used`。
- **序号空洞**：`stage_corrections` 失败后已签发的 `CorrectionToken` 序号不回收；按既有 `issue_correction_token` 规则永不循环复用。`u64` 空间在工程时间内远大于登记上限。
- **staged 抢占语义**：`preview_v2` 总是先 `take()` 旧 staging 再判 fresh；同 source 连续 preview 的安全窗口由 `now` 单调与 `geometry_revision` 单调保证；任何 host-internal 误用（例如主线程外、跨 future 复用）会直接表现为 `StaleResult`，**没有 silent overwrite**。
- **spec 文档只改 §2026-10-16 修订章节**：未触动 `shared-contract.md`、未触动 `Track B` 主线；如发现 `with_track_b_v2_install` 闭包失败保留 prepared 这一条与既有 750ms cohort 期限之间需要更明确表述，后续另立 spec 修订。
- **跨 host staging 共享已拒绝**：`same_numeric_identity_cannot_transfer_staging_between_hosts` 显式拒绝；如有 Swift 误用（同一 host 数字身份发往两个 `LxHost*`）会 `Err(StaleResult)`，**没有 silent merge**。

## 文件清单

修改：

- `core/crates/ai/src/runtime/track_bc_v2.rs`（新增 `with_track_b_v2_install`）
- `core/crates/engine/src/engine.rs`（新增 `stage_corrections` / `CorrectionInstall` / `exclude_token_ids`，保留 `install_corrections` 行为）
- `core/crates/ffi/src/ai_host/batch.rs`（`owned_bytes` 文档提及 preview/finalize 预算）
- `core/crates/ffi/src/ai_host/mod.rs`（新增 `preview_owner` / `staged_v2` / `bump_candidate_revision` / `invalidate_v2_preview` / `record_wake` 字段联动 / `to_lx_identity` 镜像）
- `core/crates/ffi/src/ai_host/versioned.rs`（`preview_v2` / `finalize_v2` / `finalize_v2_with_batch` / `DisplayPreviewV2` / `preview_fits_budget` / `move_preview_for_test`）
- `core/crates/ffi/src/host.rs`（`commit_v2_view` / `revoke_v2_view` 调整；`#[cfg(test)]` 字段保留）
- `core/crates/ffi/src/host/selection.rs`（`register_v2_install` 借用横跨 runtime/Engine；`install_v2_tokens` 标 `#[cfg(test)]`）
- `core/crates/ffi/src/host/selection/tests/versioned.rs`（`use super::versioned::staging` 拉入新模块）
- `docs/superpowers/specs/2026-10-15-cloud-l2-wire-contract.md`（新增「2026-10-16 修订：host-only display staging」章节，描述 `stage_corrections` / `with_track_b_v2_install` / 1-slot / 4 MiB 预留 / 不假装已接 Swift publication）

新增：

- `core/crates/engine/tests/correction_staging.rs`（3 测试）
- `core/crates/ffi/src/host/selection/tests/versioned/staging.rs`（8 测试函数 / 30+ 断言点）
- 本报告

提交标题：`feat: stage cloud l2 display previews`（按用户指定 exactly）。
