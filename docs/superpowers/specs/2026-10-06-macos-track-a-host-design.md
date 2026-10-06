# Lingxi macOS Track A 宿主设计规格

- 状态：设计稿；§14「公开 API 冻结门槛」已于 2026-10-06 逐项决议并冻结（见 §14「冻结决议记录」），Task 0 出口达成
- 日期：2026-10-06
- 范围：Lingxi 离线 macOS Track A 宿主（Input Method Kit）与 Rust `core/crates/ffi` 边界的唯一真相
- 交流/文档用中文；标识符、类型名、命令、提交类型用英文

## 0. 当前仓库事实（先读，避免误读本文）

本文描述**目标设计**，不是对已存在实现的描述：

- 当前仓库只有平台无关 Rust engine 已合入 main；`core/crates/{format,pinyin,dict,lm,engine,learning,ai}` 已存在。
- FFI 目前**只有草案与计划**：`docs/superpowers/specs/2026-10-04-ffi-design.md`、`docs/superpowers/plans/2026-10-04-ffi-implementation.md`。`core/crates/ffi/` 尚未创建，尚无任何 C ABI 实现。
- 仓库**没有 `apple/` 目录，没有 Swift 工程，没有任何 macOS 宿主代码**。`apple/` 是单仓库预留边界（`docs/superpowers/specs/2026-10-06-monorepo-unification-design.md` §2），无实现前不创建空目录。
- 因此本文所有 C 结构体字段名与事件枚举名是**方向性契约**；其数值（tag 常量、size 常量、对齐、版本号）已于 2026-10-06 在 §14「冻结决议记录」逐项冻结。

不在本文范围内：语音（`docs/superpowers/specs/2026-10-04-macos-voice-host-design.md` 是独立规格）、Track B/C 的 AI 能力、iOS 键盘扩展、云端、StoreKit。

## 1. 目标、背景、范围与非范围

### 1.1 目标

交付一个**完全离线**、可日常使用、像素级复刻系统自带「简体拼音」候选窗 / 内联 preedit / 快捷键的 macOS 输入法。它只接 Track A：单键 p99 ≤ 5ms、同步、本地；AI 永不进入其同步路径。

### 1.2 背景

`CLAUDE.md` §9 子项目顺序第 2 项即「ffi + macOS 薄宿主（只接 Track A）」。宿主必须先证明「脱离 AI 仍是完整可用的本地输入法」这一铁律（`CLAUDE.md` §1）。

### 1.3 工具链锁定

- 最低系统：**macOS 26+**。这是本 Track A 项目的决策，理由是当前验收工具链 / 平台基线；`CLAUDE.md` §2 只规定「现代 Apple 生态」以及「最低系统不因引入 AI 而提高」，并未规定 macOS 26。
- 语言：**Swift 6**，开启严格并发（Strict Concurrency）。宿主内部跨线程状态必须显式标注隔离域，不用 `@unchecked Sendable` 掩饰竞态。
- IDE/SDK：**Xcode 27**。工程用 Swift Package + Xcode 工程本体提交；不使用 CocoaPods/Carthage。
- Rust：仓库根 `core/rust-toolchain.toml` 钉定的 stable 工具链；`ffi` 以 `staticlib` + `cbindgen` 头文件交付（`core/CLAUDE.md`）。
- 闭源第三方 UI 依赖：**零**。UI 只用 AppKit / Core Text / Core Graphics / IMKit。

### 1.4 范围

- Rust/Swift 之间的唯一 C ABI（§3）。
- macOS IMK 宿主生命周期、事件归一化、文本提交、候选窗（§4–§8）。
- 错误恢复、隐私、性能门槛、测试验收、实施顺序（§9–§12）。
- 参考项目差距与许可红线（§13）。

### 1.5 非范围

- 语音、麦克风、VAD、ASR、Provider request/result（`deliver`）——后续版本，见 §3.6。
- Track B 重排、Continuation、Track C 改写/纠错、Edit Transaction 上屏。
- iOS 键盘扩展（不共享 UI 与事件层，`CLAUDE.md` §1 五条方向 5）。
- 设置面板、主题编辑器、统计界面、云同步、StoreKit。
- 从目标应用读取整篇文档做 diff。

## 2. Rust / Swift 边界

### 2.1 Rust 层（`core/`）

- 纯平台无关：**不调用任何 Apple API、不联网、不读时钟、不起线程、不设 timer**（`CLAUDE.md` §6，`core/CLAUDE.md` 硬约束）。
- 判定标准：宿主从 macOS IMK 换成 iOS 扩展或 CLI，Rust 层一行不改。
- `ffi` 是唯一 C ABI 边界，粗粒度：一次 `process(event)` 在 Rust 内完成解析、状态更新、查词、候选生成与排序，返回整帧；provider 结果用 `deliver(generation, bytes)` 推回。
- `unsafe` 只允许在 `format` 与 `ffi`；其余 `#![forbid(unsafe_code)]`。
- 引擎单线程；`ai` 同为单线程状态机。Rust 不回调 Swift 执行异步任务。

### 2.2 Swift 层（未来 `apple/macos`）

- 管理 IMK/AppKit、输入源与客户端生命周期、按键解释、文本提交（marked text / commit）、候选窗与视觉、宿主时钟、权限、日志。
- AppKit **自绘**候选窗与内联 preedit 呈现：不使用 SwiftUI 进入输入同步与候选窗路径，不引第三方 UI 依赖。
- 提供宿主单调时间 `now_ms`，作为事件字段注入 Rust（`CLAUDE.md` §6「时间由宿主注入」）。
- Swift 侧实现 `InputMethodServer` 的 IMK 代理，把 IMK 事件归一化为平台的语义事件；**Rust 不认识任何 Apple 类型**（不出现 `IMKInputController`、`NSTextInputClient`、`NSSecureTextField` 之类）。

