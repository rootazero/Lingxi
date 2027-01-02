import LearningTestSupport
import AppKit
import CandidatePanelController
import Dispatch
import Foundation
@testable import InputController
import InputMethodKit
import RustHostBridgeFFI
import HostSupport
import RustHostBridge
import Testing

struct ActiveSelectionIntentTests {
    @Test func directChoiceIsExplicitEvenForFirstItem() {
        let tracker = SelectionIntentTracker()
        #expect(tracker.intent(for: .direct) == .explicit)
        #expect(tracker.intent(for: .keyboard) == .passive)
    }

    @Test func returningToFirstItemAfterNavigationStillCounts() {
        var tracker = SelectionIntentTracker()
        tracker.navigated()
        tracker.navigated()
        #expect(tracker.intent(for: .keyboard) == .explicit)
        // Merely reading intent neither commits nor consumes the navigation fact.
        #expect(tracker.intent(for: .keyboard) == .explicit)
        tracker.invalidate()
        #expect(tracker.intent(for: .keyboard) == .passive)
    }

    @MainActor
    @Test(arguments: ["1", "2", "click", "space", "page", "navigate", "return-first", "edit", "delete", "cancel", "focus"])
    func realControllerRoutesActionNotCandidateIndex(action: String) throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-controller-intent-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dict = dir.appendingPathComponent("dict.tsv")
        try "好\thao\t1000\n豪\thao\t1\n".write(to: dict, atomically: true, encoding: .utf8)
        let backend = try RustFFIBackend(config: HostConfig(dictPath: dict.path, learnDir: dir.path,
            pageSize: 8, scheme: HostConfig.schemeQuanpin),
            englishPath: dir.appendingPathComponent("missing-english.tsv").path,
            emojiPath: dir.appendingPathComponent("missing-emoji.tsv").path)
        let bridge = RustHostBridge(config: HostConfig(dictPath: dict.path, learnDir: dir.path,
            pageSize: 8, scheme: HostConfig.schemeQuanpin), queue: HostExecutionContext.shared.queue, backend: backend)
        let panel = CandidatePanelController(presentation: .offscreen)
        defer { panel.hide() }
        let client = IntentInsertionClient()
        let controller = InputController(bridge: bridge, panel: panel, client: client,
            configStore: LingxiConfigurationStore(fileURL: dir.appendingPathComponent("config.json")))
        func press(_ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 1, windowNumber: 0, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            #expect(controller.handle(event, client: client))
        }
        func feed() throws { try press("h", 4); try press("a", 0); try press("o", 31) }
        try feed()
        if ["navigate", "return-first", "edit", "delete", "cancel", "focus"].contains(action) {
            try press("\t", 48)
        }
        switch action {
        case "1", "2": try press(action, action == "1" ? 18 : 19)
        case "page": try press("\u{f72d}", 121); try press(" ", 49)
        case "click": #expect(controller.selectCandidate(index: 0))
        case "return-first": try press("\t", 48, .shift); try press(" ", 49)
        case "edit": try press("h", 4); try press("\u{7f}", 51); try press(" ", 49)
        case "delete": try press("\u{7f}", 51); try press("o", 31); try press(" ", 49)
        case "cancel": try press("\u{1b}", 53); try feed(); try press(" ", 49)
        case "focus": controller.deactivateServer(client); controller.activateServer(client); try feed(); try press(" ", 49)
        default: try press(" ", 49)
        }
        try bridge.persist()
        let rows = try String(contentsOf: currentLearningTable("selection-preferences-v1.tsv", in: dir), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
        let active = ["1", "2", "click", "navigate", "return-first"].contains(action)
        #expect(rows.count == (active ? 1 : 0), "action=\(action), rows=\(rows)")
        #expect(client.inserted.count == 1)
    }

    @Test func legacyBackendNeverSilentlyAcceptsExplicitSelection() throws {
        let backend = LegacySelectionBackend()
        let bridge = RustHostBridge(config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 8, scheme: HostConfig.schemeQuanpin),
                                    queue: DispatchQueue(label: "selection-intent-test"), backend: backend)
        #expect(bridge.process(.select(index: 0, nowMs: 1), selectionIntent: .explicit) == nil)
        #expect(backend.calls == 0)
        #expect(bridge.process(.space(nowMs: 1), selectionIntent: .passive) != nil)
        #expect(backend.calls == 1)
        #expect(throws: BridgeError.self) {
            try backend.selectL2Candidate(tokenID: 1, generation: 1, selectionIntent: .explicit)
        }
        #expect(throws: BridgeError.self) {
            try backend.selectL2PromotionTarget(generation: 1, displayRevision: 1, stableID: 1,
                                                selectionIntent: .explicit)
        }
    }
}

private final class IntentInsertionClient: NSObject, IMKTextInput {
    var inserted: [String] = []
    func insertText(_ string: Any!, replacementRange: NSRange) { inserted.append(string as? String ?? "") }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {}
    private var document: NSString { inserted.joined() as NSString }
    func selectedRange() -> NSRange { NSRange(location: document.length, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        guard NSMaxRange(range) <= document.length else { return nil }
        return NSAttributedString(string: document.substring(with: range))
    }
    func length() -> Int { document.length }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle rect: NSRectPointer!) -> [AnyHashable: Any]! {
        rect?.pointee = NSRect(x: 0, y: 0, width: 1, height: 1); return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed name: String!) {}
    func selectMode(_ mode: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.intent" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "selection-intent-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

private final class LegacySelectionBackend: HostBackend {
    var calls = 0
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { calls += 1; return frame }
    var frame: FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: [], commit: nil,
                      hasMore: false, truncated: false, persistHint: 0, error: nil)
    }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 0, total: 0, actualStart: 0, items: [], hasMore: false)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot { frame }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}
