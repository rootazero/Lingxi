# Task 6 Report — L2 模式 / 尾槽 / 上行授权的持久化与下发

## 范围

按 task-6-brief.md / shared-contract.md / task-5-context.md / task-5-followup-report.md 实现，
并按 review 反馈补 3 项：

1. `L2Settings` / `L2Consent` schema + 原子落盘（plist，整份 atomic replace）。
2. 旧 UserDefaults 三键（`LingxiAITrackBLocalEnabled` / `LingxiAITrackBContinuationEnabled` /
   `LingxiAITrackCPolicy`）一次性迁移：旧 `localEnabled` 仅映射 `aiEnabled`；
   旧 `trackCPolicy` **不**生成 Cloud consent；迁移后旧键清空，写入
   `LingxiL2SettingsMigratedV1` 防重复。
3. `L2SettingsStore` 公开 `load()` / `save(_:)` / `loadConsent()` / `saveConsent(_:)` /
   `deleteConsent()`；默认 `aiEnabled=false, mode=.cloud, continuationEnabled=false,
   tailSlots=1`。
4. V2 事件 `ConfigChangedV2`（tag=21）从 `TrackBCoordinator.updateL2Config(_:now_ms:)` 一次下发；
   每次调用 `configRevision` 取自 `L2ConfigV2.configRevision`。
5. `InputController.applyL2Settings(_:consent:)` 先 atomic 落盘，失败抛错保留旧文件 / 旧运行值；
   成功才递增 revision 并下推 V2。`PreferencesWindowController` 通过
   `InputController.active?.applyL2Settings(...)` 推送。
6. `HostSupport` 只依赖 `Foundation` + `L2ProviderMode` 共享枚举；不引入反向
   `HostSupport → AIHostBridge` 依赖。
7. **PreferencesWindowController L2 UI**：AI 启用 / 续写 / 模式 (local/cloud) /
   尾槽 (1/2) / consent 摘要 / 授权与撤回按钮 / Save L2 按钮；详见
   `Sources/InputController/PreferencesWindowController.swift`。
8. **Review 补 1**：`PreferencesWindowController.updateL2Status(settings:consent:)` 根据
   当前 `L2Settings` + `L2Consent` 推导并显示「当前不可用原因」：
   `AI 未启用` / `本地模式` / `缺 Cloud 授权` / `Cloud 已授权`。映射与
   `InputController.cloudPolicy(for:consent:)` 一致。
9. **Review 补 2**：删除 `InputController.pushInitialL2ConfigIfNeeded()` 死代码
   （搜索 `pushInitialL2ConfigIfNeeded` 在 `Sources/` 与 `Tests/` 中均无调用方；
   `activateTrackB` 的真实初始化路径不变）。
10. **Review 补 3**：新增 `InputControllerL2SettingsFailureTests`（2 测试）覆盖
    真实 `InputController.applyL2Settings` 保存失败路径：
    - 注入临时目录 store + 不可写子目录，断言 `applyL2Settings` 抛错、
      `RecordingBridge` 未收到 `ConfigChangedV2`、`currentL2Configuration` 不变。
    - 第一次成功 apply 后切到坏 store 再 apply，断言失败后 revision / V2 计数
      保持上一次成功状态。

## 新增/修改文件（按真实 diff）

### 上一轮 commit 4058224（9 files, 1571 insertions, 19 deletions）

| 路径 | 行数 | 说明 |
|---|---|---|
| `apple/macos/Sources/HostSupport/L2SettingsStore.swift`（新） | 354 | `L2Settings` / `L2Consent` / `L2SettingsStore`；plist 整份 atomic replace；旧 UserDefaults 三键迁移；`withIntermediateDirectories: false`；validate() / 未知 schema 回退 / corruption 回退；consent 独立存储 |
| `apple/macos/Sources/AIHostBridge/AIHostBridge.swift` | +1 | `AIEvent.configChangedV2(identity:config:)` 事件 |
| `apple/macos/Sources/AIHostBridge/AIWireCodec.swift` | +12 | `AIWireCodec.encode` 增加 V2 分支：tag=21 + `CloudL2EffectEncoder.encodeConfigChangedV2` 产出 V2 envelope bytes |
| `apple/macos/Sources/InputController/TrackBCoordinator.swift` | +9 | `public func updateL2Config(_:now_ms:)`；`host == nil` 早返；`configRevision = config.configRevision` |
| `apple/macos/Sources/InputController/InputController.swift` | +130 | L2 状态字段；`static var active: InputController?`；`l2SettingsStore` / `replaceL2SettingsStore(_:)` / `loadL2Settings()` / `applyL2Settings(_:consent:)` / `currentL2Configuration`；`static func cloudPolicy(for:consent:)` + `static func makeL2ConfigV2(...)`；`L2CloudPolicy.asAICloudPolicy` |
| `apple/macos/Sources/InputController/PreferencesWindowController.swift` | +268 | L2 UI：AI 开关 / 续写开关 / 模式 popup (local/cloud) / 尾槽 popup (1/2) / consent 摘要 / 授权 / 撤回 / Save L2 |
| `apple/macos/Tests/HostSupportTests/L2SettingsStoreTests.swift`（新） | 304 | 21 测试 |
| `apple/macos/Tests/TrackBTests/L2ConfigIntegrationTests.swift`（新） | 309 | 8 测试（含 V2 wire round-trip） |
| `.superpowers/sdd/2026-10-15-cloud-l2-correction-candidates/task-6-report.md` | 初始版 | 本报告 |

