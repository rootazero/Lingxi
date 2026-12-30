import AIHostBridge
import Foundation
import os

/// Cloud request lifecycle only; never routes through Rank/TrackBC adapters.
/// Registration and revocation are synchronous on MainActor, before async provider work.
@MainActor
public final class AIL2ProviderDispatcher {
    private static let log = OSLog(subsystem: "com.lingxi.inputmethod", category: "L2Dispatch")
    public typealias Clock = @MainActor () -> UInt64
    private enum Target {
        case provider(any AIL2LanguageModelProvider)
        case scorer(any AILocalContextScoring)
    }

    private struct Entry {
        let token: UUID
        let owner: AIRequestStamp
        let request: AIL2Request
        let target: Target
        let task: Task<Void, Never>
        let timeout: Task<Void, Never>
    }

    private let handleEpoch: UInt64
    private let local: (any AIL2LanguageModelProvider)?
    private let cloud: (any AIL2LanguageModelProvider)?
    private let localScorer: (any AILocalContextScoring)?
    private let clock: Clock
    private let deliver: @MainActor (AIL2ResultDelivery) -> Void
    private let failed: @MainActor (AIRequestStamp, Error?) -> Void
    private var entries: [UInt64: Entry] = [:]
    private var generation: UInt64 = 0
    private var revoked = false
    private var cancelled: Set<AIRequestStamp> = []

    public init(handleEpoch: UInt64, local: (any AIL2LanguageModelProvider)? = nil,
                cloud: (any AIL2LanguageModelProvider)? = nil,
                localScorer: (any AILocalContextScoring)? = nil, clock: @escaping Clock,
                deliver: @escaping @MainActor (AIL2ResultDelivery) -> Void,
                failed: @escaping @MainActor (AIRequestStamp, Error?) -> Void = { _, _ in }) {
        self.handleEpoch = handleEpoch
        self.local = local
        self.cloud = cloud
        self.localScorer = localScorer
        self.clock = clock
        self.deliver = deliver
        self.failed = failed
    }

