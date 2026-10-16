import AIHostBridge
import Foundation
import HostSupport

// Task 8：L2 Provider 路由 + 本地 adapter。
//
// L2ProviderRouter 维护「请求 stamp → 已选 Provider」映射；cancel / revoke 严格按
// 原 stamp 查原 Provider，绝不读取当前模式去取消另一个。本地 adapter 把 V2 协议
// 转回 V1 LocalLanguageModelProvider，复用既有 Apple Foundation Models 物理 slot
// 纪律；本地 correction capability 恒为 false，输出只可能为 `.rank([UInt64])` 或
// `.continuation(String)`，绝不返回 `.rankWithCorrections`。

// MARK: - 路由

/// L2 Provider 路由器（契约 §5.6 / Task 5 §L2LanguageModelProvider）：
///  - submit 时按请求里 **冻结的** `requestConfig.mode` 选 Provider；
///  - 每个请求在物理执行期间维持 `stamp → provider` 映射，供 cancel / revoke 严
///    格按原 stamp 查原 Provider 使用，绝不读当前模式去取消别的请求；
///  - cloud provider 可为 `nil`（生产未配置时直接 `localUnavailable` 失败），但
///    路由器不维护可变的「当前模式」，只消费请求已冻结的配置。
public actor L2ProviderRouter {
    private let localProvider: any L2LanguageModelProvider
    private let cloudProvider: (any L2LanguageModelProvider)?
    /// `stamp → 当前为它服务的 Provider`。仅在物理调用期间存在；
    /// `end(stamp:)` 物理返回后立刻清账，避免占位残留。
    private var inflight: [AIRequestStamp: any L2LanguageModelProvider] = [:]

    public init(local: any L2LanguageModelProvider, cloud: (any L2LanguageModelProvider)? = nil) {
        self.localProvider = local
        self.cloudProvider = cloud
    }

    /// 冻结模式查表。`.local` 永远命中本地；`.cloud` 仅当显式注入 cloud adapter
    /// 才返回，否则 `nil`（上层会映射到 `localUnavailable`，禁止回退到 Local）。
    public func provider(for mode: L2ProviderMode) -> (any L2LanguageModelProvider)? {
        switch mode {
        case .local: return localProvider
        case .cloud: return cloudProvider
        }
    }

    /// 物理执行前登记 `stamp → provider`，使 cancel / revoke 严格按原 stamp 找原 Provider。
    public func begin(stamp: AIRequestStamp, provider: any L2LanguageModelProvider) {
        inflight[stamp] = provider
    }

    /// 物理返回（含失败 / 取消 / 超时）后清账。`begin` / `end` 必须配对。
    public func end(stamp: AIRequestStamp) {
        inflight[stamp] = nil
    }

    /// 按原 stamp 取回服务它的 Provider；stamp 不在 inflight 时返回 `nil`。
    /// 关键不变量：实现内部不读「当前模式」——只看 stamp 自身的映射。
    public func providerForCancel(stamp: AIRequestStamp) -> (any L2LanguageModelProvider)? {
        inflight[stamp]
    }

    /// 撤销某 handle 上所有在途请求：把对应的 stamp → provider 全部取出并清账。
    /// 调用方负责对取出的 provider 各发一次 `cancel(stamp)`；物理完成仍由 Provider 自身保证。
    public func revoke(handleEpoch: UInt64) -> [(stamp: AIRequestStamp, provider: any L2LanguageModelProvider)] {
        var collected: [(AIRequestStamp, any L2LanguageModelProvider)] = []
        for (stamp, provider) in inflight where stamp.handle_epoch == handleEpoch {
            collected.append((stamp, provider))
            inflight[stamp] = nil
        }
        return collected
    }

    /// 当前在途请求数量（测试可见）。
    public func inflightCount() -> Int { inflight.count }
}

// MARK: - 本地 adapter

/// 把 V2 `L2LanguageModelProvider` 协议转回既有 V1 `LocalLanguageModelProvider`：
///  - V2 `OwnedRankRequestV2` → V1 `AIRankProviderRequest`（直接复用 `snapshot` /
///    `context`，witness 本期不参与本地 prompt 计算）；
///  - V2 `OwnedContinuationRequestV2` → V1 `AIContinuationProviderRequest`；
///  - V1 解析出的 `.rank([UInt64])` 原样保留，兼容尚未启用 V2 配置的 Rust cohort；
///  - 本地永远不发出 `.rankWithCorrections(corrections:)`，故 V2 上层在显示
///    `corrections` 时不会把本地候选当作 Cloud 纠错。
///
/// 物理 slot 仍由既有 ``LocalModelSlot`` 守住，本 adapter 不引入新的去抖 / 重试。
public struct LocalL2ProviderAdapter: L2LanguageModelProvider {
    private let inner: any LocalLanguageModelProvider

    public init(inner: any LocalLanguageModelProvider) {
        self.inner = inner
    }

    public func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        let payload = AIRankProviderRequest(snapshot: request.snapshot, context: request.context)
        let v1 = OwnedRankRequest(stamp: request.stamp, payload: payload)
        return await inner.rank(v1)
    }

    public func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult {
        let payload = AIContinuationProviderRequest(anchor: request.anchor, context: request.context)
        let v1 = OwnedContinuationRequest(stamp: request.stamp, payload: payload)
        return await inner.continueText(v1)
    }

    public func cancel(_ stamp: AIRequestStamp) async {
        await inner.cancel(stamp)
    }

}
