import CloudAI
import Foundation
import HostSupport
import LingxiVoiceHost
import Testing
@testable import InputController

private extension VoiceRefinementRouteState {
    static func cloud(
        target: VoiceTargetToken,
        aiEnabled: Bool = true,
        secureInputEnabled: Bool = false,
        configurationRevision: UInt64 = 1
    ) -> Self {
        Self(
            voiceEnabled: true,
            refinementEnabled: true,
            aiEnabled: aiEnabled,
            provider: .cloud,
            configurationRevision: configurationRevision,
            secureInputEnabled: secureInputEnabled,
            target: target,
            voiceConsent: .init(origin: "https://api.deepseek.com", target: "https://api.deepseek.com/v1/chat/completions",
                                policyRevision: 1, granted: true), savedGate: { true }
        )
    }
}

@Suite
struct VoiceRefinementRouterTests {
    @Test @MainActor
    func disabledAIDoesNotRunLocalRefinement() async {
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: FakeCloudTransport())
        let target = VoiceTargetToken()
        let id = UUID()
        router.update(state: .init(voiceEnabled: true, refinementEnabled: true, aiEnabled: false,
            provider: .local, configurationRevision: 1, secureInputEnabled: false, target: target))
        router.begin(requestID: id, take: .init(sessionID: UUID(), takeID: UUID(), generation: 1), target: target)
        #expect(!router.canUseResult(requestID: id))
    }

    @Test @MainActor
    func recognitionModeGatesRefinementAtDispatch() async throws {
        let receiver = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: receiver)
        let target = VoiceTargetToken()
        for mode in [VoiceRecognitionMode.system, .localModel, .cloud] {
            for enabled in [true, false] {
                let id = UUID()
                router.update(state: .init(voiceEnabled: true, refinementEnabled: enabled,
                    aiEnabled: true, provider: .local, configurationRevision: 1, secureInputEnabled: false,
                    target: target, recognitionMode: mode))
                router.begin(requestID: id, take: .init(sessionID: UUID(), takeID: UUID(), generation: 1), target: target)
                let result = try? await router.refine(text: "Hello", locale: Locale(identifier: "en-US"), requestID: id)
                #expect(result == (enabled && mode != .cloud ? "Hello" : nil))
            }
        }
        #expect(receiver.startCount == 0)
    }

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
    func replacedSameRequestAttemptIgnoresLateCompletion() async throws {
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: transport)
        let target = VoiceTargetToken()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let requestID = UUID()
        router.update(state: .cloud(target: target))
        router.begin(requestID: requestID, take: take, target: target)

        let first = Task {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        while transport.startCount == 0 { await Task.yield() }

        router.begin(requestID: requestID, take: take, target: target)
        let second = Task {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        while transport.startCount < 2 { await Task.yield() }

        transport.complete(.success("你好。"), at: 0)
        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await first.value }
        #expect(transport.tasks[1].cancelled == false)

        transport.complete(.success("你好，世界。"), at: 1)
        #expect(try await second.value == "你好，世界。")
    }

    @Test
    @MainActor
    func duplicateRequestAttemptReplacesPreviousAttempt() async throws {
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: transport)
        let target = VoiceTargetToken()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let requestID = UUID()
        router.update(state: .cloud(target: target))
        router.begin(requestID: requestID, take: take, target: target)

        let first = Task {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        while transport.startCount == 0 { await Task.yield() }

        let second = Task {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        while transport.startCount < 2 { await Task.yield() }

        #expect(transport.tasks[0].cancelled == true)
        #expect(transport.tasks[1].cancelled == false)
        await #expect(throws: VoiceRefinementError.requestInvalidated) {
            try await value(of: first)
        }

        transport.complete(.success("你好，世界。"), at: 1)
        #expect(try await second.value == "你好，世界。")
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

    @Test
    @MainActor
    func clearingCloudTransportDoesNotReusePreviousConfiguration() async {
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: StubRefiner(), cloudTransport: transport)
        let target = VoiceTargetToken()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let requestID = UUID()
        router.update(state: .cloud(target: target))
        router.replaceCloudTransport(nil)
        router.begin(requestID: requestID, take: take, target: target)

        await #expect(throws: VoiceRefinementError.requestInvalidated) {
            try await router.refine(text: "你好", locale: Locale(identifier: "zh-CN"), requestID: requestID)
        }
        #expect(transport.startCount == 0)
    }
}

private enum TestTimeout: Error {
    case elapsed
}

private final class OnceResolver<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resolve(_ result: Result<T, Error>) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}

private func value<T: Sendable>(of task: Task<T, Error>, within duration: Duration = .seconds(1)) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        let resolver = OnceResolver(continuation)
        Task {
            do {
                resolver.resolve(.success(try await task.value))
            } catch {
                resolver.resolve(.failure(error))
            }
        }
        Task {
            do { try await Task.sleep(for: duration) } catch { return }
            resolver.resolve(.failure(TestTimeout.elapsed))
        }
    }
}

private struct StubRefiner: VoiceRefining {
    let timeout: Duration = .milliseconds(750)

    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        text
    }
}

@MainActor
final class FakeCloudTransport: VoiceCloudTransport {
    let startError: Error?
    var startCount = 0
    var completionCount = 0
    var lastTranscript: String?
    var tasks: [FakeCloudTask] = []
    private var completions: [@Sendable (Result<String, CloudAIServiceError>) -> Void] = []

    var task: FakeCloudTask? { tasks.last }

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
        tasks.append(task)
        completions.append(completion)
        return task
    }

    func complete(_ result: Result<String, CloudAIServiceError>, at index: Int = 0) {
        completionCount += 1
        completions[index](result)
    }
}

@MainActor
final class FakeCloudTask: VoiceCloudTask {
    private(set) var cancelled = false

    func cancel() {
        cancelled = true
    }
}
