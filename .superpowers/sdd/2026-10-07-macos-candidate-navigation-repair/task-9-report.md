# Task 9 报告：候选选择事务闭环

**任务**：`fix: make candidate selection transactional`
**提交**：`c42c147`（实现）；`e767311`（生命周期收口修复 `fix: close T9 lifecycle gates`）（分支 `impl/macos-nav-t9`）
**日期**：2026-10-08

---

## 目标与 T8 handoff

T8 遗留的 handoff：`selectCandidate(payload:)` 把 payload 直接送 `process(.select)`，但 activation / handleIdentity / generation / candidateRevision / layoutRevision / visible membership 校验在 panel / main actor 上完成，与 `process` 不在同一 `hostContext.sync` 事务内，存在校验与写客户端的窗口条件。T9 的目标是把这六条校验与 bridge.process、FrameGate 判定、navigation.invalidateCandidates 合并成一个单一 `hostContext.sync` 事务，结果只经现有 `apply` 路径写客户端，不产生第二条 commit / persist / marked text 管线。

---

## 变更内容

### 1. `ClientSession.swift`

新增 `public private(set) var activationToken: UInt64 = 0`；`activate()` 中 `activationToken &+= 1`。它现在是 `CandidateSelectionPayload` / `VisibleCandidateSnapshot` 的 activation 唯一来源，不改变既有 `generation` 语义。

### 2. `FrameGate.swift`

新增独立的显示闸门：

```swift
private var lastDisplayGeneration: UInt64?

public mutating func acceptDisplay(_ frame: FrameSnapshot) -> Bool {
    guard frame.error == nil else { return false }
    if let last = lastDisplayGeneration, frame.generation < last { return false }
    lastDisplayGeneration = frame.generation
    return true
}
public mutating func resetDisplay()
public var trackedDisplayGeneration: UInt64?
```

关键决策：`acceptDisplay` 允许同世代的多次调用（`<` 而非 `<=`），因为候选导航只改变视口而不推进引擎世代——若用 `<=` 则第二步导航起就会被静默丢弃。`shouldConsume` 的基线与 `acceptDisplay` 的基线严格独立，两个闸门互不干扰。

### 3. `InputController.swift` — `selectCandidate(payload:)`

从「校验在 main actor + 再 process」改为单一 `hostContext.sync` 事务：

```swift
@discardableResult
public func selectCandidate(payload: CandidateSelectionPayload) -> Bool {
    guard bridge != nil else { return false }
    let visible = MainActor.assumeIsolated { panel.visibleSnapshot }
    let nowMs = Self.monotonicMilliseconds()

    let applyArgs: (FrameSnapshot, (any IMKTextInput)?)? = hostContext.sync {
        guard payload.activation == currentActivation,
              payload.handleIdentity == navigation?.handleIdentity,
              payload.generation == lastAppliedGeneration,
              payload.candidateRevision == lastAppliedCandidateRevision,
              payload.layoutRevision == lastAppliedLayoutRevision,
              let visible,
              visible.payload(forAbsolute: payload.absoluteIndex) == payload else {
            return nil  // stale / 不可见 / 越界：消费不写客户端
        }
        guard let frame = bridge?.process(.select(index: payload.absoluteIndex, nowMs: nowMs))
              else { return nil }
        guard frame.error == nil else { resetEngine(nowMs: nowMs); return nil }
        guard frameGate.shouldConsume(frame) else { return nil }
        navigation?.invalidateCandidates()
        return (frame, session?.client)
    }

    if let (frame, client) = applyArgs {
        apply(frame: frame, client: client)   // 唯一写客户端路径
    }
    return true   // bridge != nil 时始终消费
}
```

消费策略（与 §6.3 对齐）：

| 情况 | 消费 | 写客户端 |
|---|---|---|
| `bridge == nil` | ✗ | ✗ |
| stale activation / handleIdentity / generation / revision | ✓ | ✗ |
| 不在可见集合 / absoluteIndex 越界 | ✓ | ✗ |
| `session?.client == nil` | ✓ | ✗ |
| 帧级错误 | ✓（resetEngine） | ✗ |
| generation 未推进（shouldConsume false） | ✓ | ✗ |
| 有效帧 | ✓ | ✓（经 apply） |

### 4. `InputController.swift` — `applyNavigation`

增加显示闸门（T9 收口）：

```swift
let accepted = hostContext.sync { frameGate.acceptDisplay(frame) }
guard accepted else { return }
```

拒绝错误帧与严格过期帧；同世代的导航刷新允许通过，保证每步导航都刷新面板。

### 5. 删除不安全的 test init

曾临时添加 `convenience init(bridge:panel:)` 使用 `unsafeBitCast(0, to: IMKServer.self)` 绕过 IMK，后判定在无真实 IMK 服务器的测试环境下会触发断言，已删除。InputController 集成测试归入 T10/E2E 边界。

---

## 新测试文件

`apple/macos/Tests/NavigationTests/CandidateSelectionTests.swift`

包含两个 `XCTestCase`：

### `FrameGateDisplayTests`（15 个测试）

覆盖 `FrameGate.acceptDisplay` 的全部边界：

