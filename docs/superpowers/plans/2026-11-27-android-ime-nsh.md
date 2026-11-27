# 灵犀 Android 系统输入法实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — 在 Android 的第三方编辑器里实现可启用、可切换、可离线使用的灵犀输入法，并用 NSH 管理设置和词库。

**Architecture** — `platform-only/android` 承载原生 IME、Kotlin 宿主和 JNI。`nsh/mobile` 承载管理页。两端访问同一应用私有设置与词库，L1 输入路径通过现有 `ffi` 静态库复用 `core`。

**Tech Stack** — Android API 26+，Kotlin，Gradle 9.3.1、AGP 9.1.0 的内置 Kotlin、JDK 25、compile/target API 36、NDK 28.2.13676358、Rust 1.99.1、NSH 0.6.0、Kotlin/JVM 测试和 Android instrumentation。

**Spec** — [Android 系统输入法与 NSH 管理界面](../specs/2026-11-27-android-ime-nsh-design.md)

## 全局约束

- 支持 `x86_64` 和 `arm64-v8a`，最低 API 26。禁止提交或将官方词库、扩展词库和辅助码表放入 APK。
- NSH 渲染管理页，原生 Kotlin 渲染系统键盘。交互时只有 Android 编辑器适配器调用 `InputConnection`。
- 普通文本框允许组合。禁学标志下保持组合能力，学习默认关闭。敏感、非文本或无法确认类型的目标只走适用的直接输入。整个 L1 路径离线运行。
- 保持 iOS 的全拼、双拼、九宫格、候选冻结和 raw 回车语义。实现范围以设计文档为准，不引入 AI、语音或 Play 发布依赖。
- 阶段提交仅包含该阶段通过验证的文件。Android 工具链、已下载二进制、AVD 和调试数据放在仓库之外或忽略目录。

## 易漏场景

- 用户切到另一编辑器后点上一帧候选，两个编辑器内容都应维持原状。任务 2。
- 词库更新失败或设置保存被中断，旧资源和旧快照仍可用。任务 4。
- 带 `IME_FLAG_NO_PERSONALIZED_LEARNING` 的正常文本能上屏，第二次会话没有仍在持久层的学习变化。任务 2 和 4。
- 九宫格半途确认和双拼回车的原码行为不同，两种布局在切换后仍按各自规则运行。任务 3。
- 混合 Unicode、外部选区变化及 Android 恢复进程时，退格或新组合不能破坏宿主已有文本。任务 2 和 5。

## Task 1 — 构建基线与 NSH Android 管理入口

**文件** — 创建 `platform-only/android/settings.gradle.kts`、`platform-only/android/build.gradle.kts`、`platform-only/android/gradle/wrapper/gradle-wrapper.properties`、常规 Gradle Wrapper 文件、`platform-only/android/app/build.gradle.kts`、`platform-only/android/app/src/main/AndroidManifest.xml`、`platform-only/android/app/src/main/java/dev/lingxi/android/SettingsActivity.kt`、`nsh/mobile/nsh.json`、`nsh/mobile/App.tsx` 及 `platform-only/android/README.md`。

**接口** — `SettingsActivity : Activity` 注册 `imeStatus`、`openImeSettings` 与 `showImePicker`，`imeStatus` 返回 `{enabled: boolean, selected: boolean}`。`nsh/mobile` 通过 `nsh` 导出的 `host` 调用这些方法。

- [ ] 用 `sdkmanager --list_installed`、`emulator -accel-check`、`adb shell getprop sys.boot_completed` 验证两套 SDK、NDK 和 `Lingxi_API_36` 启动，期望最后一项返回 `1`。当前 Windows 的 WHPX 功能未启用，按已批准的系统设置边界先验证软件模式，记录真实加速状态。运行 `gradle --version` 和 `nsh component list` 确认使用预期版本。
- [ ] 写 Android 启动烟测，断言 Activity 由 `NshView` 显示页面且 `imeStatus` 往返后提供可见的启用状态；首跑预期因缺少 Activity/资源而失败。
- [ ] 从 `longbridge/nsh` 的 `v0.6.0` 下载 `nsh-embed-android.zip`，核对 SHA-256 `fc59ffa013fc43265924a0e55cca58bb66e17e1c011b2d640e7cd43fb7c4a492`，仅取发布 AAR。使用 `nsh build nsh/mobile --release` 生成 `bundle.nshc`、`nsh/app.json` 等 APK assets，通过 `NshView.loadAssetBundle` 加载。用 `NshView.handle` 注册白名单宿主方法。Gradle Wrapper 验证分发包 SHA-256 `b266d5ff6b90eada6dc3b20cb090e3731302e553a27c5d3e4df1f0d76beaff06`。
- [ ] 在 `platform-only/android` 运行 `gradlew.bat :app:assembleDebug :app:connectedDebugAndroidTest`，安装并打开设置页，确认离线进程可挂载 NSH、状态真来自 Android。提交构建与 NSH 管理入口。

