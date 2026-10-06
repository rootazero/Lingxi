# Task 5 report — 打包可安装的 macOS 输入法 bundle

- Plan: `docs/superpowers/plans/2026-10-06-macos-track-a-host-implementation.md`（⚠️ 见 §7 计划/指令差异）
- Spec: `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §4 / §11
- Branch: `docs/macos-track-a-design` @ `/Volumes/TBU/Workspace/Lingxi-macos-track-a-design`
- HEAD before commit: `aa7706e`
- 状态：Task 5 打包/IMK 契约实现完成；Swift/脚本/签名门全绿；**真实 TIS 注册与系统输入法可用性未验证**（见 §6）。

## 1. 本次文件（Task 5）

修改：
- `.gitignore`（新增 `/apple/macos/.build/`、`/apple/macos/dist/`；保留原有全部规则与用户改动，未删除任何现有条目）
- `apple/macos/Sources/MacInputMethodApp/Info.plist`（补齐 IMK/TIS 契约键，见 §3）
- `apple/macos/Sources/InputMethodServer/InputMethodServer.swift`（连接名解析改为 `InputMethodConnectionName` 优先，回退 `InputMethodServerName` 再回退 `defaultServerName`；`defaultServerName` 改为 `com.lingxi.inputmethod.TrackA_Connection`）
- `apple/macos/Sources/InputController/InputController.swift`（加 `@objc(LingxiInputController)`，固定 ObjC 运行时名，避免依赖 Swift 模块名）

新增（可执行）：
- `apple/macos/Scripts/build-input-method.sh`（`chmod +x` 已设，权限 `-rwxr-xr-x`）

## 2. Gates（真实运行结果）

均在 `apple/macos/` 下执行：

- `swift build` → `Build complete!`，0 error / 0 warning。
- `swift test` → **83/0 failures**（PanelGeometry 15、KeyEventNormalizer 32、HostSupport 8、ClientSession 8、BridgeTests 20 = RustHostBridge 7 + FrameGate 5 + FrameSnapshot 2 + FrameSnapshotHighlight 4 + CandidateClick 4，与 Task 4 记录一致；无新增 Swift 测试——本任务是打包，不是逻辑变更）。
- `bash Scripts/build-input-method.sh`（默认 release）→ `SCRIPT_EXIT=0`：
  - `swift build -c release` `Build complete! (3.38秒)`；
  - 组装 `apple/macos/dist/Lingxi.app`，布局 `Contents/{Info.plist,PkgInfo,MacOS/LingxiHost,Resources/}`；
  - `plutil -lint` 通过；脚本内置必需键断言 + 连接名/可执行名漂移断言全部通过；
  - `codesign --force --sign - --timestamp=none` → `Signature=adhoc`，`codesign --verify --strict` 通过；
  - 输出末尾给出安装说明（未 `--install`，即未复制到 `~/Library/Input Methods/`）。
- `git diff --check` → clean（exit 0）。
- 禁用模式 grep（`apple/macos/{Sources,Scripts,Tests}`，模式 `@unchecked Sendable|fatalError|try!|as!|import SwiftUI|SwiftUI`）→ 仅命中 6 处**注释**（说明"为何不用 `@unchecked Sendable`/不用 SwiftUI"），无任何实际使用。无第三方 UI 依赖。
- `.gitignore` 生效验证：`git check-ignore apple/macos/dist apple/macos/.build` 两者均命中。

产物核对（`dist/Lingxi.app/Contents/Info.plist` 实际读出）：
- `InputMethodConnectionName = com.lingxi.inputmethod.TrackA_Connection`
- `InputMethodServerControllerClass = LingxiInputController`
- `CFBundlePackageType = APPL`
- `NSPrincipalClass = NSApplication`
- `CFBundleExecutable = LingxiHost`
- `CFBundleIdentifier = com.lingxi.inputmethod.TrackA`

## 3. IMK contract：为什么是 APPL / NSApplication / InputMethodServerControllerClass

macOS 输入法（InputMethodKit + TIS）对 bundle 的硬契约（依据 Apple IMKFR（Input Method Kit Framework Reference）Table 3-1、InputMethodKit 文档，及 rime/squirrel、vChewing 的实际 `resources/Info.plist`）：

- **`CFBundlePackageType = APPL`**：输入法必须是 `.app` 应用 bundle（`APPL`）。`BNDL` 是**可加载 bundle**（可插拔组件、插件）的包类型，TIS 只把 `APPL` bundle 当作输入源（input source）扫描/注册。→ **用户最初的文字若写 `BNDL`，与 IMK contract 冲突，必须用 `APPL`。**
- **`NSPrincipalClass = NSApplication`**：应用主体类是 AppKit 的 `NSApplication`（输入法宿主是一个后台 agent 应用，`LSUIElement=true` 无 Dock）。**IMK 输入控制器类不是 `NSPrincipalClass`**——它由独立的 `InputMethodServerControllerClass` 键指定。→ **用户最初的文字若把控制器类名放进 `NSPrincipalClass`，与 IMK contract 冲突：`NSPrincipalClass` 应为 `NSApplication`，控制器类名应放 `InputMethodServerControllerClass`（本项目值 `LingxiInputController`）。**
- **`InputMethodConnectionName`**（IMK 标准键，macOS 10.7+ 约定值 `<bundle id>_Connection`）必须与运行时 `IMKServer(name:bundleIdentifier:)` 的连接名**完全一致**，否则 TIS 无法经 NSConnection 建立连接。
- **`InputMethodServerControllerClass`**：`IMKInputController` 子类的 ObjC 运行时类名。源码用 `@objc(LingxiInputController)` 固定，避免依赖 Swift mangled 模块名。
- **TIS 相关键**：`TISInputSourceID`、`ComponentInputModeDict`（`tsInputModeListKey`/`tsVisibleInputModeOrderedArrayKey`），声明简体全拼单一模式（`zh-Hans`）。

其它非冲突但必需的键：`LSUIElement=true`（后台 agent；**不用 `LSBackgroundOnly`**，否则一切窗口被禁，候选 `NSPanel` 无法显示）、`CFBundleSignature=????`、`PkgInfo` 内容 `APPL????`。

**注意**：`Info.plist` 中"用户最初的 BNDL/NSPrincipalClass 文字"是本次会话上游给出的设计文字；仓库 `docs/` 与 `.superpowers/` 内无 `BNDL` 字样（已 grep 确认），故本报告的冲突说明针对的是该上游文字与 IMK contract 的冲突，而非仓库既有文档。

## 4. 为什么用 deterministic packaging script（SwiftPM no-app）

SwiftPM（`Package.swift`）**没有 `.app` 产物类型**——只能声明 executable / library target，`swift build` 产出的是裸可执行文件 `LingxiHost`，不会组装 `.app` bundle，也不会写 `Info.plist`/`PkgInfo`/签名。而 macOS 输入法必须是 `CFBundlePackageType=APPL` 的 `.app`。

因此确定性的做法只能是「**SwiftPM 负责编译/链接 + shell 脚本负责按固定布局组装 bundle、写 Info.plist、ad-hoc 签名**」：
- 脚本 `Scripts/build-input-method.sh` 全程离线、可重复（每次先 `rm -rf` 旧 bundle 再重建）；
- 链接 `core/target/release/libffi.a`（Package.swift 固定 archive 全路径）；缺失时明确报错并提示 `cargo build -p ffi --release`；
- 组装后做 `plutil -lint` + 必需键断言 + 连接名/可执行名一致性断言，防止脚本与源码漂移；
- ad-hoc `codesign`（TIS 只加载已签名 bundle）；
- `--install` 可选复制到 `~/Library/Input Methods/`。

## 5. 未做 / 不做

- **未执行 `--install`**，即未把 bundle 复制进 `~/Library/Input Methods/`。
- Task 6 不做（按指令）。未调用任何 agents。

## 6. 明确**未**声称的验证

- **未声称真实 TIS 注册已验证**：没有在真实 macOS 26 环境通过「系统设置 → 键盘 → 文字输入 → 输入法」添加/激活「Lingxi」，也未验证 `TISRegisterInputSource`/`TISSelectInputSource` 成功、输入源出现在列表中。
- **未声称输入法实际可用**：未在 TextEdit 等目标应用实际打字、未验证候选窗 `NSPanel` 在真实屏幕显示、未做安全输入域行为验证。
- 上述均为 Task 6 / 需真实 macOS 26 环境的手动/集成验收范畴（spec §11.3/§11.4）。本任务只交付**可安装的 bundle 制品与确定性打包流程**，并通过代码/脚本层门。

## 7. 计划 / 指令差异（需后续对账）

plan 文档 `docs/superpowers/plans/2026-10-06-macos-track-a-host-implementation.md` 的 `## Task 5` 描述的是「macOS 视觉基准采集（系统简体拼音截图矩阵）」，与本报告交付的**打包/IMK 契约**工作不是同一件事。本报告按本次上游指令（Task 5 = 打包可安装输入法 bundle）执行，路径沿用指令指定的 `task-5-report.md`。plan 文档的 Task 5/6 编号与本次工作需在后续会话中对账（视觉基准采集与集成验收仍未做）。

## 8. Commit

- Commit message: `feat(apple/macos): package installable input method bundle`
- 仅 stage Task 5 文件（`.gitignore`、`Info.plist`、`InputMethodServer.swift`、`InputController.swift`、`Scripts/build-input-method.sh`）与相关生成文档（本 report、`progress.md`）；**不含** `dist/`、`.build/`。
