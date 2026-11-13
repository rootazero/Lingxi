# 灵犀 NSH Windows/Linux/Android UI 下一阶段实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在保留 Windows 首版行为和 Rust L1 语义的前提下，建立可验证的 Windows/Linux 桌面共享 UI 边界，并为 Android 输入法建立独立的移动宿主路线。

**Architecture:** Windows 和 Linux 共享 `nsh/desktop` 的 TSX 工作台、候选布局、主题 token 与稳定的 `DesktopHost` contract；平台层分别实现窗口、配置、资源和宿主生命周期。Android 不直接复用桌面候选窗口，而是使用 Kotlin 原生 Android UI、`InputMethodService` 和移动键盘布局，复用 core/FFI 与明确的输入帧、候选身份、raw/display 和设置语义。

**Tech Stack:** NSH 0.5.0、TypeScript/TSX、Rust 2024、现有 `core/crates/ffi` C ABI、Windows native host、Linux desktop host（目标平台能力须先实测）、Kotlin 原生 Android UI/`InputMethodService`/Android NDK（目标工具链须先实测）、现有 iOS SwiftPM value/bridge 经验。

**Spec:** `docs/superpowers/specs/2026-11-13-nsh-cross-platform-ui-design.md`；该 spec 继承 `docs/superpowers/specs/2026-11-12-windows-nsh-foundation-design.md` 的 Windows L1 基线，并固定 Linux 共享 desktop TSX、Android 原生 IME UI 和平台能力闸门。

## Global Constraints

- `core/` 的 Rust 引擎、词库与 C ABI 全平台共享；平台 UI、生命周期、资源装载、签名与特性适配留在各自 `platform-only` 或平台宿主边界。
- Windows 当前真实首候选可见 P95 仍未达到 20 ms；保持现有真实 1×1 GDI 测量口径，不能减少样本、改 stopwatch 边界或以 headless 结果替代。
- 不新增 IPC、不重写引擎、不复制拼音/候选/分页/学习/提交算法，不改变已有 FFI 结构、版本和 raw input 语义。
- Windows/Linux 桌面复用 `nsh/desktop` TSX；Android 不强行复用桌面窗口和 resize 模型，只有经过 target 能力验证的纯值/contract 才可共享。
- Linux/Android 当前没有已交付实现；编译通过不等于真实原生验收通过。每个平台单独记录构建、功能、视觉和输入法验收。
- 凭据只允许存入 `config.json` 的 `cloudApiKey` 明文字段；不使用 Keychain、DPAPI 或其他系统凭据服务。
- 不扩大到 Windows TSF、Linux fcitx5 注册、Android 云同步、AI/L2/L3/L4、语音、剪贴板或账户体系，除非先更新设计并重新确认范围。
- 不提交 `core/data/out`、词库生成物、打包产物或生成客户端；不直接修改生成文件；不推送远端。
- 测试从对应 package 或 platform 目录运行，遵守仓库 Cargo 锁与内存门槛；完整仓库检查使用项目规定的命令。

## Review Focus

- **Desktop contract 漂移：** Linux 适配不能改变 Windows 的 `DesktopSnapshot`、`DesktopSettings`、候选绝对索引或 commit 消费语义；由 Task 2 的 contract parity tests 固定。
- **资源与配置路径错误：** 开发路径、打包路径、XDG 路径和 Android sandbox 路径必须分别解析，缺词库时显示明确错误而不是静默回退；由 Task 3/Task 5 的资源和坏配置测试固定。
- **FFI 借用数据泄漏：** 下一次 host 调用后，TSX/移动 UI 仍必须持有有效的 owned snapshot；由 Task 2 和 Task 5 的深拷贝回归测试固定。
- **候选身份和 stale event：** 旧 generation、旧 session 或旧 Android composition 的候选点击不得提交新组合内容；由 Task 2、Task 5 的 candidate identity tests 固定。
- **平台 UI 误复用：** Android 的 IME 生命周期、`InputConnection` 和可用高度变化不能依赖桌面窗口事件；由 Task 5/Task 6 的生命周期与 instrumented tests 固定。
- **性能和验收口径：** 各平台分别报告 P50/P95/P99；未进行真实屏幕、真实 IME 或真实设备验证的结果不得写成达标。

