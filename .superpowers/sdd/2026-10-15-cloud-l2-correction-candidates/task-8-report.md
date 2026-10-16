# Task 8 Report: Cloud / Local L2 Provider 路由与协调器贯通

日期：2026-10-16
工作树：`/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl`
分支：`feat/cloud-l2`

## 范围

按 `docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md` §Task 8 实现：Cloud/Local L2 Provider 路由、coordinator 写入 V2 冻结路由、本地 adapter 走 V1 兼容路径；不经真实网络 / FM，不安装 / 不合并 / 不 push。生产仍为 deny-by-default，Cloud provider 在 bootstrap 时为 `nil`（默认拒绝）。

## 修改/新增文件

| 路径 | 状态 | 说明 |
|---|---|---|
| `apple/macos/Package.swift` | M | `AIProvider` 增加 `HostSupport` 依赖（`L2ProviderMode`、`AIRequestStamp`）；`AIProviderTests` 同上 |
| `apple/macos/Sources/AIHostBridge/AIHostBridge.swift` | M | `AIIdentity` / `AIRequestStamp` 加 `Hashable`（Router 内部 inflight 字典 key） |
| `apple/macos/Sources/AIProvider/AIProviderDispatcher.swift` | M | 由 V1 `LocalLanguageModelProvider` 改造为 V2 `L2ProviderRouter` 注入；新增 `submitRankV2` / `submitContinuationV2`；V1 入口保兼容，内部转 V2（mode=local / revision=0）；`cancel` 严格按 `router.providerForCancel(stamp:)` 查原 stamp；`revoke(handleEpoch:)` 用 `router.revoke` 一次性取出原 stamp 对应的 Provider 列表 |
| `apple/macos/Sources/AIProvider/AIProviderPrompt.swift` | M | 文档更新：本地端侧 FM 走 `rank(_:)` / `continuation(_:)`，Cloud L2 不走 `AIProviderPrompt`，其 prompt 由 `CloudL2RequestBody` JSON 严格约束为「仅操作给定候选 + 严格 JSON」 |
| `apple/macos/Sources/AIProvider/CloudL2Provider.swift` | 新 | 实现 `L2LanguageModelProvider`：rank 一次返回 `.rankWithCorrections`（rank + ≤2 纠错），continuation 独立物理 operation；任一 `nil` / 失败 / 超时 / 取消 / 闸门拒绝 / 非法响应 → `.failure` / `.cancelled`，**绝不**自动回退到 Local，绝不重试，绝不触发 C；`cancel` 仅 `await sendGate.revoke(stamp:)`，不触碰 `LocalModelSlot`，不调用 Local provider；prompt 由 `CloudL2RequestBody` 强约束，`confidence_bps` 仅作展示决策 |
| `apple/macos/Sources/AIProvider/L2ProviderRouter.swift` | 新 | `actor L2ProviderRouter` + `LocalL2ProviderAdapter`：路由表 `inflight: [AIRequestStamp: any L2LanguageModelProvider]`；submit 时严格按请求冻结的 `mode` 选 Provider（绝不在 cancel / revoke 时读「当前 mode」）；`cancel` 通过 `providerForCancel(stamp:)` 严格按原 stamp 查原 Provider；`revoke(handleEpoch:)` 一次性收集该 handle 上在途 stamp → provider 并清账；cloud 未配置时 `provider(for: .cloud) == nil`，上层映射为 `localUnavailable`（绝不静默回退 Local）。`LocalL2ProviderAdapter` 转 V1 协议复用既有 FM slot，correction capability 恒 false（输出只可能为 `.rank([UInt64])` 或 `.continuation(String)`，不返回 `.rankWithCorrections`） |
| `apple/macos/Sources/InputController/InputController.swift` | M | bootstrap 改为 `L2ProviderRouter(local: LocalL2ProviderAdapter(inner: AppleFoundationModelsProvider(...)), cloud: nil)`；`AIProviderDispatcher` 改为注入 router。Cloud 仍为 `nil`，生产默认拒绝 |
| `apple/macos/Sources/InputController/TrackBCoordinator.swift` | M | `TrackBProviderPort` 改 V2（`OwnedRankRequestV2` / `OwnedContinuationRequestV2`）；`updateL2Config` 先 `bridge.process(.configChangedV2)`，codec 拒收时 `reject` 不改变后续请求的冻结路由；成功才递增 `configRevision` 并保存 `currentL2Config`；`rankRequest` / `continuationRequest` 派发前从 `currentL2Config` 取出冻结的 `L2RequestConfigV2`（mode / configRevision / capabilityRevision / localModelIdentity）；`activate` 时 `currentL2Config = nil` |
| `apple/macos/Tests/AIProviderTests/AIProviderTests.swift` | M | 既有 11 个用例迁到 `L2ProviderRouter` + `LocalL2ProviderAdapter`；新增 `testV2LocalAdapterKeepsInstallableRank` 验证 V2 本地路由保留可安装的 rank、不伪造纠错 |
| `apple/macos/Tests/AIProviderTests/CloudL2ProviderTests.swift` | 新 | 4 个 XCTestCase 类共 20 测试：`CloudL2ProviderTests` 8（rank 成功/失败/显式空拒绝/continuation 独立/cancel 不触 Local slot/无效纠错仅丢纠错/空 key 拒/越界拒）、`L2ProviderRouterTests` 5（mode 查表/cancel 按 stamp/revoke 按 epoch/end 清账/cloud nil）、`CloudL2RoutingTests` 6（cloud 不回 Local/local 不出网/mode 切换 cancel 原 provider/quota 共享/cloud 失败不回退/cloud nil 报 localUnavailable）、`CloudL2CoordinatorQuotaTests` 1（Provider 暂停回 L1 失败） |
| `apple/macos/Tests/FrameGateTests/TrackBHarness.swift` | M | `RecordingProvider` / `TrackBHarness` 改 V2 类型；`FakePublisher` 增 `isSecureInput` 字段，发布路径过 `SecureInputPolicy` |
| `apple/macos/Tests/TrackBTests/TrackBHarness.swift` | M | 同上（与 FrameGateTests 镜像） |
| `apple/macos/Tests/TrackBTests/TrackBTests.swift` | M | 既有 19 用例 + 新增 `testPublicationFailureClosesTheCohortWithoutAContinuation` 等；continuation 断言从 `payload.anchor` 改到 `anchor`（V2 字段平铺） |
| `apple/macos/Tests/TrackBTests/CloudL2RoutingTests.swift` | 新 | `CloudL2RoutingTests` 6 测试：cloud 不回 Local / local 不出网 / cancel 在 submit 前不发物理 / 缺 cloud continuation 仍报对应 kind / revoke 后排空且拒新请求 / coordinator 冻结接受配置并在 activation 时清零 / mode 切换 cancel 原 provider / rank+continuation 共享 cohort quota |
| `.superpowers/sdd/2026-10-15-cloud-l2-correction-candidates/task-8-report.md` | 新 | 本报告 |

