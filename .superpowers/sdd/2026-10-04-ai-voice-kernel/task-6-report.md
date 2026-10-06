# Task 6 Report: voice/session.rs — 单活动会话、sequence 与 Dispose

**Commit:** `29b7e55` on branch `feat/voice-rust-kernel`
**Commit message:** `feat: add voice session state machine and apply_voice skeleton`

---

## Files Changed

### 新建文件

| 文件 | 描述 |
|---|---|
| `crates/lingxi-ai/src/voice/session.rs` | `SessionStore`、`ActiveSession`、`Tombstone`、`SessionRoute` 完整实现 |
| `crates/lingxi-ai/src/runtime/mod.rs` | `AiRuntime` 结构（含 `generation` 字段）；`dispatch_at`、`timer_fired`、`deliver`、`with_privacy_context` 从 `scheduler.rs` 迁移 |
| `crates/lingxi-ai/src/runtime/voice.rs` | `apply_voice` 实现：Start / Ready / AudioProgress / Cancel / Fail / Dispose 六种 payload；Finish / Final / TimerFired 留 `todo!()` |
| `crates/lingxi-ai/tests/common/mod.rs` | 测试辅助函数：`voice_input`、`start`、`cancel`、`ready`、`dispose`、`frame_state`、`is_applied`、`is_dropped`、`is_rejected` |
| `crates/lingxi-ai/tests/voice_session.rs` | 17 个集成测试，覆盖 §4.3 / §4.4 / §4.5 |

### 修改文件

| 文件 | 变更 |
|---|---|
| `crates/lingxi-ai/src/lib.rs` | `mod runtime;` + `pub use runtime::AiRuntime;`；从 `scheduler` 导出中删除 `AiRuntime` |
| `crates/lingxi-ai/src/voice/mod.rs` | `pub(crate) mod session;`；删除 `Transcript` 上的过渡性 `#[allow(unused_imports)]` |
| `crates/lingxi-ai/src/scheduler.rs` | 删除已迁移到 `runtime/mod.rs` 的 `AiRuntime` 及其全部 impl（约 220 行）；保留 `Scheduler` 结构不变 |
| `crates/lingxi-ai/src/voice/transcript.rs` | 删除过渡性 `#[allow(dead_code)]`（Task 6 已接线，不再需要） |
| `crates/lingxi-ai/src/voice/frame.rs` | 删除尾部空行（clippy 整理） |
| `crates/lingxi-ai/src/voice/normalize.rs` | 格式整理（clippy 行宽） |
| `crates/lingxi-ai/src/voice/types.rs` | `is_active()` 格式整理 |
| `crates/lingxi-ai/tests/provider.rs` | 格式整理（clippy 行宽，无逻辑变更） |
| `crates/lingxi-ai/tests/scheduler.rs` | 删除多余空行，格式整理 |
| `crates/lingxi-ai/tests/source_constraints.rs` | 格式整理（行宽） |
| `crates/lingxi-ai/tests/voice_types.rs` | use 语句格式整理 |

---

## 原始执行命令与结果（`29b7e55`）

以下结果保留自 Task 6 原始实现提交，未作为本次 review fix 的独立复验结果。

```
cargo test -p lingxi-ai --test voice_session
```
→ **17/17 passed**, 0 failed, 0 ignored

```
cargo test --workspace
```
→ 全 workspace 全部通过，0 failed

```
cargo clippy --workspace -- -D warnings
```
→ 0 errors, 0 warnings

---

## 设计决策与合规性检查

### AiRuntime.generation 字段
`AiRuntime` 新增顶层 `generation: Generation` 字段，独立于 `scheduler.current_generation()`。语音事件（非 Scheduler 驱动）通过 `advance_generation()` 推进此字段；键盘/剪贴板路径通过 `finish_scheduler_step` 将 `scheduler.current_generation()` 取 max 后写回。`keyboard_timer_survives_voice_generation_bump` 测试验证了两条路径的 generation 隔离性——键盘 Track C timer 以旧 generation G1 发出后，语音 Hypothesis 推进全局 generation，timer_fired(G1) 仍正确触发 ProviderRequest。

### SessionRoute 与 Dispose 路由
`route_inactive` 在无活动会话时处理 Dispose：tombstone 存在且 session_id 匹配 → sequence 检查后返回 `Active`；`apply_active` 中 `Dispose` payload 调用 `apply_dispose()`，先检查 `active().is_some()`——若有活动会话则 `InvalidState`，否则调 `dispose_tombstone()`。此路径通过 `dispose_releases_tombstone_and_returns_idle` 测试（含 duplicate sequence Drop 校验）。