---

### Task 1: 固化跨平台目标、能力矩阵和边界决策

**Files:**
- Create: `docs/superpowers/specs/2026-11-13-nsh-cross-platform-ui-design.md`
- Modify: `docs/superpowers/plans/2026-11-13-nsh-cross-platform-ui-next-session-prompt.md`（只在能力核对改变既定边界时更新）
- Test/verification: `nsh --help`、NSH target help、Linux/Android toolchain probes

**Interfaces:**
- Produces a written decision for `desktop shared UI`, `Linux host`, `Android IME host`, and `core/FFI` ownership.
- Produces a capability table with target, required toolchain, runnable command, result, and limitation.
- Does not modify product code.

- [ ] **Step 1: Record the clean starting point**

  Run from `D:/Workspace/Lingxi`:

  ```powershell
  git status --short --branch
  git log -1 --oneline
  ```

  Expected: `main`, clean worktree, HEAD is or contains `67c21579` (`chore(windows): ignore generated platform-only lockfile`).

- [ ] **Step 2: Verify NSH target capabilities**

  Inspect the installed NSH 0.5.0 CLI help and attempt the smallest target probes for the available desktop targets. Record exact errors for unsupported Linux or Android targets. Do not install a new runtime or rewrite the app during this step.

- [ ] **Step 3: Verify platform toolchains**

  Check the local Linux cross target/container/runner, Android SDK/NDK/Gradle/Kotlin toolchain, and available emulator/device access. A missing toolchain is a recorded blocker, not a reason to claim the target is supported.

- [ ] **Step 4: Write the cross-platform design spec**

  Document the default decision: Windows/Linux share desktop TSX; Android uses a separate native Kotlin IME surface and shares only typed value contracts and Rust L1 semantics. Include the exact supported targets, rejected alternatives, directory map, contract ownership, validation gates, and the condition that a failed target probe stops implementation at the smallest useful boundary.

- [ ] **Step 5: Review the boundary before code**

  Compare the new spec with `docs/superpowers/specs/2026-11-12-windows-nsh-foundation-design.md`, `nsh/desktop/src/lib.rs`, `nsh/desktop/native.ts`, and `apple/ios/Package.swift`. Resolve any interface contradiction before moving to Task 2.

- [ ] **Step 6: Commit the decision**

  ```powershell
  git add docs/superpowers/specs/2026-11-13-nsh-cross-platform-ui-design.md docs/superpowers/plans/2026-11-13-nsh-cross-platform-ui-next-session-prompt.md
  git commit -m "docs: define cross-platform NSH UI boundaries"
  ```

### Task 2: Stabilize the shared desktop native contract

**Files:**
- Modify: `nsh/desktop/Cargo.toml`
- Modify: `nsh/desktop/src/lib.rs`
- Modify: `nsh/desktop/native.ts`
- Modify: `nsh/desktop/App.tsx`
- Modify: `nsh/desktop/Workbench.tsx` only if platform-neutral initialization requires it
- Test: `nsh/desktop/native.test.ts`, `nsh/desktop/Workbench.test.tsx`, `nsh/desktop/workbenchController.test.ts`

**Interfaces:**
- Preserve the TypeScript exports `DesktopHost`, `createUserHost`, `DesktopSnapshot`, `DesktopSettings`, `SettingsResult`, `DesktopInfo`, `InfoResult`, `CandidateItem`, `DesktopKey`, and `DesktopStatus`.
- Preserve host methods `snapshot()`, `processKey(key)`, `select(index)`, `settings()`, `applySettings(settings)`, `reloadConfig()`, `info()`, `persist()`, and `consumeCommit()` with the current owned-result semantics.
- Introduce a Rust platform boundary behind the NSH module so `nsh/desktop/src/lib.rs` contains serialization/module glue while Windows/Linux implementations remain in `platform-only/{windows,linux}`.
- Do not make TSX import `WindowsHost`, Linux host types, Win32 APIs, XDG APIs, or Android types.

