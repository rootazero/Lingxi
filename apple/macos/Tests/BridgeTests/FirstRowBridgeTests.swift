import Foundation
import HostSupport
import RustHostBridge
import XCTest

/// 录制型 fake backend：只记录调用的 generation / count，回放配置结果。
/// 不触碰任何 C 符号（真实 `lx_host_set_first_row_count` 的 ABI 由 Rust 侧测试负责）。
private final class FirstRowRecordingBackend: HostBackend {
    enum Failure: Error { case unused }

    private let lock = NSLock()
    private var _trace: [String] = []

    /// `setFirstRowCount` 的回放结果；`false` 模拟 Rust 拒绝（陈旧 generation / count 非法）。
    var setFirstRowResult = true
    /// `promotionView` 的回放结果。
    var promotion: PromotionView?
    /// 记录所有被请求过的 generation（含拒绝路径），证明门面原样转发。
    private var _promotionGenerations: [UInt64] = []

    var trace: [String] { lock.withLock { _trace } }
    var promotionGenerations: [UInt64] { lock.withLock { _promotionGenerations } }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        lock.withLock { _trace.append("process") }
        throw Failure.unused
    }

    func persist() throws {
        lock.withLock { _trace.append("persist") }
    }

    func maintain(nowMs: UInt64) throws -> FrameSnapshot {
        lock.withLock { _trace.append("maintain") }
        throw Failure.unused
    }

    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        lock.withLock { _trace.append("querySlice") }
        throw Failure.unused
    }

    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        lock.withLock { _trace.append("setView") }
        throw Failure.unused
    }

    func setLearningEnabled(_ enabled: Bool) {
        lock.withLock { _trace.append("learning:\(enabled)") }
    }

    func destroy() {
        lock.withLock { _trace.append("destroy") }
    }

    func setFirstRowCount(generation: UInt64, firstRowCount: UInt32) -> Bool {
        lock.withLock { _trace.append("firstRow:\(generation):\(firstRowCount)") }
        return setFirstRowResult
    }

    func promotionView(generation: UInt64) -> PromotionView? {
        lock.withLock {
            _trace.append("promotion:\(generation)")
            _promotionGenerations.append(generation)
        }
        return promotion
    }
}

/// 只实现 `HostBackend` 的**必选**成员：故意不实现 `setFirstRowCount` / `promotionView`，
/// 用来验证协议默认实现是 fail-closed（`false` / `nil`），不谎报能力。
private final class FirstRowMinimalBackend: HostBackend {
    enum Failure: Error { case unused }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot { throw Failure.unused }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { throw Failure.unused }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        throw Failure.unused
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        throw Failure.unused
    }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

