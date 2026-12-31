import AIHostBridge
import CloudAI
import Foundation

/// Track C 的正式云端发送端：把 Scheduler 产生的唯一 RewriteRequest 交给 ``CloudRewriteTransport``。
///
/// 最后闸门由传输层在 `dataTask.resume()` 前同段求值；任何拒绝（闸门、缺 key、配置无效）都不触网、
/// 返回 `false`，由 Track C 协调器撤销 Rust 请求。结果携带原 stamp 回到 MainActor 投递；
/// 失败一律报 transport，不重试。传输对象在请求完成前被持有，取消即 `cancel()` 在途任务。
@MainActor
public final class TrackCCloudSender {
    public typealias MakeTransport = @MainActor (CloudAIConfiguration) throws -> CloudRewriteTransport
    public typealias Deliver = @MainActor (AIProviderResult) -> Void

    private let makeTransport: MakeTransport
    /// 用户确认弹窗所展示的目的地配置；发送时只用这一份、单次使用，不重读偏好。
    private var armed: CloudAIConfiguration?
    private let deliver: Deliver
    /// 以 transaction_id 为键（每个 C 请求唯一）；值保留 stamp 与传输，完成前不释放。
    private var inflight: [UInt64: (stamp: AIRequestStamp, transport: CloudRewriteTransport, task: CloudRewriteTask)] = [:]

    public init(makeTransport: @escaping MakeTransport, deliver: @escaping Deliver) {
        self.makeTransport = makeTransport
        self.deliver = deliver
    }

    /// 在确认弹窗展示目的地时冻结配置；下一次发送消费它。
    public func arm(_ configuration: CloudAIConfiguration) {
        armed = configuration
    }

    public func cancelAll() {
        armed = nil
        for held in inflight.values { held.task.cancel() }
        inflight.removeAll()
    }

    public var port: TrackCSendPort {
        TrackCSendPort(
            start: { [weak self] request, gate in self?.start(request, gate: gate) ?? false },
            cancel: { [weak self] stamp in self?.cancel(stamp) })
    }

    private func start(_ request: OwnedRewriteRequest, gate: @escaping @MainActor () -> Bool) -> Bool {
        guard let configuration = armed else { return false }
        armed = nil
        guard let transport = try? makeTransport(configuration) else { return false }
        let stamp = request.stamp
        do {
            let task = try transport.start(system: request.payload.system, redacted: request.payload.redacted,
                                           gate: gate) { [weak self] result in
                Task { @MainActor in
                    self?.finish(stamp, gate() ? result : .failure(.transport("改写条件已变化")))
                }
            }
            inflight[stamp.identity.transaction_id] = (stamp, transport, task)
            return true
        } catch {
            return false
        }
    }

    private func finish(_ stamp: AIRequestStamp, _ result: Result<String, CloudAIServiceError>) {
        guard let held = inflight[stamp.identity.transaction_id], held.stamp == stamp else { return }
        inflight[stamp.identity.transaction_id] = nil
        switch result {
        case let .success(text):
            deliver(AIProviderResult(stamp: stamp, status: .success, kind: .rewrite,
                                     error_code: AIErrorCode.none.rawValue, output: .rewrite(text)))
        case .failure:
            deliver(AIProviderResult(stamp: stamp, status: .failure, kind: .rewrite,
                                     error_code: AIErrorCode.transport.rawValue, output: .none))
        }
    }

    private func cancel(_ stamp: AIRequestStamp) {
        guard let held = inflight[stamp.identity.transaction_id], held.stamp.identity.request_id == stamp.identity.request_id
        else { return }
        inflight[stamp.identity.transaction_id] = nil
        held.task.cancel()
    }
}

/// C 发送出口的策略路由：在发送时刻按策略选择出口，并**强持有**云端发送端（其 port 只弱引用自身）。
public enum TrackCPolicyRouter {
    /// 偏好字符串 → 策略：只认精确的 `cloud` / `mock`，其余一律 Disabled。
    public static func policy(from preference: String?) -> AICloudPolicy {
        switch preference {
        case "cloud": return .cloud
        case "mock": return .mockOnly
        default: return .disabled
        }
    }

    @MainActor
    public static func port(policy: @escaping @MainActor () -> AICloudPolicy, mock: TrackCSendPort,
                            cloud: TrackCCloudSender) -> TrackCSendPort {
        TrackCSendPort(
            start: { request, gate in
                switch policy() {
                case .cloud: return cloud.port.start(request) { gate() && policy() == .cloud }
                case .mockOnly: return mock.start(request, gate)
                case .disabled: return false
                }
            },
            cancel: { stamp in
                cloud.port.cancel(stamp)
                mock.cancel(stamp)
            })
    }
}