## Task 2 — Rust JNI 与真实系统编辑器 L1

**文件** — 创建 `platform-only/android/app/src/main/cpp/lingxi_jni.c`、`platform-only/android/app/src/main/java/dev/lingxi/android/RustSession.kt`、`platform-only/android/app/src/main/java/dev/lingxi/android/EditorPolicy.kt`、`platform-only/android/app/src/main/java/dev/lingxi/android/AndroidInputConnectionAdapter.kt`、`platform-only/android/app/src/main/java/dev/lingxi/android/LingxiInputMethodService.kt`、`platform-only/android/app/src/main/res/xml/input_method.xml` 和相邻 JVM、instrumentation 测试。修改任务 1 的 Gradle 和 manifest。外部编辑器测试夹具放在一个独立的 debug-only `:ime-test-editor` 模块，在 Android 中拥有另一包名与窗口。

**接口** — `RustSession : AutoCloseable` 持有一个 Rust host，提供 `process(event: InputEvent): InputFrame`。`InputFrame` 拥有 `sessionId`、`generation`、`preedit`、`rawInput`、`displayPinyin`、`candidates`、`pinyinChoices`、翻页状态和 `commit`。`CandidateToken` 保存编辑器代次、Rust session/generation 和引擎候选绝对索引/拼音身份。`EditorPolicy.from(inputType: Int, imeOptions: Int, connected: Boolean, learningEnabled: Boolean): EditorPolicy` 公开 `canCompose` 和 `canLearn`。`AndroidInputConnectionAdapter` 提供 `compose(text: String): Boolean`、`commit(text: String): Boolean`、`finish(): Boolean`、`deleteBackward(): Boolean`，只操作绑定的编辑器和自有组合。

- [ ] 写 JVM 用例 `ordinaryTextCanCompose`、`noPersonalizedLearningKeepsComposition`、`passwordAndUnknownTypesPassThrough` 和 instrumentation 用例 `commitReachesExternalEditor`、`oldCandidateCannotWriteAfterEditorChange`、`compositionInvalidatesOnExternalSelectionChange`、`deletingSupplementaryCharacterPreservesSurrogatePairs`。使用两编辑器验证过期点击不修改任一目标。
- [ ] 先跑用例，预期尚无 IME 或 JNI，因此用例失败。为两 Android Rust targets 用 NDK clang 构建 `ffi`，链接 JNI `.so`。使用 Track A C ABI 的 `lx_host_create`、`lx_host_process_with_selection_intent`、`lx_host_display_pinyin`、候选身份协议和 `lx_host_destroy` 实现值边界。返回 UI 之前复制帧及文本，错误以类型化状态返回。调试初次可通过应用私有字典导入验证，不改发布 APK。
- [ ] 注册和启用原生 Service，完成一个 26 键拼音组合到上屏的基础原生视图。跟踪编辑器身份、自有组合范围和 Android `onUpdateSelection`，只接受绑定代次的回调。按设计调用 `setComposingText` 与 `commitText`，处理远端 `false`。使用 Android Unicode 退格路径。
- [ ] 运行 `gradlew.bat :app:testDebugUnitTest :app:assembleDebug :ime-test-editor:installDebug :app:connectedDebugAndroidTest`，用已启用的 IME 在另一包名的界面输入 `nihao` 并选择「你好」，核对外部窗口的真实结果。提交 JNI、Service 与生命周期覆盖。

## Task 3 — iOS 离线键盘行为与移动布局

**文件** — 创建 `platform-only/android/app/src/main/java/dev/lingxi/android/KeyboardLayout.kt`、`KeyboardView.kt`、对应 JVM 和 instrumentation 测试，修改 `LingxiInputMethodService.kt` 与 JNI 帧转换。

**接口** — `KeyboardLayout.build(layer: KeyLayer, scheme: InputScheme, widthDp: Int): KeyboardLayout` 输出键行、动作、候选与拼音选择列的位置。`LingxiInputMethodService` 根据当前帧解析 `KeyAction` 并在同一候选代次进入任务 2 的接口。

