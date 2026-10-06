# Lingxi macOS Track A 宿主实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为 Lingxi 交付一个完全离线、可日常使用、像素级复刻系统「简体拼音」候选窗与内联 preedit 的 macOS Track A 输入法宿主（Input Method Kit + Rust FFI）。证明「脱离 AI 仍是完整可用的本地输入法」（`CLAUDE.md` §1 铁律）。

**Architecture:** Rust `core/crates/ffi`（`staticlib` + cbindgen）← C ABI → Swift `apple/macos`（IMK 宿主）。Rust 层：纯平台无关，单线程，拥有合成、候选、学习状态；Swift 层：管理 IMK/AppKit 生命周期、事件归一化、文本提交、候选窗视觉。唯一 C ABI 边界：粗粒度 process/persist/maintain；Track A 不含 deliver / Provider / AI。

**Tech Stack:** Rust 1.96 stable（`core/rust-toolchain.toml`）；Swift 6 严格并发；Xcode 27；macOS 26+；AppKit / Core Text / Core Graphics / IMKit；cbindgen（头文件生成）；Swift Package + `.xcodeproj`（无 CocoaPods/Carthage）。

**Spec:** `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md`

**FFI 基础:** `docs/superpowers/specs/2026-10-04-ffi-design.md`（架构与 ABI 框架）；Track A 差异：函数集只含 `create/process/persist/maintain/destroy`，事件集只含 §3.3 九事件，不含 `deliver`。

---

## Global Constraints

- **§14 冻结门禁已关闭（2026-10-06）**：事件 tag 数值、Frame 完整布局、版本字段、config 字段、callbacks 去留、错误 code 表、cbindgen CI 流程、Reset/Escape 语义、窗口语义——已在 spec §14「冻结决议记录」逐项决议；实现阶段一律按冻结记录取值，**不得自行发明数值**。
- **ABI 数值已冻结**：`TODO` / `0xDEAD` 等占位 tag 绝不进入可构建代码；所有数值直接取自 spec §14「冻结决议记录」。
- **单仓库文件落点**：Rust 在 `core/crates/ffi/`（`core/CLAUDE.md`）；Swift 在 `apple/macos/`（monorepo-unification-design §2）；平台宿主不成为 Cargo workspace member；文档在 `docs/superpowers/{specs,plans}/`。
- **Rust 层零平台依赖**：`ffi` crate 内不调用 Apple API、不联网、不读时钟、不起线程、不设 timer；`core/CLAUDE.md` §6 硬约束。`unsafe` 只允许在 `format` 和 `ffi`；其余 `#![forbid(unsafe_code)]`。
- **Swift 严格并发**：`ClientSession` 与 `RustHostBridge` 调用共享同一串行执行上下文——**已固定为专用串行 `DispatchQueue`（决策 D1，2026-10-06 Task 3 落地）**，见 `Sources/HostSupport/HostExecutionContext.swift`；严格标注隔离域，不用 `@unchecked Sendable` 掩饰竞态。
- **UIｏnly AppKit**：候选窗与 preedit 用 AppKit / Core Text / Core Graphics 自绘；不引 SwiftUI 进输入同步路径；第三方 UI 依赖数量为零。
- **Cargo 串行执行**：所有 `cargo` 命令经 `/tmp/lingxi-cargo-guard.sh`（共同排他锁 `/tmp/lingxi-cargo.lock`），仅在真实编译阶段检查 `(free + inactive + speculative) × page_size ≥ 4 GiB`；已编译宿主的运行测试不需要。
- **交流语言**：交流、文档、注释用中文；标识符、类型名、命令、提交类型用英文。
- **无死代码**：`CLAUDE.md` 明确要求不留未解释的死代码；Task 7 统一清理。
- **许可红线**：参考项目（qingjian GPL-3、tasty-imitation-keyboard BSD-3、KeyboardKit 闭源）只可借鉴模式与视觉参数，**绝不复制、依赖或引用其源码**（spec §13）。
- **视觉基准先行**：Task 5（macOS 简体拼音基准截图采集）必须在 Task 6 像素级比对之前完成；采集前不得声称像素级一致。

---

## Review Focus

- **冻结门禁完整性**：§14 全部 9 项已决议并写入 spec §14「冻结决议记录」（Task 0 已关闭）。
- **ABI 布局稳定性**：固定宽度整数、显式 size/tag、无 `bool`/`long`/隐式布局；cbindgen 头文件与 committed header 一致（Task 2a/2e）。
- **Frame 借用生命周期**：宿主复制 bytes 前 Rust 下一次调用不得使旧帧失效；Swift 侧 `FrameSnapshot` 深拷贝完整性（Task 2c/4）。
- **panic containment**：每个 `extern "C"` 入口经统一 `catch_unwind` wrapper；受控 panic 返回 `INTERNAL`，不穿过 C ABI（Task 2e）。
- **L1 parity**：FFI `process` 在无 AI / 无 Provider 时与直接调 `Engine` 的黄金结果逐字节一致（Task 2d）。
- **串行执行上下文不变性**：`RustHostBridge` 与 `ClientSession` 的全部调用是否在同一 `DispatchQueue.serial` 上；有无线程越界（Task 4）。
- **commit/preedit 顺序**：先处理 `commit`（写入目标应用），再按 `Pending`/`Raw` 重设 marked text；`Committed` 段严禁进 `setMarkedText`（Task 4）。
- **消费判定正确性（Task 4）**：`InputController` **仅当 Rust status 为 OK 且返回 frame 确实体现状态变化**（组成 / 候选 / 高亮 / 上屏任一改变）时才消费 `NSEvent`；边界 no-op（`Select`/`MoveSelection`/`MovePage` 越界，Rust 返回 OK 但状态不变）与无组成（数字 / `-` / `=` 未产生组成）一律交还目标应用（spec §6.3 / Task 3 归一化 + Task 4 消费判定）。
- **桥接创建失败可见（Task 4）**：`RustHostBridge` 创建失败必须**保留 structured error**（错误码 / 文案）并在宿主侧显示「词库不可用」；**禁止 `try?` 静默吞错**——错误不得只塌成 `nil` 或空 frame 而被无视。
- **停用不隐式上屏**：`deactivateServer` 发 `Reset` → 忽略 frame → 清 marked text → 隐藏面板 → `persist`；绝不把 pending preedit 当 commit（Task 3）。
- **安全输入隔离**：`IsSecureEventInputEnabled` 时关闭学习并强制断网（Task 4）。
- **视觉截图采集时机**：Task 5 必须在真实 macOS 26 环境，采集系统「简体拼音」同组状态截图；每帧记录 display scale / appearance / 目标应用 / 输入内容（spec §11.3）。

---

## Task 0: §14 公开 API 冻结门禁（用户决策，阻塞全部后续任务）