    public func submit(_ request: AIL2Request, owner: AIRequestStamp) {
        let s = request.stamp
        let id = owner.identity
        if revoked { os_log(.error, log: Self.log, "[L2Dispatch] REJECT revoked") }
        if owner.handle_epoch != handleEpoch {
            os_log(.error, log: Self.log, "[L2Dispatch] REJECT epoch owner=%{public}llu cur=%{public}llu",
                   owner.handle_epoch, handleEpoch)
        }
        if cancelled.contains(owner) { os_log(.error, log: Self.log, "[L2Dispatch] REJECT cancelled") }
        if s.request_id == 0 { os_log(.error, log: Self.log, "[L2Dispatch] REJECT request-id-zero") }
        if request.request_id != s.request_id {
            os_log(.error, log: Self.log, "[L2Dispatch] REJECT req-id-mismatch a=%{public}llu b=%{public}llu",
                   request.request_id, s.request_id)
        }
        if request.generation != s.generation {
            os_log(.error, log: Self.log, "[L2Dispatch] REJECT gen-mismatch a=%{public}llu b=%{public}llu",
                   request.generation, s.generation)
        }
        if s.generation < generation {
            os_log(.error, log: Self.log, "[L2Dispatch] REJECT gen-stale s=%{public}llu cur=%{public}llu",
                   s.generation, generation)
        }
        if id.request_id != s.request_id { os_log(.error, log: Self.log, "[L2Dispatch] REJECT id-req-mismatch") }
        if id.session_id != s.session_id || id.activation_token != s.activation_id {
            os_log(.error, log: Self.log, "[L2Dispatch] REJECT session-mismatch")
        }
        if entries[s.request_id] != nil { os_log(.error, log: Self.log, "[L2Dispatch] REJECT duplicate") }
        guard !revoked, owner.handle_epoch == handleEpoch, !cancelled.contains(owner),
              s.request_id != 0, request.request_id == s.request_id,
              request.generation == s.generation, s.generation >= generation,
              id.request_id == s.request_id,
              id.session_id == s.session_id, id.activation_token == s.activation_id,
              entries[s.request_id] == nil else { return }
        let now = clock()
        guard request.deadline_ms > now else {
            os_log(.error, log: Self.log, "[L2Dispatch] REJECT deadline deadline=%{public}llu now=%{public}llu",
                   request.deadline_ms, now)
            failed(owner, nil)
            return
        }
        os_log(.error, log: Self.log, "[L2Dispatch] ACCEPT request_id=%{public}llu privacy=%{public}@ provider=%{public}@",
               s.request_id, String(describing: request.privacy),
               request.privacy == .cloud ? "cloud" : "local")
        if s.generation > generation {
            invalidate()
            generation = s.generation
            cancelled.removeAll()
        } else {
            // A short-input follow-up can be scheduled before the first cloud
            // request returns. The coordinator and Rust host retain one pending
            // L2 identity, so keeping an older same-generation task in flight
            // guarantees that its valid response will be rejected as stale.
            // Supersede it before registering the replacement; requests from a
            // newer generation are already handled by the branch above.
            let superseded = entries.compactMap { requestID, entry in
                entry.request.generation == s.generation && requestID != s.request_id
                    ? requestID
                    : nil
            }
            for requestID in superseded { cancelEntry(requestID) }
            if !superseded.isEmpty {
                os_log(.info, log: Self.log,
                       "[L2Dispatch] superseded same-generation requests=%{public}d generation=%{public}llu",
                       superseded.count, s.generation)
            }
        }
        let target: Target
        if request.privacy == .local, let localScorer {
            target = .scorer(localScorer)
        } else if let provider = request.privacy == .cloud ? cloud : local {
            target = .provider(provider)
        } else { failed(owner, nil); return }
        let token = UUID()
        let task = Task { [weak self] in
            do {
                let delivery: AIL2ResultDelivery
                switch target {
                case let .scorer(scorer):
                    delivery = try Self.localContextScoreDelivery(await scorer.score(request), owner: owner)
                case let .provider(provider):
                    delivery = try AIL2WireResultEncoder.delivery(await provider.run(request), owner: owner)
                }
                guard let self, let entry = self.entries[s.request_id], entry.token == token else { return }
                guard !Task.isCancelled, !self.revoked,
                      self.generation == s.generation, delivery.stamp == s,
                      request.deadline_ms > self.clock() else {
                    self.cancelEntry(s.request_id)
                    self.failed(owner, nil)
                    return
                }
                entry.timeout.cancel()
                self.deliver(delivery)
                // Keep the original provider registered during the synchronous host gate.
                // A coordinator-side stale/foreign rejection can still cancel that provider.
                if self.entries[s.request_id]?.token == token { self.entries[s.request_id] = nil }
            } catch {
                guard let self, self.entries[s.request_id]?.token == token else { return }
                self.cancelEntry(s.request_id)
                self.failed(owner, error)
            }
        }
        let delay = request.deadline_ms - clockClamped(to: request.deadline_ms)
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, self.entries[s.request_id]?.token == token else { return }
            self.cancelEntry(s.request_id)
            self.failed(owner, nil)
        }
        entries[s.request_id] = Entry(token: token, owner: owner, request: request,
                                      target: target, task: task, timeout: timeout)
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

    private static func localContextScoreDelivery(_ scores: AILocalContextScores,
                                                   owner: AIRequestStamp) throws -> AIL2ResultDelivery {
        try AIL2ResultDelivery(localContextScores: scores, owner: owner)
    }

    private func clockClamped(to deadline: UInt64) -> UInt64 { min(clock(), deadline) }

    private func cancelEntry(_ id: UInt64) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        cancelled.insert(entry.owner)
        entry.task.cancel()
        entry.timeout.cancel()
        // Always address the original provider, not the current policy/router selection.
        Task {
            switch entry.target {
            case let .provider(provider): await provider.cancel(request_id: entry.request.request_id)
            case let .scorer(scorer): await scorer.cancel(request_id: entry.request.request_id)
            }
        }
    }
}
