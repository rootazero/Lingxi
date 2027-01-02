import LearningTestSupport
import AppKit
import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import RustHostBridge
import RustHostBridgeFFI
import Testing

@MainActor
struct SelectionThresholdSettingsTests {
    @Test func headlessPopupOffersOffThroughFourAndSavesForNextActivation() throws {
        let fixture = try ThresholdFixture()
        defer { fixture.cleanup() }
        let preferences = PreferencesWindowController(configStore: fixture.store, activeController: { nil }, presentation: .headless)
        defer { preferences.close() }
        let root = try #require(preferences.window?.contentView)
        let popup = try #require(find("Preferences.learning.selectionThreshold", in: root) as? NSPopUpButton)
        #expect(popup.itemTitles == ["关闭", "1 次", "2 次", "3 次", "4 次"])
        #expect(popup.indexOfSelectedItem == 2)
        popup.selectItem(at: 0)
        #expect(popup.sendAction(popup.action, to: popup.target))
        #expect(try fixture.store.load().selectionThreshold == 0)
        #expect(InputController.initialHostConfig(store: fixture.store).selectionThreshold == 0)
        #expect(popup.indexOfSelectedItem == 0)
        popup.selectItem(at: 4)
        #expect(popup.sendAction(popup.action, to: popup.target))
        #expect(try fixture.store.load().selectionThreshold == 4)
        #expect(InputController.initialHostConfig(store: fixture.store).selectionThreshold == 4)
        #expect(PreferencesFieldSnapshot(configuration: try fixture.store.load()).selectionThreshold == 4)
        #expect(PreferencesWindowController.learningStatisticsClearHelpText.contains("主动票"))
        #expect(PreferencesWindowController.learningStatisticsClearHelpText.contains("稳定首选"))
        #expect(PreferencesWindowController.learningStatisticsClearHelpText.contains("个人表达文本与读音"))
    }

    @Test func halfwidthPunctuationWindowPopupSavesAndReachesActiveController() throws {
        let fixture = try ThresholdFixture()
        defer { fixture.cleanup() }
        let bridge = RustHostBridge(config: fixture.config, queue: HostExecutionContext.shared.queue,
                                    backend: ThresholdFailingBackend())
        let panel = CandidatePanelController(presentation: .offscreen)
        defer { panel.hide() }
        let controller = InputController(bridge: bridge, panel: panel, client: cloudClient(), configStore: fixture.store)
        InputController.active = controller
        defer { InputController.active = nil }
        let preferences = PreferencesWindowController(configStore: fixture.store, activeController: { controller },
                                                      presentation: .headless)
        defer { preferences.close() }
        let root = try #require(preferences.window?.contentView)
        let popup = try #require(find("Preferences.halfwidthPunctuationWindowMs", in: root) as? NSPopUpButton)
        #expect(popup.itemTitles == ["200 毫秒", "300 毫秒", "500 毫秒", "1000 毫秒"])
        #expect(popup.titleOfSelectedItem == "\(LingxiConfiguration.defaultHalfwidthPunctuationWindowMs) 毫秒")
        popup.selectItem(at: 1)
        #expect(popup.sendAction(popup.action, to: popup.target))
        #expect(try fixture.store.load().halfwidthPunctuationWindowMs == 300)
        #expect(controller.config.halfwidthPunctuationWindowMs == 300)
    }