> ✅ **状态：已关闭（2026-10-06）**。全部 9 项已由用户逐项决议，冻结记录写入 `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §14「冻结决议记录」。本任务无代码实现。

**Files:**
- Modify: `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md`（§14「冻结决议记录」小节，**已写入**，逐项数值与裁决）
- Create: `core/crates/ffi/include/lingxi_track_a.h`（冻结后由 cbindgen 生成；本任务只写决议文字，不写头文件代码）

**已决议的 9 项（spec §14，2026-10-06 冻结）：**

1. **事件 tag 全表**：`LX_EV_CHAR`、`LX_EV_BACKSPACE`、`LX_EV_SPACE`、`LX_EV_ENTER`、`LX_EV_SELECT`、`LX_EV_MOVE_SELECTION`、`LX_EV_MOVE_PAGE`、`LX_EV_ESCAPE`、`LX_EV_RESET` 的 `u32` 数值常量。
2. **Frame / candidate / preedit 完整布局**：每个 `#[repr(C)]` struct 的字段顺序、宽度、对齐；`key_span` 类型（`u8` / `u16`）；`source` enum 数值（**`Static=0`, `Owned=1`，无 `User`**）；`kind` enum 数值（`Committed=0`, `Pending=1`, `Raw=2`；`Sentence=0`, `Word=1`, `Char=2`, `Raw=3`, `Completion=4`）。
3. **版本字段与 ABI 兼容策略**：`version` 字段语义（`u32` 单调递增？major.minor packed？）；`size` 不匹配时的接受/拒绝规则（严格匹配 vs 向下兼容旧 size）。
4. **config 字段**：`lx_host_config` 字段列表（词典路径、学习目录、分页页大小、初始 scheme）；确认 Track A 不含 Provider/AI 字段。
5. **`callbacks` 参数去留**：第一版 `lx_host_create` 的 `callbacks` 参数是否保留（保留空 struct，还是直接删除）。
6. **错误 code 表**：§3.7 各 `lx_status` 值与 `stage` 的完整数值映射（`OK=0`, `INVALID_ARGUMENT=1`, …）。
7. **cbindgen 生成流程**：头文件生成命令、头文件路径（`core/crates/ffi/include/lingxi_track_a.h`）、CI diff-check 方式（`git diff --exit-code`）。
8. **Reset / Escape 记忆语义确认**：`Escape` → `Engine::handle(KeyEvent::Escape)`（清未完成组合、**保留 `last_commit`**）；`Reset` → `Engine::reset()`（清合成 + 清记忆）。**不新增** `KeyEvent::Reset`——`Reset` 在 FFI 层路由到 `engine.reset()`。
9. **`MoveSelection` / `MovePage` 窗口语义**：分页与高亮状态**由 FFI `LxHostInner` 拥有**，通过 `Engine::candidates(offset, limit)` 取窗口；`Space`/`Select` 保持绝对下标语义；`MoveSelection`/`MovePage` **在 FFI 层处理**，**不新增** `Engine::KeyEvent` 变体；越界 / `delta=0` 返回 `OK` 且状态不变。

**Contract:** `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §14「冻结决议记录」已包含全部 9 项明确数值与裁决；凡有数值的字段已记录类型、size / align / offset。

**Verify:** 阅读 §14 冻结决议记录，逐项确认 9 项全部有值（**已完成 2026-10-06**）。

- [x] **Step 1: 与用户逐项讨论并决议**——9 项全部决议（方案 A）。
- [x] **Step 2: 在 §14 末尾写入「冻结决议记录」**（含数值、布局表、兼容性裁决）。
- [x] **Step 3: Commit** `docs: freeze Track A ABI decisions`

---

## Task 1: Engine 导航原语核验（**不新增 `KeyEvent` 变体**）

> 依赖：Task 0 已关闭（§14 第 8、9 项决议：FFI 拥有分页/高亮；不新增 `KeyEvent::Reset` / `KeyEvent::MoveSelection` / `KeyEvent::MovePage`）。

**Files:**
- Verify/Test: `core/crates/engine/src/engine.rs`（现有 `Engine::candidates(offset, limit)`、`Engine::handle(KeyEvent::Escape)`、`Engine::reset()`）
- Test（可选）: `core/crates/engine/tests/navigation_boundaries.rs`（仅当缺回归测试时新增）

**裁定（来自 spec §14 冻结决议记录）：**
- 窗口与高亮状态**由 FFI `LxHostInner` 拥有**；分页经 `Engine::candidates(offset, limit)` 取窗口，**不在 Engine 内新增分页/高亮状态**。
- `Space` / `Select` 保持引擎现有**绝对候选下标**语义（不可相对化，否则破坏 L1 parity）。
- `MoveSelection` / `MovePage` **由 FFI 解释**并夹在边界；`delta = 0` / 越界返回 `OK` 且状态不变。
- `Escape` → `Engine::handle(KeyEvent::Escape)`（保留 `last_commit`）；`Reset` → `Engine::reset()`（清合成 + 清 `last_commit`）。**不新增** `KeyEvent::Reset`。

**Steps:**

- [ ] **Step 1: 核验现有 API**——确认 `Engine::candidates(offset, limit)` 返回按**绝对下标**索引的候选窗口；确认 `KeyEvent::Escape` 与 `Engine::reset()` 的记忆语义与 §14 逐值一致；记录签名与行为。
- [ ] **Step 2: 补边界回归测试**（仅当缺失）——`candidates(offset, limit)` 的 offset/limit 越界藱制；`Escape` 保留 `last_commit`；`reset()` 清 `last_commit`。运行 `bash /tmp/lingxi-cargo-guard.sh cargo test -p engine`。
- [ ] **Step 3: Commit**——若仅核验无代码改动则**不产生提交**，把核验结论记入本任务；若补了回归测试则 `test(engine): verify navigation primitives for track-a window semantics`。

---

## Task 2a: ffi crate 建立、ABI 类型与 cbindgen

> 依赖：Task 0（全部冻结数值，spec §14）；Task 1（引擎导航原语核验完成）。

**Files:**
- Modify: `core/Cargo.toml`（workspace members 加 `crates/ffi`）
- Create: `core/crates/ffi/Cargo.toml`
- Create: `core/crates/ffi/src/lib.rs`
- Create: `core/crates/ffi/src/abi.rs`（所有 `#[repr(C)]` 类型 + 常量）
- Create: `core/crates/ffi/cbindgen.toml`
- Create: `core/crates/ffi/include/lingxi_track_a.h`（cbindgen 生成后提交）
- Test: `core/crates/ffi/tests/layout.rs`

