import Foundation
import LingxiVoiceHost
import Testing
@testable import LingxiVoiceIMK

@Suite
@MainActor
struct IMKVoiceTextOutputTests {
    @Test func testVoidInsertionIsAcceptedWithoutVisibilityClaim() async {
        let target = VoiceTargetToken()
        let targetSource = FakeTarget(target: target, secureInput: false)
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: targetSource
        )
        let client = FakeOutputClient()
        let output = IMKVoiceTextOutput(client: client, environment: environment)
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) == .started(target))

        let result = await output.publish(
            "hello",
            context: VoiceOutputContext(take: take, target: target)
        )

        #expect(result == .accepted)
        #expect(client.inserted == ["hello"])
    }

    @Test func testAmbiguousInsertionIsNotRetried() async {
        let target = VoiceTargetToken()
        let targetSource = FakeTarget(target: target, secureInput: false)
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: targetSource
        )
        let client = FakeOutputClient()
        let output = IMKVoiceTextOutput(client: client, environment: environment)
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) == .started(target))
        let context = VoiceOutputContext(take: take, target: target)

        #expect(await output.publish("hello", context: context) == .accepted)
        #expect(await output.publish("hello", context: context) == .failed(reason: "already_attempted"))
        #expect(client.inserted == ["hello"])
    }

    @Test func testOutputMapsEnvironmentFailures() async {
        let target = VoiceTargetToken()
        let targetSource = FakeTarget(target: target, secureInput: false)
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: targetSource
        )
        let client = FakeOutputClient()
        let output = IMKVoiceTextOutput(client: client, environment: environment)
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) == .started(target))
        let context = VoiceOutputContext(take: take, target: target)

        targetSource.target = VoiceTargetToken()

        #expect(await output.publish("hello", context: context) == .failed(reason: "target_changed"))
        #expect(client.inserted.isEmpty)
    }

    @Test func testAdapterDoesNotCallKeyboardPipeline() async {
        let target = VoiceTargetToken()
        let targetSource = FakeTarget(target: target, secureInput: false)
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: targetSource
        )
        let client = FakeOutputClient()
        let output = IMKVoiceTextOutput(client: client, environment: environment)
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) == .started(target))

        _ = await output.publish("voice", context: VoiceOutputContext(take: take, target: target))

        #expect(client.inserted == ["voice"])
        #expect(client.keyboardPipelineCalls == 0)
    }

    @Test func testUnavailableClientFailsWithoutInsertion() async {
        let target = VoiceTargetToken()
        let targetSource = FakeTarget(target: target, secureInput: false)
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: targetSource
        )
        let client = FakeOutputClient(available: false)
        let output = IMKVoiceTextOutput(client: client, environment: environment)
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) == .started(target))

        let result = await output.publish(
            "hello",
            context: VoiceOutputContext(take: take, target: target)
        )

        #expect(result == .failed(reason: "client_unavailable"))
        #expect(client.inserted.isEmpty)
    }
}

@MainActor
private final class FakeOutputClient: IMKVoiceTextClient {
    var available: Bool
    private(set) var inserted: [String] = []
    private(set) var keyboardPipelineCalls = 0

    init(available: Bool = true) {
        self.available = available
    }

    var isAvailable: Bool { available }

    func insertText(_ text: String) {
        inserted.append(text)
    }
}
