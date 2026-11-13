# 灵犀 NSH 跨平台 UI 边界设计

- 日期：2026-11-13
- 状态：已批准（Task 1 决策提交 `ce1ce59b`）
- 依据：`docs/superpowers/specs/2026-11-12-windows-nsh-foundation-design.md`、`docs/superpowers/plans/2026-11-13-nsh-cross-platform-ui-next.md`
- 验证环境：Windows 11 虚拟机；NSH 0.5.0；Rust 1.99.1；当前提交 `67c21579`

## 1. 意图

下一阶段把现有 Windows NSH L1 工作台整理成可验证的桌面共享边界，并为 Android 输入法建立独立的移动宿主边界。目标是保留 Windows 已交付的输入、候选、设置、资源和 raw input 语义，同时避免为了“跨平台”复制引擎或把桌面窗口模型硬塞进 Android IME。

这份设计先固化边界和验证闸门。Linux 与 Android 当前没有本机原生验收环境，因此本阶段不把编译、目录存在或 headless 结果写成平台支持声明。

## 2. 目标

1. Windows 和 Linux 共享 `nsh/desktop` 的 TSX 工作台、候选布局、主题 token 与稳定的 `DesktopHost` contract。
2. Windows/Linux 平台宿主分别负责窗口生命周期、配置路径、资源解析、学习数据路径和 FFI host 实例。
3. Android 使用独立的 `InputMethodService`、移动候选布局和 `InputConnection` 适配器。
4. Android 只共享经过明确建模的值语义：L1 输入帧、候选身份、raw/display pinyin、设置字段和错误状态；不共享桌面窗口、resize、焦点或 NSH workbench 事件模型。
5. 保持 `core/`、词库和现有 C ABI 的平台无关性，不增加 IPC，不复制拼音、候选、分页、学习或提交算法。
6. 每个平台以自己的构建、功能、视觉/IME 和 P50/P95/P99 证据判定状态。

## 3. 非目标与失败条件

本阶段不实现 Windows TSF、Linux fcitx5 注册、Android 云同步、AI/L2/L3/L4、语音、剪贴板、账户、安装器或签名。

如果 Linux 没有可运行的 Linux 显示环境，Linux 工作停止在设计和最小适配边界；不得用 Windows 上构建出的 host 代替 Linux 原生验收。如果 Android SDK/NDK/Gradle/JDK 或 emulator/device 不可用，Android 工作停止在设计和工具链记录；不得创建无法运行验证的完整 IME 项目。

Windows 当前真实屏幕首候选可见 P95 仍高于 20 ms。这个事实继续沿用现有 1×1 GDI、201 样本的测量口径，不通过减少样本、改 stopwatch 边界或 headless 结果来改写。

## 4. 方案与取舍

### 方案 A：共享桌面 TSX + 稳定 native contract；Android 独立 IME（采用）

Windows/Linux 共用 `nsh/desktop` UI，平台实现同一组逻辑 host 方法和 owned snapshot 结果。Android 通过自己的服务、移动布局和输入连接共享 core/FFI 语义及明确的值对象。

优点是保留 Windows 现有行为，Linux 不复制候选 UI，Android 生命周期与 `InputConnection` 可以按移动平台正确建模。代价是需要先把当前 `nsh/desktop/src/lib.rs` 中直接依赖 `lingxi-windows` 的 glue 抽成编译时平台边界，并维护桌面与移动两套事件/UI 适配器。

### 方案 B：Windows/Linux 各自复制桌面 UI

每个平台单独维护 TSX 或原生 UI，平台差异直接写入候选和设置组件。它可以绕过共享 host 的初始抽象，但会复制布局、主题、提交消费和设置语义，未来修复容易只落在一个平台；与保持 Windows/Linux 行为一致的目标冲突，弃用。

### 方案 C：Android 复用桌面候选窗口/resize/workbench

把桌面 `DesktopHost` 和窗口事件直接搬到 Android，再用条件分支适配 IME。Android 的编辑器生命周期、可用高度、`InputConnection` 和 composition reset 与桌面窗口不同；这种方案会把平台事件泄漏到共享 UI，且无法保证 stale candidate 和 commit 顺序，弃用。

### 方案 D：新增共享引擎进程或 IPC 服务

让 Windows/Linux/Android 通过一个进程共享引擎状态。它会引入序列化、调度、失败恢复和进程生命周期复杂度，增加 L1 按键路径延迟，并违反本阶段不新增 IPC 的约束，弃用。

## 5. 能力核对

