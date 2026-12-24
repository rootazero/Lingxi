import Dispatch
import Foundation
import HostSupport
import RustHostBridge
import XCTest

/// 记录调用的 fake 后端（不触碰任何 C 符号）。
private final class FakeBackend: HostBackend {
    enum Failure: Error { case boom }

    private let lock = NSLock()
    private var _destroyed = false
    private var _learningEnabled = true
    private var _active = 0
    private var _maxActive = 0
    private var _processCalls: [SemanticEvent] = []
    private var _maintainCalls: [UInt64] = []

    var processResult: Result<FrameSnapshot, Error> = .success(FrameSnapshot.fixture())
    var maintainResult: Result<FrameSnapshot, Error> = .success(FrameSnapshot.fixture())
    var persistError: Error?
    var sliceResult: Result<CandidateSliceSnapshot, Error> = .success(CandidateSliceSnapshot.fixture())
    var viewResult: Result<FrameSnapshot, Error> = .success(FrameSnapshot.fixture())
    var selectL2Result: Result<FrameSnapshot, Error> = .success(FrameSnapshot.fixture())
    var trace: [String] = []

    var destroyed: Bool { lock.withLock { _destroyed } }
    var learningEnabled: Bool { lock.withLock { _learningEnabled } }
    var maxActive: Int { lock.withLock { _maxActive } }
    var processCalls: [SemanticEvent] { lock.withLock { _processCalls } }
    var maintainCalls: [UInt64] { lock.withLock { _maintainCalls } }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        try enter()
        defer { exit() }
        lock.withLock { _processCalls.append(event) }
        return try processResult.get()
    }

    func persist() throws {
        if let persistError { throw persistError }
    }

    func maintain(nowMs: UInt64) throws -> FrameSnapshot {
        lock.withLock { _maintainCalls.append(nowMs) }
        return try maintainResult.get()
    }

    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        lock.withLock { trace.append("query") }
        return try sliceResult.get()
    }

    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        lock.withLock { trace.append("setView") }
        return try viewResult.get()
    }

    /// 测试事务时使用；fake 的新接口也是显式实现，避免默认空实现掩盖缺口。
    func selectForTest() {
        lock.withLock { trace.append("select") }
    }

    func setLearningEnabled(_ enabled: Bool) {
        lock.withLock { _learningEnabled = enabled }
    }

    /// L2 选词记录 token/generation 并回放配置结果；用于验证门面转发。
    func selectL2Candidate(tokenID: UInt64, generation: UInt64) throws -> FrameSnapshot {
        lock.withLock { trace.append("selectL2:\(tokenID):\(generation)") }
        return try selectL2Result.get()
    }

    func destroy() {
        lock.withLock { _destroyed = true }
    }

    private func enter() throws {
        lock.lock()
        _active += 1
        _maxActive = max(_maxActive, _active)
        lock.unlock()
        Thread.sleep(forTimeInterval: 0.001)
    }

    private func exit() {
        lock.lock()
        _active -= 1
        lock.unlock()
    }
}

extension CandidateSliceSnapshot {
    static func fixture(
        generation: UInt64 = 1,
        total: UInt32 = 1,
        actualStart: UInt32 = 0,
        items: [CandidateItem] = [],
        hasMore: Bool = false
    ) -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(
            generation: generation,
            sessionId: 1,
            total: total,
            actualStart: actualStart,
            items: items,
            hasMore: hasMore
        )
    }
}

extension FrameSnapshot {
    static func fixture(
        generation: UInt64 = 1,
        preedit: [PreeditSegment] = [],
        candidates: [CandidateItem] = [],
        windowStart: UInt32 = 0,
        highlight: UInt32 = 0,
        displayPinyin: String? = nil,
        commit: String? = nil,
        persistHint: UInt32 = 0,
        error: FrameError? = nil
    ) -> FrameSnapshot {
        FrameSnapshot(
            generation: generation,
            sessionId: 1,
            preedit: preedit,
            candidates: candidates,
            windowStart: windowStart,
            highlight: highlight,
            displayPinyin: displayPinyin,
            commit: commit,
            hasMore: false,
            truncated: false,
            persistHint: persistHint,
            error: error
        )
    }
}