- 错误帧被拒绝且不更新基线
- 错误帧出现在有效帧之后不覆盖基线
- 首次有效帧被接受
- **同世代重显示被接受**（候选导航核心场景）
- 严格过期帧（`generation < baseline`）被拒绝
- 世代推进被接受
- `acceptDisplay` 不影响 `shouldConsume` 基线
- `shouldConsume` 不影响 `acceptDisplay` 基线
- `shouldConsume` 拒绝同世代重入，`acceptDisplay` 允许（两闸门独立）
- `resetDisplay()` 清除基线；主 `reset()` 不影响显示基线
- 引擎复位序列（`reset(to:)` + `resetDisplay()`）清显示基线、保留提交基线（e767311 新增）

### `CandidateSelectionPayloadTests`（12 个测试）

覆盖 `CandidateSelectionPayload` / `VisibleCandidateSnapshot` 校验原语：

- `payload(forAbsolute:)` 越界返回 nil
- `payload(forAbsolute:)` 有效下标返回正确 payload（含全部字段）
- `payload(forHighlight:)` 正常与 highlight 不在可见集时返回 nil
- payload 等值性（同帧派生与手动构造一致）
- generation / activation / candidateRevision 不一致时 `!=`（stale 检测原语）
- `contains(absoluteIndex:)` 正反例
- 空可见集始终返回 nil / false

---

## 测试运行结果

```
swift test --package-path apple/macos --filter 'NavigationTests|ClientSessionTests'（经 /tmp/lingxi-cargo-guard.sh，4 GiB 门禁通过）
Build complete!

CandidateNavigationTests       11 tests   passed（含新增 testReactivationMakesPreviousSnapshotStale）
CandidateSelectionPayloadTests 12 tests   passed
FrameGateDisplayTests          15 tests   passed（含新增 testEngineResetSequenceClearsDisplayButKeepsCommitBaseline）
NavigationTests 合计           38 tests   0 failures
ClientSessionTests              9 tests   0 failures（含新增 testActivationTokenAdvancesOnEveryActivate）
```

c42c147 时 NavigationTests 为 10+12+14=36；e767311 新增 2 个 NavigationTests、1 个 ClientSessionTests，共新增 3 个测试，全部通过。

`git diff --check` 无空白问题。

> 注：`FFIBridgeTests` 需要 `core/target/release/libffi.a`，在本次构建前已通过 `cargo build --release -p ffi` 预构建。该目标在 `--filter NavigationTests` 时仍参与链接（NavigationTests 依赖 InputController → RustHostBridgeFFI），因此 Rust release build 是运行 NavigationTests 的前提。

---

## e767311 生命周期收口（独立 review 后）

1. `InputController.resetEngine` 在 `frameGate.reset(to:)` 后显式调用 `frameGate.resetDisplay()`；`FrameGate.reset()` 与显示闸门仍相互独立（未改动语义）。activate / deactivate / 错误帧复位均经 `resetEngine`，不再保留旧显示基线。
2. `ClientSession.activationToken` 接线为 payload 身份唯一来源：新增 `InputController.currentActivation`（`session?.activationToken ?? 0`，宿主队列读取），`visibleSnapshot`、`selectCandidate(payload:)` 校验、`resetNavigationContext`（`navigation.setActivation` 与 `CandidatePanelContext`）统一使用。原先用的 `sessionCounter` 只在创建 `ClientSession` 时递增，重复 activate 同一会话时不变，旧 payload 会误判有效；现在 `sessionCounter` 仅作 `sessionId`。
3. 修正 `InputController.init` 缩进。
4. `selectCandidate(payload:)` 的 visible 预取处补中文注释：在 MainActor 上预取（hostContext.sync 之外），仅作候选，等值校验仍在 hostContext.sync 内兜底。
5. 相关文档注释（`CandidateSelectionPayload`、`CandidateNavigationCoordinator`、`ClientSession`）已同步。

**未覆盖声明**：`InputController` 本身（`resetEngine`、`currentActivation` 接线、`activateServer` 生命周期）无法在无真实 IMK 的环境中实例化，上述两处接线由代码审查 + 纯值层测试（FrameGate 序列、`ClientSession` 令牌、协调器 stale 判定）间接保证，**未经真实 IMK / E2E 覆盖**，归入 T10/E2E。

---

## T10 / E2E 边界与遗留事项

以下场景超出 T9 纯 Swift 单元测试范围，归入 T10 或 E2E：

1. **InputController.selectCandidate 完整路径**：需要真实 IMK 服务器（`IMKServer`）初始化；无法用 `unsafeBitCast` 安全绕过，E2E 环境才能覆盖。
2. **数字键 → payload 路径**：`selectCandidate(index:)` 遗留路径与 `selectCandidate(payload:)` 新路径的双提交保护，需在真实 IMK 事件循环中验证。
3. **双 persist 保护**：`selectCandidate` 事务内无 persist 调用（由 `apply` 的 `persistHint` 控制），与导航路径的隔离需 E2E 确认。
4. **Rust 侧 select 计数 ≤ 1**：`FakeBackend.trace` 中 'select' 仅出现一次的断言，需要能注入 `InputController` 的测试夹具（T10 或 FakeIMK 环境）。
5. **applyNavigation displayGate 在多步导航中的行为**：同世代多次 `applyNavigation` 均应刷新面板，需端到端面板显示断言（T10 UI 集成）。
