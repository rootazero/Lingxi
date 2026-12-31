import Foundation

@MainActor
final class VoiceEffectExecutor {
    private struct PendingRequest {
        let token: UUID
        let takeID: UUID
        let request: VoiceProviderRequest
        let lifecycle: (any VoiceRefinementLifecycle)?
        let refinement: Task<VoiceProviderStatus, Never>
        let timeout: Task<VoiceProviderStatus, Never>
    }

    private let clock: any VoiceClock
    private let refiner: (any VoiceRefining)?
    private var timerTask: Task<Void, Never>?
    private var timerGeneration: UInt64?
    private var requests: [UUID: PendingRequest] = [:]
    var pendingRequestCount: Int { requests.count }
    private var currentTakeID: UUID?

    var onTimer: ((UInt64) -> Void)?
    var onResult: ((VoiceProviderResult) -> Void)?

    init(clock: any VoiceClock, refiner: (any VoiceRefining)?, timeoutMilliseconds: UInt64 = 750) {
        self.clock = clock
        self.refiner = refiner
        _ = timeoutMilliseconds
    }

    func execute(_ effects: [VoiceEffect], take: VoiceTake, target: VoiceTargetToken = VoiceTargetToken()) {
        if currentTakeID != take.takeID {
            cancelAll()
        }
        currentTakeID = take.takeID
        for effect in effects {
            switch effect {
            case let .wakeAt(generation, deadline):
                timerTask?.cancel()
                timerGeneration = generation
                let delay = max(0, deadline > clock.nowMilliseconds ? deadline - clock.nowMilliseconds : 0)
                timerTask = Task { [weak self] in
                    await self?.clock.sleep(milliseconds: delay)
                    guard !Task.isCancelled else { return }
                    self?.fireTimer(generation)
                }
            case let .providerRequest(request):
                start(request, take: take, target: target)
            case let .cancelRequest(request):
                cancel(requestID: request.requestID, generation: request.generation)
            }
        }
    }

    func cancelTimer() {
        timerTask?.cancel()
        timerTask = nil
        timerGeneration = nil
    }

    func cancelAll() {
        cancelTimer()
        requests.values.forEach {
            $0.refinement.cancel()
            $0.timeout.cancel()
            $0.lifecycle?.cancel(requestID: $0.request.requestID)
        }
        requests.removeAll()
        currentTakeID = nil
    }

    private func fireTimer(_ generation: UInt64) {
        guard timerGeneration == generation else { return }
        onTimer?(generation)
    }

    private func start(_ request: VoiceProviderRequest, take: VoiceTake, target: VoiceTargetToken) {
        cancel(requestID: request.requestID, generation: request.generation)
        let token = UUID()
        guard let refiner, request.privacy != .localOnly || refiner.isLocalOnly else {
            let task = Task { VoiceProviderStatus.failed(errorCode: "refinement_unavailable") }
            requests[request.requestID] = PendingRequest(token: token, takeID: take.takeID, request: request, lifecycle: nil, refinement: task, timeout: task)
            Task { [weak self] in
                let status = await task.value
                self?.finish(request: request, take: take, token: token, status: status)
            }
            return
        }

        let lifecycle = refiner as? any VoiceRefinementLifecycle
        lifecycle?.begin(requestID: request.requestID, take: take, target: target)
        let refinement = Task { () -> VoiceProviderStatus in
            do {
                let value = try await refiner.refine(
                    text: request.text,
                    locale: Locale(identifier: request.localeIdentifier),
                    requestID: request.requestID
                )
                return .succeeded(text: value)
            } catch let error as VoiceRefinementError {
                return .failed(errorCode: error.rawValue)
            } catch {
                return .failed(errorCode: "refinement_failed")
            }
        }
        let timeout = Task { [clock, timeoutMilliseconds = milliseconds(for: refiner.timeout)] in
            await clock.sleep(milliseconds: timeoutMilliseconds)
            return VoiceProviderStatus.timedOut
        }
        requests[request.requestID] = PendingRequest(token: token, takeID: take.takeID, request: request, lifecycle: lifecycle, refinement: refinement, timeout: timeout)
        Task { [weak self] in
            let status = await refinement.value
            self?.finish(request: request, take: take, token: token, status: status)
        }
        Task { [weak self] in
            let status = await timeout.value
            self?.finish(request: request, take: take, token: token, status: status)
        }
    }

    private func milliseconds(for duration: Duration) -> UInt64 {
        let components = duration.components
        let seconds = max(components.seconds, 0)
        let attoseconds = max(components.attoseconds, 0)
        return UInt64(seconds) * 1_000 + UInt64(attoseconds / 1_000_000_000_000_000)
    }

    private func cancel(requestID: UUID, generation: UInt64) {
        guard let pending = requests[requestID], pending.request.generation == generation,
              let removed = requests.removeValue(forKey: requestID) else { return }
        removed.refinement.cancel()
        removed.timeout.cancel()
        removed.lifecycle?.cancel(requestID: requestID)
    }

    private func finish(
        request: VoiceProviderRequest,
        take: VoiceTake,
        token: UUID,
        status: VoiceProviderStatus
    ) {
        guard currentTakeID == take.takeID,
              let pending = requests.removeValue(forKey: request.requestID),
              pending.takeID == take.takeID,
              pending.request.generation == request.generation,
              pending.token == token else { return }
        pending.refinement.cancel()
        pending.timeout.cancel()
        var status = status
        if case .succeeded = status, pending.lifecycle?.canUseResult(requestID: request.requestID) == false {
            status = .failed(errorCode: "request_invalidated")
        }
        pending.lifecycle?.cancel(requestID: request.requestID)
        onResult?(VoiceProviderResult(take: take, requestID: request.requestID, status: status))
    }
}
