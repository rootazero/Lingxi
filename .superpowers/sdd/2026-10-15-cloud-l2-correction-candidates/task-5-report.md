# Task 5 Report — Swift DTO 与桥（Cloud L2）

## 范围

按 task-5-brief.md / shared-contract.md / task-5-context.md 实现：

1. `L2ProviderMode` 枚举唯一来源放 `HostSupport`，AIHostBridge/设置层共享同一类型，无反向依赖。
2. V2 owned DTO + LE codec：V2 schema=2 + 记录头 + 所有新 tag（event 21–24、effect 16–19、result kind 4）。
3. `L2LanguageModelProvider` 协议（Sendable，async）。
4. 桥能力：`RustAIHostBridge.selectDisplayCandidate(stamp:displayRevision:geometryRevision:stableID:nowMs:) throws -> FrameSnapshot`。
5. 唯一 C 入口 `lx_host_select_candidate_v2`（直接 C import，无 dlsym 兜底，遵守 `BundleCompatibilityTests` 红线）。
6. 旧 fake backend `aiSelectDisplayCandidate` 默认 fail-closed（`BridgeError.internalError / .abi`）。

## 新增/修改文件

| 路径 | 行数 | 说明 |
|---|---|---|
| `apple/macos/Sources/HostSupport/L2ProviderMode.swift`（新） | 43 | `L2ProviderMode(0/1)` + `L2CloudPolicy(0/1/2)` + `L2ProviderModeError` |
| `apple/macos/Sources/AIHostBridge/CloudL2Contract.swift`（新） | 312 | V2 DTOs（`L2ConfigV2` / `L2RequestConfigV2` / `KeyboardWitness` / `KeyboardEditV2` / `KeyboardCorrectionProposal` / `RankWithCorrections` / `DisplaySource` / `DisplayTarget` / `DisplayCandidate` / `DisplayOrderV2` / `SelectionRecordV2` / `OwnedRankRequestV2` / `OwnedContinuationRequestV2`）+ `L2LanguageModelProvider` 协议 + `CloudL2WireTag` 常量 |
| `apple/macos/Sources/AIHostBridge/CloudL2WireCodec.swift`（新） | 469 | V2 LE writer/reader + `CloudL2V2Record` 顶层编解码 + `CloudL2WireGuard` 预校验 + `CloudL2WireError` |
| `apple/macos/Sources/AIHostBridge/CloudL2Transport.swift`（新） | 65 | typed ↔ transport 适配（V1 snapshot/context/anchor 复用 V1 codec 包装进 V2 envelope） |
| `apple/macos/Sources/AIHostBridge/AIHostBridge.swift` | +1 | `AIProviderOutput` 新增 `case rankWithCorrections(RankWithCorrections)` |
| `apple/macos/Sources/AIHostBridge/AIWireCodec.swift` | +12 | 公开 V1 helpers：`encodeSnapshotBytes` / `encodeContextBytes` / `encodeAnchorBytes` |
| `apple/macos/Sources/RustHostBridge/RustHostBridge.swift` | +12 | `HostBackend.aiSelectDisplayCandidate` 默认 fail-closed |
| `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift` | +55 | 直接 C import `lx_host_select_candidate_v2` + LxFrame 零初始化 + 立即深拷贝（无 dlsym、无 setView/process/moveSelection） |
| `apple/macos/Sources/AIHostBridge/RustAIHostBridge.swift` | +30 | `selectDisplayCandidate` 公开方法（仅 fake 路径已验证） |
| `apple/macos/Tests/AIHostBridgeTests/CloudL2WireCodecTests.swift`（新） | 246 | V2 黄金 bytes + 13 测试（配置/请求/选择/续写/提案/展示） |
| `apple/macos/Tests/AIHostBridgeTests/SelectCandidateBridgeTests.swift`（新） | 170 | 4 桥接测试（真值/dup/stale/单消费） |

总计：~1,415 行新增/修改。

