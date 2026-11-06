# 灵犀 iOS L1 键盘实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 iOS 26 兼容范围内，交付以 iOS 27 为视觉/行为采集基线的 iPhone/iPad 竖屏 L1 中文键盘、主 App、全拼/小鹤双拼切换和两种 iPad 布局。

**Architecture:** 使用 Xcode project 承载主 App 与 `UIInputViewController` 键盘扩展，使用本地 SwiftPM package 承载 iOS 共享值类型、布局模型、纯测试逻辑和 Rust FFI bridge。Rust core/ffi 继续是跨平台通用层，iOS 不创建 Rust 分叉；UIKit、`UITextDocumentProxy`、触摸、布局、App Group 和扩展生命周期全部留在 Swift 宿主。只有实现验证证明宿主/FFI 无法承担时，才另行引入显式隔离的 Rust `platform-only` 模块。

**Tech Stack:** Swift 6.4、UIKit、SwiftPM、Xcode project、Swift Testing (`import Testing` / `@Test` / `#expect`)、Rust `ffi` staticlib、C ABI `lingxi_track_a.h`、iOS 26 deployment target、iOS 27 SDK/Simulator/真机验证。

**Spec:** `docs/superpowers/specs/2026-11-06-ios-l1-keyboard-design.md`

## Global Constraints

- Rust core 是全平台通用层；iOS 不复制拼音、候选、学习或提交语义，不新增 iOS 专用 Rust core 分叉。
- iOS 最低兼容/部署范围为 iOS 26；iOS 27 SDK/系统只作为首发视觉和行为采集基线。
- 首批只验收 iPhone/iPad 竖屏；iPad 紧凑布局和完整布局必须同时交付。
- 首批支持全拼和小鹤双拼；raw input、display/decoded 表示和回车上屏语义必须分离。
- 首批建立主 App + 键盘扩展；App Group 共享 `config.json`/L1 设置，学习数据写入扩展专用路径，主 App 不直接修改学习数据。
- 首批不实现云端 AI、L2、L3、语音、剪贴板读取或网络请求；未实现的语音/麦克风按钮隐藏。
- Emoji 候选只在 Rust L1 frame 实际提供数据时显示；没有数据时不保留空区域，不由 UI 伪造。
- 基础 VoiceOver 语义和动态字体/文字缩放进入首批验收；硬件键盘、横屏、浮动键盘、分屏/多窗口不进入首批发布验收，但必须安全降级。
- 不引入 KeyboardKit、TastyImitationKeyboard 或其他第三方 UI/键盘框架。
- 凭据不得使用 Keychain；本项目配置遵守 `config.json` 明文字段约束，不把 API key 放入源码、环境、日志或测试输出。
- Swift 新测试使用 Swift Testing；跨隔离边界的值类型使用 `Sendable`，可变宿主状态保持在明确的 `@MainActor`/生命周期边界内。
- Rust 层不联网、不调用 Apple API、不读时钟、不起线程；时间由 Swift 宿主以事件 `nowMs` 或维护调用注入。
- 所有新增 Swift 逻辑、宿主边界和关键用户流提供测试，并以 80% 以上覆盖率为目标/验收门槛。

## Review Focus

- **输入方案与 raw/display 分离：** 在全拼与小鹤双拼下，候选选择、回车和 marked text 不得把显示拼音当作 raw input；由 Task 2 的 frame/event 测试和 Task 4 的代理集成测试固定。
- **Rust frame 借用失效：** C ABI frame/字符串只能在下一次 handle 调用前读取，解码必须立即深拷贝；由 Task 2 的 fixture/FFI smoke 测试固定。
- **旧候选点击竞态：** 候选条更新后点击旧 generation/identity 不得提交错误文本；由 Task 4/Task 6 的 stale-event 测试固定。
- **iPad 两种布局与可用高度变化：** 紧凑/完整模式必须由 bounds/键盘高度选择，不能按设备名或截图像素硬编码；由 Task 5 的参数化布局测试和 Task 7 的 iOS 27 截图验收固定。
- **代理能力/系统环境退化：** `UITextDocumentProxy` 上下文为空、Full Access 关闭、暗色/动态字体/VoiceOver 或 iOS 26 API 差异不得破坏 L1；由 Task 4、Task 6 和 Task 7 的降级/设备测试固定。

---

### Task 1: 建立 iOS Xcode/SwiftPM/Rust 构建骨架