- [ ] **Step 1: Add contract parity tests before refactoring**

  Assert that a host implementation returns owned snapshots, uses absolute candidate indices, consumes each commit once, preserves the previous valid snapshot on engine error, and round-trips all current settings fields including `candidateOrientation` and `candidateHorizontalWidth`.

- [ ] **Step 2: Run the focused desktop tests**

  Run from `nsh/desktop` with the repository NSH executable:

  ```powershell
  nsh test .
  ```

  Expected: the existing tests pass before the adapter change; any new parity test that requires a Linux host remains explicitly gated until Task 3.

- [ ] **Step 3: Extract platform-neutral module glue**

  Keep `DesktopSnapshotObject`, `DesktopConfigObject`, conversion code, `DesktopStatus`, and JS object registration in the shared NSH crate. Move platform-specific host construction and resource/config path selection behind a small platform implementation boundary selected at compile time. Keep the current Windows behavior byte-for-byte at the public TypeScript contract.

- [ ] **Step 4: Run Windows focused checks**

  Run:

  ```powershell
  nsh check nsh/desktop
  nsh test nsh/desktop
  ```

  Expected: all existing Windows NSH tests pass and the TypeScript exports remain unchanged.

- [ ] **Step 5: Run an independent contract review**

  Inspect the diff for accidental Windows API leakage into TSX/core, changed ABI versions, changed key mapping, changed config semantics, or a second candidate/commit implementation. Fix any finding before proceeding.

### Task 3: Build the smallest Linux desktop host

**Files:**
- Create: `platform-only/linux/Cargo.toml`
- Create: `platform-only/linux/src/lib.rs`
- Create: `platform-only/linux/src/host.rs`
- Create: `platform-only/linux/src/config.rs`
- Create: `platform-only/linux/src/resources.rs`
- Create: `platform-only/linux/tests/host.rs`
- Modify: `nsh/desktop/Cargo.toml` and compile-time platform selection from Task 2
- Test: Linux host and resource/config tests

**Interfaces:**
- Export a `LinuxHost` with the same logical methods and result semantics as `WindowsHost`: `create`, `failed`, `process_key`, `select`, `snapshot`, `settings`, `apply_settings`, `reload_config`, `info`, `persist`, and `consume_commit`.
- Use XDG paths: configuration under `$XDG_CONFIG_HOME/Lingxi/config.json` or `~/.config/Lingxi/config.json`; learning data under `$XDG_DATA_HOME/Lingxi/learning` or `~/.local/share/Lingxi/learning`.
- Resolve development and packaged dictionaries through explicit resource roots; never hardcode a Windows path or silently fall back from a packaged runtime to checkout data.
- Keep config atomic-write, unknown-field preservation, invalid-config behavior, learning debounce, and missing-dictionary status aligned with Windows.

- [ ] **Step 1: Write Linux config/resource tests**

  Cover XDG default and override paths, missing/invalid JSON, unknown-field preservation, atomic replacement failure, packaged resource lookup, missing `base.lx`/`domain.lx`, and no development fallback in packaged mode.

- [ ] **Step 2: Write Linux host behavior tests**

  With real core resources and a temporary XDG directory, cover `process_key`, selection, paging, commit consumption, settings application, reload, persistence, and previous-snapshot retention after an engine error. Do not duplicate engine algorithms in the test.

- [ ] **Step 3: Implement the thin Linux host**

  Reuse the existing core/FFI boundary and Windows host semantics. Platform code owns only paths, config store, resource discovery, lifecycle, and any Linux-specific window integration required by the verified NSH target.

- [ ] **Step 4: Run Linux checks in an actual Linux environment**

  Run the exact platform package tests and compile the NSH desktop target. If the current machine cannot provide a Linux runner, use the project’s supported CI/container mechanism or stop with the exact missing-environment evidence; do not claim Linux support from a Windows cross-compile alone.

- [ ] **Step 5: Commit the independently testable Linux host**

  ```sh
  git add platform-only/linux nsh/desktop
  git commit -m "feat(linux): add desktop host contract"
  ```

### Task 4: Run the shared desktop UI on Linux and validate native behavior