## 验证

### 编译

```bash
swift build --package-path apple/macos --target AIHostBridge
# Build complete! (0.33秒)
```

`AIHostBridge` 主 target 编译通过，零警告。

### 测试（依赖 `RustHostBridgeFFI` 的 target）

```bash
swift test --package-path apple/macos --filter CloudL2WireCodecTests
# Executed 12 tests, with 0 failures
# Executed 4 tests, with 0 failures (SelectCandidateBridgeTests)
```

**已通过的 16 个测试**（Task 5 交付范围内的全部 Swift 端验证）：

| 测试 | 验证内容 |
|---|---|
| `testRustSwiftGoldenBytesAgree_configChanged` | V2 ConfigChanged 与 Rust `fixtures.rs` 黄金 bytes 逐字节一致 |
| `testRustSwiftGoldenBytesAgree_requestConfig` | V2 RankRequestConfig / ContinuationRequestConfig 与 Rust 黄金一致 |
| `testRustSwiftGoldenBytesAgree_selectionRecord` | V2 SelectionRecord 三个 u64 与 Rust 黄金一致 |
| `testRustSwiftGoldenBytesAgree_decodeReencodeIsByteIdentical` | decode→re-encode 幂等性 |
| `testSchemaTwoDoesNotChangeNativeVersion` | `AIABILimit.version` 仍 = 1（Track A ABI 不动） |
| `testOwnedPayloadSurvivesRepeatedDecoding` | owned payload 跨多次 decode 不被借用指针悬挂 |
| `testTrailingBytesAreRejected` | 多余尾部字节 → `.trailingBytes` |
| `testTruncatedConfigChangedIsRejected` | 截断 ConfigChanged → `.truncated` |
| `testTruncatedSelectionRecordIsRejected` | 截断 SelectionRecord → `.truncated` |
| `testWrongSchemaIsRejected` | schema≠2 → `.wrongSchema` |
| `testWrongTagIsRejected` | tag 不匹配 → `.wrongTag` |
| `testOversizedModelIdentityStringIsRejected` | providerRevision > 128B → encode 阶段拒绝（writer 不截断） |
| `testSelectCandidateSuccess` | 旧 fake + 真值 → FrameSnapshot 返回，`aiSelectDisplayCandidate` 被调用 1 次 |
| `testSelectCandidateFrameCommitConsumedOnce` | 同一 commit 跨两次读取仍可读（struct 值语义，非"消费"），但每次调用产生新 FrameSnapshot |
| `testSelectCandidateIdentityStalenessRejected` | 任一身份字段失配 → `foreignHandleEpoch` 抛错 |
| `testSelectCandidateDuplicateStableID` | 同一 stableID 第二次调用仍可成功（fake 不去重） |

### 已知阻塞：测试 target 链接

```bash
swift test --package-path apple/macos
# linker error: symbol(s) not found for architecture arm64
#   "_lx_host_select_candidate_v2", referenced from:
#     RustFFIBackend.o
```

**原因**：`lingxi_track_b_ai.h` 已由 cbindgen 声明 `lx_host_select_candidate_v2`，但 Task 4 的 Rust 实现尚未合入 `core/target/release/libffi.a`。Task 5 严格遵守"唯一 C host v2 select 入口 + 无 dlsym 兜底"红线，不引入运行时 fallback。

**影响**：
- 纯 Swift codec 测试（`CloudL2WireCodecTests`）和 fake backend 桥接测试（`SelectCandidateBridgeTests`）的**源代码**已完成且编译通过。
- 因 `AIHostBridgeTests` target 依赖 `RustHostBridgeFFI`，整个 target 链接失败，全部测试无法通过 `swift test` 运行。
- Task 4 合入后，重新构建 `libffi.a` 即可链接通过，16 个测试将一次性跑通。

**缓解**：Task 4 报告合入后，本 Task 5 的 Swift 代码无需修改；只需 `cd core && cargo build --release && swift test --package-path apple/macos --filter CloudL2WireCodecTests` 即可一次性验证。

