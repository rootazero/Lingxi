# Lingxi AI Implementation Plan

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 本文件保留为历史记录；其 Continuation、旧 rank/reorder 和旧 L3 手动路径不得作为当前实现步骤执行。当前唯一行为契约是 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（失效清单见其 §16）；不冲突的 Rust/Swift 边界、Scheduler、Generation、Provider 和事务原则继续作为历史参考。

> 2026-10-06 修订（单仓库迁移）：当前路径与 crate 名统一为 `core/` workspace 和短名；Rust 命令默认先从仓库根 `cd core`。算法 / API、原始提交与测量身份不变，历史文档文件名保留。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在不改变 `engine` Track A 的前提下，实现可测试的 `ai` 语音文本编排、Generation、Scheduler、Provider request/result、Continuation 与 Edit Transaction 状态机。

**Architecture:** 新增独立 `ai` crate，采用单线程、宿主驱动、时间由 `now_ms` 注入的纯状态机。它只消费键盘/语音/剪贴板的结构化 Intent，不接收 PCM、不联网、不启动线程；Provider 只通过抽象 request/result 与 mock 实现接缝。

**Tech Stack:** Rust 1.96、edition 2024、`thiserror`、`proptest`；不引入 tokio 或网络依赖。

**Spec:** `docs/superpowers/specs/2026-10-04-ai-design.md`

## Global Constraints

- Rust 层全部 crate 不联网、不调系统 API；`tokio` 不进任何 crate。
- Scheduler 是唯一 AI 调度点；Track A 不进入 Scheduler、不调用 Provider、不等待 AI。
- 每个异步结果、Continuation、Edit Transaction 和 AI frame 都必须带 Generation；过期结果无副作用。
- 所有时间由宿主注入；Rust 不读时钟、不起线程、不设 timer。
- AI 关闭、Provider 失败、断网或 Full Access 不可用时，L1 仍完整可用。
- `SpeechProvider` 只描述识别文本接入，不接收 PCM；模型实现和网络属于 Swift 宿主。
- 交流、文档、注释用中文；标识符、命令、提交类型用英文。

## Review Focus

- Partial/final/cancel 乱序：旧事件不得污染新 session；测试归 Task 2。
- 早到、晚到、重复 timer：不得产生重复 request；测试归 Task 3。
- Provider result 与新输入竞争：stale result 不得更新状态、文档、学习或创建新 request；测试归 Task 4。
- Track A 与 AI 并存：按键处理不得产生 AI request 或被 Scheduler 阻塞；测试归 Task 3。
- 恶意/超长文本和 Provider 超载：状态机须有界并返回结构化错误；测试归 Task 5。

---

### Task 1: 建立 `ai` crate 与公共类型

**Files:**
- Modify: `Cargo.toml`
- Create: `crates/ai/Cargo.toml`
- Create: `crates/ai/src/lib.rs`
- Create: `crates/ai/src/types.rs`
- Create: `crates/ai/src/error.rs`
- Test: `crates/ai/src/types.rs` 或 `crates/ai/tests/types.rs`

**Interfaces:**
- Produces `Generation = u64`、`SessionId = u64`、`Sequence = u64`、`RequestId = u64` 新类型；`Source::{Keyboard, Voice, Clipboard}`；`VoicePhase::{Started, Partial, Committed, Final, Cancelled, Failed}`；`Intent`；`VoiceEvent`；`Track::{B, C}`；`ProviderKind`；`ProviderRequest`；`ProviderResult`；`PrivacyContext`；结构化 `AiError`。
- `VoiceEvent` 必须包含 `session_id`、`sequence`、`phase`、`text: Option<String>`、`now_ms: u64`；错误阶段使用结构化 code，不把无输出当成功。

- [ ] **Step 1: Write failing type/validation tests**：测试有效事件、缺失文本的非法阶段、session/sequence 标识、Provider request/result 的 generation 和 request_id 保持不变。
- [ ] **Step 2: Run `cargo test -p ai`**；预期因 crate/类型不存在而失败。
- [ ] **Step 3: 实现类型与错误定义**：所有状态数据拥有必要文本；不暴露 Apple 类型、PCM、时钟或线程句柄；在 workspace 中只加入 `thiserror`。
- [ ] **Step 4: Run `cargo test -p ai`**；预期 PASS。
- [ ] **Step 5: Commit**：`feat: add ai domain types`

### Task 2: 实现 Voice session 与 Generation 状态转换

**Files:**
- Create: `crates/ai/src/session.rs`
- Modify: `crates/ai/src/lib.rs`
- Test: `crates/ai/tests/session.rs`

**Interfaces:**
- Produces `SessionState` 和 `SessionState::apply_voice(event: VoiceEvent) -> Result<SessionOutput, AiError>`。
- `SessionOutput` 至少区分 `Noop`、`PreviewChanged`、`FinalReady`、`Cancelled`、`Failed`，并携带当前 generation。
- `final` 每个 session 最多一次；`partial` 可替换；`committed` 只能推进稳定前缀；`cancelled` 立即使当前 generation 失效。

- [ ] **Step 1: 写测试**：partial 替换、committed 合并、final 一次性结束、duplicate/out-of-order sequence、未知 session、cancel 后旧事件无副作用。
- [ ] **Step 2: 运行 session 测试并确认失败**。
- [ ] **Step 3: 实现显式 session 状态、sequence 校验和 Generation 推进**；不得在失败事件中保留可提交的旧 final。
- [ ] **Step 4: 运行 `cargo test -p ai --test session`**；预期 PASS。
- [ ] **Step 5: Commit**：`feat: add voice session generation state`

