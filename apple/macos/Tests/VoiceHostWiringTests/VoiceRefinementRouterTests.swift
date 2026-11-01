import CloudAI
import Foundation
import HostSupport
import LingxiVoiceHost
import Testing
@testable import InputController

@Suite
struct VoiceRefinementRouterTests {
    @Test
    @MainActor
    func routeTimeoutTracksLocalAndCloudSnapshots() {
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: FakeCloudTransport())

        router.update(state: .init(
            voiceEnabled: true,
            refinementEnabled: true,
            aiEnabled: false,
            provider: .local,
            configurationRevision: 1,
            secureInputEnabled: false,
            target: VoiceTargetToken(),
            cloudEndpoint: "https://api.deepseek.com/v1",
            cloudModel: "deepseek-chat"
        ))
        #expect(router.timeout == .milliseconds(750))

        router.update(state: .init(
            voiceEnabled: true,
            refinementEnabled: true,
            aiEnabled: true,
            provider: .cloud,
            configurationRevision: 2,
            secureInputEnabled: false,
            target: VoiceTargetToken(),
            cloudEndpoint: "https://api.deepseek.com/v1",
            cloudModel: "deepseek-chat"
        ))
        #expect(router.timeout == .seconds(8))
    }

    @Test
    @MainActor
    func disabledCloudGatesDoNotStartTransport() async {
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: transport)
        let target = VoiceTargetToken()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        router.update(state: .cloud(target: target, aiEnabled: false))
        let requestID = UUID()
        router.begin(requestID: requestID, take: take, target: target)

        await #expect(throws: VoiceRefinementError.requestInvalidated) {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        #expect(transport.startCount == 0)

        router.update(state: .cloud(target: target, aiEnabled: true, secureInputEnabled: true))
        router.begin(requestID: requestID, take: take, target: target)
        await #expect(throws: VoiceRefinementError.requestInvalidated) {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        #expect(transport.startCount == 0)
    }

    @Test
    @MainActor
    func missingKeyFailsBeforeCompletionAndDoesNotSend() async {
        let transport = FakeCloudTransport(startError: CloudRewriteStartFailure.missingAPIKey)
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: transport)
        let target = VoiceTargetToken()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let requestID = UUID()
        router.update(state: .cloud(target: target))
        router.begin(requestID: requestID, take: take, target: target)

        await #expect(throws: CloudRewriteStartFailure.missingAPIKey) {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        #expect(transport.startCount == 1)
        #expect(transport.lastTranscript == "你好")
    }

    @Test
    @MainActor
    func onlyTranscriptIsSentAndLateCompletionResumesOnce() async throws {
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: transport)
        let target = VoiceTargetToken()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let requestID = UUID()
        router.update(state: .cloud(target: target))
        router.begin(requestID: requestID, take: take, target: target)

        let result = Task {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        while transport.startCount == 0 { await Task.yield() }
        #expect(transport.lastTranscript == "你好")
        transport.complete(.success("你好。"))
        transport.complete(.success("不应使用"))

        #expect(try await result.value == "你好。")
        #expect(transport.completionCount == 2)
    }

    @Test
    @MainActor
    func cancellationCancelsCloudTaskAndResumesOnce() async {
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: transport)
        let target = VoiceTargetToken()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let requestID = UUID()
        router.update(state: .cloud(target: target))
        router.begin(requestID: requestID, take: take, target: target)

        let result = Task {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        while transport.startCount == 0 { await Task.yield() }
        result.cancel()
        transport.complete(.success("迟到结果"))

        await #expect(throws: CancellationError.self) { try await result.value }
        #expect(transport.task?.cancelled == true)
    }

    @Test
    @MainActor
    func secureInputChangeInvalidatesActiveRequest() async {
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: transport)
        let target = VoiceTargetToken()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let requestID = UUID()
        router.update(state: .cloud(target: target))
        router.begin(requestID: requestID, take: take, target: target)

        let result = Task {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        while transport.startCount == 0 { await Task.yield() }
        router.update(state: .cloud(target: target, secureInputEnabled: true))

        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await result.value }
        #expect(transport.task?.cancelled == true)
    }
    @Test
    @MainActor
    func configurationAndTargetChangesInvalidateActiveRequest() async {
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: transport)
        let target = VoiceTargetToken()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let requestID = UUID()
        router.update(state: .cloud(target: target))
        router.begin(requestID: requestID, take: take, target: target)

        let result = Task {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        while transport.startCount == 0 { await Task.yield() }
        router.update(state: .cloud(target: VoiceTargetToken(), configurationRevision: 2))

        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await result.value }
        #expect(transport.task?.cancelled == true)
    }

}

private struct StubRefiner: VoiceRefining {
    let timeout: Duration = .milliseconds(750)

    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        text
    }
}

@MainActor
private final class FakeCloudTransport: VoiceCloudTransport {
    let startError: Error?
    var startCount = 0
    var completionCount = 0
    var lastTranscript: String?
    var task: FakeCloudTask?
    private var completion: (@Sendable (Result<String, CloudAIServiceError>) -> Void)?

    init(startError: Error? = nil) {
        self.startError = startError
    }

    func start(
        system: String,
        redacted: String,
        gate: () -> Bool,
        completion: @escaping @Sendable (Result<String, CloudAIServiceError>) -> Void
    ) throws -> any VoiceCloudTask {
        startCount += 1
        lastTranscript = redacted
        guard gate() else { throw CloudRewriteStartFailure.gateClosed }
        if let startError { throw startError }
        let task = FakeCloudTask()
        self.task = task
        self.completion = completion
        return task
    }

    func complete(_ result: Result<String, CloudAIServiceError>) {
        completionCount += 1
        completion?(result)
    }
}

@MainActor
private final class FakeCloudTask: VoiceCloudTask {
    private(set) var cancelled = false

    func cancel() {
        cancelled = true
    }
}
