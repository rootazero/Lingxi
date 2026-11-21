# iOS 键盘宿主实测与直接 emoji 入口

日期：2026-11-16。续作基于 `b7cde334`，在 `keyboard-validation` worktree 执行。本文更新[上一轮实现报告](2026-11-15-ios-keyboard-native-alignment-implementation.md)中 DeviceHub 不可用时的结论；旧报告的数字保留为当时结果。

## 产品变更

手机全键盘 alphabet 底行现在直接显示 `123 → emoji → 空格 → 回车/搜索`。覆盖全拼、七种双拼以及内部 Latin；九宫格的内部 Latin 行保留独立中文返回键。新增入口进入已有 `layout.keys`，绘制、命中、辅助功能共用几何。进入 emoji 仍先确认当前候选；结算失败不换层。

实际 Files 宿主中，长按方案选择曾触发扩展 `SIGABRT`，栈包含 `_UIApplicationAssertForExtensionType` 和 `UIAlertController` 初始化。现改为键盘画布内的九方案菜单，触摸与 AX 共用选项 frame；取消关闭菜单，成功切换后关闭，失败保留。显示菜单时 root 的 AX 列表只暴露菜单，关闭后恢复键盘元素。方案键的 AX custom actions 从两种扩展为全部九种方案。

402pt 数字页的“拼音 / 更多 / 自动”原先被截断为省略号，现使用导航文字已有的较小字号，真实宿主截图可见完整标签。

## 真实宿主操作

设备为 Xcode 27.2 / iOS 或 iPadOS 27.2 Simulator。GUI 通过 DeviceHub 前台鼠标事件驱动，在 Files 搜索框执行；每步另取稳定截图，排除焦点丢失、原生键盘、引擎停用或沿用旧状态的尝试。

| 场景 | 本轮证据与结果 |
| --- | --- |
| 402pt 全拼 | 直接 emoji 位于 123 与空格之间；数字切层保留 marked，进入 emoji 确认候选 |
| 七种双拼 | 小鹤、自然码、微软、搜狗、智能 ABC、拼音加加、紫光均实际走过 alphabet → 输入 → 数字保留 marked → emoji 确认 → 插入 😀 → 颜文字 ^_^ → 返回字母 |
| 402pt 九宫格 | 候选与 marked 可用，emoji / 颜文字插入与返回可用；深色且高对比环境中重复了输入、数字、emoji、颜文字路径 |
| iPad 11-inch (M5)，834×1210pt | 真实扩展可用；`nu` marked → 数字保留 → emoji 提交“努” → 插入 😀 和 ^_^ → 返回字母 |
| VoiceOver | 真实系统已启用，能观察到键盘元素焦点；尚未确认自定义元素经系统手势实际激活。自动化直接调用 AX element 的 `accessibilityActivate()` 已通过，不能替代系统手势结论 |
| 440pt iPhone 18 Pro Max | Files 中实际验证 alphabet → `nu` marked → 数字保留 → emoji 提交“努” → 插入 😀、颜文字 `^_^` → 返回 alphabet。后续安装更新 Rust archive 的 Debug app 后键盘仍在宿主可见，但本轮 tap-helper 坐标没有可靠命中按键，故不把该次安装后的重放记作通过 |

402pt iPhone UDID：`CE492DAC-44A0-4953-A567-795F4AA405FF`。iPad UDID：`23B05FD5-411F-4AAD-908C-4012AE859B5A`。440pt UDID：`4D924399-F95F-434B-8817-65040B0B721B`。

iPad 和新 440pt simulator 仅补入缺失的本地词库文件，未复制凭据、配置或学习数据。未使用网络按键路径。

## 实际扩展几何

临时 DEBUG 诊断记录 view/root/window frame、safe area、height constraint、key y 与最大 bottom，完成采样后已移除。远程扩展 `rootScreenFrame` 的原点仍是其远程 window 的局部原点；不能把 `[0,0]` 当作宿主屏幕原点。

| 状态 | width × content height | safe area | key y | 最大 key bottom |
| --- | --- | --- | --- | --- |
| 402pt 九宫格 | 402 × 298 | 全 0 | 89 / 143 / 197 / 251 | 298 |
| 402pt 全拼 | 402 × 254 | 全 0 | 49 / 103 / 157 / 211 | 254 |
| 440pt 九宫格 | 440 × 266 | 全 0 | 见宿主像素对照（扩展本地诊断的 rows/pitch 与方案布局一致） | 266 |
| iPad emoji | 834 × 340 | bottom 5，其余 0 | 63 / 127.5 / 192 / 256.5 | 312 |

稳定九宫格中 view、root、window、root-window 和远程 root-screen frame 均为 `[0,0,402,298]`，height constraint 为 298。同宿主、同设备原生九宫格与 Lingxi 的截图像素边界如下，坐标为 3× 截图像素，区间含端点：

| 行 | 原生 | Lingxi |
| --- | --- | --- |
| 1 | 1779…1919 | 1770…1910 |
| 2 | 1941…2081 | 1932…2072 |
| 3 | 2103…2243 | 2094…2234 |
| 4 | 2265…2405 | 2256…2396 |

每行高度都是 141px（47pt），pitch 都是 162px（54pt），Lingxi 四行均高出 9px（3pt）。以第一行和本地 y=89pt 反推 root 宿主屏幕起点为 501pt、底部 799pt。该组同宿主截图只支持九宫格逐行对照；rootScreen 原点仍是扩展窗口本地坐标。26 键旧的约 4pt 差异未在本轮重新取得原生对照。

