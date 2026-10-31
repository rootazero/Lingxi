import AppKit
import Foundation
import InputMethodKit
import LingxiVoiceHost
import Testing
@testable import LingxiVoiceIMK

@Suite
@MainActor
struct IMKVoiceTextOutputTests {
    @Test func testIMKTextInputVoiceClientUsesUnknownReplacementRange() {
        let textInput = RecordingIMKTextInput()
        let client = IMKTextInputVoiceClient(client: textInput)

        client.insertText("hello")

        #expect(client.isAvailable)
        #expect(textInput.insertedText == "hello")
        #expect(textInput.replacementRange == NSRange(location: NSNotFound, length: NSNotFound))
    }

    @Test func testConvenienceInitializerUsesRealIMKClientAdapter() async {
        let target = VoiceTargetToken()
        let targetSource = FakeTarget(target: target, secureInput: false)
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: targetSource
        )
        let textInput = RecordingIMKTextInput()
        let output = IMKVoiceTextOutput(client: textInput, environment: environment)
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) == .started(target))

        #expect(
            await output.publish(
                "hello",
                context: VoiceOutputContext(take: take, target: target)
            ) == .accepted
        )
        #expect(textInput.insertedText == "hello")
        #expect(textInput.replacementRange == NSRange(location: NSNotFound, length: NSNotFound))
    }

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

private final class RecordingIMKTextInput: NSObject, IMKTextInput {
    private(set) var insertedText: String?
    private(set) var replacementRange: NSRange?

    func insertText(_ string: Any!, replacementRange: NSRange) {
        insertedText = string as? String
        self.replacementRange = replacementRange
    }

    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { NSAttributedString() }
    func length() -> Int { 0 }

    func characterIndex(
        for point: NSPoint,
        tracking mappingMode: IMKLocationToOffsetMappingMode,
        inMarkedRange: UnsafeMutablePointer<ObjCBool>!
    ) -> Int { NSNotFound }

    func attributes(
        forCharacterIndex index: Int,
        lineHeightRectangle lineRect: NSRectPointer!
    ) -> [AnyHashable: Any]! { [:] }

    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.inputmethod.test" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "imk-test-client" }

    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! {
        actualRange?.pointee = range
        return ""
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer!) -> NSRect {
        actualRange?.pointee = range
        return .zero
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
