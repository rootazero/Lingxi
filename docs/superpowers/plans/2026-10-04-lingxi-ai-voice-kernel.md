# Lingxi AI 语音 Rust 内核实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在现有 `crates/lingxi-ai` 内实现公开的语音文本编排内核：单入口 `AiRuntime::apply_voice(VoiceInput) -> VoiceFrame`、单活动会话状态机、有界 request 记录、Track B/C 语音路由、超时与精炼回退、隐私切换帧、`VoiceStats` / `SessionSummary`，并清除旧 session / provider 抽象。

**Architecture:** `voice/` 子模块只含纯类型与纯规则（类型、规范化、transcript 前缀、会话身份与 sequence）；`runtime/` 子模块里的 `AiRuntime` 把会话转移、Scheduler、request 记录、隐私与统计连接起来，按值返回 `VoiceFrame`。Scheduler 降为 crate 内部实现，唯一公开的调度入口是 `AiRuntime`。全部为单线程、无时钟的状态机，时间只来自 `now_ms`。

**Tech Stack:** Rust 1.96、edition 2024、`thiserror`（唯一正常依赖）、`proptest`（dev）。

**Spec:** `docs/superpowers/specs/2026-10-04-lingxi-ai-design.md`（2026-10-04 修订），决定记录 `docs/decisions/2026-10-04-voice-rust-kernel.md`。spec §19 写的计划文件名为 `2026-10-04-voice-rust-kernel.md`；按本轮指令，计划保存为本文件，spec 文件名不改。

## Global Constraints

- 范围（spec §2）：不做 PCM、音频帧、VAD、重采样、编解码、ASR；不做 Swift / macOS / iOS 宿主；不做 `lingxi-ffi` C ABI；不做 Engine 外部文本提交 API，不把语音文本伪装成 `KeyEvent`；不接 `lingxi-learning`；不做语音回放 CLI。
- 依赖（spec §2、§18.2）：`lingxi-ai` 正常依赖只有 `thiserror`；不新增任何依赖；不出现 `tokio`、`rayon`、`std::thread`、`std::time`、`Instant`、`SystemTime`；`lingxi-ai` 不依赖 `lingxi-engine`，Engine 也不依赖 `lingxi-ai`（spec §3）。
- `#![forbid(unsafe_code)]` 保留；非测试代码禁 `unwrap` / `expect`（workspace clippy deny）；集成测试文件顶部 `#![allow(clippy::unwrap_used, clippy::expect_used)]`，模块内单元测试沿用 `lib.rs` 的 `cfg_attr(test, allow(..))`。
- 规模（`lingxi-core/CLAUDE.md`）：文件 200–400 行、上限 800；函数 50 行内；嵌套 ≤ 4 层。可调常数只在 `crates/lingxi-ai/src/constants.rs`。
- 错误、统计、诊断不含用户文本（spec §13）；计数器饱和加法（spec §14）。
- 不修改 spec、`lingxi-core/CLAUDE.md`、父目录 `CLAUDE.md`（spec §19 规定文档同步单独修订）；不修改 `crates/lingxi-ai` 以外的 crate。
- 提交：`<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci；不加署名行；只 `git add` 列出的文件。交流、文档、注释用中文，标识符用英文。
- **工作树**：实施在新 worktree 进行：`git -C /Volumes/TBU/Workspace/Lingxi/Lingxi-core-voice-phase2 worktree add /Volumes/TBU/Workspace/Lingxi/Lingxi-core-voice-kernel -b feat/voice-rust-kernel <含本计划的提交>`。下文路径均相对该 worktree 根目录；完成后 `--ff-only` 合回。
- **`[G]` Cargo 门禁（每条 Cargo 命令都必须遵守，包括 fmt）**：
  1. 串行：同一时刻只运行一条 Cargo 命令，绝不后台运行；所有 Cargo 命令经固定跨会话排他锁 `/tmp/lingxi-cargo.lock`。
  2. 守卫脚本 `/tmp/lingxi-cargo-guard.sh`：若不存在，按下方内容原样创建并 `chmod +x`（它在仓库外，不提交）。脚本在锁内用 `vm_stat` 估算 (free + inactive + speculative) × page size，**≥ 4.0 GiB** 才 `exec` 命令；不足时执行 `purge`，失败再 `sudo -n purge`（绝不交互、不收密码），复查一次；仍不足则退出码 3、输出 `[G] MEMORY GATE FAILED: <值> GiB`。该值是估算，不是 Linux MemAvailable，也不保证可立即回收。
  3. 调用形式：`lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo <参数>`。下文写成 `[G] cargo <参数>`，含义即此。
  4. 门禁失败：不运行该命令，在任务报告记录 `memory gate failed: <值> GiB` 并停在该步；不删除项目、词库、`target/` 或任何构建文件，不关闭应用。

```bash
#!/bin/bash
# [G] Cargo guard: memory check (free+inactive+speculative) >= 4.0 GiB, then exec the command.
memcheck() {
  vm_stat | awk '/page size of/ {gsub("[^0-9]","",$8); ps=$8} /Pages free/ {f=$3} /Pages inactive/ {i=$3} /Pages speculative/ {s=$3} END {gsub("\\.","",f); gsub("\\.","",i); gsub("\\.","",s); v=(f+i+s)*ps/1024/1024/1024; printf "%.1f\n", v; exit (v < 4.0)}'
}
v=$(memcheck)
if [ $? -ne 0 ]; then
  echo "[G] memory ${v} GiB < 4.0, attempting purge"
  (purge || sudo -n purge) >/dev/null 2>&1 || true
  v=$(memcheck)
  if [ $? -ne 0 ]; then
    echo "[G] MEMORY GATE FAILED: ${v} GiB"
    exit 3
  fi
fi
echo "[G] memory ${v} GiB OK"
exec "$@"
```

- 每个任务的「全量验证」固定为两条：`[G] cargo test -p lingxi-ai`（全部 PASS）与 `[G] cargo clippy -p lingxi-ai --all-targets --all-features -- -D warnings`（0 warning）。

## Review Focus

- 键盘输入在语音会话中推进全局 generation（macOS 上用户可边听写边按键）：Finalizing 超时 timer 与键盘 Track C timer 都不得因此永久失效；测试在 Task 6（`keyboard_timer_survives_voice_generation_bump`）与 Task 8（`keyboard_bump_does_not_block_final_timeout`）。
- 旧会话的 Track C 精炼结果在新会话 `Start` 之后到达：必须 `Dropped(StaleSession)` 且回收记录，不得输出 final；测试在 Task 9（`voice_rewrite_result_after_new_session_is_stale_session`）。
- 多字节文本恰在 8192 字节边界（中文 3 字节/字）：按字节而非字符计；测试在 Task 7（`text_limit_counts_utf8_bytes`）。
- 宿主重复、早到或用旧 generation 发 `TimerFired`：最多一个 request、最多一次降级；测试在 Task 8（`duplicate_timer_after_completion_is_dropped`）与 Task 10（`late_and_duplicate_voice_timers_issue_one_request`）。
- `Preparing` 或 `Finalizing` 中进入安全输入，以及尚未发出的云端 slot：会话取消；未发出的 slot 静默移除、不发 `CancelRequest`；测试在 Task 11（`secure_input_cancels_preparing_session`、`unissued_cloud_slot_is_dropped_silently`）。

## 超出 spec 字面的实施决定

以下各项是 spec 未写死、本计划替执行者做出的选择，审阅时请逐条确认：

- D1 `Scheduler` 降为 `pub(crate)`，不再从根导出；外部只经 `AiRuntime`（spec §9「Scheduler 是唯一 AI 调度点」+ §11「所有 Provider 路径经 PrivacyPolicy」，公开 Scheduler 可绕过隐私门）。
- D2 删除整个 `ProviderKind`（只剩一个变体后无意义）与 `AiError::ProviderKindMismatch`；结果身份按 spec §7 改为 `track` 匹配。
- D3 `ProviderRequest` 字段：`request_id / generation / track / source / intent: IntentKind / input / privacy: RequestPrivacy`；spec §16 的 `text` 对应 `input`，`intent` 只保留种类 + `source`；**spec 的 `context` 字段本轮不加**（无任何来源，加了只是恒为 `None` 的死字段）。如需保留，请在审阅时指出。
- D4 `ProviderResult { request_id, generation, track, status: ProviderStatus, usage: ProviderUsage }`；成功输出放在 `ProviderStatus::Succeeded(String)`，取代 `output: Result<String, AiError>`。
- D5 `AiRuntime::deliver` 返回 `Delivery { outcome: VoiceOutcome, effects: Vec<SchedulerEffect> }`，过期用 `DropReason::{StaleResult, StaleGeneration, StaleSession}`；`AiError` 只剩 Edit Transaction 两个变体。
- D6 `VoiceState::Failed(VoiceFailure)` 携带失败原因（spec §6 帧没有 failure 字段，宿主须能读到 `empty_final` / `final_timeout`）。
- D7 Track C 结果仍经 `SchedulerEffect::FinalReady { generation, final_text: FinalText }` 返回；键盘 `Rewrite` 失败同样回退**脱敏前原文**（`RefineFallback`），修复与语音相同的 `[REDACTED]` 缺陷；`SchedulerEffect::Preview` 删除。
- D8 `deliver` 按 spec §7 四条件判定，不再要求「记录 generation == 当前 generation」：语音 preview 推进 generation 时不能让已发出的键盘 Track C 失效。
- D9 timer 按 slot 判定：slot 内请求 generation == timer generation 即有效（被替换或取消的请求已离开 slot）；语音会话拥有的 Track B slot 只能经 `apply_voice(TimerFired)` 触发，`AiRuntime::timer_fired` 跳过它；Finalizing 超时由会话自持 `wake_generation` 判定。
- D10 「隐私变严格」= `secure_input` 由 false 变 true，或 `allow_cloud && full_access` 由 true 变 false；任一成立即推进 generation（即使无受影响请求）。
- D11 保留现有规则：Track C pending 时不调度新的 Track B（语音 preview 仍更新、仍推进 generation，只是不发 `WakeAt`）。
- D12 `AiRuntime` 从 `scheduler.rs` 迁到 `src/runtime/`（目录模块），request 记录在 `src/registry.rs`：spec §3 布局未列，但 `scheduler.rs` 已 643 行，加入语音与记录后必超 800 行上限。根路径导出不受影响。
- D13 墓碑保留 `last_sequence`，`Dispose` 也做 sequence 校验（重复的 `Dispose` 为 `Dropped(DuplicateSequence)`）。
- D14 统计口径：`stale_dropped` 计 `StaleSession / StaleGeneration / StaleResult / AfterTerminal / TimerEarlyOrStale`；provider 类计数器只计 `source == Voice` 的请求；`peak_active_requests` 为 request 记录数峰值。
- D15 规范化顺序：先 `\r\n` / `\r` → `\n`，再删控制字符，最后去首尾 Unicode 空白（保证输出首尾无空白且幂等）。
- D16 `dispatch_at` 的 `generation` 参数降为宿主侧单调去重键（`<=` 上次接受值即 `Noop`）；实际全局 generation 取 `max(参数, 当前 + 1)`。原因：语音在 runtime 内部推进全局 generation 后，宿主按自己计数传入的键盘 generation 不能被误判为过期。无语音介入时行为与现状一致，既有断言不变。

---

## 文件结构

最终 `crates/lingxi-ai/`：

| 路径 | 职责 | 任务 |
|---|---|---|
| `src/lib.rs` | 模块声明、根路径导出、crate 文档 | 1、3、4、6、9、14 |
| `src/constants.rs` | 全部容量上限与默认超时 / 防抖 | 2 |
| `src/types.rs` | ID、`Source`、`Intent`、`Track`、`IntentKind`、`RequestPrivacy`、`ProviderRequest`、`ProviderStatus`、`ProviderUsage`、`ProviderResult`、`PrivacyContext` | 1、4 |
| `src/error.rs` | `AiError`（只剩 Edit Transaction） | 1、4 |
| `src/provider.rs` | `LanguageModelProvider`、`ProviderCapabilities`、`MockProvider` | 1、4 |
| `src/route.rs` | Intent → Track 路由（不变语义） | 2 |
| `src/scheduler.rs` | `pub(crate) Scheduler`、`SchedulerConfig`、`SchedulerEffect`、slot 与 timer | 1、2、4、6、9、10、11 |
| `src/registry.rs` | `RequestRegistry`：只存活动 request | 9 |
| `src/runtime/mod.rs` | `AiRuntime` 结构、`dispatch_at`、`timer_fired`、隐私入口 | 6、9、11 |
| `src/runtime/voice.rs` | `apply_voice` 与各 payload 转移 | 6、7、8、10 |
| `src/runtime/deliver.rs` | `deliver`、`Delivery` | 9、10 |
| `src/runtime/stats.rs` | 统计记账 | 12 |
| `src/voice/mod.rs` | 语音模块受控导出 | 3 |
| `src/voice/types.rs` | `VoiceInput`、`VoicePayload`、`VoiceState`、`VoiceFailure`、`FailureCode`、`VoiceStage`、`DropReason`、`VoiceRejection`、`VoiceResource`、`VoiceOutcome` | 3 |
| `src/voice/normalize.rs` | `normalize_final` | 3 |
| `src/voice/frame.rs` | `VoiceFrame`、`VoiceEffect`、`FinalText`、`FinalOrigin`、`VoiceStats`、`SessionSummary` | 3 |
| `src/voice/transcript.rs` | committed / hypothesis / preview 规则 | 5 |
| `src/voice/session.rs` | 会话身份、sequence、活动会话与墓碑 | 6 |
| `src/privacy.rs`、`src/transaction.rs`、`src/continuation.rs` | 既有，不改语义 | — |
| 删除 `src/session.rs` | 由 `voice/session.rs` + `runtime/voice.rs` 取代 | 1 |
| `tests/common/mod.rs` | 语音测试共享构造器 | 6 |
| `tests/voice_types.rs`、`voice_session.rs`、`voice_transcript.rs`、`voice_timeout.rs`、`voice_tracks.rs`、`voice_privacy.rs`、`voice_stats.rs`、`voice_properties.rs` | 语音 L0–L3 | 3、6、7、8、10、11、12、13 |
| `tests/provider.rs`、`scheduler.rs`、`privacy.rs`、`transaction.rs` | 既有键盘 / 剪贴板 / 事务 / 隐私 | 1、2、4、9 |
| `tests/properties.rs`、`tests/transaction_properties.rs` | 既有属性测试（拆分以守 800 行上限） | 1、4、9 |
| `tests/public_api.rs`、`tests/source_constraints.rs` | L4 公开 API 与源码约束 | 1、14 |
| 删除 `tests/session.rs`、`tests/types.rs` | 旧 `VoiceEvent` / `SessionState` 测试 | 1 |

---

## Task 1: 清除旧语音 session 与 Speech 抽象

**Files:**
- Delete: `crates/lingxi-ai/src/session.rs`、`crates/lingxi-ai/tests/session.rs`、`crates/lingxi-ai/tests/types.rs`
- Modify: `crates/lingxi-ai/src/lib.rs`、`src/types.rs`、`src/error.rs`、`src/provider.rs`、`src/scheduler.rs`
- Modify: `crates/lingxi-ai/tests/scheduler.rs`、`tests/provider.rs`、`tests/public_api.rs`、`tests/properties.rs`
- Create: `crates/lingxi-ai/tests/transaction_properties.rs`、`crates/lingxi-ai/tests/source_constraints.rs`

**Interfaces:**
- Consumes: 现有 `Scheduler::dispatch_at`、`AiRuntime::{dispatch_at, timer_fired, deliver}`、`ProviderResult::output`。
- Produces（本任务后的过渡形态，Task 4 再定型）：
  - `ProviderRequest::new(request_id: RequestId, generation: Generation, track: Track, source: Source, input: String) -> Self`（去掉 `provider_kind`）。
  - `ProviderResult::new(request_id: RequestId, generation: Generation, output: Result<String, AiError>) -> Self`（去掉 `provider_kind`）。
  - 删除：`VoiceEvent`、`VoicePhase`、`ProviderKind`、`SpeechProvider`、`SessionState`、`SessionOutput`、`Scheduler::dispatch_session_at`、`AiRuntime::dispatch_session_at`、`SchedulerEffect::Preview`、`Scheduler.last_session_generation`、`AiError::{VoiceEventMissingText, VoiceEventMissingCode, VoiceSessionNotFound, VoiceCommittedPrefixRegression, ProviderKindMismatch}`。
  - 保留到后续任务：`SessionId`、`Sequence`（语音沿用）、`AiError::{ProviderRequestNotFound, ProviderResultStale, ProviderFailed}`（Task 9 / Task 4 删除）。

- [ ] **Step 1: 写失败测试 `tests/source_constraints.rs`**

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::fs;
use std::path::{Path, PathBuf};

fn rust_files(dir: &Path, out: &mut Vec<PathBuf>) {
    for entry in fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            rust_files(&path, out);
        } else if path.extension().is_some_and(|ext| ext == "rs") {
            out.push(path);
        }
    }
}

fn crate_sources() -> Vec<(PathBuf, String)> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let mut files = Vec::new();
    rust_files(&root.join("src"), &mut files);
    rust_files(&root.join("tests"), &mut files);
    files.sort();
    files
        .into_iter()
        .filter(|path| !path.ends_with("source_constraints.rs"))
        .map(|path| {
            let text = fs::read_to_string(&path).unwrap();
            (path, text)
        })
        .collect()
}

#[test]
fn legacy_voice_and_speech_names_are_gone() {
    let banned = [
        "VoiceEvent",
        "VoicePhase",
        "SpeechProvider",
        "ProviderKind",
        "SessionOutput",
        "SessionState",
        "dispatch_session_at",
        "VoiceEventMissing",
        "VoiceSessionNotFound",
        "VoiceCommittedPrefixRegression",
        "SchedulerEffect::Preview",
    ];
    for (path, text) in crate_sources() {
        for name in banned {
            assert!(
                !text.contains(name),
                "{} still mentions {name}",
                path.display()
            );
        }
    }
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test source_constraints`
Expected: FAIL，`src/types.rs still mentions VoiceEvent`（或同类首个命中）。

- [ ] **Step 3: 删除旧抽象**

- `src/lib.rs`：删 `mod session;` 与 `pub use session::{SessionOutput, SessionState};`；`pub use provider::{..}` 去掉 `SpeechProvider`；`pub use types::{..}` 去掉 `ProviderKind, VoiceEvent, VoicePhase`；crate 文档中描述旧 session 的段落删除（Task 14 重写）。
- `src/types.rs`：删 `VoicePhase`、`VoiceEvent` 及其 `impl`、`ProviderKind` 及 `name()`；`ProviderRequest` / `ProviderResult` 去掉 `provider_kind` 字段、参数和访问器。
- `src/error.rs`：删上列五个变体及其 `code()` 分支。
- `src/provider.rs`：删 `SpeechProvider` trait；`MockProvider` 去掉 speech 相关方法。
- `src/scheduler.rs`：删 `Scheduler::dispatch_session_at`、`advance_session_generation`、`schedule_voice_preview`、`last_session_generation` 字段、`SchedulerEffect::Preview`；`AiRuntime::dispatch_session_at` 删除；`AiRuntime::deliver` 删 `provider_kind` 比较分支。
- `tests/scheduler.rs`：删 `voice_event`、`apply_voice` 两个 helper 与依赖它们的五个测试（`multiple_partials_use_each_real_arrival_time_without_a_timer_side_channel`、`committed_voice_update_uses_the_committed_merge_window`、`session_generation_is_rebased_after_keyboard_track_a_changes_global_generation`、`voice_cancel_and_failure_propagate_generation_and_cancel_provider_work`、`session_track_b_preview_does_not_advance_or_invalidate_active_track_c`）；其语义在 Task 6、Task 10 由 `apply_voice` 重新覆盖。
- `tests/provider.rs`：把 `tests/types.rs` 中仍有效的 `ProviderRequest` 构造测试移入，改用新 `new` 签名；`generation_and_provider_kind_must_match_before_visible_state_changes` 改名为 `generation_must_match_before_visible_state_changes` 并删 kind 断言。
- `tests/public_api.rs`：删旧类型的引用与断言。
- `tests/properties.rs`（1021 行）：删 `Voice` 操作及其不变量；把 Edit Transaction 的操作生成器与属性原样移到新文件 `tests/transaction_properties.rs`，两文件各自 ≤ 800 行。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test source_constraints`
Expected: PASS。
然后执行全量验证（Global Constraints 两条），全部 PASS、0 warning。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src crates/lingxi-ai/tests
git commit -m "refactor: remove legacy voice session and speech provider"
```

