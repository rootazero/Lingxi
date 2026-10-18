// PunctuationWidthTests.swift
//
// Task 9：标点全角/半角规则（P4）与中英文切换键 UI 的可测契约。
//
// 覆盖：
// - `CharacterWidthConverter.punctuation(_:mode:)` 只转换显式映射的 ASCII 标点，
//   字母/数字/空格永不转换；中文专有标点（、 “ ” ‘ ’）两种模式都保留。
// - 英文 `handle` 只按标点映射上屏，绝不对整串做 toFullwidth/toHalfwidth。
// - 中文 `handle` 在 event 字符路径独立处理标点，不把 ASCII 字母送成全角，
//   也不把中文标点喂给 Rust 的单字节拼音接口。
// - 有候选时 `[`/`]`（keyCode 33/30）连同 Shift 的 `{`/`}` 都留给面板快捷键；
//   无候选时 ASCII 括号交还应用，`{`/`}` 仍可转换。
// - 有 composition 时先提交组合再插入标点；提交失败不得上屏标点。
// - PunctuationMode / InputModeSwitchKey 的 rawValue、CaseIterable、displayName。
// - config.json 临时 store roundtrip 与运行镜像刷新（不推进 L2 revision）。
//
// 硬约束：不读写生产 config / Keychain；全部使用 ConfigTestSupport 的临时 store。

import AppKit
@testable import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
import XCTest

@MainActor
final class PunctuationWidthTests: XCTestCase {

    // MARK: - Converter

    func testChineseFullwidthConvertsAsciiPunctuationAndKeepsLettersDigits() {
        let output = CharacterWidthConverter.punctuation("你好, world 123。", mode: .fullwidth)
        XCTAssertEqual(output, "你好， world 123。")
        // 空格、字母、数字永不转换。
        XCTAssertTrue(output.contains(" world 123"))
    }

