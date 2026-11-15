# iOS 键盘弹出卡顿：日志与采样诊断（2026-11-15）

## 结论

在当前 iPhone 18 Pro / iOS 27.2 Simulator 的 Debug 构建中复现了冷启动额外延迟。同进程再次弹出与原生简体拼音在本轮测量中接近。已有证据分为两部分：

1. **确定的应用侧阻塞**：键盘在主线程同步创建 Rust 引擎、加载/合并词库。未启用采样时，`session.activate` 耗时约 180–191 ms，同一扩展进程内重新激活也会发生。
2. **冷启动的主要采样线索**：进入键盘控制器逻辑前，UIKit 辅助功能初始化经 `NSBundle` / `dlopen` 加载依赖，在主线程调用树中占明显篇幅。非采样冷启动相对热启动增加的大段等待位于资源路径日志之前；结合调用栈，SDK 辅助功能加载是重要来源，但尚不能把全部额外时间精确归给该阶段。

没有看到布局无限循环的证据。本轮没有修改性能实现，也没有把辅助功能警告文字本身当作耗时证明。

## 测量方法与结果

测试构建为 `3e25fa55` 加本轮候选条修正；签名 Simulator Debug，Rust 复用已有 release 静态库。每次重新启动 Files 到相同搜索首页，点击同一搜索框；冷启动只终止已验证身份的 Simulator 键盘进程，不清除数据。原生对照使用简体拼音。

用 Simulator 录屏逐帧比较键盘区域与最终稳定图像。点击时刻由事件发送进程记录。视频第零帧的采集发生在录制进程启动与首帧确认之间，因此报告区间，避免声称毫秒级精度。只有实际出现完整按键、前后画面验证通过的记录纳入结果。

| 条件 | 扩展进程 | 点击到稳定画面 | 说明 |
|---|---|---:|---|
| Lingxi 冷启动 | PID 58598 → 58842 | 2.483–2.638 s | 无采样；`cold-search-2` |
| Lingxi 再次弹出 | PID 58842 保持 | 0.890–1.047 s | 无采样；`warm-search-2` |
| 原生简体拼音 | 系统键盘 | 0.822–0.975 s | 无采样；`native-search-2` |
| Lingxi 冷启动 + 1 ms 采样 | 新扩展进程 | 3.936–4.086 s | `cold-search-1`；采样明显增加负担，不与前三行混算 |

无采样冷启动比原生至少多 1.509 s；热启动区间与原生接近。这是少量诊断样本，不是 P50 / P95 / P99 性能验收。

## 应用侧调用链与日志

[`LingxiKeyboardViewController.swift`](../../apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift) 在 `viewDidLoad` 中调用 `activateSession()`，完成后才安装 canvas。`viewWillAppear` 也调用它，但 `session?.isActive` 的 guard 会阻止同一次激活重复创建。

[`KeyboardSession.swift`](../../apple/ios/LingxiKeyboard/KeyboardSession.swift) 的 `activate(configuration:nowMs:)` 先 `deactivate()`，再同步 `makeEngine(configuration)`；停用时销毁引擎。它并不因为扩展 PID 保持就复用已加载引擎。

[`RustFFIEngine.swift`](../../apple/ios/Sources/LingxiIOSRustBridge/RustFFIEngine.swift) 是 `@MainActor` 类，构造函数同步调用 `lx_host_create` / `lx_host_create_with_domain`。[Rust 宿主](../../core/crates/ffi/src/host.rs) 的 `create_impl_with_domain` 同步执行 `Base::open_with_domains`、`Engine::new` 和学习存储打开。

未采样日志：

```text
冷启动 cold-search-2：
14:17:27.987456  发送搜索框点击
14:17:30.179778  Resource paths ...
14:17:30.180717  Configuration created, calling session.activate
14:17:30.371491  Session activated successfully, isActive=true
14:17:30.376023  首次 refreshKeyboard

再次弹出 warm-search-2（相同 PID）：
14:18:09.907541  发送搜索框点击
14:18:10.706767  Resource paths ...
14:18:10.707162  Configuration created, calling session.activate
14:18:10.886792  Session activated successfully, isActive=true
```

冷启动在资源路径日志之前等待约 2.192 s，热启动约 0.799 s。引擎激活分别为 190.774 ms、179.630 ms；不能把前一段等待全部算作词库加载。

## 采样归因

`cold-search-1` 的主线程包含以下调用链：

```text
UIApplication _run
  → UIApplication(UIKitApplicationAccessibility) _accessibilityInit
  → _updateApplicationAccessibility
  → _accessibilityBundlePrincipalClass
  → NSBundle loadAndReturnError:
  → _CFBundleDlfcnLoadBundle
  → dyld4::APIs::dlopen_from
  → dyld4::JustInTimeLoader::loadDependents
```

同一采样主线程有 6063 次观测；上述 `NSBundle` 加载子树包含 1284 次，`RustFFIEngine.init` 子树约 195 次，`refreshKeyboard` 首个分支为 2 次。计数是包含子调用的采样观测，不可相加或直接换算毫秒。Rust 分支可见词库解析、`Dictionary::from_scored` / 合并；与同步构造的源码一致。没有证据指向 AI 网络请求阻塞弹出。

## 可复查资料与下一步

- 原始 `.mov`、`.ndjson`、`.sample.txt`、前后截图、计时 JSON 和测量脚本保存在 `/tmp/lingxi-keyboard-height/popup-performance/`。有效计时另存于[随报告的数据](assets/2026-11-15-ios-keyboard-popup-performance/measurements.json)。
- `assess-popup.py cold-search-2.json native-search-2.json` 回放输出额外延迟 1508.5–1815.5 ms，exit 2；同样回放热启动为 −85.1–224.6 ms，exit 0。500 ms 是诊断对照阈值，不是产品 SLO。
- 早期误入其他 Files 面板、没有成功送达点击、未出现完整按键，以及 Mac 锁屏后的记录均排除。最后两次低频采样被宿主锁屏阻断，不产生有效性能结果。
- 后续先用低开销 signpost 划分控制器创建、配置/资源解析、FFI 构造和首帧，再在 Release 真机验证 SDK 冷启动成本。应用侧优先处理同步初始化和重复加载，保持文本会话、学习存储租约和配置失效边界；不能直接删掉 `deactivate()` 或无条件共享带组合状态的引擎。
- 未执行性能代码修复、Release/真机验证或统计分位数验收。候选几何回归的 272 项 Swift Package 测试和 142 项键盘测试结果不代表弹出性能已达标。