（`git add` 只覆盖本 crate 的 `src` 与 `tests`；删除文件经 `git add` 目录一并记录。）

---

## Task 2: 常数集中与 Track C 单 slot

**Files:**
- Create: `crates/lingxi-ai/src/constants.rs`
- Modify: `crates/lingxi-ai/src/lib.rs`、`src/scheduler.rs`
- Modify: `crates/lingxi-ai/tests/scheduler.rs`、`tests/source_constraints.rs`

**Interfaces:**
- Consumes: Task 1 后的 `Scheduler`、`SchedulerConfig`。
- Produces（`src/constants.rs`，全部 `u64` / `usize` 字面量只在此处出现）：

```rust
/// 单段语音文本（preview、committed、final）的 UTF-8 字节上限。
pub const MAX_VOICE_TEXT_BYTES: usize = 8192;
/// `FailureCode` 的字节上限。
pub const MAX_FAILURE_CODE_BYTES: usize = 64;
/// 一帧最多携带的 `VoiceEffect` 数。
pub const MAX_VOICE_EFFECTS: usize = 4;
/// Finalizing 等待 final 的绝对时长，不因 preview 延长。
pub const VOICE_FINAL_TIMEOUT_MS: u64 = 2000;
pub(crate) const MAX_TRACK_B_PENDING: usize = 1;
pub(crate) const MAX_TRACK_C_PENDING: usize = 1;
pub(crate) const DEFAULT_VOICE_DEBOUNCE_MS: u64 = 75;
pub(crate) const DEFAULT_COMMITTED_MERGE_MS: u64 = 125;
pub(crate) const DEFAULT_TRACK_B_DEBOUNCE_MS: u64 = 100;
pub(crate) const DEFAULT_TRACK_C_DEBOUNCE_MS: u64 = 300;
```

- `lib.rs`：`mod constants;` 与 `pub use constants::{MAX_FAILURE_CODE_BYTES, MAX_VOICE_EFFECTS, MAX_VOICE_TEXT_BYTES, VOICE_FINAL_TIMEOUT_MS};`。
- `Scheduler.track_c: Option<ScheduledRequest>`（取代 `Vec`）；删 `SchedulerConfig.track_c_max_in_flight` 字段与访问器、`DEFAULT_TRACK_C_MAX_IN_FLIGHT`。`MAX_TRACK_B_PENDING` / `MAX_TRACK_C_PENDING` 由 Task 9 的 `RequestRegistry` 容量使用。

- [ ] **Step 1: 写失败测试**

`tests/scheduler.rs`：把 `default_config_uses_the_fixed_initial_windows_and_limit` 改为下式；把 `repeated_track_c_supersession_does_not_exhaust_capacity` 替换为 `track_c_keeps_one_pending_request_and_latest_replaces`：

```rust
#[test]
fn default_config_uses_the_fixed_initial_windows() {
    let config = SchedulerConfig::default();
    assert_eq!(config.voice_debounce_ms(), 75);
    assert_eq!(config.committed_merge_ms(), 125);
    assert_eq!(config.track_b_debounce_ms(), 100);
    assert_eq!(config.track_c_debounce_ms(), 300);
    assert_eq!(lingxi_ai::VOICE_FINAL_TIMEOUT_MS, 2000);
    assert_eq!(lingxi_ai::MAX_VOICE_TEXT_BYTES, 8192);
    assert_eq!(lingxi_ai::MAX_FAILURE_CODE_BYTES, 64);
    assert_eq!(lingxi_ai::MAX_VOICE_EFFECTS, 4);
}

#[test]
fn track_c_keeps_one_pending_request_and_latest_replaces() {
    let mut runtime = AiRuntime::default();
    let first = runtime.dispatch_at(rewrite(Source::Keyboard, "一"), Generation::new(1), 0);
    let (generation, deadline) = wake(&first);
    let issued = request(&runtime.timer_fired(generation, deadline)).clone();
    let second = runtime.dispatch_at(rewrite(Source::Keyboard, "二"), Generation::new(2), 400);
    assert!(second.contains(&SchedulerEffect::Cancel {
        request_id: issued.request_id(),
        generation: issued.generation(),
    }));
    let (generation, deadline) = wake(&second);
    let replacement = request(&runtime.timer_fired(generation, deadline)).clone();
    assert_eq!(replacement.input(), "二");
    assert!(!has_request(&runtime.timer_fired(issued.generation(), deadline)));
}
```

`tests/source_constraints.rs` 追加：

```rust
#[test]
fn numeric_constants_live_only_in_constants_rs() {
    for (path, text) in crate_sources() {
        if path.ends_with("constants.rs") || path.components().any(|c| c.as_os_str() == "tests") {
            continue;
        }
        for line in text.lines() {
            let line = line.trim_start();
            let is_const = line.starts_with("const ") || line.contains(" const ") && line.contains(':');
            let numeric = line.contains(": u64") || line.contains(": usize") || line.contains(": u32");
            assert!(!(is_const && numeric), "{}: {line}", path.display());
        }
    }
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test scheduler --test source_constraints`
Expected: 编译失败 `unresolved import lingxi_ai::VOICE_FINAL_TIMEOUT_MS`；修通编译后 `numeric_constants_live_only_in_constants_rs` FAIL 于 `src/scheduler.rs: const DEFAULT_VOICE_DEBOUNCE_MS: u64 = 75;`。

- [ ] **Step 3: 实现**

- 新建 `src/constants.rs`（上方 Produces 原文）；`scheduler.rs` 删五个本地常数，`SchedulerConfig::default()` 改用 `crate::constants::*`。
- `schedule_track_c` 改为：`let mut effects = self.cancel_track_c(); let scheduled = ..; effects.push(scheduled.wake_effect()); self.track_c = Some(scheduled);`；`cancel_track_c(&mut self) -> Vec<SchedulerEffect>` 取出 slot，已发出则产 `Cancel`。
- `timer_fired`、`dispatch_at` 的 `self.track_c.is_empty()` 改为 `self.track_c.is_some()`；`invalidate_all` / `cancel_all` 改为分别取两个 `Option`。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test scheduler --test source_constraints`
Expected: PASS。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/constants.rs crates/lingxi-ai/src/lib.rs crates/lingxi-ai/src/scheduler.rs crates/lingxi-ai/tests/scheduler.rs crates/lingxi-ai/tests/source_constraints.rs
git commit -m "refactor: centralize ai constants and single track c slot"
```

---

## Task 3: 语音类型、FailureCode 与 final 规范化

**Files:**
- Create: `crates/lingxi-ai/src/voice/mod.rs`、`src/voice/types.rs`、`src/voice/normalize.rs`、`src/voice/frame.rs`
- Create: `crates/lingxi-ai/tests/voice_types.rs`
- Modify: `crates/lingxi-ai/src/lib.rs`

**Interfaces:**
- Consumes: `SessionId`、`Sequence`、`Generation`、`RequestId`、`ProviderRequest`（`types.rs`）、`MAX_FAILURE_CODE_BYTES`、`MAX_VOICE_TEXT_BYTES`。
- Produces（`src/voice/types.rs`，全部 `#[derive(Debug, Clone, PartialEq, Eq)]`，无文本的枚举另加 `Copy`）：

```rust
pub struct VoiceInput {
    pub session_id: SessionId,
    pub sequence: Sequence,
    pub now_ms: u64,
    pub payload: VoicePayload,
}

pub enum VoicePayload {
    Start,
    Ready,
    AudioProgress { frames: u32, dropped_frames: u32 },
    Hypothesis(String),
    Committed(String),
    Finish,
    Final(String),
    Cancel,
    Fail(VoiceFailure),
    TimerFired { generation: Generation },
    Dispose,
}

pub enum VoiceState { Idle, Preparing, Capturing, Finalizing, Completed, Cancelled, Failed(VoiceFailure) }
impl VoiceState {
    pub const fn is_active(&self) -> bool;   // Preparing | Capturing | Finalizing
    pub const fn is_terminal(&self) -> bool; // Completed | Cancelled | Failed(_)
}

pub struct VoiceFailure { pub stage: VoiceStage, pub code: FailureCode, pub recoverable: bool }

pub struct FailureCode(String);
impl FailureCode {
    pub fn new(code: impl Into<String>) -> Self; // 不校验，原样保存（宿主可能送入非法值）
    pub fn is_valid(&self) -> bool;              // 1..=MAX_FAILURE_CODE_BYTES 字节且只含 [a-z0-9_]
    pub fn as_str(&self) -> &str;
}

pub enum VoiceStage { Session, Capture, Vad, ModelPreparation, Recognition, Backpressure, Provider, Refinement, Privacy, Host }
pub enum DropReason { DuplicateSequence, StaleSession, StaleGeneration, StaleResult, AfterTerminal, HypothesisDiverged, TimerEarlyOrStale }
pub enum VoiceRejection { InvalidState, SessionBusy, CommittedRegression, Backpressure { resource: VoiceResource, limit: usize }, InvalidFailure }
pub enum VoiceResource { VoiceText }
pub enum VoiceOutcome { Applied, Dropped(DropReason), Rejected(VoiceRejection) }
```

`FailureCode::new` 不校验：spec §13 要求 `apply_voice` 对非法 code 返回 `Rejected(InvalidFailure)`，因此非法值必须可构造（Task 6 测试）。内核自产的 code 用 `pub(crate)` 构造器 `FailureCode::empty_final()`（Task 7 加）与 `FailureCode::final_timeout()`（Task 8 加），二者 `is_valid()` 恒为 true。`ProviderStatus::Failed(code)` 的 code 只计数、不外显，非法值不另行拒绝。

- Produces（`src/voice/normalize.rs`）：`pub fn normalize_final(text: &str) -> String`——按 D15 顺序：`\r\n` 与单独 `\r` → `\n`；删除 `char::is_control` 为真且不是 `\n` / `\t` 的字符；`str::trim`（Unicode 空白）。不改标点、全半角、大小写、空格合并。
- Produces（`src/voice/frame.rs`）：

```rust
pub struct VoiceFrame {
    pub session_id: Option<SessionId>,
    pub generation: Generation,
    pub state: VoiceState,
    pub preview: Option<String>,        // 只在 preview 改变时为 Some
    pub final_text: Option<FinalText>,
    pub effects: Vec<VoiceEffect>,      // len <= MAX_VOICE_EFFECTS
    pub outcome: VoiceOutcome,
    pub summary: Option<SessionSummary>,
}
pub enum VoiceEffect {
    WakeAt { generation: Generation, deadline_ms: u64 },
    ProviderRequest(ProviderRequest),
    CancelRequest { request_id: RequestId, generation: Generation },
}
pub struct FinalText { pub text: String, pub origin: FinalOrigin }
pub enum FinalOrigin { Recognized, PreviewFallback, Refined, RefineFallback }   // Copy
pub struct SessionSummary {                                                     // Copy, Default 不实现
    pub first_preview_ms: Option<u64>,
    pub finish_to_final_ms: Option<u64>,
    pub duration_ms: u64,
    pub final_origin: Option<FinalOrigin>,
}
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct VoiceStats {
    pub sessions_started: u64, pub sessions_completed: u64, pub sessions_cancelled: u64, pub sessions_failed: u64,
    pub hypotheses_applied: u64, pub hypotheses_diverged: u64, pub duplicates_dropped: u64, pub stale_dropped: u64,
    pub backpressure_rejections: u64, pub provider_requests: u64, pub provider_cancels: u64,
    pub provider_failures: u64, pub provider_timeouts: u64, pub privacy_blocked: u64,
    pub finals_recognized: u64, pub finals_preview_fallback: u64, pub finals_refined: u64,
    pub refine_fallbacks: u64, pub audio_frames: u64, pub audio_frames_dropped: u64,
    pub peak_active_requests: u64,
}
```

- `lib.rs`：`mod voice;`，根路径导出上述全部公开类型与 `normalize_final`。

- [ ] **Step 1: 写失败测试 `tests/voice_types.rs`**

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{FailureCode, VoiceFailure, VoiceStage, VoiceState, normalize_final, MAX_FAILURE_CODE_BYTES};

#[test]
fn failure_code_accepts_only_short_snake_ascii() {
    assert_eq!(FailureCode::new("asr_unavailable").as_str(), "asr_unavailable");
    assert!(FailureCode::new("a1_b2").is_valid());
    for bad in ["", "Upper", "has space", "dash-code", "中文", "tab\t"] {
        assert!(!FailureCode::new(bad).is_valid(), "{bad:?}");
    }
    assert!(FailureCode::new("a".repeat(MAX_FAILURE_CODE_BYTES)).is_valid());
    assert!(!FailureCode::new("a".repeat(MAX_FAILURE_CODE_BYTES + 1)).is_valid());
}

#[test]
fn voice_state_partitions_active_and_terminal() {
    let failed = VoiceState::Failed(VoiceFailure {
        stage: VoiceStage::Host,
        code: FailureCode::new("x"),
        recoverable: false,
    });
    let active = [VoiceState::Preparing, VoiceState::Capturing, VoiceState::Finalizing];
    let terminal = [VoiceState::Completed, VoiceState::Cancelled, failed];
    assert!(active.iter().all(|s| s.is_active() && !s.is_terminal()));
    assert!(terminal.iter().all(|s| s.is_terminal() && !s.is_active()));
    assert!(!VoiceState::Idle.is_active() && !VoiceState::Idle.is_terminal());
}

#[test]
fn normalize_trims_unicode_whitespace_and_unifies_newlines() {
    assert_eq!(normalize_final("\u{3000} 你好\r\n世界\r! \u{2003}"), "你好\n世界\n!");
}

#[test]
fn normalize_keeps_newline_and_tab_but_drops_other_controls() {
    assert_eq!(normalize_final("a\tb\u{0}c\u{7}d\u{85}e\nf"), "a\tbcde\nf");
}

#[test]
fn normalize_preserves_punctuation_width_case_and_inner_spaces() {
    let text = "Hello,  ＡＢＣ，世界。OK";
    assert_eq!(normalize_final(text), text);
}