**Files:**
- Create: `apple/ios/Package.swift`
- Create: `apple/ios/LingxiIOS.xcodeproj/project.pbxproj`
- Create: `apple/ios/LingxiIOS.xcodeproj/xcshareddata/xcschemes/LingxiIOS.xcscheme`
- Create: `apple/ios/LingxiApp/Info.plist`
- Create: `apple/ios/LingxiApp/LingxiAppDelegate.swift`
- Create: `apple/ios/LingxiKeyboard/Info.plist`
- Create: `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift`
- Create: `apple/ios/LingxiIOS.entitlements`
- Create: `apple/ios/LingxiKeyboard/LingxiKeyboard.entitlements`
- Create: `apple/ios/Sources/CLingxiTrackA/include/lingxi_track_a.h`
- Create: `apple/ios/Sources/CLingxiTrackA/lingxi_track_a_bridge.c`
- Create: `apple/ios/Scripts/build-rust-ios.sh`
- Create: `apple/ios/Scripts/prepare-ios-resources.sh`
- Test: `apple/ios/Tests/LingxiIOSBuildTests/BuildConfigurationTests.swift`

**Interfaces:**
- Produces SwiftPM library targets `LingxiIOSShared`, `LingxiIOSRustBridge`, and `LingxiIOSLayout`, plus Swift Testing targets for each pure package target.
- Produces Xcode targets `LingxiApp`, `LingxiKeyboard`, and a local-package dependency on the iOS libraries.
- `build-rust-ios.sh` accepts an optional dictionary path and emits/validates `libffi.a` for `aarch64-apple-ios` and `aarch64-apple-ios-sim`; it must fail clearly if the Rust target or dictionary is unavailable.
- The C header wrapper includes the canonical `core/crates/ffi/include/lingxi_track_a.h`; it must not copy or fork ABI declarations.

- [ ] **Step 1: Write the failing build smoke test**

  Add `BuildConfigurationTests` with assertions over the checked-in project/package metadata: deployment target is `26.0`, the shared scheme includes both app and keyboard extension, the extension declares `NSExtensionPointIdentifier = com.apple.keyboard-service`, and no KeyboardKit/Tasty dependency is present.

- [ ] **Step 2: Run the test to verify it fails**

  Run: `xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO test`

  Expected: FAIL because the iOS project, targets, and package do not yet exist.

- [ ] **Step 3: Implement the project and package skeleton**

  Set `IPHONEOS_DEPLOYMENT_TARGET = 26.0`, Swift 6 strict concurrency, iOS 27 SDK-compatible settings, `group.com.lingxi.shared` entitlements, and placeholder app/extension entry points. Use UIKit rather than a third-party keyboard framework. Add package targets with no UIKit lifecycle code in the shared package.

- [ ] **Step 4: Implement the Rust build/resource scripts**

  `build-rust-ios.sh` must run the guarded project Cargo commands for `ffi` release builds on `aarch64-apple-ios` and `aarch64-apple-ios-sim`, then expose the archive path as `LINGXI_IOS_FFI_ARCHIVE`. `prepare-ios-resources.sh` must accept a caller-provided absolute `.lx` path, validate it as a regular file, and stage it into the keyboard extension resources without committing binary `.lx` data.

- [ ] **Step 5: Run the build smoke test to verify it passes**

  Run: `xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO test`

  Expected: PASS for metadata/build tests and a code-signed-disabled simulator build after the Rust archive and dictionary fixture are supplied.

- [ ] **Step 6: Commit the independently buildable skeleton**

  ```bash
  git add apple/ios
  git commit -m "feat: add iOS keyboard project skeleton"
  ```

### Task 2: Implement the iOS L1 value boundary and FFI bridge

**Files:**
- Create: `apple/ios/Sources/LingxiIOSShared/IOSInputScheme.swift`
- Create: `apple/ios/Sources/LingxiIOSShared/IOSInputEvent.swift`
- Create: `apple/ios/Sources/LingxiIOSShared/IOSFrame.swift`
- Create: `apple/ios/Sources/LingxiIOSShared/IOSHostError.swift`
- Create: `apple/ios/Sources/LingxiIOSRustBridge/IOSRustEngine.swift`
- Create: `apple/ios/Sources/LingxiIOSRustBridge/RustFFIEngine.swift`
- Create: `apple/ios/Sources/LingxiIOSRustBridge/FrameDecoder.swift`
- Create: `apple/ios/Sources/LingxiIOSRustBridge/FFIStatus.swift`
- Modify: `apple/ios/Package.swift`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/IOSInputEventTests.swift`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/IOSFrameTests.swift`
- Test: `apple/ios/Tests/LingxiIOSRustBridgeTests/FrameDecoderTests.swift`
- Test: `apple/ios/Tests/LingxiIOSRustBridgeTests/RustFFISmokeTests.swift`

