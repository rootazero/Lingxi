# 跨平台边界与构建契约

> 这是 `CLAUDE.md` 与 `AGENTS.md` 中“共享引擎 / platform-only”规则的执行细则。若本文件与代码冲突，先修正本文件与对应 spec，再改代码。

## 不可变边界

- `core/` 是唯一共享语言引擎、词库格式、学习数据模型和 C ABI；macOS、iOS、CLI 都从同一份 Rust 源码与 `core/data/out` 词库构建。平台宿主不得复制或重写 Rust 引擎逻辑。
- 平台 UI、生命周期、输入代理、权限、资源装载和签名属于平台适配；不得进入 `core/`。macOS 与 iOS 不共享 UI 或事件路由。
- `apple/ios/**` 与 `apple/macos/**` 是 `platform-only` 边界；平台专属引擎适配、构建辅助和特殊资源入口必须留在对应目录/target。共享 target 不得编译这些模块，平台 target 通过 FFI 调用公共 ABI。

## NSH cross-platform desktop and IME boundary (2026-11-13)

The approved NSH boundary is [the 2026-11-13 design](../superpowers/specs/2026-11-13-nsh-cross-platform-ui-design.md). Windows desktop is implemented and tested. Android has a native IME and an NSH settings surface, with emulator verification recorded below. Linux remains design-defined and awaits a native runner and display backend.

### Shared contract and ownership

- `nsh/desktop/App.tsx`, `Workbench.tsx`, `Preferences.tsx`, `CandidateView.tsx`, `candidate/candidate-layout.ts`, `theme.ts`, and their tests form the shared desktop UI. They depend on the value types and methods in `nsh/desktop/native.ts`, not on Win32, XDG, Android, or host-specific types.
- The desktop contract retains `DesktopHost`, `DesktopSnapshot`, `DesktopSettings`, `SettingsResult`, `DesktopInfo`, `InfoResult`, `CandidateItem`, `DesktopKey`, and `DesktopStatus`, with `snapshot()`, `processKey(key)`, `select(index)`, `settings()`, `applySettings(settings)`, `reloadConfig()`, `info()`, `persist()`, and one-shot `consumeCommit()` semantics. Snapshots are owned values, candidate selection uses absolute indices, and `rawInput` remains distinct from `displayPinyin`.
- `platform-only/windows` owns Windows lifecycle, `%APPDATA%/Lingxi` configuration, FFI lifetime and the process dictionary worker. Production resources come from a verified compatible release in `dict/`; `core/data/out` remains a development/test input and the independent data build source.
- Future `platform-only/linux` owns XDG configuration/data paths, Linux resource resolution, lifecycle, and a host implementing the same logical desktop contract after a Linux runner and display backend are available.
- `platform-only/android` owns `LingxiInputMethodService`, mobile layout, app-private resources, and `AndroidInputConnectionAdapter`. The Kotlin host uses the shared Track A FFI via JNI. `nsh/mobile` renders management and settings through the Android `NshView` host contract.
- `core/` and `core/crates/ffi` remain platform-independent. Platform hosts may copy ABI results into owned frames, but platform UI types and borrowed C pointers do not cross into TypeScript or Kotlin.

### 桌面候选框导航

[桌面候选框：行导航、刷新与验收](desktop-candidate-navigation.md)记录 macOS 展开候选框的稳定视口规则、选择身份与缓存边界，以及 Windows/Linux 的移植顺序和实机验收方法。跨平台复用交互规则，不复用 macOS 窗口代码。

### Target status and native gates

| Target | Status | Required evidence before support claim |
| --- | --- | --- |
| Windows desktop | Implemented and tested | Windows Rust tests, `nsh check`, `nsh test`, release package, real input/settings/visual evidence, and resource/config failure evidence. The real-screen first-candidate P95 is still 33.9529 ms, above the 20 ms target; installer and signing remain incomplete. |
| Linux desktop | Design-defined; blocked | A runnable Linux environment and display backend; Linux host/resource/config tests; real window input/settings/resize; screenshots; and separate P50/P95/P99 measurements. Windows cross-build or headless output cannot satisfy this gate. |
| Android IME | Implemented with x86_64 emulator coverage | [Android verification](../superpowers/verification/2026-11-27-android-ime-nsh.md) records toolchain, builds, device results, and remaining support gates for lifecycle, real `InputConnection` input, accessibility, and P50/P95/P99 measurements. |