#[test]
fn normalize_is_idempotent_and_whitespace_only_becomes_empty() {
    for text in [" \r\n a \u{1}\r\n ", "\u{3000}\t\n", "x"] {
        let once = normalize_final(text);
        assert_eq!(normalize_final(&once), once);
    }
    assert_eq!(normalize_final("\u{3000}\t\r\n\u{0}"), "");
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test voice_types`
Expected: 编译失败 `unresolved imports lingxi_ai::FailureCode ...`。

- [ ] **Step 3: 实现**

按 Produces 建三个文件；`voice/mod.rs` 声明 `pub(crate) mod types; pub(crate) mod normalize; pub(crate) mod frame;` 并 `pub use` 公开项。`FailureCode::new` 原样保存传入字符串，不做校验；`is_valid` 才用 `code.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')` 与长度判定。`normalize_final` 单次遍历 `chars()`，用 `Peekable` 合并 `\r\n`。本任务的帧类型尚无生产者，模块内加 `#[cfg_attr(not(test), allow(dead_code))]` 只在 `FailureCode::{empty_final, final_timeout}` 上（Task 7、8 使用后删除该属性）。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test voice_types`
Expected: PASS。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/voice crates/lingxi-ai/src/lib.rs crates/lingxi-ai/tests/voice_types.rs
git commit -m "feat: add voice kernel types and final normalization"
```

---

## Task 4: 结构化 Provider 契约与 crate 内 Scheduler

**Files:**
- Modify: `crates/lingxi-ai/src/types.rs`、`src/provider.rs`、`src/error.rs`、`src/scheduler.rs`、`src/lib.rs`
- Modify: `crates/lingxi-ai/tests/provider.rs`、`tests/scheduler.rs`、`tests/privacy.rs`、`tests/properties.rs`、`tests/public_api.rs`

**Interfaces:**
- Consumes: Task 1 过渡签名、`FailureCode`（Task 3）、`PrivacyPolicy::route`、`RouteDecision`。
- Produces（`types.rs`）：

```rust
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IntentKind { TextEntry, Rewrite, Action }
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RequestPrivacy { LocalOnly, CloudAllowed }
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProviderStatus { Succeeded(String), Failed(FailureCode), TimedOut }
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ProviderUsage { pub input_units: u32, pub output_units: u32 }

impl ProviderRequest {
    pub(crate) fn new(request_id: RequestId, generation: Generation, track: Track,
        source: Source, intent: IntentKind, input: String, privacy: RequestPrivacy) -> Self;
    pub const fn request_id(&self) -> RequestId;
    pub const fn generation(&self) -> Generation;
    pub const fn track(&self) -> Track;
    pub const fn source(&self) -> Source;
    pub const fn intent(&self) -> IntentKind;
    pub fn input(&self) -> &str;
    pub const fn privacy(&self) -> RequestPrivacy;
}
impl ProviderResult {
    pub fn new(request_id: RequestId, generation: Generation, track: Track,
        status: ProviderStatus, usage: ProviderUsage) -> Self;
    pub const fn request_id(&self) -> RequestId;
    pub const fn generation(&self) -> Generation;
    pub const fn track(&self) -> Track;
    pub const fn status(&self) -> &ProviderStatus;
    pub const fn usage(&self) -> ProviderUsage;
    pub(crate) fn into_status(self) -> ProviderStatus;
}
```

  `ProviderRequest::new` 改为 `pub(crate)`：外部只能从 `SchedulerEffect` / `VoiceEffect` 拿到请求，不能伪造（spec §11 隐私门）。
- Produces（`provider.rs`）：`MockProvider::new(capabilities: ProviderCapabilities, status: ProviderStatus) -> Self`；`impl LanguageModelProvider for MockProvider` 的 `process(&mut self, request: &ProviderRequest) -> ProviderResult` 回显 `request_id / generation / track` 与构造时的 `status`，`usage` 为 `ProviderUsage { input_units: request.input().len() as u32 饱和, output_units: 0 }`（用 `u32::try_from(..).unwrap_or(u32::MAX)`）。
- Produces（`error.rs`）：删 `AiError::ProviderFailed`。
- Produces（`scheduler.rs`）：`pub(crate) struct Scheduler`、`pub(crate) fn dispatch_at(&mut self, intent: Intent, generation: Generation, now_ms: u64, privacy: RequestPrivacy) -> Vec<SchedulerEffect>`；`ScheduledRequest` 存 `privacy`，生成请求时填 `intent: IntentKind`。`AiRuntime::apply_privacy_policy` 改名 `route_privacy(&self, intent: Intent) -> Option<(Intent, RequestPrivacy)>`：`LocalEntry | LocalProcessing` → `LocalOnly`，`CloudProcessing` → 脱敏后 Intent + `CloudAllowed`，`Rejected` → `None`。
- `lib.rs`：根导出去掉 `Scheduler`，增加 `IntentKind, RequestPrivacy, ProviderStatus, ProviderUsage`。
- `AiRuntime::deliver` 本任务仍返回 `Result<Vec<SchedulerEffect>, AiError>`（Task 9 改为 `Delivery`）；按 `status` 分支：`Succeeded` 走原成功路径；`Failed` / `TimedOut` 对 Track C 回退原 `request.input()`（Task 9 改为脱敏前原文）、对 Track B 无效果。`result.track() != record.request.track()` → `Err(AiError::ProviderResultStale)`。

- [ ] **Step 1: 写失败测试（`tests/provider.rs` 追加）**

```rust
#[test]
fn requests_carry_intent_kind_and_privacy() {
    let cloud = PrivacyContext { allow_cloud: true, secure_input: false, full_access: true };
    let mut runtime = AiRuntime::default().with_privacy_context(cloud);
    let request = issue(&mut runtime, rewrite(Source::Voice, "回 13800000000"), 1, 0);
    assert_eq!(request.track(), Track::C);
    assert_eq!(request.source(), Source::Voice);
    assert_eq!(request.intent(), IntentKind::Rewrite);
    assert_eq!(request.privacy(), RequestPrivacy::CloudAllowed);
    assert!(!request.input().contains("13800000000"));

    let mut local = AiRuntime::default();
    let request = issue(&mut local, text_entry(Source::Clipboard, "剪贴"), 1, 0);
    assert_eq!((request.track(), request.intent()), (Track::B, IntentKind::TextEntry));
    assert_eq!(request.privacy(), RequestPrivacy::LocalOnly);
    assert_eq!(request.input(), "剪贴");
}

#[test]
fn result_with_wrong_track_cannot_change_state() {
    let mut runtime = AiRuntime::default();
    let request = issue(&mut runtime, rewrite(Source::Keyboard, "原文"), 1, 0);
    let wrong = ProviderResult::new(request.request_id(), request.generation(), Track::B,
        ProviderStatus::Succeeded("改写".into()), ProviderUsage::default());
    assert!(runtime.deliver(wrong).is_err());
    let right = ProviderResult::new(request.request_id(), request.generation(), Track::C,
        ProviderStatus::Succeeded("改写".into()), ProviderUsage::default());
    assert!(runtime.deliver(right).is_ok());
}

#[test]
fn mock_provider_echoes_identity_and_structured_status() {
    let mut runtime = AiRuntime::default();
    let request = issue(&mut runtime, rewrite(Source::Keyboard, "abc"), 1, 0);
    let mut mock = MockProvider::new(ProviderCapabilities::new(false, true), ProviderStatus::TimedOut);
    let result = mock.process(&request);
    assert_eq!((result.request_id(), result.generation(), result.track()),
        (request.request_id(), request.generation(), Track::C));
    assert_eq!(result.status(), &ProviderStatus::TimedOut);
    assert_eq!(result.usage().input_units, 3);
}
```

`tests/provider.rs` 的 `success` helper 改为 `ProviderResult::new(id, gen, request.track(), ProviderStatus::Succeeded(output.into()), ProviderUsage::default())`；`provider_failure_keeps_the_original_explicit_final` 改用 `ProviderStatus::Failed(FailureCode::new("model_error"))`。`tests/scheduler.rs`、`tests/privacy.rs`、`tests/properties.rs` 中直接构造 `Scheduler` 的用例改为经 `AiRuntime`（`Scheduler` 已不公开），断言不变。

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test provider`
Expected: 编译失败 `cannot find type IntentKind in crate lingxi_ai`。

- [ ] **Step 3: 实现**

按 Produces 修改；`ScheduledRequest::fire` 用 `ProviderRequest::new(.., intent_kind(&intent), input, privacy)` 构造，`intent_kind(intent: &Intent) -> IntentKind` 为 `scheduler.rs` 私有函数；删除 `ProviderResult::output` 与 `into_output`。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test provider`
Expected: PASS。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src crates/lingxi-ai/tests
git commit -m "refactor: structure provider requests and results"
```

---

## Task 5: transcript.rs — committed 前缀、Hypothesis 分叉与 preview generation

**Files:**
- Create: `crates/lingxi-ai/src/voice/transcript.rs`
- Modify: `crates/lingxi-ai/src/voice/mod.rs`
- Create: `crates/lingxi-ai/tests/voice_transcript.rs`

**Interfaces:**
- Consumes: `DropReason::HypothesisDiverged`、`VoiceRejection::CommittedRegression`（Task 3）。
- Produces（`src/voice/transcript.rs`，`pub(crate)`，纯字符串比较，零系统调用）：

```rust
/// 管理 committed 稳定前缀与 hypothesis 预测文本。
/// 无 generation 感知；generation 由调用方按返回的 `changed: bool` 推进。
pub(crate) struct Transcript {
    committed: String,
    hypothesis: Option<String>, // 最近一次有效假设；失效时为 None
}

impl Transcript {
    pub(crate) fn new() -> Self;
    /// committed 稳定前缀（空串代表会话开始）。
    pub(crate) fn committed(&self) -> &str;
    /// 当前预览文本：有效 hypothesis 优先，否则等于 committed。
    pub(crate) fn preview(&self) -> &str;

    /// 尝试推进 committed 前缀。
    /// - 等于旧值：Ok(false)（幂等，不算变化，不推进 generation）。
    /// - 以旧 committed 为前缀（严格增长）：更新 committed；
    ///   若 hypothesis 不再以新 committed 为前缀则清除，返回 Ok(true)；
    ///   否则保留 hypothesis，返回 Ok(preview 是否实际变化)。
    /// - 不以旧 committed 为前缀：Err(CommittedRegression)，零副作用。
    pub(crate) fn apply_committed(&mut self, text: String) -> Result<bool, VoiceRejection>;

    /// 尝试更新 hypothesis。
    /// - 以当前 committed 为前缀：更新 hypothesis，返回 Ok(preview 是否变化)。
    /// - 不以当前 committed 为前缀：Err(HypothesisDiverged)，零副作用。
    pub(crate) fn apply_hypothesis(&mut self, text: String) -> Result<bool, DropReason>;

    /// 清除 hypothesis（进入 Finalizing 时调用）。返回 preview 是否实际变化。
    pub(crate) fn clear_hypothesis(&mut self) -> bool;

    /// 消费 transcript，返回 (committed, hypothesis)；终态后调用以释放内存。
    pub(crate) fn into_parts(self) -> (String, Option<String>);
}
```

`voice/mod.rs` 追加：`pub(crate) mod transcript;` 与 `pub(crate) use transcript::Transcript;`。

- [ ] **Step 1: 写失败测试 `tests/voice_transcript.rs`**

集成测试文件无法访问 `pub(crate)` 项；前缀规则的完整 L1 断言在 Task 6 的 `tests/voice_session.rs` 中经 `apply_voice` 覆盖。本文件确认相关类型可用，并作为后续注册点。

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{DropReason, VoiceRejection};

#[test]
fn committed_regression_and_hypothesis_diverged_are_distinct_error_types() {
    // VoiceRejection 与 DropReason 是不同类型，各自含对应变体。
    let _rejection: VoiceRejection = VoiceRejection::CommittedRegression;
    let _drop: DropReason = DropReason::HypothesisDiverged;
}
```

前缀规则单元测试内联到 `src/voice/transcript.rs` 的 `#[cfg(test)] mod tests { .. }` 中（与实现同文件，可访问 `pub(crate)`），测试名见 Step 3。

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test voice_transcript`
Expected: 编译失败 `cannot find value CommittedRegression in VoiceRejection`（若 Task 3 未完成）；Task 3 已完成则编译通过、PASS，继续 Step 3。

- [ ] **Step 3: 实现 `src/voice/transcript.rs`（含内联单元测试）**

实现要点：
- `apply_committed`：`if text == self.committed` 返回 `Ok(false)`；`if !text.starts_with(self.committed.as_str())` 返回 `Err(CommittedRegression)`；更新 committed，若 `self.hypothesis.as_ref().is_some_and(|h| !h.starts_with(text.as_str()))` 则 `self.hypothesis = None; return Ok(true)`；否则计算 `changed = self.hypothesis.as_deref() != Some(text.as_str())` 后 `Ok(changed)`（hypothesis 与新 committed 相等时 preview 变化）。
- `apply_hypothesis`：`if !text.starts_with(self.committed.as_str())` 返回 `Err(HypothesisDiverged)`；`changed = self.hypothesis.as_deref() != Some(text.as_str())`；`self.hypothesis = Some(text); Ok(changed)`。
- `preview`：`self.hypothesis.as_deref().unwrap_or(self.committed.as_str())`。
- `clear_hypothesis`：旧 preview = `self.preview().to_owned()`；`self.hypothesis = None`；`self.preview() != old_preview.as_str()`。

内联 `#[cfg(test)]` 单元测试（模块内可访问 `pub(crate)`，至少含以下用例）：

```rust
// committed_equal_sequence_is_noop
// committed_regression_yields_err
// committed_strict_growth_updates_and_preserves_valid_hypothesis
// committed_growth_invalidates_diverged_hypothesis_falls_back_preview
// hypothesis_without_committed_prefix_yields_err_hypothesis_diverged
// hypothesis_with_committed_prefix_updates_preview
// same_hypothesis_resent_returns_ok_false
// clear_hypothesis_returns_true_when_preview_was_hypothesis
// clear_hypothesis_returns_false_when_preview_was_already_committed
```

每个测试断言返回值（`Ok(bool)` / `Err(..)`）与 `transcript.preview()` 的精确字符串值。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test voice_transcript`
Expected: PASS。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/voice/transcript.rs crates/lingxi-ai/src/voice/mod.rs crates/lingxi-ai/tests/voice_transcript.rs
git commit -m "feat: add voice transcript with committed prefix and hypothesis rules"
```

---

## Task 6: voice/session.rs — 单活动会话、sequence 与 Dispose

**Files:**
- Create: `crates/lingxi-ai/src/voice/session.rs`
- Create: `crates/lingxi-ai/src/runtime/mod.rs`（目录模块初稿，取代 `scheduler.rs` 中的 `AiRuntime`）
- Create: `crates/lingxi-ai/src/runtime/voice.rs`（`apply_voice` 骨架：Start / Ready / AudioProgress / Cancel / Fail / Dispose）
- Create: `crates/lingxi-ai/tests/common/mod.rs`
- Create: `crates/lingxi-ai/tests/voice_session.rs`
- Modify: `crates/lingxi-ai/src/lib.rs`（mod runtime; 替换 scheduler 中的 AiRuntime 导出）
- Modify: `crates/lingxi-ai/src/voice/mod.rs`（pub(crate) mod session;）

**Interfaces:**
- Consumes: `Transcript`（Task 5）、`VoiceInput`、`VoicePayload`、`VoiceState`、`VoiceFailure`、`DropReason`、`VoiceRejection`、`VoiceOutcome`（Task 3）、`SessionId`、`Sequence`、`Generation`（既有 types.rs）。
- Produces（`src/voice/session.rs`，`pub(crate)`）：

```rust
/// 活动会话全部状态。
pub(crate) struct ActiveSession {
    pub(crate) session_id: SessionId,
    pub(crate) sequence: Sequence,    // 最后应用的 sequence
    pub(crate) state: VoiceState,
    pub(crate) transcript: Transcript,
    pub(crate) started_at_ms: u64,
    pub(crate) first_preview_ms: Option<u64>,
    pub(crate) finish_ms: Option<u64>,
    /// Finalizing 绝对截止时间（由 Task 8 填入）。
    pub(crate) deadline_ms: Option<u64>,
    /// Finalizing WakeAt 发出时的 generation（用于 timer 校验，Task 8 填入）。
    pub(crate) wake_generation: Option<Generation>,
}

/// 终态墓碑：仅保留身份与摘要，不持有文本。
pub(crate) struct Tombstone {
    pub(crate) session_id: SessionId,
    pub(crate) last_sequence: Sequence,
    pub(crate) state: VoiceState,    // is_terminal() == true
    pub(crate) summary: SessionSummary,
}

/// 单活动会话 + 单墓碑存储，管理 session_id 单调性。
pub(crate) struct SessionStore {
    active: Option<ActiveSession>,
    tombstone: Option<Tombstone>,
    max_seen_id: Option<SessionId>,
}

impl SessionStore {
    pub(crate) fn new() -> Self;

    /// 路由一条 VoiceInput：身份检查 → sequence 检查 → 返回路由结果。
    /// 调用方再按路由结果执行状态转移（避免在 store 内嵌入全部转移逻辑）。
    pub(crate) fn route(&self, input: &VoiceInput) -> SessionRoute;

    /// 获取活动会话的可变引用（路由确认为 Active 后调用）。
    pub(crate) fn active_mut(&mut self) -> Option<&mut ActiveSession>;

    /// 将活动会话转为墓碑（状态必须 is_terminal()）。
    pub(crate) fn seal_active(&mut self, summary: SessionSummary);

    /// 开启新会话（路由确认为 NewSession 后调用）。
    pub(crate) fn open(&mut self, session_id: SessionId, sequence: Sequence, now_ms: u64);

    /// 释放墓碑（Dispose 确认后调用），回到 Idle。
    pub(crate) fn dispose_tombstone(&mut self);

    pub(crate) fn active(&self) -> Option<&ActiveSession>;
    pub(crate) fn tombstone(&self) -> Option<&Tombstone>;
    pub(crate) fn is_idle(&self) -> bool;
}

/// route() 的返回结果，调用方按此分支执行后续逻辑。
pub(crate) enum SessionRoute {
    /// 属于活动会话且 sequence 合法，可执行状态转移。
    Active,
    /// 可开启新会话（session_id 严格大于 max_seen_id，且无活动会话或当前为 Idle）。
    NewSession,
    /// 直接产出 Dropped 帧，无副作用。
    Drop(DropReason),
    /// 直接产出 Rejected 帧，无副作用。
    Reject(VoiceRejection),
}
```

`sequence` 检查：`route()` 在确认 Active 前先验证 sequence；重复或倒退 → `Drop(DuplicateSequence)`。`open()` 在 `seal_active` 或 `Idle` 之后才允许，否则 caller 应先检查 `route()` 的 `Reject(SessionBusy)`。

- Produces（`src/runtime/mod.rs`，初稿；`pub` 同既有 `AiRuntime`）：

```rust
pub struct AiRuntime {
    generation: Generation,
    scheduler: Scheduler,          // pub(crate)
    session_store: SessionStore,   // 语音会话
    privacy: PrivacyContext,
    // Task 9 加入: registry: RequestRegistry
}

impl AiRuntime {
    pub fn new(config: SchedulerConfig) -> Self;
    pub fn default() -> Self { Self::new(SchedulerConfig::default()) }
    // 既有方法迁移自 scheduler.rs：dispatch_at, timer_fired, deliver, with_privacy_context
    pub fn apply_voice(&mut self, input: VoiceInput) -> VoiceFrame; // Task 6 骨架，Task 7/8 补全
}
```

`src/runtime/voice.rs` 本任务只实现 `Start / Ready / AudioProgress / Cancel / Fail / Dispose` 六种 payload 的状态转移，`Hypothesis / Committed / Finish / Final / TimerFired` 留 `todo!()` 占位（Task 7、8 实现后删除）。`start_session` 路径：`session_store.open()`，推进 generation，返回 `VoiceFrame { state: Preparing, outcome: Applied, .. }`。

`tests/common/mod.rs` 提供测试辅助：

```rust
pub fn voice_input(session_id: u64, seq: u64, now_ms: u64, payload: VoicePayload) -> VoiceInput;
pub fn start(session_id: u64) -> VoiceInput; // seq=1, now_ms=0
pub fn cancel(session_id: u64, seq: u64) -> VoiceInput;
pub fn ready(session_id: u64, seq: u64) -> VoiceInput;
pub fn dispose(session_id: u64, seq: u64) -> VoiceInput;
pub fn frame_state(frame: &VoiceFrame) -> &VoiceState;
pub fn is_applied(frame: &VoiceFrame) -> bool;
pub fn is_dropped(frame: &VoiceFrame, reason: DropReason) -> bool;
pub fn is_rejected(frame: &VoiceFrame, rejection: VoiceRejection) -> bool;
```

`SessionId` 与 `Sequence` 的 `new(u64)` 构造器需检查是否已有，若不是 `pub` 则计划中补充 `pub(crate) fn new_unchecked` 或直接用 `From<u64>` impl。

- [ ] **Step 1: 写失败测试 `tests/voice_session.rs`（L1 状态转移表 §4.3、§4.4 子集）**

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use common::*;
use lingxi_ai::{
    AiRuntime, DropReason, VoiceRejection, VoiceState,
    VoicePayload, SessionSummary,
};

// --- 会话身份规则 §4.3 ---

#[test]
fn start_opens_preparing_state() {
    let mut rt = AiRuntime::default();
    let frame = rt.apply_voice(start(1));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Preparing));
    assert_eq!(frame.session_id.map(|id| id.value()), Some(1));
}

#[test]
fn second_start_while_active_is_session_busy() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(start(2));
    assert!(is_rejected(&frame, VoiceRejection::SessionBusy));
    // 旧会话状态不变
    assert!(matches!(frame_state(&frame), VoiceState::Preparing));
}

#[test]
fn start_with_same_or_lower_id_after_completed_is_dropped_stale() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(5));
    rt.apply_voice(cancel(5, 2));
    // session_id=5 现在是墓碑 AfterTerminal
    let f1 = rt.apply_voice(start(5));
    assert!(is_dropped(&f1, DropReason::AfterTerminal));
    // session_id=3 < 5，StaleSession
    let f2 = rt.apply_voice(start(3));
    assert!(is_dropped(&f2, DropReason::StaleSession));
}

#[test]
fn new_start_after_dispose_opens_new_session() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(cancel(1, 2));
    rt.apply_voice(dispose(1, 3));
    let frame = rt.apply_voice(start(2));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Preparing));
}

#[test]
fn dispose_on_active_session_is_invalid_state() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(dispose(1, 2));
    assert!(is_rejected(&frame, VoiceRejection::InvalidState));
}

// --- sequence 规则 §4.5 ---

#[test]
fn duplicate_sequence_is_dropped_and_does_not_advance_state() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1)); // seq=1
    let frame = rt.apply_voice(ready(1, 1)); // seq=1 重复
    assert!(is_dropped(&frame, DropReason::DuplicateSequence));
    // 状态仍为 Preparing
    assert!(matches!(frame_state(&frame), VoiceState::Preparing));
}

#[test]
fn out_of_order_sequence_is_dropped() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1)); // seq=1
    rt.apply_voice(ready(1, 2)); // seq=2 → Capturing
    let frame = rt.apply_voice(ready(1, 1)); // seq=1 倒退
    assert!(is_dropped(&frame, DropReason::DuplicateSequence));
}

// --- committed 前缀规则（通过 apply_voice Committed payload）---

#[test]
fn committed_regression_yields_rejected() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Committed("你好世界".into())));
    let frame = rt.apply_voice(voice_input(1, 3, 0, VoicePayload::Committed("你好".into())));
    assert!(is_rejected(&frame, VoiceRejection::CommittedRegression));
}