**Interfaces:**
- `public enum IOSInputScheme: UInt32, Codable, Sendable` with `.quanpin = 0` and `.xiaohe = 1`.
- `public enum IOSInputEvent: Equatable, Sendable` with `.char(UInt8, nowMs: UInt64)`, `.backspace(nowMs:)`, `.space(nowMs:)`, `.enter(nowMs:)`, `.escape(nowMs:)`, `.select(index: UInt32, nowMs:)`, `.moveSelection(delta: Int16, nowMs:)`, `.movePage(delta: Int16, nowMs:)`, and `.reset(nowMs:)`.
- `public struct IOSPreeditSegment: Equatable, Sendable` contains `text` and `kind` (`committed`, `pending`, `raw`).
- `public struct IOSCandidate: Equatable, Sendable` contains `text`, `keySpan`, `kind`, `source`, `flags`, and computed `absoluteIndex`; emoji is a data property, not a UI placeholder.
- `public struct IOSCandidateIdentity: Equatable, Sendable` contains `sessionID`, `generation`, and `absoluteIndex`; candidate taps must carry this identity to the session boundary.
- `public struct IOSFrame: Equatable, Sendable` contains `generation`, `sessionID`, `[IOSPreeditSegment]`, `[IOSCandidate]`, `windowStart`, `highlight`, `displayPinyin`, `commit`, `hasMore`, `truncated`, `persistHint`, and optional `IOSFrameError`; it must expose `markedText`, `panelEchoText`, and `highlightedRow` as pure derived values.
- `@MainActor public protocol IOSRustEngine: AnyObject` with typed throws: `process(_ event: IOSInputEvent) throws(IOSHostError) -> IOSFrame`, `setScheme(_ scheme: IOSInputScheme) throws(IOSHostError) -> IOSFrame`, `maintain(nowMs: UInt64) throws(IOSHostError) -> IOSFrame?`, `persist() throws(IOSHostError)`, and `destroy()`.
- `public struct IOSRustHostConfiguration: Sendable` contains the validated absolute dictionary path, optional extension-owned learning path, scheme, page size, and disabled optional-resource flags used to construct v5 `LxHostConfig`. A missing/unwritable learning directory maps to the existing empty `learn_dir` ABI meaning (no learner), not failure to start L1. Resource absence is reported once at its owning boundary; callers do not revalidate a constructed configuration.
- `@MainActor public final class RustFFIEngine: IOSRustEngine` initializes as `init(configuration: IOSRustHostConfiguration) throws(IOSHostError)`, owns one opaque `lx_host` handle, and is the only iOS Swift type that calls C symbols. Task 3 maps persisted `IOSConfiguration` and `IOSResourcePaths` into this validated bridge configuration. All frame/preedit/candidate/error bytes are copied before the next C call.

- [ ] **Step 1: Write failing pure-value tests**

  Add tests for scheme ABI codes, event-to-`LxEvent` mapping including injected `nowMs`, `IOSFrame.markedText` excluding committed segments, `panelEchoText` combining committed text with `displayPinyin`, and `highlightedRow` rejecting underflow/out-of-window highlights.

- [ ] **Step 2: Run the pure tests to verify they fail**

  Run: `swift test --package-path apple/ios --filter LingxiIOSSharedTests`

  Expected: FAIL because the iOS package/types do not yet exist.

- [ ] **Step 3: Implement the value types and event encoder**

  Keep all types immutable. Map scheme codes exactly to `LxHostConfig.scheme`; encode unused `LxEvent` payload fields as zero; preserve raw input semantics by never deriving commit text from `displayPinyin`.

- [ ] **Step 4: Write failing frame-decoder tests**

  Build owned C-ABI fixtures for empty preedit, pending/raw/committed preedit segments, Chinese/emoji candidates, commit text, error frame, and stale/invalid candidate metadata. Assert that decoded values remain valid after the fixture storage is released or overwritten.