/// 桥接门面：事件转发、错误传播、队列串行化、生命周期。
final class RustHostBridgeTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.bridge.queue")

    func testProcessForwardsEventAndReturnsFrame() {
        let backend = FakeBackend()
        backend.processResult = .success(.fixture(generation: 7))
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        let frame = bridge.process(.char(0x61, nowMs: 5))
        XCTAssertEqual(frame?.generation, 7)
        XCTAssertEqual(backend.processCalls, [.char(0x61, nowMs: 5)])
    }

    func testProcessReturnsNilWhenBackendThrows() {
        let backend = FakeBackend()
        backend.processResult = .failure(FakeBackend.Failure.boom)
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        XCTAssertNil(bridge.process(.enter(nowMs: 1)))
    }

    func testBridgeErrorShowsItsOwnDescription() {
        let error: any Error = BridgeError.from(status: BridgeStatus.invalidUtf8, stage: BridgeStage.config)
        XCTAssertEqual(error.localizedDescription, "非 UTF-8 编码")
    }

    func testPersistPropagatesBridgeError() {
        let backend = FakeBackend()
        backend.persistError = BridgeError(status: BridgeStatus.internalError, stage: BridgeStage.persist, detail: "落盘失败")
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        XCTAssertThrowsError(try bridge.persist()) { error in
            XCTAssertEqual((error as? BridgeError)?.stage, BridgeStage.persist)
        }
    }

    func testMaintainForwardsNowMs() {
        let backend = FakeBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        _ = bridge.maintain(nowMs: 4242)
        XCTAssertEqual(backend.maintainCalls, [4242])
    }

    func testSetLearningEnabledForwards() {
        let backend = FakeBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        bridge.setLearningEnabled(false)
        XCTAssertFalse(backend.learningEnabled)
    }

    func testDeinitCallsDestroy() {
        let backend = FakeBackend()
        var bridge: RustHostBridge? = RustHostBridge(config: config(), queue: queue, backend: backend)
        XCTAssertFalse(backend.destroyed)
        _ = bridge  // Silence "never read" warning; deinit is the point
        bridge = nil
        XCTAssertTrue(backend.destroyed)
    }

    /// 从宿主队列内部调用不得死锁（performOnQueue 的重入检测）。
    func testCallFromHostQueueDoesNotDeadlock() {
        let backend = FakeBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)
        var result: FrameSnapshot?
        queue.sync {
            result = bridge.process(.char(0x61, nowMs: 1))
        }
        XCTAssertEqual(result?.generation, 1)
    }

    private func config() -> HostConfig {
        HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 9, scheme: HostConfig.schemeQuanpin)
    }
}

/// 门面转发 L2 选词：参数原样到达 backend，失败向上抛。
final class RustHostBridgeL2SelectionTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.bridge.l2.queue")

    func testSelectL2CandidateForwardsTokenAndGeneration() throws {
        let backend = FakeBackend()
        backend.selectL2Result = .success(.fixture(generation: 9, commit: "你"))
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        let frame = try bridge.selectL2Candidate(tokenID: 0xDEAD_BEEF, generation: 8)

        XCTAssertEqual(frame.generation, 9)
        XCTAssertEqual(frame.commit, "你")
        XCTAssertEqual(backend.trace, ["selectL2:3735928559:8"])
    }

    func testSelectL2CandidatePropagatesStale() {
        let backend = FakeBackend()
        backend.selectL2Result = .failure(
            BridgeError.from(status: BridgeStatus.staleResult, stage: BridgeStage.frame)
        )
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        XCTAssertThrowsError(try bridge.selectL2Candidate(tokenID: 1, generation: 1)) { error in
            XCTAssertEqual((error as? BridgeError)?.status, BridgeStatus.staleResult)
        }
    }

    /// 未实现该入口的 backend ⇒ 默认实现 fail-closed（internalError + abi）。
    func testDefaultSelectL2CandidateFailsClosed() {
        let backend = DefaultL2Backend()
        XCTAssertThrowsError(try backend.selectL2Candidate(tokenID: 1, generation: 1)) { error in
            XCTAssertEqual((error as? BridgeError)?.status, BridgeStatus.internalError)
            XCTAssertEqual((error as? BridgeError)?.stage, BridgeStage.abi)
        }
    }

    private func config() -> HostConfig {
        HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 9, scheme: HostConfig.schemeQuanpin)
    }
}