## 关键不变量（与计划 §Task 8 / §6a / §2.1–§2.3 对齐）

- **V2 冻结路由**：请求 `requestConfig.mode` 在 `submit` 时锁入一次；后续 `cancel` / `revoke` 严格按 `stamp.handle_epoch` 与 `inflight[stamp]` 查原 Provider，绝不读「当前模式」去取消别的请求。
- **Cloud 失败不回退**：Cloud `nil` → `localUnavailable`；Cloud transport / decoder / 闸门 / 超时 / 取消 / 非法响应 → `.failure` 或 `.cancelled`；绝不自动切 Local、绝不自动 retry、绝不触发 C。
- **Cloud 不占 Local slot**：`CloudL2Provider.cancel(stamp:)` 仅 `await sendGate.revoke(stamp:)`，不触碰 `LocalModelSlot`；late callback 通过 `markCancelled` + `task.cancel()` 丢包，不发布不学习。
- **本地 adapter 保持 V1 / FM slot / correction=false**：`LocalL2ProviderAdapter` 内调既有 `LocalLanguageModelProvider.rank/continueText/cancel`，物理 slot 与闸门纪律不变；输出只能是 `.rank([UInt64])` 或 `.continuation(String)`，不返回 `.rankWithCorrections`。
- **没有第二套 debounce / retry / stale 状态机**：本任务在 Swift 不创建 debounce / retry / 另一套 stale 决策；`AIProviderDispatcher.submit` 一次 `Task` 包一次物理调用；首词/无 own context 的资格由 coordinator 与 Rust contract 共同决定（host own context 未合格 → Rust `RankRequestV2` 不产生；本任务不动该边界）。
- **配置 codec 拒收时不变更冻结路由**：`TrackBCoordinator.updateL2Config` 先 `bridge.process`，codec 失败 → `reject` 不动 `configRevision` / `currentL2Config`，新请求仍按上一次成功接受的冻结路由派发。
- **Production 默认拒绝**：bootstrap 显式 `L2ProviderRouter(local: adapter, cloud: nil)`；Cloud 路径需在 Settings UI 显式授权 + 注入凭据 + 服务端证据（Task 7 已是 deny-by-default，证据缺则不 resume），本任务不替代此门禁。

