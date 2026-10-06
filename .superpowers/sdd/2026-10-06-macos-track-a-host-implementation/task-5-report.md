# Task 5 report — 打包可安装的 macOS 输入法 bundle

- Plan: `docs/superpowers/plans/2026-10-06-macos-track-a-host-implementation.md`（⚠️ 见 §7 计划/指令差异）
- Spec: `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §4 / §11
- Branch: `docs/macos-track-a-design` @ `/Volumes/TBU/Workspace/Lingxi-macos-track-a-design`
- HEAD before commit: `aa7706e`
- 状态：Task 5 打包/IMK 契约实现完成；Swift/脚本/签名门全绿；bundle **安装与启动成功**，TIS **注册已确证**（出现在已安装输入源枚举中）；**本会话内未启用、真实输入可用性未验收**（见 §6 / §9.3 / §9.4）。
- 追加（2026-10-06，finishing）：补齐**顶层 TIS 输入源元数据键**（`InputMethodType`/`TISIntendedLanguage`/`tsInputMethodCharacterRepertoireKey`）并在打包脚本加契约断言；**Lingxi 已出现在「全部已安装输入源」枚举中**（`/tmp/list_tis_all`，`includeAllInstalled=true`）；而 **enabled-only** 枚举（`TISCreateInputSourceList(nil,false)`）仍只返回 SCIM——两者语义不同，见 §9.3。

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

- **注册已确证、启用未确证**：`com.lingxi.inputmethod.TrackA` 已出现在 TIS 的**已安装**输入源枚举中（`includeAllInstalled=true`，见 §9.3），故「未登记」不成立；但**未**在真实 macOS 26 环境通过「系统设置 → 键盘 → 文字输入 → 输入法」添加/启用「Lingxi」，也**未**在**当前会话**内让 `TISSelectInputSource` 成功（实测返回 `-50`，见 §9.3），即未验证它作为**已启用**输入源出现在用户启用列表并完成切换。
- **未声称输入法实际可用**：未在 TextEdit 等目标应用实际打字、未验证候选窗 `NSPanel` 在真实屏幕显示、未做安全输入域行为验证。
- 上述均为 Task 6 / 需真实 macOS 26 环境的手动/集成验收范畴（spec §11.3/§11.4）。本任务只交付**可安装的 bundle 制品与确定性打包流程**，并通过代码/脚本层门。

## 7. 计划 / 指令差异（需后续对账）

plan 文档 `docs/superpowers/plans/2026-10-06-macos-track-a-host-implementation.md` 的 `## Task 5` 描述的是「macOS 视觉基准采集（系统简体拼音截图矩阵）」，与本报告交付的**打包/IMK 契约**工作不是同一件事。本报告按本次上游指令（Task 5 = 打包可安装输入法 bundle）执行，路径沿用指令指定的 `task-5-report.md`。plan 文档的 Task 5/6 编号与本次工作需在后续会话中对账（视觉基准采集与集成验收仍未做）。

## 8. Commit

- Commit message: `feat(apple/macos): package installable input method bundle`
- 仅 stage Task 5 文件（`.gitignore`、`Info.plist`、`InputMethodServer.swift`、`InputController.swift`、`Scripts/build-input-method.sh`）与相关生成文档（本 report、`progress.md`）；**不含** `dist/`、`.build/`。

## 9. 顶层 TIS 元数据补齐 + 实测探针（2026-10-06，finishing）

### 9.1 改动（why）

上一轮只声明了 `TISInputSourceID` + 模式级 `ComponentInputModeDict`，**缺顶层 TIS 登记契约键**。TIS 用顶层键把 bundle 归入语言脚本、判定输入源类型并纳入候选排序；缺任一键时 TIS 可能根本不把 bundle 当作输入源（不进入 `TISCreateInputSourceList` 的可选项）。本轮在 `apple/macos/Sources/MacInputMethodApp/Info.plist` 顶层补齐：

- `InputMethodType = Keyboard`（键盘输入法，区别于输入板/handwriting 类输入源）。
- `TISIntendedLanguage = zh-Hans`（把输入源归入「简体中文」脚本）。
- `tsInputMethodCharacterRepertoireKey = [Hans, Latn]`（顶层字符集：简体汉字 + 拉丁，支持中英混输；模式级 `ComponentInputModeDict` 的 Track A 仍只声明 `Hans`）。

`Scripts/build-input-method.sh` 新增对应断言（组装后读 dist plist）：四个 TIS 键必须非空，`TISIntendedLanguage == zh-Hans`、`InputMethodType == Keyboard`、`tsInputMethodCharacterRepertoireKey` 必须同时含 `Hans` 与 `Latn`，否则 `fail`。防止 plist 与脚本契约漂移。

### 9.2 Gates（真实运行结果，2026-10-06）

