import Dispatch
import HostSupport
import XCTest
import os

/// ``SecureInputPolicy`` 纯策略测试（spec §7.3）。
///
/// 四条不变量：本地输入恒可用、网络恒关闭、安全输入关闭学习、安全输入抑制面板文本。
final class SecureInputPolicyTests: XCTestCase {

    func testSecureInputStillAllowsLocalInput() {
        let policy = SecureInputPolicy(isSecureEventInput: true)
        XCTAssertTrue(policy.localInputAvailable)
    }

    func testSecureInputDisablesLearningAndPanelText() {
        let policy = SecureInputPolicy(isSecureEventInput: true)
        XCTAssertFalse(policy.learningEnabled)
        XCTAssertFalse(policy.panelShowsCompositionText)
    }

    func testNetworkIsNeverAllowed() {
        XCTAssertFalse(SecureInputPolicy(isSecureEventInput: true).networkAllowed)
        XCTAssertFalse(SecureInputPolicy(isSecureEventInput: false).networkAllowed)
    }

    func testNonSecureContextRestoresLearningAndPanelText() {
        let policy = SecureInputPolicy(isSecureEventInput: false)
        XCTAssertTrue(policy.localInputAvailable)
        XCTAssertTrue(policy.learningEnabled)
        XCTAssertTrue(policy.panelShowsCompositionText)
        XCTAssertFalse(policy.networkAllowed)
    }
}

/// ``SemanticEvent`` 路由分类（spec §5）：引擎 / 私有面板 / 交还目标应用。
///
/// 这是 `InputController` 在 bridge 之前的唯二分派依据——只有 ``.engine`` 允许
/// 进入 Rust；宿主私有事件不可能成为有效 `LxEvent`。
final class SemanticEventRouteTests: XCTestCase {
    func testEngineEventsRouteToBridge() {
        XCTAssertEqual(SemanticEvent.char(0x61, nowMs: 0).route, .engine)
        XCTAssertEqual(SemanticEvent.backspace(nowMs: 0).route, .engine)
        XCTAssertEqual(SemanticEvent.space(nowMs: 0).route, .engine)
        XCTAssertEqual(SemanticEvent.enter(nowMs: 0).route, .engine)
        XCTAssertEqual(SemanticEvent.escape(nowMs: 0).route, .engine)
        XCTAssertEqual(SemanticEvent.reset(nowMs: 0).route, .engine)
        XCTAssertEqual(SemanticEvent.select(index: 2, nowMs: 0).route, .engine)
        XCTAssertEqual(SemanticEvent.moveSelection(delta: 1, nowMs: 0).route, .engine)
        XCTAssertEqual(SemanticEvent.movePage(delta: -1, nowMs: 0).route, .engine)
    }

    func testPassthroughRoutesBackToApplication() {
        XCTAssertEqual(SemanticEvent.passthrough.route, .passthrough)
    }

    func testPrivateLayoutEventsRouteToPanelPath() {
        XCTAssertEqual(SemanticEvent.candidateCollapse.route, .panel(.collapse))
        XCTAssertEqual(SemanticEvent.candidateExpand.route, .panel(.expand))
    }

    /// 只有引擎事件可编码为有效 `LxEvent`。
    func testOnlyEngineEventsAreFFIEncodable() {
        XCTAssertTrue(SemanticEvent.escape(nowMs: 0).isFFIEncodable)
        XCTAssertFalse(SemanticEvent.passthrough.isFFIEncodable)
        XCTAssertFalse(SemanticEvent.candidateCollapse.isFFIEncodable)
        XCTAssertFalse(SemanticEvent.candidateExpand.isFFIEncodable)
    }
}

/// ``HostExecutionContext`` 专用串行队列测试（决策 D1）。
final class HostExecutionContextTests: XCTestCase {

    func testSyncReturnsBodyValue() {
        let value = HostExecutionContext.shared.sync { 41 + 1 }
        XCTAssertEqual(value, 42)
    }

    func testSyncRethrowsBodyError() {
        struct Boom: Error {}
        XCTAssertThrowsError(try HostExecutionContext.shared.sync { throw Boom() })
    }

    func testAssertCurrentPassesOnHostQueue() {
        // 在宿主队列上断言「当前是宿主队列」不得触发 dispatch precondition。
        HostExecutionContext.shared.sync {
            HostExecutionContext.shared.assertCurrent()
        }
    }

    /// 串行探针：多个并发提交者在同一队列上的最大并发执行数必须为 1。
    ///
    /// 这是 D1 的核心证据——宿主状态（ClientSession / RustHostBridge）只在
    /// 该队列上被访问，串行队列保证不会有两个块同时进入临界区。
    func testSyncSerializesConcurrentSubmitters() {
        let iterations = 128
        let state = OSAllocatedUnfairLock(initialState: Probe())

        DispatchQueue.concurrentPerform(iterations: iterations) { _ in
            HostExecutionContext.shared.sync {
                state.withLock { probe in
                    probe.inFlight += 1
                    probe.maxInFlight = max(probe.maxInFlight, probe.inFlight)
                }
                // 制造一个可观察的重叠窗口：若队列非串行，inFlight 会 > 1。
                var sink = 0
                for value in 0..<2_000 { sink &+= value }
                XCTAssertNotEqual(sink, Int.min)
                state.withLock { probe in
                    probe.inFlight -= 1
                    probe.completed += 1
                }
            }
        }

        let result = state.withLock { $0 }
        XCTAssertEqual(result.maxInFlight, 1, "宿主队列必须是串行的（maxInFlight 应为 1）")
        XCTAssertEqual(result.completed, iterations)
        XCTAssertEqual(result.inFlight, 0)
    }

    private struct Probe: Sendable {
        var inFlight = 0
        var maxInFlight = 0
        var completed = 0
    }
}
