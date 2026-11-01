import AIHostBridge
import AppKit
import CandidatePanelController
import Foundation
import InputController
import RustHostBridge
import XCTest
import os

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

    /// 独立联想（association / continuation）生产入口已退役：OrderPublished 后不再产生 provider
    /// 续写请求，旧 typed 链路仅保留 decoder 兼容。
    func testPublishedOrderAcknowledgesButNeverRequestsTheRetiredContinuation() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        let request = try h.wakeRank()
        h.succeed(request, order: h.reversedIds(request))
        XCTAssertTrue(h.provider.continuations.isEmpty, "续写派发已退役")
        XCTAssertNil(h.coordinator.ready)
        XCTAssertNil(h.coordinator.visibleContinuationToken)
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

    func testRankFailureKeepsL1WithoutDispatchingTheRetiredContinuation() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        let request = try h.wakeRank()
        let base = h.texts(request)
        h.fail(request)
        XCTAssertTrue(h.provider.continuations.isEmpty, "续写派发已退役")
        XCTAssertTrue(h.publisher.displays.isEmpty)
        XCTAssertNil(h.coordinator.ready)
        let committed = try h.press { .space(nowMs: $0) }
        XCTAssertEqual(committed.commit, base.first, "续写退役后 L1 仍可直接上屏")
    }

    func testFurtherInputKeepsTheRetiredContinuationClosed() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        h.fail(try h.wakeRank())
        XCTAssertTrue(h.provider.continuations.isEmpty)
        let hides = h.publisher.hides
        try h.type("h")
        XCTAssertNil(h.coordinator.ready)
        XCTAssertNil(h.coordinator.visibleContinuationToken)
        XCTAssertEqual(h.publisher.hides, hides, "从未展示则无需隐藏")
    }

    func testCloseDismissesWithoutCommitting() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        let typed = try h.type("ni")
        h.fail(try h.wakeRank())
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
        h.coordinator.dismissContinuation()
        let committed = try h.press { .space(nowMs: $0) }
        h.coordinator.committed(frameGeneration: committed.generation, outcome: .unknown)
        h.coordinator.secureChanged(true)
        h.coordinator.secureChanged(false)
        h.coordinator.reset()
        h.coordinator.deactivate()
        XCTAssertEqual(h.coordinator.rejectedEvents, 0, "协调器发出的每个事件都必须通过 Rust 校验")
    }

    /// 续写生产入口退役：没有请求也就没有可接受的 ready；只断言退役事实，不伪造 ready。
    func testContinuationAcceptSeamHasNoProductionProducer() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        h.fail(try h.wakeRank())
        XCTAssertTrue(h.provider.continuations.isEmpty, "续写派发已退役")
        XCTAssertNil(h.coordinator.ready, "无生产 ready 可接受")
        XCTAssertEqual(h.coordinator.rejectedEvents, 0)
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
        h.coordinator.deactivate()
        XCTAssertNil(h.coordinator.ready)
        XCTAssertTrue(h.timers.pending.isEmpty)
    }

    func testContinuationPanelPostsTokenBoundAcceptAndCloseOnlyWhileShown() {
        let panel = ContinuationPanelController(presentation: .headless)
        let actions = OSAllocatedUnfairLock(initialState: [ContinuationPanelAction]())
        let observer = NotificationCenter.default.addObserver(forName: ContinuationPanelAction.notificationName,
                                                              object: panel, queue: nil) { note in
            if let action = ContinuationPanelAction.action(from: note.userInfo) {
                actions.withLock { $0.append(action) }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        panel.performAccept()
        XCTAssertTrue(actions.withLock { $0.isEmpty }, "未展示时没有可接受的续写")
        panel.show(ContinuationDisplay(prefix: "你", suffix: "好", token: 9), cursorRect: NSRect(x: 100, y: 300,
            width: 1, height: 18), targetScreen: nil)
        panel.performAccept()
        panel.performClose()
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(panel.current, ContinuationDisplay(prefix: "你", suffix: "好", token: 9))
        XCTAssertEqual(actions.withLock { $0 }, [.accept(token: 9), .close(token: 9)])
        panel.hide()
        panel.performClose()
        XCTAssertEqual(actions.withLock { $0.count }, 2, "隐藏后旧 token 不再发布动作")
    }
}
