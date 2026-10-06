# Task 4 report — 桥接、候选面板、IMK 接线

- Plan: `docs/superpowers/plans/2026-10-06-macos-track-a-host-implementation.md` Task 4
- Spec: `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §5 / §6.3 / §7 / §8 / §9
- Branch: `docs/macos-track-a-design` @ `/Volumes/TBU/Workspace/Lingxi-macos-track-a-design`
- HEAD before commit: `1e40eee`
- Commit: `feat(apple/macos): bridge, candidate panel, imk wiring`
- 状态：Task 4 实现完成；Swift/Rust 数值门全绿；AppKit/AX/真实 IME 集成**推迟**到 Task 5/6。

## 1. 本次文件（Task 4）

修改：
- `apple/macos/Package.swift`（新增 `CLingxiTrackA` / `RustHostBridgeFFI` / `BridgeTests` / `PanelGeometryTests` target；`RustHostBridgeFFI` 以 archive 全路径链接 `core/target/release/libffi.a`）
- `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`（真实现：非激活 `NSPanel` + 自绘列表 + AX）
- `apple/macos/Sources/InputController/InputController.swift`（归一化 → 消费判定 → 会话 → 文档/面板接线）
- `apple/macos/Sources/RustHostBridge/FrameSnapshot.swift`（`markedText`/`panelEchoText`、`windowStart`/`highlight`）
- `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`（真门面：HostBackend 协议 + 串行队列）

新增：
- `apple/macos/Sources/RustHostBridge/BridgeError.swift`
- `apple/macos/Sources/RustHostBridge/FrameGate.swift`
- `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`
- `apple/macos/Sources/CLingxiTrackA/lingxi_track_a_bridge.c`、`include/lingxi_track_a_bridge.h`、`include/module.modulemap`
- `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift`、`CandidateTheme.swift`
- `apple/macos/Tests/BridgeTests/BridgeTests.swift`
- `apple/macos/Tests/PanelGeometryTests/PanelGeometryTests.swift`

## 2. Swift gates（apple/macos）

- `swift build` → `Build complete!`，0 error / 0 warning。
- `swift test` → **83 tests / 0 failures**：
  - `PanelGeometryTests` 15（`CandidateGeometryTests` 7 + `CandidateClickTests` 4 + `CandidateThemeTests` 4）
  - `KeyEventNormalizerTests` 32
  - `HostSupportTests` 8
  - `ClientSessionTests` 8
  - `BridgeTests` 20（`RustHostBridgeTests` 7 + `FrameGateTests` 7 + `FrameSnapshotHighlightTests` 4 + `FrameSnapshotContractTests` 2）
- `PanelGeometryTests` 补 `import HostSupport`（用例引用 `SemanticEvent` 的 `.select` 等值比较，显式声明被测类型的来源模块）。

## 2b. 候选点击接线修复（2026-10-06，Task 4 收尾）

- **问题**：`InputController.init` 里 `MainActor.assumeIsolated { panel.onSelect = { [weak self] ... } }` 让主线程闭包捕获非 `Sendable` 的 `IMKInputController` self，Swift 6.4 region isolation 报 `sending 'self' risks causing data races`，`swift build` 阻断。
- **修复（无竞态，不用 `@unchecked Sendable`，不给 `InputController` 整体标 `@MainActor`）**：候选面板点击改为**通知桥**——`CandidatePanelController.installSelectNotificationBridge()` 安装的 `onSelect` 闭包只捕获 `@MainActor` 面板自身（隐式 `Sendable`）与 `UInt32` 值，发布 `CandidatePanelSelection.notificationName`（`object` = 面板、`userInfo[absoluteIndex]` = 绝对下标）；`InputController` 在 `super.init` 后用 selector 观察者 `addObserver(self, #selector(candidatePanelDidSelect(_:)), object: nil)` 接收，handler 用 `AS?` 反解回面板实例做身份校验后调既有 `selectCandidate(index:)`，`deinit` 移除观察者。
- **语义保持**：通知由主线程 `mouseDown` 同步发布，handler 同步抵达，仍走同一 D1 消费管线；点击仍是**绝对** `UInt32` 下标（`CandidateClick`）；D1 queue/process/apply/frameGate 不变。
- **新增/保留测试**：C1 纯 `highlightedRow`/`isHighlighted`（`FrameSnapshotHighlightTests` 4）；C2 `CandidateClick` 绝对下标（`CandidateClickTests` 4）；I1 `FrameGate` reset 种子基线（`FrameGateTests` +2）。
- 本次为 Task 4 补的最小回归测试（CandidateGeometry 本已支持任意 `visibleFrame`，故只加一条）：
  `testPlacementUsesSecondDisplayVisibleFrame` — 第二屏 `visibleFrame = CGRect(x:1600,y:0,w:1440,h:900)`，anchor `x=2980`（近右缘），断言 `placedAbove == false`、`frame.maxX == 3040`（clamp 到第二屏右缘）、`frame.minX >= 1600`。
- 未编写 AX / Reduce-Motion 的「假运行」测试（无 window server 无法运行）。

## 3. Rust gates（core）

- `bash /tmp/lingxi-cargo-guard.sh cargo clippy -p ffi --all-targets -- -D warnings` → `Finished`，exit 0。
- `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi` → **59 passed / 0 failed**（15 frame + 9 error + 5 + 14 + 13 + 3；较前代理记录的 14+13+3 已增长，全绿）。
- cbindgen deterministic check：`cbindgen --config crates/ffi/cbindgen.toml --crate ffi --output /tmp/lingxi_track_a_check.h`（cbindgen **0.29.4**，与 CI pin 一致），再 `diff` 对 `core/crates/ffi/include/lingxi_track_a.h` → **clean**；tracked header 未改动（`git diff` 为空）。生成器输出 4 条预期 `WARN: Skip`（`CHAR_MIN`/`CHAR_MAX`/`EMPTY_BYTES` 非 `pub`；`PANIC_HOOK_SERIAL` 非 `no_mangle`），与 committed 版本相同。
- C11 / C++17 header compile：`cc -std=c11 -Wall -Wextra -Werror -fsyntax-only` 与 `c++ -std=c++17 -Wall -Wextra -Werror -fsyntax-only` 编译包含 `core/crates/ffi/include/lingxi_track_a.h` 的 TU → 均 **OK**。

## 4. 已实现行为

- **borrowed pointer 深拷贝**：`RustFFIBackend.decode` 在**同一次 C 调用返回后、任何其他 `lx_host_*` 调用之前**，把 `LxFrame`/`LxPreedit`/`LxCandidate`/`LxBytes` 全部复制为 Swift 值类型；从不保存 C 指针。输入侧 `LxHostConfig`/`LxEvent` 与 `LxBytes.ptr` 在调用期内栈上存活，Rust 只读不保留。
- **D1 串行上下文**：`HostExecutionContext.shared` 专用串行队列（非主线程，qos `.userInteractive`）。`RustHostBridge` 所有 handle 调用经该队列串行；`performOnQueue` 用 `DispatchSpecificKey` 标记避免重入 `queue.sync` 死锁。类型保持非 `Sendable`，无 `@unchecked Sendable`。
- **no-op consume**：`FrameGate.shouldConsume` — 错误帧 reset 且返回 `false`；generation 未变 → `false`；generation 推进 → `true`。`InputController.handle` 仅在 `bridge.process` 返回非 nil 帧、`frame.error == nil`、且 `frameGate` 推进时才消费；边界 no-op / 无组成一律交还应用。
- **commit-before-marked**：`InputController.apply` 固定顺序 = `insertText(commit)` → `setMarkedText(frame.markedText)` → 面板 → `persistHint`。`FrameSnapshot.markedText` 过滤 `kind != .committed`；Committed 段只走面板内联回显（`panelEchoText`），绝不进 `setMarkedText`。
- **deactivate 序列**（固定）：`process(.reset)`（忽略返回帧）→ `frameGate.reset()` → `session.deactivate()` → 清 marked text（`""`，**不隐式提交**）→ `panel.hide()` → `persist()`。
- **secure input**：`SecureInputPolicy` 四不变量；`apply` 里 `bridge.setLearningEnabled(policy.learningEnabled)`；`!policy.panelShowsCompositionText` 时隐藏面板。ABI v1 无学习开关入口，故 `RustFFIBackend` 在 `persist` 层抑制写盘。
- **词库不可用**：生产 `RustHostBridge.init(config:)` 抛结构化 `BridgeError`，**绝不 `try?` 吞错**；`InputController` 保留 `bridgeError`，每会话只显示一次「词库不可用」，不消费按键、不写 marked text。

## 5. FrameGate generation / session 限制

- `core/crates/ffi/src/host.rs:324 create_impl` 在 `core/crates/ffi/src/host.rs:350` 硬编码运行时 `session_id: 0`，generation 从 0 起；没有宿主注入的 session id 驱动 frame store 的 session_id（`store.clear_with(session_id, ...)` 用的仍是该 0）。
- 因此 `FrameGate` **只以 generation 为键**：sessionId 在运行时恒为 0，无法用于跨会话闸门。Swift 侧 `ClientSession`/`InputController.sessionCounter` 维护自己的单调会话号，但**未**回传 Rust，故进程生命周期内 Rust `session_id` 恒 0。对消费判定无正确性影响（真实状态变化仍推进 generation），但 sessionId 目前不承载信息。

## 6. 覆盖边界 / 诚实推迟项

- **纯值 geometry 覆盖**：`CandidateGeometry`、`CandidateTheme` 以纯测试覆盖（不触 `NSScreen`/AppKit）。
- **AppKit 集成 deferred**：真实 `NSScreen.visibleFrame` 解析、多显示器 / Space、`panel.orderFrontRegardless()`、`NSAccessibilityElement` 树、Reduce Motion 实时查询（`NSWorkspace`）**未**被单元测试覆盖——推迟到 Task 5/6 手动 + 集成验收（spec §11.4 禁止以 mock 替代真实 macOS 26 验收）。未编写无法运行的 AX/Reduce-Motion 假测试。
- **staticlib / 真实 IME 注册 deferred**：`BridgeTests` 注入 fake `HostBackend`，无测试链接 Rust staticlib，也未向系统注册输入法。真实 input source 注册（系统设置 → 键盘 → 输入法）、TextEdit 打字、候选窗、截图 = Task 5/6。plan Task 4 Step 7（真实 macOS 26 手动启动）未执行。

## 7. 文档同步

- `progress.md` 更新：Task 4 implementation done with commit pending → 提交后 completed。保留历史条目。
- Task 4 **未**修改 plan/spec 文件。