**Interfaces（数值已冻结，取自 spec §14「冻结决议记录」）:**
```rust
// abi.rs — 所有公开类型使用固定宽度整数
pub const LX_ABI_VERSION: u32 = 1;
pub const LX_EV_NONE: u32          = 0;
pub const LX_EV_CHAR: u32          = 1;
pub const LX_EV_BACKSPACE: u32     = 2;
pub const LX_EV_SPACE: u32         = 3;
pub const LX_EV_ENTER: u32         = 4;
pub const LX_EV_SELECT: u32        = 5;
pub const LX_EV_MOVE_SELECTION: u32 = 6;
pub const LX_EV_MOVE_PAGE: u32     = 7;
pub const LX_EV_ESCAPE: u32        = 8;
pub const LX_EV_RESET: u32         = 9;

#[repr(u32)]
pub enum LxStatus {
    Ok = 0, InvalidArgument = 1, InvalidUtf8 = 2, InvalidEvent = 3,
    StaleResult = 4, NotFound = 5, Backpressure = 6,
    TransactionRejected = 7, Internal = 8,
}

#[repr(C)]
pub struct LxBytes { pub ptr: *const u8, pub len: u32, pub _pad: u32 }  // size 16, align 8

#[repr(C)]
pub struct LxEvent {           // size 40, align 8
    pub size: u32,             // sizeof(LxEvent)
    pub version: u32,          // LX_ABI_VERSION = 1
    pub kind: u32,             // LX_EV_* tag
    pub flags: u32,            // 0（Track A 未用；严格校验已知位）
    pub now_ms: u64,           // 宿主注入单调时间
    pub arg0: u64,             // kind 相关（CHAR: 字符；SELECT: 绝对下标）
    pub arg1: u64,             // kind 相关（MOVE_SELECTION/MOVE_PAGE: 有符号增量）
}

// --- Frame types（spec §14 冻结布局）---
#[repr(C)]
pub struct LxPreedit {         // size 24, align 8
    pub text: LxBytes,         // 16
    pub kind: u32,             // Committed=0, Pending=1, Raw=2
    pub _pad: u32,
}

#[repr(C)]
pub struct LxCandidate {       // size 32, align 8
    pub text: LxBytes,         // 16
    pub key_span: u32,         // 该候选覆盖的剩余键数
    pub kind: u32,             // Sentence=0, Word=1, Char=2, Raw=3, Completion=4
    pub source: u32,           // Static=0, Owned=1（无 User）
    pub _pad: u32,
}

#[repr(C)]
pub struct LxFrame {           // size 112, align 8
    pub size: u32, pub version: u32,
    pub generation: u64, pub session_id: u64,
    pub preedit_ptr: *const LxPreedit, pub preedit_count: u32, pub has_more: u32,
    pub candidates_ptr: *const LxCandidate, pub candidate_count: u32,
    pub window_start: u32, pub highlight: u32,
    pub truncated: u32,
    pub commit: LxBytes,
    pub persist_hint: u32,
    pub error_stage: u32, pub error_code: u32, pub error_flags: u32,
    pub error_detail: LxBytes,
}

// config：dict_path/learn_dir 为绝对 UTF-8 非 NUL lx_bytes；
// learn_dir 为空（len==0）→ 无 learner；page_size 默认 9（1..64）；scheme 0=quanpin/1=xiaohe
#[repr(C)]
pub struct LxHostConfig {
    pub size: u32, pub version: u32,
    pub dict_path: LxBytes, pub learn_dir: LxBytes,
    pub page_size: u32, pub scheme: u32,
}
```

**Steps:**

- [ ] **Step 1: 写 layout 测试**——断言每个 `#[repr(C)]` struct 的 `size_of` 与 `align_of` 符合冻结决议；断言不含 Rust `bool`/`long`；断言常量值与冻结表一致；断言 `LxBytes` 空指针 + 0 len 合法。
- [ ] **Step 2: 运行 `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --test layout`**——预期失败（crate 未建立）。
- [ ] **Step 3: 建立 crate 与所有 ABI 类型**——`cbindgen.toml` 指定语言 C、头文件路径、include guard、ownership 注释风格；所有字段顺序与冻结表一致；逐 struct 写 size/version 说明注释。
- [ ] **Step 4: 运行 layout 测试 PASS，并运行 `cbindgen --config crates/ffi/cbindgen.toml --crate ffi --output crates/ffi/include/lingxi_track_a.h`**——头文件生成且 diff 为空（CI diff-check 方式按冻结决议）。
- [ ] **Step 5: Commit** `feat(ffi): define track-a abi types and cbindgen config`

---

## Task 2b: 事件解码（Track A 九事件）

**Files:**
- Create: `core/crates/ffi/src/decode.rs`
- Modify: `core/crates/ffi/src/lib.rs`
- Test: `core/crates/ffi/tests/decode.rs`

**Interfaces:**
```rust
// decode.rs
pub enum DecodedEvent {
    Char    { ch: u8, now_ms: u64 },
    Backspace { now_ms: u64 },
    Space   { now_ms: u64 },
    Enter   { now_ms: u64 },
    Select  { index: u32, now_ms: u64 },
    MoveSelection { delta: i16, now_ms: u64 },
    MovePage { delta: i16, now_ms: u64 },
    Escape  { now_ms: u64 },
    Reset   { now_ms: u64 },
}

/// 校验指针非空、size 匹配、version 兼容、kind 已知，然后解码。
/// 所有校验先于状态借用；不接受 `ptr == NULL && len != 0`。
pub(crate) unsafe fn decode_event(
    raw: *const LxEvent,
) -> Result<DecodedEvent, FfiError>;
```

**Steps:**

- [ ] **Step 1: 写失败测试**——`NULL` 指针 → `INVALID_ARGUMENT`；size 小于 `sizeof(LxEvent)` → `INVALID_ARGUMENT`；未知 kind → `INVALID_EVENT`；`Char` ch 非可打印 ASCII（如 0x00）→ `INVALID_EVENT`（或 `INVALID_ARGUMENT`，按冻结决议）；`Select` index 溢出 u32 边界；`MoveSelection` delta=0（合法，不报错）；`now_ms` 的任意值均合法。
- [ ] **Step 2: 运行 `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --test decode`**——预期失败。
- [ ] **Step 3: 实现 checked pointer/length arithmetic**——`slice::from_raw_parts` 只在验证后调用；size 检查在 kind 分发之前；校验路径先于状态借用；禁止整数溢出（使用 `checked_add` / `checked_mul`）。
- [ ] **Step 4: 运行 `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --test decode` 和 `cargo clippy -p ffi -- -D warnings`**——全部通过。
- [ ] **Step 5: Commit** `feat(ffi): validate track-a abi events`

---

## Task 2c: Frame 快照所有权

**Files:**
- Create: `core/crates/ffi/src/frame.rs`
- Modify: `core/crates/ffi/src/lib.rs`
- Test: `core/crates/ffi/tests/frame.rs`