| 目标 | 已运行的命令/探针 | 结果 | 对实施的限制 |
| --- | --- | --- | --- |
| Windows 起点 | `git status --short --branch`; `git log -1 --oneline --decorate` | `main` 干净；`67c21579 chore(windows): ignore generated platform-only lockfile`；与 `origin/main` 相同 | 计划中“至少包含 `dedd0002`”的预期已过时，但当前提交包含 Windows 现有证据；不回退、不重置 |
| NSH CLI | `C:/Users/zou/AppData/Local/nsh/bin/nsh.exe --help` | NSH 0.5.0 提供 `run --target windows|linux|android`；另有 `component` 管理运行时 | Linux/Android target 名称可识别，不等于当前机器能原生运行 |
| Windows desktop | `nsh check nsh/desktop`; `nsh test nsh/desktop` | check 通过；现有 NSH 测试通过（输出包含 `Preferences.test.tsx` 和 `native.test.ts`） | Windows 继续作为行为基线 |
| Linux NSH host | `nsh run --target linux nsh/desktop` | Rust crate 与 TSX 构建完成；随后退出并报告：`error the Linux host exited with exit code: 1`、`nsh-linux-host runs on Linux` | 当前 Windows 不能提供 Linux 原生窗口/运行环境；只能做适配代码和静态检查，不能宣称 Linux native pass |
| Linux Rust target | `rustup target list --installed` | 仅见 `x86_64-pc-windows-msvc`、`aarch64-apple-ios`、`wasm32-unknown-unknown` | 没有 Linux target；无 WSL distro、Docker 或其他 Linux runner |
| Android target | `nsh run --target android nsh/desktop` | 立即失败：`error Android SDK not found: install it and set ANDROID_HOME` | 不创建可运行性未知的完整 Android 项目；先补工具链或 CI/device 环境 |
| Android runtime | `nsh component list` | `android not installed`、`android-symbols not installed` | NSH Android 运行时未安装；安装属于后续环境准备，不在本次设计闸门内自动执行 |
| Android toolchain | 环境变量、SDK 目录、`java`、`gradle`、`adb`、`wsl.exe -l -q` 探针 | 无 `ANDROID_HOME`/SDK 目录；`java`、`gradle`、`adb` 不在 PATH；无 WSL distro；无 Docker | Android 构建、emulator 和 physical-device 验收未验证 |

结论：Windows 桌面路径可继续作为已验证基线；Linux 和 Android 进入“设计已确定、原生实现未验证”的状态。能力失败只阻止对应平台的原生实现和验收，不改变共享边界，也不授权用替代环境冒充目标平台。

## 6. 边界与所有权

### 6.1 共享桌面 UI

`nsh/desktop/App.tsx`、`Workbench.tsx`、`Preferences.tsx`、`CandidateView.tsx`、`candidate/candidate-layout.ts`、`theme.ts` 和相关 TSX 测试属于 Windows/Linux 共享层。它们只能依赖 `nsh/desktop/native.ts` 的值类型和 `DesktopHost` 方法，不导入 Win32、XDG、Android、WindowsHost 或 LinuxHost 类型。

共享 TypeScript contract 保持现有名称和语义：

- 类型：`DesktopHost`、`DesktopSnapshot`、`DesktopSettings`、`SettingsResult`、`DesktopInfo`、`InfoResult`、`CandidateItem`、`DesktopKey`、`DesktopStatus`。
- 方法：`snapshot()`、`processKey(key)`、`select(index)`、`settings()`、`applySettings(settings)`、`reloadConfig()`、`info()`、`persist()`、`consumeCommit()`。
- `DesktopSnapshot` 的候选使用绝对索引；`commit` 是一次性消费结果；快照是 native 边界复制后的 owned 值；engine error 保留上一有效快照并暴露可读错误。
- `rawInput`、`displayPinyin` 和 preedit 分离；回车上屏继续使用 raw input 语义。

`nsh/desktop/src/lib.rs` 目前同时承担 NSH JS 对象注册/序列化 glue 和 `lingxi_windows::WindowsHost` 具体构造。Task 2 才能把 host 构造、资源路径和配置路径移到编译时平台实现；在此之前不得声称已经有 Linux host contract。

### 6.2 Windows host

`platform-only/windows` 继续拥有 Windows 配置、资源、学习目录、FFI 生命周期和 Windows 原生资源/窗口适配。当前已验证行为和错误语义是 desktop contract 的基准，包括：打包资源缺失时报错且不回退到 checkout；坏 JSON 保留旧文件；配置字段和未知字段规则；owned snapshot；commit 只消费一次。

不改变现有 Windows ABI、key mapping、config keys、dictionary source、raw input 语义或真实性能测量口径。

### 6.3 Linux host

未来 `platform-only/linux` 负责 XDG 配置与数据路径、Linux 资源解析、FFI host 生命周期和经能力探针确认的 Linux 窗口宿主。预定路径是 `$XDG_CONFIG_HOME/Lingxi/config.json` 或 `~/.config/Lingxi/config.json`，学习数据是 `$XDG_DATA_HOME/Lingxi/learning` 或 `~/.local/share/Lingxi/learning`。