### 本轮 follow-up（commit 待定，2 files, 31 insertions, 23 deletions）

| 路径 | diff | 说明 |
|---|---|---|
| `apple/macos/Sources/InputController/InputController.swift` | +6 / -23 | 删除 `pushInitialL2ConfigIfNeeded()`（-23 行）；新增 `attachTrackBCoordinatorForTests(_:)`（+6 行）供 L2 失败路径集成测试使用 |
| `apple/macos/Sources/InputController/PreferencesWindowController.swift` | +25 | `updateL2Status(settings:consent:)` + `static l2UnavailableReason(settings:consent:)`；`readStoredValue` 末尾调用以刷新「当前不可用原因」 |
| `apple/macos/Tests/TrackBTests/InputControllerL2SettingsFailureTests.swift`（新） | 169 | 2 测试：`testSaveFailureThrowsAndDoesNotPushV2` + `testSaveFailurePreservesCurrentL2ConfigAfterPriorSuccess` |

## 命令与结果

工作树：`/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl`（inode 39466657，branch `feat/cloud-l2`，
HEAD `4058224`）。所有 `cd` 用绝对路径或 `/Volumes/TBU4/Workspace/./Lingxi-cloud-l2-impl`
（中间 `/.` 强制路径不再折叠）落到正确 inode。

### 1. 全包构建

```bash
LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl/core/target/release/libffi.a \
  swift build --package-path /Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl/apple/macos
```

结果：Build complete! 0 errors, 0 warnings（来自 Task 6 修改的文件）。

### 2. L2SettingsStoreTests（上一轮已 GREEN，21/21）

```bash
LINGXI_FFI_ARCHIVE=... swift test --package-path .../apple/macos --filter "L2SettingsStoreTests"
```

```
Test Suite 'L2SettingsStoreTests' passed at 2026-10-15 23:36:08.258.
    Executed 21 tests, with 0 failures (0 unexpected) in 0.024 (0.026) seconds
```

### 3. L2ConfigIntegrationTests（上一轮已 GREEN，8/8）

```bash
LINGXI_FFI_ARCHIVE=... swift test --package-path .../apple/macos --filter "L2ConfigIntegrationTests"
```

```
Test Suite 'L2ConfigIntegrationTests' passed at 2026-10-15 23:35:40.940.
    Executed 8 tests, with 0 failures (0 unexpected) in 0.002 (0.003) seconds
```

### 4. InputControllerL2SettingsFailureTests（本轮 GREEN，2/2）

```bash
LINGXI_FFI_ARCHIVE=... swift test --package-path .../apple/macos --filter "InputControllerL2SettingsFailureTests"
```

```
Test Case '-[TrackBTests.InputControllerL2SettingsFailureTests testSaveFailurePreservesCurrentL2ConfigAfterPriorSuccess]' passed (0.081 seconds).
Test Case '-[TrackBTests.InputControllerL2SettingsFailureTests testSaveFailureThrowsAndDoesNotPushV2]' passed (0.005 seconds).
Test Suite 'InputControllerL2SettingsFailureTests' passed at 2026-10-15 23:52:24.556.
```

### 5. 既有 TrackB / AIHostBridge / HostSupport 测试

```bash
LINGXI_FFI_ARCHIVE=... swift test --package-path .../apple/macos \
  --filter "L2SettingsStoreTests|L2ConfigIntegrationTests|InputControllerL2SettingsFailureTests|HostSupportTests|TrackBTests|AIHostBridgeTests"
```