### todo!() 占位合规
`Finish`、`Final(_)`、`TimerFired { .. }` 三条 payload 命中 `todo!("Task 7/8 implements final and timer transitions")`。本任务测试不触发这三条路径，编译通过，clippy 无 `unreachable_patterns` 警告。

### Task 7/8 字段占位
`ActiveSession.deadline_ms` 与 `wake_generation` 带 `#[allow(dead_code)]`，符合 spec 约定（Task 8 填入后删除 allow）。

### Transcript 接线
`apply_hypothesis` 调用 `transcript.apply_hypothesis()`，`apply_committed` 调用 `transcript.apply_committed()` 与 `transcript.committed()`——过渡性 `#[allow(dead_code)]` 已清除，无 dead_code 警告。

---

## Remaining Concerns

1. **`active().is_some()` 检查在 `apply_dispose` 中**：当前用 `session_store.active().is_some()` 判断 active 存在后返回 InvalidState，再在 `else` 分支调 `dispose_tombstone()`。若将来 `route_inactive` 路径传入 Dispose 但 active 同时存在（理论上不可能，因 route 先判断），可能误返回 InvalidState 而非 Drop——但 route 逻辑保证了互斥，此路径在当前状态机下不可达。

2. **`seal_active` 中 `into_parts()` 返回值被丢弃**：`let _parts = active.transcript.into_parts();` 仅清空 transcript，返回值未用。Task 7 Finish / Final 路径可能需要 committed 文本写入 `FinalText`——届时需在 `seal_active` 或 terminal frame 构建处补充。

3. **`make_summary` 中 `final_origin` 为 `None`**：Cancel / Fail 路径传入 `None`。Task 7 的 Final payload 需按 origin 类型（`Committed` / `UserFinal` 等）填入；届时 `make_summary` 或 `apply_voice` 调用侧需更新。

4. **`SessionId::new` / `Sequence::new` 的 `pub` 可见性**：`tests/common/mod.rs` 调用了 `SessionId::new(u64)` 和 `Sequence::new(u64)`，这两个构造器目前为 `pub`——若后续 spec 要求改为 `pub(crate)` 或加校验，需同步更新测试辅助。

---

## Review fix（2026-10-04）

**对应审查：** `task-6-review.md`  
**Fix commit：** `5d55a08b6bc46bb841e4acd790787bc250a41416`

### F1 — 统一 generation 推进规则

- `AiRuntime` 增加 `last_dispatch_key`，把宿主 `generation` 仅作为已接受调度的单调去重键；`<= last_dispatch_key` 返回 `Noop`。
- 实际交给 Scheduler 的 generation 为 `max(host_generation, runtime_generation + 1)`（加法使用饱和语义），确保语音先推进全局 generation 后，后续合法键盘/剪贴板调度仍严格推进统一 generation。
- 仅在 Scheduler 确实接受调度并推进时更新 `last_dispatch_key`。
- 新增集成测试 `dispatch_after_voice_bump_uses_host_key_only_for_dedup`，覆盖“语音先推进 → 较小但递增的宿主键被接受 → 重复键 Noop → 下一宿主键继续推进”。

**修复后结论：** F1 addressed。

### F2 — preview 文本分配预算

- `Transcript::apply_hypothesis` 直接把输入与当前 preview 比较，不再克隆旧 preview。
- `Transcript::apply_committed` 在写入前根据 hypothesis 前缀关系计算 changed，直接移动输入 `String`，不再克隆输入或旧 preview。
- `clear_hypothesis` 使用 `take()` 后比较，不再克隆旧 preview。
- changed 帧只在 `runtime/voice.rs` 构造 `VoiceFrame.preview` 时保留一次必要的 `to_owned()`。

**修复后结论：** F2 addressed。

### 修复后验证

所有 Cargo 命令均经 `/tmp/lingxi-cargo.lock` 串行执行 `/tmp/lingxi-cargo-guard.sh`；三次 free+inactive+speculative 估算均高于 4.0 GiB，未触发 purge。

```bash
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh \
  cargo test -p lingxi-ai --test voice_session
```

- 内存门禁：11.7 GiB。
- 结果：18 passed，0 failed。

```bash
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh \
  cargo test --workspace
```

- 内存门禁：11.6 GiB。
- 结果：PASS，workspace 0 failed（`lingxi-learning` 的 1 个既有 ignored full-capacity acceptance 保持 ignored）。

```bash
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh \
  cargo clippy --workspace -- -D warnings
```

- 内存门禁：11.5 GiB。
- 结果：PASS，0 errors，0 warnings。

### 修复后剩余 concerns

- Task 6 原报告列出的 4 项分期 concern 保留，均未因本次 F1/F2 修复扩大或改变。
- Task 7/8 的 `todo!()`、Task 9 的 request registry 收口等仍由后续任务负责；本次未越界处理。