**Interfaces:**
```rust
// frame.rs
pub(crate) struct FrameStore {
    // 拥有所有文本 bytes（preedit text、candidate text、commit text、error detail）
    // 通过 LxFrame 向宿主提供只读 view。
    // 有效期：**同一 store 的下一次调用（publish 或 clear）使此前返回的全部指针失效**。
    scratch: Vec<u8>,
    preedit_segments: Vec<LxPreedit>,
    candidates: Vec<LxCandidate>,
    frame: LxFrame,
}

impl FrameStore {
    /// `resolve` 把 `TextRef` 解析为**拥有型** bytes（Task 2d 传入
    /// `|t| engine.resolve(t).as_bytes().to_vec()`）；`Static` 与 `Owned` 都经此解析。
    /// 之所以交出 `Vec<u8>`：`Engine::resolve<'a>(&'a self, &'a TextRef)` 把 self 与 text
    /// 生命期绑死，捕获 engine 的闭包无法满足 `Fn(&TextRef) -> &str` 所需的 HRTB。
    /// `generation` / `window_start` / `highlight` 为宿主展示层状态，逐次写入帧头。
    pub(crate) fn publish<R>(
        &mut self,
        engine_frame: &engine::Frame,  // Rust 内部 Frame 类型
        session_id: u64,
        generation: u64,
        window_start: u32,
        highlight: u32,
        resolve: R,
    ) -> *const LxFrame                 // 指向 self.frame，生命周期与 self 绑定
    where
        R: Fn(&TextRef) -> Vec<u8>;

    /// 返回复位后的**新**帧指针（不是 `()`）：`&mut self` 调用会使此前 publish 返回的
    /// 指针失效，返回新指针让调用方在同一有效期契约内观测复位状态。
    pub(crate) fn clear(&mut self) -> *const LxFrame; // 下一次 process 前调用
}
```

**Steps:**

- [ ] **Step 1: 写测试**
  - `publish` 后文本指针有效；`clear` 后 `count=0`；
  - 宿主把 `LxFrame.candidates_ptr[0].text` bytes 复制到独立 `Vec<u8>` 后跨 `clear` 调用仍可读；
  - `publish` 两次，第一次返回的指针在第二次后**不应再访问**（Miri 测试下不出现 UB）；
  - `candidate_count` 与 `preedit_count` 与 `engine_frame` 一致。
- [ ] **Step 2: 运行 `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --test frame`**——预期失败。
- [ ] **Step 3: 实现拥有型 scratch store**——所有文本先 `extend_from_slice` 到 `self.scratch`，再把偏移量回填为 `ptr`；不暴露 `Vec`/`String`/Rust 引用到 C；所有 `len` 转换 `checked_cast`；`commit` 为空时 `ptr=null, len=0`。
- [ ] **Step 4: 运行 `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --test frame` 并用 Miri 运行布局测试**（`cargo +nightly miri test -p ffi --test layout`，若环境支持）。
- [ ] **Step 5: Commit** `feat(ffi): owned frame snapshot store`

---

## Task 2d: 宿主生命周期 process / persist / maintain / destroy

**Files:**
- Create: `core/crates/ffi/src/host.rs`
- Modify: `core/crates/ffi/src/lib.rs`
- Test: `core/crates/ffi/tests/host.rs`

**Interfaces（C ABI 入口，导出为 `extern "C" #[no_mangle]`）:**
```c
/* lingxi_track_a.h — 由 cbindgen 生成，不手写 */
lx_status lx_host_create(const lx_host_config *config, lx_host **out_host);
lx_status lx_host_process(lx_host *host, const lx_event *event,
                           const lx_frame **out_frame);
lx_status lx_host_persist(lx_host *host);
lx_status lx_host_maintain(lx_host *host, uint64_t now_ms,
                            const lx_frame **out_frame);
void      lx_host_destroy(lx_host *host);
```

```rust
// host.rs — 内部 opaque handle
struct LxHostInner {
    engine:  engine::Engine,
    learner: learning::Learner,
    store:   FrameStore,
    session_id: u64,
    // 展示层状态：宿主持有并逐次传给 store.publish。
    generation:   u64,   // 每次 process 递增；写入帧头 generation
    window_start: u32,   // 导航窗口起点（MovePage/MoveSelection 更新）
    highlight:    u32,   // 当前高亮下标
}
// Box<LxHostInner> 以原始指针形式暴露为 lx_host
```

`lx_host_process` / `lx_host_maintain` 调 `store.publish(&engine_frame, session_id, self.generation,
self.window_start, self.highlight, |t| self.engine.resolve(t).as_bytes().to_vec())`；
`process(Reset)` 调 `store.clear()` 并**使用返回的新指针**作为 `*out_frame`（旧指针已失效）。

**Steps:**

- [ ] **Step 1: 写集成测试**
  - `create` → `process(Char('p'))` → `destroy`：frame 有候选，`commit == None`。
  - `process(Space)` 后有 commit（preedit 非空时）。
  - `process(Reset event)` 路由到 `engine.reset()` + `store.clear()`；返回空 frame。
  - `process(MoveSelection(+1))` 有候选时高亮下标递增。
  - `persist` 成功返回 OK；`maintain` 调用后 frame 有效。
  - `destroy` 后 `host` 指针成为无效悬挂指针（测试中不再调用，验证 drop 无 UB）。
  - `create` 时 `config.size` 不匹配 → `INVALID_ARGUMENT`，无 handle。
  - L1 parity 测试：对同一键序列分别调 FFI 和直接调 `Engine`，逐字节比较 candidates text。
- [ ] **Step 2: 运行 `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --test host`**——预期失败。
- [ ] **Step 3: 实现 opaque handle 与入口**
  - `lx_host_create`：校验 config → 构造 `Engine` + `Learner` → `Box::into_raw`。
  - `lx_host_process`：`&mut *host`（非 null 检验）→ `decode_event` → 分发到 `engine.handle(key_event)` 或 `engine.reset()`（Reset tag）→ `store.publish` → `*out_frame = ptr`。
  - `lx_host_persist`：`engine → learner.persist()`。
  - `lx_host_maintain`：`now_ms` 传入 → idle maintenance → `store.publish`（空合成时 frame 仍有效）。
  - `lx_host_destroy`：`Box::from_raw` → drop。
  - 所有入口：非法指针先拒绝，再修改状态；失败不部分更新。
- [ ] **Step 4: 运行 `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --test host` 和 `cargo test --workspace`**（整体回归）。
- [ ] **Step 5: Commit** `feat(ffi): track-a host lifecycle and process`

---

## Task 2e: Panic Containment、头文件与 CI 质量门

**Files:**
- Modify: `core/crates/ffi/src/lib.rs`（统一 `catch_unwind` wrapper）
- Create: `core/crates/ffi/tests/panic.rs`
- Modify: `core/crates/ffi/cbindgen.toml`（确认输出路径与所有权注释）
- Update: `core/crates/ffi/include/lingxi_track_a.h`（提交最终生成版本）
- Modify: `.github/workflows/ci.yml` 或 `core/Makefile`（cbindgen diff-check 步骤）

**Interfaces:**
```rust
// lib.rs — 每个 extern "C" 入口通过同一 wrapper
fn ffi_guard<F, R>(f: F, on_panic: R) -> R
where
    F: FnOnce() -> R + std::panic::UnwindSafe,
    R: Copy,
{
    std::panic::catch_unwind(f).unwrap_or(on_panic)
}

// 用法示例
#[no_mangle]
pub unsafe extern "C" fn lx_host_process(…) -> LxStatus {
    ffi_guard(|| { … actual_impl(…) }, LxStatus::Internal)
}
```

**Steps:**

- [ ] **Step 1: 写 panic containment 测试**——向 `host.rs` 注入一个条件 panic（`#[cfg(test)]` feature flag）；调用 `lx_host_process` → 返回 `LxStatus::Internal` 而不 abort；`destroy` 后再调用 `process` → 不崩溃（返回 `INVALID_ARGUMENT`，不 UB）。
- [ ] **Step 2: 在每个 `extern "C"` 入口包裹 `ffi_guard`**——error frame 的 `error_detail` 不暴露 panic message（避免敏感信息泄漏）。
- [ ] **Step 3: 运行 cbindgen，diff check**——`cargo run --bin cbindgen …` 输出与 committed `lingxi_track_a.h` 相同（`git diff --exit-code`）；在 CI 步骤中加入此 diff-check。
- [ ] **Step 4: 运行完整质量门**
  - `bash /tmp/lingxi-cargo-guard.sh cargo fmt --check`
  - `bash /tmp/lingxi-cargo-guard.sh cargo clippy --workspace --all-targets -- -D warnings`
  - `bash /tmp/lingxi-cargo-guard.sh cargo test --workspace`
  - cbindgen diff-check
  全部通过。
