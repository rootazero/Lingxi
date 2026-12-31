import AIHostBridge
import Foundation
import os

/// L2 request lifecycle only; never routes through Rank/TrackBC adapters.
/// Registration and revocation are synchronous on MainActor, before async provider work.
@MainActor
public final class AIL2ProviderDispatcher {
    private static let log = OSLog(subsystem: "com.lingxi.inputmethod", category: "L2Dispatch")
    public typealias Clock = @MainActor () -> UInt64
    public enum DeliveryState { case staged, finished }

    private enum Target {
        case provider(any AIL2LanguageModelProvider)
        case scorer(any AILocalContextScoring)
        /// 本地通路：解码与上下文评分共用同一请求身份，先投递解码结果，再投递评分结果。
        case local(decoder: any AILocalPinyinDecoding, scorer: (any AILocalContextScoring)?)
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
    private let localDecoder: (any AILocalPinyinDecoding)?
    private let clock: Clock
    private let deliverToHost: @MainActor (AIL2ResultDelivery) -> DeliveryState
    private let failed: @MainActor (AIRequestStamp, Error?) -> Void
    private var entries: [UInt64: Entry] = [:]
    private var generation: UInt64 = 0
    private var revoked = false
    private var cancelled: Set<AIRequestStamp> = []

    public convenience init(handleEpoch: UInt64, local: (any AIL2LanguageModelProvider)? = nil,
                cloud: (any AIL2LanguageModelProvider)? = nil,
                localScorer: (any AILocalContextScoring)? = nil,
                localDecoder: (any AILocalPinyinDecoding)? = nil, clock: @escaping Clock,
                deliver: @escaping @MainActor (AIL2ResultDelivery) -> Void,
                failed: @escaping @MainActor (AIRequestStamp, Error?) -> Void = { _, _ in }) {
        self.init(handleEpoch: handleEpoch, local: local, cloud: cloud, localScorer: localScorer,
                  localDecoder: localDecoder, clock: clock, deliverToHost: { delivery in
                      deliver(delivery)
                      return .finished
                  }, failed: failed)
    }