### 2.3 双向禁止清单

| 方向 | 禁止 |
|---|---|
| Rust → Swift | 调用 Apple API、读时钟、起线程/timer、联网、持有 Swift 对象、回调执行异步任务 |
| Swift → Rust | 传 Apple 类型、传原始音频、绕过 `ffi` 直接调用 `engine`、读整篇文档、把具体模型/Provider 名写进 Rust |

## 3. FFI 合同

本节给出方向性契约。数值冻结见 §14；实现必须与冻结后的头文件逐位一致。

### 3.1 所有权与调用模型

- `lx_host` 是 **opaque handle**。所有调用（create/process/persist/maintain/destroy）必须来自**宿主的同一串行执行上下文**；公开 handle 没有内部状态锁、不承诺并发安全。唯一的例外是 **panic containment（Task 2e）**：为串行化 process-global panic hook 的临时 swap，`ffi_guard` 在每次入口调用期间持有一小段内部短临界区；这只是防御性保护，**不**放松调用契约——同一 handle 仍必须串行调用。
- 调用期间 ABI 只读宿主传入的字节；Rust 需要保存的内容立即复制。返回的 frame 只在**下一次同一 handle 调用前**有效；宿主跨调用保存必须复制字节。
- ABI 不暴露 `Vec`、`String`、trait object 或 Rust 内部引用。

### 3.2 布局、校验与生命周期

- 所有公开结构使用固定宽度整数、显式 tag、显式 `size`；禁止 C `bool`、`long`、隐式布局依赖。
- 每次调用**严格**校验结构头：`struct.size` 等于当前 ABI 期望的确切值（例如 `lx_event` 必须**严格等于 40**，不是只满足最小值）、`version` 等于 `LX_ABI_VERSION`、`flags` 仅含已知位。三项任一不匹配返回 `INVALID_ARGUMENT`；不 panic、不部分修改状态。**不接受任何旧 size**。
- 错误分类（与 §3.7 / §14 及实际 decode 一致，避免把不同类别混为一类）：
  - `size` / `version` / `flags` 不匹配 → `INVALID_ARGUMENT`（结构级）。
  - 未知 tag/kind（含 `LX_EV_NONE`）、或事件 kind 相关参数非法（含非零 reserved `arg0`/`arg1`）→ `INVALID_EVENT`。
  - 非法 UTF-8（除非字段明确声明为不透明 bytes）→ `INVALID_UTF8`。
  - 其余非法输入（`ptr == NULL && len != 0`、整数溢出等）按 §3.7 归类。
- 非法输入必须返回结构化错误，**不得 panic、不得部分修改状态**。
- **panic containment**：FFI 边界用 `catch_unwind` 包住 Rust 逻辑，panic 转为 `INTERNAL` 错误，绝不让 panic 穿过 C ABI。受控 panic 不得泄漏 panic payload（可能内嵌用户输入/PII）：`ffi_guard` 丢弃 payload，并在捕获期间抑制默认 panic hook（临时 `take_hook()` + no-op hook，退出前恢复）。因 panic hook 是 process-global 状态，hook swap 由内部短临界区（`PANIC_HOOK_SERIAL: Mutex<()>`）串行化；该临界区是**防御性**的，不改变“同一 handle 串行调用”的外部契约。

### 3.3 Track A 事件集

Track A 事件集合限定为：

| 事件 | 语义 | 来源 |
|---|---|---|
| `Char` | 一个无修饰字符键（归一化后的可打印字符/拼音字母） | 键盘 |
| `Backspace` | 退格删一个键 | 键盘 |
| `Space` | 空格：选中第 0 位候选 / 上屏 | 键盘 |
| `Enter` | 回车：上屏原始字母 | 键盘 |
| `Select` | 绝对选中候选下标 `index` | 数字键 / 鼠标点击 |
| `MoveSelection` | 在候选窗口内按步移动选择（有符号增量） | 方向键 |
| `MovePage` | 候选翻页（有符号页增量） | `-` / `=`、Page Up/Down |
| `Escape` | 取消当前合成，清空未完成组合 | 键盘 |
| `Reset` | 上下文重置（切换输入框 / 失焦）：清合成并清 `last_commit` 记忆 | 宿主 |

每个事件带宿主注入的 `now_ms`（单调逻辑时间）。`Char` 只承载**无修饰**可打印字符；`Modifiers` 不在 Rust 解释（§6）。

`lx_event` 的 `arg0` / `arg1` 按 `kind` 解释；Track A **未使用的 `arg0` / `arg1` 必须为 0**，非零 reserved payload 一律返回 `INVALID_EVENT`（严格拒绝，防止宿主用错字段而静默降级）。逐 kind 的未用字段契约：

| kind | 使用字段 | 未用字段（必须为 0） |
|---|---|---|
| `CHAR` | `arg0` = 可打印 ASCII 码点（`0x20..=0x7e`） | `arg1` |
| `BACKSPACE` / `SPACE` / `ENTER` / `ESCAPE` / `RESET` | 无 | `arg0`、`arg1` |
| `SELECT` | `arg0` = 绝对候选下标（`<= u32::MAX`） | `arg1` |
| `MOVE_SELECTION` / `MOVE_PAGE` | `arg1` = 有符号增量（二补码，`i16` 范围） | `arg0` |