- [ ] **Step 5: Commit** `test(ffi): panic containment and abi quality gate`

---

## Task 3: apple/macos 宿主骨架

> 依赖：Task 2e 完成（`lingxi_track_a.h` 已提交，`staticlib` 可链接）。

**Files:**
- Create: `apple/macos/Package.swift`（**8 个 target** = spec §4 的 7 职责模块 + `HostSupport` 支撑 target）
- Create: `apple/macos/Sources/HostSupport/{HostExecutionContext,KeyModifiers,KeyStroke,SemanticEvent,SecureInputPolicy,SecureInputState}.swift`（平台无关值类型、执行上下文、安全输入策略）
- Create: `apple/macos/Sources/MacInputMethodApp/MacInputMethodApp.swift`
- Create: `apple/macos/Sources/MacInputMethodApp/Info.plist`
- Create: `apple/macos/Sources/InputMethodServer/InputMethodServer.swift`
- Create: `apple/macos/Sources/InputController/InputController.swift`
- Create: `apple/macos/Sources/ClientSession/ClientSession.swift`
- Create: `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift`
- Create: `apple/macos/Sources/RustHostBridge/{RustHostBridge,FrameSnapshot,HostConfig}.swift`（存根，Task 4 实现）
- Create: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`（存根，Task 4 实现）
- Create: `apple/macos/Tests/KeyEventNormalizerTests/KeyEventNormalizerTests.swift`
- Create: `apple/macos/Tests/ClientSessionTests/{ClientSessionTests,MockTextInput}.swift`
- Create: `apple/macos/Tests/HostSupportTests/HostSupportTests.swift`
- Note: Xcode 工程（`LingxiHost.xcodeproj`）在 Task 3 **不建立**——本任务 gate 是纯 SwiftPM（`swift build` / `swift test`）；app bundle / scheme / 签名在 Task 4–5 需要打包时补建。

**Interfaces:**

```swift
// KeyEventNormalizer.swift — 无状态，纯函数，可完整单测
enum SemanticEvent {
    case char(UInt8, nowMs: UInt64)
    case backspace(nowMs: UInt64)
    case space(nowMs: UInt64)
    case enter(nowMs: UInt64)
    case escape(nowMs: UInt64)
    case select(index: UInt32, nowMs: UInt64)
    case moveSelection(delta: Int16, nowMs: UInt64)
    case movePage(delta: Int16, nowMs: UInt64)
    case reset(nowMs: UInt64)
    case passthrough              // 宿主不消费，交还目标应用
}

enum KeyEventNormalizer {
    /// 将 NSEvent 归一化为语义事件。
    /// - hasComposition: 当前是否有未完成合成（影响数字键/导航键的分发）。
    /// - nowMs: 宿主注入单调时间（ms）。
    static func normalize(
        _ event: NSEvent,
        hasComposition: Bool,
        nowMs: UInt64
    ) -> SemanticEvent
}
```

```swift
// ClientSession.swift
/// 单 client 会话状态，必须在宿主串行队列上访问。
final class ClientSession {
    let sessionId: UInt64
    weak var client: (any IMKTextInput)?
    private(set) var generation: UInt64 = 0
    private(set) var isActive: Bool = false
    private(set) var markedTextRange: NSRange = .init(location: 0, length: 0)

    init(client: any IMKTextInput, sessionId: UInt64)

    /// 激活此会话；分配新 generation。
    func activate(client: any IMKTextInput)

    /// 停用：清 markedText、generation；不提交 preedit。
    func deactivate()

    /// 已提交或已清除 marked text 时更新 markedTextRange。
    func updateMarkedRange(_ range: NSRange)
}
```

```swift
// RustHostBridge.swift — 存根（Task 4 完整实现）
final class RustHostBridge {
    init(config: HostConfig) throws  // lx_host_create
    func process(_ event: SemanticEvent) -> FrameSnapshot?
    func persist() throws
    func maintain(nowMs: UInt64) -> FrameSnapshot?
    deinit  // lx_host_destroy
}

// FrameSnapshot.swift — lx_frame 的 Swift 深拷贝
struct FrameSnapshot {
    let generation: UInt64
    let sessionId: UInt64
    let preedit: [PreeditSegment]
    let candidates: [CandidateItem]
    let commit: String?
    let hasMore: Bool
    let truncated: Bool
    let persistHint: Bool
    let error: FrameError?
}
struct PreeditSegment { let text: String; let kind: PreeditKind }
enum PreeditKind { case committed, pending, raw }
struct CandidateItem {
    let text: String; let keySpan: Int
    let kind: CandidateKind; let source: CandidateSource
}
enum CandidateKind { case sentence, word, char, raw, completion }
enum CandidateSource { case `static`, owned }  // 无 user（spec §14 冻结）
struct FrameError { let stage: UInt32; let code: UInt32; let recoverable: Bool
    let userVisible: Bool; let detail: String }
```

```swift
// InputController.swift
final class InputController: IMKInputController {
    private let session: ClientSession
    private let bridge: RustHostBridge       // Task 4 接入
    private let panel: CandidatePanelController  // Task 4 接入
    private let hostQueue: DispatchQueue     // serial，与 bridge/session 共享

    override init!(server: IMKServer!, delegate: Any!, client: Any!)
    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool
    override func activateServer(_ sender: Any!)
    override func deactivateServer(_ sender: Any!)
}
```

```swift
// InputMethodServer.swift
final class InputMethodServer {
    private let server: IMKServer
    init()  // IMKServer(name:bundleIdentifier:) — 从 Info.plist 读 InputMethodServerName
}