- [ ] 先写并运行 `doublePinyinEnterCommitsRaw`（显示拼音 `nihao` 的双拼组合提交回车前的 raw 字母）、`nineKeyCanPinPinyinAndCommit`（数字组合提供可选拼音并能提交汉字）、`nineKeyIncompleteDigitsNeverLeakOnConfirm`、`rotatingKeepsReachableKeys` 和旧候选点击用例。预期双拼和九宫格用例失败。
- [ ] 以 `apple/ios/Sources/LingxiIOSLayout/KeyboardGeometry.swift`、`apple/ios/LingxiKeyboard/KeyboardInteractionRouter.swift` 和 `apple/ios/LingxiKeyboard/KeyboardSession.swift` 的已实现动作语义为参照接入全拼、双拼、九宫格，复用 Rust `LX_EV_SELECT_PINYIN` 和候选协议，补齐候选翻页、数字、标点、语言与系统输入法切换。用布局可用空间计算键宽，保留按键名称和可访问的候选选择。存储对接前使用测试内设置快照。
- [ ] 运行 JVM 和模拟器 instrumentation 两套测试，在外部编辑器上检查实际 26 键/九宫格、双拼 raw 上屏、横屏、候选冻结。提交移动布局与键盘行为。

## Task 4 — 配置、词库与 NSH 操作闭环

**文件** — 创建 `platform-only/android/app/src/main/java/dev/lingxi/android/LingxiStore.kt`、`DictionaryInstall.kt` 及存储/安装测试，修改 `SettingsActivity.kt`、`LingxiInputMethodService.kt`、`nsh/mobile/App.tsx`；如安装校验需平台无关接口，新增薄 JNI 绑定到既有分发协议。

**接口** — `LingxiStore.read(): SettingsSnapshot`、`update(patch: SettingsPatch): SettingsSnapshot`，由唯一进程内实例以原子文件替换保留 `config.json` 未知字段。`DictionaryInstall.status(): DictionaryStatus`、`install(source: DictionarySource): DictionaryStatus`，成功返回已激活版本。NSH 宿主新增 `settings`、`applySettings`、`dictionaryStatus` 与 `dictionaryCommand` 四个具名调用，标准化成功/失败结果。

- [ ] 写并先运行 `partialConfigWriteKeepsLastSnapshot`、`unknownConfigKeysRoundTrip`、`digestMismatchKeepsWorkingCatalog`、`failedCatalogActivationKeepsWorkingCatalog`、`dictionaryChangeWaitsForNextComposition`、`learningFlagNeverPersists`。使用当前分发 fixtures 测协议，用真实 `.lx` 验证引擎能加载。
- [ ] 实现同一个 `filesDir` 资源所有者。在后台校验 manifest 和本体，暂存、原子激活，旧版本在新版本通过读取时才可退出；失败保留旧快照。Service 只在安全组合边界切换已验证配置和词库。管理页提供导入、状态、对已有 HTTPS 渠道的安装入口和错误反馈；调试渠道不进入 release。APK 只携带 bundle 和代码。
- [ ] 运行 JVM、NSH 检查和 instrumentation；在管理页切全拼/双拼，验证其他 App 再次输入按新设置；验证缺词库时英文仍输入、导入后中文上屏、破损包保持原版、断网后输入可用。检查 APK 不含 `.lx` 文件。提交存储和 NSH 词库功能。

## Task 5 — 安装、实际输入和交付验收

**文件** — 补齐 `platform-only/android/README.md`；在 `docs/superpowers/verification/2026-11-27-android-ime-nsh.md` 记录带环境和工件校验和的事实。用已验证结果更新 `docs/architecture/platform-boundary.md` 的 Android 状态。

- [ ] 干净构建 `gradlew.bat :app:assembleDebug :app:testDebugUnitTest`；记录 AAR/JNI 双 ABI、APK SHA-256、SDK/NDK/Gradle、签名和 `nsh check nsh/mobile`。运行连接设备测试，若环境有真实 arm64 设备，同样走安装、激活、旋转、焦点变更和 TalkBack 验收。
- [ ] 在 Android 上经系统启用并选中灵犀，在两个独立编辑器和一处密码框进行实际软键测试。验证进程重启恢复、各输入方案、外部选区、Unicode、断网、NSH 设置和资源失败恢复。记录截图，生成分开的热启动及冷启动按键与首候选 P50/P95/P99 并注明样本量和测量边界。
- [ ] 归档本地调试 APK 与重现步骤，注明真机、公开签名和正式词库渠道的实际验证状态。确认共享 core 改动（如有）通过对应原生既有测试。提交验收记录并审查全分支。