/// 只实现协议必需项的最小 backend：验证 `selectL2Candidate` 的默认实现。
private final class DefaultL2Backend: HostBackend {
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { FrameSnapshot.fixture() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { FrameSnapshot.fixture() }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot.fixture()
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        FrameSnapshot.fixture()
    }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

/// 纯消费闸门（boundary no-op / stale / recoverable error）。
final class FrameGateTests: XCTestCase {
    func testFirstFrameIsConsumed() {
        var gate = FrameGate()
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 1)))
    }

    func testSameGenerationIsNotConsumed() {
        var gate = FrameGate()
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 1)))
        XCTAssertFalse(gate.shouldConsume(.fixture(generation: 1)))
        XCTAssertEqual(gate.trackedGeneration, 1)
    }

    func testNewGenerationIsConsumed() {
        var gate = FrameGate()
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 3)))
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 4)))
    }

    func testErrorFrameIsNotConsumedAndResets() {
        var gate = FrameGate()
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 5)))
        let error = FrameError(stage: BridgeStage.event, code: BridgeStatus.internalError, recoverable: true, userVisible: false, detail: "x")
        XCTAssertFalse(gate.shouldConsume(.fixture(generation: 6, error: error)))
        XCTAssertNil(gate.trackedGeneration)
        // 错误复位后，即便世代与之前相同也视为新帧并消费。
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 5)))
    }

    func testResetSeedsBaselineAndSuppressesUnchangedGeneration() {
        var gate = FrameGate()
        _ = gate.shouldConsume(.fixture(generation: 2))
        // Reset 返回 frame.generation == 7 ⇒ 以此为新基线。
        gate.reset(to: .fixture(generation: 7))
        XCTAssertEqual(gate.trackedGeneration, 7)
        // 紧随其后、状态未变的同世代帧不得消费（I1 核心）。
        XCTAssertFalse(gate.shouldConsume(.fixture(generation: 7)))
        // 世代真正推进才消费。
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 8)))
    }

    func testNilResetLeavesNoBaselineButStillRejectsErrors() {
        var gate = FrameGate()
        _ = gate.shouldConsume(.fixture(generation: 4))
        // Reset 入口非 OK（返回 nil）⇒ 清空基线，不静默当作「无变化」。
        gate.reset(to: nil)
        XCTAssertNil(gate.trackedGeneration)
        // 后续错误帧仍被明确拒绝；nil 帧不会进入闸门消费路径。
        let error = FrameError(stage: BridgeStage.event, code: BridgeStatus.internalError, recoverable: true, userVisible: false, detail: "x")
        XCTAssertFalse(gate.shouldConsume(.fixture(generation: 9, error: error)))
        XCTAssertNil(gate.trackedGeneration)
    }

    func testResetClearsTrackedGeneration() {
        var gate = FrameGate()
        _ = gate.shouldConsume(.fixture(generation: 2))
        gate.reset()
        XCTAssertNil(gate.trackedGeneration)
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 2)))
    }
}

/// 候选高亮：绝对 highlight 与窗口相对行号的转换（C1）。
final class FrameSnapshotHighlightTests: XCTestCase {
    private func candidates(_ count: Int) -> [CandidateItem] {
        (0..<count).map { CandidateItem(text: "c\($0)", keySpan: 1, kind: .word, source: .static) }
    }

    func testHighlightedRowIsWindowRelative() {
        let frame = FrameSnapshot.fixture(
            candidates: candidates(4),
            windowStart: 5,
            highlight: 7
        )
        // highlight 是绝对下标 7，windowStart 是 5 ⇒ 相对行 2。
        XCTAssertEqual(frame.highlightedRow, 2)
        XCTAssertTrue(frame.isHighlighted(row: 2))
        XCTAssertFalse(frame.isHighlighted(row: 7))
        XCTAssertFalse(frame.isHighlighted(row: 0))
    }

    func testHighlightUnderflowIsSafeAndNotHighlighted() {
        // highlight < windowStart（无符号下溢）⇒ 不得崩，且无可高亮行。
        let frame = FrameSnapshot.fixture(candidates: candidates(3), windowStart: 5, highlight: 2)
        XCTAssertNil(frame.highlightedRow)
        XCTAssertFalse(frame.isHighlighted(row: 2))
    }

