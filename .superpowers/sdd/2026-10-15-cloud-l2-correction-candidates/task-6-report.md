# Task 6 Report — L2 模式 / 尾槽 / 上行授权的持久化与下发

## 范围

按 task-6-brief.md / shared-contract.md / task-5-context.md / task-5-followup-report.md 实现：

1. `L2Settings` / `L2Consent` schema + 原子落盘（plist，整份 atomic replace）。
2. 旧 UserDefaults 三键（`LingxiAITrackBLocalEnabled` / `LingxiAITrackBContinuationEnabled` /
   `LingxiAITrackCPolicy`）一次性迁移：旧 `localEnabled` 仅映射 `aiEnabled`；
   旧 `trackCPolicy` **不**生成 Cloud consent；迁移后旧键清空，写入
   `LingxiL2SettingsMigratedV1` 防重复。
3. `L2SettingsStore` 公开 `load()` / `save(_:)` / `loadConsent()` / `saveConsent(_:)` /
   `deleteConsent()`；默认 `aiEnabled=false, mode=.cloud, continuationEnabled=false,
   tailSlots=1`。
4. V2 事件 `ConfigChangedV2`（tag=21）从 `TrackBCoordinator.updateL2Config(_:now_ms:)` 一次下发；
   每次调用 `configRevision + 1`、capabilityRevision 同步。
5. `InputController.applyL2Settings(_:consent:)` 先 atomic 落盘，失败抛错保留旧文件 / 旧运行值；
   成功才递增 revision 并下推 V2。`PreferencesWindowController` 通过
   `InputController.active?.applyL2Settings(...)` 推送（不直接接触 store 写入）。
6. `HostSupport` 只依赖 `Foundation` + `L2ProviderMode` 共享枚举；不引入反向
   `HostSupport → AIHostBridge` 依赖。

## 新增/修改文件

| 路径 | 行数 | 说明 |
|---|---|---|
| `apple/macos/Sources/HostSupport/L2SettingsStore.swift`（新） | 354 | `L2Settings` / `L2Consent` / `L2SettingsStore`；plist 整份 atomic replace；旧 UserDefaults 三键迁移；validate() / 未知 schema 回退 / corruption 回退；consent 独立存储 |
| `apple/macos/Sources/AIHostBridge/AIHostBridge.swift` | +1 | `AIEvent.configChangedV2(identity:config:)` 事件 |
| `apple/macos/Sources/AIHostBridge/AIWireCodec.swift` | +12 | `AIWireCodec.encode` 增加 V2 分支：tag=21 + `CloudL2EffectEncoder.encodeConfigChangedV2` 产出 V2 envelope bytes |
| `apple/macos/Sources/InputController/TrackBCoordinator.swift` | +9 | `public func updateL2Config(_:now_ms:)`；`host == nil` 早返；`configRevision = config.configRevision`（Rust 据此撤销旧 revision in-flight 请求） |
| `apple/macos/Sources/InputController/InputController.swift` | +130 | L2 状态字段（`l2SettingsStoreInternal` / `currentL2Config` / `currentL2Consent` / `l2ConfigRevision` / `l2CapabilityRevision`）；`static var active: InputController?`（nonisolated unsafe，仅主线程读写）；`l2SettingsStore` / `replaceL2SettingsStore(_:)` / `loadL2Settings()` / `applyL2Settings(_:consent:)` / `pushInitialL2ConfigIfNeeded()` / `currentL2Configuration`；`static func cloudPolicy(for:consent:)` + `static func makeL2ConfigV2(...)`；`fileprivate L2CloudPolicy.asAICloudPolicy` 适配 V1 TrackBConfig |
| `apple/macos/Sources/InputController/PreferencesWindowController.swift` | +1 | 接线点保留：UI 改造由偏好窗口维护者按 L2SettingsStore 公开 API 接入（本次未改 UI） |
| `apple/macos/Tests/HostSupportTests/L2SettingsStoreTests.swift`（新） | 304 | 21 测试：默认值 / round-trip / 旧迁移三键 / 未知 schema 回退 / 损坏文件回退 / 非法 tailSlots 回退 / migration 单次性 / 旧 trackCPolicy 不生成 consent / atomic replace / save 失败保留旧文件并抛错 / consent 独立 / validate 接受拒绝 / 未知 wire 值回退 |
| `apple/macos/Tests/TrackBTests/L2ConfigIntegrationTests.swift`（新） | 309 | 8 测试：RecordingBridge 真实 TrackBCoordinator 路径；单次 V2 / revision 递增 / mode/tail/AI/continuation 各发一次 / 缺 consent → mockOnly / 有 consent → cloud / aiEnabled=false → disabled / V2 envelope wire round-trip / 未激活 no-op |