- [ ] **Step 5: Implement `FrameDecoder` and typed FFI errors**

  Validate `size`, `version`, candidate ABI version/stride, counts, null/length pairs, UTF-8, and enum values at the FFI boundary. Deep-copy all `LxBytes` before returning `IOSFrame`; never retain C pointers. Preserve Rust error stage/code/recoverability without logging input text.

- [ ] **Step 6: Write the live FFI smoke test**

  With a generated sample `.lx` and temporary learning directory, assert `create → process(char) → decode frame → setScheme(xiaohe) → maintain(nowMs) → persist → destroy` succeeds for both `aarch64-apple-ios-sim` and device archives at build time. The runtime test must also assert that a second call does not mutate the previously returned Swift frame.

- [ ] **Step 7: Implement `RustFFIEngine`**

  Use `lx_host_create` with current v5 `LxHostConfig`, absolute bundle dictionary path, extension-owned learning path, selected scheme, `page_size`, and disabled AI/emoji/English resources unless a real resource is supplied. Use `lx_host_process`, `lx_host_set_scheme` followed immediately by `lx_host_current_frame`, `lx_host_maintain`, `lx_host_persist`, and `lx_host_destroy` only through this class.

- [ ] **Step 8: Run bridge tests and build checks**

  Run: `swift test --package-path apple/ios` and `cd core && cargo test -p ffi --test frame --test decode --test host` using the project Cargo guard.

  Expected: PASS; no Rust source changes should be needed. If an actual platform-only Rust need appears, stop this task and amend the spec/plan before adding a target-gated module.

- [ ] **Step 9: Commit the common boundary and bridge**

  ```bash
  git add apple/ios
  git commit -m "feat: add iOS L1 Rust bridge"
  ```

### Task 3: Add App Group configuration, scheme settings, and resource paths

**Files:**
- Create: `apple/ios/Sources/LingxiIOSShared/IOSConfiguration.swift`
- Create: `apple/ios/Sources/LingxiIOSShared/AppGroupStore.swift`
- Create: `apple/ios/LingxiApp/SettingsViewController.swift`
- Create: `apple/ios/LingxiApp/SettingsModel.swift`
- Modify: `apple/ios/LingxiApp/LingxiAppDelegate.swift`
- Modify: `apple/ios/LingxiIOS.entitlements`
- Modify: `apple/ios/LingxiKeyboard/LingxiKeyboard.entitlements`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/AppGroupStoreTests.swift`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/IOSConfigurationTests.swift`

**Interfaces:**
- `public struct IOSConfiguration: Codable, Equatable, Sendable` with schema version, `scheme: IOSInputScheme`, `cloudApiKey: String?` reserved in the JSON schema but unused by this phase, and fail-closed defaults.
- `public protocol IOSConfigurationStore: Sendable` with `load() throws -> IOSConfiguration` and `save(_:) throws`; production implementation uses the App Group `config.json`, not Keychain/UserDefaults.
- `public struct IOSResourcePaths: Sendable` resolves the required extension-bundle dictionary and optional App Group extension-only learning directory. Missing/unreadable dictionary is an initialization error; missing/unwritable learning storage yields a reported nonpersistent L1 mode, not a keyboard startup failure. If App Group configuration is inaccessible, use a local extension configuration/default and keep both input schemes switchable inside the keyboard; never require Full Access for L1.

- [ ] **Step 1: Write failing configuration tests**

  Test missing/unknown schema and scheme values fall back to safe local defaults, valid `quanpin`/`xiaohe` round-trip without mutation, writes are atomic, an inaccessible App Group does not prevent L1 or scheme switching, and an invalid/empty learning path is reported then mapped to no learner before bridge creation.

- [ ] **Step 2: Run tests to verify they fail**

  Run: `swift test --package-path apple/ios --filter IOSConfigurationTests`

  Expected: FAIL because configuration types/store do not exist.

- [ ] **Step 3: Implement immutable config and App Group store**

  Use `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)`, atomic JSON writes, typed errors, and no credential service APIs. The extension reads configuration on activation; the main app writes only settings. Keep learning data in a separate extension-owned subdirectory and never let the main app write it.

- [ ] **Step 4: Write the settings UI test**

  Verify changing the scheme from quanpin to xiaohe invokes the store with a new value, preserves unrelated JSON fields, and does not instantiate a Rust engine or send a network request.

- [ ] **Step 5: Implement the minimal UIKit settings screen**

  Provide two native controls for 全拼/小鹤双拼, a keyboard enablement/use guide, and a local diagnostic status. Do not add AI, cloud, voice, clipboard, or API-key editing UI in this phase.