    @Test func popupDistinguishesSaveFailureFromSavedButRuntimeFailure() throws {
        let fixture = try ThresholdFixture()
        defer { fixture.cleanup() }
        let backend = ThresholdFailingBackend()
        let bridge = RustHostBridge(config: fixture.config, queue: HostExecutionContext.shared.queue, backend: backend)
        let panel = CandidatePanelController(presentation: .offscreen)
        defer { panel.hide() }
        let controller = InputController(bridge: bridge, panel: panel, client: cloudClient(), configStore: fixture.store)
        let preferences = PreferencesWindowController(configStore: fixture.store, activeController: { controller }, presentation: .headless)
        defer { preferences.close() }
        let root = try #require(preferences.window?.contentView)
        let popup = try #require(find("Preferences.learning.selectionThreshold", in: root) as? NSPopUpButton)
        let status = try #require(find("Preferences.privacy.status", in: root) as? NSTextField)
        popup.selectItem(at: 4)
        #expect(popup.sendAction(popup.action, to: popup.target))
        #expect(try fixture.store.load().selectionThreshold == 4)
        #expect(status.stringValue.contains("已保存"))
        #expect(status.stringValue.contains("未应用"))
        let calls = backend.thresholdCalls
        try FileManager.default.removeItem(at: fixture.store.configurationFileURL)
        try FileManager.default.createDirectory(at: fixture.store.configurationFileURL, withIntermediateDirectories: false)
        popup.selectItem(at: 0)
        #expect(popup.sendAction(popup.action, to: popup.target))
        #expect(status.stringValue.contains("保存失败"))
        #expect(backend.thresholdCalls == calls)
    }

    @Test func realBackendCapturesThresholdThenUsesNextCompositionValue() throws {
        let fixture = try ThresholdFixture()
        defer { fixture.cleanup() }
        let backend = try RustFFIBackend(config: fixture.config)
        defer { backend.destroy() }
        _ = try fixture.choose(backend, text: "豪")
        _ = try backend.process(.char(104, nowMs: 1))
        try backend.setSelectionThreshold(4)
        _ = try backend.process(.char(97, nowMs: 1))
        let frame = try backend.process(.char(111, nowMs: 1))
        let index = try #require(frame.candidates.firstIndex { $0.text == "豪" })
        _ = try fixture.commit(backend, index: index, text: "豪")
        try backend.persist()
        #expect(try fixture.rows().first?.hasPrefix("hao\t豪\tP\t0\t0\t") == true,
                "This composition captured 2 before the setter, so its second vote establishes")
        for expected in 1...4 {
            _ = try fixture.choose(backend, text: "好")
            try backend.persist()
            let rows = try fixture.rows()
            if expected < 4 { #expect(rows.contains { $0.hasPrefix("hao\t好\tV\t\(expected)\t") }) }
            else { #expect(rows.contains { $0.hasPrefix("hao\t好\tP\t0\t0\t") }) }
        }
        // Lowering a setting alone neither removes nor replaces an established preference.
        try backend.setSelectionThreshold(1)
        try backend.persist()
        #expect(try fixture.rows().first?.hasPrefix("hao\t好\tP\t0\t0\t") == true)
    }

    @Test(arguments: [1, 4])
    func constructionReloadAndActivationUseSavedThreshold(value: Int) throws {
        let fixture = try ThresholdFixture()
        defer { fixture.cleanup() }
        var stored = try fixture.store.load()
        stored.selectionThreshold = value
        try fixture.store.save(stored)
        var config = fixture.config
        config.selectionThreshold = UInt32(value)
        let backend = try RustFFIBackend(config: config)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue, backend: backend)
        let panel = CandidatePanelController(presentation: .offscreen)
        defer { panel.hide() }
        func establish(_ text: String) throws {
            for vote in 1...value {
                _ = try bridge.withBackendTransaction { try fixture.choose($0, text: text) }
                try bridge.persist()
                let rows = try fixture.rows()
                let role = vote == value ? "P\t0" : "V\t\(vote)"
                #expect(rows.contains { $0.hasPrefix("hao\t\(text)\t\(role)\t") })
            }
        }
        try establish("豪") // Constructor applied its value before any key.
        try bridge.setSelectionThreshold(value == 1 ? 4 : 1)
        let client = cloudClient()
        let controller = InputController(bridge: bridge, panel: panel, client: client, configStore: fixture.store)
        controller.activateServer(client)
        try establish("好") // Activation replaced the deliberately different runtime value.
        _ = try bridge.reloadDictionaries(config)
        try establish("豪") // Reload preserves the explicit HostConfig value.
    }