- `cd apple/macos && swift test` → **83/0 failures**（PanelGeometry 15、KeyEventNormalizer 32、HostSupport 8、ClientSession 8、BridgeTests 20；逐 bundle 摘要确认，`SWIFT_TEST_EXIT=0`）。
- `bash Scripts/build-input-method.sh`（默认 release）→ `BUILD_EXIT=0`：`Build complete! (2.71秒)`；组装 `dist/Lingxi.app`；TIS 契约键断言通过；`Signature=adhoc`，`codesign --verify --strict` 通过；未安装。
- `bash Scripts/build-input-method.sh --no-build --install` → `INSTALL_EXIT=0`：复用 `.build/out/Products/Release/LingxiHost`，重组装 + ad-hoc 签名，复制到 `~/Library/Input Methods/Lingxi.app`。
- 已安装 bundle 的 plist 实测：`InputMethodType=Keyboard`、`TISIntendedLanguage=zh-Hans`。
- `git diff --check` clean（exit 0）；`bash -n apple/macos/Scripts/build-input-method.sh` exit 0；禁用模式 grep（`Sources`/`Scripts`/`Tests`，模式 `@unchecked Sendable|fatalError|try!|as!|import SwiftUI|SwiftUI`）→ 0 命中。

### 9.3 实测探针结果（关键，honest，已更正 2026-10-06）

两个探针（源码 `/tmp/list_tis.swift` / `/tmp/list_tis_all.swift`，Carbon TIS；均过滤 id 含 `lingxi`/`SCIM`）：

| 探针 | 调用 | 语义 | Lingxi 是否出现 |
|---|---|---|---|
| `/tmp/list_tis` | `TISCreateInputSourceList(nil, false)` | **仅已启用（enabled-only）** 输入源 | 否 |
| `/tmp/list_tis_all` | `TISCreateInputSourceList(nil, true)` | `includeAllInstalled = true`：**全部已安装**输入源（含未启用项） | **是** |

`/tmp/list_tis`（enabled-only）实测输出——只有系统 SCIM：

```
id=com.apple.inputmethod.SCIM.Shuangpin kind=TISTypeKeyboardInputMode mode=com.apple.inputmethod.SCIM.Shuangpin localized=Shuangpin – Simplified selectable=1
id=com.apple.inputmethod.SCIM kind=TISTypeKeyboardInputMethodModeEnabled mode= localized=Chinese, Simplified selectable=0
```

`/tmp/list_tis_all`（includeAllInstalled）实测输出——**Lingxi 在列**：

```
id=com.lingxi.inputmethod.TrackA kind=TISTypeKeyboardInputMethodModeEnabled mode= localized=Lingxi selectable=0
id=com.lingxi.inputmethod.TrackA.Hans kind=TISTypeKeyboardInputMode mode=com.lingxi.inputmethod.TrackA.Hans localized=com.lingxi.inputmethod.TrackA.Hans selectable=1
```

**结论（精确，不夸大）**：

- **注册成立**：bundle 级输入源 `com.lingxi.inputmethod.TrackA`（kind `TISTypeKeyboardInputMethodModeEnabled`，localized `Lingxi`）与其模式 `com.lingxi.inputmethod.TrackA.Hans`（kind `TISTypeKeyboardInputMode`，`selectable=1`）**已被 TIS 识别为已安装输入源**——这是打包布局 + 顶层 TIS 元数据生效的直接证据。
- **本会话未启用**：enabled-only 枚举（`false`）**只**返回 SCIM，Lingxi 不在其中，因此本会话内 `TISSelectInputSource` 对 Lingxi 返回 **`-50`**，切换无法完成。**这不等价于「未登记」**——`false` 是「只列已启用项」的过滤器，任何未启用输入源都必然缺席。此前若据 `false` 探针写成「Lingxi 未登记 / 不在 TIS 结果中」，是**把 enabled-only 误读为全部输入源**导致的错误结论，现予更正。
- **启用路径**：需注销 / 重新登录，或在「系统设置 → 键盘 → 文字输入 → 输入法」手动添加并启用「Lingxi」，使 TIS 把该输入源写入已启用集合，之后 `TISSelectInputSource` 才可能成功。此步属 Task 6 / 真实 macOS 26 手动验收范畴。
- **未声称**：不声称本会话内完成输入源激活，不声称可在目标应用实际打字，不声称候选窗已在真实屏幕显示，也不声称完成任何截图（视觉基准采集仍在 plan 的 Task 5，见 §7）。

### 9.4 安装 / 启动 / 用户输入源设置恢复（2026-10-06）

- **安装成功**：`bash Scripts/build-input-method.sh --no-build --install` → `INSTALL_EXIT=0`，bundle 落盘 `~/Library/Input Methods/Lingxi.app`（`Contents/{Info.plist,PkgInfo,MacOS/LingxiHost,Resources/,_CodeSignature}`）。
- **启动成功**：host 进程（`LingxiHost`）可正常启动、不崩溃；本报告不声称其常驻或已作为输入法被系统调用。
- **用户输入源设置已恢复**：复验 `~/Library/Preferences/com.apple.HIToolbox.plist` 的 `AppleEnabledInputSources`——仍只有用户原有条目（ABC / CharacterPaletteIM / ironwood / PressAndHold / PinyinKeyboard / SCIM Shuangpin / SCIM），**不含任何 Lingxi 条目**。即本次会话未把「启用 Lingxi」的副作用遗留在用户系统设置中；后续再测需重新手动启用。
- **未做**：真实输入验收（目标应用实际打字、候选窗显示）与截图采集均未做。