- [ ] **Step 6: Run configuration and app build tests**

  Run: `swift test --package-path apple/ios --filter 'IOSConfigurationTests|AppGroupStoreTests'` and `xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build`.

  Expected: PASS; entitlements contain the same App Group identifier for app and extension.

- [ ] **Step 7: Commit configuration and settings**

  ```bash
  git add apple/ios
  git commit -m "feat: add iOS input settings and app group storage"
  ```

### Task 4: Implement the keyboard extension lifecycle and text-proxy transaction boundary

**Files:**
- Create: `apple/ios/LingxiKeyboard/KeyboardSession.swift`
- Create: `apple/ios/LingxiKeyboard/TextDocumentProxyAdapter.swift`
- Create: `apple/ios/LingxiKeyboard/KeyboardActionResolver.swift`
- Modify: `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift`
- Test: `apple/ios/Tests/LingxiKeyboardTests/KeyboardSessionTests.swift`
- Test: `apple/ios/Tests/LingxiKeyboardTests/TextDocumentProxyAdapterTests.swift`
- Test: `apple/ios/Tests/LingxiKeyboardTests/KeyboardActionResolverTests.swift`
- Modify/test: `apple/ios/Sources/LingxiIOSShared/IOSConfiguration.swift` and its existing tests: shared errors describe failure only; effective fallback copy belongs to the caller (Task 3 minor review follow-up).

**Interfaces:**
- `@MainActor final class KeyboardSession` owns one `IOSRustEngine`, current `IOSFrame`, session generation guard, and proxy transaction state.
- `@MainActor protocol TextDocumentProxying` abstracts real `UITextDocumentProxy` operations: `insertText(_:)`, `setMarkedText(_:selectedRange:)`, `unmarkText()`, `deleteBackward()`, `documentContextBeforeInput`, `documentContextAfterInput`, `documentIdentifier`, `hasText`, `enablesReturnKeyAutomatically`, and `returnKeyType`. These text writes return `Void`; do not invent successful-write acknowledgements, retries or arbitrary forward-deletion APIs. Input-mode switching is an injected controller-owned action (`advanceToNextInputMode` / `handleInputModeList`), not a proxy method. Capture session/document identity to distinguish actual context changes from callbacks caused by the extension's own writes.
- `@MainActor struct KeyboardActionResolver` exposes `resolveReturnAction(proxy: any TextDocumentProxying, hasComposition: Bool) -> KeyboardReturnAction`, distinguishing `.return`, `.search(enabled:)`, and `.unsupported`. Honor public host `enablesReturnKeyAutomatically` (default false): disable Search only when that trait is true, host hasText is false and there is no active composition. Nil document context is unknown, not empty. Keep the returned action as a pure value for later layout, with no UIKit/proxy object leaking into the layout model.
- `struct KeyboardCandidateToken: Equatable, Sendable` contains `engineEpoch: UInt64` and `identity: IOSCandidateIdentity`; `KeyboardSession` advances its host-owned epoch on engine recreation/document-session replacement. Preserve Rust `sessionID` exactly: current Track A creation initializes it to zero, so it is not a unique handle lifetime identifier.
- `KeyboardSession.select(candidate: KeyboardCandidateToken, nowMs: UInt64)` accepts a candidate only when the host epoch matches, the underlying `sessionID`/`generation` match the current frame, and `absoluteIndex` is within that frame's visible window; otherwise it returns a typed stale-event error without calling Rust or the proxy. Pin a regression where an old and a recreated engine both return sessionID zero, the same generation and index, yet the old token is rejected.
- `KeyboardSession.handle(_:)` routes events to Rust and applies only frames with `error == nil`: commit first through `insertText`, then marked text from `frame.markedText`; it never uses `displayPinyin` for commit and never reads the whole document.

- [ ] **Step 1: Write failing proxy/session tests**

  Test ordinary text uses Return, search context uses Search, empty search is disabled only with host automatic enablement, nil context does not disable known text/composition, commit is inserted exactly once, an error frame does not commit or update marked text, committed preedit is never sent to `setMarkedText`, and a stale frame is ignored. Include idle Backspace/Space/Return document edits versus composing Rust events, cancellation of owned marked text, and same-generation/index candidate tokens rejected after host epoch replacement.

