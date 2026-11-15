# iOS 键盘面板续作实施与验证报告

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
- 没有做真机、Release 包、性能 P50/P95/P99、VoiceOver 或完整每个 scheme 的真实 GUI 复测。
