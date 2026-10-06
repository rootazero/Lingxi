# Task 3 report — apple/macos 宿主骨架

- Plan: `docs/superpowers/plans/2026-10-06-macos-track-a-host-implementation.md` Task 3（402-582）
- Spec: `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §4–§6 / §7.3 / §14
- Branch/worktree: `docs/macos-track-a-design` @ `/Volumes/TBU/Workspace/Lingxi-macos-track-a-design`
- Commit: `feat(macos): scaffold Track A host`
- 状态：Task 3 完成；Swift gate 全绿；Rust staticlib 链接留待 Task 4。

## 1. 本次新增/修改文件

新增：
- `apple/macos/Sources/HostSupport/HostExecutionContext.swift` — 专用串行 `DispatchQueue`（决策 D1）
- `apple/macos/Sources/HostSupport/KeyModifiers.swift`、`KeyStroke.swift`、`SemanticEvent.swift`
- `apple/macos/Sources/HostSupport/SecureInputPolicy.swift`、`SecureInputState.swift`
- `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift`（完整 §6.2 矩阵）
- `apple/macos/Sources/ClientSession/ClientSession.swift`（§5 状态机）
- `apple/macos/Sources/RustHostBridge/{RustHostBridge,FrameSnapshot,HostConfig}.swift`（Task 4 可编译存根）
- `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`（Task 4 可编译存根）
- `apple/macos/Sources/InputController/InputController.swift`、`InputMethodServer/InputMethodServer.swift`、`MacInputMethodApp/MacInputMethodApp.swift`、`MacInputMethodApp/Info.plist`
- `apple/macos/Tests/KeyEventNormalizerTests/KeyEventNormalizerTests.swift`（23 tests）
- `apple/macos/Tests/ClientSessionTests/{ClientSessionTests,MockTextInput}.swift`（8 tests）
- `apple/macos/Tests/HostSupportTests/HostSupportTests.swift`（8 tests）
- `apple/macos/Package.swift`（8 target：spec §4 的 7 职责模块 + `HostSupport`）

清理：`RustHostBridge` / `CandidatePanelController` 仅为 Task 4 可编译存根（无 C 符号、无 SwiftUI、无 `fatalError`/`TODO` 存根）。

## 2. 修复的编译/隔离问题（Swift 6.4 / macOS 27 SDK）

- `InputController.swift:77,124`：Swift 6.4 region isolation `sending 'self' risks causing data races`——`MainActor.assumeIsolated { panel.hide() }` 捕获非 Sendable `self`。修复：先把 `@MainActor` 的 `panel` 取出为局部量（全局 actor 隔离类型隐式 Sendable），闭包不再引用 `self`。
- `Tests/ClientSessionTests/MockTextInput.swift`：协议不匹配——`attributes(forCharacterIndex:lineHeightRectangle:)` 需 `Int`（原 `UInt`）；删除 `inMarkedRange`/`actualRange` 重复参数名警告。
- `Package.swift`：`Info.plist` 触发「unhandled file」警告——加 `exclude: ["Info.plist"]`。

## 3. 决策落地

- **D1 串行执行上下文**：固定为**专用串行 `DispatchQueue`**（`HostExecutionContext.shared`，label `com.lingxi.inputmethod.track-a.host`，qos `.userInteractive`），非主线程。宿主状态（`ClientSession`/`RustHostBridge`）只在该队列访问，UI 面板在主线程。不使用 `@unchecked Sendable`。
- **secure-input 策略**：`SecureInputPolicy` 冻结四条不变量——本地输入恒可用、网络恒关闭、安全输入关学习、安全输入抑制候选面板组成/候选文本（`InputController` 据此隐藏面板）。见 spec §7.3 更新。

## 4. Swift gates（apple/macos）

- `swift build` → `Build complete!`，0 error / 0 warning。
- `swift test` → `KeyEventNormalizerTests` 23 + `HostSupportTests` 8 + `ClientSessionTests` 8 = **39 tests / 0 failures**。
- 覆盖：§6.2 全矩阵（无修饰 printable Char、Backspace/Space/Enter/Escape、Select 1..9 仅 composition、MoveSelection、MovePage、Cmd/Ctrl/Option/Fn、Shift/CapsLock、Shift+Space、无 composition passthrough、Reset 不由键盘产生）；ClientSession activate/deactivate/generation/marked range + `MockTextInput.insertedTexts` 证 deactivate 不隐式 commit；SecureInputPolicy 四不变量；HostExecutionContext 串行探针 `maxInFlight == 1`。

## 5. 限制 / 后续

- `apple/macos` 尚未链接 `lingxi_track_a` staticlib（`RustHostBridge` 存根返回 `nil`，无有效帧 ⇒ 宿主不消费按键），**Task 4** 接入。
- **Rust target triple 修正**：plan Task 3 Step 3 原写 `-L core/target/aarch64-apple-macosx/release`，但 Rust 的 macOS triple 是 `aarch64-apple-darwin`（`aarch64-apple-macosx` 不是合法 Rust triple）。本机 `rustup target list --installed` 已含 `aarch64-apple-darwin`，故**无目标缺失限制**；仅路径字面按上述修正。已在 plan 中改注。
- Xcode 工程（`LingxiHost.xcodeproj`）Task 3 未建立——本任务 gate 为纯 SwiftPM；app bundle / scheme / 签名在 Task 4–5 补建。
- **消费判定（Task 4 必守）**：`InputController` 仅当 Rust status OK **且返回 frame 体现实际状态变化**（组成 / 候选 / 高亮 / 上屏任一改变）时才消费 `NSEvent`；边界 no-op（`Select`/`MoveSelection`/`MovePage` 越界）与无组成（数字 / `-` / `=` 无组成）Rust 虽返 OK 但状态不变 → **不消费并交还**目标应用。
- **桥接创建失败可见（Task 4 必守）**：`RustHostBridge` 创建失败必须保留 **structured error** 并在宿主侧显示「词库不可用」；**禁止 `try?` 静默吞错**（错误不得只塌成 `nil` / 空 frame 被无视）。

## 6. 文档同步

- plan「已知需用户决策的事项」第 2、4 项标记关闭；Global Constraints 串行上下文条目更新；Task 3 Files/Steps 更新（8 target、文件清单、`swift build`/`swift test`、`- [x]`）。
- spec §4 执行上下文约束更新为 D1；§7.3 secure input 补充面板抑制与策略实现约束。

## 7. Reviewer blocker 修复（2026-10-06）

- 问题：候选数字分支与 `-`/`=` 分支位于 `textModifiers` gate 之前，`Shift+1` / `CapsLock+1` / `Shift+-` / `Shift+=` 在有组成时被错误消费为 `Select` / `MovePage`（spec §6.2 要求 Shift/CapsLock 参与的可打印键**一律交还**）。
- 修复：`KeyEventNormalizer.swift` 候选数字分支与 minus/equal 分支各加 `guard stroke.modifiers.isDisjoint(with: textModifiers) else { return .passthrough }`；无修饰 / 仅 `.function` / 仅 `.numericPad` 的语义不变，Shift+Space、无修饰 printable 行为不变。
- 回归测试：新增 4 例（Shift+1、CapsLock+1、Shift+-、Shift+=，均带组成，期望 `.passthrough`）。KeyEventNormalizerTests 28→32；全量 44→48，0 failures。
- Gates：`swift build` 0 error / 0 warning；`swift test` 48/0；`git diff --check` 干净。
- Commit：`fix(macos): honor shifted candidate shortcuts`。
