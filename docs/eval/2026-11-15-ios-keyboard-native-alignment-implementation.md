# iOS 键盘面板续作实施与验证报告

> 2026-11-16 后续宿主实测、直接 emoji 入口、方案菜单崩溃修复、Release 构建及最新性能结果见[GUI 续作报告](2026-11-16-ios-keyboard-gui-validation.md)。以下各轮结果保留其当时状态，不能作为仍未完成项已闭环的依据。

日期：2026-11-15
分支：`keyboard-panels`
基线：`main` / `c443d98b`
设备：iPhone 18 Pro Simulator，UDID `CE492DAC-44A0-4953-A567-795F4AA405FF`，iOS 27.2，402×874pt，3×
构建：Xcode 27.2 / build 27B52，Debug simulator；扩展 bundle ID `com.lingxi.app.keyboard`

## 已实现

- `KeyboardInputState.Layer` 增加 `.numbersMore`，状态增加非负 `panelPage`。
- `KeyboardKeyAction` 增加 `.numbersMore` 与 `.panelPage(Int16)`；所有新控件继续进入 `KeyboardLayout.keys`，共用绘制、命中和 AX 集合。
- `KeyboardHostCommand` 增加 `.settleCandidate`。它只通过 Rust engine 的 candidate settlement 完成当前候选，不写 literal；原有 `.literal` 的辅助面板处理、策略记录和 host 写入保持独立。
- 路由器现在对数字、更多数字、符号、标点、emoji、颜文字和字母返回做显式转场。数字/符号/标点/分页切换保留组合，不向 host 写入；进入 emoji/颜文字前先 candidate-only 结算。结算失败保留原层与组合。
- 成功面板转场清除候选展开、候选滚动、拼音滚动、highlight reveal 和分页状态；触摸中的 held Shift 会保留“已参与组合”的标志直到 touch 结束，避免切层后误触发 Shift 单击。方案切换通过 controller 重置路由器状态并继续调用现有 `cancelTouches()`。
- 新增 `KeyboardPanelCatalog`，提供有限的本地数字扩展、符号、标点、emoji 和颜文字数据及分页；未加入网络、搜索、贴纸、肤色或历史服务。
- 26 键和九宫格面板改用显式 catalog 内容；保留九宫格数字 `0`、分隔、确认、内部中英切换和 width action。width control 反映当前状态，使 `auto → half → full` 的触摸和渲染动作一致。
- `phoneContentHeight` 接收当前 `KeyboardInputState`，controller 将当前状态传入；本轮没有凭猜测改变高度常数，待几何测量后再修正 3pt/4pt 余差。

## 自动验证

- Swift Package：`cd apple/ios && swift test`，最终通过 5 组测试：92/11 suites、72/8、35/1、44/2、36/3，共 279 个测试；最终日志：`/tmp/lingxi-keyboard-panels/final-swift-test.log`。
- Xcode test scheme：`xcodebuild test -project LingxiIOS.xcodeproj -scheme LingxiIOS ...`，结果 bundle：`/tmp/lingxi-keyboard-panels/LingxiIOS.xcresult`。结果为 243 passed、0 failed；包含 315 个参数化 test runs。最终日志：`/tmp/lingxi-keyboard-panels/xcode-test-7.log`。
- Xcode 先用 `build-for-testing` 验证了 `LingxiKeyboard` extension 与所有测试 target 的真实编译；结果日志：`/tmp/lingxi-keyboard-panels/xcode-build-for-testing-2.log`。仅有既有 Swift concurrency/deprecation 警告，无本次错误。
- `git diff --check` 通过。

## Simulator / host 证据

- 最终 Debug app 已安装并确认 extension 产物：`/tmp/lingxi-keyboard-panels/DerivedData-tests/Build/Products/Debug-iphonesimulator/Lingxi.app`。
- Files 搜索框与 Lingxi 键盘启动截图：`/tmp/lingxi-keyboard-panels/device/files-search-open.png`。
- 重建 extension 出现并处理 marked input 的截图：`/tmp/lingxi-keyboard-panels/device/nine-key-after-6.png`，可见组合候选、marked text、候选展开状态和九宫格操作键。
- 安装后宿主启动截图：`/tmp/lingxi-keyboard-panels/device/final-installed-files-2.png`。
- DeviceHub 窗口截图及过程证据：`/tmp/lingxi-keyboard-panels/devicehub-files.png`、`/tmp/lingxi-keyboard-panels/devicehub-window.png`。

## 尚未声称完成的项目

- 本轮没有完成 402/440pt 的 view/root/window/safe-area 屏幕坐标测量，因此保留已知九宫格约上移 3pt、26 键约上移 4pt 的余差；没有用 crop 平移或盲改常数宣称原生像素一致。
- 自动测试覆盖了 emoji/颜文字进入前 candidate settlement、数字/更多/分页返回、触摸状态和方案重置；真实 DeviceHub 操作已确认宿主、扩展、marked input 和候选展开，但由于前台窗口坐标在过程间变化，未把真实 GUI 的 emoji、颜文字、VoiceOver、深色/高对比和 440pt/iPad 路径写成已实测成功。
- 原生数字页可让 `mi1` 保持 marked、九宫格 FFI8 的方案/学习归属、选 `mi` 后 `mi'` 与 `pinyinChoices` 清空仍属于后端待办；本轮没有修改 Rust/FFI 或缓存旧 token。

## 2026-11-16 follow-up 验证

本次 follow-up 在 `/Volumes/TBU/Workspace/Lingxi-keyboard-validation` 的 `keyboard-validation` 分支执行，基于 `d3d24288`。它没有修改产品高度常数，也没有修改 Rust 输入行为；对 FFI 的改动只有方案编码注释更正。