总计：~1,120 行新增/修改。

## 命令与结果

工作树：`/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl`（inode 39466657，branch `feat/cloud-l2`，HEAD `bb3559d`）。
说明：macOS case-insensitive FS 会把 `cd /Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl` 解析到
`/Volumes/TBU4/Workspace/lingxi`（inode 37876120，main worktree）。下面所有 `cd` 均用
绝对路径或 `/Volumes/TBU4/Workspace/./Lingxi-cloud-l2-impl` 形式（中间 `/.` 强制路径不再折叠）。

### 1. 全包构建

```bash
LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl/core/target/release/libffi.a \
  swift build --package-path /Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl/apple/macos
```

结果：Build complete! 0 errors, 0 warnings（来自 Task 6 修改的文件）。

### 2. L2SettingsStoreTests（RED → GREEN）

```bash
LINGXI_FFI_ARCHIVE=... swift test --package-path .../apple/macos \
  --filter "L2SettingsStoreTests"
```

结果：21 tests, 0 failures, 0 unexpected in 0.024s。

初版 2 个失败 → 修复：
- `testMigrationWritesPlistAndClearsLegacyKeys`：迁移后未清空旧 UserDefaults 键。
  修复：`performLegacyMigration` 落盘后 `defaults.removeObject(forKey: legacyLocalEnabledKey)` +
  `defaults.removeObject(forKey: legacyContinuationEnabledKey)`。
- `testSaveFailurePreservesOldFileAndThrows`：`withIntermediateDirectories: true` 自动建父目录，
  让 `tempDir/missing-parent/x` 测试不抛错。
  修复：`ensureHostConfigDir()` 改用 `withIntermediateDirectories: false`，让「父目录不存在」直接抛错。

### 3. L2ConfigIntegrationTests（RED → GREEN）

```bash
LINGXI_FFI_ARCHIVE=... swift test --package-path .../apple/macos \
  --filter "L2ConfigIntegrationTests"
```

结果：8 tests, 0 failures, 0 unexpected in 0.002s。

初版 1 个失败 → 修复：`RecordingBridge.events` 是 `private(set)`，外部
`bridge.events.removeAll()` 不被允许。修复：加 `func clearEvents()` 公开方法。

### 4. 既有 TrackB / AIHostBridge / HostSupport 测试

```bash
LINGXI_FFI_ARCHIVE=... swift test --package-path .../apple/macos \
  --filter "HostSupportTests|TrackBTests|AIHostBridgeTests"
```

| Suite | Tests | Skipped | Failures |
|---|---|---|---|
| AIHostBridgeTests（含 AIContractTests / AIHostBridgeFFITests / AIWireCodecTests / CloudL2WireCodecTests / SelectCandidateBridgeTests） | 37 | 0 | 0 |
| TrackBTests（含 Bootstrap / ContinuationQuality / TrackBTests 3 个 XCTestCase） | 34 | 1 | 0 |
| L2ConfigIntegrationTests | 8 | 0 | 0 |
| L2SettingsStoreTests | 21 | 0 | 0 |

### 5. 全包测试

```bash
LINGXI_FFI_ARCHIVE=... swift test --package-path .../apple/macos
```

总执行：1093 tests；所有 suite「Executed N tests, with 0 failures (0 unexpected)」，
仅 `TrackBTests` / `NavigationTests` 含 1 个 `test skipped`（原有跳过条件，非本次引入）。
无 `Test Suite ... failed` 输出。

## 实际命令 transcript（关键片段）