**Files:**
- Modify: `nsh/desktop/README.md` or the existing desktop documentation location
- Modify: `platform-only/linux/README.md`
- Create: Linux-native QA scripts/artifacts outside the repository when possible
- Test: existing `nsh/desktop` TSX tests plus Linux host/integration tests

**Interfaces:**
- Uses the unchanged shared `nsh/desktop` component tree and the `DesktopHost` contract from Task 2.
- Produces a Linux-specific launch/build command, resource staging rule, screenshot set, and measured latency report.

- [ ] **Step 1: Verify launch and input capture**

  Launch the packaged or development Linux desktop app in the actual supported display backend. Confirm the workbench receives `nihao`, candidates appear, selection/space/enter/backspace/Esc work, and committed text is shown.

- [ ] **Step 2: Verify settings and layout**

  Exercise page size, horizontal/vertical layout, width 280/800, light/dark theme, resize, config reload, and restart persistence through native Linux controls or the documented automation path.

- [ ] **Step 3: Measure Linux performance with the real boundary**

  Report P50/P95/P99 for key handling and first candidate visibility using a Linux-native observation method. Keep the Windows 1×1 GDI evidence separate; do not merge platform metrics.

- [ ] **Step 4: Record limitations and review the shared UI**

  If the Linux backend exposes different text metrics, focus behavior, or frame timing, adjust semantic tokens/layout inputs at the shared boundary only when the behavior remains correct on Windows. Do not introduce platform conditionals throughout the TSX tree.

- [ ] **Step 5: Commit the Linux native validation record**

  ```sh
  git add platform-only/linux README.md docs
  git commit -m "docs(linux): record native desktop validation"
  ```

### Task 5: Define the Android L1 IME contract and build skeleton

**Files:**
- Create: `android/` Gradle project or the directory selected by Task 1’s design spec
- Create: Android `InputMethodService` entry point and manifest metadata
- Create: Kotlin native keyboard/candidate views and theme resources
- Create: Rust C ABI/NDK bridge wrapper using the existing `core/crates/ffi` header
- Create: typed Android frame, candidate identity, settings, and configuration value types
- Test: JVM unit tests for frame decoding, raw/display separation, candidate identity, config paths, and lifecycle state

**Interfaces:**
- `LingxiInputMethodService` owns the Android session lifecycle and one Rust host instance per active editor session; its keyboard and candidate surface is implemented with Kotlin native Android views.
- `AndroidInputConnectionAdapter` is the only type that calls `InputConnection`; it exposes typed operations for composing text, committed text, deletion, editor action, and input context.
- `AndroidFrame` contains owned preedit segments, raw input, display pinyin, candidates with generation/session identity, highlight/window state, commit, and typed errors. It must not expose C pointers or desktop window concepts.
- `AndroidCandidateToken` must reject stale session/generation/absolute-index selections before calling Rust.
- `AndroidConfigurationStore` uses the Android app-private config path and preserves the same settings keys/defaults as desktop where meaningful; it does not use a credential service.

- [ ] **Step 1: Write the failing JVM contract tests**

  Cover raw input vs display pinyin, commit-first then composing-text application, owned frame decoding after native storage changes, stale candidate rejection, empty/null input context, config defaults/unknown fields, and lifecycle reset on editor change.

- [ ] **Step 2: Verify the Android toolchain and run the failing tests**

  Use the exact Gradle/JDK/NDK versions found in Task 1. Expected: tests fail because the Android skeleton and typed boundary do not yet exist; if the toolchain is unavailable, record the blocker in the spec instead of creating an unverifiable project.

- [ ] **Step 3: Implement the minimal service and bridge**

  Use the existing C ABI and deep-copy all values at the bridge boundary. Keep Rust host calls serialized on the service’s owning dispatcher. Use Android composing-text APIs for marked text and `commitText` only for `frame.commit`; never commit display pinyin.

- [ ] **Step 4: Run JVM and native bridge tests**

  Run the focused Gradle unit tests and the Rust FFI tests required by the project. Expected: PASS with no core algorithm changes.

- [ ] **Step 5: Commit the Android contract skeleton**

  ```sh
  git add android
  git commit -m "feat(android): add L1 IME contract"
  ```