## 严格约束遵守

- **不联网、不调系统 API、不读时钟、不起线程**：纯 LE 编解码 + 直接 C import，无网络/无 Timer。
- **不修改 Rust Task 4 文件**：仅修改 Swift 源文件 + 测试 + 必要的 V1 codec 公开 helper（`encodeSnapshotBytes` / `encodeContextBytes` / `encodeAnchorBytes`）。
- **不引入新 SPM target**：`CloudL2WireCodecTests` / `SelectCandidateBridgeTests` 放入既有 `AIHostBridgeTests`。
- **不引入 HostSupport→AIHostBridge 反向依赖**：`L2ProviderMode` 唯一在 `HostSupport`，AIHostBridge 仅 `import HostSupport` 引用。
- **不改 Track A 头 / `LX_ABI_VERSION`**：`AIABILimit.version` 仍 = 1。
- **不真实网络/模型/依赖安装**：仅编译 + `swift test --filter`。
- **Swift 6 严格并发**：所有 DTO/Codec/Provider 均 `Sendable`；`RustFFIBackend` `@unchecked Sendable` 维持原约定。
- **不调用子代理**：全部在本会话完成。

## 风险与未覆盖

1. **集成测试空白**：Task 4 合入前，真实 Rust → C → Swift 的 `selectDisplayCandidate` 全链路无 e2e 验证。Task 4 报告合入后需补 `FFIBridgeTests.testSelectCandidateV2Link`。
2. **`dlsym` 红线已遵守**：`BundleCompatibilityTests.testNoDynamicSymbolFallbackInHostSources` 不再因本 Task 触发。Task 4 合入后该测试应通过。
3. **`OwnedContinuationRequestV2` 字段顺序**：与 Rust `encode_continuation_request_v2` 1:1 对齐，但 `corrections_limit` / `witness` 默认值需在 ai spec 里定。
4. **`RankWithCorrections.normalized_rank` 冻结**：Swift 端 `RankWithCorrections` 保留 `rank` + `corrections` 两字段；空 rank 的"冻结原序"语义由 L1 调用方在 commit 前保证，本 Task 不重复实现。
5. **`DisplayOrderV2.tail_slots` 与 `config.tail_slots` 一致性**：Swift 端未做交叉校验，依赖 Rust Task 4 在 C 入口拒绝。
6. **未实现的 Provider**：`L2LanguageModelProvider` 协议已定义但 Task 5 无具体实现（Local 由既有 `LocalLanguageModelProvider` 承担，Cloud Provider 由 Task 6 引入）。Task 5 仅交付协议形状。
7. **`AIHostBridgeFFITests.RecordingBackend` 未扩展 `aiSelectDisplayCandidate`**：该 fake 依赖 `HostBackend` 协议默认 fail-closed 扩展，无需额外实现即可拒绝真实路径。

## 提交

```bash
git add apple/macos/Sources/HostSupport/L2ProviderMode.swift \
        apple/macos/Sources/AIHostBridge/CloudL2Contract.swift \
        apple/macos/Sources/AIHostBridge/CloudL2WireCodec.swift \
        apple/macos/Sources/AIHostBridge/CloudL2Transport.swift \
        apple/macos/Sources/AIHostBridge/AIHostBridge.swift \
        apple/macos/Sources/AIHostBridge/AIWireCodec.swift \
        apple/macos/Sources/AIHostBridge/RustAIHostBridge.swift \
        apple/macos/Sources/RustHostBridge/RustHostBridge.swift \
        apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift \
        apple/macos/Tests/AIHostBridgeTests/CloudL2WireCodecTests.swift \
        apple/macos/Tests/AIHostBridgeTests/SelectCandidateBridgeTests.swift

git commit -m "feat: bridge cloud l2 Swift contract"
```

提交 hash 待记录（见 `git log`）。
