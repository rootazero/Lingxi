// QuickReplyRuntimeTests.swift
//
// `QuickReplyRuntime` 的 controller 身份契约（真实 `InputController` + 伪 backend）：
// - 同一个 controller 重复调用复用同一个协调器（缓存命中）；
// - 换一个 controller（IMK 可同时/先后存在多个实例）必须重建协调器，并取消旧协调器的
//   在途请求与预览，不能沿用上一个 owner 的闭包（会话 / client token 会被读错）；
// - 旧 owner 被释放（weak 变 nil）后同样只能重建，不能复用悬挂的缓存。
//
// 硬约束：不读写生产 config / 凭据存储；全部使用临时目录里的
// `LingxiConfigurationStore`，且不触碰真实剪贴板 / 网络。

import AppKit

@testable import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
import XCTest

@MainActor
final class QuickReplyRuntimeTests: XCTestCase {

    // XCTest 的 `tearDown()` 是 nonisolated 的，而本类是 `@MainActor`；
    // 夹具状态显式退出 actor 隔离，才能在 `tearDown()` 里安全清理。
    nonisolated(unsafe) private var directories: [URL] = []

    override func tearDown() {
        for directory in directories {
            try? FileManager.default.removeItem(at: directory)
        }
        directories = []
        super.tearDown()
    }

    func testSameControllerReusesCachedCoordinator() throws {
        let controller = try makeController()
        let first = QuickReplyRuntime.coordinator(for: controller)
        let second = QuickReplyRuntime.coordinator(for: controller)
        XCTAssertTrue(first === second, "同一 controller 必须复用同一个协调器")
        XCTAssertTrue(QuickReplyRuntime.shared === first)
    }

    func testDifferentControllerRebuildsAndCancelsPrevious() throws {
        let firstController = try makeController()
        let old = QuickReplyRuntime.coordinator(for: firstController)

        let secondController = try makeController()
        let rebuilt = QuickReplyRuntime.coordinator(for: secondController)

        XCTAssertFalse(rebuilt === old, "换 controller 必须重建协调器（闭包绑定另一个 controller）")
        XCTAssertTrue(QuickReplyRuntime.shared === rebuilt, "缓存必须指向新协调器")
        XCTAssertFalse(old.confirm("旧预览文本"), "旧协调器不得再有可确认的预览")

        // 新协调器自身可复用（缓存已重建到新 controller）。
        XCTAssertTrue(QuickReplyRuntime.coordinator(for: secondController) === rebuilt)
    }

    func testReleasedOwnerIsRebuiltNotReused() throws {
        var released: QuickReplyCoordinator?
        weak var weakOld: QuickReplyCoordinator?
        do {
            let controller = try makeController()
            let coordinator = QuickReplyRuntime.coordinator(for: controller)
            XCTAssertTrue(QuickReplyRuntime.shared === coordinator)
            released = coordinator
            weakOld = coordinator
        }
        // 这里 controller 仍是 `released`? 不：controller 已被释放，弱引用应为 nil。
        XCTAssertNotNil(released, "测试期间保持旧协调器存活以便断言")
        XCTAssertNotNil(weakOld)

        let otherController = try makeController()
        let rebuilt = QuickReplyRuntime.coordinator(for: otherController)
        XCTAssertFalse(rebuilt === released, "owner 释放后必须重建，不得复用悬挂缓存")
        XCTAssertTrue(QuickReplyRuntime.shared === rebuilt)
    }

    // MARK: - Harness

    private func makeController() throws -> InputController {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-quickreply-runtime-\(UUID().uuidString)",
                                    isDirectory: true)
        directories.append(directory)
        let store = LingxiConfigurationStore(
            fileURL: directory.appendingPathComponent("config.json")
        )
        let bridge = RustHostBridge(
            config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45,
                               scheme: HostConfig.schemeQuanpin),
            queue: HostExecutionContext.shared.queue,
            backend: QuickReplyRuntimeBackend()
        )
        return InputController(
            bridge: bridge,
            panel: CandidatePanelController(presentation: .offscreen),
            client: QuickReplyRuntimeClient(),
            configStore: store
        )
    }
}

// MARK: - Fakes

/// 只实现协议必选成员；本测试不推进输入状态机。
private final class QuickReplyRuntimeBackend: HostBackend {
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { snapshot(commit: nil) }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { snapshot(commit: nil) }
    func querySlice(expectedGeneration: UInt64, start: UInt32,
                    limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 1, total: 0, actualStart: 0,
                               items: [], hasMore: false)
    }
    func setView(expectedGeneration: UInt64, start: UInt32,
                 highlight: UInt32) throws -> FrameSnapshot { snapshot(commit: nil) }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}

    private func snapshot(commit: String?) -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 1, preedit: [], candidates: [],
                      windowStart: 0, highlight: 0, commit: commit, hasMore: false,
                      truncated: false, persistHint: 0, error: nil)
    }
}

/// 不接触真实客户端：本测试不插入任何文本。
private final class QuickReplyRuntimeClient: NSObject, IMKTextInput {
    func insertText(_ string: Any!, replacementRange: NSRange) {}
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        NSAttributedString(string: "")
    }
    func length() -> Int { 0 }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int,
                    lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 0, y: 0, width: 1, height: 1)
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.quickreply-runtime" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "quickreply-runtime-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