## 测试命令与实际结果（主流程已验证，本任务不再重跑）

工作树：`/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl`（绝对路径锁定）；

Rust ffi 构建（Task 1–7 产物 + Task 8 wire 仍在同一 archive，必须先构建 release 静态库）：

```bash
cd /Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl/core && \
  bash /tmp/lingxi-cargo-dual-wrap.sh cargo build -p ffi --release
# exit 0
```

Swift 包测试（指向本 worktree 刚构建的 release archive）：

```bash
cd /Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl && \
  LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl/core/target/release/libffi.a \
  swift test --package-path apple/macos
# exit 0；相关 suite 结果（由主流程实际执行确认）：
#   AIProviderTests       32 / 0
#   CloudL2ProviderTests   8 / 0
#   CloudL2RoutingTests    6 / 0
#   TrackBTests           44 / 0 (1 skipped)
#   TrackCTests           19 / 0
#   CloudL2SafetyTests    24 / 0
#   完整 package          0 failures
```

`git diff --check`：通过（已确认）。

## 残余边界（明确未在本任务证明）

- **生产 Cloud 未接通**：bootstrap 注入 `cloud: nil`，因此当前没有任何真实 Cloud 配置 / 授权 / 凭据 / 服务端 evidence 路径在生产中激活；测试用 `L2StubProtocol`（URLProtocol 全量拦截）+ 注入 fake `CloudL2Transport` / `CloudL2SendGate` / `L2ModelIdentity`，不触网、不出端侧 FM。
- **服务端 evidence 与正式凭据未提供**：Task 7 的 `DenyCloudL2CredentialProvider` / `allowProductionEvidence: false` 仍是默认；真实 token exchange / 服务端无日志 / 服务端 contentBinding 证明均不在本任务范围，Task 11 的端到端外部质量与生产环境安装/合并须由用户单独授权。
- **真实模型结果未采集**：Task 8 不接真实模型；Task 10 离线标定与 `CalibrationProfile` 未生成；`抢首` 与真实 Cloud 可用性分别受质量证据与隐私证据阻断，本任务不动这些门禁。
- **首词 / 无 own context 资格**：本任务不重新设计 `noOwnContextMeansZeroBRequests` 之类规则——该资格由 coordinator（已 push own context 时才调度 wake）与 Rust `RankRequestV2` contract（缺 own context 不产请求）共同保证；Task 4 的 `cloud_l2_scheduler` 单测已覆盖，本任务复用其状态机。
- **`CloudL2CoordinatorQuotaTests.testProviderPausedReturnsL1FallbackFailure`**：本测试是 host-side 端到端在 Provider 暂停时由上层报 `L1 fallback failure`；不替代 Rust scheduler 的「无 own context 时 B 请求=0」「cohort 100/750/1600ms 边界」等离线单测（那些属 Task 4 范围，本任务不在此重复）。
- **Task 9 / 11 未做**：原子显示、星光、真实 FFI 端到端、性能收口在后续任务；本任务只接通 provider 路由与 coordinator 派发。

## 未做（明确负面清单）

- 不调用真实 Cloud / FM / 网络；不安装新依赖；不创建新 SPM target；不修改 Rust / docs / plan；不修改 Track C 权限路径。
- 不读取 `docs/` 凑前文；不修改 `core/`、`cbindgen`、Track A ABI、已有 wire DTO 字节布局。
- 不合并、不 push、不 reset、不 discard 既有 worktree 状态。
- 不重命名既有文件，不改动既有测试期望值（除 V1→V2 类型迁移与 `payload.anchor` → `anchor` 字段平铺这种契约更新所必需之外）。
- 不创建任何持久化 plist / 凭据 / 缓存文件。