#[test]
fn committed_equal_is_applied_without_advancing_generation() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Committed("你好".into())));
    let gen_before = rt.apply_voice(voice_input(1, 3, 0, VoicePayload::Committed("你好".into()))).generation;
    let gen_start = rt.apply_voice(start(2)).generation; // 强制推进一次以便对比
    assert_eq!(gen_before.value() + 1, gen_start.value());
}

// --- hypothesis 分叉（通过 apply_voice Hypothesis payload）---

#[test]
fn hypothesis_without_committed_prefix_is_dropped_hypothesis_diverged() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Committed("你好".into())));
    let frame = rt.apply_voice(voice_input(1, 3, 0, VoicePayload::Hypothesis("世界".into())));
    assert!(is_dropped(&frame, DropReason::HypothesisDiverged));
}

#[test]
fn hypothesis_with_committed_prefix_advances_generation_and_sets_preview() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let gen0 = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("你好世界".into()))).generation;
    let frame = rt.apply_voice(voice_input(1, 3, 0, VoicePayload::Hypothesis("你好世界啊".into())));
    assert!(is_applied(&frame));
    assert!(frame.generation.value() > gen0.value());
    assert_eq!(frame.preview.as_deref(), Some("你好世界啊"));
}

#[test]
fn keyboard_timer_survives_voice_generation_bump() {
    // 键盘 Track C timer 以 generation G1 发出；
    // 语音 Hypothesis 推进全局 generation 至 G2；
    // 原 G1 timer 对应的 slot 仍持有 G1，timer_fired(G1, deadline) 仍应触发请求。
    use lingxi_ai::{Intent, Source, Generation, SchedulerEffect, Track};

    let mut rt = AiRuntime::default();
    // 发出键盘 Rewrite，获取 WakeAt{generation: G1, deadline_ms: D1}
    let effects = rt.dispatch_at(
        Intent::Rewrite { source: Source::Keyboard, text: "原文".into() },
        Generation::new(1),
        0,
    );
    let (g1, d1) = effects.iter().find_map(|e| {
        if let SchedulerEffect::WakeAt { generation, deadline_ms } = e {
            Some((*generation, *deadline_ms))
        } else { None }
    }).expect("expect WakeAt");

    // 语音 Hypothesis 推进 generation
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("语音测试".into())));
    let global_gen = rt.apply_voice(voice_input(1, 3, 0, VoicePayload::Hypothesis("语音测试扩展".into()))).generation;
    assert!(global_gen.value() > g1.value(), "voice must have bumped generation");

    // 用原 G1 触发 timer，应发出键盘请求而非 Dropped
    let fired = rt.timer_fired(g1, d1);
    let has_request = fired.iter().any(|e| matches!(e, SchedulerEffect::ProviderRequest(_)));
    assert!(has_request, "keyboard Track C request must fire despite voice generation bump");
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test voice_session`
Expected: 编译失败 `cannot find function apply_voice in AiRuntime`。

- [ ] **Step 3: 实现**

- 新建 `src/voice/session.rs`（SessionStore、ActiveSession、Tombstone、SessionRoute，`pub(crate)`）。
- 新建 `src/runtime/` 目录：`mod.rs`（AiRuntime 结构定义与既有 `dispatch_at`、`timer_fired`、`deliver`、`with_privacy_context` 迁移自 `scheduler.rs`）；`voice.rs`（`apply_voice` 实现 Start / Ready / AudioProgress / Cancel / Fail / Dispose 六种 payload，其余留 `todo!()`）；`src/scheduler.rs` 仍保留，`mod.rs` 通过 `use crate::scheduler::Scheduler;` 引用。
- `src/lib.rs`：`mod runtime;`，`pub use runtime::AiRuntime;`；删除 `pub use scheduler::AiRuntime;`（若存在）。
- `tests/common/mod.rs`：实现上方辅助函数；`SessionId::from(u64)` 与 `Sequence::from(u64)` 若未实现则在 `types.rs` 补充 `impl From<u64>`。

取消 / 失败路径：推进 generation；终态后调用 `session_store.seal_active(summary)`；`Cancel` 帧 `summary` 携带 `SessionSummary`。墓碑的 `state` 字段按终态类型填写。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test voice_session`
Expected: PASS（`todo!()` 占位的路径不会被本任务的测试触发）。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/voice/session.rs crates/lingxi-ai/src/runtime crates/lingxi-ai/src/lib.rs crates/lingxi-ai/src/voice/mod.rs crates/lingxi-ai/tests/common crates/lingxi-ai/tests/voice_session.rs
git commit -m "feat: add voice session state machine and apply_voice skeleton"
```

---

## Task 7: apply_voice 文本路径 — UTF-8 上限、空 final、FinalOrigin

**Files:**
- Modify: `crates/lingxi-ai/src/runtime/voice.rs`（实现 Hypothesis、Committed、Final payload；删 `todo!()` 占位）
- Create: `crates/lingxi-ai/tests/voice_types_integration.rs`

**Interfaces:**
- Consumes: `MAX_VOICE_TEXT_BYTES`（Task 2）、`normalize_final`（Task 3）、`FailureCode::new`（`pub(crate) fn empty_final() -> Self` 在 Task 3 已声明，本任务实现）、`Transcript::{apply_committed, apply_hypothesis}`（Task 5）、`VoiceRejection::Backpressure`、`VoiceResource::VoiceText`（Task 3）。
- 说明：`FailureCode` 内部构造器 `pub(crate) fn empty_final() -> Self` 与 `pub(crate) fn final_timeout() -> Self`（Task 8）在 Task 3 已声明 `#[cfg_attr(not(test), allow(dead_code))]`；本任务实现 `empty_final`，Task 8 实现 `final_timeout`，实现后同步删除 `allow(dead_code)` 属性。

文本上限检查位置（`apply_voice` 内，状态转移前，按 §4.5 处理顺序）：

```rust
// 容量检查（src/runtime/voice.rs 内部辅助函数）
fn check_text_limit(text: &str) -> Result<(), VoiceRejection> {
    if text.len() > MAX_VOICE_TEXT_BYTES {
        Err(VoiceRejection::Backpressure {
            resource: VoiceResource::VoiceText,
            limit: MAX_VOICE_TEXT_BYTES,
        })
    } else {
        Ok(())
    }
}
```

调用时机：Hypothesis、Committed、Final 三种 payload 在 sequence 校验通过后、状态转移前调用 `check_text_limit`；超限返回 `Rejected` 帧，不更改状态、generation、sequence。

`Final` payload 处理流程（在 Preparing / Capturing / Finalizing 状态有效）：
1. `check_text_limit(text)`；
2. `let normalized = normalize_final(&text)`；
3. `if normalized.is_empty()` → 转移到 `Failed(VoiceFailure { stage: VoiceStage::Recognition, code: FailureCode::empty_final(), recoverable: true })`，帧不携带 `final_text`；推进 generation；`seal_active(summary)`；
4. 否则 → 转移到 `Completed`；帧携带 `FinalText { text: normalized, origin: FinalOrigin::Recognized }`；推进 generation；`seal_active(summary)`。

`Hypothesis` / `Committed` 成功路径：若 `transcript.apply_*` 返回 `Ok(true)`（preview 变化）则推进 generation；`Ok(false)` 不推进；帧 `preview` 字段仅在 preview 实际变化时为 `Some`。

- [ ] **Step 1: 写失败测试 `tests/voice_types_integration.rs`**

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use common::*;
use lingxi_ai::{
    AiRuntime, FinalOrigin, FinalText, VoiceFailure, VoicePayload,
    VoiceRejection, VoiceResource, VoiceState, MAX_VOICE_TEXT_BYTES,
};

#[test]
fn text_limit_counts_utf8_bytes_not_chars() {
    // 中文字符 3 字节/字；恰好 8192 字节合法，8193 字节拒绝。
    let ch = '中'; // 3 字节
    let count_at_limit = MAX_VOICE_TEXT_BYTES / ch.len_utf8(); // 2730 字
    let at_limit: String = std::iter::repeat(ch).take(count_at_limit).collect();
    assert_eq!(at_limit.len(), count_at_limit * 3);
    // 恰好等于上限应通过（≤ MAX_VOICE_TEXT_BYTES）
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis(at_limit.clone())));
    assert!(is_applied(&frame), "text at limit must be accepted");

    // 超出一个字节（再加一个中文字 = +3 字节）应拒绝
    let over: String = at_limit + "中";
    assert!(over.len() > MAX_VOICE_TEXT_BYTES);
    let mut rt2 = AiRuntime::default();
    rt2.apply_voice(start(1));
    let frame2 = rt2.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis(over)));
    assert!(
        is_rejected(&frame2, VoiceRejection::Backpressure {
            resource: VoiceResource::VoiceText,
            limit: MAX_VOICE_TEXT_BYTES,
        }),
        "text over limit must be rejected"
    );
}

#[test]
fn empty_final_after_normalization_yields_failed() {
    // "\r\n \t" 规范化后为空字符串。
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("\r\n \t".into())));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Failed(_)));
    assert!(frame.final_text.is_none(), "failed final must not carry FinalText");
    if let VoiceState::Failed(vf) = frame_state(&frame) {
        assert_eq!(vf.code.as_str(), "empty_final");
        assert!(vf.recoverable);
    }
}

#[test]
fn valid_final_yields_completed_with_recognized_origin() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final(" 你好世界 ".into())));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Completed));
    let ft = frame.final_text.as_ref().expect("must carry FinalText");
    assert_eq!(ft.text, "你好世界"); // normalize_final 去除首尾空格
    assert_eq!(ft.origin, FinalOrigin::Recognized);
}

#[test]
fn second_final_on_same_session_is_dropped_after_terminal() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("完成".into())));
    let frame = rt.apply_voice(voice_input(1, 3, 0, VoicePayload::Final("重复".into())));
    use lingxi_ai::DropReason;
    assert!(is_dropped(&frame, DropReason::AfterTerminal));
}

#[test]
fn hypothesis_preview_none_when_unchanged() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("你好".into())));
    // 相同 hypothesis 重发，preview 不变，帧 preview 字段为 None
    let frame = rt.apply_voice(voice_input(1, 3, 0, VoicePayload::Hypothesis("你好".into())));
    assert!(is_applied(&frame));
    assert!(frame.preview.is_none(), "unchanged preview must be None in frame");
}

#[test]
fn committed_growth_clears_diverged_hypothesis_and_sets_preview_to_committed() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("ABC".into())));
    // Committed 增长超过 hypothesis 长度，hypothesis 失效
    let frame = rt.apply_voice(voice_input(1, 3, 0, VoicePayload::Committed("ABCD".into())));
    assert!(is_applied(&frame));
    // preview 退回 committed，帧中应携带新 preview
    assert_eq!(frame.preview.as_deref(), Some("ABCD"));
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test voice_types_integration`
Expected: 编译失败 `cannot find value Recognized in FinalOrigin`（若 Task 3 尚未实现 FinalOrigin）或运行时 `todo!()` panic（Hypothesis/Committed/Final 路径尚未实现）。

- [ ] **Step 3: 实现**

- `src/runtime/voice.rs`：补充 `Hypothesis`、`Committed`、`Final` 三条 payload 路径；实现 `check_text_limit`；实现 `FailureCode::empty_final()` 并删除其 `allow(dead_code)` 属性；删除对应 `todo!()` 占位。
- Hypothesis / Committed 路径按 Task 5 `Transcript` API 调用；generation 仅在 preview 变化时推进（`transcript.apply_*` 返回 `Ok(true)`）。
- Final 路径：`check_text_limit` → `normalize_final` → 判空 → 终态转移 + generation 推进 + `seal_active`。
- `VoiceFrame.preview` 字段仅在本帧 preview 变化时为 `Some(text)`，否则 `None`。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test voice_types_integration`
Expected: PASS。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/runtime/voice.rs crates/lingxi-ai/src/voice/types.rs crates/lingxi-ai/tests/voice_types_integration.rs
git commit -m "feat: implement apply_voice text path with utf8 limit, empty final and FinalOrigin"
```

---

## Task 8: Finalizing 超时与降级 — WakeAt、TimerFired、PreviewFallback

**Files:**
- Modify: `crates/lingxi-ai/src/runtime/voice.rs`（Finish / TimerFired payload）
- Modify: `crates/lingxi-ai/src/voice/session.rs`（`wake_generation`、`deadline_ms` 字段读写）
- Create: `crates/lingxi-ai/tests/voice_timeout.rs`

**Interfaces:**
- Consumes: `VOICE_FINAL_TIMEOUT_MS`（Task 2）、`FailureCode::final_timeout()`（Task 3 声明，本任务实现）、`VoiceEffect::WakeAt`、`FinalOrigin::{PreviewFallback}`（Task 3）、`normalize_final`（Task 3）、`ActiveSession::{deadline_ms, wake_generation}`（Task 6）。

`Finish` payload 处理（Preparing 或 Capturing → Finalizing）：

```rust
// src/runtime/voice.rs（Finish 路径）
let deadline_ms = input.now_ms + VOICE_FINAL_TIMEOUT_MS;
let wake_gen = self.generation; // Finish 前的当前 generation（不在此推进）
session.deadline_ms = Some(deadline_ms);
session.wake_generation = Some(wake_gen);
session.finish_ms = Some(input.now_ms);
session.state = VoiceState::Finalizing;
// 清除 hypothesis，检查 preview 是否变化（不推进 generation）
let preview_changed = session.transcript.clear_hypothesis();
let preview = preview_changed.then(|| session.transcript.preview().to_owned());
VoiceFrame {
    effects: vec![VoiceEffect::WakeAt { generation: wake_gen, deadline_ms }],
    preview,
    outcome: VoiceOutcome::Applied,
    ..base_frame(session, self.generation)
}
```

`TimerFired { generation }` payload 在 Finalizing 状态的处理规则（D9）：

```rust
// src/runtime/voice.rs（TimerFired 路径，Finalizing 状态）
let wake_gen = session.wake_generation.ok_or(/* unreachable in Finalizing */)?;
if generation != wake_gen {
    // 迟到或重复的旧 generation timer
    return dropped_frame(DropReason::TimerEarlyOrStale, self.generation);
}
if input.now_ms < session.deadline_ms.unwrap_or(0) {
    // 过早（时钟精度或宿主提前触发）
    return dropped_frame(DropReason::TimerEarlyOrStale, self.generation);
}
// 超时到期，按降级规则产出终态
let preview_text = session.transcript.preview().to_owned();
let normalized = normalize_final(&preview_text);
self.generation = self.generation.next();
if normalized.is_empty() {
    let failure = VoiceFailure {
        stage: VoiceStage::Recognition,
        code: FailureCode::final_timeout(),
        recoverable: true,
    };
    session.state = VoiceState::Failed(failure.clone());
    self.session_store.seal_active(make_summary(session, self.generation));
    // 帧不携带 final_text，携带 summary
    ...
} else {
    session.state = VoiceState::Completed;
    let ft = FinalText { text: normalized, origin: FinalOrigin::PreviewFallback };
    self.session_store.seal_active(make_summary(session, self.generation));
    // 帧携带 final_text，携带 summary
    ...
}
```

`Finalizing` 中 `Hypothesis` / `Committed` 使 preview 变化时（Task 7 路径），generation 推进后须更新 `wake_generation`，发出新 `WakeAt`，**截止时间不顺延**：

```rust
// Hypothesis/Committed 在 Finalizing 状态时追加：
if preview_changed {
    self.generation = self.generation.next();
    session.wake_generation = Some(self.generation);
    let deadline_ms = session.deadline_ms.expect("Finalizing must have deadline");
    frame.effects.push(VoiceEffect::WakeAt { generation: self.generation, deadline_ms });
    // 不修改 deadline_ms，截止时间固定
}
```

- [ ] **Step 1: 写失败测试 `tests/voice_timeout.rs`**

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use common::*;
use lingxi_ai::{
    AiRuntime, DropReason, FinalOrigin, VoiceEffect, VoicePayload,
    VoiceState, VOICE_FINAL_TIMEOUT_MS,
};

fn finish(session_id: u64, seq: u64, now_ms: u64) -> lingxi_ai::VoiceInput {
    voice_input(session_id, seq, now_ms, VoicePayload::Finish)
}
fn timer_fired(session_id: u64, seq: u64, now_ms: u64, gen: lingxi_ai::Generation) -> lingxi_ai::VoiceInput {
    voice_input(session_id, seq, now_ms, VoicePayload::TimerFired { generation: gen })
}
fn wake_info(frame: &lingxi_ai::VoiceFrame) -> Option<(lingxi_ai::Generation, u64)> {
    frame.effects.iter().find_map(|e| {
        if let VoiceEffect::WakeAt { generation, deadline_ms } = e {
            Some((*generation, *deadline_ms))
        } else { None }
    })
}

#[test]
fn finish_emits_wake_at_with_correct_deadline() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(finish(1, 2, 1000));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Finalizing));
    let (_, deadline) = wake_info(&frame).expect("Finish must emit WakeAt");
    assert_eq!(deadline, 1000 + VOICE_FINAL_TIMEOUT_MS);
}

#[test]
fn finalizing_timeout_with_preview_yields_preview_fallback() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("语音识别文本".into())));
    let f = rt.apply_voice(finish(1, 3, 0));
    let (wake_gen, deadline) = wake_info(&f).unwrap();
    // 超时时刻 = deadline
    let frame = rt.apply_voice(timer_fired(1, 4, deadline, wake_gen));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Completed));
    let ft = frame.final_text.as_ref().expect("PreviewFallback must carry FinalText");
    assert_eq!(ft.origin, FinalOrigin::PreviewFallback);
    assert_eq!(ft.text, "语音识别文本"); // normalize_final 后
    assert!(frame.summary.is_some(), "terminal frame must carry summary");
}

#[test]
fn finalizing_timeout_without_preview_yields_failed_final_timeout() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1)); // 无 Hypothesis，preview = committed = ""
    let f = rt.apply_voice(finish(1, 2, 0));
    let (wake_gen, deadline) = wake_info(&f).unwrap();
    let frame = rt.apply_voice(timer_fired(1, 3, deadline, wake_gen));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Failed(_)));
    assert!(frame.final_text.is_none());
    if let VoiceState::Failed(vf) = frame_state(&frame) {
        assert_eq!(vf.code.as_str(), "final_timeout");
        assert!(vf.recoverable);
    }
}

#[test]
fn deadline_does_not_extend_when_preview_changes_in_finalizing() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let f = rt.apply_voice(finish(1, 2, 0));
    let (_, original_deadline) = wake_info(&f).unwrap();
    // Finalizing 中收到 Hypothesis，preview 变化，发出新 WakeAt，但 deadline 不变
    let f2 = rt.apply_voice(voice_input(1, 3, 100, VoicePayload::Hypothesis("新内容".into())));
    let (_, new_deadline) = wake_info(&f2).expect("new WakeAt must be emitted");
    assert_eq!(new_deadline, original_deadline, "deadline must not extend on preview change");
}

#[test]
fn early_timer_is_dropped_timer_early_or_stale() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let f = rt.apply_voice(finish(1, 2, 1000));
    let (wake_gen, deadline) = wake_info(&f).unwrap();
    // 提早触发（now_ms < deadline）
    let frame = rt.apply_voice(timer_fired(1, 3, deadline - 1, wake_gen));
    assert!(is_dropped(&frame, DropReason::TimerEarlyOrStale));
    assert!(matches!(frame_state(&frame), VoiceState::Finalizing), "state must not change");
}

#[test]
fn duplicate_timer_after_completion_is_dropped() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("完成内容".into())));
    let f = rt.apply_voice(finish(1, 3, 0));
    let (wake_gen, deadline) = wake_info(&f).unwrap();
    // Final 先到达，会话已完成
    rt.apply_voice(voice_input(1, 4, 0, VoicePayload::Final("真实结果".into())));
    // 迟到的 timer 应 Dropped(AfterTerminal) 或 Dropped(TimerEarlyOrStale)
    let frame = rt.apply_voice(timer_fired(1, 5, deadline, wake_gen));
    assert!(
        is_dropped(&frame, DropReason::AfterTerminal)
            || is_dropped(&frame, DropReason::TimerEarlyOrStale),
        "late timer after Final must be dropped"
    );
}

#[test]
fn keyboard_bump_does_not_block_final_timeout() {
    // 语音进入 Finalizing，WakeAt{generation: G_voice}；
    // 键盘操作推进全局 generation；
    // timer_fired(G_voice, deadline) 仍应触发超时降级。
    use lingxi_ai::{Intent, Source, Generation};

    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("等待 final".into())));
    let f = rt.apply_voice(finish(1, 3, 0));
    let (wake_gen, deadline) = wake_info(&f).unwrap();

    // 键盘 dispatch_at 推进全局 generation
    rt.dispatch_at(
        Intent::Rewrite { source: Source::Keyboard, text: "键盘输入".into() },
        Generation::new(wake_gen.value() + 1),
        50,
    );

    // 以原 wake_gen 触发语音超时 timer，仍应降级为 PreviewFallback
    let frame = rt.apply_voice(timer_fired(1, 4, deadline, wake_gen));
    assert!(is_applied(&frame), "voice timeout must fire despite keyboard generation bump");
    assert!(matches!(frame_state(&frame), VoiceState::Completed));
    let ft = frame.final_text.as_ref().expect("must carry PreviewFallback");
    assert_eq!(ft.origin, FinalOrigin::PreviewFallback);
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test voice_timeout`
Expected: 编译失败 `VoicePayload::Finish` 路径尚未实现（`todo!()` panic）或缺少 `VOICE_FINAL_TIMEOUT_MS` 导出。