440pt iPhone 18 Pro Max 的同宿主 26 键截图另测得：原生首行/末行像素范围 `1983…2117` / `2487…2621`，Lingxi 为 `2004…2138` / `2508…2642`，均为 135px（45pt）高、168px（56pt）pitch；Lingxi 整组低 21px（7pt）。可见键盘底边分别为 y=2622/3=874pt 与 2643/3=881pt，屏幕底部 956pt 到键盘底边的可见 footer 分别约 82pt 与 75pt。结合 402pt 九宫格原生 footer 约72pt、Lingxi 约75pt，可确认残差随设备/宿主 footer 与 content origin 变化，符号甚至反向；不像行高或 pitch 错误。公开 keyboard extension API 没有证明可指定系统 footer 保留量，本轮没有擅自改高度常数或用单一偏移补偿。

## 最终代码验证

诊断清理后的代码执行了：

- Swift Package：281 tests 全部通过。日志 `/tmp/lingxi-keyboard-resumed/final-swift-mixed.log`。
- 完整 Debug Xcode scheme：249 passed、0 failed、0 skipped；结果 `/tmp/lingxi-keyboard-resumed/final-literal-display.xcresult`。新增真实 Rust FFI 混合数字标记测试九方案全过，空组合中文/内部 Latin 直插两例全过；device configuration 536 passed runs。
- Guarded Rust 全量 `cargo test -p engine -p ffi` 通过：engine 主测试 296 passed；FFI 主库 279 passed / 1 ignored，所有其他 FFI 集成组和 doc tests 通过。Focused literal tests 5 passed，其中新增双拼 literal 边界显示回归覆盖八种全拼/双拼方案。日志 `/tmp/lingxi-keyboard-resumed/final-guarded-rust-display.log`。
- 本轮重建 device 与 simulator Rust release archives，走仓库 `build-rust-ios.sh` 和双锁/内存守卫；模拟器 archive SHA-256 `20b3f6938ea8d8d019dd8cfa8185b34ea2c03ea22f35269b78d77b80280ab00f`。新增 `engine_prop.proptest-regressions` 保存的 `d0i` shrinking seed 由完整回归复测通过并保留为回归样例。
- Engine 包 `cargo fmt --check` 通过。全 workspace `cargo fmt --check` 仍会报告未修改的 FFI `host.rs` / `lib.rs` 格式差异；未为了本任务格式化它们。
- Release Simulator 构建沿用既有流程记录；本轮未重新做 Release 性能测试。`git diff --check` 通过。

原 402pt/iPad GUI 证据中包含移除临时诊断前的 Debug 截图；440pt 交互与 native/Lingxi 几何对照另有独立归档，见 manifest。临时诊断源码现已移除。最新 mixed-literal Rust simulator archive 已链接、安装且完整 Debug Xcode 测试通过；本次安装后的 Files 数字按键人工重放因 DeviceHub frame 与实际显示位置不匹配而未确认，故不补作成功证据。

## Simulator 性能

最终无诊断 Debug 测试重复 200 次生产 `CanvasFlowFixture` 的 `.input("n")`，使用真实 RustFFIEngine；reset 与初次 render 在计时外，计时覆盖 router、engine、session 与同步 render 请求的 CPU 返回路径。

| 样本数 | P50 | P95 | P99 |
| --- | --- | --- | --- |
| 200 | 0.91675 ms | 3.3037048 ms | 6.357627 ms |

本次还覆盖双拼的 literal 显示边界：拼音显示在每个已标记数字处重新开始分组解码，避免全局两键配对错解后续键。这些值不包含 OS 按键事件分发、GPU 显示完成、原生宿主最终可见延迟或 AI 推理。运行时另有 simulator booted，未隔离整机负载；不能据此声称产品 P95≤5ms、L1 可见 P95≤20ms 或真机达标。上一轮较低分位数是历史单次运行值，不覆盖本轮结果。

## 后端结论与仍开放的目标

数字页混合 literal 已实现并由 Rust `Composition` 持有位置元数据：ASCII digit 在已有组合时作为 literal 标记，不进入拼音解码；原始 key/marked text 保留；候选组装只允许有 marker 的 raw bound 与词条组成 `米1`；退格先移除 literal tail，再撤销九宫格 pin；Space 可候选确认，Enter 保持 raw；学习记录 literal 为无 syllable 的 raw segment。NineKey `Digit` 继续是拼音按键，和 `Char('1')` literal 分离。Swift router 只在中文、数字页、有组合、非 ASCII 模式、无辅助码时将可见数字送入 `Char`；idle/内部 Latin 仍按原 literal policy 直插。

测试覆盖九方案 `mi1029` / `ni1` 的 marked、候选与提交，九宫格 pin/unpin、数字退格、raw Enter、部分选词及学习边界。Xcode integration 在生产 router/Session/`RustFFIEngine` 路径上链接新 Rust archive，并用 `UIKitProxyHost` 检查 marked text、无提前 insert、候选含 `你1` 和 emoji 入口提交；该 fixture 是 UIKit host proxy 测试，不是安装键盘的系统 proxy E2E。尚未在最新安装后的真实 Files 宿主可靠重放数字键路径；本轮点击坐标未命中，不将构建/集成测试混称为 GUI 实测。连续消歧高亮仍未实现。

## 持久化证据

[manifest.json](assets/2026-11-16-keyboard-gui/manifest.json) 列出 47 个产物的说明与 SHA-256，包含有效 GUI 截图、状态和几何 JSON、最终测试 summary 与更新后的最终性能 JSON。未归档失败点击、引擎停用画面或未完成的 numeric-literal GUI 重放作为成功证据。VoiceOver 截图明确仅作焦点调查证据。

## 后续任务

下一会话从 main 继续，优先补完真实 Files 数字 literal、VoiceOver 手势激活与同宿主几何复测：[下一任务 prompt](../superpowers/plans/2026-11-16-ios-keyboard-validation-followup-prompt.md)。
