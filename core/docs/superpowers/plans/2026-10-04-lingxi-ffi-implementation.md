# Lingxi FFI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为 Rust 核心建立唯一、粗粒度、可验证的 C ABI，使 Swift 宿主能够驱动 L1 Engine、提交语音文本事件并安全回送 Provider 结果。

**Architecture:** 新增 `lingxi-ffi` crate，内部持有宿主状态并把 Rust `Engine`/`lingxi-ai` 输出复制成调用期有效的 ABI frame。所有入口串行调用、固定宽度布局、显式 size/tag、UTF-8 验证和 panic containment；ABI 不接收音频、不联网、不暴露 Rust 引用或 Apple 类型。

**Tech Stack:** Rust 1.96、edition 2024、C ABI、cbindgen（仅生成头文件，不作为运行时依赖）、`thiserror`；只允许 `lingxi-engine`、已审定的 `lingxi-ai` 和 workspace 既有依赖。

**Spec:** `docs/superpowers/specs/2026-10-04-lingxi-ffi-design.md`

## Global Constraints

- `lingxi-ffi` 是唯一 C ABI 边界；粗粒度 process/deliver，不导出 Rust 内部对象。
- Rust 不认识任何 Apple 类型；宿主更换为 iOS 或 CLI 时 Rust 一行不改。
- Rust 层不联网、不调系统 API、不读时钟、不起线程、不设 timer。
- `lx_frame` 仅在下一次同一 handle 调用前有效；宿主跨调用保存必须复制字节。
- `NULL + nonzero len`、非法 UTF-8、尺寸不匹配、未知 tag、整数溢出都返回结构化错误，不 panic、不部分修改状态。
- FFI 所有 `unsafe` 仅限本 crate 的 ABI 入口和必要布局转换；Rust panic 不得穿过 C ABI。
- 交流、文档、注释用中文；标识符、命令、提交类型用英文。

## Review Focus

- Frame 借用生命周期：Swift 保存后 Rust 下一次调用不得改变已复制数据；测试归 Task 3。
- 非法指针/长度/size：必须在状态改变前拒绝；测试归 Task 2。
- destroy 与迟到 deliver：释放后不得访问状态或产生副作用；测试归 Task 4。
- ABI 布局变化：固定宽度、显式版本和 cbindgen 头文件必须可审计；测试归 Task 1/5。
- Engine/AI 错误隔离：FFI 错误不能让 L1 处理 panic 或污染下一帧；测试归 Task 4。

---

### Task 1: 建立 crate、ABI 版本和 cbindgen 配置

**Files:**
- Modify: `Cargo.toml`
- Create: `crates/lingxi-ffi/Cargo.toml`
- Create: `crates/lingxi-ffi/src/lib.rs`
- Create: `crates/lingxi-ffi/src/abi.rs`
- Create: `crates/lingxi-ffi/cbindgen.toml`
- Test: `crates/lingxi-ffi/tests/layout.rs`

**Interfaces:**
- Produces `#[repr(C)]` types：`lx_bytes`、`lx_event_header`、`lx_error_info`、`lx_frame`、`lx_frame_item`、`lx_provider_request`、`lx_provider_result`；所有公开整数使用 `u32/u64/size_t` 对应固定 Rust 类型。
- Produces ABI version constants and `lx_status::{OK, INVALID_ARGUMENT, INVALID_UTF8, INVALID_EVENT, STALE_RESULT, NOT_FOUND, BACKPRESSURE, TRANSACTION_REJECTED, INTERNAL}` as C-compatible values。

- [ ] **Step 1: 写 layout test**：断言 `repr(C)` size/alignment、version constants、空 `lx_bytes` 合法；断言不出现 Rust `bool`/`long` 字段。
- [ ] **Step 2: 运行 `cargo test -p lingxi-ffi --test layout`**；预期失败。
- [ ] **Step 3: 实现 ABI data-only types 和 cbindgen 配置**；为每个 struct 写 size/version 注释，冻结字段顺序；不在此任务实现 host 状态。
- [ ] **Step 4: 运行 layout test 和 `cbindgen --config crates/lingxi-ffi/cbindgen.toml --crate lingxi-ffi --output /tmp/lingxi-ffi.h`**；预期 PASS 并生成稳定头文件。
- [ ] **Step 5: Commit**：`feat: define lingxi ffi abi types`

### Task 2: 实现安全 bytes/event 解码

**Files:**
- Create: `crates/lingxi-ffi/src/decode.rs`
- Modify: `crates/lingxi-ffi/src/abi.rs`
- Test: `crates/lingxi-ffi/tests/decode.rs`

**Interfaces:**
- Produces `decode_bytes(raw: lx_bytes) -> Result<&[u8], FfiError>`（在入口短生命周期内使用）和 `decode_event(raw: *const lx_event_header) -> Result<DecodedEvent, FfiError>`。
- `DecodedEvent` 至少覆盖 KEY、VOICE、TIMER_FIRED、CLIPBOARD、CANCEL；VOICE 映射 `session_id`、`sequence`、phase、confidence、audio metadata、text/error bytes。

