# 2026-10-12 Track B/C Task 5 范围例外（Lead 裁决，未询问用户，记为假设）

背景：Task 5 让 `RustFFIBackend.swift` 真实调用 `lx_host_ai_process/deliver/snapshot`（契约 §11.2 要求只有它调用 C ABI）。既有 `apple/macos/Tests/NavigationTests/BundleCompatibilityTests.swift::testHeaderDeclaresNavigationSymbolsAndSwiftUsesOnlyHeaderSymbols` 只读 `lingxi_track_a.h` 的声明集合，因此把 AI 三符号判为「头文件未声明」。该文件不在 plan Task 5 文件表内。

裁决：
1. 只改该测试的声明集合来源：Swift 使用的 `lx_host_*` 必须出现在 `CLingxiTrackA` module map 导出的两份 ABI 头之一（`lingxi_track_a.h` ∪ `lingxi_track_b_ai.h`）；七个 Track A 导航必需符号仍只对 `lingxi_track_a.h` 检查。不改 `headerURL`、manifest/bundle 夹具或其它断言，未把 AI 方法挪到别的文件以绕开扫描。
2. `RustAIHostBridge` 的 `install`/`acceptContinuation` 协议签名不带时间（契约 §11.2 原文），但 runtime 拒绝倒退的 `now_ms`（`now < last_now_ms` → 空 effects）。桥接因此在 init 注入宿主单调时钟 `Clock`（默认与 `InputController.monotonicMilliseconds()` 同一 `DispatchTime` uptime 基准），在调用时刻采样，不传 0、不沿用上个事件时间；测试注入固定时钟。协议签名不变。
若用户否决，可调整。