- [ ] **Step 2: Run tests to verify they fail**

  Run: `xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS -destination 'platform=iOS Simulator' -only-testing:LingxiKeyboardTests test CODE_SIGNING_ALLOWED=NO`

  Expected: FAIL because the session/proxy boundary does not exist.

- [ ] **Step 3: Implement the proxy adapter and action resolver**

  Keep UIKit proxy calls behind `TextDocumentProxying`. Resolve Search from `returnKeyType`/validated context, not from a hardcoded blue button. Treat nil/empty context and unsupported proxy behavior as explicit capability states.

- [ ] **Step 4: Implement `KeyboardSession` and controller lifecycle**

  Create the Rust host in `viewDidLoad`/activation using `IOSResourcePaths`, load configuration, reset on input-context changes, persist on deactivation/termination hints, and destroy on teardown. Increment/validate session identity so old frames and old candidate clicks cannot affect the new session.

- [ ] **Step 5: Run the focused and integration tests**

  Run: `xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS -destination 'platform=iOS Simulator' -only-testing:LingxiKeyboardTests test CODE_SIGNING_ALLOWED=NO`.

  Expected: PASS; tests must also assert that Full Access is not required for the L1 path and no network/provider object is constructed.

- [ ] **Step 6: Commit the host transaction boundary**

  ```bash
  git add apple/ios
  git commit -m "feat: add iOS keyboard host session"
  ```

### Task 5: Implement measured iPhone/iPad portrait layout models

**Files:**
- Create: `apple/ios/Sources/LingxiIOSLayout/KeyboardTraits.swift`
- Create: `apple/ios/Sources/LingxiIOSLayout/KeyboardLayoutMode.swift`
- Create: `apple/ios/Sources/LingxiIOSLayout/KeyboardKey.swift`
- Create: `apple/ios/Sources/LingxiIOSLayout/KeyboardLayout.swift`
- Create: `apple/ios/Sources/LingxiIOSLayout/CandidateStripLayout.swift`
- Create: `apple/ios/Sources/LingxiIOSLayout/KeyboardGeometry.swift`
- Test: `apple/ios/Tests/LingxiIOSLayoutTests/KeyboardLayoutTests.swift`
- Test: `apple/ios/Tests/LingxiIOSLayoutTests/CandidateStripLayoutTests.swift`

**Interfaces:**
- `public enum KeyboardLayoutMode: Equatable, Sendable { case iPhonePortrait, iPadCompactPortrait, iPadFullPortrait, unsupported }`.
- `public struct KeyboardTraits: Equatable, Sendable` captures idiom, portrait bounds, safe area, available height, light/dark, contrast, content size category, and input context.
- `public struct KeyboardKeyLayout: Equatable, Sendable` contains action, visual frame, hit frame, accessibility frame, label, enabled state, and accessibility identifier.
- `public struct KeyboardLayout: Equatable, Sendable` exposes `mode`, ordered rows, bottom actions, and `candidateStripFrame`; `KeyboardLayout.make(traits:frame:)` is pure and deterministic.
- `public struct CandidateStripLayout: Equatable, Sendable` maps candidate identities to single-row cells and a collapse/expand affordance without reordering Rust candidates.

- [ ] **Step 1: Write parameterized failing layout tests**

  Cover iPhone portrait, iPad compact portrait, iPad full portrait, light/dark, safe-area insets, small/large content size categories, search/return action labels, and insufficient/unsupported bounds. Assert both iPad modes are distinct, all hit frames stay within usable bounds, and candidate order equals frame order.

- [ ] **Step 2: Run layout tests to verify they fail**

  Run: `swift test --package-path apple/ios --filter LingxiIOSLayoutTests`

  Expected: FAIL because layout types and mode selection do not exist.

- [ ] **Step 3: Implement the pure geometry model**

  Select mode from idiom and measured bounds/available height, never from device model or screenshot filename. Keep iPhone and iPad geometry separate; define compact/full iPad rows explicitly; derive visual, hit, and accessibility rectangles from one immutable model. Do not hardcode screenshot pixel dimensions.

- [ ] **Step 4: Implement candidate strip and action-key geometry**

  Keep a stable single-row candidate strip height in empty/preedit states, map only actual Rust candidates including actual emoji candidates, and derive Return/Search enabled state from the action resolver input.