/// 首行度量 / promoted L2 视图经真实 ``RustHostBridge`` 门面的转发语义。
final class FirstRowBridgeTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.bridge.firstrow.queue")

    private func config() -> HostConfig {
        HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 9, scheme: HostConfig.schemeQuanpin)
    }

    private func bridge(_ backend: any HostBackend) -> RustHostBridge {
        RustHostBridge(config: config(), queue: queue, backend: backend)
    }

    // MARK: - setFirstRowCount 转发

    func testSetFirstRowCountForwardsGenerationAndCountExactly() {
        let backend = FirstRowRecordingBackend()
        let bridge = bridge(backend)

        XCTAssertTrue(bridge.setFirstRowCount(generation: 42, firstRowCount: 7))
        XCTAssertEqual(backend.trace, ["firstRow:42:7"], "参数必须原样到达 backend，无截断/无附加调用")
    }

    func testSetFirstRowCountForwardsBoundaryValues() {
        let backend = FirstRowRecordingBackend()
        let bridge = bridge(backend)

        XCTAssertTrue(bridge.setFirstRowCount(generation: UInt64.max, firstRowCount: UInt32.max))
        XCTAssertEqual(backend.trace, ["firstRow:\(UInt64.max):\(UInt32.max)"])
    }

    func testSetFirstRowCountPropagatesRejectionWithoutResettingEngine() {
        let backend = FirstRowRecordingBackend()
        backend.setFirstRowResult = false
        backend.promotion = PromotionView(tokenID: 0, l1Index: 2)
        let bridge = bridge(backend)

        XCTAssertFalse(bridge.setFirstRowCount(generation: 9, firstRowCount: 4))
        // 拒绝只是返回值：不得触发 destroy / process / setView 等任何复位动作。
        XCTAssertEqual(backend.trace, ["firstRow:9:4"])

        // 引擎状态未被清空：随后仍能读到同一 generation 的 promotion 视图。
        XCTAssertEqual(bridge.promotionView(generation: 8), PromotionView(tokenID: 0, l1Index: 2))
    }

    func testSetFirstRowCountTrueMeansAcceptedOnly() {
        let backend = FirstRowRecordingBackend()
        backend.setFirstRowResult = true
        let bridge = bridge(backend)

        XCTAssertTrue(bridge.setFirstRowCount(generation: 1, firstRowCount: 1))
        XCTAssertEqual(backend.trace, ["firstRow:1:1"], "接受不等于重排：不得追加查询/视图调用")
    }

    // MARK: - promotionView 转发

    func testPromotionViewForwardsExactGeneration() {
        let backend = FirstRowRecordingBackend()
        let bridge = bridge(backend)

        XCTAssertNil(bridge.promotionView(generation: UInt64.max))
        XCTAssertEqual(backend.promotionGenerations, [UInt64.max])
        XCTAssertEqual(backend.trace, ["promotion:\(UInt64.max)"], "只读 getter 不得触发其它后端调用")
    }

    func testPromotionViewReturnsNilWhenBackendHasNoPromotion() {
        let backend = FirstRowRecordingBackend()
        backend.promotion = nil
        let bridge = bridge(backend)

        XCTAssertNil(bridge.promotionView(generation: 3))
        XCTAssertEqual(backend.promotionGenerations, [3])
    }

    /// L1 目标：`tokenID == 0`（无 L2 token）+ 具体 L1 下标。
    func testPromotionViewSurfacesExistingL1Target() throws {
        let backend = FirstRowRecordingBackend()
        backend.promotion = PromotionView(tokenID: 0, l1Index: 3)
        let bridge = bridge(backend)

        let view = try XCTUnwrap(bridge.promotionView(generation: 11))
        XCTAssertEqual(view, PromotionView(tokenID: 0, l1Index: 3))
        XCTAssertFalse(view.isL2Token)
        XCTAssertTrue(view.isExistingL1Candidate)
    }

    /// L2 token 目标：`l1Index == UInt32.max` 表示不是既有 L1 候选。
    func testPromotionViewSurfacesL2TokenTarget() throws {
        let backend = FirstRowRecordingBackend()
        backend.promotion = PromotionView(tokenID: 0xDEAD_BEEF, l1Index: UInt32.max)
        let bridge = bridge(backend)

        let view = try XCTUnwrap(bridge.promotionView(generation: 12))
        XCTAssertEqual(view, PromotionView(tokenID: 0xDEAD_BEEF, l1Index: UInt32.max))
        XCTAssertTrue(view.isL2Token)
        XCTAssertFalse(view.isExistingL1Candidate)
    }

    /// 哨兵边界绝不能靠下标猜测：0 是合法 L1 下标，`UInt32.max` 才是「非 L1」。
    func testPromotionViewSentinelsAreNotGuessed() throws {
        let backend = FirstRowRecordingBackend()
        let bridge = bridge(backend)

        backend.promotion = PromotionView(tokenID: 1, l1Index: 0)
        let firstL1 = try XCTUnwrap(bridge.promotionView(generation: 1))
        XCTAssertTrue(firstL1.isExistingL1Candidate, "l1Index 0 是首个 L1 候选，不是哨兵")
        XCTAssertTrue(firstL1.isL2Token)

        backend.promotion = PromotionView(tokenID: 0, l1Index: UInt32.max)
        let noTarget = try XCTUnwrap(bridge.promotionView(generation: 1))
        XCTAssertFalse(noTarget.isL2Token)
        XCTAssertFalse(noTarget.isExistingL1Candidate)
    }

    func testPromotionViewIsIndependentOfFirstRowCountRejection() throws {
        let backend = FirstRowRecordingBackend()
        backend.setFirstRowResult = false
        backend.promotion = PromotionView(tokenID: 5, l1Index: UInt32.max)
        let bridge = bridge(backend)

        XCTAssertFalse(bridge.setFirstRowCount(generation: 2, firstRowCount: 0))
        let view = try XCTUnwrap(bridge.promotionView(generation: 2))
        XCTAssertEqual(view, PromotionView(tokenID: 5, l1Index: UInt32.max))
        XCTAssertEqual(backend.trace, ["firstRow:2:0", "promotion:2"])
    }

    // MARK: - 协议默认实现（无能力 ⇒ fail-closed）

    func testDefaultImplementationReportsNoCapability() {
        let backend = FirstRowMinimalBackend()
        let bridge = bridge(backend)

        XCTAssertFalse(bridge.setFirstRowCount(generation: 1, firstRowCount: 9),
                       "未实现的后端不得谎报「已接受」")
        XCTAssertNil(bridge.promotionView(generation: 1),
                     "未实现的后端不得伪造 promotion 视图")
    }
}
