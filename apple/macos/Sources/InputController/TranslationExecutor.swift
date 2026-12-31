import Foundation
import RustHostBridge
import TranslationContracts

/// Executes the existing Rust scheduler's effects. Deadlines and request validity stay in Rust.
@MainActor
final class TranslationExecutor {
    typealias Run = @Sendable (TranslationRequest, @escaping @Sendable (TranslationProviderPhase) async -> Void) async throws -> TranslationResult
    private struct Identity: Hashable {
        let requestID: UInt64
        let generation: UInt64
    }
    private let run: Run
    private let send: @MainActor (UtilityCommand) -> Void
    private var requests: [Identity: Task<Void, Never>] = [:]
    private var wake: Task<Void, Never>?

    init(run: @escaping Run, send: @escaping @MainActor (UtilityCommand) -> Void) {
        self.run = run; self.send = send
    }

    func consume(_ effects: [TranslationEffect]) {
        for effect in effects {
            switch effect {
            case .wake(let generation, let deadline):
                wake?.cancel()
                wake = Task { [weak self] in
                    let now = DispatchTime.now().uptimeNanoseconds / 1_000_000
                    if deadline > now {
                        do { try await Task.sleep(for: .milliseconds(deadline - now)) }
                        catch { return }
                    }
                    guard !Task.isCancelled else { return }
                    self?.send(.translationWake(generation))
                }
            case .cancel(let id, let generation):
                requests.removeValue(forKey: .init(requestID: id, generation: generation))?.cancel()
            case .request(let request):
                let identity = Identity(requestID: request.requestID, generation: request.generation)
                guard requests[identity] == nil else { continue }
                requests[identity] = Task { [weak self, run] in
                    do {
                        let result = try await run(request) { [weak self] phase in
                            await self?.deliverPhase(phase)
                        }
                        guard !Task.isCancelled else { return }
                        self?.send(.translationResult(result))
                    } catch {
                        if !Task.isCancelled { self?.send(.translationResult(.init(request: request, text: ""))) }
                    }
                    self?.requests.removeValue(forKey: identity)
                }
            }
        }
    }

    func drain() async {
        await wake?.value
        for request in requests.values { await request.value }
    }

    func cancelAll() {
        wake?.cancel(); wake = nil
        requests.values.forEach { $0.cancel() }
        requests.removeAll()
    }

    private func deliverPhase(_ phase: TranslationProviderPhase) {
        guard requests[.init(requestID: phase.requestID, generation: phase.generation)] != nil else { return }
        send(.translationPhase(phase))
    }
}