### Task 3: 实现 Scheduler、时间注入和 Track 路由

**Files:**
- Create: `crates/ai/src/scheduler.rs`
- Create: `crates/ai/src/route.rs`
- Modify: `crates/ai/src/lib.rs`
- Test: `crates/ai/tests/scheduler.rs`

**Interfaces:**
- Produces `Scheduler::new(config) -> Scheduler`、`Scheduler::dispatch(intent: Intent) -> Vec<SchedulerEffect>`、`Scheduler::timer_fired(generation: Generation, now_ms: u64) -> Vec<SchedulerEffect>`。
- `SchedulerEffect` 至少包括 `WakeAt { generation, deadline_ms }`、`ProviderRequest(ProviderRequest)`、`Preview`、`FinalReady`、`Cancel`、`Noop`。
- 配置固定初始窗口：语音轻量处理 50–100ms、committed 合并 100–150ms、Track B 50–150ms、Track C 200–500ms；同一 generation 最多一个可替换 Track B request，Track C 有明确并发上限。

- [ ] **Step 1: 写测试**：Track A 永不创建 AI request；partial debounce/合并；早到/晚到/重复 timer；显式 Intent 才能创建 Track C；Track B request 被新 generation 替换。
- [ ] **Step 2: 运行 `cargo test -p ai --test scheduler` 并确认失败**。
- [ ] **Step 3: 实现纯状态机**：只比较注入的 `now_ms`；不调用时间 API；逻辑取消使旧 request 失效；不启动线程、future 或 timer。
- [ ] **Step 4: 运行测试并用 `cargo clippy -p ai -- -D warnings` 验证**。
- [ ] **Step 5: Commit**：`feat: add host-driven ai scheduler`

### Task 4: 实现 Provider 接缝、stale 结果与 Continuation

**Files:**
- Create: `crates/ai/src/provider.rs`
- Create: `crates/ai/src/continuation.rs`
- Modify: `crates/ai/src/scheduler.rs`
- Test: `crates/ai/tests/provider.rs`

**Interfaces:**
- Produces `AiRuntime::deliver(result: ProviderResult) -> Result<Vec<SchedulerEffect>, AiError>`；只接受 request 存在、generation 匹配、provider kind 匹配且未取消的结果。
- Produces `Continuation { generation, text, source, visible }`，其生命周期独立于候选列表。
- `LanguageModelProvider` 和 `SpeechProvider` 只定义结构化能力/结果接缝；第一版使用 `MockProvider`，不得引入 async trait 或网络。

- [ ] **Step 1: 写测试**：旧/重复/未知 request 返回 stale/not-found；Provider 错误保留原始 final；Continuation 不进入候选结果；generation 匹配结果才更新可见状态。
- [ ] **Step 2: 运行 provider 测试并确认失败**。
- [ ] **Step 3: 实现 request registry、逻辑取消、result 校验、mock provider 和 continuation 输出**。
- [ ] **Step 4: 运行 `cargo test -p ai --test provider`**；预期 PASS。
- [ ] **Step 5: Commit**：`feat: validate ai provider generations`

### Task 5: 实现隐私路由、Edit Transaction 与属性测试

**Files:**
- Create: `crates/ai/src/privacy.rs`
- Create: `crates/ai/src/transaction.rs`
- Create: `crates/ai/tests/properties.rs`
- Modify: `crates/ai/Cargo.toml`

**Interfaces:**
- Produces `PrivacyPolicy::route(context: PrivacyContext, intent: &Intent) -> RouteDecision`；密码框/安全输入禁止云端，显式云端操作必须先得到脱敏文本。
- Produces `EditTransaction::{Pending, Applied, Cancelled, Rejected, Stale}` 与 `EditTransaction::apply(result, current_generation, target) -> Result<AppliedEdit, AiError>`；只允许本输入法最近产生的已记录范围。
- 使用 workspace `proptest` 生成 partial/final/cancel/timer/deliver 序列。

- [ ] **Step 1: 写测试**：安全输入拒绝 cloud；普通失败降级 local/L1；generation、session、cursor/range 任一不匹配均原子拒绝；每事务最多应用一次；属性不变量为 stale 无副作用、cancel 后无永久提交、final 最多一次。
- [ ] **Step 2: 运行测试并确认失败**。
- [ ] **Step 3: 实现隐私决策、脱敏边界和事务状态机**；禁止整篇宿主文档 diff；Rust 不保存完整云端响应。
- [ ] **Step 4: 运行 `cargo test -p ai`、`cargo clippy -p ai -- -D warnings`、`cargo test --workspace`**。
- [ ] **Step 5: Commit**：`test: verify ai state invariants`

### Task 6: 公共导出、文档与质量门

**Files:**
- Modify: `crates/ai/src/lib.rs`
- Modify: `README.md` 或 `crates/ai/README.md`
- Test: `crates/ai/tests/public_api.rs`

- [ ] **Step 1: 写 public API smoke test**：只能从 crate 根导入宿主需要的类型，内部模块不成为 ABI/宿主依赖。
- [ ] **Step 2: 收紧 exports、模块文档和 feature 配置**；不暴露实现细节。
- [ ] **Step 3: 运行 `cargo fmt --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`**。
- [ ] **Step 4: Commit**：`docs: publish ai public API`

## Execution Notes

`ffi` 计划必须依赖 Task 6 的稳定类型和 frame 语义；macOS Host 计划必须依赖 `ai` 与 `ffi` 的已冻结 API。实现时不得把语音旁路接入 `engine`。
