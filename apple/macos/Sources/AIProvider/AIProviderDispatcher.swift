import AIHostBridge
import Foundation

/// Provider 物理任务的派发者（契约 §5.6）：每个请求一个物理 Task，结果经 `deliver` 回送。
///
/// host 销毁时 `revoke(handleEpoch:)` 只撤销回调并请求 cancel；物理 Task 仍跑到返回，
/// slot 由 Provider 在物理返回时释放，且绝不向已撤销的 handle 投递。
/// `deliver` 负责在回调时刻采样宿主物理 `now_ms` 后调用 bridge 的 deliver。
public actor AIProviderDispatcher {
    public typealias Deliver = @Sendable (AIProviderResult) async -> Void

    private let provider: any LocalLanguageModelProvider
    private let deliver: Deliver
    private var revoked: Set<UInt64> = []
    private var inflight: [UInt64: (stamp: AIRequestStamp, task: Task<Void, Never>)] = [:]
    private var nextSerial: UInt64 = 1

    public init(provider: any LocalLanguageModelProvider, deliver: @escaping Deliver) {
        self.provider = provider
        self.deliver = deliver
    }

    public func submitRank(_ request: OwnedRankRequest) {
        submit(request.stamp) { provider in await provider.rank(request) }
    }

    public func submitContinuation(_ request: OwnedContinuationRequest) {
        submit(request.stamp) { provider in await provider.continueText(request) }
    }

    /// Rust `CancelRequest` effect：只请求取消，slot 仍待物理返回。
    public func cancel(_ stamp: AIRequestStamp) async {
        await provider.cancel(stamp)
    }

    /// 撤销某 handle 的全部回调并请求取消其在途请求。
    public func revoke(handleEpoch: UInt64) async {
        revoked.insert(handleEpoch)
        let stamps = inflight.values.map(\.stamp).filter { $0.handle_epoch == handleEpoch }
        for stamp in stamps {
            await provider.cancel(stamp)
        }
    }

    /// 等待所有在途物理 Task 返回（含其回调）。
    public func drain() async {
        while let task = inflight.values.first?.task {
            await task.value
        }
    }

    private func submit(_ stamp: AIRequestStamp,
                        _ call: @escaping @Sendable (any LocalLanguageModelProvider) async -> AIProviderResult) {
        guard !revoked.contains(stamp.handle_epoch) else { return }
        let serial = nextSerial
        nextSerial &+= 1
        let provider = provider
        let task = Task {
            let result = await call(provider)
            await self.complete(serial, result)
        }
        inflight[serial] = (stamp, task)
    }

    private func complete(_ serial: UInt64, _ result: AIProviderResult) async {
        inflight[serial] = nil
        guard !revoked.contains(result.stamp.handle_epoch) else { return }
        await deliver(result)
    }
}