    @Test func disabledLearningNeverVotesAtConfiguredThresholdOne() throws {
        let fixture = try ThresholdFixture()
        defer { fixture.cleanup() }
        var config = fixture.config
        config.selectionThreshold = 1
        let backend = try RustFFIBackend(config: config)
        defer { backend.destroy() }
        backend.setLearningEnabled(false)
        _ = try fixture.choose(backend, text: "豪")
        backend.setLearningEnabled(true)
        try backend.persist()
        #expect(try fixture.rows().isEmpty)
    }

    @Test(arguments: [true, false])
    func pauseAndPrivacyMirrorSuppressVotes(paused: Bool) throws {
        let fixture = try ThresholdFixture()
        defer { fixture.cleanup() }
        var stored = try fixture.store.load()
        stored.selectionThreshold = 1
        stored.learningPaused = paused
        stored.privacyMode = !paused
        try fixture.store.save(stored)
        var config = fixture.config
        config.selectionThreshold = 1
        let backend = try RustFFIBackend(config: config)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue, backend: backend)
        let panel = CandidatePanelController(presentation: .offscreen)
        defer { panel.hide() }
        let client = cloudClient()
        let controller = InputController(bridge: bridge, panel: panel, client: client, configStore: fixture.store)
        for (text, code) in [("h", UInt16(4)), ("a", UInt16(0)), ("o", UInt16(31))] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code))
            #expect(controller.handle(event, client: client))
        }
        #expect(controller.selectCandidate(index: 1))
        #expect(client.insertions == ["豪"])
        bridge.setLearningEnabled(true)
        try bridge.persist()
        #expect(try fixture.rows().isEmpty)
    }

    private func find(_ id: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == id { return root }
        for child in root.subviews { if let found = find(id, in: child) { return found } }
        return nil
    }
}

private struct ThresholdFixture {
    let dir: URL
    let store: LingxiConfigurationStore
    let config: HostConfig
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-threshold-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dict = dir.appendingPathComponent("dict.tsv")
        try "好\thao\t1000\n豪\thao\t1\n".write(to: dict, atomically: true, encoding: .utf8)
        store = LingxiConfigurationStore(fileURL: dir.appendingPathComponent("config.json"))
        try store.save(.default)
        config = HostConfig(dictPath: dict.path, learnDir: dir.path, pageSize: 8, scheme: HostConfig.schemeQuanpin)
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
    func rows() throws -> [String] {
        try String(contentsOf: currentLearningTable("selection-preferences-v1.tsv", in: dir), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
    }
    func choose(_ backend: any HostBackend, text: String) throws -> FrameSnapshot {
        var frame: FrameSnapshot?
        for byte in "hao".utf8 { frame = try backend.process(.char(byte, nowMs: 1)) }
        let input = try #require(frame)
        let index = try #require(input.candidates.firstIndex { $0.text == text })
        return try commit(backend, index: index, text: text)
    }
    func commit(_ backend: any HostBackend, index: Int, text: String) throws -> FrameSnapshot {
        let frame = try backend.process(.select(index: UInt32(index), nowMs: 1), selectionIntent: .explicit)
        let client = cloudClient()
        let commit = try #require(frame.commit)
        client.insertText(commit, replacementRange: NSRange(location: NSNotFound, length: 0))
        let receipt = OwnCommitReceipt.capture(text: text, client: client, secure: false, expectedStart: 0)
        #expect(receipt != nil)
        if frame.selectionToken != 0 {
            try backend.finishSelection(token: frame.selectionToken, accepted: receipt != nil)
        }
        return frame
    }
}

private final class ThresholdFailingBackend: HostBackend {
    var thresholdCalls = 0
    func setSelectionThreshold(_ threshold: UInt32) throws {
        thresholdCalls += 1
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }
    var frame: FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: [], commit: nil,
            hasMore: false, truncated: false, persistHint: 0, error: nil)
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { frame }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 0, total: 0, actualStart: 0, items: [], hasMore: false)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot { frame }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}