// MacInputMethodApp.swift
@main
struct MacInputMethodApp: App {
    private let imServer = InputMethodServer()
    var body: some Scene { Settings {} }  // 无主窗口；IMK 驱动
}
```

**Info.plist 键（方向性；具体值按冻结决议与 input source 注册要求）:**
```xml
<key>InputMethodServerName</key>  <string>com.lingxi.inputmethod.TrackA</string>
<key>CFBundleIdentifier</key>     <string>com.lingxi.inputmethod.TrackA</string>
<key>LSMinimumSystemVersion</key> <string>26.0</string>
```

**Steps:**

- [x] **Step 1: 写 `KeyEventNormalizerTests`（修饰键矩阵）**
  - `Cmd+A` → `.passthrough`；`Ctrl+Space` → `.passthrough`；
  - `Option+Left` → `.passthrough`；`Fn+Backspace` → `.passthrough`；
  - `Shift+A` → `.passthrough`（Shift 参与的可打印字符全部交还）；
  - `Shift+Space` → `.passthrough`；
  - 无修饰 `a`（keyCode 0）→ `.char(0x61, nowMs:)`；
  - 无修饰 `Backspace`（keyCode 51）→ `.backspace`；
  - 无修饰 `Space`（keyCode 49）→ `.space`；
  - 无修饰 `Enter`（keyCode 36）→ `.enter`；
  - 无修饰 `Escape`（keyCode 53）→ `.escape`；
  - 无修饰数字 `1`（有合成）→ `.select(index: 0)`；（无合成）→ `.passthrough`；
  - 无修饰 `↑`（keyCode 126）→ `.moveSelection(delta: -1)`；
  - 无修饰 `↓`（keyCode 125）→ `.moveSelection(delta: +1)`；
  - 无修饰 `PageUp` → `.movePage(delta: -1)`；
  - 无修饰 `-`（有合成）→ `.movePage(delta: -1)`；（无合成）→ `.passthrough`；
  - 未知 keyCode 无合成 → `.passthrough`。
  运行 `swift test`——预期失败（源文件未建立）。
- [x] **Step 2: 写 `ClientSessionTests`**
  - `activate` 后 `isActive == true`；
  - `deactivate` 后 `isActive == false`，`markedTextRange == NSRange(0,0)`；
  - 新 `activate` 生成新 `generation`（递增）；
  - `sessionId` 在实例生命周期内不变。
- [x] **Step 3: 建立 Swift Package 骨架**
  - `Package.swift`：**8 个 target**（spec §4 的 7 职责模块 + `HostSupport` 支撑 target）；未来链接 `lingxi_track_a` staticlib（`-L core/target/aarch64-apple-darwin/release -l lingxi_track_a`——注意 Rust 的 macOS triple 是 `aarch64-apple-darwin`，不是 `aarch64-apple-macosx`）；Swift 6 严格并发。
  - `Info.plist`：填写 `InputMethodServerName`、`CFBundleIdentifier`、`LSMinimumSystemVersion`。
  - 各模块 Swift 文件写完整签名 + 正文存根（编译可通过的最小实现，**不用** `fatalError`/落 `TODO` 存根；Task 4 接入）。
  - `KeyEventNormalizer` 需完整实现（§6 消费矩阵）。
- [x] **Step 4: 实现 `KeyEventNormalizer.normalize`**——完整覆盖 §6 消费矩阵；`hasComposition` 决定数字键和 `-`/`=` 的路由；`now_ms` 注入每个事件。
- [x] **Step 5: 实现 `ClientSession`（含状态机 §5 的 created/active/inactive/recoverable）**——测试全部通过。
- [x] **Step 6: 实现 `InputController` 骨架**——`handle(_:client:)` 调用 `normalize` → 根据结果决定消费/交还（bridge 存根返回 nil 时不消费）；`activateServer` / `deactivateServer` 驱动 `ClientSession`；`deactivateServer` 发 Reset（存根）→ 清 marked text → 隐藏 panel（存根）→ `persist`（存根）；不隐式上屏。
- [x] **Step 7: 编译整个 Swift Package**——`swift build`——零 error，零 warning（Swift 6 严格并发）。
- [x] **Step 8: 运行 Swift 测试**——`swift test`——`KeyEventNormalizerTests`、`ClientSessionTests`、`HostSupportTests` 全部通过（Task 3 实测 39 tests / 0 failures）。
- [x] **Step 9: Commit** `feat(macos): scaffold Track A host`

---

## Task 4: 桥接与呈现

> 依赖：Task 3 完成（骨架已提交，staticlib 可链接）。

**Files:**
- Modify: `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`（完整实现）
- Modify: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`（完整实现）
- Modify: `apple/macos/Sources/InputController/InputController.swift`（接入 bridge + panel）
- Create: `apple/macos/Sources/CandidatePanelController/CandidateTheme.swift`
- Create: `apple/macos/Tests/BridgeTests/BridgeTests.swift`
- Create: `apple/macos/Tests/PanelGeometryTests/PanelGeometryTests.swift`

**Interfaces:**

```swift
// RustHostBridge.swift — 完整实现
final class RustHostBridge {
    private let queue: DispatchQueue   // serial；与 ClientSession 调用共享同一 queue
    private var handle: OpaquePointer? // lx_host *

    init(config: HostConfig, queue: DispatchQueue) throws
    // 在 queue.sync 内调用 lx_host_process；复制 frame bytes 返回 FrameSnapshot
    func process(_ event: SemanticEvent) -> FrameSnapshot?
    func persist() throws
    func maintain(nowMs: UInt64) -> FrameSnapshot?
    // secure input: 关闭 learning
    func setLearningEnabled(_ enabled: Bool)
    deinit  // queue.sync { lx_host_destroy }
}
```

```swift
// CandidateTheme.swift
struct CandidateTheme {
    var font: NSFont                    // 系统 UI 字体
    var baseLine: CGFloat
    var itemSpacing: CGFloat
    var highlightColor: NSColor          // 跟随 NSAppearance
    var cornerRadius: CGFloat
    var shadowPath: NSBezierPath?       // 用 shadowPath 而非通用 shadow
    var contentInsets: NSEdgeInsets
    var textColor: NSColor
    var annotationColor: NSColor

    static var system: CandidateTheme { get }
}

// CandidatePanelController.swift
final class CandidatePanelController {
    private let panel: NSPanel          // .nonactivatingPanel，不抢 key window
    private var theme: CandidateTheme

    /// 显示候选窗并定位到 cursorRect 下方（不足时翻到上方）。
    /// 使用 NSScreen.visibleFrame clamping；取光标所在屏。
    func show(frame: FrameSnapshot, cursorRect: NSRect, targetScreen: NSScreen)
    func hide()
    func update(frame: FrameSnapshot)  // 先算全部内容再一次性更新视图

    /// 点击候选项 → 归一化为 Select(index) 回送 InputController
    var onSelect: ((UInt32) -> Void)?

    // AX: 暴露候选文本、序号、高亮项的可访问标签（NSAccessibility）
}
```

```swift
// InputController.swift — 接入 bridge + panel 后的完整逻辑
// activateServer:
//   1. hostQueue.async { bridge.process(.reset) }   // 清上一 session 状态
//   2. session.activate(client:)
// deactivateServer:
//   1. hostQueue.sync { bridge.process(.reset(nowMs:)) }  // 忽略返回 frame
//   2. session.deactivate()
//   3. clearMarkedText(client:)
//   4. panel.hide()
//   5. hostQueue.async { try? bridge.persist() }
// handle(_:client:) — 消费判定：
//   let ev = KeyEventNormalizer.normalize(event, hasComposition: session.hasComposition, nowMs: now)
//   guard case .passthrough = ev else { ... }
//   let snapshot = hostQueue.sync { bridge.process(ev) }
//   guard let snapshot else { return false }   // 失败不消费
//   guard snapshot.error == nil || snapshot.error!.recoverable else {
//       hostQueue.async { bridge.process(.reset(nowMs: now)) }; return false
//   }
//   applyFrame(snapshot, client: sender)
//   return true  // 消费
//
// applyFrame:
//   1. if let text = snapshot.commit { client.insertText(text, …) }
//   2. setMarkedText from snapshot.preedit (Pending/Raw only)
//   3. panel.update(frame: snapshot); show/hide panel
//   4. if snapshot.persistHint { hostQueue.async { try? bridge.persist() } }
```

**Steps:**

- [ ] **Step 1: 写 `BridgeTests`（调用顺序与线程安全）**
  - `process(char)` 返回非 nil `FrameSnapshot`（使用真实 `lx_host`）；
  - `FrameSnapshot.candidates` 非空；
  - `process(space)` 后 `commit` 非 nil；
  - `persist()` 无 throw；
  - 在非 bridge queue 调用 `process`（应 fatal 或 assert）——此测试验证线程保护。
  - `deinit` 不崩溃。