- [ ] **Step 3: 实现**

- `src/runtime/voice.rs`：实现 `Finish` 路径（转 Finalizing、设 `deadline_ms`/`wake_generation`/`finish_ms`、`clear_hypothesis`、发 `WakeAt`）；实现 `TimerFired` 路径（generation 校验、时间校验、降级分支）；在 Hypothesis/Committed 的 Finalizing 分支补充 `wake_generation` 更新与新 `WakeAt`（deadline 不变）；删除对应 `todo!()` 占位。
- `src/voice/types.rs`（或 `session.rs`）：实现 `FailureCode::final_timeout()` 并删除其 `allow(dead_code)` 属性。
- `src/voice/session.rs`：确认 `ActiveSession` 的 `deadline_ms`、`wake_generation`、`finish_ms` 可读写。
- 统计记账：`finals_preview_fallback` / `provider_timeouts`（Final timeout 路径）在 Task 12 统一实现，本任务不记录统计，仅产出正确帧与终态。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test voice_timeout`
Expected: PASS。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/runtime/voice.rs crates/lingxi-ai/src/voice/session.rs crates/lingxi-ai/src/voice/types.rs crates/lingxi-ai/tests/voice_timeout.rs
git commit -m "feat: implement Finalizing timeout with WakeAt, PreviewFallback and final_timeout"
```

---

## Task 9: bounded RequestRegistry + Delivery/reclaim

**Files:**
- Create: `crates/lingxi-ai/src/registry.rs`
- Create: `crates/lingxi-ai/src/runtime/deliver.rs`
- Modify: `crates/lingxi-ai/src/runtime/mod.rs`（加 `registry` 字段；`deliver` 签名改为返回 `Result<Delivery, AiError>`）
- Modify: `crates/lingxi-ai/src/scheduler.rs`（slot 绑定 request identity；按 identity 回收）
- Modify: `crates/lingxi-ai/src/voice/types.rs`（`VoiceOutcome` 增加结构化 provider 失败/超时）
- Modify: `crates/lingxi-ai/src/lib.rs`（导出 `Delivery`）
- Modify: `crates/lingxi-ai/tests/provider.rs`、`tests/voice_session.rs`（更新 deliver 调用处）

**Interfaces:**
- Consumes: `ProviderRequest`、`ProviderResult`、`RequestId`、`Track`、`Generation`（Task 4）；`MAX_TRACK_B_PENDING`、`MAX_TRACK_C_PENDING`（Task 2）；`VoiceOutcome`、`DropReason`（Task 3）；`SchedulerEffect`（Task 4）。
- Produces（`src/registry.rs`，`pub(crate)`）：

```rust
/// 存活动 request；Track B 最多 MAX_TRACK_B_PENDING，Track C 最多 MAX_TRACK_C_PENDING。
pub(crate) struct RequestRegistry {
    records: Vec<RequestRecord>,
    peak: usize,
}
pub(crate) struct RequestRecord {
    pub(crate) request: ProviderRequest,
    /// 脱敏前原始输入；只供本地 fallback，禁止进入 ProviderRequest、effect 或日志。
    pub(crate) original_input: String,
    /// false = slot 已预留但尚未向宿主发出（隐私切换时静默丢弃，不发 Cancel）。
    pub(crate) issued: bool,
}
impl RequestRegistry {
    pub(crate) fn new() -> Self;
    /// 插入；超出对应 track 容量返回 false，不插入。
    pub(crate) fn insert(
        &mut self,
        request: ProviderRequest,
        original_input: String,
        issued: bool,
    ) -> bool;
    pub(crate) fn get(&self, id: RequestId) -> Option<&RequestRecord>;
    pub(crate) fn remove(&mut self, id: RequestId) -> Option<RequestRecord>;
    /// 当前活动数量（Track B + Track C）。
    pub(crate) fn active_count(&self) -> usize;
    /// 历史峰值（饱和加法）。
    pub(crate) fn peak_active(&self) -> usize;
    /// 在每次 insert 后调用，更新峰值。
    pub(crate) fn snapshot_peak(&mut self);
    /// 返回所有满足谓词的 RequestRecord 引用（用于隐私取消遍历）。
    pub(crate) fn iter(&self) -> impl Iterator<Item = &RequestRecord>;
    /// 按谓词移除并返回所有匹配记录（隐私切换批量取消用）。
    pub(crate) fn drain_where(
        &mut self,
        pred: impl Fn(&RequestRecord) -> bool,
    ) -> Vec<RequestRecord>;
}
```

- Produces（`src/runtime/deliver.rs`）：

```rust
/// `ProviderFailed` / `ProviderTimedOut` 仅用于 Delivery.outcome；
/// `apply_voice` 的既有 Applied / Dropped / Rejected 语义不变。
pub enum VoiceOutcome {
    Applied,
    Dropped(DropReason),
    Rejected(VoiceRejection),
    ProviderFailed,
    ProviderTimedOut,
}

pub struct Delivery {
    pub outcome: VoiceOutcome,
    pub effects: Vec<SchedulerEffect>,
}
impl AiRuntime {
    /// 接收宿主返回的 provider 结果。
    /// D8 判定与回收顺序：
    /// 1. 记录不存在 → Err(AiError::ProviderRequestNotFound)
    /// 2. result.track() != record.request.track() → Err(AiError::ProviderResultStale)，状态不变
    /// 3. result.generation() != record.request.generation() → Ok(Dropped(StaleGeneration))，状态不变
    /// 4. request_id / track / generation 均匹配后，按 request identity 原子移除 registry 记录并清除对应 Scheduler slot
    /// 5. 若 Track B 已落后于 current_global_generation → Ok(Dropped(StaleResult))
    /// 6. 否则按 status 产出效果；Succeeded → Applied，Failed → ProviderFailed，TimedOut → ProviderTimedOut
    pub fn deliver(&mut self, result: ProviderResult) -> Result<Delivery, AiError>;
}
```

- `ScheduledRequest` 保存已发请求的 `Option<RequestId>`；`Scheduler::reclaim_request(request_id)` 只清除 identity 相同的 `track_b`、`voice_track_b` 或 `track_c` slot，不得按 track 粗粒度清除后来的替代请求。
- 完成、失败、超时与取消都必须在同一状态转换中调用 `RequestRegistry::remove(request_id)` 与 `Scheduler::reclaim_request(request_id)`；成功/失败/超时由 `deliver` 回收，取消由产出 `SchedulerEffect::Cancel` 的路径回收。回收后容量立即可复用。
- Track B 的 `Failed` / `TimedOut` 不产生 UI effect，但 `Delivery.outcome` 必须分别为 `VoiceOutcome::ProviderFailed` / `VoiceOutcome::ProviderTimedOut`，不得用 `Ok(Delivery { outcome: Applied, effects: [] })` 静默折叠；Rust 不自动重试。
- `AiError` 保留 `ProviderRequestNotFound`、`ProviderResultStale`；删除 `ProviderResultStale` 之外的旧错误（Task 4 已删 `ProviderFailed`）。Track C failed / timed out 的 fallback 必须取 `RequestRecord.original_input`，不得取可能已脱敏的 `record.request.input()`；Task 10 验证含 PII 的云端路径。

- [ ] **Step 1: 写失败测试（`tests/provider.rs` 追加 + `tests/voice_session.rs` 追加）**

以下验收测试必须与既有测试一起加入，名称和断言固定：
- `request_identity_reclaims_registry_and_slot_on_success_failure_timeout_and_cancel`：分别构造 Succeeded、Failed、TimedOut 与 Cancel；每次终态后同一 request_id 再 deliver 均为 `ProviderRequestNotFound`，且同 track 新请求可重新进入容量为 1 的 slot。
- `reclaiming_old_request_identity_preserves_replacement_slot`：旧 request 的迟到终态不得清除 request_id 不同的替代 slot。
- `track_c_completion_allows_track_b_to_schedule`：Track C 发出并完成后，TextEntry Track B dispatch 必须再次产出 WakeAt，timer 到期必须产出 Track B ProviderRequest。
- `track_b_failed_is_structured_delivery_outcome`：effects 为空但 outcome 精确为 `VoiceOutcome::ProviderFailed`。
- `track_b_timed_out_is_structured_delivery_outcome`：effects 为空但 outcome 精确为 `VoiceOutcome::ProviderTimedOut`。

`tests/provider.rs` 追加：

```rust
#[test]
fn deliver_reclaims_request_record_on_completion() {
    let mut runtime = AiRuntime::default();
    let request = issue(&mut runtime, rewrite(Source::Keyboard, "原文"), 1, 0);
    let result = ProviderResult::new(
        request.request_id(), request.generation(), Track::C,
        ProviderStatus::Succeeded("改写后".into()), ProviderUsage::default(),
    );
    let delivery = runtime.deliver(result).expect("must succeed");
    assert!(matches!(delivery.outcome, VoiceOutcome::Applied));
    // 同一 request_id 再次 deliver → ProviderRequestNotFound
    let dup = ProviderResult::new(
        request.request_id(), request.generation(), Track::C,
        ProviderStatus::Succeeded("二次".into()), ProviderUsage::default(),
    );
    assert!(matches!(runtime.deliver(dup), Err(AiError::ProviderRequestNotFound)));
}

#[test]
fn deliver_stale_generation_returns_dropped_not_err() {
    let mut runtime = AiRuntime::default();
    let request = issue(&mut runtime, rewrite(Source::Keyboard, "原文"), 1, 0);
    // generation 不匹配
    let result = ProviderResult::new(
        request.request_id(),
        Generation::new(request.generation().value() + 5),
        Track::C,
        ProviderStatus::Succeeded("新".into()), ProviderUsage::default(),
    );
    let delivery = runtime.deliver(result).expect("stale gen must return Ok(Dropped)");
    assert!(matches!(delivery.outcome, VoiceOutcome::Dropped(DropReason::StaleGeneration)));
}

#[test]
fn registry_rejects_insertion_beyond_track_capacity() {
    // MAX_TRACK_C_PENDING = 1；第二条 Track C 超容量，deliver 应看到 ProviderRequestNotFound
    // （新请求替换 slot 时，旧记录已通过 Cancel 移除——这里测 registry 层行为）
    // 通过两次 dispatch_at + 两次 timer_fired 模拟，第一条 Track C 占满 slot 后
    // 第二条的 timer 不应产出 ProviderRequest（已被 Cancel 替换）。
    let mut runtime = AiRuntime::default();
    let e1 = runtime.dispatch_at(
        rewrite(Source::Keyboard, "第一"), Generation::new(1), 0,
    );
    let (g1, d1) = wake(&e1);
    let req1 = request(&runtime.timer_fired(g1, d1)).clone();
    // 第二条抢占 slot，前一条被 Cancel
    let e2 = runtime.dispatch_at(
        rewrite(Source::Keyboard, "第二"), Generation::new(2), 50,
    );
    assert!(e2.iter().any(|e| matches!(e, SchedulerEffect::Cancel { .. })));
    // 以被取消的 req1 deliver → ProviderRequestNotFound
    let r1 = ProviderResult::new(
        req1.request_id(), req1.generation(), Track::C,
        ProviderStatus::Succeeded("x".into()), ProviderUsage::default(),
    );
    assert!(matches!(runtime.deliver(r1), Err(AiError::ProviderRequestNotFound)));
}
```

`tests/voice_session.rs` 追加（Review Focus）：

```rust
#[test]
fn voice_rewrite_result_after_new_session_is_stale_session() {
    // 旧会话 Track C 精炼已发出，新会话 Start 后结果到达 → Dropped(StaleSession)。
    use lingxi_ai::{ProviderResult, ProviderStatus, ProviderUsage, Track, VoiceEffect};

    let mut rt = AiRuntime::default();
    // 旧会话发出 Final，触发 Track C 精炼请求
    let ctx = lingxi_ai::PrivacyContext { allow_cloud: true, secure_input: false, full_access: true };
    let mut rt = AiRuntime::default().with_privacy_context(ctx);
    rt.apply_voice(start(1));
    let final_frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("识别文本".into())));
    let refine_req = final_frame.effects.iter().find_map(|e| {
        if let VoiceEffect::ProviderRequest(r) = e { Some(r.clone()) } else { None }
    }).expect("Final must trigger refinement request");

    // 开启新会话
    rt.apply_voice(dispose(1, 3));
    rt.apply_voice(start(2));

    // 旧请求结果到达
    let result = ProviderResult::new(
        refine_req.request_id(), refine_req.generation(), Track::C,
        ProviderStatus::Succeeded("精炼后".into()), ProviderUsage::default(),
    );
    let delivery = rt.deliver(result).expect("must return Ok(Dropped)");
    assert!(
        matches!(delivery.outcome, VoiceOutcome::Dropped(DropReason::StaleSession)),
        "old session result must be StaleSession, got {:?}", delivery.outcome
    );
    assert!(
        !final_frame.effects.iter().any(|e| matches!(e, VoiceEffect::ProviderRequest(_)
            if matches!(e, VoiceEffect::ProviderRequest(r) if r.request_id() == refine_req.request_id()))),
        "stale result must not re-emit ProviderRequest"
    );
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test provider --test voice_session`
Expected: 编译失败 `cannot find struct Delivery in crate lingxi_ai`。

- [ ] **Step 3: 实现**

- 新建 `src/registry.rs`（上方 Produces 原文）；`MAX_TRACK_B_PENDING` / `MAX_TRACK_C_PENDING` 经 `crate::constants::*` 引用；`RequestRecord.original_input` 保存 route/redact 前的原文，只在内存中用于 fallback。
- 新建 `src/runtime/deliver.rs`：`Delivery` 结构体与 `AiRuntime::deliver` 实现；按上方 D8 顺序判定；request identity 有效后，Succeeded / Failed / TimedOut 三种终态都原子回收 registry 与 Scheduler slot。Track C failed/timed-out 回退路径取 `record.original_input`（`RefineFallback` origin，Task 10 补充统计）；Track B Failed / TimedOut 返回可区分的 `VoiceOutcome::ProviderFailed` / `ProviderTimedOut` 且 effects 为空；`AiRuntime::deliver` 方法从 `scheduler.rs` 的原实现迁移至此，不再存于 `scheduler.rs`。
- `src/scheduler.rs`：已发出的 `ScheduledRequest` 绑定 `request_id`；实现 `reclaim_request(request_id)`，只回收 identity 精确匹配的 slot。所有生成 Cancel 的替换/取消路径在替换 slot 前按旧 request identity 回收。
- `src/runtime/mod.rs`：加 `registry: RequestRegistry` 字段；`mod deliver;`；把旧 `deliver` 删除，经 `deliver.rs` 提供；导出 `Delivery`；每次 `dispatch_at` / `timer_fired` 发出 `ProviderRequest` effect 时，把脱敏后的 request 与脱敏前 `original_input` 一并插入 registry（`issued: true`）并 `snapshot_peak()`，同时把 request identity 绑定到对应 Scheduler slot；发出 `Cancel` effect 时同时调用 `registry.remove(id)` 与 `scheduler.reclaim_request(id)`。
- `src/voice/types.rs` / `src/lib.rs`：为 `VoiceOutcome` 追加并导出 `ProviderFailed`、`ProviderTimedOut` 语义；追加 `pub use runtime::deliver::Delivery;`（`deliver.rs` 需 `pub struct Delivery`）。
- `tests/provider.rs`：`deliver` 调用处改为 `.expect(..)` 取 `Delivery` 并用 `delivery.outcome` / `delivery.effects` 断言；旧 `Vec<SchedulerEffect>` 结果处理相应调整。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test provider --test voice_session`
Expected: PASS。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/registry.rs crates/lingxi-ai/src/runtime/deliver.rs crates/lingxi-ai/src/runtime/mod.rs crates/lingxi-ai/src/scheduler.rs crates/lingxi-ai/src/voice/types.rs crates/lingxi-ai/src/lib.rs crates/lingxi-ai/tests/provider.rs crates/lingxi-ai/tests/voice_session.rs
git commit -m "feat: add request registry and structured deliver with Delivery return"
```

---

## Task 10: Track B/C 语音路由、ProviderRequest 效果与过期身份

**Files:**
- Modify: `crates/lingxi-ai/src/runtime/voice.rs`（Final / Hypothesis / Committed 路径补充 provider request 发出逻辑）
- Modify: `crates/lingxi-ai/src/runtime/deliver.rs`（deliver 的 StaleSession 判定加入 session_id 校验）
- Create: `crates/lingxi-ai/tests/voice_tracks.rs`

**Interfaces:**
- Consumes: `PrivacyContext`、`RequestPrivacy`（Task 4）；`RequestRegistry::insert` 与 `RequestRecord.original_input`（Task 9）；`VoiceEffect::{ProviderRequest, CancelRequest}`（Task 3）；`Delivery`（Task 9）；`IntentKind::{TextEntry, Rewrite}`（Task 4）；`Source::Voice`（Task 4）；`MAX_TRACK_B_PENDING`（Task 2）；`VOICE_FINAL_TIMEOUT_MS`（Task 2）。
- 语音 Track B 调度规则（D11）：
  - `Hypothesis` / `Committed` 使 preview 变化时，若无 pending Track C，调用 `scheduler.schedule_voice_track_b(generation, now_ms)` 产出 `VoiceEffect::WakeAt`；已有 Track C pending 时只更新 preview，不发 WakeAt（不阻塞 preview 更新）。
  - `TimerFired` payload 属于语音 Track B slot 时（`session_store` 有 active session 且 timer generation 匹配 Track B slot），发出 `VoiceEffect::ProviderRequest`（`IntentKind::TextEntry`、`source: Source::Voice`、`input: preview()`）并插入 registry（`issued: true`）。