### 几何测量

扩展 `KeyboardVisualEvidenceTests` 记录了 view、root、window、root-window、root-screen frame、安全区、root 内容底部、所有 `layout.keys` 的最大 visual bottom 和底部余量。32 组新增的普通/高对比视觉用例和 32 组既有视觉用例均通过。

- iPhone 记录值：`rootScreenFrame=[0,0,440,348]`，`viewSafeAreaInsets=[62,0,34,0]`，`rootContentBottom=348`，`maxKeyVisualBottom=266`，`keyBottomGap=82`。
- iPad 11 记录值：`rootScreenFrame=[0,0,834,340]`，`viewSafeAreaInsets=[62,0,34,0]`，`rootContentBottom=340`，`maxKeyVisualBottom=312`，`keyBottomGap=28`。
- 证据目录：`apple/ios/.build/final-fix/visual-evidence`。新增文件名包含 `normal-contrast` 或 `high-contrast`。

这些结果证明 hostless fixture 内的 view/root/window 坐标链一致、生产 key 都在传入 canvas 内，但它不包含系统键盘 backdrop/footer，不能解释宿主中的原生与扩展 screen residual。因此没有凭空增加或减少高度，也没有声称消除了约 3pt 九宫格和约 4pt 26 键余差。

### 九宫格 FFI 回归

新增真实 `RustFFIEngine` 集成回归 `nineKeyPinsMiKeepsMarkedInputAndClearsTheSelectedChoices()`，验证 6、4 输入仍在 marked composition 中，未产生 `insertText`；选择 `mi` 后 marked/display pinyin 为 `mi'`，该 span 的 `pinyinChoices` 清空，host 仍保持 marked 状态。测试通过：

- Xcode focused integration：`/tmp/lingxi-keyboard-validation/ninekey-mi.xcresult`，`KeyboardFlowIntegrationTests` 全部通过；日志 `/tmp/lingxi-keyboard-validation/ninekey-mi-xcode.log`。
- FFI smoke target：`/tmp/lingxi-keyboard-validation/ffi-tests.xcresult`，summary 报告 `totalTestCount=12`、`passedTests=12`、`failedTests=0`；设备配置报告 `passedTests=27`，另有 4 个动态参数化测试、19 个 test runs。

源代码审计确认 `IOSInputScheme.nineKey = 8` 经 Swift → `LxHostConfig.scheme` → `SCHEME_NAMES[8] = "ninekey"` 到达 `InputScheme::NineKey`；`Engine::set_scheme` 保留 learner、base、last commit、dirty 和 tick，学习表不按输入方案拆分。因此没有发现需要重写 Rust/FFI8 学习归属的行为缺陷。修正了 `/Volumes/TBU/Workspace/Lingxi-keyboard-validation/core/crates/ffi/src/host.rs` 与 `abi.rs` 中仍写 `0..=7` 的方案编码注释，使其包含 `8 = ninekey`。

### Simulator 性能

Xcode 在 iPhone 18 Pro Simulator（UDID `CE492DAC-44A0-4953-A567-795F4AA405FF`，iOS 27.2）中执行 200 次真实生产 `CanvasFlowFixture` 的 reset → render → `.input("n")` 路径，使用真实 RustFFIEngine。结果为：

- P50：`0.709625 ms`
- P95：`0.73255145 ms`
- P99：`0.78581316 ms`
- 样本数：`200`

结果文件：`apple/ios/.build/final-fix/performance/simulator-key-path-percentiles.json`；Xcode 日志：`/tmp/lingxi-keyboard-validation/geometry-perf-tests.log`。这些是 Debug Simulator 的路径样本，没有作为 Release 或真机性能结论，也没有设定产品阈值。

### 最终回归

- 26 键数字、更多数字、符号和标点面板现在都暴露 emoji 入口；emoji 暴露颜文字入口，颜文字暴露 emoji 返回，分页控制仍保留。`swift test --filter KeyboardLayerTests` 通过 10 tests；Xcode `/tmp/lingxi-keyboard-validation/panel-nav.xcresult` 通过。
- 新增的 `panelNavigationKeepsVoiceOverElementsBoundToVisibleProductionKeys(_:)` 覆盖全部 9 个 `IOSInputScheme`，检查生产 `KeyboardAccessibility` 元素的唯一 identifier、非空 label 和 root 内 frame。集成 target 全部通过：`/tmp/lingxi-keyboard-validation/voiceover-model-all.xcresult` 报告 13 tests、0 failed，包含该测试的 9 个参数实例。
- 最终 Swift Package 回归通过：92/11、72/8、35/1、45/2、36/3，共 280 tests；日志：`/tmp/lingxi-keyboard-validation/final-swift-test.log`。
- 最终 Xcode scheme 回归通过：`/tmp/lingxi-keyboard-validation/final-xcode.xcresult` 报告 246 passed、0 failed，设备配置 `passedTests=524`，62 个动态参数化测试、340 个 test runs；日志：`/tmp/lingxi-keyboard-validation/final-xcode.log`。
- Rust FFI 全套回归通过：`cargo test -p ffi`，日志：`/tmp/lingxi-keyboard-validation/cargo-ffi-test.log`。

### 仍未完成

DeviceHub 在本次恢复尝试中只有后台进程、没有可用窗口，不能把坐标点击写成新的 GUI 成功证据。仍未完成真实 DeviceHub 的 emoji、颜文字、VoiceOver、深色/高对比、440pt、iPad 和每个 scheme 的完整操作矩阵；hostless 高对比与布局矩阵已通过，但不替代宿主 GUI。仍未运行真机或 Release 构建，也未测量系统 host backdrop 下的真实 screen frame 余差。