`NONE` 与未知 kind 返回 `INVALID_EVENT`。`kind` 相关参数非法同样返回 `INVALID_EVENT`；`now_ms` 任意值均合法。`Reset` 与 `Escape` 的区别：`Escape` 清未完成组合但**保留** `last_commit` 记忆（对应 `Engine::handle(KeyEvent::Escape)`）；`Reset` 清合成**并清** `last_commit` 记忆（对应引擎 `reset()`）。`MoveSelection` / `MovePage` **不隐式清任何记忆**。

`MoveSelection` / `MovePage` 的候选窗口语义：分页与高亮状态由 FFI 的 `LxHostInner` 拥有；候选窗口通过**既有的** `Engine::candidates(offset, limit)` 取得；`MoveSelection` / `MovePage` **在 FFI 层处理**，把有符号增量作用到 `window_start` / `highlight` 后，再以**绝对下标**驱动既有 `Space` / `Select` 路径。**不新增 `Engine::KeyEvent` 变体**。`Space` / `Select` 保持引擎现有的绝对候选下标语义。越界 / `delta == 0` 返回 `OK` 且状态不变，**不新增 status**。宿主只负责把按键 / 手势归一化并传入有符号增量；窗口容量（分页页大小）由 config 的 `page_size` 决定（§14）。

### 3.4 Frame：语义快照

Frame 是调用期间有效的语义快照，不是 Rust 内部 `Frame` 的直接内存投影。方向性字段：

- `generation`：输入状态版本，每次状态变化递增。
- `session_id`：宿主生成，用于校验旧会话结果。
- `preedit`：**分段** preedit，每段 `{ text, kind }`，`kind ∈ { Committed, Pending, Raw }`。
  - `Committed`：仅作为**候选面板内联回显**；**严禁**送入 `setMarkedText`。
  - `Pending`：未上屏的按键按最优路径分组的显示文本。
  - `Raw`：无法解释的占位弧（原字母）。
  - **`commit` 是唯一写入目标文档的通道**；目标应用的 marked text 只含 `Pending` / `Raw` 段。先按 frame 写 `commit`，再按 `Pending` / `Raw` 重设 marked text（§7.1）。
- `candidates`：结构化候选列表，每项 `{ kind, key_span, text, source }`：
  - `kind ∈ { Sentence, Word, Char, Raw, Completion }`（与引擎 `CandidateKind` 同名同义）。
  - `key_span`：该候选覆盖的剩余键数。
  - `text`：UTF-8 字节；`source ∈ { Static=0, Owned=1 }`（**无 `User`**；Track A 不存在 Provider / 用户来源候选），宿主一律不释放。
- `window_start` / `highlight`：Frame 的**语义字段**。`window_start` 是当前候选窗口在全量候选序列中的起始**绝对**下标，`highlight` 是当前高亮候选的**绝对**下标；二者由 FFI 的 `LxHostInner` 拥有并随分页 / 选择移动更新，帧只承载其语义快照（§14 (9)）。
- `commit`：可选。非空表示本次调用产生一次上屏文本；宿主把该文本写入目标应用。
- `has_more` / `truncated`：候选是否还有更多（分页）、合成是否因按键上限（48 键，引擎现有实现常量，**非 ABI 冻结值**）被截断。
- `persist_hint`：为真表示宿主应在下一个空闲点调 `persist`（§10）。
- `error`：结构化错误 `{ stage, code, recoverable, user_visible, detail }`；`detail` 非敏感。

Frame 为语义快照的核心后果（写给宿主）：**commit 与 preedit 严格按 frame 呈现，不猜测、不合并**（§7）。

### 3.5 第一版函数集

第一版只保留（`docs/superpowers/specs/2026-10-04-ffi-design.md` §3）：

```text
lx_host_create(config, &host)
lx_host_process(host, event, &frame)
lx_host_persist(host)
lx_host_maintain(host, now_ms, &frame)
lx_host_destroy(host)
```

- 第一版 `lx_host_create` **不带 `callbacks` 参数**；Track A **不含 callbacks**（§14 (5)），未来 v2 才引入。
- `persist` / `maintain` 延续宿主驱动原则：Rust 不读时钟、不起线程、不自行落盘 timer。
- `maintain` 用于空闲维护（学习表防抖落盘、容量淘汰、`persist_hint` 回传）。
- 第一版 **不含 `deliver`**；Provider request/result 不进 Track A。

### 3.6 后续版本（不进 Track A）

`deliver(host, result, &frame)`、`lx_voice_event`、Provider request/result、Track B/C 能力属后续版本，一律**不进入 Track A 同步路径**。Track A 宿主的 config 不得携带 Provider 或 AI 开关。

### 3.7 错误分类与退化

ABI status 至少包括 `OK`、`INVALID_ARGUMENT`、`INVALID_UTF8`、`INVALID_EVENT`、`STALE_RESULT`、`NOT_FOUND`、`BACKPRESSURE`、`TRANSACTION_REJECTED`、`INTERNAL`。Track A **当前不产生** `STALE_RESULT` 与 `TRANSACTION_REJECTED`；二者保留编号（§14 (6)）供 ABI 向前兼容，宿主仍必须识别并安全处理。

退化原则：

- 按键处理**永不 panic、永不返回致命错误**（`core/CLAUDE.md`）。错误是可呈现的状态，不是崩溃。
- `INVALID_EVENT` / `INVALID_UTF8`：忽略该次输入，返回上一有效状态帧，宿主不得上屏。
- `INTERNAL`：宿主保留当前 marked text，不清空、不提交；向 Rust 发 `Reset` 后继续。
- `persist` 失败只返回错误，内存表照旧；不影响 Track A 输入。
- 越界不报错：`Select` 下标越界、`MoveSelection` / `MovePage` 已到边界时返回 `OK` 且状态不变——**不新增 status、不当作错误**。宿主据 frame 判定是否消费（§6.3）。