    public init(handleEpoch: UInt64, local: (any AIL2LanguageModelProvider)? = nil,
                cloud: (any AIL2LanguageModelProvider)? = nil,
                localScorer: (any AILocalContextScoring)? = nil,
                localDecoder: (any AILocalPinyinDecoding)? = nil, clock: @escaping Clock,
                deliverToHost: @escaping @MainActor (AIL2ResultDelivery) -> DeliveryState,
                failed: @escaping @MainActor (AIRequestStamp, Error?) -> Void = { _, _ in }) {
        self.handleEpoch = handleEpoch
        self.local = local
        self.cloud = cloud
        self.localScorer = localScorer
        self.localDecoder = localDecoder
        self.clock = clock
        self.deliverToHost = deliverToHost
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
        if request.privacy == .local, let localDecoder, local == nil {
            target = .local(decoder: localDecoder, scorer: localScorer)
        } else if request.privacy == .local, let localScorer {
            target = .scorer(localScorer)
        } else if let provider = request.privacy == .cloud ? cloud : local {
            target = .provider(provider)
        } else { failed(owner, nil); return }
        let token = UUID()
        let task = Task { [weak self] in
            do {
                var deliveries: [AIL2ResultDelivery] = []
                switch target {
                case let .scorer(scorer):
                    deliveries = [try Self.localContextScoreDelivery(await scorer.score(request), owner: owner)]
                case let .local(decoder, scorer):
                    guard let remaining = self?.remainingTime(for: request) else { return }
                    deliveries = try await Self.localDeliveries(request, owner: owner, decoder: decoder,
                                                               scorer: scorer, remaining: remaining)
                case let .provider(provider):
                    deliveries = [try AIL2WireResultEncoder.delivery(await provider.run(request), owner: owner)]
                }
                guard let self, let entry = self.entries[s.request_id], entry.token == token else { return }
                guard !Task.isCancelled, !self.revoked,
                      self.generation == s.generation,
                      deliveries.allSatisfy({ $0.stamp == s }),
                      request.deadline_ms > self.clock() else {
                    self.cancelEntry(s.request_id)
                    self.failed(owner, nil)
                    return
                }
                entry.timeout.cancel()
                if let first = deliveries.first, self.deliverToHost(first) == .staged,
                   first.kind == AIL2WireTag.localPinyinDecode {
                    // Only the Rust response can tell us that a score is still pending.
                    guard self.entries[s.request_id]?.token == token, !Task.isCancelled else { return }
                    guard request.deadline_ms > self.clock() else {
                        self.cancelEntry(s.request_id)
                        self.failed(owner, nil)
                        return
                    }
                    let terminal = try deliveries.dropFirst().first ?? Self.emptyDelivery(request, owner: owner)
                    _ = self.deliverToHost(terminal)
                }
                // Keep the original provider registered during the synchronous host gate.
                // A coordinator-side stale/foreign rejection can still cancel that provider.
                if self.entries[s.request_id]?.token == token { self.entries[s.request_id] = nil }
            } catch {
                guard let self, self.entries[s.request_id]?.token == token else { return }
                self.cancelEntry(s.request_id)
                self.failed(owner, error)
            }
        }
        let delay = remainingTime(for: request)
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

    private enum LocalEvent {
        case completed(Result<AIL2ResultDelivery?, Error>)
        case cutoff
    }

    private func remainingTime(for request: AIL2Request) -> UInt64 {
        request.deadline_ms - min(clock(), request.deadline_ms)
    }

    private static func emptyDelivery(_ request: AIL2Request, owner: AIRequestStamp) throws -> AIL2ResultDelivery {
        let empty = AIL2ProviderRawResult(stamp: request.stamp, words: [], associations: [])
        return try AIL2WireResultEncoder.delivery(empty, owner: owner)
    }

    private static func localDeliveries(_ request: AIL2Request, owner: AIRequestStamp,
                                        decoder: any AILocalPinyinDecoding,
                                        scorer: (any AILocalContextScoring)?,
                                        remaining: UInt64) async throws -> [AIL2ResultDelivery] {
        // A native run can outlive cancellation. A task group would wait for that run
        // on scope exit, so only this stream's consumer owns the delivery gate.
        let (events, sink) = AsyncStream<LocalEvent>.makeStream()
        let decodeTask = Task {
            do {
                let decoded = try await decoder.decode(request)
                let delivery = decoded.candidates.isEmpty || decoded.request != request.stamp
                    ? nil : try AIL2ResultDelivery(localDecodeResult: decoded, owner: owner)
                sink.yield(.completed(.success(delivery)))
            } catch { sink.yield(.completed(.failure(error))) }
        }
        let scoreTask = Task {
            guard let scorer else { return }
            do {
                let score = try localContextScoreDelivery(await scorer.score(request), owner: owner)
                sink.yield(.completed(.success(score)))
            } catch { sink.yield(.completed(.failure(error))) }
        }
        // Reserve up to 50 ms for the host gates. If neither run has returned a
        // usable result, keep racing until the existing hard deadline.
        let cutoff = Task {
            let reserve = min(50, remaining / 10)
            do { try await Task.sleep(for: .milliseconds(remaining - reserve)) } catch { return }
            sink.yield(.cutoff)
        }
        defer {
            sink.finish()
            decodeTask.cancel()
            scoreTask.cancel()
            cutoff.cancel()
        }
        var outstanding = scorer == nil ? 1 : 2
        var pastCutoff = false
        var deliveries: [AIL2ResultDelivery] = []
        var failure: Error?
        for await event in events {
            try Task.checkCancellation()
            switch event {
            case .cutoff: pastCutoff = true
            case let .completed(result):
                outstanding -= 1
                do {
                    if let delivery = try result.get(), delivery.stamp == request.stamp {
                        if delivery.kind == AIL2WireTag.localPinyinDecode { deliveries.insert(delivery, at: 0) }
                        else { deliveries.append(delivery) }
                    }
                } catch { failure = error }
            }
            if outstanding == 0 || (pastCutoff && !deliveries.isEmpty) { break }
        }
        try Task.checkCancellation()
        if !deliveries.isEmpty { return deliveries }
        if let failure { throw failure }
        return [try emptyDelivery(request, owner: owner)]
    }

    private static func localContextScoreDelivery(_ scores: AILocalContextScores,
                                                   owner: AIRequestStamp) throws -> AIL2ResultDelivery {
        try AIL2ResultDelivery(localContextScores: scores, owner: owner)
    }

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
            case let .local(_, scorer):
                await scorer?.cancel(request_id: entry.request.request_id)
            }
        }
    }
}