- [ ] **Step 5: Run tests and record the iOS 27 measurement inputs**

  Run: `swift test --package-path apple/ios --filter LingxiIOSLayoutTests`.

  Expected: PASS. Record logical-point measurements, device/simulator model, scale, SDK, trait collection, and source screenshots in `docs/eval/2026-11-06-ios27-keyboard-baseline.md`; do not call them Apple constants unless measured from the target system.

- [ ] **Step 6: Commit the layout model**

  ```bash
  git add apple/ios docs/eval/2026-11-06-ios27-keyboard-baseline.md
  git commit -m "feat: add iOS portrait keyboard layouts"
  ```

### Task 6: Render the keyboard, route touches, and add accessibility semantics

**Files:**
- Create: `apple/ios/LingxiKeyboard/KeyboardRootView.swift`
- Create: `apple/ios/LingxiKeyboard/KeyboardKeyView.swift`
- Create: `apple/ios/LingxiKeyboard/CandidateStripView.swift`
- Create: `apple/ios/LingxiKeyboard/KeyboardInteractionRouter.swift`
- Create: `apple/ios/LingxiKeyboard/KeyboardAccessibility.swift`
- Modify: `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift`
- Test: `apple/ios/Tests/LingxiKeyboardTests/KeyboardInteractionRouterTests.swift`
- Test: `apple/ios/Tests/LingxiKeyboardTests/KeyboardAccessibilityTests.swift`

**Interfaces:**
- `@MainActor final class KeyboardInteractionRouter` converts key/candidate gestures into `IOSInputEvent` or host-only actions; it is the only UI event entry point.
- `@MainActor final class KeyboardRootView: UIView` is the keyboard canvas and consumes `KeyboardLayout`, `IOSFrame`, and injected router; it does not call `UITextDocumentProxy` or C ABI symbols. Follow project constitution §8: lightweight value keys, custom touch routing and pooled `CAShapeLayer` key bubbles; `KeyboardKeyView.swift` holds drawing helpers, not a UIKit control/view per key. The containing app settings may use native controls, but the keyboard itself must not be a stack of system buttons.
- `KeyboardAccessibility.makeElements(from:)` derives VoiceOver elements and actions from the same `KeyboardKeyLayout`/candidate geometry used for rendering and hit testing.

- [ ] **Step 1: Write failing interaction/accessibility tests**

  Test every key action maps to exactly one event, Globe calls `advanceToNextInputMode`, mic/voice controls are absent, candidate taps carry the current absolute identity/generation, old candidates are rejected, and accessibility labels/frames match layout frames.

- [ ] **Step 2: Run tests to verify they fail**

  Run: `xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS -destination 'platform=iOS Simulator' -only-testing:LingxiKeyboardTests test CODE_SIGNING_ALLOWED=NO`

  Expected: FAIL because the views/router/accessibility implementation does not exist.

- [ ] **Step 3: Implement UIKit rendering**

  Use system semantic colors/materials and trait collection for light/dark; use system fonts with bounded layout recalculation for dynamic type. Render candidate strip above keys, use actual Rust candidate data only, and keep no empty Emoji or microphone region.

- [ ] **Step 4: Implement the unified interaction router**

  Route letters, delete, space, enter/search, scheme layer switches, candidate selection, candidate expansion/collapse, and Globe through the host/session boundary. View code must not invoke `insertText`, `setMarkedText`, or `deleteBackward` directly.

- [ ] **Step 5: Implement VoiceOver and safe degradation**

  Supply stable labels, values, actions, and focus order for keys and candidates. For iOS 26 API differences, use availability checks at the UIKit boundary; unsupported horizontal/floating/split shapes render a deterministic supported fallback or disable interaction without corrupting L1 state.

- [ ] **Step 6: Run focused tests and simulator build**

  Run: `xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS -destination 'platform=iOS Simulator' -only-testing:LingxiKeyboardTests test CODE_SIGNING_ALLOWED=NO`.

  Expected: PASS; the extension builds without KeyboardKit/Tasty dependencies and no view contains a direct proxy write path.

- [ ] **Step 7: Commit the keyboard UI and interaction layer**

  ```bash
  git add apple/ios
  git commit -m "feat: add iOS keyboard UI and input routing"
  ```

### Task 7: Exercise real iOS 26/27 lifecycle, visual parity, and memory gates