| Suite | Tests | Skipped | Failures |
|---|---|---|---|
| L2SettingsStoreTests | 21 | 0 | 0 |
| L2ConfigIntegrationTests | 8 | 0 | 0 |
| InputControllerL2SettingsFailureTests | 2 | 0 | 0 |
| TrackBTests（Bootstrap / ContinuationQuality / TrackBTests / L2ConfigIntegrationTests / InputControllerL2SettingsFailureTests） | 36 | 1 | 0 |
| AIHostBridgeTests（AIContract / AIHostBridgeFFI / AIWireCodec / CloudL2WireCodec / SelectCandidateBridge） | 37 | 0 | 0 |
| HostSupportTests | 4 | 0 | 0 |

## 验收对照（brief 红线 + review 补 3 项）

| 验收点 | 实现位置 | 测试 |
|---|---|---|
| `L2Settings` schemaVersion=1 / `aiEnabled` / `mode` raw 0/1 / `continuationEnabled` / `tailSlots` 1/2 | `L2SettingsStore.swift`：`L2Settings` 公开 init + `validate()` | `L2SettingsStoreTests.testValidate*` + `testRoundTripValidSettings` |
| 整份 plist atomic replace | `L2SettingsStore.atomicReplace(...)`：`tmp.write(.atomic)` + `FileManager.replaceItemAt` / `moveItem` | `L2SettingsStoreTests.testSaveReplacesFileAtomically` |
| 失败保留旧文件 / 旧运行值 | `applyL2Settings` 先 save 后再递增 revision；`save` 失败抛错 | `L2SettingsStoreTests.testSaveFailurePreservesOldFileAndThrows` + `InputControllerL2SettingsFailureTests.testSaveFailureThrowsAndDoesNotPushV2` + `testSaveFailurePreservesCurrentL2ConfigAfterPriorSuccess` |
| 旧 `localEnabled → aiEnabled` 单向映射 | `performLegacyMigration` 仅把 `defaults.bool(legacyLocalEnabledKey)` 写入 `aiEnabled` | `L2SettingsStoreTests.testMigrationOldLocalEnabledTrueMapsToAiEnabledTrue` + `testMigrationOldLocalEnabledFalseStaysFalse` + `testMigrationOldContinuationEnabledIsPreserved` |
| 旧 `trackCPolicy` 不生成 Cloud consent | `performLegacyMigration` 不读 `legacyTrackCPolicyKey` | `L2SettingsStoreTests.testOldTrackCPolicyDoesNotGenerateCloudConsent` |
| 缺 consent 不请求 Cloud | `InputController.cloudPolicy(for:consent:)`：`aiEnabled=true, mode=.cloud, consent=nil` → `.mockOnly` | `L2ConfigIntegrationTests.testMissingConsentYieldsMockOnlyNotCloud` |
| 默认 `aiEnabled=false / mode=cloud / tailSlots=1` | `L2Settings.defaults` | `L2SettingsStoreTests.testDefaultsWhenNoFileExists` |
| 切换 mode / tail / AI / continuation 各发一次 ConfigChangedV2、revision 递增 | `TrackBCoordinator.updateL2Config(_:now_ms:)` 一次下发；`configRevision = config.configRevision` | `L2ConfigIntegrationTests.testUpdateL2ConfigFiresExactlyOneV2Event` + `testRevisionIncrementsOnEachUpdate` + `testSwitchingModeTailAIContinuationEachFiresSingleV2` |
| HostSupport 不引入反向 AIHostBridge 依赖 | `L2SettingsStore.swift` 仅 `import Foundation` + `import os.log` | 读码（`grep -L 'AIHostBridge' L2SettingsStore.swift`） |
| `applyL2Settings` 不被测试绕过 | 真实 `L2SettingsStore`（注入 tempDir） + 真实 `TrackBCoordinator`（`RecordingBridge` 替身） + 真实 `InputController`（`attachTrackBCoordinatorForTests` 注入协调器） | `InputControllerL2SettingsFailureTests` 全程真实路径 |
| V2 envelope wire 格式 = `[u32 V2_SCHEMA=2, u32 tag=21, payload…]` | `AIWireCodec.encode` 分支：tag=21 + `CloudL2EffectEncoder.encodeConfigChangedV2` | `L2ConfigIntegrationTests.testConfigChangedV2WireFormatRoundTrip` |
| **Review 补 1**：UI 显示「当前不可用原因」 | `PreferencesWindowController.updateL2Status` + `static l2UnavailableReason` | 读码；映射与 `InputController.cloudPolicy` 一致（4 case 枚举） |
| **Review 补 2**：删除 `pushInitialL2ConfigIfNeeded()` 死代码 | `InputController.swift` 净 -23 行 | `grep -rn pushInitialL2ConfigIfNeeded` 在 `Sources/` 与 `Tests/` 均无结果 |
| **Review 补 3**：真实 `InputController.applyL2Settings` 保存失败测试 | `InputControllerL2SettingsFailureTests`（2 测试） | 全部通过 |
| 不修改 core/Rust / Task7 CloudAI / 计划设计文档 | git status 仅触及 `apple/macos/Sources/{AIHostBridge,InputController,HostSupport}/` + `Tests/{HostSupportTests,TrackBTests}/` + 本 report | `git status --short` 输出 |
| Swift 6 strict concurrency | 全部目标 `swiftLanguageModes: [.v6]`；`Self.active` 用 `nonisolated(unsafe)`；`MainActor.assumeIsolated` 中 `self` 经局部 `coordinator` / `snapshot` 捕获后传入 | `swift build` 无 concurrency 错误 / 警告 |