### Task 6: Implement the Android keyboard UI and native acceptance

**Files:**
- Modify: Android `InputMethodService` and keyboard view files from Task 5
- Create: Android settings activity or preferences screen
- Create: Android candidate row/mobile layout and theme resources
- Test: JVM, instrumented emulator, and physical-device acceptance artifacts

**Interfaces:**
- Mobile UI is implemented with Kotlin native Android views and consumes only `AndroidFrame`, `AndroidCandidateToken`, typed settings, and service actions.
- Candidate layout adapts to available width/height and orientation; it does not reuse desktop horizontal width 280/800 as a fixed window contract.
- The keyboard remains usable with no network, no cloud API key, and no optional AI resources.

- [ ] **Step 1: Implement the minimal mobile composition flow**

  Support alphabet input, preedit display, candidate selection, page navigation, space/enter/backspace/Esc equivalents, and committed text insertion through `InputConnection`.

- [ ] **Step 2: Add mobile settings**

  Support at least full pinyin/Xiaohe selection, page size where usable, learning pause, and the same raw/display semantics. Persist to app-private config and keep unknown fields.

- [ ] **Step 3: Run instrumented emulator tests**

  Cover service creation/destruction, editor switching, dark/light theme, compact/expanded available height, candidate taps, stale taps after reset, and config restart.

- [ ] **Step 4: Perform real Android acceptance**

  On a supported emulator and at least one physical device if available, verify Chinese input in a real editor, candidate selection, configuration persistence, no crash when context is unavailable, and measured input/candidate latency. Save screenshots and reports outside the repository.

- [ ] **Step 5: Record unsupported Android cases explicitly**

  Mark unavailable Android versions, hardware keyboards, split/floating layouts, or missing physical-device coverage as unverified; do not infer them from emulator tests.

### Task 7: Integrate documentation, review, and release gates

**Files:**
- Modify: `README.md`
- Modify: `platform-only/windows/README.md` only for cross-platform pointers and current Windows limitations
- Modify/Create: platform architecture map under `docs/architecture/`
- Create: cross-platform validation report under `docs/superpowers/verification/`

**Interfaces:**
- Documentation identifies the shared TSX/native contract, Windows/Linux desktop hosts, Android IME host, resource/config ownership, and unsupported targets.
- Validation report includes exact commit, resource identity, commands, P50/P95/P99 data, screenshots/artifact paths, toolchain versions, and unverified items.

- [ ] **Step 1: Run the required checks for every changed package**

  Windows: `bun run check` from the repository root where applicable, `nsh check nsh/desktop`, `nsh test nsh/desktop`, and the full Windows build script. Linux and Android use their own package checks and real native commands from Tasks 3–6.

- [ ] **Step 2: Run an independent review**

  Review for platform leakage, changed FFI semantics, unsafe config fallback, stale candidate commits, missing native evidence, and claims that exceed the tested platform/toolchain.

- [ ] **Step 3: Update docs with honest status**

  Keep Windows latency P95 unmet and installer/signing incomplete until new evidence changes them. List Linux/Android as implemented only after their native acceptance gates pass.

- [ ] **Step 4: Commit each independently testable milestone**

  Use conventional commits scoped to the affected platform. Do not create a single opaque cross-platform rewrite commit.

- [ ] **Step 5: Verify final main state**

  ```powershell
  git status --short --branch
  git log --oneline --decorate -12
  ```

  Expected: intended commits are on `main`, worktree is clean, no push was performed.

## Self-review checklist

- [ ] The plan keeps Windows/Linux shared UI separate from Android IME UI.
- [ ] Every platform-specific path has an explicit host/config/resource owner.
- [ ] The plan preserves the current `DesktopHost` public contract and core/FFI semantics.
- [ ] Unsupported local toolchains stop at a documented gate instead of producing unverifiable code.
- [ ] Each native acceptance requirement has a platform-specific command and evidence type.
- [ ] Windows P95, installer/signing, and gstack limitations remain visible.
- [ ] No task asks the implementer to edit generated client files or commit ignored dictionaries/packaged artifacts.
