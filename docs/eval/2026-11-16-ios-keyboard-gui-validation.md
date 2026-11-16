# iOS 键盘宿主实测与直接 emoji 入口

日期：2026-11-16。续作基于 `86c4a7e5`，在 `keyboard-validation` worktree 执行。本文更新[上一轮实现报告](2026-11-15-ios-keyboard-native-alignment-implementation.md)中 DeviceHub 不可用时的结论；旧报告的数字保留为当时结果。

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
| 440pt iPhone 18 Pro Max | 已安装和启动 containing app；扩展启用与完整宿主操作未完成，不能记为通过 |

402pt iPhone UDID：`CE492DAC-44A0-4953-A567-795F4AA405FF`。iPad UDID：`23B05FD5-411F-4AAD-908C-4012AE859B5A`。440pt UDID：`4D924399-F95F-434B-8817-65040B0B721B`。

iPad 和新 440pt simulator 仅补入缺失的本地词库文件，未复制凭据、配置或学习数据。未使用网络按键路径。

## 实际扩展几何

临时 DEBUG 诊断记录 view/root/window frame、safe area、height constraint、key y 与最大 bottom，完成采样后已移除。远程扩展 `rootScreenFrame` 的原点仍是其远程 window 的局部原点；不能把 `[0,0]` 当作宿主屏幕原点。

| 状态 | width × content height | safe area | key y | 最大 key bottom |
| --- | --- | --- | --- | --- |
| 402pt 九宫格 | 402 × 298 | 全 0 | 89 / 143 / 197 / 251 | 298 |
| 402pt 全拼 | 402 × 254 | 全 0 | 49 / 103 / 157 / 211 | 254 |
| iPad emoji | 834 × 340 | bottom 5，其余 0 | 63 / 127.5 / 192 / 256.5 | 312 |

稳定九宫格中 view、root、window、root-window 和远程 root-screen frame 均为 `[0,0,402,298]`，height constraint 为 298。同宿主、同设备原生九宫格与 Lingxi 的截图像素边界如下，坐标为 3× 截图像素，区间含端点：

| 行 | 原生 | Lingxi |
| --- | --- | --- |
| 1 | 1779…1919 | 1770…1910 |
| 2 | 1941…2081 | 1932…2072 |
| 3 | 2103…2243 | 2094…2234 |
| 4 | 2265…2405 | 2256…2396 |

每行高度都是 141px（47pt），pitch 都是 162px（54pt），Lingxi 四行均高出 9px（3pt）。以第一行和本地 y=89pt 反推 root 宿主屏幕起点为 501pt、底部 799pt。这定位了相同排布的整体平移，尚未确定公开扩展容器或 footer 的哪一项可调整并保持所有面板正确。26 键旧的约 4pt 差异未在本轮重新取得原生对照。**本轮没有修改高度或盲加偏移，余差仍未修复。**

## 最终代码验证

诊断清理后的代码执行了：

- Swift Package：281 tests 全部通过，分组 92 / 72 / 35 / 46 / 36。日志 `/tmp/lingxi-keyboard-resumed/final-swift.log`。
- 完整 Debug Xcode scheme：247 passed、0 failed；设备配置 `passedTests=525`，另有 62 个动态参数化测试 / 340 个 runs。结果 `/tmp/lingxi-keyboard-resumed/final-tests.xcresult`，持久化 summary 见证据目录。
- 新增测试检查全九方案与 Chinese/Latin 在 402/440pt 的直接 emoji 顺序、触摸和 AX frame；真实控制器菜单的模态 AX、选中、取消与全部方案 custom actions；402pt 导航标签字宽。测试配置使用独立临时 App Group，避免 GUI 中保存的九宫格配置污染测试。
- Release Simulator scheme 构建成功，日志 `/tmp/lingxi-keyboard-resumed/release-build.log`；没有执行 Release 性能测试。Debug 与 Release 均复用既有 Rust Release simulator archive，本轮未重编 Rust。
- `git diff --check` 通过。未声称独立 reviewer 审查。

上述 GUI 截图来自移除临时诊断之前的 Debug 构建。最终无诊断构建已通过完整测试与 Release 构建；**清理后的构建还未完成最后一次安装宿主复测**。12:31 检查 Mac session 为 `locked=1`，不能继续真实 GUI。

## Simulator 性能

最终无诊断 Debug 测试重复 200 次生产 `CanvasFlowFixture` 的 `.input("n")`，使用真实 RustFFIEngine；reset 与初次 render 在计时外，计时覆盖 router、engine、session 与同步 render 请求的 CPU 返回路径。

| 样本数 | P50 | P95 | P99 |
| --- | --- | --- | --- |
| 200 | 0.9674585 ms | 2.8005125 ms | 3.90460217 ms |

这些值不包含 OS 按键事件分发、GPU 显示完成、原生宿主最终可见延迟或 AI 推理。运行时另有 simulator booted，未隔离整机负载；不能据此声称产品 P95≤5ms、L1 可见 P95≤20ms 或真机达标。上一轮较低分位数是历史单次运行值，不覆盖本轮结果。

## 后端结论与仍开放的目标

FFI8 映射和方案切换保留学习数据已审计并有之前的 Rust/FFI 回归；未发现需要替换映射或拆分学习存储的缺陷。已有真实 FFI 测试证明九宫格 6、4 仍 marked，选择 `mi` 后输出 `mi'` 并清空所选 span 的 choices。这说明当前契约，**没有实现原生连续消歧高亮**。

用户续作要求中的“数字页输入数字后仍保持 `mi1` 混合 marked，候选为米1”仍未实现。当前数字页 `.literal` 会先结算再插入数字；不能把九宫格 `Digit(6/4)` 保持 marked 的测试写成该需求已完成。共享引擎 `Digit` 代表九宫格拼音按键，`Char` 在 NineKey 下忽略，直接复用二者无法表达独立数字 literal。后续须由 Rust 组合模型拥有 literal 语义，连同候选覆盖、退格、原始回车、候选确认及学习一起验证，不在 Swift 侧拼接假 marked tail。

开放目标：3pt / 4pt 几何余差；VoiceOver 系统手势激活；440pt 完整 GUI；最终清理构建安装复测；数字 literal 混合组合与连续消歧展示。未测真机；Release 仅构建通过。完整视觉/交互矩阵并非每个 scheme × 每种外观 × 每个设备的笛卡尔积。

## 持久化证据

[manifest.json](assets/2026-11-16-keyboard-gui/manifest.json) 列出 40 个产物的说明与 SHA-256，包含有效 GUI 截图、状态和几何 JSON、最终测试 summary 与最终性能 JSON。未归档失败点击、引擎停用画面或未完成的 440pt 路径作为成功证据。VoiceOver 截图明确仅作焦点调查证据。