    func testChineseHalfwidthConvertsFullwidthPunctuation() {
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("你好，世界！", mode: .halfwidth),
            "你好,世界!"
        )
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("。", mode: .halfwidth),
            "."
        )
    }

    func testEnglishHalfwidthLeavesLettersDigitsAndAsciiPunctuation() {
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("abc,123.def", mode: .halfwidth),
            "abc,123.def"
        )
    }

    func testEnglishFullwidthOnlyConvertsPunctuation() {
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("abc,123.", mode: .fullwidth),
            "abc，123。"
        )
    }

    func testChineseSpecificPunctuationPreservedInBothModes() {
        let text = "、。“”‘’"
        XCTAssertEqual(CharacterWidthConverter.punctuation(text, mode: .fullwidth), text)
        XCTAssertEqual(CharacterWidthConverter.punctuation(text, mode: .halfwidth), "、.“”‘’")
    }

    // MARK: - Catalogs

    func testPunctuationModeRawValuesDefaultsAndCatalog() {
        XCTAssertEqual(PunctuationMode.fullwidth.rawValue, "fullwidth")
        XCTAssertEqual(PunctuationMode.halfwidth.rawValue, "halfwidth")
        XCTAssertEqual(PunctuationMode.allCases, [.fullwidth, .halfwidth])
        XCTAssertEqual(PunctuationMode.allCases.map(\.displayName), ["全角", "半角"])
        XCTAssertTrue(PunctuationMode.allCases.allSatisfy { !$0.displayName.isEmpty })
    }

    func testPunctuationModeToggle() {
        var mode = PunctuationMode.fullwidth
        mode.toggle()
        XCTAssertEqual(mode, .halfwidth)
        mode.toggle()
        XCTAssertEqual(mode, .fullwidth)
    }

    func testInputModeSwitchKeyCatalogAndDefault() {
        XCTAssertEqual(InputModeSwitchKey.default, .shift)
        XCTAssertEqual(InputModeSwitchKey.shift.rawValue, "shift")
        XCTAssertEqual(InputModeSwitchKey.control.rawValue, "control")
        XCTAssertEqual(InputModeSwitchKey.capsLock.rawValue, "capsLock")
        XCTAssertEqual(InputModeSwitchKey.disabled.rawValue, "disabled")
        XCTAssertEqual(
            InputModeSwitchKey.allCases.map(\.displayName),
            ["单按 Shift", "单按 Control", "短按 CapsLock", "禁用"]
        )
    }

    /// P4 偏好控件：下拉目录必须与 CaseIterable 顺序一致（无需实例化窗口）。
    @MainActor
    func testPreferencesPopupCatalogsFollowCaseIterable() {
        XCTAssertEqual(PreferencesWindowController.inputModeSwitchPopupItems(), InputModeSwitchKey.allCases)
        XCTAssertEqual(PreferencesWindowController.punctuationPopupItems(), PunctuationMode.allCases)
        XCTAssertEqual(
            PreferencesWindowController.inputModeSwitchPopupItems().map(\.displayName),
            InputModeSwitchKey.allCases.map(\.displayName)
        )
        XCTAssertEqual(
            PreferencesWindowController.punctuationPopupItems().map(\.displayName),
            ["全角", "半角"]
        )
        // P4 控件归属中文输入页，且不与既有项重复。
        XCTAssertTrue(PreferencesCategory.chineseEnglish.itemIdentifiers.contains("inputModeSwitchKey"))
        XCTAssertTrue(PreferencesCategory.chineseEnglish.itemIdentifiers.contains("chinesePunctuationMode"))
        XCTAssertTrue(PreferencesCategory.chineseEnglish.itemIdentifiers.contains("englishPunctuationMode"))
    }

    // MARK: - config.json roundtrip

    func testConfigurationDefaultsAndRoundtripInTemporaryStore() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-config")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)

        // 默认值必须保持不变（既有契约）。
        let defaults = try store.load()
        XCTAssertEqual(defaults.chinesePunctuationMode, PunctuationMode.fullwidth.rawValue)
        XCTAssertEqual(defaults.englishPunctuationMode, PunctuationMode.halfwidth.rawValue)
        XCTAssertEqual(defaults.inputModeSwitchKey, InputModeSwitchKey.shift.rawValue)

        var config = defaults
        config.chinesePunctuationMode = PunctuationMode.halfwidth.rawValue
        config.englishPunctuationMode = PunctuationMode.fullwidth.rawValue
        config.inputModeSwitchKey = InputModeSwitchKey.control.rawValue
        try store.save(config)

        let reloaded = try store.load()
        XCTAssertEqual(reloaded.chinesePunctuationMode, "halfwidth")
        XCTAssertEqual(reloaded.englishPunctuationMode, "fullwidth")
        XCTAssertEqual(reloaded.inputModeSwitchKey, "control")
    }

    func testInactivePersistHelperWritesOnlyInputModeFields() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-inactive")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        var config = try store.load()
        config.inputScheme = "xiaohe"
        config.jianpinEnabled = false
        try store.save(config)

        let updated = try InputController.persistInputModeSettingsForNextActivation(
            switchKey: .capsLock,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .fullwidth,
            configStore: store
        )

        XCTAssertEqual(updated.inputModeSwitchKey, "capsLock")
        XCTAssertEqual(updated.chinesePunctuationMode, "halfwidth")
        XCTAssertEqual(updated.englishPunctuationMode, "fullwidth")
        // 其它字段保持原值。
        XCTAssertEqual(updated.inputScheme, "xiaohe")
        XCTAssertEqual(updated.jianpinEnabled, false)
        XCTAssertEqual(try store.load(), updated)
    }

    // MARK: - Controller

    func testApplyInputModeSettingsRefreshesRuntimeMirrorWithoutTouchingL2() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-apply")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        let configRevision = controller.l2ConfigRevision
        let capabilityRevision = controller.l2CapabilityRevision

        try controller.applyInputModeSettings(
            switchKey: .control,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .fullwidth
        )

        XCTAssertEqual(controller.config.inputModeSwitchKey, "control")
        XCTAssertEqual(controller.config.chinesePunctuationMode, "halfwidth")
        XCTAssertEqual(controller.config.englishPunctuationMode, "fullwidth")
        XCTAssertEqual(try store.load().chinesePunctuationMode, "halfwidth")
        // 只刷新输入模式镜像：不推进 L2 revision、不触碰 gate。
        XCTAssertEqual(controller.l2ConfigRevision, configRevision)
        XCTAssertEqual(controller.l2CapabilityRevision, capabilityRevision)
        XCTAssertNil(controller.directGate, "输入模式设置不得打开或重建 L2 gate")
    }

    func testEnglishHandleUsesPunctuationMappingOnly() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-english")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .fullwidth
        )
        controller.inputMode = .english

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "a", keyCode: 0), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "1", keyCode: 18), client: client))

        // 只有标点转换；字母与数字原样上屏（不得整串 toFullwidth）。
        XCTAssertEqual(client.inserted, ["，", "a", "1"])
    }

    func testEnglishHalfwidthHandleKeepsAsciiPunctuation() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-english-half")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )
        controller.inputMode = .english

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "A", keyCode: 0), client: client))
        XCTAssertEqual(client.inserted, [",", "A"])
    }

    func testChineseFullwidthHandleConvertsPunctuationWithoutFullwidthLetters() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-chinese")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )
        XCTAssertEqual(controller.inputMode, .chinese)

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        // ASCII 字母走原始 Rust 路径：不得以全角字母直接上屏。
        _ = controller.handle(keyEvent(characters: "a", keyCode: 0), client: client)
        _ = controller.handle(keyEvent(characters: "1", keyCode: 18), client: client)

        XCTAssertEqual(client.inserted, ["，"])
    }

    func testChineseHalfwidthHandleOutputsAsciiPunctuation() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-chinese-half")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: ".", keyCode: 47), client: client))
        XCTAssertEqual(client.inserted, ["."])
    }

    // MARK: - Panel bracket boundary

    /// 有候选时 keyCode 优先：Shift 产生的 `{`/`}` 不能把 `[`/`]` 的
    /// collapse/expand 语义抢回标点输入。
    func testPanelBracketKeysWinOverShiftedCharactersWhenCandidatesVisible() {
        XCTAssertFalse(InputController.isChinesePunctuationKey(
            characters: "[", keyCode: 33, modifiers: [], hasCandidates: true
        ))
        XCTAssertFalse(InputController.isChinesePunctuationKey(
            characters: "]", keyCode: 30, modifiers: [], hasCandidates: true
        ))
        XCTAssertFalse(InputController.isChinesePunctuationKey(
            characters: "{", keyCode: 33, modifiers: [.shift], hasCandidates: true
        ))
        XCTAssertFalse(InputController.isChinesePunctuationKey(
            characters: "}", keyCode: 30, modifiers: [.shift], hasCandidates: true
        ))
    }

    /// 无候选时 ASCII 括号交还应用；Shift 产生的花括号仍按标点转换。
    func testPanelBracketKeysFallBackToAppWithoutCandidates() {
        XCTAssertFalse(InputController.isChinesePunctuationKey(
            characters: "[", keyCode: 33, modifiers: [], hasCandidates: false
        ))
        XCTAssertFalse(InputController.isChinesePunctuationKey(
            characters: "]", keyCode: 30, modifiers: [], hasCandidates: false
        ))
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "{", keyCode: 33, modifiers: [.shift], hasCandidates: false
        ))
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "}", keyCode: 30, modifiers: [.shift], hasCandidates: false
        ))
    }

    // MARK: - Composition boundary

    /// 有组成时先走 `.space` 提交，再插入转换后的标点：
    /// 客户端只会看到「已提交的候选」+「标点」，不会在旧 marked text 上叠加标点。
    func testChinesePunctuationCommitsCompositionBeforeInserting() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-compose")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        // 建立 composition（marked text 镜像非空）。
        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        XCTAssertEqual(backend.commitCount, 0)

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        // 先提交候选，再插入全角标点。
        XCTAssertEqual(backend.commitCount, 1)
        XCTAssertEqual(client.inserted, ["你", "，"])
    }

    /// 提交失败（generation 未推进）时不得上屏标点，按键交还应用。
    func testChinesePunctuationReturnsFalseWhenCompositionCommitFails() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-compose-fail")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend(commitSucceeds: false)
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        XCTAssertFalse(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        XCTAssertEqual(backend.commitCount, 1)
        XCTAssertEqual(client.inserted, [])
    }

    /// `process` 返回 `true` 不等于组合已清空（V2 Space no-op / AI 无可见选择）：
    /// generation 推进但 marked text 仍在时，同样不得上屏标点，按键交还应用。
    func testChinesePunctuationReturnsFalseWhenCompositionSurvivesCommit() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-compose-stale")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend(clearsCompositionOnCommit: false)
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        // process(.space) 消费并为 generation 推进一帧，但没有提交文本、组合仍在。
        XCTAssertFalse(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        XCTAssertEqual(backend.commitCount, 1)
        XCTAssertEqual(client.inserted, [], "组合未清空时不得 insertText（包括标点与候选）")
    }

    // MARK: - Harness

    private func makeController(store: LingxiConfigurationStore,
                                client: RecordingInsertionClient,
                                backend: HostBackend = PunctuationBackend()) -> InputController {
        let bridge = RustHostBridge(
            config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45,
                               scheme: HostConfig.schemeQuanpin),
            queue: HostExecutionContext.shared.queue,
            backend: backend
        )
        let controller = InputController(
            bridge: bridge,
            panel: CandidatePanelController(),
            client: client,
            configStore: store
        )
        controller.replaceL2SettingsStore(L2SettingsStore(configStore: store))
        return controller
    }

    private func keyEvent(characters: String, keyCode: UInt16,
                          modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }
}

