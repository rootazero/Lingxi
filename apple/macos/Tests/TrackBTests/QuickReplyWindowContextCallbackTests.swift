// QuickReplyWindowContextCallbackTests.swift
//
// 真实 `QuickReplyWindowController` 的上下文变化接线（无 key window）：
// 通过既有 UI（view walk 后的真实 NSButton target/action 与 NSText 编辑通知）
// 触发用户可见的上下文变化，验证 `onContextChanged` 回调真的被调用——而不是只测
// 某个纯 send 判定函数。不开启面板、不抢焦点、不读写生产记忆文件。

import AppKit
import HostSupport
@testable import InputController
import XCTest

@MainActor
final class QuickReplyWindowContextCallbackTests: XCTestCase {

    /// 发送授权勾选框（真实 NSButton）：`performClick` 走 target/action → 窗口内部
    /// `contextDidChange` → `onContextChanged`。
    func testMemoryAuthorizationCheckboxTriggersContextChanged() throws {
        let controller = try makeController()
        defer { controller.window?.orderOut(nil) }
        var contextChanges = 0
        controller.onContextChanged = { contextChanges += 1 }

        let window = try XCTUnwrap(controller.window)
        let checkbox = try XCTUnwrap(
            allViews(in: window).compactMap { $0 as? NSButton }.first {
                $0.title.hasPrefix("本次发送包含会话记忆")
            },
            "必须有发送授权勾选框"
        )
        XCTAssertEqual(checkbox.state, .off)
        checkbox.performClick(nil)
        XCTAssertEqual(checkbox.state, .on)
        XCTAssertEqual(contextChanges, 1, "勾选发送授权必须真的触发 onContextChanged")
    }

    /// 「清除」按钮（真实 NSButton）：target/action 派发到窗口内部 handler → `onContextChanged`。
    func testClearMemoryButtonTriggersContextChanged() throws {
        let controller = try makeController()
        defer { controller.window?.orderOut(nil) }
        var contextChanges = 0
        controller.onContextChanged = { contextChanges += 1 }

        let window = try XCTUnwrap(controller.window)
        let clear = try XCTUnwrap(
            allViews(in: window).compactMap { $0 as? NSButton }.first { $0.title == "清除" },
            "必须有「清除」按钮"
        )
        XCTAssertNotNil(clear.target)
        XCTAssertNotNil(clear.action)
        clear.performClick(nil)
        XCTAssertEqual(contextChanges, 1, "清空手填背景必须真的触发 onContextChanged")
    }

    /// 背景 / 历史编辑框（真实 NSTextView）的编辑通知：`NSText.didChangeNotification`
    /// 经 delegate 派发到 `textDidChange` → `contextDidChange` → `onContextChanged`。
    func testTextEditNotificationsTriggerContextChanged() throws {
        let controller = try makeController()
        defer { controller.window?.orderOut(nil) }
        var contextChanges = 0
        controller.onContextChanged = { contextChanges += 1 }

        let window = try XCTUnwrap(controller.window)
        // 窗口里可能还有 NSTextField 的 field editor（它的 delegate 不是 controller）；
        // 用 delegate 识别真正由窗口创建的三个视图。
        let ours = allViews(in: window).compactMap { $0 as? NSTextView }
            .filter { $0.delegate === controller }
        // 背景与历史两个可编辑视图设置了 delegate（剪贴板只读、不挂 delegate）。
        XCTAssertEqual(ours.count, 2, "背景 / 历史两个可编辑文本视图")
        XCTAssertEqual(ours.filter { $0.isEditable }.count, 2, "两者都可编辑")
        let editable = ours

        NotificationCenter.default.post(name: NSText.didChangeNotification, object: editable[0])
        XCTAssertEqual(contextChanges, 1, "背景编辑必须真的触发 onContextChanged")

        NotificationCenter.default.post(name: NSText.didChangeNotification, object: editable[1])
        XCTAssertEqual(contextChanges, 2, "历史编辑必须真的触发 onContextChanged")
    }

    // MARK: - Helpers

    private func makeController() throws -> QuickReplyWindowController {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickReplyWindowContext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        // 记忆文件指向临时目录：不读也不写用户真实记忆。
        let controller = QuickReplyWindowController(
            store: QuickReplyMemoryStore(fileURL: directory.appendingPathComponent("memory.json"))
        )
        controller.window?.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        return controller
    }

    private func allViews(in window: NSWindow) -> [NSView] {
        guard let content = window.contentView else { return [] }
        var result: [NSView] = []
        var stack: [NSView] = [content]
        while let view = stack.popLast() {
            result.append(view)
            stack.append(contentsOf: view.subviews)
        }
        return result
    }
}