- [ ] **Step 1: 写失败测试**：`NULL + 0`、`NULL + nonzero`、非法 UTF-8、size 小于 header、未知 kind、超长/溢出 size、VOICE 阶段和 text 约束。
- [ ] **Step 2: 运行 decode 测试并确认失败**。
- [ ] **Step 3: 实现 checked pointer/length arithmetic 和 UTF-8 decode**；所有校验先于状态借用，禁止 `slice::from_raw_parts` 接受未经验证的指针。
- [ ] **Step 4: 运行 `cargo test -p lingxi-ffi --test decode` 和 clippy**。
- [ ] **Step 5: Commit**：`feat: validate lingxi ffi events`

### Task 3: 实现 frame/request 快照和所有权

**Files:**
- Create: `crates/lingxi-ffi/src/frame.rs`
- Modify: `crates/lingxi-ffi/src/lib.rs`
- Test: `crates/lingxi-ffi/tests/frame.rs`

**Interfaces:**
- Produces `FrameStore::publish(engine_frame, ai_effects) -> lx_frame` 和 `FrameStore::clear()`；返回指针只指向 store 内存，下一次 publish 可失效旧 ABI frame。
- `lx_frame_item` 必须表达 source/flags/id/text/score；`STATIC`、`USER`、`OWNED` 语义与公开 Engine `TextRef` 映射一致；第一版不暴露 mmap 基址。
- Provider request/result 快照携带 `request_id`、`generation`、track、provider kind、payload bytes。

- [ ] **Step 1: 写测试**：frame text 在下一次 publish 前有效；宿主复制 bytes 后跨调用稳定；item source 不伪装；request payload 生命周期和 `item_count` 一致。
- [ ] **Step 2: 运行 frame 测试并确认失败**。
- [ ] **Step 3: 实现拥有型 scratch store 和调用期 frame view**；不得把 `Vec`/`String`/Rust 引用直接暴露到 C；所有长度转换 checked。
- [ ] **Step 4: 运行 `cargo test -p lingxi-ffi --test frame` 和 Miri/ASan 可行的布局检查**。
- [ ] **Step 5: Commit**：`feat: publish owned ffi frame snapshots`

### Task 4: 实现 host lifecycle/process/deliver/persist/maintain

**Files:**
- Create: `crates/lingxi-ffi/src/host.rs`
- Modify: `crates/lingxi-ffi/src/lib.rs`
- Test: `crates/lingxi-ffi/tests/host.rs`

**Interfaces:**
- Exports exact C entry points：`lx_host_create`、`lx_host_process`、`lx_host_deliver`、`lx_host_persist`、`lx_host_maintain`、`lx_host_destroy`。
- `lx_host` 为 opaque handle；创建/调用/销毁必须同一串行上下文；`process` 驱动 Engine 与 `lingxi-ai`，`deliver` 只接收当前 request/generation。
- `lx_host_process` 和 `lx_host_deliver` 返回 status 并通过 out frame 发布快照；失败不应部分更新业务状态。

- [ ] **Step 1: 写集成测试**：create/process/destroy；KEY 仍得到 L1 frame；VOICE 事件进入 AI；persist/maintain；旧/重复/未知/取消 deliver 返回对应错误且状态不变。
- [ ] **Step 2: 运行 host 测试并确认失败**。
- [ ] **Step 3: 实现 opaque handle、串行状态、Engine/AI 组合和 request registry**；`now_ms` 只从事件/maintain 参数进入；deliver 先验证再应用。
- [ ] **Step 4: 运行 `cargo test -p lingxi-ffi --test host` 和 workspace 回归**。
- [ ] **Step 5: Commit**：`feat: connect lingxi host ffi lifecycle`

### Task 5: panic containment、头文件和 ABI 质量门

**Files:**
- Modify: `crates/lingxi-ffi/src/lib.rs`
- Modify: `crates/lingxi-ffi/cbindgen.toml`
- Create: `crates/lingxi-ffi/tests/panic.rs`
- Create: `crates/lingxi-ffi/include/lingxi_ffi.h`
- Modify: `Makefile` 或 `.github/workflows/ci.yml`

- [ ] **Step 1: 写 panic containment test**：受控内部 panic 不跨 ABI，返回 `INTERNAL`；destroy 后再次调用返回错误而不崩溃。
- [ ] **Step 2: 实现统一 `catch_unwind` wrapper**：每个 `extern "C"` 入口通过同一 wrapper；错误 frame 不泄露敏感 detail。
- [ ] **Step 3: 生成并提交审计头文件**：cbindgen 输出与 committed header 一致，包含 ABI version 和 ownership comments。
- [ ] **Step 4: 运行 `cargo fmt --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`、header generation diff check**。
- [ ] **Step 5: Commit**：`test: harden lingxi ffi boundary`

## Execution Notes

先完成已冻结的 `lingxi-ai` public API，再执行本计划；不得在 FFI 中添加独立 Scheduler、网络或音频通道。macOS Host 只能依赖此计划最后生成的 ABI header 和 frame ownership 规则。