- [ ] **Step 2: 写 `PanelGeometryTests`（纯几何，不需要屏幕）**
  - 光标在屏幕下方有足够空间 → 面板出现在光标下方；
  - 光标在屏幕下边缘 → 面板翻到上方；
  - 面板右边界超出 `visibleFrame` → 向左 clamp；
  - 多屏：传入第二屏的 `visibleFrame` → clamping 使用该屏；
  - 两个截图状态（有候选 3 项 / 有候选翻页）的 panel frame 维度正确。
- [ ] **Step 3: 实现 `RustHostBridge` 完整体**
  - `queue.sync { lx_host_process(…) }` → 把 `LxFrame` bytes 深拷贝到 `FrameSnapshot`；
  - `lx_host_destroy` 在 `queue.sync` 内调用；
  - `setLearningEnabled(false)`：调用对应 config update（待 Task 0 冻结决议 config API）。
  - 错误映射：`INTERNAL` → `FrameError(recoverable: true)`；其余 status 见 §3.7。
  - 创建失败：`init(config:queue:)` 失败必须**保留 structured error**（错误码 / 文案）并让宿主显示「词库不可用」；**禁止 `try?` 静默吞错**（不得把错误塌成 `nil` 而被无视）。
- [ ] **Step 4: 实现 `CandidateTheme` 与 `CandidatePanelController`**
  - 非激活 `NSPanel`（`styleMask: .nonactivatingPanel | .borderless`）；
  - 自绘候选行（Core Text 渲染候选文本 + 序号 + annotation）；
  - `NSAppearance` 自动适配 / `Reduce Motion` 关闭动效；
  - 对比度满足 WCAG AA（4.5:1）；
  - 定位：先下后上，`NSScreen.visibleFrame` clamping；
  - `shadowPath` 而非通用 drop shadow；
  - AX：`NSAccessibilityElement` 子元素暴露候选文本与序号，高亮项标记 `.selected`；
  - 点击 → `onSelect?(index)`。
- [ ] **Step 5: 完善 `InputController`**
  - `handle(_:client:)` 全路径：normalize → bridge.process → applyFrame；
  - 先 `commit` 后 `setMarkedText`（严格顺序，见 §7.1）；
  - `Committed` 段不进 `setMarkedText`；
  - 失败不消费；`INTERNAL` 发 Reset 再继续；
  - 消费判定：仅当 status OK **且返回 frame 体现实际状态变化**（组成 / 候选 / 高亮 / 上屏任一改变）才消费；边界 no-op（`Select`/`MoveSelection`/`MovePage` 越界）与无组成（数字 / `-` / `=` 无组成）Rust 返回 OK 但状态不变 → 按帧判断**不消费并交还目标应用**；
  - Secure input 检测：`IsSecureEventInputEnabled()` 为真时 `bridge.setLearningEnabled(false)` 并强制断网。
- [ ] **Step 6: 编译并运行全部 Swift 测试**——`BridgeTests` + `PanelGeometryTests` + `KeyEventNormalizerTests` + `ClientSessionTests` 全部通过。
- [ ] **Step 7: 在真实 macOS 26 上手动启动 input source**——在「系统设置 → 键盘 → 输入法」添加 Lingxi；TextEdit 中可打字、候选窗出现、选候选上屏、退格、Escape 清空合成。
- [ ] **Step 8: Commit** `feat(apple/macos): bridge, candidate panel, imk wiring`

---

## Task 5: macOS 视觉基准采集（手动，必须在 Task 6 之前完成）

> ⚠️ **本任务需要真实 macOS 26 环境（spec §11.3）。采集完成前 Task 6 像素级比对不得开始。**

**Files:**
- Create: `docs/eval/macos-track-a/README.md`（采集说明，含 display scale、appearance、目标应用、输入内容）
- Create: `docs/eval/macos-track-a/baseline/`（系统简体拼音基准截图，按场景命名）
- Create: `docs/eval/macos-track-a/lingxi/`（Lingxi Track A 同场景截图，Task 6 中填入）

**采集矩阵（对系统「简体拼音」）：**

| 场景 ID | 目标应用 | 输入内容 | appearance | display scale |
|---|---|---|---|---|
| s01 | TextEdit | `zhongguo` + 3 候选可见 | 浅色 | @2x |
| s02 | TextEdit | `zhongguo` + 3 候选可见 | 深色 | @2x |
| s03 | Terminal | `pi` + 候选翻页 | 浅色 | @2x |
| s04 | Xcode | `shu` + 高亮第 2 候选 | 浅色 | @2x |
| s05 | 浏览器（Safari/Chrome）| `a` + 空格上屏 | 浅色 | @2x |
| s06 | TextEdit（全屏 Space）| `zhong` + 候选 | 浅色 | @2x |
| s07 | TextEdit | 安全输入框（密码域）| 浅色 | @2x |

**每张截图附元数据（写入 README.md 表格）：** 采集时间、display scale（`screencapture -x` 或 Retina）、NSAppearance（浅色/深色）、目标应用名与版本、输入内容、候选窗可见项数、高亮项下标。

**Steps:**

- [ ] **Step 1: 在真实 macOS 26 环境安装系统简体拼音输入法并验证可用**。
- [ ] **Step 2: 按矩阵逐场景采集截图**——使用 `screencapture` 或截图工具（**不使用模拟器**）；原始素材为 PNG，不压缩，保留 Retina 分辨率。
- [ ] **Step 3: 按命名规范存入 `docs/eval/macos-track-a/baseline/`**（`s01-textedit-light.png` 等）。
- [ ] **Step 4: 补写 `README.md` 元数据表格**。
- [ ] **Step 5: Commit** `docs(eval): add macos track-a visual baseline screenshots`

---

## Task 6: 集成验收

> 依赖：Task 4（host 完整可运行）；Task 5（基准截图已入库）。

**Files:**
- Create: `docs/eval/macos-track-a/lingxi/`（Lingxi 同场景截图）
- Create: `docs/eval/macos-track-a/diff-report.md`（视觉差异记录）
- Create: `scripts/measure_p99.sh`（FFI 单键 p99 计时脚本）

**验收矩阵（§11.3）：**

| 检查点 | 方法 | 通过标准 |
|---|---|---|
| 普通输入上屏 | TextEdit 中输入拼音 + Space | commit 正确，marked text 清空 |
| 候选选择 | 数字键 1-9 选候选 | 正确候选上屏，panel 消失 |
| 退格删键 | preedit 中 Backspace | 候选实时更新，不崩溃 |
| Escape 清空 | Escape 清当前合成 | last_commit 记忆保留（not Reset） |
| 全屏 Space | 输入法在全屏 Space 中可用 | 候选窗跟随当前 Space |
| 多显示器 | 光标在第二屏 | 候选窗出现在第二屏，不跨屏 |
| HiDPI | Retina 屏 | 候选窗文字无模糊，位置正确 |
| 安全输入 | 密码框 | 学习关闭，候选窗不显示（或 raw 上屏），无日志 |
| 视觉截图比对 | Lingxi vs baseline | 字体/间距/高亮与系统简体拼音视觉一致或差异已记录 |
| FFI p99 ≤ 5ms | `scripts/measure_p99.sh`（100 次 `lx_host_process`） | p99 ≤ 5ms（spec §10）|
| Track A 学习 | 多次输入同一词后候选排名上升 | 符合 learning spec |
| 停用不上屏 | 切换输入法 | pending preedit 不被 commit |
| 错误恢复 | 注入 `INTERNAL` 返回（test hook）| 宿主发 Reset 继续，不崩溃，不错误上屏 |