**Files:**
- Create: `apple/ios/Scripts/run-ios-gates.sh`
- Create: `apple/ios/Tests/LingxiIOSIntegrationTests/KeyboardFlowIntegrationTests.swift`
- Create: `docs/eval/2026-11-06-ios27-keyboard-baseline.md`
- Modify: `docs/superpowers/specs/2026-11-06-ios-l1-keyboard-design.md` only if a measured behavior requires a dated spec correction before implementation changes

**Interfaces:**
- `run-ios-gates.sh` runs package tests, Rust FFI target checks, simulator build/test, and resource/entitlement checks; it must summarize failures without hiding command exit codes.
- Integration tests exercise the same `KeyboardSession` with a fake proxy and fake engine for normal text, search, full/half composition, both schemes, candidate selection, deletion, reset, and stale frames.

- [ ] **Step 1: Write failing integration/gate tests**

  Cover normal text and Spotlight/search contexts, full Access on/off, light/dark, iPhone portrait, iPad compact portrait, iPad full portrait, extension recreation, scheme switching, and a Rust handle persist/destroy sequence. Add assertions that no network client, voice recorder, clipboard reader, or cloud provider is constructed.

- [ ] **Step 2: Run the tests to verify they fail**

  Run: `apple/ios/Scripts/run-ios-gates.sh --simulator`.

  Expected: FAIL until the full host/UI/resources are wired and the Rust archives/dictionary fixture are available.

- [ ] **Step 3: Implement the gate script and integration fixtures**

  Use the project Cargo guard for Rust commands, `swift test --enable-code-coverage`, `xcodebuild` with `CODE_SIGNING_ALLOWED=NO` for simulator tests, and explicit checks for App Group identifiers, extension point metadata, absence of forbidden Keychain/API symbols, and absence of third-party keyboard dependencies.

- [ ] **Step 4: Capture iOS 27 visual baselines**

  On one iPhone and one iPad, capture ordinary text and search fields in light/dark modes; capture both iPad portrait layouts. Compare structure, logical-point geometry, font baseline, material/color, action-key state, and candidate order against the native keyboard. Store only metadata/approved screenshots under the evaluation path; do not commit generated `.lx` resources.

- [ ] **Step 5: Run iOS 26 compatibility checks**

  Repeat behavior tests on an iOS 26 simulator/device. Verify all iOS 27-only APIs are availability-gated, the L1 path remains usable with Full Access disabled, and the known deferred modes degrade without stale text or crash.

- [ ] **Step 6: Measure performance and extension memory**

  Record input handling and first-candidate visibility as P50/P95/P99, plus extension peak memory/termination recovery. Do not claim the project’s performance baseline until measured on the selected real devices.

- [ ] **Step 7: Run the complete gate**

  Run: `apple/ios/Scripts/run-ios-gates.sh --simulator`, then the documented iOS 26/iOS 27 device matrix manually.

  Expected: all automated checks pass; all deferred features are explicitly marked deferred; any visual mismatch is either fixed or recorded with a dated rationale.

- [ ] **Step 8: Commit integration and evaluation records**

  ```bash
  git add apple/ios docs/eval
  git commit -m "test: add iOS keyboard integration gates"
  ```

### Task 8: Final review and completion verification

**Files:**
- Modify: any implementation files identified by the final review
- Test: all iOS package, Xcode, Rust FFI, and device-gate test targets

**Interfaces:**
- No new product interface; this task verifies the exact interfaces produced by Tasks 1–7.

- [ ] **Step 1: Run formatting and static checks**

  Run Swift formatting/lint checks configured for the repository, `swift test --package-path apple/ios --enable-code-coverage`, and the project Rust `cargo fmt --all --check`/`cargo clippy` gates without changing unrelated code.

- [ ] **Step 2: Run the full automated build/test matrix**

  Run the iOS gate script, `xcodebuild` simulator tests, and `cargo test -p ffi`/target checks under the project lock/guard. Expected: green output with coverage reported and no unverified performance claim.

- [ ] **Step 3: Review the diff for boundary violations**

  Verify no macOS AppKit/IMK type enters iOS shared targets, no UIKit type enters Rust, no UI directly writes the text proxy, no cloud/voice/clipboard path is constructed, and no keychain API or secret appears.

- [ ] **Step 4: Run the final independent code review**

  Use the repository code-review workflow on the complete worktree diff; resolve all CRITICAL/HIGH findings and rerun the affected tests.

- [ ] **Step 5: Commit only after verification**

  Run the required verification workflow immediately before any final commit. Use conventional commit messages and do not commit generated `.lx` binaries, credentials, or unverified screenshots.
