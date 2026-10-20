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
        XCTAssertEqual(continuation.anchor.candidate.text, top)
        XCTAssertEqual(continuation.anchor.expected_commit, top)
    }

    func testPublicationFailureClosesTheCohortWithoutAContinuation() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        h.publisher.failsPublication = true
        let composing = try h.type("ni")
        let request = try h.wakeRank()
        let base = h.texts(request)
        h.succeed(request, order: h.reversedIds(request))
        XCTAssertTrue(h.provider.continuations.isEmpty, "发布失败终态关闭 cohort，不派发续写、不重试")
        let recovered = try XCTUnwrap(h.publisher.recovered.last)
        XCTAssertEqual(recovered.candidates.prefix(base.count).map(\.text), base, "恢复 hook 必须在 Rust Reset 之后")
        XCTAssertEqual(recovered.preedit, composing.preedit, "不清组成、不丢 marked text")
        XCTAssertNil(recovered.commit, "恢复不得重放上屏")
        XCTAssertGreaterThan(recovered.generation, composing.generation)
        XCTAssertEqual(recovered.windowStart, 0)
        XCTAssertEqual(recovered.highlight, 0)
        let committed = try h.press { .space(nowMs: $0) }
        XCTAssertEqual(committed.commit, base.first, "发布失败后 Rust display→base 必须回到当前 L1 顺序")
    }

    func testPublicationFailureRestoresNumberSelectionAndPartialComposition() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        let all = try h.type("nihao")
        let ni = try XCTUnwrap(all.candidates.firstIndex { $0.text == "你" })
        let partial = try h.press { .select(index: UInt32(ni), nowMs: $0) }
        XCTAssertNil(partial.commit)
        XCTAssertTrue(partial.preedit.contains { $0.kind == .committed && $0.text == "你" })
        h.coordinator.compositionChanged(.key(.otherMutation), frameGeneration: partial.generation)
        let request = try h.wakeRank()
        let base = h.texts(request)
        XCTAssertGreaterThanOrEqual(base.count, 2)
        h.publisher.failsPublication = true
        h.succeed(request, order: h.reversedIds(request))
        let recovered = try XCTUnwrap(h.publisher.recovered.last)
        XCTAssertEqual(recovered.preedit, partial.preedit, "已选片段与剩余键不丢")
        XCTAssertEqual(recovered.markedText, partial.markedText)
        XCTAssertEqual(recovered.candidates.prefix(base.count).map(\.text), base)
        XCTAssertNil(recovered.commit)
        let committed = try h.press { .select(index: 1, nowMs: $0) }
        XCTAssertEqual(committed.commit, "你" + base[1], "数字沿恢复后的 L1 下标提交")
    }

    func testPreflightFailureAfterAPreviousInstallRestoresTheDisplayedL1Order() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        let composing = try h.type("ni")
        let request = try h.wakeRank()
        let base = h.texts(request)
        h.succeed(request, order: h.reversedIds(request))
        XCTAssertEqual(try XCTUnwrap(h.publisher.published.last).candidates.map(\.text), Array(base.reversed()))
        let prepared = try XCTUnwrap(h.publisher.preparations.last)
        // 在 owned batch 消费边界注入滞留的 RankPrepared：Rust 已有上一轮成功安装。
        // 不伪造第二次 Provider / wake；只复现发布面在该状态下的 preflight 失败。
        h.publisher.allowsInstall = false
        let id = prepared.prepared_stamp.identity
        h.coordinator.route(OwnedAIBatch(identity: id, effects: [
            .rankPrepared(identity: id, arg0: 0, arg1: id.publication_revision, payload: prepared.order)
        ]), now_ms: h.clock.now)
        let recovered = try XCTUnwrap(h.publisher.recovered.last)
        XCTAssertEqual(recovered.candidates.map(\.text), base)
        XCTAssertEqual(recovered.preedit, composing.preedit)
        XCTAssertNil(recovered.commit)
        XCTAssertEqual(h.publisher.published.count, 1, "preflight 失败不再次安装或发布 AI 排序")
        XCTAssertEqual(try h.press { .space(nowMs: $0) }.commit, base.first)
    }

    func testFailedRecoveryHidesStaleCandidatesWithoutClearingComposition() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        let composing = try h.type("ni")
        let request = try h.wakeRank()
        h.publisher.failsPublication = true
        h.publisher.recoverPublication = { nil }
        h.succeed(request, order: h.reversedIds(request))
        XCTAssertEqual(h.publisher.recoveryHides, 1, "无合法恢复帧时旧 UI 不可点击")
        XCTAssertTrue(h.publisher.recovered.isEmpty)
        let refreshed = try h.press { .moveSelection(delta: 0, nowMs: $0) }
        XCTAssertEqual(refreshed.preedit, composing.preedit)
        XCTAssertNil(refreshed.commit)
        XCTAssertEqual(try h.press { .space(nowMs: $0) }.commit, h.texts(request).first)
    }

    func testSecureInputAppearingDuringRankHidesRecoveryWithoutAnInputEvent() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        let composing = try h.type("ni")
        let request = try h.wakeRank()
        // 平台策略先变化，不发送按键或 SecureChanged；发布面必须读当前策略。
        h.publisher.isSecureInput = true
        h.succeed(request, order: h.reversedIds(request))
        XCTAssertTrue(h.publisher.published.isEmpty)
        XCTAssertTrue(h.publisher.recovered.isEmpty, "安全输入期间不得重新展示候选")
        XCTAssertEqual(h.publisher.recoveryHides, 1)
        XCTAssertTrue(h.provider.continuations.isEmpty)
        let frame = try h.press { .moveSelection(delta: 0, nowMs: $0) }
        XCTAssertEqual(frame.preedit, composing.preedit, "隐藏 UI 不清组成")
        XCTAssertNil(frame.commit)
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