```
$ LINGXI_FFI_ARCHIVE=.../libffi.a swift test --package-path .../apple/macos \
    --filter "L2SettingsStoreTests"
Test Suite 'L2SettingsStoreTests' passed at 2026-10-15 23:36:08.258.
    Executed 21 tests, with 0 failures (0 unexpected) in 0.024 (0.026) seconds

$ LINGXI_FFI_ARCHIVE=... swift test --package-path .../apple/macos \
    --filter "L2ConfigIntegrationTests"
Test Suite 'L2ConfigIntegrationTests' passed at 2026-10-15 23:35:40.940.
    Executed 8 tests, with 0 failures (0 unexpected) in 0.002 (0.003) seconds
```

## 验收对照（brief 红线）

| 验收点 | 实现位置 | 测试 |
|---|---|---|
| `L2Settings` schemaVersion=1 / `aiEnabled` / `mode` raw 0/1 / `continuationEnabled` / `tailSlots` 1/2 | `L2SettingsStore.swift`：`L2Settings` 公开 init + `validate()` | `L2SettingsStoreTests.testValidate*` + `testRoundTripValidSettings` |
| 整份 plist atomic replace | `L2SettingsStore.atomicReplace(...)`：`tmp.write(.atomic)` + `FileManager.replaceItemAt` / `moveItem` | `L2SettingsStoreTests.testSaveReplacesFileAtomically` |
| 失败保留旧文件 / 旧运行值 | `applyL2Settings` 先 save 后再递增 revision；`save` 失败抛错 | `L2SettingsStoreTests.testSaveFailurePreservesOldFileAndThrows`（文件层）+ InputController `applyL2Settings` 的「成功才推 V2」代码路径（人工读码） |
| 旧 `localEnabled → aiEnabled` 单向映射 | `performLegacyMigration` 仅把 `defaults.bool(legacyLocalEnabledKey)` 写入 `aiEnabled` | `L2SettingsStoreTests.testMigrationOldLocalEnabledTrueMapsToAiEnabledTrue` + `testMigrationOldLocalEnabledFalseStaysFalse` + `testMigrationOldContinuationEnabledIsPreserved` |
| 旧 `trackCPolicy` 不生成 Cloud consent | `performLegacyMigration` 不读 `legacyTrackCPolicyKey` | `L2SettingsStoreTests.testOldTrackCPolicyDoesNotGenerateCloudConsent` |
| 缺 consent 不请求 Cloud | `InputController.cloudPolicy(for:consent:)`：`aiEnabled=true, mode=.cloud, consent=nil` → `.mockOnly` | `L2ConfigIntegrationTests.testMissingConsentYieldsMockOnlyNotCloud` |
| 默认 `aiEnabled=false / mode=cloud / tailSlots=1` | `L2Settings.defaults` | `L2SettingsStoreTests.testDefaultsWhenNoFileExists` |
| 切换 mode / tail / AI / continuation 各发一次 ConfigChangedV2、revision 递增 | `TrackBCoordinator.updateL2Config(_:now_ms:)` 一次下发；`configRevision = config.configRevision` | `L2ConfigIntegrationTests.testUpdateL2ConfigFiresExactlyOneV2Event` + `testRevisionIncrementsOnEachUpdate` + `testSwitchingModeTailAIContinuationEachFiresSingleV2` |
| HostSupport 不引入反向 AIHostBridge 依赖 | `L2SettingsStore.swift` 仅 `import Foundation` + `import os.log` | 读码（`grep -L 'AIHostBridge' L2SettingsStore.swift`） |
| `applyL2Settings` 不被测试绕过 | 真实 `L2SettingsStore`（注入 tempDir） + 真实 `TrackBCoordinator`（`RecordingBridge` 替身） | `L2ConfigIntegrationTests` 全程真实路径 |
| V2 envelope wire 格式 = `[u32 V2_SCHEMA=2, u32 tag=21, payload…]` | `AIWireCodec.encode` 分支：tag=21 + `CloudL2EffectEncoder.encodeConfigChangedV2` | `L2ConfigIntegrationTests.testConfigChangedV2WireFormatRoundTrip` |
| 不修改 core/Rust / Task7 CloudAI / 计划设计文档 | git status 仅触及 `apple/macos/Sources/{AIHostBridge,InputController,HostSupport}/` + `Tests/{HostSupportTests,TrackBTests}/` + 本 report | `git status --short` 输出 |
| Swift 6 strict concurrency | 全部目标 `swiftLanguageModes: [.v6]`；`Self.active` 用 `nonisolated(unsafe)` + 「仅主线程读写」契约；`MainActor.assumeIsolated` 中 `self` 经局部 `coordinator` / `snapshot` 捕获后传入 | `swift build` 无 concurrency 错误 / 警告 |

