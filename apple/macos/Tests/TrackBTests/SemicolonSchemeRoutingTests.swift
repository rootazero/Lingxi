// SemicolonSchemeRoutingTests.swift
//
// 双拼 `;` 键的宿主路由（spec：分号只在引擎确认的合法第二键位置进入编码）。
//
// 覆盖：
// - `canAcceptInputKey(0x3B) == true`：按键作为 `.char(0x3B)` 进入 Rust，
//   不走中文标点宽度转换、不直插全角；
// - `canAcceptInputKey(0x3B) == false`：保持原有中文标点路径（全角 `；`）；
// - Shift 产生的 `:` 即使引擎“此刻会接受分号”也仍按标点上屏；
// - Cmd/Ctrl/Option/Fn 组合优先交还应用，不询问引擎。
//
// 硬约束：不读写生产 config / 凭据存储；全部使用临时 store 与 fake backend。

import AppKit
@testable import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
import XCTest

@MainActor
final class SemicolonSchemeRoutingTests: XCTestCase {

    func testAcceptedSemicolonGoesToEngineAsCharEvent() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-semicolon-accept")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = SemicolonRecordingClient()
        let backend = SemicolonBackend(acceptsSemicolon: true)
        let controller = makeController(store: store, client: client, backend: backend)

        XCTAssertTrue(controller.handle(keyEvent(characters: ";", keyCode: 41), client: client))

        // 引擎路径：正好一个 `.char(0x3B)`，没有宽度转换 / 直接插入。
        XCTAssertEqual(backend.engineEvents.count, 1)
        guard case let .char(byte, _)? = backend.engineEvents.first else {
            return XCTFail("必须是 .char 事件，实际: \(backend.engineEvents)")
        }
        XCTAssertEqual(byte, 0x3B)
        XCTAssertEqual(backend.queriedKeys, [0x3B])
        XCTAssertTrue(client.inserted.isEmpty, "合法第二键不得以全角标点直插")
    }

    func testRejectedSemicolonFallsBackToChinesePunctuation() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-semicolon-reject")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = SemicolonRecordingClient()
        let backend = SemicolonBackend(acceptsSemicolon: false)
        let controller = makeController(store: store, client: client, backend: backend)

        XCTAssertTrue(controller.handle(keyEvent(characters: ";", keyCode: 41), client: client))

        XCTAssertTrue(backend.engineEvents.isEmpty, "引擎拒绝时分号不得进入 Rust")
        XCTAssertEqual(backend.queriedKeys, [0x3B], "仍应只读询问引擎")
        XCTAssertEqual(client.inserted, ["；"], "回落到原中文全角标点路径")
    }

    /// Shift 产生的 `:` 是用户要输入的标点，即使引擎“此刻会接受分号”也不得被抢走。
    func testShiftColonIsPunctuationEvenWhenEngineWouldAcceptSemicolon() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-semicolon-shift")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = SemicolonRecordingClient()
        let backend = SemicolonBackend(acceptsSemicolon: true)
        let controller = makeController(store: store, client: client, backend: backend)

        XCTAssertTrue(controller.handle(
            keyEvent(characters: ":", keyCode: 41, modifiers: [.shift]), client: client
        ))

        XCTAssertTrue(backend.engineEvents.isEmpty)
        XCTAssertTrue(backend.queriedKeys.isEmpty, "Shift 冒号不询问引擎")
        XCTAssertEqual(client.inserted, ["："])

        // 无 Shift 的 `;` 在同样后端下确实走引擎，证明上面的差异来自 Shift。
        XCTAssertTrue(controller.handle(keyEvent(characters: ";", keyCode: 41), client: client))
        XCTAssertEqual(backend.engineEvents.count, 1)
    }

    func testModifiedSemicolonIsHandedBackToApplication() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-semicolon-command")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = SemicolonRecordingClient()
        let backend = SemicolonBackend(acceptsSemicolon: true)
        let controller = makeController(store: store, client: client, backend: backend)

        XCTAssertFalse(controller.handle(
            keyEvent(characters: ";", keyCode: 41, modifiers: [.command]), client: client
        ))

        XCTAssertTrue(backend.engineEvents.isEmpty)
        XCTAssertTrue(backend.queriedKeys.isEmpty, "组合键不得询问引擎")
        XCTAssertTrue(client.inserted.isEmpty)
    }

    // MARK: - Harness

    private func makeController(store: LingxiConfigurationStore,
                                client: SemicolonRecordingClient,
                                backend: SemicolonBackend) -> InputController {
        let bridge = RustHostBridge(
            config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45,
                               scheme: HostConfig.schemeQuanpin),
            queue: HostExecutionContext.shared.queue,
            backend: backend
        )
        let controller = InputController(
            bridge: bridge,
            panel: CandidatePanelController(presentation: .offscreen),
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

/// 只读判定由测试指定；记录被询问的键与实际进入引擎的事件。
private final class SemicolonBackend: HostBackend {
    private let acceptsSemicolon: Bool
    private(set) var queriedKeys: [UInt8] = []
    private(set) var engineEvents: [SemanticEvent] = []

    init(acceptsSemicolon: Bool) {
        self.acceptsSemicolon = acceptsSemicolon
    }

    func canAcceptInputKey(_ key: UInt8) -> Bool {
        queriedKeys.append(key)
        return acceptsSemicolon
    }

    func frame() -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 1, preedit: [], candidates: [],
                      windowStart: 0, highlight: 0, commit: nil, hasMore: false,
                      truncated: false, persistHint: 0, error: nil)
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        engineEvents.append(event)
        return frame()
    }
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

/// 只记录 `insertText`；不接触真实客户端。
private final class SemicolonRecordingClient: NSObject, IMKTextInput {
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
    func bundleIdentifier() -> String! { "com.lingxi.test.semicolon" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "semicolon-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