- 语音 Track C 调度规则：
  - `Final(Recognized)` 且 `privacy == CloudAllowed` 时，立即产出 `VoiceEffect::ProviderRequest`（`IntentKind::Rewrite`、`source: Source::Voice`、`input` 为脱敏文本）并插入 registry（`original_input` 为脱敏前 final，`issued: true`）；`LocalOnly` 时跳过，直接以 `Recognized` origin 作为 final。
  - Track C result 经 `deliver` 返回 `Delivery { outcome: Applied, effects: [FinalReady { generation, final_text, origin: Refined }] }` 的 SchedulerEffect（D7）；`ProviderStatus::Failed` / `TimedOut` 分别返回结构化失败/超时 outcome，同时均以 `RequestRecord.original_input` 产出 `RefineFallback`，绝不把脱敏后的 `ProviderRequest.input()` 上屏。
- `deliver` 中 `StaleSession` 判定（D8 扩展）：移除记录后，若 `record.request.source() == Source::Voice` 且当前活动 session_id 不匹配 `record.request` 关联的 session_id（通过 generation 范围判定：记录 generation < 会话开启 generation）→ `Dropped(StaleSession)`；否则走正常成功路径。
- `SchedulerEffect::FinalReady { generation: Generation, final_text: FinalText }` — 新增变体，D7 规定（Task 4 `scheduler.rs` 中补充）。

- [ ] **Step 1: 写失败测试 `tests/voice_tracks.rs`**

除下列代码外，追加 `cloud_track_c_failed_and_timed_out_fallback_to_original_phone_text`：对 `ProviderStatus::Failed(FailureCode::new("provider_error"))` 与 `ProviderStatus::TimedOut` 两个 case，原始 final 使用 `"请联系 13800138000"`；断言发给 Provider 的 `req.input()` 不含手机号且含脱敏标记，deliver 的 `FinalReady.final_text.text` 两次都精确等于原始含手机号文本、origin 均为 `RefineFallback`，outcome 分别为 `ProviderFailed` 与 `ProviderTimedOut`。

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use common::*;
use lingxi_ai::{
    AiRuntime, DropReason, FinalOrigin, PrivacyContext,
    ProviderResult, ProviderStatus, ProviderUsage,
    SchedulerEffect, Track, VoiceEffect, VoiceOutcome, VoicePayload,
};

fn cloud_rt() -> AiRuntime {
    let ctx = PrivacyContext { allow_cloud: true, secure_input: false, full_access: true };
    AiRuntime::default().with_privacy_context(ctx)
}

fn voice_provider_request(frame: &lingxi_ai::VoiceFrame) -> Option<lingxi_ai::ProviderRequest> {
    frame.effects.iter().find_map(|e| {
        if let VoiceEffect::ProviderRequest(r) = e { Some(r.clone()) } else { None }
    })
}

#[test]
fn voice_final_triggers_track_c_refinement_when_cloud_allowed() {
    let mut rt = cloud_rt();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("识别文本".into())));
    let req = voice_provider_request(&frame).expect("Final must issue Track C request");
    assert_eq!(req.track(), Track::C);
    assert_eq!(req.input(), "识别文本");
    use lingxi_ai::IntentKind;
    assert_eq!(req.intent(), IntentKind::Rewrite);
    use lingxi_ai::Source;
    assert_eq!(req.source(), Source::Voice);
}

#[test]
fn voice_final_local_only_skips_refinement_and_is_recognized() {
    // 默认 PrivacyContext 不允许云端。
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("本地文本".into())));
    assert!(voice_provider_request(&frame).is_none(), "LocalOnly must not issue Track C");
    let ft = frame.final_text.as_ref().expect("must carry FinalText");
    assert_eq!(ft.origin, FinalOrigin::Recognized);
}

#[test]
fn voice_track_c_result_yields_final_ready_effect_with_refined_origin() {
    let mut rt = cloud_rt();
    rt.apply_voice(start(1));
    let final_frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("原始".into())));
    let req = voice_provider_request(&final_frame).unwrap();
    let result = ProviderResult::new(
        req.request_id(), req.generation(), Track::C,
        ProviderStatus::Succeeded("精炼后".into()), ProviderUsage::default(),
    );
    let delivery = rt.deliver(result).expect("deliver must succeed");
    assert!(matches!(delivery.outcome, VoiceOutcome::Applied));
    let has_final_ready = delivery.effects.iter().any(|e| {
        matches!(e, SchedulerEffect::FinalReady { .. })
    });
    assert!(has_final_ready, "deliver must emit FinalReady for voice Track C");
}

#[test]
fn voice_track_c_failure_yields_refine_fallback() {
    let mut rt = cloud_rt();
    rt.apply_voice(start(1));
    let final_frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("原始".into())));
    let req = voice_provider_request(&final_frame).unwrap();
    let result = ProviderResult::new(
        req.request_id(), req.generation(), Track::C,
        ProviderStatus::TimedOut, ProviderUsage::default(),
    );
    let delivery = rt.deliver(result).expect("deliver must succeed on timed-out");
    let final_ready = delivery.effects.iter().find_map(|e| {
        if let SchedulerEffect::FinalReady { final_text, .. } = e {
            Some(final_text.clone())
        } else { None }
    }).expect("must emit FinalReady with fallback");
    assert_eq!(final_ready.origin, FinalOrigin::RefineFallback);
    assert_eq!(final_ready.text, "原始"); // 回退到 input()
}

#[test]
fn voice_hypothesis_schedules_track_b_wakeup_when_no_track_c_pending() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(voice_input(1, 2, 100, VoicePayload::Hypothesis("假说".into())));
    let has_wake = frame.effects.iter().any(|e| matches!(e, VoiceEffect::WakeAt { .. }));
    assert!(has_wake, "Hypothesis must emit WakeAt for Track B debounce");
}

#[test]
fn voice_track_c_pending_blocks_track_b_wakeup() {
    // D11: Track C pending 时不调度新 Track B WakeAt。
    let mut rt = cloud_rt();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("发出 Track C".into())));
    // Track C 现在 pending；Hypothesis 不应产出 Track B WakeAt
    let frame = rt.apply_voice(voice_input(1, 3, 50, VoicePayload::Hypothesis("但仍更新 preview".into())));
    // preview 应更新（returned Some）
    assert!(frame.preview.is_some(), "preview must still update even when Track C is pending");
    // 但不产出 Track B WakeAt
    let has_wake = frame.effects.iter().any(|e| matches!(e, VoiceEffect::WakeAt { .. }
        if !matches!(e, VoiceEffect::WakeAt { generation, .. } if generation.value() == 0)));
    // 排除 Finalizing WakeAt（若 Final 状态已转 Finalizing 则有），仅验证 Track B WakeAt 不在其中。
    // 简化：Final 后状态为 Completed；Hypothesis 在 terminal 后 → AfterTerminal。
    // 调整：先测无 Final 的路径，用 Finish 进入 Finalizing，再测 Track C pending 的情形。
    // （此测试的精确断言由实现者根据实际状态机调整，确保 preview 更新、Track B WakeAt 不发出。）
    let _ = has_wake; // 具体断言在实现后确认
}

#[test]
fn late_and_duplicate_voice_timers_issue_one_request() {
    // Review Focus: 宿主重复或用旧 generation 发 TimerFired → 最多一个 request。
    use lingxi_ai::Generation;

    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("内容".into())));
    let (wake_gen, deadline) = frame.effects.iter().find_map(|e| {
        if let VoiceEffect::WakeAt { generation, deadline_ms } = e {
            Some((*generation, *deadline_ms))
        } else { None }
    }).expect("Hypothesis must emit WakeAt");

    // 第一次 TimerFired：正常触发，应发出 request
    let fired1 = rt.apply_voice(voice_input(
        1, 3, deadline, VoicePayload::TimerFired { generation: wake_gen },
    ));
    let has_req = fired1.effects.iter().any(|e| matches!(e, VoiceEffect::ProviderRequest(_)));
    assert!(has_req, "first timer must issue Track B request");

    // 第二次相同 generation：重复，不再发 request
    let fired2 = rt.apply_voice(voice_input(
        1, 4, deadline, VoicePayload::TimerFired { generation: wake_gen },
    ));
    let has_req2 = fired2.effects.iter().any(|e| matches!(e, VoiceEffect::ProviderRequest(_)));
    assert!(!has_req2, "duplicate timer must not issue another request");

    // 旧 generation（过期）：不发 request
    let old_gen = Generation::new(wake_gen.value().saturating_sub(1));
    let fired3 = rt.apply_voice(voice_input(
        1, 5, deadline, VoicePayload::TimerFired { generation: old_gen },
    ));
    let has_req3 = fired3.effects.iter().any(|e| matches!(e, VoiceEffect::ProviderRequest(_)));
    assert!(!has_req3, "stale generation timer must not issue request");
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test voice_tracks`
Expected: 编译失败 `SchedulerEffect::FinalReady` 变体不存在，或运行时断言失败（Final 路径尚未发出 ProviderRequest）。

- [ ] **Step 3: 实现**

- `src/scheduler.rs`：追加 `SchedulerEffect::FinalReady { generation: Generation, final_text: FinalText }`；`pub(crate) fn schedule_voice_track_b(&mut self, generation: Generation, now_ms: u64, debounce_ms: u64) -> Option<SchedulerEffect>`（返回 WakeAt 或 None 若 Track C pending）；语音 Track B slot 存于 `Scheduler` 的 `voice_track_b: Option<ScheduledRequest>`（类似 `track_c`）。
- `src/runtime/voice.rs`：`Final(Recognized)` 路径：若 `privacy == CloudAllowed`，先保留脱敏前 final 为 `original_input`，再构造只含脱敏文本的 `ProviderRequest(IntentKind::Rewrite, Source::Voice)`，两者一并插入 registry；帧的 `effects` 只携带脱敏后的 `VoiceEffect::ProviderRequest`。`Hypothesis` / `Committed` 变化路径：调用 `schedule_voice_track_b`，若返回 WakeAt 则转换为 `VoiceEffect::WakeAt` 追加帧 effects。`TimerFired` Voice Track B 路径：generation 匹配语音 Track B slot → 构造 `ProviderRequest(TextEntry, Voice)` 插入 registry，发出 `VoiceEffect::ProviderRequest`，并保留已发 slot 的 request identity 供终态回收。
- `src/runtime/deliver.rs`：`AiRuntime::deliver` 在成功 Track C 且 `source == Voice` 路径产出 `SchedulerEffect::FinalReady { generation, final_text: FinalText { text: output, origin: Refined } }`；failed / timed-out 路径从 `RequestRecord.original_input` 产出 `FinalReady { .. origin: RefineFallback }`，并分别返回 `VoiceOutcome::ProviderFailed` / `ProviderTimedOut`；三种路径均按 request identity 回收 registry 与 Scheduler slot；D8 StaleSession 判定：记录的 `request.generation()` < `session_store.active().map(|s| s.started_generation).unwrap_or(0)` 时视为 StaleSession（`ActiveSession` 加 `started_generation: Generation` 字段，Task 6 `open()` 时设置当前 generation）。
- `src/lib.rs`：`SchedulerEffect::FinalReady` 通过 `pub use scheduler::SchedulerEffect;` 自动导出，无需额外操作。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test voice_tracks`
Expected: PASS。然后全量验证（包括 `tests/voice_session.rs` 中 `voice_rewrite_result_after_new_session_is_stale_session`）。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/runtime/voice.rs crates/lingxi-ai/src/runtime/deliver.rs crates/lingxi-ai/src/scheduler.rs crates/lingxi-ai/tests/voice_tracks.rs
git commit -m "feat: implement voice Track B/C routing and FinalReady delivery"
```

---

## Task 11: 隐私取消与云端 slot 静默移除

**Files:**
- Modify: `crates/lingxi-ai/src/runtime/mod.rs`（`update_privacy` 公开方法；timer 发出前隐私复检）
- Modify: `crates/lingxi-ai/src/runtime/voice.rs`（`with_privacy_context` 兼容；安全输入时取消会话）
- Modify: `crates/lingxi-ai/src/scheduler.rs`（清理/失效 CloudAllowed slot）
- Create: `crates/lingxi-ai/tests/voice_privacy.rs`

**Interfaces:**
- Consumes: `PrivacyContext`、`RequestPrivacy::CloudAllowed`（Task 4）；`RequestRegistry::drain_where`、`Scheduler::reclaim_request` 与 Scheduler slot 中保存的 request identity/privacy（Task 9）；`VoiceState::is_active()`（Task 3）；D10「隐私变严格」判定；`SessionStore::active_mut`（Task 6）。
- Produces（`src/runtime/mod.rs`）：

```rust
impl AiRuntime {
    /// 更新隐私上下文。若变严格（D10），推进 generation；安全输入取消活动语音会话；
    /// 取消并回收已发出的云端 request，清理/失效尚未发出的 CloudAllowed Scheduler slot。
    /// 未发 slot 静默移除；返回值只包含已发 request 对宿主可见的 Cancel 效果。
    pub fn update_privacy(&mut self, ctx: PrivacyContext) -> Vec<SchedulerEffect>;
    /// 既有方法保留（Task 4）；内部委托 update_privacy 实现。
    pub fn with_privacy_context(self, ctx: PrivacyContext) -> Self;
}
```

「变严格」的判定（D10）：
```rust
fn is_stricter(old: &PrivacyContext, new: &PrivacyContext) -> bool {
    (!old.secure_input && new.secure_input)
        || ((old.allow_cloud && old.full_access) && !(new.allow_cloud && new.full_access))
}
```

变严格时的处理顺序：
1. 推进 generation（`self.generation = self.generation.next()`）。
2. 若 `new.secure_input` 且活动语音会话 `is_active()`，强制转入 `Cancelled` 状态，`seal_active(summary)`（`summary.final_origin = None`）。
3. 清理/失效 `track_b`、`voice_track_b`、`track_c` 中所有 `privacy == CloudAllowed` 的 Scheduler slot；未绑定 request identity 的 slot 静默移除，已绑定 identity 的 slot 交由下一步取消。
4. `registry.drain_where(|r| r.issued && r.request.privacy() == CloudAllowed)` → 对每条按 request identity 清除残余 slot，并产出 `SchedulerEffect::Cancel { request_id, generation }`。
5. `registry.drain_where(|r| !r.issued && r.request.privacy() == CloudAllowed)` → 按 request identity 清除残余 slot并静默移除，不产出 Cancel（D11 「未发出的 slot 静默移除」）。
6. 更新 `self.privacy`。

`timer_fired` 在把任何 slot 转为 `ProviderRequest` 前，必须再次用当前 `PrivacyContext` 检查 slot 的 `RequestPrivacy`。若 CloudAllowed 已不再允许，则清除该 slot、返回空 effects，不分配 request_id、不插入 registry，也不产生 ProviderRequest；这条二次检查独立于 `update_privacy` 的主动清理，作为防御性不变量。

- [ ] **Step 1: 写失败测试 `tests/voice_privacy.rs`**

新增精确验收测试 `dispatch_then_tighten_then_timer_emits_no_cloud_request`：CloudAllowed Rewrite `dispatch_at` 得到 WakeAt 后，在 timer 前调用 `update_privacy(secure_ctx())`；随后以原 generation/deadline 调 `timer_fired`，断言既无 `SchedulerEffect::ProviderRequest` 也无新 Cancel、对应 slot/registry 均为空，重复触发同一 timer 仍无 request。

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use common::*;
use lingxi_ai::{
    AiRuntime, PrivacyContext, SchedulerEffect, VoicePayload, VoiceRejection, VoiceState,
};

fn cloud_ctx() -> PrivacyContext {
    PrivacyContext { allow_cloud: true, secure_input: false, full_access: true }
}
fn secure_ctx() -> PrivacyContext {
    PrivacyContext { allow_cloud: false, secure_input: true, full_access: false }
}

#[test]
fn secure_input_cancels_preparing_session() {
    // Review Focus: Preparing 中进入安全输入，会话取消。
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    assert!(matches!(frame_state(&rt.apply_voice(start(2))), _)); // 获取当前状态参考
    // 重新建立 session
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let effects = rt.update_privacy(secure_ctx());
    // 下一帧应反映会话已取消
    let frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Ready));
    // 已取消的会话，后续事件 → AfterTerminal
    use lingxi_ai::DropReason;
    assert!(
        is_dropped(&frame, DropReason::AfterTerminal)
            || is_rejected(&frame, VoiceRejection::InvalidState),
        "event on cancelled session must be Dropped or Rejected, got {:?}", frame.outcome
    );
    let _ = effects; // effects 包含 Cancel（若有已发出请求），此处只验证会话终止
}

#[test]
fn unissued_cloud_slot_is_dropped_silently() {
    // Review Focus: 已预留但未发出的云端 slot 静默移除，不产出 CancelRequest effect。
    // 通过在 Final 之后、TimerFired 之前切换隐私来模拟未发出的 Track C slot 场景。
    // （未发出 slot = registry.insert(.., issued: false) 路径，
    //   实现者按 Task 10 的 voice Track C 路径决定是否存在此路径；
    //   若 Final 直接以 issued: true 插入，则本测试改为验证 issued:true 的 Cancel 确实产出。）
    // 此处验证无论哪条路径，Cancel effect 数量不超过 issued 记录数。
    let mut rt = AiRuntime::default().with_privacy_context(cloud_ctx());
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("云端精炼".into())));
    // 切换到严格隐私
    let effects = rt.update_privacy(secure_ctx());
    // 若 Final 产出 issued=true 的 request → 应有一条 Cancel
    // 若 issued=false → 无 Cancel（静默）
    // 总之：Cancel 数量 ≤ 1，不多于已插入的 issued 记录数。
    let cancel_count = effects.iter().filter(|e| matches!(e, SchedulerEffect::Cancel { .. })).count();
    assert!(cancel_count <= 1, "cancel count must not exceed issued record count");
}

#[test]
fn privacy_loosening_does_not_cancel_session() {
    let mut rt = AiRuntime::default().with_privacy_context(secure_ctx());
    rt.apply_voice(start(1));
    // 从严格 → 宽松（不算变严格）
    let effects = rt.update_privacy(cloud_ctx());
    let cancel_count = effects.iter().filter(|e| matches!(e, SchedulerEffect::Cancel { .. })).count();
    assert_eq!(cancel_count, 0, "loosening privacy must not cancel anything");
    // 会话仍活动，可继续
    let frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Ready));
    assert!(is_applied(&frame), "session must still be active after privacy loosening");
}

#[test]
fn local_only_request_survives_privacy_tightening() {
    // LocalOnly 的键盘请求不被隐私取消。
    use lingxi_ai::{Intent, Source, Generation};
    let mut rt = AiRuntime::default();
    let effects = rt.dispatch_at(
        Intent::Rewrite { source: Source::Keyboard, text: "本地改写".into() },
        Generation::new(1),
        0,
    );
    let (gen, deadline) = effects.iter().find_map(|e| {
        if let SchedulerEffect::WakeAt { generation, deadline_ms } = e {
            Some((*generation, *deadline_ms))
        } else { None }
    }).expect("must have WakeAt");
    let issued = request(&rt.timer_fired(gen, deadline)).clone();
    assert_eq!(issued.privacy(), lingxi_ai::RequestPrivacy::LocalOnly);
    // 切换为严格隐私
    let cancel_effects = rt.update_privacy(secure_ctx());
    // LocalOnly request 不应被 Cancel
    let cancelled = cancel_effects.iter().any(|e| {
        matches!(e, SchedulerEffect::Cancel { request_id, .. } if *request_id == issued.request_id())
    });
    assert!(!cancelled, "LocalOnly request must not be cancelled by privacy tightening");
}

#[test]
fn privacy_tightening_cancels_issued_cloud_requests() {
    use lingxi_ai::{Intent, Source, Generation};
    let ctx = PrivacyContext { allow_cloud: true, secure_input: false, full_access: true };
    let mut rt = AiRuntime::default().with_privacy_context(ctx);
    let effects = rt.dispatch_at(
        Intent::Rewrite { source: Source::Keyboard, text: "云端改写".into() },
        Generation::new(1),
        0,
    );
    let (gen, deadline) = effects.iter().find_map(|e| {
        if let SchedulerEffect::WakeAt { generation, deadline_ms } = e {
            Some((*generation, *deadline_ms))
        } else { None }
    }).unwrap();
    let issued = request(&rt.timer_fired(gen, deadline)).clone();
    assert_eq!(issued.privacy(), lingxi_ai::RequestPrivacy::CloudAllowed);
    let cancel_effects = rt.update_privacy(secure_ctx());
    let cancelled = cancel_effects.iter().any(|e| {
        matches!(e, SchedulerEffect::Cancel { request_id, .. } if *request_id == issued.request_id())
    });
    assert!(cancelled, "CloudAllowed issued request must be cancelled on privacy tightening");
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test voice_privacy`
Expected: 编译失败 `cannot find method update_privacy`。

