import LingxiIOSLayout
import LingxiIOSShared
import Testing

struct AuxiliaryKeyboardTests {
    @Test func rawEngineKeysTakePriorityOverFullwidthPunctuation() {
        let state = KeyboardInputState(width: .full)
        #expect(state.literal(";", policy: .init(engineKeys: [";"])) == .input(";"))
        #expect(state.literal("/", policy: .init(engineKeys: ["/"])) == .input("/"))
        #expect(state.literal(";", policy: .init()) == .literal("；", raw: false))
    }

    @Test func alphabetAuxiliaryControlRequiresAnAvailableTableAndCoreAdmission() throws {
        let original = layoutFrame(preedit: [.init(text: "xing", kind: .pending)])
        let frame = original.withAuxiliary(.init(enabled: true, available: true, trigger: ";"), annotations: [])
        let enabled = KeyboardLayout.make(traits: layoutTraits(), frame: frame, literalPolicy: .init(engineKeys: [";"]))
        let button = try #require(enabled.rows.flatMap { $0 }.first { $0.label == "辅" })
        #expect(button.action == .input(";"))
        #expect(button.isEnabled)
        let blocked = KeyboardLayout.make(traits: layoutTraits(), frame: frame)
        #expect(blocked.rows.flatMap { $0 }.first { $0.label == "辅" }?.isEnabled == false)
        let missing = original.withAuxiliary(.init(enabled: true, available: false), annotations: [])
        #expect(!KeyboardLayout.make(traits: layoutTraits(), frame: missing).rows.flatMap { $0 }.contains { $0.label == "辅" })
        #expect(enabled.rows.count == blocked.rows.count)
        #expect(enabled.usableBounds == blocked.usableBounds)
    }

    @Test func annotationPresentationRetainsTheOriginalTapIdentity() {
        let candidate = IOSCandidate(text: "星河", keySpan: 6, kind: .word, source: .owned, flags: 0,
            identity: .init(sessionID: 3, generation: 9, absoluteIndex: 4), auxiliaryCode: "ns")
        let item = IOSCandidatePresentation(candidate)
        #expect(item.text == "星河 [ns]")
        #expect(item.target == .l1(candidate.identity))
        #expect(candidate.text == "星河")
    }
}