// MARK: - Backend / client

private final class PunctuationBackend: HostBackend {
    func frame() -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 1, preedit: [], candidates: [],
                      windowStart: 0, highlight: 0, commit: nil, hasMore: false,
                      truncated: false, persistHint: 0, error: nil)
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { frame() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame() }
    func querySlice(expectedGeneration: UInt64, start: UInt32,
                    limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 1, total: 0, actualStart: 0,
                              items: [], hasMore: false)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        frame()
    }
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot { frame() }
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot { frame() }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

/// 可组合的标点测试后端：`.char` 建立 composition，`.space` 提交候选。
///
/// - `commitSucceeds == false`：`.space` 返回未推进的帧，模拟提交未被消费（帧级 no-op）。
/// - `clearsCompositionOnCommit == false`：`.space` **推进** generation 但保留 composition
///   且不返回 commit，模拟 V2 已安装时的 Space no-op / AI 无可见选择路径——
///   即 `process` 返回 `true` 但 marked text 未清空。
private final class ComposingPunctuationBackend: HostBackend {
    private var generation: UInt64 = 1
    private var composing = false
    private let commitSucceeds: Bool
    private let clearsCompositionOnCommit: Bool
    private(set) var commitCount = 0

    init(commitSucceeds: Bool = true, clearsCompositionOnCommit: Bool = true) {
        self.commitSucceeds = commitSucceeds
        self.clearsCompositionOnCommit = clearsCompositionOnCommit
    }