## 4. 宿主模块建议（`apple/macos`）

目录与模块（方向性；实现前可微调命名，但职责边界必须保持）：

| 模块 | 职责 |
|---|---|
| `MacInputMethodApp` | App 入口、`Info.plist` / `InputMethodServer` 注册、输入源元数据 |
| `InputMethodServer` | IMK `IMKServer` 持有者，按 client 创建 `InputController` |
| `InputController` | `IMKInputController` 子类：接收 IMK 回调、持有 `ClientSession`、驱动 `RustHostBridge`、协调 `CandidatePanelController` |
| `ClientSession` | 单 client 会话状态：`client` 弱引用、`session_id`、generation 镜像、marked text 事实、激活/失效 |
| `KeyEventNormalizer` | 把 `NSEvent` 归一化为 §3.3 语义事件；唯一解析 `keyCode`/修饰键的地方 |
| `RustHostBridge` | 唯一持有 `lx_host` 的 Swift 封装；串行调用、frame 复制、错误映射、生命周期 |
| `CandidatePanelController` | 非激活 `NSPanel` 候选窗：绘制、定位、翻页、点击转 `Select`、Reduce Motion |

约束：

- `ClientSession` 与 `RustHostBridge` 的调用必须在同一个串行执行上下文。**已固定（决策 D1，2026-10-06 Task 3 落地）：专用串行 `DispatchQueue`**（`HostSupport/HostExecutionContext.shared`，label `com.lingxi.inputmethod.track-a.host`），非主线程；`InputController` / `ClientSession` / `RustHostBridge` 的可变状态只在该队列访问，候选面板等 UI 仍在主线程。不用 `@unchecked Sendable` 掩饰竞态。
- 只有 `RustHostBridge` 触碰 `lx_host`；其它模块不认识 C 类型。
- Rust 不识别任何 Apple 类型；`RustHostBridge` 只传字节、整数与枚举 tag。

## 5. 生命周期状态机

Rust handle 与宿主会话的状态：

```text
created
  └─ activate(client, session_id) → active
active
  ├─ deactivate() → inactive
  ├─ (client / input source 切换) → inactive
  └─ (persist 失败 / 学习加载受阻 / 可恢复宿主错误) → recoverable
inactive
  └─ activate(client, new session_id) → active
recoverable
  └─ activate → active   |  destroy → destroyed
destroyed
```

规则：

1. `created` → `active`：为当前 client 分配 `session_id`，Rust `create` 时注入。
2. `active` 期间每次按键走 `process`，只有成功返回有效 frame 才消费事件（§6）。
3. **client / input source 切换使旧 session 失效**：先失效（使旧 generation/session 结果失效、清 marked text）、再为新 client 建新会话。旧回调永不写入新会话。
4. 停用（`deactivate`）时：先向 Rust 发 `Reset`（清合成与 last_commit 记忆），**忽略其返回 frame**；再清 client marked text、隐藏候选窗、`persist`。停用**不得隐式上屏**，不得把 pending preedit 当成 commit。
5. `recoverable`：仍是**可本地输入的降级态**，由 `persist` 失败、学习加载受阻或可恢复宿主错误触发；`activate` 回到 `active`，`destroy` 进入 `destroyed`；恢复需宿主重新加载（§9）。
6. **提交失败不重复提交、不丢输入**：`commit` 写入目标应用失败时，宿主不自动重试同一 commit，也不把同一 commit 再次送入 Rust；保留当前会话内存中的 recovery marked text，以免丢失输入。若 client 拒绝 marked text，会话进入 `recoverable`（见上文状态图），该文本**不写日志、不落磁盘**。
7. `destroy` 前必须停止一切 timer / 回调、使旧回调失效；`destroy` 后不再有任何 `process`。

## 6. 快捷键与事件消费矩阵

### 6.1 修饰键只在 Swift 解析

`keyCode`、`NSEvent.ModifierFlags`、`Fn`、双击修饰键、CapsLock 状态一律**只在 `KeyEventNormalizer` 解析**；Rust 只收到归一化后的语义事件（§3.3），不收到原始 `keyCode`。

### 6.2 消费矩阵

| 输入 | 处理 |
|---|---|
| 组合 `Cmd` / `Ctrl` / `Option` / `Fn`（含与其它键组合） | **默认交还目标应用**：不送 Rust、不消费、不改 marked text |
| `Shift` / `CapsLock` 参与的可打印字符，及 `Shift`+`Space` | **一律交还目标应用**：不送 Rust、不消费 |
| 无修饰普通可打印字符（`Char` 仅承载无修饰字符） | 归一化为 `Char`，送 Rust |
| 无修饰 `Backspace` / `Space` / `Enter` / `Escape` | 分别归一化为对应事件，送 Rust |
| 数字键（无修饰） | 归一化为 `Select(index)`；仅当当前有候选时由 Rust 消费 |
| 上/下方向键（无修饰） | 归一化为 `MoveSelection(∓1)` |
| Page Up / Page Down（无修饰） | 归一化为 `MovePage(∓1)` |
| `-` / `=`（无修饰，有候选时） | 归一化为 `MovePage(∓1)` |
| 未识别键、无合成状态的普通键 | **交还目标应用** |
| 有修饰的上述导航键 | 交还目标应用（不参与候选导航） |

### 6.3 消费判定