    func testHighlightOutOfWindowIsNotHighlighted() {
        // highlight 超出本窗口候选数 ⇒ 无可高亮行。
        let frame = FrameSnapshot.fixture(candidates: candidates(3), windowStart: 5, highlight: 9)
        XCTAssertNil(frame.highlightedRow)
    }

    func testEmptyCandidatesHasNoHighlightedRow() {
        let frame = FrameSnapshot.fixture(candidates: [], windowStart: 5, highlight: 7)
        XCTAssertNil(frame.highlightedRow)
    }
}

/// 帧值契约：Committed 段绝不作为 marked text（§7.1）。
final class FrameSnapshotContractTests: XCTestCase {
    func testMarkedTextExcludesCommitted() {
        let frame = FrameSnapshot.fixture(preedit: [
            PreeditSegment(text: "ni", kind: .pending),
            PreeditSegment(text: "hao", kind: .raw),
            PreeditSegment(text: "已上屏", kind: .committed)
        ])
        XCTAssertEqual(frame.markedText, "nihao")
    }

    func testPanelEchoIncludesAllSegments() {
        let frame = FrameSnapshot.fixture(preedit: [
            PreeditSegment(text: "ni", kind: .pending),
            PreeditSegment(text: "已上屏", kind: .committed)
        ])
        XCTAssertEqual(frame.panelEchoText, "ni已上屏")
    }

    /// 旧后端没有 getter ⇒ `displayPinyin == nil` ⇒ 回退到全部 preedit 段。
    func testPanelEchoFallsBackToRawPreeditWithoutGetter() {
        let frame = FrameSnapshot.fixture(preedit: [
            PreeditSegment(text: "ni", kind: .raw),
            PreeditSegment(text: "你", kind: .committed)
        ])
        XCTAssertNil(frame.displayPinyin)
        XCTAssertEqual(frame.panelEchoText, "ni你")
    }

    /// 部分选词：Committed 段原文 + getter 返回的剩余键展示拼音。
    func testPanelEchoConcatenatesCommittedWithDisplayPinyin() {
        let frame = FrameSnapshot.fixture(
            preedit: [
                PreeditSegment(text: "你", kind: .committed),
                PreeditSegment(text: "niha", kind: .raw)
            ],
            displayPinyin: "niha"
        )
        XCTAssertEqual(frame.panelEchoText, "你niha")
        // marked text / raw preedit 仍只来自未提交段。
        XCTAssertEqual(frame.markedText, "niha")
        XCTAssertEqual(frame.preedit.map(\.text), ["你", "niha"])
    }

    /// getter 成功但剩余键为空 ⇒ 只显示 Committed 段（不回退到 raw）。
    func testPanelEchoEmptyDisplayPinyinKeepsOnlyCommitted() {
        let frame = FrameSnapshot.fixture(
            preedit: [PreeditSegment(text: "你", kind: .committed)],
            displayPinyin: ""
        )
        XCTAssertEqual(frame.panelEchoText, "你")
    }

    /// nil 与 "" 语义不同：nil 是「无 getter」，"" 是「getter 成功且已空」。
    func testDisplayPinyinDefaultIsNil() {
        XCTAssertNil(FrameSnapshot.fixture().displayPinyin)
        XCTAssertEqual(FrameSnapshot.fixture(displayPinyin: "").displayPinyin, "")
    }

    /// v2.0 §5.2 / §5.3：双拼下系统 preedit 必须显示 `display_pinyin`，绝不显示
    /// 原始双拼按键。小鹤方案按 `hcde → haode`，按理帧里 `displayPinyin == "haode"`、
    /// preedit.raw == `"hcde"`，`setMarkedText` 拿到的应是 `"haode"`，不是 `"hcde"`。
    /// raw_input 只在回车 / 选词原样上屏时使用（与本 getter 无关）。
    func testMarkedTextPrefersDisplayPinyinOverRawShuangpinKeys() {
        let frame = FrameSnapshot.fixture(
            preedit: [
                PreeditSegment(text: "好的", kind: .committed),
                PreeditSegment(text: "hcde", kind: .pending),
            ],
            displayPinyin: "haode"
        )
        XCTAssertEqual(frame.markedText, "haode", "双拼 preedit 必须使用 display_pinyin（小鹤 hcde → haode），不是原始键 hcde")
        // raw preedit 仍按原样保留，供回车 / 选词时读 `composition.keys` 用。
        XCTAssertEqual(frame.preedit.map(\.text), ["好的", "hcde"])
    }

