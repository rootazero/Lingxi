import AppKit
import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// Real controller → C bridge → Engine, entirely local and explicitly headless.
@MainActor
final class ExpressionBoundaryTests: XCTestCase {
    func testAIWithoutCoordinatorRecallsIndependentVerifiedCharacters() throws {
        let h = try harness()
        try output("wo", "我", h)
        try output("ai", "爱", h)
        type("woai", h)
        XCTAssertEqual(h.panel.currentFrame?.candidates.filter { $0.kind == .personalExpression }.map(\.text), ["我爱"])
        XCTAssertNil(h.controller.trackB)
    }

    func testProductionBoundariesBreakShortChain() throws {
        for boundary in ["punctuation", "space", "enter", "delete", "caret", "focus", "raw", "failed", "expired", "config"] {
            let h = try harness()
            try output("wo", "我", h)
            switch boundary {
            case "punctuation": _ = h.controller.handle(key(",", 43), client: h.client)
            case "space": XCTAssertFalse(h.controller.handle(key(" ", 49), client: h.client))
            case "enter": XCTAssertFalse(h.controller.handle(key("\r", 36), client: h.client))
            case "delete": XCTAssertFalse(h.controller.handle(key("\u{7f}", 51), client: h.client))
            case "caret": XCTAssertFalse(h.controller.handle(key("\u{f702}", 123), client: h.client))
            case "focus": h.controller.deactivateServer(h.client)
            case "raw":
                type("x", h)
                XCTAssertTrue(h.controller.handle(key("\r", 36), client: h.client))
            case "failed":
                h.client.readable = false
                try output("hao", "好", h)
                h.client.readable = true
            case "expired": h.clock.now = 300_010
            case "config": h.controller.reloadConfigurationMirrorFromStore()
            default: XCTFail("unknown boundary")
            }
            if boundary == "focus" { h.controller.activateServer(h.client) }
            try output("ai", "爱", h)
            type("woai", h)
            XCTAssertFalse(h.panel.currentFrame?.candidates.contains { $0.kind == .personalExpression && $0.text == "我爱" } == true, boundary)
        }
    }

    func testSilentCaretDiscontinuityAndForeignClientCannotJoin() throws {
        for foreign in [false, true] {
            let h = try harness()
            try output("wo", "我", h)
            if foreign {
                let other = ExpressionClient()
                for byte in "ai" { _ = h.controller.handle(key(String(byte), 0), client: other) }
                _ = h.controller.handle(key(" ", 49), client: other)
            } else {
                h.client.caret = 0
                try output("ai", "爱", h)
            }
            type("woai", h)
            XCTAssertFalse(h.panel.currentFrame?.candidates.contains { $0.kind == .personalExpression && $0.text == "我爱" } == true)
        }
    }

    func testSecureCaptureDoesNotReadClient() {
        let client = ExpressionClient()
        XCTAssertNil(OwnCommitReceipt.capture(text: "我", client: client, secure: true))
        XCTAssertEqual(client.reads, 0)
    }

    private final class Clock { var now: UInt64 = 10 }
    private struct Harness {
        let controller: InputController
        let panel: CandidatePanelController
        let client: ExpressionClient
        let clock: Clock
    }
    private func harness() throws -> Harness {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-expression-boundary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let dict = dir.appendingPathComponent("dict.tsv")
        // Match engine::testkit::EXPRESSION_RECALL_TSV so static results do not already include 我爱.
        try "我\two\t100\n爱\tai\t100\n好\thao\t100\n我碍\two ai\t10000\n我艾\two ai\t10000\n我矮\two ai\t10000\n我唉\two ai\t10000\n".write(to: dict, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dict.path, learnDir: dir.path, pageSize: 8, scheme: HostConfig.schemeQuanpin)
        let backend = try RustFFIBackend(config: config, englishPath: dir.appendingPathComponent("absent-english.tsv").path,
                                         emojiPath: dir.appendingPathComponent("absent-emoji.tsv").path)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue, backend: backend)
        let store = LingxiConfigurationStore(fileURL: dir.appendingPathComponent("config.json"))
        try store.save(LingxiConfiguration())
        let panel = CandidatePanelController(presentation: .headless)
        let client = ExpressionClient()
        let controller = InputController(bridge: bridge, panel: panel, client: client, configStore: store)
        controller.replaceL2SettingsStore(L2SettingsStore(configStore: store))
        let clock = Clock()
        controller.expressionClock = { clock.now }
        return Harness(controller: controller, panel: panel, client: client, clock: clock)
    }
    private func type(_ keys: String, _ h: Harness) {
        for byte in keys { XCTAssertTrue(h.controller.handle(key(String(byte), 0), client: h.client)) }
    }
    private func output(_ keys: String, _ expected: String, _ h: Harness) throws {
        type(keys, h)
        XCTAssertTrue(h.controller.handle(key(" ", 49), client: h.client))
        XCTAssertEqual(h.client.inserted.last, expected)
        h.clock.now += 1
    }
    private func key(_ text: String, _ code: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }
}

private final class ExpressionClient: NSObject, IMKTextInput {
    var document = ""
    var caret = 0
    var marked = NSRange(location: NSNotFound, length: 0)
    var readable = true
    var reads = 0
    var inserted: [String] = []
    func insertText(_ string: Any!, replacementRange: NSRange) {
        guard let text = string as? String else { return }
        let range = marked.location == NSNotFound ? NSRange(location: caret, length: 0) : marked
        document = (document as NSString).replacingCharacters(in: range, with: text)
        caret = range.location + text.utf16.count
        marked = NSRange(location: NSNotFound, length: 0)
        inserted.append(text)
    }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        let range = marked.location == NSNotFound ? NSRange(location: caret, length: 0) : marked
        document = (document as NSString).replacingCharacters(in: range, with: text)
        caret = range.location + text.utf16.count
        marked = text.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: range.location, length: text.utf16.count)
    }
    func selectedRange() -> NSRange { NSRange(location: caret, length: 0) }
    func markedRange() -> NSRange { marked }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        reads += 1
        guard readable, range.location >= 0, NSMaxRange(range) <= document.utf16.count else { return nil }
        return NSAttributedString(string: (document as NSString).substring(with: range))
    }
    func length() -> Int { document.utf16.count }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! { lineRect?.pointee = .zero; return [:] }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.expression" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "expression-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { nil }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