- **仅当 Rust 成功返回有效 frame 后才消费**（非 `error != OK` 的失败调用不消费）。
- 当无未完成组合且无候选时，普通输入键交还目标应用（不吞键）。
- `Select` 越界、`MoveSelection` / `MovePage` 已到边界时，Rust 返回 `OK` 但状态不变；宿主**不消费并交还**目标应用（**不新增 status**）。
- 交还的本质是：宿主判断该事件不属于 Track A 或 Rust 未接受，就不调用 `interpretKeyEvents`/不消费 `NSEvent`，让系统默认处理。

## 7. IMK 文档连线

### 7.1 commit 与 preedit 严格按 frame

- **`commit` 是唯一写入目标文档的通道**；除 `commit` 外任何字段都不得写目标文档。
- `commit` 非空：一次性按 frame 文本提交；**不猜测、不合并、不跨调用累积**。
- `preedit` 非空：`Pending` / `Raw` 段设为带下划线的 marked 区；`Committed` 段**仅供候选面板内联回显**，**严禁**作为 `setMarkedText` 入参——目标应用的 marked text 只含 `Pending` / `Raw`。
- marked text 的设置与 `commit` 的写入必须按同一 frame 原子决策：**先处理 `commit`，再按 `Pending` / `Raw` 重设 marked text**。

### 7.2 selected range 与 insertion point

- 宿主维护 marked 区的 selected range；默认把插入点放在 marked 区末尾，除非候选导航要求移动高亮。
- 不使用 `NSTextInputClient` 之外的私有 API 猜光标。

### 7.3 secure input / 密码框

- 检测到 secure input（`NSSecureTextField` / `IsSecureEventInputEnabled()`）时：
  - 关闭学习（`set_learning(false)`）并**强制断网**（`CLAUDE.md` §5）。
  - **抑制候选面板的组成/候选文本**：`SecureInputPolicy.panelShowsCompositionText == false`，`InputController` 据此隐藏候选面板（密码原文不进入候选面板或辅助功能树，§8）。
  - Track A 仍可用（本地输入恒可用）；学习数据不出设备。
- 离开安全输入后恢复（学习与候选面板文本恢复）。
- 实现约束：以上为纯决策值类型 `HostSupport/SecureInputPolicy`（`{ isSecureEventInput }` → `localInputAvailable` / `networkAllowed` / `learningEnabled` / `panelShowsCompositionText`）；平台开关查询隔离在 `SecureInputState.isSecure()`。

### 7.4 候选窗

- 使用**非激活 `NSPanel`**：`styleMask` 含 `.nonactivatingPanel`，不抢焦点、**不成为 key window**、不进入 window cycle。
- 候选窗口点击 → 归一化为 `Select(index)` 回送 Rust，不在宿主侧直接改文本。
- 面板显示与 frame 一致：候选、高亮、分页状态都来自同一 frame。

## 8. 视觉规格

用户已选择方案 **A：紧凑系统样式**（复刻系统自带「简体拼音」）。

- **字体 / 材质 / 明暗**：用系统字体与系统材质，浅色/深色自动适配（跟随 `NSAppearance`）。
- **层级**：preedit 弱层级（系统下划线 + 次要色）；候选文本为视觉主体；annotation / 序号弱化；**高亮不改变行高**（避免行抖动）。
- **CandidateTheme**：字体、base line、间距、高亮色、圆角、阴影（用 `shadowPath`）、内边距集中在一个 `CandidateTheme` struct；换肤只改这一处。
- **定位**：
  - 先下后上：默认在光标下方，下方空间不足翻到上方。
  - 用 `NSScreen.visibleFrame` 做 clamping，不超出可见区域。
  - 定位取**当前屏幕**（光标所在屏）。
  - 多显示器 / 全屏 Space：跟随当前 Space 与当前屏幕；**无锚点时不跨 session 复用**上一次位置。
- **更新纪律**：先测全部候选窗口内容再一次性更新视图，避免逐候选增量重排。
- **动效**：默认无复杂动效；系统 **Reduce Motion** 开启时全部关闭。
- **辅助功能**：候选窗暴露可访问标签（候选文本、序号、高亮项）；对比度满足系统设置。
- **焦点与键盘可达**：非激活面板**不接收键盘焦点**；键盘导航全部由 `InputController` / `KeyEventNormalizer` 驱动（§4、§6），面板只提供 AX 元素供辅助功能读取，不自行处理键盘。面板上的点击仍归一化为 `Select` 回送 Rust（§7.4）。

## 9. 错误恢复、日志隐私、学习加载与降级

### 9.1 三层错误恢复

1. **输入层**：按键失败（`INVALID_EVENT`/`INVALID_UTF8`/`INTERNAL`）→ 忽略该键、保留 marked text、不崩溃、不错误上屏（§3.7）。
2. **落盘层**：`persist` 失败 → 内存表照旧、不影响 Track A；`persist_hint` 节奏不变（`core/CLAUDE.md` 学习数据安全）。停用/退出仍必调 `persist`。
3. **加载层**：词典/学习数据加载受阻 → 见 §9.3。

### 9.2 日志隐私

- 不记录原始按键流、候选文本、完整文档、用户 PII。
- 日志只记阶段、错误码、耗时、计数等元数据。
- 安全输入场景不落任何日志。

### 9.3 学习加载受阻行为

- 词典（`seed.lx`/`base.lx`）加载成功后，即使学习数据（TSV）加载受阻：仍可正常输入；该 `FileLearner` 整个生命周期**禁写**；`persist` 返回 `Error::Learning(LearnError::LoadBlocked { files })`，不触碰任何学习文件（`core/CLAUDE.md`）。
- 宿主把 `persist_hint` 为真但 `persist` 因 `LoadBlocked` 失败视为**可恢复状态**，不阻断输入、不弹阻断式弹窗，仅记一次可呈现状态。
- 只有成功隔离才加入 corrupt 列表；权限恢复需宿主重新加载；旧实例未保存增量不自动迁移。