    /// emoji 是独立本地候选种类（`LX_CAND_KIND_EMOJI = 5`），绝不借用英文 flag。
    func testEmojiCandidateKindIsFiveAndNeverEnglish() {
        XCTAssertEqual(CandidateItem.Kind.emoji.rawValue, 5)
        let emoji = CandidateItem(text: "😄", keySpan: 4, kind: .emoji, source: .owned)
        XCTAssertFalse(emoji.isEnglish)
        XCTAssertEqual(emoji.flags, 0)
    }

    /// 同样在 getter 存在、但无已上屏 Committed 的起始状态下，新输入也应直接走 display_pinyin。
    func testMarkedTextUsesDisplayPinyinWhenNoCommittedSegment() {
        let frame = FrameSnapshot.fixture(
            preedit: [PreeditSegment(text: "hcde", kind: .pending)],
            displayPinyin: "haode"
        )
        XCTAssertEqual(frame.markedText, "haode")
    }
}

/// 生产默认：installedBundle 请求 8 项窗口，同时保留词库优先级与 seed 回退。
final class HostConfigInstalledBundleTests: XCTestCase {
    func testInstalledBundleRequestsEightItemWindow() {
        XCTAssertEqual(HostConfig.installedBundle().pageSize, 8)
    }

    /// 两个本地候选开关默认开启，且各自独立传递关闭值。
    func testLocalCandidateTogglesDefaultOnAndStayIndependent() {
        let plain = HostConfig(dictPath: "/d", learnDir: "", pageSize: 8, scheme: HostConfig.schemeQuanpin)
        XCTAssertTrue(plain.englishCandidatesEnabled)
        XCTAssertTrue(plain.emojiCandidatesEnabled)
        XCTAssertTrue(HostConfig.installedBundle().englishCandidatesEnabled)
        XCTAssertTrue(HostConfig.installedBundle().emojiCandidatesEnabled)

        let noEnglish = HostConfig.installedBundle(englishCandidatesEnabled: false)
        XCTAssertFalse(noEnglish.englishCandidatesEnabled)
        XCTAssertTrue(noEnglish.emojiCandidatesEnabled)
        let noEmoji = HostConfig(dictPath: "/d", learnDir: "", pageSize: 8, scheme: HostConfig.schemeQuanpin,
                                 emojiCandidatesEnabled: false)
        XCTAssertTrue(noEmoji.englishCandidatesEnabled)
        XCTAssertFalse(noEmoji.emojiCandidatesEnabled)
    }