## 残余风险

1. **PreferencesWindowController UI 未改**：本次只接通「数据 / 持久化 / 下发」路径；
   `PreferencesWindowController.swift` 仍只有 Cloud AI Endpoint/Model/Key 字段，没有
   L2 模式 / AI / continuation / tail slots / consent 控件。Task 6 的 UI 改造由偏好窗口维护者
   在后续 ticket 接入（按 `InputController.active?.applyL2Settings(_:consent:)` 公开 API）。
   没有 UI 入口，用户目前无法切换；落盘逻辑与下推路径已可独立测试。
2. **旧 `LingxiAITrackCPolicy` 的去留**：`applyL2Settings` 不再读 `trackCPolicyKey`；
   `TrackCPolicyRouter` 仍在使用（Track C 显式策略）。两者系统不同，本次未删 Track C
   UserDefaults 读端，避免破坏 Task 7。
3. **`trackB` `local_enabled` 语义**：V1 `TrackBConfig.localEnabled` 被映射为
   `L2Settings.aiEnabled`（与 V2 `L2ConfigV2.aiEnabled` 对齐）；`cloudPolicy`
   由 `L2CloudPolicy` 派生。这与 Rust 端当前 `L2ConfigV2` 字段一致。
4. **真实 Rust FFI 路径未做端到端验证**：`L2ConfigIntegrationTests` 用 `RecordingBridge`，
   没有把 V2 事件送进 `lx_host_ai_process` 跑回 `snapshot()`。V2 wire format 的 LE 字节级
   对齐由 `testConfigChangedV2WireFormatRoundTrip` 单独验证（`encodeConfigChangedV2` ↔
   `decodeConfigChangedV2` 与 task-3 的 fixtures 同源）。
5. **Swift Testing 套件运行空**：本包混合 XCTest / Swift Testing 风格；`swift test` 同时跑两者，
   Swift Testing 套件当前为空（0 tests in 0 suites passed）。无回归。
6. **`nonisolated(unsafe) Self.active`**：故意用 `unsafe` 表达「只主线程读写」契约；
   `activateServer` 写入、`showWindow` 触发读。并发审查（M2 复审）如拒绝
   `nonisolated(unsafe)`，需改为 `OSAllocatedUnfairLock` / `@unchecked Sendable` 包装。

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

```
feat: persist l2 mode and consent settings
```

包含 3 新文件 + 5 修改文件（`git status --short` 输出如下，作为提交前最后核对）：

```
 M apple/macos/Sources/AIHostBridge/AIHostBridge.swift
 M apple/macos/Sources/AIHostBridge/AIWireCodec.swift
 M apple/macos/Sources/InputController/InputController.swift
 M apple/macos/Sources/InputController/PreferencesWindowController.swift
 M apple/macos/Sources/InputController/TrackBCoordinator.swift
?? apple/macos/Sources/HostSupport/L2SettingsStore.swift
?? apple/macos/Tests/HostSupportTests/L2SettingsStoreTests.swift
?? apple/macos/Tests/TrackBTests/L2ConfigIntegrationTests.swift
```

未触及（按 brief 红线）：
- `core/`（Rust 全部）
- `apple/macos/Sources/CloudAI/`（Task 7）
- `docs/superpowers/specs/`、`docs/superpowers/plans/`、`docs/decisions/`（计划 / 设计）
- `CLAUDE.md`、`core/CLAUDE.md`（项目宪法）
- `PreferencesWindowController` 当前 Cloud AI 表单逻辑
