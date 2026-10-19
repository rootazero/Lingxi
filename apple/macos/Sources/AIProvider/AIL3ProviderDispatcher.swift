import AIHostBridge
import CloudAI
import Foundation

/// BYOK L3 自动纠错的专用派发器：只在独立 L3 gate（`gate.l3Admissible`）与宿主能力
/// admission（`platformAllowsL3` + 非 nil `hostReadback`）同时通过时提交。
/// 无宿主能力时保持 revoke/no-op，绝不把 fake/mocked L3 宿主当生产 backend。
/// actor/task cancellation / timeout / latest-stamp（generation）检查与 AIL2ProviderDispatcher 对齐。
@MainActor
public final class AIL3ProviderDispatcher {
    public typealias Clock = @MainActor () -> UInt64
    /// 宿主只读回读：给定请求与 Rust 铸发的 LXR1/123 HostRangeProof，产出回显的
    /// `AIL3HostRangeProof` + atomic-ready 标志。必须来自真实宿主（attributedSubstring
    /// 回读 + produced-span ledger）；nil 即 fail-closed。rustProof 仅供回显校验，绝不改
    /// 造或自行生成。
    public typealias HostReadback = @MainActor (AIL3Request, Data) -> AIL3HostRangeProof?

    private struct Entry {
        let token: UUID
        let owner: AIRequestStamp
        let request: AIL3Request
        let provider: any AIL3LanguageModelProvider
        let task: Task<Void, Never>
        let timeout: Task<Void, Never>
    }

    private let handleEpoch: UInt64
    private let provider: (any AIL3LanguageModelProvider)?
    private let gate: CloudL2Gatekeeper
    private let platformAllowsL3: @MainActor () -> Bool
    private let hostReadback: HostReadback?
    private let clock: Clock
    private let deliver: @MainActor (AIL3ResultDelivery) -> Void
    private let failed: @MainActor (AIRequestStamp) -> Void
    private var entries: [UInt64: Entry] = [:]
    private var generation: UInt64 = 0
    private var revoked = false
    private var cancelled: Set<AIRequestStamp> = []

    public init(handleEpoch: UInt64, provider: (any AIL3LanguageModelProvider)?,
                gate: CloudL2Gatekeeper,
                platformAllowsL3: @escaping @MainActor () -> Bool,
                hostReadback: HostReadback? = nil,
                clock: @escaping Clock,
                deliver: @escaping @MainActor (AIL3ResultDelivery) -> Void,
                failed: @escaping @MainActor (AIRequestStamp) -> Void = { _ in }) {
        self.handleEpoch = handleEpoch
        self.provider = provider
        self.gate = gate
        self.platformAllowsL3 = platformAllowsL3
        self.hostReadback = hostReadback
        self.clock = clock
        self.deliver = deliver
        self.failed = failed
    }

    /// 仅受理 `.request` effect。返回 `true` 表示已受理并启动异步工作；`false` 表示拒绝
    /// （协调器据此 `revokeAutoL3`）。`.wake` / `.cancel` / `.atomicReplace` 不由本派发器处理。
    @discardableResult
    public func submit(_ effect: AIL3AutoEffect, owner: AIRequestStamp) -> Bool {
        guard case let .request(requestID, deadline, mode, providerBody, hostRangeProof) = effect else { return false }
        guard !revoked, owner.handle_epoch == handleEpoch, !cancelled.contains(owner),
              entries[requestID] == nil else { return false }
        // 独立 L3 gate 与宿主能力 admission 同时通过才提交；两者任一缺失 → fail-closed。
        guard gate.l3Admissible(platformAllowsL3: platformAllowsL3()),
              hostReadback != nil, provider != nil,
              owner.identity.request_id == requestID, deadline > clock() else { return false }
        guard let decoded = try? AIL3WireCodec.decodeProviderRequest(providerBody,
                                                                     requestID: requestID,
                                                                     deadline: deadline, mode: mode),
              decoded.providerScope == CloudL2Gatekeeper.byokL3Scope else { return false }
        guard let provider else { return false }
        let s = owner.identity
        if s.generation > generation {
            invalidate()
            generation = s.generation
            cancelled.removeAll()
        }
        let token = UUID()
        let task = Task { [weak self] in
            do {
                let raw = try await provider.run(decoded)
                guard let self, let entry = self.entries[requestID], entry.token == token else { return }
                guard !Task.isCancelled, !self.revoked,
                      self.generation == s.generation, deadline > self.clock() else {
                    self.cancelEntry(requestID)
                    self.failed(owner)
                    return
                }
                // 宿主只读回读 proof：nil → fail-closed，绝不伪造 HostRangeProof。
                guard let proof = self.hostReadback?(decoded, hostRangeProof) else {
                    self.cancelEntry(requestID)
                    self.failed(owner)
                    return
                }
                let body = try AIL3WireCodec.encodeProviderResponse(raw)
                let delivery = AIL3ResultDelivery(owner: owner, requestID: requestID,
                                                  providerBody: body,
                                                  hostRangeProof: proof.bytes,
                                                  atomicReady: proof.atomicReady)
                entry.timeout.cancel()
                self.deliver(delivery)
                if self.entries[requestID]?.token == token { self.entries[requestID] = nil }
            } catch {
                guard let self, self.entries[requestID]?.token == token else { return }
                self.cancelEntry(requestID)
                self.failed(owner)
            }
        }
        let delay = deadline - clockClamped(to: deadline)
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, self.entries[requestID]?.token == token else { return }
            self.cancelEntry(requestID)
            self.failed(owner)
        }
        entries[requestID] = Entry(token: token, owner: owner, request: decoded,
                                   provider: provider, task: task, timeout: timeout)
        return true
    }

    public func cancel(requestID: UInt64, owner: AIRequestStamp) {
        guard owner.handle_epoch == handleEpoch else { return }
        cancelled.insert(owner)
        guard entries[requestID]?.owner == owner else { return }
        cancelEntry(requestID)
    }

    public func invalidate() {
        for id in Array(entries.keys) { cancelEntry(id) }
    }

    public func revoke() {
        revoked = true
        invalidate()
    }

    private func clockClamped(to deadline: UInt64) -> UInt64 { min(clock(), deadline) }

    private func cancelEntry(_ id: UInt64) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        cancelled.insert(entry.owner)
        entry.task.cancel()
        entry.timeout.cancel()
        Task { await entry.provider.cancel(requestID: entry.request.requestID) }
    }
}
