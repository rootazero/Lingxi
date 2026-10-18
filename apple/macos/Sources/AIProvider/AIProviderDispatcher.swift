import AIHostBridge
import Foundation
import HostSupport

/// Provider 物理任务的派发者（契约 §5.6）：
///  - 每个请求一个物理 Task；结果经 `deliver` 回送；
///  - host 销毁时 `revoke(handleEpoch:)` 只撤销回调并请求 cancel，物理 Task 仍
///    跑到返回，slot 由 Provider 在物理返回时释放，且绝不向已撤销的 handle 投递；
///  - `deliver` 在回调时刻采样宿主物理 `now_ms` 后调用 bridge 的 deliver。
///
/// Task 8：依赖 L2ProviderRouter（V2），通过 V1 入口（``submitRank(_:)`` /
/// ``submitContinuation(_:)``）走默认 local 路由以保留既有 AIProviderTests 11 个
/// 用例；新 V2 入口（``submitRankV2`` / ``submitContinuationV2``）走请求里冻结的
/// mode 路由，cancel / revoke 严格按原 stamp 找原 Provider，绝不读当前模式。
public actor AIProviderDispatcher {
    public typealias Deliver = @Sendable (AIProviderResult) async -> Void

    private let router: L2ProviderRouter
    private let deliver: Deliver
    private var revoked: Set<UInt64> = []
    /// 端口 Task 可能先 cancel 后 submit；只记撤销事实，不决定排序过期。
    private var cancelled: Set<AIRequestStamp> = []
    private var inflight: [UInt64: (stamp: AIRequestStamp, task: Task<Void, Never>)] = [:]
    private var nextSerial: UInt64 = 1

    public init(router: L2ProviderRouter, deliver: @escaping Deliver) {
        self.router = router
        self.deliver = deliver
    }

    // MARK: - V2 入口（Task 5/8：按请求冻结 mode 路由）

    public func submitRankV2(_ request: OwnedRankRequestV2) {
        submit(stamp: request.stamp, mode: request.requestConfig.mode, kind: .rank) { provider in
            await provider.rank(request)
        }
    }

    public func submitContinuationV2(_ request: OwnedContinuationRequestV2) {
        submit(stamp: request.stamp, mode: request.requestConfig.mode, kind: .continuation) { provider in
            await provider.continueText(request)
        }
    }

    // MARK: - V1 入口（兼容：mode=local、零 revision、缺省 ModelIdentity）

    public func submitRank(_ request: OwnedRankRequest) {
        let v2 = OwnedRankRequestV2(
            stamp: request.stamp,
            snapshot: request.payload.snapshot,
            context: request.payload.context,
            requestConfig: Self.localOnlyConfig,
            witness: nil
        )
        submitRankV2(v2)
    }

    public func submitContinuation(_ request: OwnedContinuationRequest) {
        let v2 = OwnedContinuationRequestV2(
            stamp: request.stamp,
            anchor: request.payload.anchor,
            context: request.payload.context,
            requestConfig: Self.localOnlyConfig
        )
        submitContinuationV2(v2)
    }

    /// V1 入口的兜底：local 模式、revision=0、不带 ModelIdentity。Production 实际
    /// 路径只会经 V2 入口进来；V1 入口仅给现有 AIProviderTests 11 个用例使用。
    private static let localOnlyConfig = L2RequestConfigV2(
        mode: .local,
        configRevision: 0,
        capabilityRevision: 0,
        localModelIdentity: nil
    )

    // MARK: - 取消 / 撤销 / 排空

    /// Rust `CancelRequest` effect：只请求取消；slot 仍待物理返回。严格按原 stamp
    /// 找原 Provider：调用 router 的 `providerForCancel`（按 stamp 查 inflight 映
    /// 射），绝不用当前 mode 去取消另一个。
    public func cancel(_ stamp: AIRequestStamp) async {
        guard !revoked.contains(stamp.handle_epoch) else { return }
        cancelled.insert(stamp)
        guard let provider = await router.providerForCancel(stamp: stamp) else { return }
        await provider.cancel(stamp)
        // 映射保留至物理返回；cancel 不等于物理完成。
    }

    /// 取消某 handle 上的全部在途物理请求，但保留 handle 可用于后续新请求。
    /// 配置/key 轮换使用此入口；生命周期销毁才使用 `revoke(handleEpoch:)`。
    public func cancelAll(handleEpoch: UInt64) async {
        let cancelled = await router.revoke(handleEpoch: handleEpoch)
        for (stamp, provider) in cancelled {
            await provider.cancel(stamp)
        }
    }

    /// 撤销某 handle 的全部回调并请求取消其在途请求。物理 Task 仍跑到返回，slot
    /// 由 Provider 物理完成时释放。
    public func revoke(handleEpoch: UInt64) async {
        revoked.insert(handleEpoch)
        cancelled = cancelled.filter { $0.handle_epoch != handleEpoch }
        let cancelled = await router.revoke(handleEpoch: handleEpoch)
        for (stamp, provider) in cancelled {
            await provider.cancel(stamp)
        }
    }

    /// 等待所有在途物理 Task 返回（含其回调）。
    public func drain() async {
        while let task = inflight.values.first?.task {
            await task.value
        }
    }

    // MARK: - 内部派发

    private func submit(
        stamp: AIRequestStamp,
        mode: L2ProviderMode,
        kind: AIRequestKind,
        _ call: @escaping @Sendable (any L2LanguageModelProvider) async -> AIProviderResult
    ) {
        // 撤销过的 handle 不再起新物理任务；既有在途任务由 cancel / revoke 通路清账。
        guard !revoked.contains(stamp.handle_epoch) else { return }
        let serial = nextSerial
        nextSerial &+= 1
        let task = Task {
            // 1. 严格按 submit 时锁住的 mode 选 Provider（绝不在这里读任何「当前 mode」）。
            guard let provider = await self.router.provider(for: mode) else {
                // 无 Provider（生产未注入 cloud adapter / cloud 未就绪）→ 报
                // localUnavailable，绝不静默回退到 Local。
                let result = AIProviderResult(
                    stamp: stamp,
                    status: .failure,
                    kind: kind,
                    error_code: AIErrorCode.localUnavailable.rawValue,
                    output: .none
                )
                await self.complete(serial, result)
                return
            }
            // 2. 记录 stamp → provider，供 cancel / revoke 严格按原 stamp 查原 Provider。
            await self.router.begin(stamp: stamp, provider: provider)
            // 3. 若在 begin 之前已 revoke，物理调用不发。
            if self.isHandleRevoked(stamp.handle_epoch) {
                await self.router.end(stamp: stamp)
                self.inflight[serial] = nil
                return
            }
            if self.cancelled.contains(stamp) {
                await self.complete(serial, AIProviderResult(
                    stamp: stamp, status: .cancelled, kind: kind,
                    error_code: AIErrorCode.cancelled.rawValue, output: .none))
                return
            }
            // 4. 一次物理调用；Provider 内部已完成 cancel-before-acquire / 物理
            //    slot / 闸门等所有 discipline；本 dispatcher 永不另起 debounce /
            //    retry / second stale state machine。
            let result = await call(provider)
            await self.complete(serial, result)
        }
        inflight[serial] = (stamp, task)
    }

    private func isHandleRevoked(_ handle: UInt64) -> Bool {
        revoked.contains(handle)
    }

    private func complete(_ serial: UInt64, _ result: AIProviderResult) async {
        cancelled.remove(result.stamp)
        // 完成时清掉 router 的 stamp → provider 映射（成功 / 失败 / 取消都清）。
        await router.end(stamp: result.stamp)
        if !revoked.contains(result.stamp.handle_epoch) { await deliver(result) }
        inflight[serial] = nil
    }
}