### 9.4 raw-input degraded mode 与拒绝创建（必须二选一，禁止矛盾）

明确裁决如下，二者互斥且条件不同：

- **拒绝创建**：只有基础词典本身缺失、损坏或版本不兼容（`lx_host_create` 返回结构化错误、无 handle）时，宿主**拒绝创建** Rust 宿主。此时宿主不消费任何按键、不写 marked text、不伪造 raw 上屏，仅提示「词库不可用」并让用户可切回系统输入法。
- **raw 输入**：**不是**一个独立的 degraded mode。它是引擎正常能力——无法解释的按键被表示为 `Raw` 候选，用户在合成中用 `Space`/`Enter`/`Select` 正常上屏原字母（`docs/superpowers/specs/2026-09-19-core-engine-design.md` §7.3）。宿主**不得**自造一个「降级 raw 模式」旁路引擎。
- 学习数据受阻**不触发**拒绝创建，也不触发 raw 降级（§9.3）。

## 10. 性能

- **Rust handle / FFI 调用 p99 ≤ 5ms**（Track A 单键门槛，`CLAUDE.md` §1 三轨预算）。独立测量，不以语音阈值替代。
- Swift 侧**不等待** timer、动画、网络：`process` 调用是同步纯计算；任何异步都发生在 Track A 之外。
- `persist_hint` 触发的落盘是**空闲维护**（`maintain`），不在按键同步路径上（`core/CLAUDE.md`：`persist` 不属于 Track A）。
- 初始化、词库加载、落盘分别独立测量，不计入按键 p99。
- 构建/测试遵循 `core/CLAUDE.md`：Cargo 命令经共同排他锁 `/tmp/lingxi-cargo.lock` 和 guard `/tmp/lingxi-cargo-guard.sh` 串行执行；macOS 在锁内以 `(free + inactive + speculative) × page_size` 估算内存，≥ 4 GiB 才运行（**只在真实编译阶段**适用，运行已编译宿主不需要）。

## 11. 测试与验收

### 11.1 Rust `ffi`（`core/crates/ffi`）

- ABI：固定布局、`size`/`version` 校验、tag 未知、整数溢出、`NULL + nonzero len`、非法 UTF-8。
- 生命周期：create/process/persist/maintain/destroy、销毁顺序、destroy 后调用被拒。
- panic containment：注入 panic 证明不穿过 C ABI。
- **L1 parity**：证明 FFI 在无 AI / 无 Provider 时不改变 L1 行为（与直接调 engine 的黄金结果逐字节一致）。

### 11.2 Swift 宿主

- **纯函数测试**：`KeyEventNormalizer` 的修饰键矩阵、`MoveSelection`/`MovePage`/`Select` 归一化。
- **状态测试**：`ClientSession` 激活/停用/切换、`session_id` 失效、提交失败不重复提交。
- **调用顺序测试**：先 `commit` 后 marked text；停用时不隐式上屏。
- **定位测试**：`CandidateTheme` 与 clamping 的纯几何函数（含多屏、visibleFrame 边界）。
- **主题/辅助功能测试**：Reduce Motion、明暗、可访问标签。

### 11.3 macOS 集成

- 目标应用矩阵：**TextEdit / Terminal / Xcode / 浏览器**。
- 场景：普通窗口 / 全屏 / 多 Space / 多显示器 / 缩放（HiDPI）/ 安全输入 / 视觉截图对比。
- **视觉门禁**：当前 `screenshot/` 只有 iOS 参考，macOS 简体拼音基准**尚未入库**。实现前必须在**真实 macOS 26** 环境采集同组状态截图，逐张记录 display scale / appearance（浅色/深色）/ 目标应用 / 输入内容；原始素材与来源说明存 `docs/eval/macos-track-a/`（**待采集时再创建，本文不创建该目录**）。
- 在基准采集完成前，像素级比对要求是**目标**而非已验证事实；不得据现有 iOS 参考断言 macOS 视觉一致。

### 11.4 环境要求

- 需要**真实 macOS 26 环境**的：IMK 注册与输入源切换、secure input 检测、`NSPanel` 非激活行为、多 Space / 多显示器定位、真实应用上屏、视觉截图。
- 可在 CI 模拟/纯逻辑跑的：Rust FFI 全部、Swift 纯函数与状态机、`CandidateTheme` 几何。
- 必须在提交前显式标注哪些用例被跳过及原因；不得用 mock 结果代替真实 macOS 26 验收。

## 12. 工程实施顺序与文件落点

严格按序，每步门禁通过再进下一步；不跨步偷跑：

1. **修订并冻结 FFI spec**：把 §3 的方向性契约落为数值冻结的头文件与 tag 表（§14）。
2. **实现 `core/crates/ffi`**：cbindgen 导出、固定布局、panic containment、§11.1 测试；不加 `deliver`。
3. **实现 `apple/macos` 宿主骨架**：§4 模块、状态机（§5）、事件矩阵（§6）、IMK 连线（§7）。
4. **桥接与呈现**：`RustHostBridge` 串行调用、marked text、`CandidatePanelController`（§8）、边界用例。
5. **验收**：§11.3 集成 + 视觉比对。视觉比对的 macOS 简体拼音基准必须先在真实 macOS 26 采集并入库 `docs/eval/macos-track-a/`（§11.3），未采集前不得宣称像素级一致。
6. **清理**：删除旧接口与死代码（`CLAUDE.md`：不留未解释死代码）。

文件落点：

