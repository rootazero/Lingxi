import LingxiIOSLayout
import LingxiIOSShared
import Testing
import UIKit

@MainActor
struct KeyboardLiteralPolicyTests {
    @Test(arguments: [(IOSInputScheme.quanpin, "nihao"), (.xiaohe, "uurufa")])
    func literalAndLanguageSettlementUseRustRawNotDisplayedPinyin(_ sample: (IOSInputScheme, String)) throws {
        let host = UIKitProxyHost()
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host })
        try session.activate(configuration: testConfiguration(scheme: sample.0), nowMs: 0)
        for byte in sample.1.utf8 { try session.handle(.char(byte, nowMs: 1)) }
        try session.perform(.literal("A", settlement: .raw), nowMs: 2)
        #expect(host.textView.text == sample.1 + "A")
        #expect(!session.hasComposition && host.textView.markedTextRange == nil)
        try session.deactivate()
    }

    @Test("Configured punctuation and smart punctuation stay in the layout policy")
    func configuredPunctuationPolicy() {
        let halfwidth = KeyboardLiteralPolicySnapshot(
            chinesePunctuationMode: .halfwidth, englishPunctuationMode: .halfwidth,
            smartPunctuationEnabled: false
        )
        #expect(KeyboardInputState().literal(".", policy: halfwidth) == .literal(".", raw: false))

        let smart = KeyboardLiteralPolicySnapshot(
            rawKeys: ["."], asciiActive: true,
            chinesePunctuationMode: .fullwidth, englishPunctuationMode: .halfwidth,
            smartPunctuationEnabled: true
        )
        #expect(KeyboardInputState().literal(".", policy: smart) == .literal(".", raw: true))
    }

    @Test func chinesePunctuationCommitsRealHighlightedCandidateThenInsertsOnce() throws {
        let host = UIKitProxyHost()
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host })
        try session.activate(configuration: testConfiguration(), nowMs: 0)
        for byte in "nihao".utf8 { try session.handle(.char(byte, nowMs: 1)) }
        let first = try #require(session.frame?.candidates.first)
        #expect(first.text == "你好")
        try session.perform(.literal("，", settlement: .candidate), nowMs: 2)
        #expect(host.textView.text == "你好，")
        #expect(!session.hasComposition)
        try session.deactivate()
    }

    @Test func realPartialSelectionDoesNotAppendPunctuationOrLoop() throws {
        let host = UIKitProxyHost()
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host })
        try session.activate(configuration: testConfiguration(), nowMs: 0)
        for byte in "nihao".utf8 { try session.handle(.char(byte, nowMs: 1)) }
        let frame = try #require(session.frame)
        let partial = try #require(frame.candidates.first { $0.text == "你" && $0.keySpan < 5 })
        try session.handle(.moveSelection(delta: Int16(partial.absoluteIndex) - Int16(frame.highlight), nowMs: 2))
        #expect(throws: KeyboardSessionError.compositionNotSettled) {
            try session.perform(.literal("，", settlement: .candidate), nowMs: 3)
        }
        #expect(session.hasComposition)
        #expect(session.frame?.preedit.contains { $0.kind == .committed && $0.text == "你" } == true)
        #expect(!host.textView.text.contains("，"))
        try session.perform(.settleRaw, nowMs: 4)
        #expect(host.textView.text == "你hao")
        try session.deactivate()
    }

    @Test(arguments: ["https://www.google.com", "www.example.com", "user@example.com", "1,234,567.80",
                       "192.168.1.1", "2001:db8::1", "2026-10-20", "12:30:45", "/usr/local", "3.14"])
    func explicitStructuresRemainASCIIThroughActualSession(_ text: String) throws {
        let host = UIKitProxyHost()
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host })
        try session.activate(configuration: testConfiguration(), nowMs: 0)
        for character in text {
            let value = String(character)
            let asciiLetter = value.utf8.allSatisfy { (97...122).contains($0) }
            if asciiLetter && !session.literalPolicy.asciiActive {
                try session.handle(.char(value.utf8.first!, nowMs: 1))
            } else {
                let action = KeyboardInputState().literal(value, policy: session.literalPolicy)
                guard case .literal(let glyph, let raw) = action else { Issue.record("Missing literal action"); return }
                try session.perform(.literal(glyph, settlement: raw ? .raw : .candidate), nowMs: 1)
            }
        }
        #expect(host.textView.text == text)
        #expect(!session.hasComposition)
        try session.handle(.space(nowMs: 2))
        #expect(!session.literalPolicy.asciiActive)
        try session.deactivate()
    }

    @Test(arguments: ["Apple", "nihao", "a"])
    func ordinaryBrandsAndPinyinDoNotPermanentlySwitchToASCII(_ text: String) {
        var policy = KeyboardLiteralPolicy()
        policy.record(text)
        #expect(!policy.snapshot.asciiActive)
        #expect(!policy.snapshot.rawKeys.contains(","))
    }

    @Test(arguments: ["-3.14", "(1)", "\"word\"", "'word'", "[2001:db8::1]", "C:\\Windows"])
    func explicitWidthPreservesChosenGlyphs(_ text: String) throws {
        let host = UIKitProxyHost()
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host })
        try session.activate(configuration: testConfiguration(), nowMs: 0)
        for character in text {
            let action = KeyboardInputState(width: .half).literal(String(character), policy: session.literalPolicy)
            if case .literal(let value, let raw) = action {
                try session.perform(.literal(value, settlement: raw ? .raw : .candidate), nowMs: 1)
            }
        }
        #expect(host.textView.text == text)
        try session.deactivate()
    }

    @Test func ordinaryPunctuationMustNotSeedTemporaryASCIIFromAChineseComposition() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        try session.perform(.literal("1", settlement: .raw), nowMs: 1)
        try session.perform(.literal(".", settlement: .candidate), nowMs: 2)
        #expect(session.literalPolicy.asciiActive) // Explicit halfwidth numeric decimal.
        try session.handle(.space(nowMs: 3))
        try session.perform(.literal("Apple", settlement: .raw), nowMs: 4)
        try session.perform(.literal("，", settlement: .candidate), nowMs: 5)
        #expect(!session.literalPolicy.asciiActive)
        #expect(host.textView.text == "1. Apple，")
        try session.deactivate()
    }

    @Test func fullwidthWinsAndContextDeleteAndSessionChangesClearOwnEvidence() throws {
        let host = UIKitProxyHost()
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host })
        try session.activate(configuration: testConfiguration(), nowMs: 0)
        try session.perform(.literal("192.168", settlement: .raw), nowMs: 1)
        #expect(session.literalPolicy.asciiActive)
        #expect(KeyboardInputState(width: .full).literal(".", policy: session.literalPolicy) == .literal("。", raw: false))
        try session.handle(.backspace(nowMs: 2))
        #expect(!session.literalPolicy.asciiActive)
        try session.perform(.literal("https://", settlement: .raw), nowMs: 3)
        host.replaceDocument("新文档")
        try session.contextDidChange(nowMs: 4)
        #expect(!session.literalPolicy.asciiActive)
        #expect(host.textView.text == "新文档")
        try session.deactivate()
        #expect(throws: KeyboardSessionError.inactive) { try session.perform(.settleRaw, nowMs: 5) }
    }

    @Test func trackerOverflowIsBoundedAndTabDoesNotDestroyComposition() throws {
        var policy = KeyboardLiteralPolicy()
        policy.record(String(repeating: "a", count: 129))
        #expect(!policy.snapshot.asciiActive && policy.snapshot.rawKeys.isEmpty)
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "'"), testFrame(2)]
        let session = try scriptedSession(host, engine)
        try session.perform(.tab(reverse: false), nowMs: 1)
        #expect(host.textView.text == "\t")
        try session.handle(.char(39, nowMs: 2))
        #expect(throws: KeyboardSessionError.noCandidates) { try session.perform(.tab(reverse: false), nowMs: 3) }
        #expect(session.hasComposition)
        #expect(engine.events.count == 2)
        try session.deactivate()
    }
}