**Steps:**

- [ ] **Step 1: 按 §11.3 目标应用矩阵（TextEdit / Terminal / Xcode / 浏览器）逐场景运行并记录结果**。
- [ ] **Step 2: 采集 Lingxi 同场景截图（Task 5 矩阵）**，存入 `docs/eval/macos-track-a/lingxi/`。
- [ ] **Step 3: 逐帧与 baseline 比对**——记录差异（字体大小、间距、高亮色、圆角等）于 `diff-report.md`；像素级完全一致标记 ✅，有差异但用户接受标记 ⚠️，需修复标记 ❌。
- [ ] **Step 4: 运行 `scripts/measure_p99.sh`**——输出 p99 计时；不满足 ≤ 5ms 则记录并标记 ❌。
- [ ] **Step 5: 标注跳过的测试用例及原因**（§11.4 要求：不得用 mock 结果代替真实 macOS 26 验收）。
- [ ] **Step 6: Commit** `test(acceptance): macos track-a integration verification`

---

## Task 7: 清理

**Files:**
- Review: `core/crates/ffi/src/*.rs`、`apple/macos/Sources/**/*.swift`（删除 `TODO`、存根、`fatalError` 占位）
- Review: `core/crates/engine/src/engine.rs`（确认无孤立 match 分支）
- Review: `apple/macos/Package.swift`（删除 debug 依赖、临时 build flag）

**Steps:**

- [ ] **Step 1: 删除全部 `fatalError("TODO: Task N")` 存根**——凡有存根的函数要么已实现，要么整体删除；`CLAUDE.md` 规定不留未解释的死代码。
- [ ] **Step 2: 运行完整质量门**
  - `bash /tmp/lingxi-cargo-guard.sh cargo fmt --check`
  - `bash /tmp/lingxi-cargo-guard.sh cargo clippy --workspace --all-targets -- -D warnings`
  - `bash /tmp/lingxi-cargo-guard.sh cargo test --workspace`
  - cbindgen diff-check
  - `xcodebuild test -scheme LingxiHost …`
  全部通过。
- [ ] **Step 3: Commit** `chore: remove stubs and dead code after track-a implementation`

---

## 任务依赖图

```
Task 0（冻结门禁）
  └── Task 1（Engine KeyEvent 扩展）
        └── Task 2a（ffi crate + ABI 类型）
              └── Task 2b（事件解码）
                    └── Task 2c（Frame 快照所有权）
                          └── Task 2d（host lifecycle）
                                └── Task 2e（panic containment + CI 质量门）
                                      └── Task 3（Swift 宿主骨架）
                                            └── Task 4（桥接与呈现）
                                                  ├── Task 5（视觉基准采集，手动）
                                                  └── Task 6（集成验收）←── Task 5
                                                        └── Task 7（清理）
```

---

## 已知需用户决策的事项

1. ~~**Task 0 §14 全部 9 项**~~——**已关闭（2026-10-06）**，见 spec §14「冻结决议记录」；Task 1 可开始。
2. ~~**串行执行上下文选择**（spec §4 约束）~~——**已关闭（2026-10-06，决策 D1）**：固定为**专用串行 `DispatchQueue`**（`HostSupport/HostExecutionContext.shared`，label `com.lingxi.inputmethod.track-a.host`，qos `.userInteractive`），**非**主线程。`InputController` / `ClientSession` / `RustHostBridge` 的可变状态只在该队列上访问（经 `HostExecutionContext.sync` 的同步非逃逸闭包），候选面板等 UI 仍在主线程。理由：`handle(_:client:)` 必须同步返回 `Bool` 且 `lx_host_process` 是同步调用，把阻塞放在宿主队列上避免主线程直接阻塞，并给宿主状态明确的 happens-before 关系。类型保持非 `Sendable`，编译器拒绝跨线程/逃逸传递，不用 `@unchecked Sendable`。`HostSupportTests` 以串行探针断言 `maxInFlight == 1`。
3. ~~**`callbacks` 参数去留**（§14 第 5 项）~~——**已关闭**：Track A 无 callbacks，未来 v2 才引入（spec §14 (5)）。
4. ~~**Secure input 时 Track A 行为**（spec §7.3）~~——**已关闭（2026-10-06，Task 3 固定）**：`HostSupport/SecureInputPolicy.swift` 冻结四条不变量——① 本地输入恒可用（`localInputAvailable == true`）；② 网络恒关闭（`networkAllowed == false`）；③ 安全输入关闭学习（`learningEnabled == false`）；④ 安全输入**抑制候选面板的组成/候选文本**（`panelShowsCompositionText == false`），`InputController` 据此隐藏候选面板（密码原文不进入面板或辅助功能树）。离开安全输入后恢复。

---

*本计划自检：*

| Spec 节 | 覆盖任务 | 状态 |
|---|---|---|
| §0 当前仓库事实（ffi/apple 未建立）| Task 2–4 从零建立 | ✅ |
| §1.3 工具链锁定（Swift 6、Xcode 27、macOS 26+）| Task 3 Package.swift | ✅ |
| §2 Rust/Swift 边界禁止清单 | Global Constraints + Review Focus | ✅ |
| §3 FFI 合同（所有权、校验、Track A 事件集、Frame、函数集）| Task 2a–2d | ✅ |
| §3.3 MoveSelection/MovePage（FFI 拥有窗口/高亮，engine 无新变体）| Task 1 核验 + Task 2d | ✅ |
| §3.3 Reset 路由 Engine::reset()（非 KeyEvent 变体）| Task 2d + Review Focus | ✅ |
| §3.5 Track A 不含 deliver | Global Constraints | ✅ |
| §4 七模块 | Task 3 全部建立 | ✅ |
| §5 生命周期状态机 | Task 3 ClientSession + Task 4 InputController | ✅ |
| §6 修饰键矩阵与消费判定 | Task 3 KeyEventNormalizer（TDD 完整矩阵）| ✅ |
| §7 commit/preedit 顺序 | Task 4 applyFrame + Review Focus | ✅ |
| §7.3 secure input | Task 4 InputController | ✅ |
| §8 视觉规格（CandidateTheme、定位、AX）| Task 4 CandidatePanelController | ✅ |
| §9 错误恢复、日志隐私 | Task 4 InputController + Global Constraints | ✅ |
| §10 p99 ≤ 5ms | Task 6 measure_p99.sh | ✅ |
| §11 测试与验收 | Task 2a–e（Rust）+ Task 3（Swift 纯函数）+ Task 6（集成）| ✅ |
| §11.3 视觉基准尚未入库 | Task 5（手动采集，先于 Task 6）| ✅ |
| §12 实施顺序（严格串行）| 任务依赖图 | ✅ |
| §13 许可红线 | Global Constraints | ✅ |
| §14 冻结门禁（全部 9 项）| Task 0（已关闭 2026-10-06）| ✅ |
| Cargo 串行锁（core/CLAUDE.md）| Global Constraints + 每个 cargo 命令 | ✅ |
