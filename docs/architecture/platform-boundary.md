# 跨平台边界与构建契约

> 这是 `CLAUDE.md` 与 `AGENTS.md` 中“共享引擎 / platform-only”规则的执行细则。若本文件与代码冲突，先修正本文件与对应 spec，再改代码。

## 不可变边界

- `core/` 是唯一共享语言引擎、词库格式、学习数据模型和 C ABI；macOS、iOS、CLI 都从同一份 Rust 源码与 `core/data/out` 词库构建。平台宿主不得复制或重写 Rust 引擎逻辑。
- 平台 UI、生命周期、输入代理、权限、资源装载和签名属于平台适配；不得进入 `core/`。macOS 与 iOS 不共享 UI 或事件路由。
- `apple/ios/**` 与 `apple/macos/**` 是 `platform-only` 边界；平台专属引擎适配、构建辅助和特殊资源入口必须留在对应目录/target。共享 target 不得编译这些模块，平台 target 通过 FFI 调用公共 ABI。

## NSH cross-platform desktop and IME boundary (2026-11-13)

The approved NSH boundary is [the 2026-11-13 design](../superpowers/specs/2026-11-13-nsh-cross-platform-ui-design.md). It records a shared desktop TSX surface for Windows/Linux and an independent Android IME surface. The current implementation status is deliberately asymmetric: Windows desktop is implemented and tested; Linux and Android are design-defined but native implementation and acceptance are blocked by unavailable target environments.

### Shared contract and ownership

- `nsh/desktop/App.tsx`, `Workbench.tsx`, `Preferences.tsx`, `CandidateView.tsx`, `candidate/candidate-layout.ts`, `theme.ts`, and their tests form the shared desktop UI. They depend on the value types and methods in `nsh/desktop/native.ts`, not on Win32, XDG, Android, or host-specific types.
- The desktop contract retains `DesktopHost`, `DesktopSnapshot`, `DesktopSettings`, `SettingsResult`, `DesktopInfo`, `InfoResult`, `CandidateItem`, `DesktopKey`, and `DesktopStatus`, with `snapshot()`, `processKey(key)`, `select(index)`, `settings()`, `applySettings(settings)`, `reloadConfig()`, `info()`, `persist()`, and one-shot `consumeCommit()` semantics. Snapshots are owned values, candidate selection uses absolute indices, and `rawInput` remains distinct from `displayPinyin`.
- `platform-only/windows` owns the Windows lifecycle, `%APPDATA%` configuration and learning paths, FFI host lifetime, and packaged/development resource resolution. Its complete dictionary input is `core/data/out/base.lx` plus `core/data/out/domain.lx`; staged dictionaries and manifests are generated build inputs and remain ignored.
- Future `platform-only/linux` owns XDG configuration/data paths, Linux resource resolution, lifecycle, and a host implementing the same logical desktop contract after a Linux runner and display backend are available.
- Future Android code owns `LingxiInputMethodService`, mobile layout, and `AndroidInputConnectionAdapter`. It shares typed input/frame/settings values and core/FFI semantics only; it does not share desktop windows, resize events, workbench initialization, or fixed desktop candidate widths.
- `core/` and `core/crates/ffi` remain platform-independent. Platform hosts may copy ABI results into owned frames, but platform UI types and borrowed C pointers do not cross into TypeScript or Kotlin.

### Target status and native gates

| Target | Status | Required evidence before support claim |
| --- | --- | --- |
| Windows desktop | Implemented and tested | Windows Rust tests, `nsh check`, `nsh test`, release package, real input/settings/visual evidence, and resource/config failure evidence. The real-screen first-candidate P95 is still 33.9529 ms, above the 20 ms target; installer and signing remain incomplete. |
| Linux desktop | Design-defined; blocked | A runnable Linux environment and display backend; Linux host/resource/config tests; real window input/settings/resize; screenshots; and separate P50/P95/P99 measurements. Windows cross-build or headless output cannot satisfy this gate. |
| Android IME | Design-defined; blocked | Reproducible JDK/Gradle/Kotlin/SDK/NDK versions; JVM, emulator, and device lifecycle/input tests; real `InputConnection` composition/commit evidence; screenshots; and separate P50/P95/P99 measurements. |

Unsupported or unverified local toolchains stop at the corresponding gate. The complete evidence ledger is [the cross-platform validation report](../superpowers/verification/2026-11-13-nsh-cross-platform-ui.md).

## 资源契约

- 完整 L1 词库的唯一输入是 `core/data/out/base.lx` + `core/data/out/domain.lx`，对应 NOTICE 文件随包分发。`seed.lx` 只允许作为显式轻量/测试 fallback，不得冒充完整词库。
- macOS 与 iOS 的资源脚本可以复制文件到各自 bundle，但不得生成不同语义的词库或修改 `.lx` 内容；构建 gate 必须校验来源、SHA-256、文件大小和 bundle 嵌入结果。
- iOS 键盘扩展在资源不可用时必须明确失败并保留可诊断信息，不能静默切到空引擎；学习目录不可用只关闭学习，不关闭 L1。

## 构建与签名

- simulator CI lane：复用共享 Rust simulator archive，使用 `CODE_SIGNING_ALLOWED=NO`；interactive simulator lane 使用 Xcode 本地签名，供键盘宿主连接验证。
- device/archive lane：必须显式提供 Apple signing identity、team/profile 或 `xcodebuild` 等价签名参数；未提供时只能报告“未执行”，不得伪造已签名结果。
- 资源 staging 在 Xcode 构建前由受审计脚本完成；不得未经审查加入 Xcode shell-script build phase 或外部网络依赖。

## 变更检查

```text
Rust/core 改动：确认 macOS、iOS、CLI ABI/行为仍共享；
Swift/UI/签名/资源 staging 改动：限定在对应 platform-only 目录；
词库改动：从 core/data/out 重新生成并更新 provenance；
构建改动：同时验证 unsigned simulator 与（有签名输入时）device/archive lane。
```
