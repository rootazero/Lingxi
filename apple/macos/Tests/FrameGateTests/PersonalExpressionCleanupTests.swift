import AppKit
import CandidatePanelController
import HostSupport
import InputMethodKit
@testable import InputController
import RustHostBridge
import RustHostBridgeFFI
import XCTest

@MainActor
final class PersonalExpressionCleanupTests: XCTestCase {
    func testScopedClearThroughControllerDropsMemoryAndRetainsLegacyFiles() throws {
        let h = try harness()
        try output("wo", id: 1, h.bridge)
        try output("ai", id: 2, h.bridge)
        _ = try h.controller.clearPersonalExpressions()
        let frame = type("woai", h.bridge)
        XCTAssertFalse(frame?.candidates.contains { $0.kind == .personalExpression } == true)
        XCTAssertFalse(h.panel.currentFrame?.candidates.contains { $0.kind == .personalExpression } == true)
    }

    func testFailurePreservesPendingReceiptAndCompositionRefusalKeepsCandidates() throws {
        let h = try harness()
        try output("wo", id: 1, h.bridge)
        _ = type("ai", h.bridge, now: 20)
        let committed = try XCTUnwrap(h.bridge.process(.space(nowMs: 20)))
        try confirm(committed, h.bridge)
        try FileManager.default.createDirectory(at: h.dir.appendingPathComponent("learning-current.tmp"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try h.controller.clearPersonalExpressions())
        try h.bridge.observeExpressionOutput(receiptID: 2, generation: committed.generation, fieldScope: 9, nowMs: 20, verified: true)
        let frame = try XCTUnwrap(type("woai", h.bridge))
        XCTAssertTrue(frame.candidates.contains { $0.kind == .personalExpression })
        XCTAssertThrowsError(try h.controller.clearPersonalExpressions())
    }

    func testPreferencesConfirmationCancelSuccessRefusalAndWriteFailuresAreAccurate() throws {
        for personal in [false, true] {
            let h = try harness()
            try output("wo", id: 1, h.bridge)
            let originalSettings = try Data(contentsOf: h.dir.appendingPathComponent("config.json"))
            var confirmed = false
            let preferences = PreferencesWindowController(configStore: h.store, presentsWindows: false,
                activeController: { h.controller }, confirmCleanup: { _, _ in confirmed })
            XCTAssertNil(preferences.window)
            preferences.clearLearningData(personalExpressions: personal)
            XCTAssertTrue(preferences.learningCleanupStatus.contains("已取消"))
            try output("ai", id: 2, h.bridge)
            XCTAssertTrue(type("woai", h.bridge)?.candidates.contains { $0.kind == .personalExpression } == true)
            confirmed = true
            preferences.clearLearningData(personalExpressions: personal)
            XCTAssertTrue(preferences.learningCleanupStatus.contains("正在输入中"))
            _ = h.bridge.process(.reset(nowMs: 1010))
            let obstruction = h.dir.appendingPathComponent(personal ? "learning-current.tmp" : "statistics.clear.tmp")
            try FileManager.default.createDirectory(at: obstruction, withIntermediateDirectories: true)
            preferences.clearLearningData(personalExpressions: personal)
            XCTAssertTrue(preferences.learningCleanupStatus.contains("失败"))
            XCTAssertFalse(preferences.learningCleanupStatus.hasPrefix("已清"))
            try FileManager.default.removeItem(at: obstruction)
            if !personal {
                let partial = h.dir.appendingPathComponent("learning-current.tmp")
                try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
                preferences.clearLearningData(personalExpressions: false)
                XCTAssertTrue(preferences.learningCleanupStatus.contains("待恢复"))
                XCTAssertTrue(FileManager.default.fileExists(atPath: h.dir.appendingPathComponent("statistics.clear").path))
                try FileManager.default.removeItem(at: partial)
            }
            preferences.clearLearningData(personalExpressions: personal)
            XCTAssertTrue(preferences.learningCleanupStatus.hasPrefix(personal ? "已清空个人表达" : "已清除学习统计"))
            XCTAssertEqual(try Data(contentsOf: h.dir.appendingPathComponent("config.json")), originalSettings)
        }
    }

    private struct Harness {
        let store: LingxiConfigurationStore
        let controller: InputController
        let bridge: RustHostBridge
        let panel: CandidatePanelController
        let dir: URL
    }
    private func harness() throws -> Harness {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let dict = dir.appendingPathComponent("dict.tsv")
        // Match engine::testkit::EXPRESSION_RECALL_TSV so static results do not already include 我爱.
        try "我\two\t100\n爱\tai\t100\n好\thao\t100\n我碍\two ai\t10000\n我艾\two ai\t10000\n我矮\two ai\t10000\n我唉\two ai\t10000\n".write(to: dict, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dict.path, learnDir: dir.path, pageSize: 8, scheme: HostConfig.schemeQuanpin)
        let backend = try RustFFIBackend(config: config, englishPath: dir.appendingPathComponent("no-english").path, emojiPath: dir.appendingPathComponent("no-emoji").path)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue, backend: backend)
        let store = LingxiConfigurationStore(fileURL: dir.appendingPathComponent("config.json"))
        try store.save(LingxiConfiguration())
        let panel = CandidatePanelController(presentation: .headless)
        let controller = InputController(bridge: bridge, panel: panel, client: CleanupClient(), configStore: store)
        controller.replaceL2SettingsStore(L2SettingsStore(configStore: store))
        return Harness(store: store, controller: controller, bridge: bridge, panel: panel, dir: dir)
    }
    private func type(_ keys: String, _ bridge: RustHostBridge, now: UInt64 = 1000) -> FrameSnapshot? {
        keys.utf8.reduce(nil) { _, byte in bridge.process(.char(byte, nowMs: now)) }
    }
    private func confirm(_ frame: FrameSnapshot, _ bridge: RustHostBridge) throws {
        let text = try XCTUnwrap(frame.commit)
        let client = RecordingInsertionClient()
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        let receipt = OwnCommitReceipt.capture(text: text, client: client, secure: false, expectedStart: 0)
        try bridge.finishSelection(token: frame.selectionToken, accepted: receipt != nil)
    }
    private func output(_ keys: String, id: UInt64, _ bridge: RustHostBridge) throws {
        _ = type(keys, bridge, now: id * 10)
        let frame = try XCTUnwrap(bridge.process(.space(nowMs: id * 10)))
        try confirm(frame, bridge)
        try bridge.observeExpressionOutput(receiptID: id, generation: frame.generation, fieldScope: 9, nowMs: id * 10, verified: true)
    }
}

private final class CleanupClient: NSObject, IMKTextInput {
    func insertText(_ string: Any!, replacementRange: NSRange) {}
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { nil }
    func length() -> Int { 0 }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! { lineRect?.pointee = .zero; return [:] }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.cleanup" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "cleanup-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { nil }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