- Rust：`core/crates/ffi/`（`core/CLAUDE.md`）。平台宿主**不成为 Cargo workspace member**。
- Swift：`apple/macos/`（`docs/superpowers/specs/2026-10-06-monorepo-unification-design.md` §2）。
- 本文与后续计划：`docs/superpowers/{specs,plans}/`。

排除项（本子项目不做）：AI、语音、iOS 键盘扩展、设置界面。

## 13. 参考项目差距分析

差距分析表（用于**借鉴模式**，**不复制任何参考源码**；`CLAUDE.md` §4 许可红线）：

| 参考 | 许可 | 可借鉴 | 禁止 / 差距 |
|---|---|---|---|
| qingjian | GPL-3.0-or-later | crate 分层、词图、个人 n-gram、评测方法（模式） | 依赖、复制代码；GPL 不引入 |
| tasty-imitation-keyboard | BSD-3-Clause | 程序化布局、状态机（模式） | 它是 **iOS**；本规格是 macOS IMK，事件层不复用；不复制源码 |
| KeyboardKit | 版本 `11.0.1`；本地 / 目标参考 checkout commit `27ef98cdf6b3378c34cc5eb0858364eef67933f7`；该版本为**闭源 binary target** | API 分层（概念） | 不可依赖、不可引入；只允许提取布局参数与色值 |
| graphify-out | —— | —— | **本仓库缺失，不能当证据**；不得据其结论做设计断言 |
| rime-ice（雾凇拼音） | GPL-3.0-only | 数据经 `lx-build import-rime` 导入为可下载 base.lx | 进安装包、测试固定件、样例、注释、`--report` 输出 |
| librime / squirrel | BSD-3 / GPL-3 | 学 schema / translator / 拼写可信度设计 | 封装、复制 |

结论：本规格的所有设计均**自证**，参考项目只提供模式与视觉规范来源；不复制、不依赖、不引用其源码。

## 14. 实现前必须冻结的公开 API 门槛

以下必须在实现前经**公开 API 评审**逐项决议并写入冻结记录，**不得**在实现阶段隐式决定（`docs/superpowers/specs/2026-10-04-ffi-design.md` §9）：

1. **事件 tag 全表**：§3.3 九个事件的数值常量。
2. **Frame / candidate / preedit 的完整布局**：字段顺序、宽度、对齐、`key_span` 类型、`source`/`kind` 枚举值。
3. **版本字段与 ABI 兼容策略**：`version` 语义、`size` 不匹配时的接受/拒绝规则。
4. **config 字段**：分页页大小、词典路径、学习目录、初始 scheme；Track A 不得含 Provider/AI 字段。
5. **`callbacks` 是否保留**：已决议——第一版 `create` 的 `callbacks` 参数**删除**（见 (5)）。
6. **错误 code 表**：§3.7 各 status 与 `stage` 的完整映射。
7. **cbindgen 生成流程**：头文件生成与校验如何进 CI。
8. **`Reset` / `Escape` 记忆语义**：与引擎 `reset()` / `Escape` 行为逐值对齐的确认。
9. **`MoveSelection` / `MovePage` 的窗口语义**：窗口容量与 Rust/宿主职责划分确认。

本规格其余各节（边界、生命周期、隐私、性能、验收）不依赖上述数值即可审阅；§14 的冻结记录**补充并收口正文**，正文按本记录解释。

### 14.1 冻结决议记录（2026-10-06，方案 A）

- **确认人**：用户，2026-10-06 会话中明确选择**方案 A**，逐项确认下列 1–9 项。
- 状态：**已冻结**。§14 门槛 9 项全部关闭，Task 0 出口达成；实现阶段一律按本记录取值，**不得自行发明数值**。
- 冻结记录**补充并收口正文**；正文与冻结记录冲突时，以本记录为准。

#### (1) 事件 tag 全表（`u32`，`lx_event.kind`）

| 常量 | 值 |
|---|---|
| `LX_EV_NONE` | 0 |
| `LX_EV_CHAR` | 1 |
| `LX_EV_BACKSPACE` | 2 |
| `LX_EV_SPACE` | 3 |
| `LX_EV_ENTER` | 4 |
| `LX_EV_SELECT` | 5 |
| `LX_EV_MOVE_SELECTION` | 6 |
| `LX_EV_MOVE_PAGE` | 7 |
| `LX_EV_ESCAPE` | 8 |
| `LX_EV_RESET` | 9 |

#### (2) 固定布局（`#[repr(C)]`，固定宽度整数，显式 size/version/flags）

`lx_bytes`（size **16**，align **8**）：`ptr`（偏移 0，`const uint8_t *`）/ `len`（偏移 8，`uint32_t`）/ `_pad`（偏移 12，`uint32_t`）。

`lx_event`（size **40**，align **8**）：`size`/`version`/`kind`/`flags`（各 `uint32_t`，偏移 0/4/8/12）+ `now_ms`/`arg0`/`arg1`（各 `uint64_t`，偏移 16/24/32）。`arg0`/`arg1` 按 `kind` 解释：`CHAR` 承载字符，`SELECT` 承载**绝对**候选下标，`MOVE_SELECTION`/`MOVE_PAGE` 承载**有符号**增量。

`lx_preedit`（size **24**，align **8**）：`text: lx_bytes`（16）+ `kind: uint32_t` + `_pad: uint32_t`。

`lx_candidate`（size **32**，align **8**）：`text: lx_bytes`（16）+ `key_span: uint32_t` + `kind: uint32_t` + `source: uint32_t` + `_pad: uint32_t`。

`lx_frame`（size **112**，align **8**），含 `window_start` 与 `highlight`：

