import AIHostBridge
import AppKit
import CandidatePanelController
import Foundation
import InputController
import RustHostBridge
import XCTest

/// Track B 协调器（Task 6）：真实 Rust 选择路径上的排序安装、用户导航优先与独立续写。
@MainActor
final class TrackBTests: XCTestCase {
    func testKeyPathOnlySchedulesTheDebounceWakeAndNeverCallsTheProvider() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        try h.type("ni")
        XCTAssertTrue(h.provider.ranks.isEmpty, "按键同步路径不得派发 Provider")
        XCTAssertFalse(h.timers.pending.isEmpty, "只设置 Rust 要求的 debounce Timer")
        _ = try h.wakeRank()
        XCTAssertEqual(h.provider.ranks.count, 1)
    }

    func testRankSuccessInstallsTheOrderAndSpaceCommitsTheAITopThroughRustSelect() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        try h.type("ni")
        let request = try h.wakeRank()
        let base = h.texts(request)
        XCTAssertGreaterThanOrEqual(base.count, 2)
        h.succeed(request, order: h.reversedIds(request))
        let shown = try XCTUnwrap(h.publisher.published.last, "成功排序须安装并发布同 tuple 帧")
        XCTAssertEqual(shown.candidates.prefix(base.count).map(\.text), base.reversed())
        XCTAssertEqual(shown.windowStart, 0)
        XCTAssertEqual(shown.highlight, 0)
        XCTAssertNil(shown.commit, "install 帧不得携带 commit")
        let committed = try h.press { .space(nowMs: $0) }
        XCTAssertEqual(committed.commit, base.last, "Space 经 Rust 正常 Select 提交 AI 首选")
    }

    func testNumberSelectionAfterInstallMapsTheDisplayIndexToTheRealBaseCandidate() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        try h.type("ni")
        let request = try h.wakeRank()
        let reversed = Array(h.texts(request).reversed())
        h.succeed(request, order: h.reversedIds(request))
        let committed = try h.press { .select(index: 1, nowMs: $0) }
        XCTAssertEqual(committed.commit, reversed[1])
    }

    func testUserNavigationBeforeTheResultKeepsTheUserChoiceAgainstALateRank() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        try h.type("ni")
        let request = try h.wakeRank()
        let base = h.texts(request)
        let moved = try h.press { .moveSelection(delta: 1, nowMs: $0) }
        h.coordinator.navigated(displayIndex: moved.highlight, kind: .keyboard,
                                frameGeneration: moved.generation)
        h.succeed(request, order: h.reversedIds(request))
        XCTAssertTrue(h.publisher.published.isEmpty, "迟到排序不得覆盖用户导航")
        let committed = try h.press { .space(nowMs: $0) }
        XCTAssertEqual(committed.commit, base[1], "保留用户选中的候选")
    }

    func testGeometryFailureExitsBeforeInstallAndKeepsTheL1Order() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        h.publisher.allowsInstall = false
        try h.type("ni")
        let request = try h.wakeRank()
        let base = h.texts(request)
        h.succeed(request, order: h.reversedIds(request))
        XCTAssertTrue(h.publisher.published.isEmpty)
        let committed = try h.press { .space(nowMs: $0) }
        XCTAssertEqual(committed.commit, base.first)
    }

    func testPublishedOrderAcknowledgesThenRequestsContinuationOnTheNewTop() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        let request = try h.wakeRank()
        let top = try XCTUnwrap(h.texts(request).last)
        h.succeed(request, order: h.reversedIds(request))
        let continuation = try XCTUnwrap(h.provider.continuations.last, "OrderPublished ack 后才请求续写")
        XCTAssertEqual(continuation.payload.anchor.candidate.text, top)
        XCTAssertEqual(continuation.payload.anchor.expected_commit, top)
    }

    func testPublicationFailureClosesTheCohortWithoutAContinuation() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        h.publisher.failsPublication = true
        try h.type("ni")
        let request = try h.wakeRank()
        h.succeed(request, order: h.reversedIds(request))
        XCTAssertTrue(h.provider.continuations.isEmpty, "发布失败终态关闭 cohort，不派发续写、不重试")
    }

    func testRankFailureContinuesOnTheL1AnchorAndShowsAnIndependentContinuation() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        let request = try h.wakeRank()
        let top = try XCTUnwrap(h.texts(request).first)
        h.fail(request)
        try h.continueWith("原创后缀")
        let display = try XCTUnwrap(h.publisher.displays.last)
        XCTAssertEqual(display.prefix, top, "续写区保留完整 expected_commit 前缀")
        XCTAssertEqual(display.suffix, "原创后缀")
        XCTAssertEqual(h.coordinator.visibleContinuationToken, display.token)
        XCTAssertNotNil(h.coordinator.ready)
    }

    func testFurtherInputHidesTheContinuationAndInvalidatesItsNonce() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        h.fail(try h.wakeRank())
        try h.continueWith("原创后缀")
        let hides = h.publisher.hides
        try h.type("h")
        XCTAssertNil(h.coordinator.ready)
        XCTAssertNil(h.coordinator.visibleContinuationToken)
        XCTAssertGreaterThan(h.publisher.hides, hides)
    }

    func testCloseDismissesWithoutCommitting() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        let typed = try h.type("ni")
        h.fail(try h.wakeRank())
        try h.continueWith("原创后缀")
        h.coordinator.dismissContinuation()
        XCTAssertNil(h.coordinator.ready)
        let refreshed = try h.press { .moveSelection(delta: 0, nowMs: $0) }
        XCTAssertNil(refreshed.commit)
        XCTAssertEqual(refreshed.markedText, typed.markedText, "关闭不改变组成")
    }

    func testAIDisabledNeverWakesOrDispatches() throws {
        let h = try TrackBHarness(test: self, continuation: true, local: false)
        try h.type("ni")
        h.clock.now += 200
        h.timers.fireAll()
        XCTAssertTrue(h.provider.ranks.isEmpty)
        XCTAssertTrue(h.provider.continuations.isEmpty)
    }

    func testEveryEventTheCoordinatorSendsIsAcceptedByRust() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        h.fail(try h.wakeRank())
        try h.continueWith("原创后缀")
        h.coordinator.dismissContinuation()
        let committed = try h.press { .space(nowMs: $0) }
        h.coordinator.committed(frameGeneration: committed.generation, outcome: .unknown)
        h.coordinator.secureChanged(true)
        h.coordinator.secureChanged(false)
        h.coordinator.reset()
        h.coordinator.deactivate()
        XCTAssertEqual(h.coordinator.rejectedEvents, 0, "协调器发出的每个事件都必须通过 Rust 校验")
    }

    func testContinuationPublicationReceiptIsAcceptedAfterAnAccept() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        h.fail(try h.wakeRank())
        try h.continueWith("原创后缀")
        let (record, stamp) = try XCTUnwrap(h.coordinator.ready)
        let accepted = try h.coordinator.acceptContinuation(record, stamp: stamp)
        h.coordinator.recordContinuationPublication(accepted, outcome: .unknown)
        XCTAssertEqual(h.coordinator.rejectedEvents, 0, "ContinuationPublication 回执须被 Rust 接受")
    }

    func testAnEarlyPlatformTimerIsReArmedInsteadOfFiring() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        try h.type("ni")
        h.clock.now += 50
        h.timers.fireAll()
        XCTAssertTrue(h.provider.ranks.isEmpty, "未到 deadline 不得送 Timer")
        XCTAssertEqual(h.timers.pending.count, 1, "早到的平台 Timer 按剩余时间重排")
        _ = try h.wakeRank()
    }

    func testDeactivateCancelsTimersAndHidesTheContinuation() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        h.fail(try h.wakeRank())
        try h.continueWith("原创后缀")
        h.coordinator.deactivate()
        XCTAssertNil(h.coordinator.ready)
        XCTAssertTrue(h.timers.pending.isEmpty)
    }

    func testContinuationPanelPostsTokenBoundAcceptAndCloseOnlyWhileShown() {
        let panel = ContinuationPanelController()
        var actions: [ContinuationPanelAction] = []
        let observer = NotificationCenter.default.addObserver(forName: ContinuationPanelAction.notificationName,
                                                              object: panel, queue: nil) { note in
            if let action = ContinuationPanelAction.action(from: note.userInfo) { actions.append(action) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        panel.performAccept()
        XCTAssertTrue(actions.isEmpty, "未展示时没有可接受的续写")
        panel.show(ContinuationDisplay(prefix: "你", suffix: "好", token: 9), cursorRect: NSRect(x: 100, y: 300,
            width: 1, height: 18), targetScreen: nil)
        panel.performAccept()
        panel.performClose()
        XCTAssertEqual(actions, [.accept(token: 9), .close(token: 9)])
        panel.hide()
        panel.performClose()
        XCTAssertEqual(actions.count, 2, "隐藏后旧 token 不再发布动作")
    }
}