## 残余风险（review 后修订）

1. **真实 Rust FFI 端到端未跑**：`L2ConfigIntegrationTests` / `InputControllerL2SettingsFailureTests`
   都用 `RecordingBridge` 替身，没有把 V2 事件送进 `lx_host_ai_process` 跑回 `snapshot()`。
   V2 wire format 的 LE 字节级对齐由 `testConfigChangedV2WireFormatRoundTrip` 单独验证
   （`encodeConfigChangedV2` ↔ `decodeConfigChangedV2` 与 task-3 fixtures 同源）。
2. **`attachTrackBCoordinatorForTests` 测试入口**：仅供 `InputControllerL2SettingsFailureTests`
   等集成测试使用；生产路径仍由 `installTrackB(bridge:handleEpoch:)` 创建。命名带 `ForTests`
   后缀，公开可见但语义清楚。代码 review 可决定是否改为 `@testable` / internal。
3. **PreferencesWindowController UI 端到端未跑**：`updateL2Status` 与 268 行 L2 UI
   通过单元测试与代码读码验证；没有启动 IMK 宿主做截图对比（brief 未要求）。
4. **旧 `LingxiAITrackCPolicy` 读端保留**：`applyL2Settings` 不再读，但
   `TrackCPolicyRouter` 仍在用（Task 7 显式策略），未删避免破坏 Task 7。
5. **`nonisolated(unsafe) Self.active`**：用 `unsafe` 表达「只主线程读写」契约；
   `activateServer` 写、`showWindow` 触发读。并发审查（M2 复审）如拒绝
   `nonisolated(unsafe)`，需改 `OSAllocatedUnfairLock` / `@unchecked Sendable` 包装。
6. **macOS case-insensitive FS**：本任务所有 `cd` 用绝对路径或
   `/Volumes/TBU4/Workspace/./Lingxi-cloud-l2-impl`（中间 `/.` 强制路径不再折叠）落到
   inode 39466657（feat/cloud-l2），不是 inode 37876120（main）。

## 与 Task 5 集成点

- 共用 `L2ProviderMode` / `L2CloudPolicy`（HostSupport 唯一来源），设置层不引入
  `AICloudPolicy` 反向依赖。
- 共用 `L2ConfigV2` / `CloudL2WireTag.configChangedV2 = 21` / `CloudL2EffectEncoder.encodeConfigChangedV2`，
  本次只多发一个事件 21，不再在 wire 上做新工作。
- `applyL2Settings` 的失败语义（先 save 后递增 revision）与 `RustAIHostBridge.selectDisplayCandidate`
  的「失败抛错、上层不掩盖」保持一致风格。
- 没有动 task-5 报告里任何红线（`BundleCompatibilityTests` 无 dlsym 兜底、`dlyd-test-...`
  仍 0 用例、唯一 C 入口 `lx_host_select_candidate_v2`）。

## 提交

### 上一轮：4058224 feat: persist l2 mode and consent settings

```
9 files changed, 1571 insertions(+), 19 deletions(-)
```

包含 5 修改文件 + 3 新文件（见上表 9 项）。

### 本轮：fix: complete l2 settings review findings（待提交）

```
apple/macos/Sources/InputController/InputController.swift          |  6 +/23 -
apple/macos/Sources/InputController/PreferencesWindowController.swift | 25 +
apple/macos/Tests/TrackBTests/InputControllerL2SettingsFailureTests.swift | 169 +++ (new)
```

未触及（按 brief 红线）：
- `core/`（Rust 全部）
- `apple/macos/Sources/CloudAI/`（Task 7）
- `docs/superpowers/specs/`、`docs/superpowers/plans/`、`docs/decisions/`（计划 / 设计）
- `CLAUDE.md`、`core/CLAUDE.md`（项目宪法）
- `PreferencesWindowController` 当前 Cloud AI 表单逻辑