Linux host 必须实现与 Windows host 相同的逻辑方法、owned snapshot、绝对候选索引、commit 消费和错误保留语义。开发资源与打包资源必须显式区分；打包运行时缺词库时显示错误，不能静默使用 checkout 数据。

这些要求在获得实际 Linux runner/display backend 前只作为实现契约，不作为已交付功能。

### 6.4 Android host

Android 未来使用单独目录（默认 `android/`，最终路径由工具链探针和实现计划确认）并由 `LingxiInputMethodService` 拥有一个活动编辑器会话的 Rust host。键盘和候选 UI 采用 Kotlin 原生 Android UI（以 `InputMethodService` 的 view/lifecycle 为宿主），不依赖 NSH Android renderer；NSH Android target 只作为后续独立实验，不是本阶段 Android 产品面的前置条件。`AndroidInputConnectionAdapter` 是唯一调用 `InputConnection` 的类型。

Android 共享的值边界包括：

- `AndroidFrame`：owned preedit、raw input、display pinyin、带 session/generation/absolute-index 身份的候选、窗口状态、commit 和 typed error。
- `AndroidCandidateToken`：点击前校验 session、generation、composition/absolute-index 身份；stale token 直接拒绝，不调用 Rust。
- Android settings/config value：复用有意义的键名和默认值，存入 app-private `config.json`，保留未知字段，不使用 credential service。
- `InputConnection` 操作：设置 composing text、提交 `frame.commit`、删除组合、editor action 和输入上下文，全部通过 typed adapter。

Android 不共享桌面候选窗口、desktop resize、桌面焦点事件、NSH workbench 初始化或固定横排宽度 280/800。移动布局按可用高度/宽度和方向重新计算。

### 6.5 Core/FFI

`core/`、词库和现有 `core/crates/ffi` 是共享底层。平台宿主可以复制 ABI 返回值为各自 owned frame，但不得把 C 指针、借用生命周期或平台 UI 类型暴露到 TypeScript/Kotlin/Java。任何 core/FFI 修改必须另有明确设计和 ABI 回归验证；本边界设计不授权修改现有 ABI。

## 7. 目录与依赖方向

```text
nsh/desktop/
  App.tsx, Workbench.tsx, Preferences.tsx, CandidateView.tsx
  candidate/candidate-layout.ts
  native.ts                 # 稳定 desktop TypeScript contract
  src/lib.rs                # NSH JS 注册、序列化和 compile-time host glue

platform-only/windows/      # Windows host、config、resources、FFI ownership
platform-only/linux/        # Linux host、XDG config、resources、lifecycle（后续）
android/                    # Android IME service、InputConnection、mobile UI（后续）
core/crates/ffi/            # 唯一共享 C ABI
```

依赖方向保持：

```text
nsh/desktop UI → desktop contract/value types
platform host → core/crates/ffi
Android service → Android typed adapter → core/crates/ffi
core/ 与 FFI 不依赖任何平台 UI 或系统 API
```

`nsh/desktop` 的 Rust crate 可以在编译时选择 Windows/Linux host 实现，但 UI 和 public TypeScript contract 不得知道选择细节。Android 不成为 `nsh/desktop` 的桌面 host 实现。

## 8. 验证闸门

1. **Task 2 contract parity gate**：先用现有 Windows host 固定 owned snapshot、绝对候选索引、一次性 commit、错误保留和全部 settings 字段；再抽 adapter。Windows focused tests 必须先通过。
2. **Linux implementation gate**：必须有可运行的 Linux 环境、NSH Linux host 能启动、资源/config/host tests 通过，并完成真实窗口输入、设置、resize 和 P50/P95/P99 测量；否则只提交设计/适配证据。
3. **Android skeleton gate**：必须有可复现的 JDK/Gradle/Kotlin/SDK/NDK 版本和 emulator 或 device；先通过 JVM frame/identity/config/lifecycle tests，再实现 service。
4. **Android native gate**：必须验证 service 生命周期、editor 切换、`InputConnection` composing/commit 顺序、stale candidate 拒绝、无上下文退化、真实中文输入和 P50/P95/P99；emulator 与 physical-device 覆盖分别记录。
5. **Documentation gate**：任何平台只写“implemented/supported”在其 native gate 通过后；未验证项必须列出工具链、设备、显示后端或安装器限制。

## 9. 下一步边界

获得本设计批准后，按既有计划进入 Task 2：在不改变 Windows contract 的前提下添加 parity tests，并将 `nsh/desktop/src/lib.rs` 的平台构造与路径选择抽到最小 compile-time boundary。Task 3/5 的 Linux/Android 实现必须先重新检查对应环境闸门；当前探针结果不授权跳过原生验证。

本设计没有修改 product code、core/FFI、生成文件、词库或打包产物。
