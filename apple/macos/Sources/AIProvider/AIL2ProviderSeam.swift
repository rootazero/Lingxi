import Foundation
import AIHostBridge
import HostSupport

// Task 5 切片：L2 request 投递的 fail-closed seam（协议 + 默认实现）。
//
// L2 envelope（schema=3, kind=27）不走 `AIProviderDispatcher` / `L2ProviderRouter`：
//   - V1/V2 走 `L2ProviderRouter.provider(for: mode)`，由 `L2RequestConfigV2.mode`
//     在 submit 时冻结；
//   - L2 envelope 自带 `AIL2Privacy`（local=0 / cloud=1）作为 wire 端决策，
//     没有 `L2ProviderMode` 字段；把 L2 强塞进现有 router 需要新增 privacy
//     分支，会改 `L2ProviderRouter` 的「mode → provider」映射表契约。
//
// 本 slice **不动** `AIProviderDispatcher` / `L2ProviderRouter` 的现有路径；
// 仅提供 fail-closed seam 作为后续接入点：
//   - `AIL2ProviderHandling` 协议：定义 L2 envelope 投递与取消的最小合约。
//   - `AIL2ProviderFailClosed`：默认实现，任何 `handle` 调用立刻返回
//     `AIProviderResult { .failure, .localUnavailable, .none }`，
//     不进入网络 / 模型层；`cancel` 为 no-op。
//   - `AIL2ProviderSeam.shard` actor：集中管理未来真实 provider 的注册；
//     当前 `provider` 为 nil（仍可被外部注入），默认调用 `failClosed`。
//
// 接入点：未来 Swift caller 拿到 `.l2Request` effect 后，调用
// `AIL2ProviderSeam.shard.handle(request: AIL2RequestEnvelope) -> AIProviderResult`。
// 本 slice 内 `TrackBCoordinator.handle(_:now:trusted:)` 已加 `.l2Request`
// 分支，仅做 log + continue（不解码后立刻投递——L2 dispatch 由 Rust 侧
// `process_l2_dispatch` 路径处理，Swift 端重复投递会产生两条候选流）。

// MARK: - 协议

/// L2 envelope 投递 / 取消协议。
///
/// `handle` 必须 fail-closed：抛错、provider 未注册、wire 校验失败等任何
/// 异常路径都返回 `AIProviderResult { .failure, .localUnavailable, .none }`，
/// 不允许 fake candidates（plan 2026-10-18-l1-l2-l3-behavior-revision.md
//  「绝不伪造候选」硬约束）。
public protocol AIL2ProviderHandling: Sendable {
    func handle(request: AIL2Request) async -> AIProviderResult
    func cancel(request_id: UInt64, generation: UInt64) async
}

// MARK: - fail-closed 默认实现

/// fail-closed 默认实现。**不持有任何 provider**，不进入网络 / 模型。
public struct AIL2ProviderFailClosed: AIL2ProviderHandling {
    public init() {}

    public func handle(request: AIL2Request) async -> AIProviderResult {
        // 无 provider 接入：返回显式 providerFailure / localUnavailable。
        // 不写入任何 UI / 缓存状态，调用方负责决定是否上报。
        AIProviderResult(
            stamp: AIRequestStamp(handle_epoch: 0, identity: AIIdentity.zero),
            status: .failure,
            kind: .rank,
            error_code: AIErrorCode.localUnavailable.rawValue,
            output: .none
        )
    }

    public func cancel(request_id: UInt64, generation: UInt64) async {
        // no-op: 没有任何 in-flight 请求可取消。
        _ = (request_id, generation)
    }
}

// MARK: - Seamed dispatcher

/// L2 provider dispatcher（seamed）。当前 `provider == nil` 时所有调用走
/// `AIL2ProviderFailClosed`；后续切片可在初始化时注入真实 provider。
public actor AIL2ProviderSeam {
    public static let shared = AIL2ProviderSeam()

    private var provider: (any AIL2ProviderHandling)?

    public init() {}

    /// 注入真实 provider；测试或灰度期可用 `setProvider(nil)` 回退到 fail-closed。
    public func setProvider(_ provider: (any AIL2ProviderHandling)?) {
        self.provider = provider
    }

    public func handle(request: AIL2Request) async -> AIProviderResult {
        if let p = provider {
            return await p.handle(request: request)
        }
        return await AIL2ProviderFailClosed().handle(request: request)
    }

    public func cancel(request_id: UInt64, generation: UInt64) async {
        if let p = provider {
            await p.cancel(request_id: request_id, generation: generation)
            return
        }
        await AIL2ProviderFailClosed().cancel(request_id: request_id, generation: generation)
    }
}