    func testInstalledBundlePrefersDownloadedBaseOverBundledSeed() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        // 下载的 base.lx：<applicationSupport>/Lingxi/dict/base.lx。
        let dictDirectory = support.appendingPathComponent("Lingxi/dict", isDirectory: true)
        try FileManager.default.createDirectory(at: dictDirectory, withIntermediateDirectories: true)
        let base = dictDirectory.appendingPathComponent("base.lx")
        try Data([1]).write(to: base)

        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([2]))

        XCTAssertEqual(
            HostConfig.defaultBase(bundle: bundle, applicationSupportDirectory: support)?.path,
            base.path
        )
        let config = HostConfig.installedBundle(
            bundle: bundle,
            applicationSupportDirectory: support
        )
        XCTAssertEqual(config.dictPath, base.path)
        XCTAssertEqual(config.pageSize, 8)
    }

    func testInstalledBundleUsesBundledFullBaseByDefault() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        let dictDirectory = support.appendingPathComponent("Lingxi/dict", isDirectory: true)
        try FileManager.default.createDirectory(at: dictDirectory, withIntermediateDirectories: true)
        try Data([1]).write(to: dictDirectory.appendingPathComponent("base.lx"))
        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([2]), baseContents: Data([3]))

        let config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)
        XCTAssertEqual(
            config.dictPath,
            bundleRoot.appendingPathComponent("Fixture.bundle/Contents/Resources/base.lx").path
        )
    }

    func testInstalledBundleFallsBackToBundledSeed() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        // 无下载 base.lx，仅 bundle 内置 seed.lx。
        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([2]))
        let seed = bundleRoot.appendingPathComponent("Fixture.bundle/Contents/Resources/seed.lx")

        let config = HostConfig.installedBundle(
            bundle: bundle,
            applicationSupportDirectory: support
        )
        XCTAssertEqual(config.dictPath, seed.path)
        XCTAssertEqual(config.pageSize, 8)
    }

    private static func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 构造一个 `Fixture.bundle/Contents/Resources/seed.lx` 目录布局，返回可用的 `Bundle`。
    private static func makeBundle(
        in root: URL,
        seedContents: Data,
        baseContents: Data? = nil,
        domainContents: Data? = nil
    ) throws -> Bundle {
        let bundlePath = root.appendingPathComponent("Fixture.bundle", isDirectory: true)
        let resources = bundlePath.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try seedContents.write(to: resources.appendingPathComponent("seed.lx"))
        try baseContents?.write(to: resources.appendingPathComponent("base.lx"))
        try domainContents?.write(to: resources.appendingPathComponent("domain.lx"))
        guard let bundle = Bundle(path: bundlePath.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return bundle
    }

    private static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

/// 事件路由边界：引擎事件到达 backend，宿主私有布局事件绝不调用 backend。
final class SemanticEventBridgeRoutingTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.routing.queue")

    /// Tab 归一化后的 `.moveSelection` 必须命中既有 Rust 路径。
    func testMoveSelectionReachesBackend() {
        let backend = FakeBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        let frame = bridge.process(.moveSelection(delta: 1, nowMs: 5))

        XCTAssertEqual(frame?.generation, 1)
        XCTAssertEqual(backend.processCalls, [.moveSelection(delta: 1, nowMs: 5)])
    }

    /// 私有布局事件（`[`/`]`）绝不得进入 bridge；`passthrough` 同理。
    func testPrivateLayoutEventsNeverReachBackend() {
        let backend = FakeBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        XCTAssertNil(bridge.process(.candidateCollapse))
        XCTAssertNil(bridge.process(.candidateExpand))
        XCTAssertNil(bridge.process(.passthrough))
        XCTAssertTrue(backend.processCalls.isEmpty)
    }

    /// 回归：宿主私有事件不可能被编码为有效 `LxEvent`（无 `LX_EV_*` 标签）。
    func testPrivateEventsAreNotFFIEncodable() {
        XCTAssertFalse(SemanticEvent.candidateCollapse.isFFIEncodable)
        XCTAssertFalse(SemanticEvent.candidateExpand.isFFIEncodable)
        XCTAssertFalse(SemanticEvent.passthrough.isFFIEncodable)
        XCTAssertTrue(SemanticEvent.reset(nowMs: 0).isFFIEncodable)
        XCTAssertTrue(SemanticEvent.moveSelection(delta: -1, nowMs: 0).isFFIEncodable)
    }

    private func config() -> HostConfig {
        HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 45, scheme: HostConfig.schemeQuanpin)
    }
}

/// 词库资源选择：下载的 Rime-derived base.lx 优先，bundle seed.lx 回退。
final class HostConfigDictionaryTests: XCTestCase {
    func testDownloadedBaseTakesPrecedenceOverBundledSeed() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("base.lx").path
        let seed = directory.appendingPathComponent("seed.lx").path
        XCTAssertTrue(FileManager.default.createFile(atPath: base, contents: Data([1])))
        XCTAssertTrue(FileManager.default.createFile(atPath: seed, contents: Data([2])))

        XCTAssertEqual(
            HostConfig.dictionaryPath(downloadedBase: base, bundledSeed: seed),
            base
        )
    }

    func testBundledSeedIsUsedWhenDownloadedBaseIsMissing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let seed = directory.appendingPathComponent("seed.lx").path
        XCTAssertTrue(FileManager.default.createFile(atPath: seed, contents: Data([2])))

        XCTAssertEqual(
            HostConfig.dictionaryPath(
                downloadedBase: directory.appendingPathComponent("missing.lx").path,
                bundledSeed: seed
            ),
            seed
        )
    }

    func testMissingDictionariesProduceEmptyPath() {
        XCTAssertEqual(
            HostConfig.dictionaryPath(downloadedBase: nil, bundledSeed: nil),
            ""
        )
    }
}