    func frame() -> FrameSnapshot { snapshot(commit: nil) }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        switch event {
        case .char:
            generation &+= 1
            composing = true
            return snapshot(commit: nil)
        case .space:
            guard composing else { return snapshot(commit: nil) }
            commitCount += 1
            guard commitSucceeds else { return snapshot(commit: nil) }
            generation &+= 1
            guard clearsCompositionOnCommit else {
                // 按键被消费、generation 推进，但 marked text 仍在、没有提交文本。
                return snapshot(commit: nil)
            }
            composing = false
            return snapshot(commit: "你")
        default:
            return snapshot(commit: nil)
        }
    }

    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame() }
    func querySlice(expectedGeneration: UInt64, start: UInt32,
                    limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: generation, sessionId: 1, total: 0, actualStart: 0,
                               items: [], hasMore: false)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        frame()
    }
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot { frame() }
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot { frame() }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}

    private func snapshot(commit: String?) -> FrameSnapshot {
        FrameSnapshot(
            generation: generation,
            sessionId: 1,
            preedit: composing ? [PreeditSegment(text: "ni", kind: .pending)] : [],
            candidates: [],
            commit: commit,
            hasMore: false,
            truncated: false,
            persistHint: 0,
            error: nil
        )
    }
}

/// 只记录 `insertText`；不接触真实客户端。
private final class RecordingInsertionClient: NSObject, IMKTextInput {
    private(set) var inserted: [String] = []

    func insertText(_ string: Any!, replacementRange: NSRange) {
        guard let text = string as? String else { return }
        inserted.append(text)
    }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { NSAttributedString(string: "") }
    func length() -> Int { 0 }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 0, y: 0, width: 1, height: 1)
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.punctuation" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "punctuation-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
