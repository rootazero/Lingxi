import AIHostBridge
import Foundation

/// Cloud request lifecycle only; never routes through Rank/TrackBC adapters.
/// Registration and revocation are synchronous on MainActor, before async provider work.
@MainActor
public final class AIL2ProviderDispatcher {
    public typealias Clock = @MainActor () -> UInt64
    private struct Entry {
        let token: UUID
        let owner: AIRequestStamp
        let request: AIL2Request
        let provider: any AIL2LanguageModelProvider
        let task: Task<Void, Never>
        let timeout: Task<Void, Never>
    }

    private let handleEpoch: UInt64
    private let local: (any AIL2LanguageModelProvider)?
    private let cloud: (any AIL2LanguageModelProvider)?
    private let clock: Clock
    private let deliver: @MainActor (AIL2ResultDelivery) -> Void
    private let failed: @MainActor (AIRequestStamp) -> Void
    private var entries: [UInt64: Entry] = [:]
    private var generation: UInt64 = 0
    private var revoked = false
    private var cancelled: Set<AIRequestStamp> = []

    public init(handleEpoch: UInt64, local: (any AIL2LanguageModelProvider)? = nil,
                cloud: (any AIL2LanguageModelProvider)? = nil, clock: @escaping Clock,
                deliver: @escaping @MainActor (AIL2ResultDelivery) -> Void,
                failed: @escaping @MainActor (AIRequestStamp) -> Void = { _ in }) {
        self.handleEpoch = handleEpoch
        self.local = local
        self.cloud = cloud
        self.clock = clock
        self.deliver = deliver
        self.failed = failed
    }

    public func submit(_ request: AIL2Request, owner: AIRequestStamp) {
        let s = request.stamp
        let id = owner.identity
        guard !revoked, owner.handle_epoch == handleEpoch, !cancelled.contains(owner),
              s.request_id != 0, request.request_id == s.request_id,
              request.generation == s.generation, s.generation >= generation,
              id.request_id == s.request_id,
              id.session_id == s.session_id, id.activation_token == s.activation_id,
              request.deadline_ms > clock(), entries[s.request_id] == nil else { return }
        if s.generation > generation {
            invalidate()
            generation = s.generation
            cancelled.removeAll()
        }
        guard let provider = request.privacy == .cloud ? cloud : local else { failed(owner); return }
        let token = UUID()
        let task = Task { [weak self] in
            do {
                let raw = try await provider.run(request)
                guard let self, let entry = self.entries[s.request_id], entry.token == token else { return }
                guard !Task.isCancelled, !self.revoked,
                      self.generation == s.generation, raw.stamp == s,
                      request.deadline_ms > self.clock() else {
                    self.cancelEntry(s.request_id)
                    self.failed(owner)
                    return
                }
                // Only this bounded encoder can construct a typed delivery.
                let delivery = try AIL2WireResultEncoder.delivery(raw, owner: owner)
                entry.timeout.cancel()
                self.deliver(delivery)
                // Keep the original provider registered during the synchronous host gate.
                // A coordinator-side stale/foreign rejection can still cancel that provider.
                if self.entries[s.request_id]?.token == token { self.entries[s.request_id] = nil }
            } catch {
                guard let self, self.entries[s.request_id]?.token == token else { return }
                self.cancelEntry(s.request_id)
                self.failed(owner)
            }
        }
        let delay = request.deadline_ms - clockClamped(to: request.deadline_ms)
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, self.entries[s.request_id]?.token == token else { return }
            self.cancelEntry(s.request_id)
            self.failed(owner)
        }
        entries[s.request_id] = Entry(token: token, owner: owner, request: request,
                                      provider: provider, task: task, timeout: timeout)
    }

    public func cancel(_ owner: AIRequestStamp) {
        guard owner.handle_epoch == handleEpoch else { return }
        cancelled.insert(owner)
        guard entries[owner.identity.request_id]?.owner == owner else { return }
        cancelEntry(owner.identity.request_id)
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
        // Always address the original provider, not the current policy/router selection.
        Task { await entry.provider.cancel(request_id: entry.request.request_id) }
    }
}