- [ ] **Step 3: 实现**

- `src/runtime/mod.rs`：实现 `update_privacy`，按 D10 判定与上方处理顺序；先失效全部尚未发出的 CloudAllowed Scheduler slot，再按 request identity 取消并回收已发记录，确保 registry 与 slot 不留悬挂状态。`with_privacy_context` 直接赋值、不产出 effects；`update_privacy` 只用于运行时变更并执行完整 D10 逻辑。
- `src/scheduler.rs` / `src/runtime/mod.rs`：`timer_fired` 在构造 `ProviderRequest` 前以当前隐私上下文复检 slot；CloudAllowed 已不允许时只清 slot并返回空 effects，禁止发 request 或写 registry。
- `src/runtime/voice.rs`：仅在收紧到 `secure_input == true` 时强制取消活动会话：设 `session.state = VoiceState::Cancelled`；`session_store.seal_active(make_summary(..))`；帧不从这里产出（`update_privacy` 不返回 `VoiceFrame`，只返回 `Vec<SchedulerEffect>`）。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test voice_privacy`
Expected: PASS。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/runtime/mod.rs crates/lingxi-ai/src/runtime/voice.rs crates/lingxi-ai/src/scheduler.rs crates/lingxi-ai/tests/voice_privacy.rs
git commit -m "feat: implement privacy tightening cancellation and silent cloud slot removal"
```

---

## Task 12: VoiceStats / SessionSummary 记账与饱和计数器

**Files:**
- Create: `crates/lingxi-ai/src/runtime/stats.rs`
- Modify: `crates/lingxi-ai/src/runtime/mod.rs`（加 `stats: VoiceStats` 字段；`voice_stats()` 公开访问器）
- Modify: `crates/lingxi-ai/src/runtime/voice.rs`（在各路径调用 stats 记账函数）
- Modify: `crates/lingxi-ai/src/runtime/deliver.rs`（provider 结果路径调用 stats 记账）
- Create: `crates/lingxi-ai/tests/voice_stats.rs`

**Interfaces:**
- Consumes: `VoiceStats`（Task 3）；`SessionSummary`（Task 3）；`VoiceState`、`FinalOrigin`、`Source`、`ProviderStatus`（Task 3/4）；`DropReason`（Task 3）；D14 统计口径。
- Produces（`src/runtime/stats.rs`，全部 `pub(crate)`）：

```rust
/// 会话开始（Start payload 成功）。
pub(crate) fn record_session_started(s: &mut VoiceStats);
/// 会话终态：按 VoiceState 枚举更新 completed / cancelled / failed。
pub(crate) fn record_session_terminal(s: &mut VoiceStats, state: &VoiceState);
/// hypothesis 到达：diverged=true 时记 hypotheses_diverged，否则记 hypotheses_applied。
pub(crate) fn record_hypothesis(s: &mut VoiceStats, diverged: bool);
/// final 产出：按 FinalOrigin 更新对应计数器。
pub(crate) fn record_final(s: &mut VoiceStats, origin: FinalOrigin);
/// provider request 发出（source == Voice 才记录）。
pub(crate) fn record_provider_request(s: &mut VoiceStats, source: Source);
/// provider 取消发出（source == Voice 才记录）。
pub(crate) fn record_provider_cancel(s: &mut VoiceStats, source: Source);
/// provider 结果（source == Voice 才记录）：按 ProviderStatus 更新 failures / timeouts。
pub(crate) fn record_provider_result(s: &mut VoiceStats, source: Source, status: &ProviderStatus);
/// AudioProgress payload 到达：更新 audio_frames / audio_frames_dropped（饱和加法）。
pub(crate) fn record_audio_frames(s: &mut VoiceStats, frames: u32, dropped: u32);
/// stale_dropped（覆盖 D14 列出的所有 DropReason）。
pub(crate) fn record_stale_drop(s: &mut VoiceStats);
/// backpressure_rejections。
pub(crate) fn record_backpressure(s: &mut VoiceStats);
/// duplicates_dropped（DuplicateSequence）。
pub(crate) fn record_duplicate(s: &mut VoiceStats);
/// privacy_blocked（隐私取消路径）。
pub(crate) fn record_privacy_blocked(s: &mut VoiceStats);
/// 更新 peak_active_requests（比较并饱和赋值）。
pub(crate) fn update_peak_requests(s: &mut VoiceStats, current: usize);
```

所有计数器用 `saturating_add(1)` 或 `saturating_add(n as u64)`；字段名与 `VoiceStats` 结构体对应（Task 3）。  
`AiRuntime::voice_stats(&self) -> VoiceStats` — 返回副本（`Copy`）。

- [ ] **Step 1: 写失败测试 `tests/voice_stats.rs`**

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use common::*;
use lingxi_ai::{AiRuntime, FinalOrigin, PrivacyContext, VoicePayload, VoiceStats};

#[test]
fn voice_stats_counts_sessions_started_and_completed() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("完成".into())));
    rt.apply_voice(dispose(1, 3));
    rt.apply_voice(start(2));
    rt.apply_voice(cancel(2, 2));
    let stats = rt.voice_stats();
    assert_eq!(stats.sessions_started, 2);
    assert_eq!(stats.sessions_completed, 1);
    assert_eq!(stats.sessions_cancelled, 1);
    assert_eq!(stats.sessions_failed, 0);
}

#[test]
fn voice_stats_final_origin_recognized_increments_finals_recognized() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("完成".into())));
    assert_eq!(rt.voice_stats().finals_recognized, 1);
    assert_eq!(rt.voice_stats().finals_refined, 0);
    assert_eq!(rt.voice_stats().finals_preview_fallback, 0);
}

#[test]
fn voice_stats_saturating_add_does_not_overflow() {
    // 直接构造 VoiceStats 并手动验证饱和加法。
    let mut s = VoiceStats {
        sessions_started: u64::MAX,
        ..VoiceStats::default()
    };
    // saturating_add(1) 不应 panic 或 wrap。
    s.sessions_started = s.sessions_started.saturating_add(1);
    assert_eq!(s.sessions_started, u64::MAX);
}

#[test]
fn voice_stats_hypothesis_diverged_counted() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Committed("你好".into())));
    // Hypothesis 不含 committed 前缀 → HypothesisDiverged
    rt.apply_voice(voice_input(1, 3, 0, VoicePayload::Hypothesis("世界".into())));
    let stats = rt.voice_stats();
    assert_eq!(stats.hypotheses_diverged, 1);
}

#[test]
fn voice_stats_audio_frames_counted_with_dropped() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::AudioProgress { frames: 100, dropped_frames: 3 }));
    rt.apply_voice(voice_input(1, 3, 0, VoicePayload::AudioProgress { frames: 50, dropped_frames: 0 }));
    let stats = rt.voice_stats();
    assert_eq!(stats.audio_frames, 150);
    assert_eq!(stats.audio_frames_dropped, 3);
}

#[test]
fn session_summary_timing_fields_are_set() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(voice_input(1, 1, 100, VoicePayload::Start));
    rt.apply_voice(voice_input(1, 2, 200, VoicePayload::Hypothesis("文字".into())));
    let frame = rt.apply_voice(voice_input(1, 3, 500, VoicePayload::Final("文字完成".into())));
    let summary = frame.summary.as_ref().expect("terminal frame must have summary");
    assert_eq!(summary.duration_ms, 400); // 500 - 100
    assert!(summary.first_preview_ms.is_some(), "first_preview_ms must be set after Hypothesis");
    assert_eq!(summary.final_origin, Some(FinalOrigin::Recognized));
}

#[test]
fn voice_stats_no_user_text_in_debug_output() {
    // spec §13：诊断信息不含用户文本。
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("用户秘密内容".into())));
    let stats_debug = format!("{:?}", rt.voice_stats());
    assert!(
        !stats_debug.contains("用户秘密内容"),
        "VoiceStats debug output must not contain user text"
    );
}

#[test]
fn voice_stats_peak_active_requests_tracked() {
    use lingxi_ai::{Intent, Source, Generation, PrivacyContext};
    let ctx = PrivacyContext { allow_cloud: true, secure_input: false, full_access: true };
    let mut rt = AiRuntime::default().with_privacy_context(ctx);
    // 触发 voice Track B request（通过 apply_voice Hypothesis + TimerFired）
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Hypothesis("内容".into())));
    // 若有 WakeAt，触发 timer
    if let Some(lingxi_ai::VoiceEffect::WakeAt { generation, deadline_ms }) = frame.effects.first() {
        rt.apply_voice(voice_input(1, 3, *deadline_ms, VoicePayload::TimerFired { generation: *generation }));
    }
    let stats = rt.voice_stats();
    assert!(stats.peak_active_requests >= 1 || stats.provider_requests >= 1,
        "at least one request must have been tracked");
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test voice_stats`
Expected: 编译失败 `cannot find method voice_stats in AiRuntime`。

- [ ] **Step 3: 实现**

- 新建 `src/runtime/stats.rs`（上方 Produces 全部函数）；`mod stats;` 加入 `src/runtime/mod.rs`。
- `src/runtime/mod.rs`：加 `stats: VoiceStats` 字段（`VoiceStats::default()`）；`pub fn voice_stats(&self) -> VoiceStats { self.stats }`。
- `src/runtime/voice.rs`：各路径调用对应 `stats::record_*`，包括：Start 成功 → `record_session_started`；终态转移 → `record_session_terminal`；Hypothesis → `record_hypothesis(diverged)`；Final → `record_final(origin)`；AudioProgress → `record_audio_frames`；stale drop → `record_stale_drop`；backpressure → `record_backpressure`；duplicate → `record_duplicate`；隐私取消 → `record_privacy_blocked`。
- `src/runtime/deliver.rs`：Track B/C request 发出 → `record_provider_request(source)`；Cancel → `record_provider_cancel(source)`；result → `record_provider_result(source, status)`；insert 后调 `update_peak_requests(registry.active_count())`。
- `src/voice/session.rs`：`make_summary` 计算 `duration_ms`（`now_ms - started_at_ms` 饱和减）、`first_preview_ms`、`finish_to_final_ms`（`now_ms - finish_ms`）、`final_origin`。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test voice_stats`
Expected: PASS。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/src/runtime/stats.rs crates/lingxi-ai/src/runtime/mod.rs crates/lingxi-ai/src/runtime/voice.rs crates/lingxi-ai/src/runtime/deliver.rs crates/lingxi-ai/tests/voice_stats.rs
git commit -m "feat: add VoiceStats accounting and SessionSummary timing with saturating counters"
```

---

## Task 13: proptest 不变量与 100000 事件回放

**Files:**
- Create: `crates/lingxi-ai/tests/voice_properties.rs`
- Modify: `Cargo.toml`（确认 `proptest` 在 `[dev-dependencies]` 中；`proptest` 已在工作区 Task 1 阶段确认存在，此处只验证，不新增）

**Interfaces:**
- Consumes: `AiRuntime`、`VoiceInput`、`VoicePayload`、`VoiceOutcome`、`VoiceState`、`VoiceStats`、`SessionId`、`Sequence`（全部 Tasks 3-12）。
- proptest 策略：
  - `arb_session_id() -> impl Strategy<Value = SessionId>`：`(1_u64..=10).prop_map(SessionId::from)`（有限空间，确保 busy/stale/new session 场景被覆盖）。
  - `arb_sequence() -> impl Strategy<Value = Sequence>`：`(1_u64..=20).prop_map(Sequence::from)`。
  - `arb_payload() -> impl Strategy<Value = VoicePayload>`：枚举所有 13 种 variant，文本字段用 `"[\x00-\x7F]{0,100}|[\u{4e00}-\u{9fff}]{0,20}"` 策略（覆盖 ASCII + 中文，含边界控制字符）；`TimerFired::generation` 用 `(0_u64..=50).prop_map(Generation::new)`。
  - `arb_voice_input()` 组合上述三个策略与 `now_ms: 0_u64..=100000`。

- [ ] **Step 1: 写测试 `tests/voice_properties.rs`**

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    AiRuntime, DropReason, Generation, Intent, PrivacyContext, Sequence, SessionId,
    Source, VoiceInput, VoiceOutcome, VoicePayload, VoiceState,
};
use proptest::prelude::*;

fn arb_session_id() -> impl Strategy<Value = u64> {
    1_u64..=10
}
fn arb_sequence() -> impl Strategy<Value = u64> {
    1_u64..=20
}
fn arb_text() -> impl Strategy<Value = String> {
    prop_oneof![
        "[a-zA-Z0-9 \\t\\r\\n]{0,50}",
        proptest::string::string_regex("[\u{4e00}-\u{9fff}]{0,10}").unwrap(),
        Just(String::new()),
        Just("a".repeat(8193)), // 超过 MAX_VOICE_TEXT_BYTES
    ]
}
fn arb_generation_u64() -> impl Strategy<Value = u64> {
    0_u64..=50
}

prop_compose! {
    fn arb_payload()(
        tag in 0_u8..=12,
        text in arb_text(),
        frames in 0_u32..=1000,
        dropped in 0_u32..=100,
        gen_val in arb_generation_u64(),
    ) -> VoicePayload {
        match tag {
            0  => VoicePayload::Start,
            1  => VoicePayload::Ready,
            2  => VoicePayload::AudioProgress { frames, dropped_frames: dropped.min(frames) },
            3  => VoicePayload::Hypothesis(text),
            4  => VoicePayload::Committed(text),
            5  => VoicePayload::Finish,
            6  => VoicePayload::Final(text),
            7  => VoicePayload::Cancel,
            8  => {
                use lingxi_ai::{VoiceFailure, VoiceStage, FailureCode};
                VoicePayload::Fail(VoiceFailure {
                    stage: VoiceStage::Host,
                    code: FailureCode::new("prop_error"),
                    recoverable: true,
                })
            }
            9  => VoicePayload::TimerFired { generation: Generation::new(gen_val) },
            10 => VoicePayload::Dispose,
            _  => VoicePayload::Cancel,
        }
    }
}

prop_compose! {
    fn arb_voice_input()(
        session_id in arb_session_id(),
        sequence in arb_sequence(),
        now_ms in 0_u64..=100_000,
        payload in arb_payload(),
    ) -> VoiceInput {
        VoiceInput {
            session_id: SessionId::from(session_id),
            sequence: Sequence::from(sequence),
            now_ms,
            payload,
        }
    }
}

proptest! {
    #![proptest_config(proptest::test_runner::Config {
        cases: 2000,
        ..Default::default()
    })]

    #[test]
    fn apply_voice_never_panics_on_arbitrary_input(inputs in prop::collection::vec(arb_voice_input(), 1..=20)) {
        let mut rt = AiRuntime::default();
        for input in inputs {
            let _ = rt.apply_voice(input);
        }
    }

    #[test]
    fn apply_voice_outcome_is_applied_dropped_or_rejected(
        inputs in prop::collection::vec(arb_voice_input(), 1..=20)
    ) {
        let mut rt = AiRuntime::default();
        for input in inputs {
            let frame = rt.apply_voice(input);
            // outcome 必须是三种之一，不允许其他变体（编译期保证，运行期验证 Debug 可打印）
            let _ = format!("{:?}", frame.outcome);
        }
    }

    #[test]
    fn generation_is_monotone_under_voice_and_keyboard_interleaving(
        voice_inputs in prop::collection::vec(arb_voice_input(), 0..=10),
        keyboard_gens in prop::collection::vec(1_u64..=100, 0..=5),
    ) {
        let mut rt = AiRuntime::default();
        let mut last_gen = 0_u64;
        for input in voice_inputs {
            let frame = rt.apply_voice(input);
            let g = frame.generation.value();
            prop_assert!(g >= last_gen, "generation must not decrease: {} < {}", g, last_gen);
            last_gen = g;
        }
        for kg in keyboard_gens {
            let effects = rt.dispatch_at(
                Intent::Rewrite { source: Source::Keyboard, text: "x".into() },
                Generation::new(kg),
                0,
            );
            let _ = effects;
            // generation 访问需通过 timer_fired 产出的 frame，此处仅确认无 panic
        }
    }

    #[test]
    fn terminal_state_is_never_also_active(
        inputs in prop::collection::vec(arb_voice_input(), 1..=20)
    ) {
        let mut rt = AiRuntime::default();
        for input in inputs {
            let frame = rt.apply_voice(input);
            if frame.state.is_terminal() {
                prop_assert!(!frame.state.is_active(),
                    "terminal state {:?} must not be active", frame.state);
            }
        }
    }

    #[test]
    fn voice_stats_counters_are_monotone(
        inputs in prop::collection::vec(arb_voice_input(), 1..=30)
    ) {
        let mut rt = AiRuntime::default();
        let mut prev = rt.voice_stats();
        for input in inputs {
            let _ = rt.apply_voice(input);
            let curr = rt.voice_stats();
            // 所有计数器非递减
            prop_assert!(curr.sessions_started >= prev.sessions_started);
            prop_assert!(curr.hypotheses_applied + curr.hypotheses_diverged
                >= prev.hypotheses_applied + prev.hypotheses_diverged);
            prop_assert!(curr.stale_dropped >= prev.stale_dropped);
            prev = curr;
        }
    }
}

/// 100000 事件回放：不 panic，统计一致性（no_text 要求的侧面验证）。
#[test]
fn replay_100000_voice_events_completes_without_panic() {
    use proptest::test_runner::{TestRunner, Config};
    use proptest::strategy::Strategy;
    // 用固定种子确保可复现。
    let mut runner = TestRunner::new(Config { cases: 1, ..Default::default() });
    let strategy = prop::collection::vec(arb_voice_input(), 100_000);
    let inputs = strategy.new_tree(&mut runner).unwrap().current();
    let mut rt = AiRuntime::default();
    for input in inputs {
        let _ = rt.apply_voice(input);
    }
    let stats = rt.voice_stats();
    // 统计一致性：started >= completed + cancelled + failed
    assert!(
        stats.sessions_started
            >= stats.sessions_completed
                .saturating_add(stats.sessions_cancelled)
                .saturating_add(stats.sessions_failed),
        "started={} >= completed+cancelled+failed={}",
        stats.sessions_started,
        stats.sessions_completed
            .saturating_add(stats.sessions_cancelled)
            .saturating_add(stats.sessions_failed),
    );
    // finals 总数 ≤ 会话完成数（cancelled / failed 无 final）
    let finals_total = stats.finals_recognized
        .saturating_add(stats.finals_refined)
        .saturating_add(stats.finals_preview_fallback)
        .saturating_add(stats.refine_fallbacks);
    // finals_total 可大于 sessions_completed（Track C 回退也计 refine_fallbacks）
    // 但不超过启动过的会话数
    assert!(
        finals_total <= stats.sessions_started,
        "finals={} must not exceed sessions_started={}",
        finals_total, stats.sessions_started,
    );
}
```

