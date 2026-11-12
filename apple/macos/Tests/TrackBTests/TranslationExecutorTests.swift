import Foundation
import TranslationContracts
@testable import InputController
import XCTest

@MainActor
final class TranslationExecutorTests: XCTestCase {
    func testRustDeadlineAndCompleteIdentityAreReturned() async {
        let completed = expectation(description: "result")
        var commands: [String] = []
        let executor = TranslationExecutor(run: { request, phase in
            await phase(.init(requestID: request.requestID, generation: request.generation, phase: .ready))
            return .init(request: request, text: "可以")
        }, send: { command in
            switch command {
            case .translationWake(let generation): commands.append("wake:\(generation)")
            case .translationPhase(let phase): commands.append("phase:\(phase.requestID)")
            case .translationResult(let result):
                XCTAssertEqual(result.request.targetToken, 7)
                XCTAssertEqual(result.text, "可以")
                commands.append("result"); completed.fulfill()
            default: XCTFail("unexpected command")
            }
        })
        executor.consume([.wake(generation: 2, deadlineMs: 0)])
        await Task.yield()
        executor.consume([.request(request())])
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(commands, ["wake:2", "phase:3", "result"])
        executor.cancelAll()
    }

    func testCancellationDoesNotDeliverFailureOrResult() async {
        let started = expectation(description: "provider started")
        let canceled = expectation(description: "provider canceled")
        var delivered = false
        let executor = TranslationExecutor(run: { request, _ in
            started.fulfill()
            do { try await Task.sleep(for: .seconds(30)) }
            catch { canceled.fulfill(); throw error }
            return .init(request: request, text: "late")
        }, send: { _ in delivered = true })
        executor.consume([.request(request())])
        await fulfillment(of: [started], timeout: 2)
        executor.consume([.cancel(requestID: 3, generation: 2)])
        await fulfillment(of: [canceled], timeout: 2)
        XCTAssertFalse(delivered)
    }

    private func request() -> TranslationRequest {
        .init(requestID: 3, generation: 2, source: "can", sourceRevision: 1, targetToken: 7,
              targetLanguage: .zh, providerRevision: 1, providerKind: .local)
    }
}