| 偏移 | 字段 | 类型 |
|---|---|---|
| 0 | `size` | `uint32_t` |
| 4 | `version` | `uint32_t` |
| 8 | `generation` | `uint64_t` |
| 16 | `session_id` | `uint64_t` |
| 24 | `preedit_ptr` | `const lx_preedit *` |
| 32 | `preedit_count` | `uint32_t` |
| 36 | `has_more` | `uint32_t` |
| 40 | `candidates_ptr` | `const lx_candidate *` |
| 48 | `candidate_count` | `uint32_t` |
| 52 | `window_start` | `uint32_t` |
| 56 | `highlight` | `uint32_t` |
| 60 | `truncated` | `uint32_t` |
| 64 | `commit` | `lx_bytes` |
| 80 | `persist_hint` | `uint32_t` |
| 84 | `error_stage` | `uint32_t` |
| 88 | `error_code` | `uint32_t` |
| 92 | `error_flags` | `uint32_t`（bit0 `recoverable`，bit1 `user_visible`）|
| 96 | `error_detail` | `lx_bytes` |

枚举值：

- `lx_preedit_kind`：`Committed=0`、`Pending=1`、`Raw=2`。
- `lx_candidate_kind`：`Sentence=0`、`Word=1`、`Char=2`、`Raw=3`、`Completion=4`。
- `lx_candidate_source`：**`Static=0`、`Owned=1`，无 `User`**。（Track A 不存在 Provider/用户来源候选。）

#### (3) ABI 版本与校验

- `LX_ABI_VERSION = 1`。
- 每次调用**严格**校验 `size`（等于当前期望值）、`version`（等于 `1`）、`flags`（仅接受已知位）；不匹配返回 `INVALID_ARGUMENT`，不 panic、不部分修改状态。

#### (4) config（`lx_host_config`）

`lx_host_config`（size **48**，align **8**，`#[repr(C)]`）：`size`/`version`（各 `uint32_t`，偏移 0/4）+ `dict_path`/`learn_dir`（各 `lx_bytes` 16，偏移 8/24）+ `page_size`/`scheme`（各 `uint32_t`，偏移 40/44）。

- `dict_path`：**绝对路径**、`lx_bytes`、UTF-8、非 NUL。
- `learn_dir`：**绝对路径**、`lx_bytes`、UTF-8、非 NUL；**空**（`len == 0`）表示不启用 learner。
- `page_size`：默认 **9**，有效范围 **1..64**。
- `scheme`：`0 = quanpin`、`1 = xiaohe`。
- Track A **不含** Provider / AI 开关或字段。

#### (5) callbacks

- Track A **无 callbacks**：第一版 `lx_host_create` 不带 callbacks 参数；未来 v2 才引入。

#### (6) status 与 stage

- `lx_status`：`OK=0`、`INVALID_ARGUMENT=1`、`INVALID_UTF8=2`、`INVALID_EVENT=3`、`STALE_RESULT=4`、`NOT_FOUND=5`、`BACKPRESSURE=6`、`TRANSACTION_REJECTED=7`、`INTERNAL=8`。
- `lx_stage`：`NONE=0`、`ABI=1`、`CONFIG=2`、`DICT=3`、`LEARN=4`、`EVENT=5`、`FRAME=6`、`PERSIST=7`、`MAINTAIN=8`。
- 非 `OK` 返回**上一有效 frame**；宿主**只消费 `OK`**。

#### (7) cbindgen 生成流程

- 配置：`core/crates/ffi/cbindgen.toml`。
- 生成物：`core/crates/ffi/include/lingxi_track_a.h`。
- cbindgen **版本在 CI 显式固定为 `0.29.4`**（`taiki-e/install-action` 的 `cbindgen@0.29.4`，与 `rust-toolchain.toml` 钉定环境一致）；CI 生成 `include/lingxi_track_a.h` 并以 `git diff --exit-code` 校验 committed 头文件与源一致，作为独立 gate。
- 布局测试断言每个 `#[repr(C)]` struct 的 `size` / `align` / 字段 `offset`。

#### (8) `Reset` / `Escape` 记忆语义

- `Escape` → `Engine::handle(KeyEvent::Escape)`：清未完成组合，**保留 `last_commit` 记忆**。
- `Reset` → `Engine::reset()`：清合成**并清 `last_commit`**。
- **不新增** `KeyEvent::Reset`——`Reset` 在 FFI 层路由到 `engine.reset()`。

#### (9) 窗口 / 高亮语义

- 分页与高亮状态**由 FFI `LxHostInner` 拥有**；候选窗口通过 `Engine::candidates(offset, limit)` 取得。
- `Space` / `Select` 保持引擎现有的**绝对候选下标**语义。
- `MoveSelection` / `MovePage` **在 FFI 层处理**，不进入 `Engine::KeyEvent`；越界 / `delta == 0` 返回 `OK` 且状态不变，**不新增 status**。

#### 兼容性裁决：Engine 的绝对 `Space` / `Select` 语义保持不变

现有引擎对 `Space`（选中第 0 位候选）与 `Select(index)`（**绝对**下标）的语义**不改**：绝对下标是引擎既有的、经 L1 验证的行为，任何相对化 / 窗口内偏移都会改变黄金结果并破坏 L1 parity（§11.1）。分页是**展示层关注点**，因此窗口起点 `window_start` 与高亮 `highlight` 由 FFI 持有，只在帧内换算，不回流引擎。`MoveSelection` / `MovePage` 由 FFI 把相对增量作用到 `window_start` / `highlight` 后再以绝对下标驱动既有 `Space` / `Select` 路径——由此 Track A 的候选导航**不新增任何引擎变体，也不改变现有绝对语义**。