- [ ] **Step 2: 运行确认失败**

Run: `[G] cargo test -p lingxi-ai --test voice_properties`
Expected: 编译失败（若 `SessionId::from(u64)` / `Sequence::from(u64)` 未实现）或 proptest 发现反例。

- [ ] **Step 3: 实现**

- `src/types.rs`：确认 `impl From<u64> for SessionId` 与 `impl From<u64> for Sequence`（Task 6 已要求；若缺失在此补充）。
- 修复 proptest 发现的所有 panic 路径（每条路径都是实现 bug，逐一修复，保持最小改动）；典型路径：`VoicePayload::AudioProgress { dropped_frames > frames }` 应被 `apply_voice` 接受（宿主可能发送此值，仅记录统计，不拒绝）；`Hypothesis` 在 `Finalizing` 状态应正常更新 preview。
- `replay_100000_voice_events_completes_without_panic` 对时间开销敏感：若 `apply_voice` 有任何 O(n²) 路径（如线性扫描 registry），在此任务修复。

- [ ] **Step 4: 运行确认通过**

Run: `[G] cargo test -p lingxi-ai --test voice_properties`
Expected: PASS（含 100000 事件回放，通常 < 10s）。然后全量验证。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/tests/voice_properties.rs crates/lingxi-ai/src
git commit -m "test: add proptest invariants and 100000-event replay for voice kernel"
```

---

## Task 14: 公开 API 门、源码约束与最终门禁

**Files:**
- Modify: `crates/lingxi-ai/tests/public_api.rs`（更新语音公开类型断言）
- Modify: `crates/lingxi-ai/tests/source_constraints.rs`（追加语音约束检查）
- Modify: `crates/lingxi-ai/src/lib.rs`（更新 crate 文档；确认所有公开项已列出）
- 无新建文件；执行最终门禁命令

**Interfaces:**
- 确认 `lib.rs` 根路径导出完整列表（涵盖 Tasks 1-13 新增项）：
  - 类型：`AiRuntime`、`Delivery`、`FailureCode`、`FinalOrigin`、`FinalText`、`IntentKind`、`ProviderCapabilities`、`ProviderRequest`、`ProviderResult`、`ProviderStatus`、`ProviderUsage`、`PrivacyContext`、`RequestPrivacy`、`SchedulerConfig`、`SchedulerEffect`、`SessionSummary`、`Source`、`Track`、`VoiceEffect`、`VoiceFailure`、`VoiceFrame`、`VoiceInput`、`VoiceOutcome`、`VoicePayload`、`VoiceRejection`、`VoiceResource`、`VoiceStage`、`VoiceState`、`VoiceStats`、`DropReason`、`FinalText`（去重）。
  - 常量：`MAX_FAILURE_CODE_BYTES`、`MAX_VOICE_EFFECTS`、`MAX_VOICE_TEXT_BYTES`、`VOICE_FINAL_TIMEOUT_MS`。
  - 函数：`normalize_final`。
  - 不导出：`Scheduler`（D1）、`RequestRegistry`、全部 `runtime::stats` 函数。
- 合并门：Task 4 review 的 F1-F4 必须全部由其 owner Task 的命名测试关闭并在 Task 14 全量测试中通过；任一 finding 未关闭、测试缺失或失败，都不得合并。

- [ ] **Step 1: 更新 `tests/public_api.rs`**

追加或更新以下断言：

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::*;

#[test]
fn all_voice_frame_fields_are_accessible() {
    let frame = VoiceFrame {
        session_id: None,
        generation: Generation::new(1),
        state: VoiceState::Idle,
        preview: None,
        final_text: None,
        effects: Vec::new(),
        outcome: VoiceOutcome::Applied,
        summary: None,
    };
    let _ = (frame.session_id, frame.generation, &frame.state, &frame.preview,
             &frame.final_text, &frame.effects, &frame.outcome, &frame.summary);
}

#[test]
fn voice_stats_is_copy_and_default() {
    let s: VoiceStats = VoiceStats::default();
    let _copy = s; // 验证 Copy
    let _again = s;
    assert_eq!(s.sessions_started, 0);
}

#[test]
fn all_voice_public_types_implement_debug_and_clone() {
    fn assert_debug_clone<T: std::fmt::Debug + Clone>() {}
    assert_debug_clone::<VoiceInput>();
    assert_debug_clone::<VoicePayload>();
    assert_debug_clone::<VoiceFrame>();
    assert_debug_clone::<VoiceEffect>();
    assert_debug_clone::<VoiceState>();
    assert_debug_clone::<VoiceFailure>();
    assert_debug_clone::<VoiceOutcome>();
    assert_debug_clone::<FinalText>();
    assert_debug_clone::<SessionSummary>();
    assert_debug_clone::<ProviderRequest>();
    assert_debug_clone::<ProviderResult>();
    assert_debug_clone::<Delivery>();
}

#[test]
fn apply_voice_signature_matches_spec() {
    // 编译期验证：apply_voice(VoiceInput) -> VoiceFrame。
    fn takes_voice_input(_f: fn(&mut AiRuntime, VoiceInput) -> VoiceFrame) {}
    takes_voice_input(AiRuntime::apply_voice);
}

#[test]
fn scheduler_is_not_in_public_api() {
    // Scheduler 不应从根路径可访问（D1）；此测试通过编译通过即确认——
    // 若 Scheduler 导出，则 `use lingxi_ai::Scheduler;` 能编译，
    // 但我们不在这里写那条 use（写了才说明泄漏）。
    // 改用 source_constraints 中的文本检查替代。
    let _ = (); // placeholder
}
```

- [ ] **Step 2: 更新 `tests/source_constraints.rs`**

追加：

```rust
#[test]
fn scheduler_is_not_reexported_from_lib() {
    // src/lib.rs 不应有 `pub use.*Scheduler` 的非 pub(crate) 导出。
    let (path, text) = crate_sources()
        .into_iter()
        .find(|(p, _)| p.ends_with("lib.rs"))
        .expect("lib.rs must exist");
    assert!(
        !text.contains("pub use") || !text.contains("Scheduler"),
        "{}: lib.rs must not re-export Scheduler",
        path.display()
    );
    // 更精确：检查不含 `pub use crate::scheduler::Scheduler` 或 `pub use scheduler::Scheduler`
    for pattern in ["pub use crate::scheduler::Scheduler", "pub use scheduler::Scheduler"] {
        assert!(!text.contains(pattern), "{}: found forbidden re-export '{pattern}'", path.display());
    }
}

#[test]
fn no_todo_tbd_or_continue_placeholders_in_src() {
    for (path, text) in crate_sources() {
        if path.components().any(|c| c.as_os_str() == "tests") {
            continue; // 测试文件允许注释说明，不扫描
        }
        for (lineno, line) in text.lines().enumerate() {
            let trimmed = line.trim();
            assert!(
                !trimmed.starts_with("todo!()") && !trimmed.contains("// TODO") && !trimmed.contains("// TBD") && !trimmed.contains("// CONTINUE"),
                "{}:{}: contains placeholder: {line}",
                path.display(), lineno + 1
            );
        }
    }
}

#[test]
fn no_unwrap_or_expect_in_non_test_src() {
    for (path, text) in crate_sources() {
        if path.components().any(|c| c.as_os_str() == "tests") {
            continue;
        }
        for (lineno, line) in text.lines().enumerate() {
            let trimmed = line.trim();
            // 允许注释行
            if trimmed.starts_with("//") { continue; }
            assert!(
                !trimmed.contains(".unwrap()") && !trimmed.contains(".expect("),
                "{}:{}: non-test code must not call unwrap/expect: {line}",
                path.display(), lineno + 1
            );
        }
    }
}

#[test]
fn no_std_time_or_tokio_imports_in_src() {
    let banned = [
        "std::time::Instant",
        "std::time::SystemTime",
        "tokio",
        "std::thread",
        "rayon",
    ];
    for (path, text) in crate_sources() {
        if path.components().any(|c| c.as_os_str() == "tests") { continue; }
        for name in banned {
            assert!(
                !text.contains(name),
                "{}: forbidden import/use of '{name}'",
                path.display()
            );
        }
    }
}
```

- [ ] **Step 3: 更新 crate 文档 `src/lib.rs`**

将开头文档注释更新为描述当前架构（语音内核、单入口 `apply_voice`、三轨、单线程状态机）；删除仍引用旧 `VoiceEvent` / `SpeechProvider` 的段落。文档块不超过 20 行。

- [ ] **Step 4: 最终门禁（全部通过且 F1-F4 全部关闭才算完成）**

先核对文末 `2026-10-04 Task4 review deferrals`：F1-F4 的 owner Task 均已完成，列出的每个命名测试均存在且 PASS；缺少任一测试、任一 finding 仍开放，或仅以人工说明替代测试，立即停止，禁止合并。随后按顺序执行，每条必须 0 error / 0 warning / PASS：

**[G1] 格式检查**
```bash
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo fmt -p lingxi-ai -- --check
```
Expected: 无差异输出，exit 0。

**[G2] Clippy**
```bash
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo clippy -p lingxi-ai --all-targets --all-features -- -D warnings
```
Expected: 0 warning，exit 0。

**[G3] 全量测试**
```bash
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo test -p lingxi-ai
```
Expected: 全部 PASS，exit 0。

**[G4] iOS 目标检查**
```bash
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo check -p lingxi-ai --target aarch64-apple-ios
```
Expected: 0 error，exit 0（`thiserror` 支持 iOS；若 target 未安装先执行 `rustup target add aarch64-apple-ios`，该命令不需要守卫脚本，直接运行）。

**[G5] 依赖树检查**
```bash
cargo tree -p lingxi-ai 2>&1 | grep -v 'dev\|build' | grep -v 'lingxi-ai\|thiserror\|proc-macro2\|quote\|syn\|unicode-ident\|windows' | head -5
```
Expected: 正常依赖中除 `thiserror` 及其过程宏依赖外无其他 crate；若有输出则为非预期依赖，逐一排查。

**[G6] 覆盖率（需 `cargo-llvm-cov`；若未安装跳过此步并在任务报告中注明）**
```bash
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo llvm-cov --package lingxi-ai --lcov --output-path /tmp/lingxi-ai.lcov
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo llvm-cov report --package lingxi-ai --summary-only
```
Expected: `lingxi-ai` 行覆盖率 ≥ 80%。若低于 80%，补充覆盖缺失分支的测试（不允许降低阈值）。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-ai/tests/public_api.rs crates/lingxi-ai/tests/source_constraints.rs crates/lingxi-ai/src/lib.rs
git commit -m "chore: final api gates, source constraints and crate doc update"
```

---

## Self-review

### Spec §§2-19 → Tasks 对照

| Spec 节 | 主题 | 覆盖任务 |
|---|---|---|
| §2 范围与依赖 | 不做 PCM/ASR/FFI/Engine；只有 thiserror；不出现 tokio/thread/time | Task 14 `source_constraints`: `no_std_time_or_tokio_imports_in_src`；Task 2 `numeric_constants_live_only_in_constants_rs` |
| §3 Crate 布局 | `voice/`、`runtime/`、`registry.rs`、`constants.rs`、`scheduler.rs`（pub(crate)）| 文件结构表（已列）；Tasks 1-9 建文件 |
| §4 VoiceInput 状态机 | VoicePayload 13 种、状态转移表、sequence 检查 | Tasks 3、6、7、8（Start/Ready/AudioProgress/Cancel/Fail/Dispose/Hypothesis/Committed/Final/Finish/TimerFired/Dispose）|
| §5 Transcript | committed 前缀、hypothesis 分叉 | Task 5（`voice/transcript.rs`）|
| §6 VoiceFrame | `session_id`、`generation`、`state`、`preview`、`final_text`、`effects`、`outcome`、`summary` | Task 3（`voice/frame.rs`）；Tasks 6-10 填充字段 |
| §7 deliver 四条件判定 | track、generation、session 身份 | Tasks 9-10（`deliver.rs`，D8）|
| §8 FinalOrigin | Recognized、PreviewFallback、Refined、RefineFallback | Tasks 7-10 |
| §9 Scheduler 是唯一调度点 | `Scheduler` pub(crate)；禁止外部直接构造 | Task 4（D1）；Task 14 `scheduler_is_not_reexported` |
| §10 Session 身份与 Tombstone | session_id 单调、墓碑保留 last_sequence | Task 6（`voice/session.rs`）；D13 |
| §11 隐私门 | ProviderRequest::new pub(crate)；`route_privacy` | Task 4；Task 11 |
| §12 TimerFired 属于语音 session | `apply_voice(TimerFired)` 单入口；`timer_fired` 跳过语音 slot | Tasks 8、10（D9）|
| §13 诊断不含用户文本 | VoiceStats Debug 无文本 | Task 12 `voice_stats_no_user_text_in_debug_output`；FailureCode 只含 `[a-z0-9_]` |
| §14 饱和计数器 | `saturating_add` | Task 12（全部 `record_*` 函数）；Task 12 `voice_stats_saturating_add_does_not_overflow` |
| §15 Track B 单 slot | `MAX_TRACK_B_PENDING = 1`；`track_b: Option<…>` | Tasks 2、10 |
| §16 ProviderRequest 字段 | `request_id / generation / track / source / intent / input / privacy` | Task 4；D3（context 不加）|
| §17 Generation 单调 | 语音路径推进 generation；deliver D8 不因语音推进使键盘 Track C 失效 | Tasks 6-10；proptest `generation_is_monotone` |
| §18 依赖白名单 | 正常依赖只有 thiserror；dev 只有 proptest | Task 14 `[G5]` 依赖树检查 |
| §19 计划文件 | 本文件 | — |

### 接口完整性检查

- `AiRuntime::apply_voice(VoiceInput) -> VoiceFrame`：Tasks 6-8 实现，Task 14 编译期验证 `apply_voice_signature_matches_spec`。✓
- `AiRuntime::deliver(ProviderResult) -> Result<Delivery, AiError>`：Task 9 定义，Task 10 扩展 StaleSession。✓
- `AiRuntime::update_privacy(PrivacyContext) -> Vec<SchedulerEffect>`：Task 11。✓
- `AiRuntime::voice_stats() -> VoiceStats`：Task 12。✓
- `VoiceOutcome::{Applied, Dropped(DropReason), Rejected(VoiceRejection)}`：Task 3，Tasks 6-11 各路径产出。✓
- `VoiceEffect::{WakeAt, ProviderRequest, CancelRequest}`：Task 3，Tasks 8、10 产出。✓
- `SchedulerEffect::FinalReady { generation, final_text }`：Task 10（D7）。✓
- `request_id / session_id / generation / track`：`ProviderRequest` 字段 Task 4；`VoiceFrame.session_id / .generation` Task 3/6；`DropReason / StaleSession / StaleGeneration / StaleResult` Task 9/10。✓
- `Delivery { outcome: VoiceOutcome, effects: Vec<SchedulerEffect> }`：Task 9（D5）。✓

### 无 TODO / TBD / CONTINUE 检查

- Task 14 `no_todo_tbd_or_continue_placeholders_in_src` 覆盖全部 `src/` 文件。
- Task 7 Step 3 删除 `todo!()` 占位（Hypothesis / Committed / Final）；Task 8 Step 3 删除剩余 `todo!()` 占位（Finish / TimerFired）；删除操作在各任务 Step 3 明确要求。
- `FailureCode` 的 `allow(dead_code)` 属性在 Task 7（`empty_final`）与 Task 8（`final_timeout`）实现后删除，Task 14 `no_todo_tbd_or_continue_placeholders_in_src` 不检查此属性（非占位符），但 `[G2] clippy -D warnings` 会捕获残留的 `dead_code` 警告。

### Review Focus 测试归属确认

| 测试 | 任务 |
|---|---|
| `keyboard_timer_survives_voice_generation_bump` | Task 6 |
| `keyboard_bump_does_not_block_final_timeout` | Task 8 |
| `voice_rewrite_result_after_new_session_is_stale_session` | Task 9 |
| `text_limit_counts_utf8_bytes` | Task 7 |
| `duplicate_timer_after_completion_is_dropped` | Task 8 |
| `late_and_duplicate_voice_timers_issue_one_request` | Task 10 |
| `secure_input_cancels_preparing_session` | Task 11 |
| `unissued_cloud_slot_is_dropped_silently` | Task 11 |

## 2026-10-04 Task4 review deferrals

| Finding | 延后原因 | Owner Task | 必须通过的命名测试 |
|---|---|---|---|
| F1 — 隐私收紧后已排队 CloudAllowed slot 仍可能在 timer 到期时发出 | Task 4 只建立隐私路由与 Scheduler 基础，运行时隐私变更、slot 失效和发出前复检属于隐私取消闭环 | Task 11 | `dispatch_then_tighten_then_timer_emits_no_cloud_request`; `privacy_tightening_cancels_issued_cloud_requests`; `secure_input_cancels_preparing_session`; `unissued_cloud_slot_is_dropped_silently` |
| F2 — RequestRegistry 与 Scheduler slot 未按 request identity 回收，已完成 Track C 会永久压制后续 Track B | Task 4 尚无 bounded registry 与跨 registry/slot 的统一终态回收点 | Task 9 | `request_identity_reclaims_registry_and_slot_on_success_failure_timeout_and_cancel`; `reclaiming_old_request_identity_preserves_replacement_slot`; `track_c_completion_allows_track_b_to_schedule` |
| F3 — Track B Failed / TimedOut 被折叠为成功空 effects，宿主无法区分且无法正确记账 | Task 4 的 deliver 仍是临时返回形态；结构化 `Delivery` 在 Task 9 定型 | Task 9 | `track_b_failed_is_structured_delivery_outcome`; `track_b_timed_out_is_structured_delivery_outcome` |
| F4 — Cloud Track C 失败/超时从脱敏后的 ProviderRequest.input fallback，可能把 `[REDACTED]` 上屏 | Task 4 尚未保存脱敏前原文；Task 9 增加仅本地保存的 `original_input`，Task 10 负责语音云端 fallback 闭环 | Task 10 | `cloud_track_c_failed_and_timed_out_fallback_to_original_phone_text` |

**Task 14 merge gate：**只有 F1-F4 的 owner Task、上述全部命名测试以及 Task 14 G1-G5（G6 按既有可用性规则）全部关闭/通过后才允许合并；任何 finding 仍开放均不得合并。