Unsupported or unverified local toolchains stop at the corresponding gate. The complete evidence ledger is [the cross-platform validation report](../superpowers/verification/2026-11-13-nsh-cross-platform-ui.md).

## 资源契约

- 完整词库独立构建，规范输入仍为 `core/data/out/base.lx` + `domain.lx` 与配套词表、辅助码及许可；App 不内置词库，`seed.lx` 仅作显式开发 / 测试输入。该规则替代早期 bundle 资源契约。
- 首次启动只自动下载基础词库、官方 domain 及其依赖；其余扩展与全部辅助码表按需下载，下载后不自动选中。资源附件放在本仓库的 GitHub Releases，标签为 `dict-<release_id>`；渠道文件在 `dictionary-channel` 分支，地址为 `https://raw.githubusercontent.com/rootazero/Lingxi/dictionary-channel/channels/stable.json`（2026-12-27 修订）。范围规则见 [辅助码与按需下载设计](../superpowers/specs/2026-12-22-auxiliary-code-tables-design.md)，各平台共用 [范围样例](../../distribution/fixtures/resource-scope/cases.json)。
- 发布渠道与兼容协议见 [独立分发设计](../superpowers/specs/2026-11-13-dictionary-distribution-design.md)。宿主下载、校验和原子安装，输入路径与 iOS 键盘不下载；Swift 的 `LingxiDictionaryStorage` 仅提供本地协议与安装读取，联网的 `LingxiDictionaryDistribution` 只进入宿主。
- 安装目录与 `config.json` 同根：macOS Application Support/Lingxi、Windows `%APPDATA%/Lingxi`、Linux XDG config/lingxi、iOS App Group、Android 私有 filesDir；统一 `dict/base`、`dict/extensions`、`dict/auxiliary`，官方版本和用户导入分开，持久引用相对根目录。Android 已实现应用私有目录下的验证和原子激活。Linux 沿用同一目录布局，由独立命令 `lingxi-dict` 下载，并与 Windows 共用 `platform-only/dictionaries`；手动放置的词库在没有官方版本时继续可用。
- App 构建 gate 拒绝混入词库；独立资源发布 gate 校验版本、依赖、原生格式、SHA-256、大小与许可。生产打包必须显式提供 HTTPS `LINGXI_DICTIONARY_CHANNEL_URL`；本地测试不伪造生产渠道。
- iOS 键盘扩展在资源不可用时必须明确失败并保留可诊断信息，不能静默切到空引擎；学习目录不可用只关闭学习，不关闭 L1。

## 构建与签名

- 桌面安装范围与用户数据范围分离。Windows 安装向导提供「所有用户」（默认，写入系统 Program Files）与「仅当前用户」（无需提权）两个选项；配置、学习与词库仍按用户独立存放。未来 Linux 安装交付须提供同等范围选择，默认系统级；操作系统包管理器只支持系统级时，另提供明确的当前用户安装入口，按 Linux/XDG 路径与权限规则落地，不复用 Windows 安装器。
- 直接在 Xcode 构建 iOS 前，首次检出或更新 Rust/FFI 后，从仓库根运行 `bash apple/ios/Scripts/build-rust-ios.sh`。Xcode 使用生成的本地静态库，不会自动重建 Rust；Debug 与 Release 的模拟器构建都只支持 `arm64`。
- simulator CI lane：复用共享 Rust simulator archive，使用 `CODE_SIGNING_ALLOWED=NO`；interactive simulator lane 使用 Xcode 本地签名，供键盘宿主连接验证。
- device/archive lane：必须显式提供 Apple signing identity、team/profile 或 `xcodebuild` 等价签名参数；未提供时只能报告“未执行”，不得伪造已签名结果。
- Xcode 构建前只清理已知旧词库 staging，不进行网络下载；不得未经审查加入 Xcode shell-script build phase。资源更新由宿主生命周期服务异步执行。

## 变更检查

```text
Rust/core 改动：确认 macOS、iOS、CLI ABI/行为仍共享；
Swift/UI/签名/资源 staging 改动：限定在对应 platform-only 目录；
词库改动：从 core/data/out 重新生成并更新 provenance；
构建改动：同时验证 unsigned simulator 与（有签名输入时）device/archive lane。
```
