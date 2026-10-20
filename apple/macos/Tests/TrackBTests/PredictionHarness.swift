import AIHostBridge
import CandidatePanelController
import Foundation
import HostSupport
import InputController
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// 注入时钟：协调器与桥接共用，测试显式推进。
@MainActor
final class TestClock {
    var now: UInt64 = 10
}

/// 手动 Timer：记录排程，测试显式触发（不依赖真实时间）。
@MainActor
final class ManualTimers: TrackBTimerScheduling {
    private(set) var pending: [@MainActor () -> Void] = []

    func schedule(after milliseconds: UInt64, fire: @escaping @MainActor () -> Void) { pending.append(fire) }
    func cancelAll() { pending.removeAll() }

    /// 触发当前全部排程（触发期间新排程的留待下次）。
    func fireAll() {
        let due = pending
        pending.removeAll()
        due.forEach { $0() }
    }
}

/// 同步记录 Provider 派发（替代物理 FM；结果由测试经 coordinator.deliver 投递）。
final class RecordingProvider: @unchecked Sendable {
    private let lock = NSLock()
    private var rankRequests: [OwnedRankRequestV2] = []
    private var continuationRequests: [OwnedContinuationRequestV2] = []
    private var cancelled: [AIRequestStamp] = []

    var ranks: [OwnedRankRequestV2] { lock.withLock { rankRequests } }
    var continuations: [OwnedContinuationRequestV2] { lock.withLock { continuationRequests } }
    var cancels: [AIRequestStamp] { lock.withLock { cancelled } }

    var port: TrackBProviderPort {
        TrackBProviderPort(
            rank: { request in self.lock.withLock { self.rankRequests.append(request) } },
            continuation: { request in self.lock.withLock { self.continuationRequests.append(request) } },
            cancel: { stamp in self.lock.withLock { self.cancelled.append(stamp) } },
            revoke: { _ in }
        )
    }
}

/// 发布面替身：记录展示帧与续写；可模拟几何预构建失败或发布失败。
@MainActor
final class FakePublisher: TrackBPublishing {
    var allowsInstall = true
    var failsPublication = false
    var isSecureInput = false
    var recoverPublication: (() -> FrameSnapshot?)?
    private(set) var preparations: [OwnedPreparedOrder] = []
    private(set) var recovered: [FrameSnapshot] = []
    private(set) var recoveryHides = 0
    private(set) var published: [FrameSnapshot] = []
    private(set) var displays: [ContinuationDisplay] = []
    private(set) var hides = 0

    func canPublishInstalledOrder(_ prepared: OwnedPreparedOrder) -> Bool {
        preparations.append(prepared)
        return allowsInstall && SecureInputPolicy(isSecureEventInput: isSecureInput).panelShowsCompositionText
    }

    func publishInstalledFrame(_ frame: FrameSnapshot) -> TrackBPublication? {
        guard !failsPublication,
              SecureInputPolicy(isSecureEventInput: isSecureInput).panelShowsCompositionText else { return nil }
        published.append(frame)
        // 几何版本由协调器自持（复核 H1）：发布面只报告实际展示帧。
        return TrackBPublication(frameGeneration: frame.generation)
    }

    func resetAfterPublicationFailure() {
        guard let frame = recoverPublication?(), frame.error == nil, (frame.commit ?? "").isEmpty,
              SecureInputPolicy(isSecureEventInput: isSecureInput).panelShowsCompositionText else {
            recoveryHides += 1
            return
        }
        recovered.append(frame)
    }


    // V1 专用夹具明确不提供 V2 测量/发布/选择授权。
    func canPublishV2Order(_ prepared: OwnedPreparedOrderV2, geometryRevision: UInt64) -> Bool { false }
    func publishV2Order(_ publication: V2Publication, frame: FrameSnapshot) -> Bool { false }
    func clearV2Order(_ reason: V2PublicationClearReason) {}
    func currentV2Publication() -> V2Publication? { nil }
    func initialV2PageCount() -> UInt32? { nil }
    func measureV2Preview(_ preview: OwnedDisplayPreviewV2) -> UInt32? { nil }

    // MARK: - L2 overlay 发布面（选择/一次性语义回归用）
    private(set) var publishedL2: [AIL2ValidatedOverlay] = []
    private(set) var l2Clears = 0
    /// 发布面默认**拒绝** L2 overlay：只有显式打开 `acceptsL2` 的用例才声称能发布，
    /// 避免“默认接受”掩盖协调器发布失败路径。
    var acceptsL2 = false

    func publishL2Overlay(_ overlay: AIL2ValidatedOverlay) -> Bool {
        guard acceptsL2 else { return false }
        publishedL2.append(overlay)
        return true
    }

    func clearL2Overlay() { l2Clears += 1 }

    func showContinuation(_ display: ContinuationDisplay) { displays.append(display) }
    func hideContinuation() { hides += 1 }
}

/// 真实 RustFFIBackend + RustAIHostBridge + 协调器的端到端夹具（原创样例词库）。
@MainActor
final class TrackBHarness {
    let host: RustHostBridge
    let clock = TestClock()
    let timers = ManualTimers()
    let provider = RecordingProvider()
    let publisher = FakePublisher()
    let coordinator: TrackBCoordinator
    private(set) var frame: FrameSnapshot?

    init(test: XCTestCase, continuation: Bool, local: Bool = true) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dict = root.appendingPathComponent("core/assets/sample/sample.tsv")
        let learn = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-trackb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: learn) }
        let config = HostConfig(dictPath: dict.path, learnDir: learn.path, pageSize: 45, scheme: HostConfig.schemeQuanpin)
        host = RustHostBridge(config: config, queue: DispatchQueue(label: "test.trackb.\(UUID().uuidString)"),
                              backend: try RustFFIBackend(config: config))
        let clock = self.clock
        let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { clock.now })
        coordinator = TrackBCoordinator(bridge: bridge, handleEpoch: 7, provider: provider.port, timers: timers,
                                        clock: { clock.now })
        coordinator.publisher = publisher
        publisher.recoverPublication = { [weak self] in
            guard let self else { return nil }
            let refreshed = self.host.process(.moveSelection(delta: 0, nowMs: self.clock.now))
            self.frame = refreshed
            return refreshed
        }
        coordinator.activate(session: 1, activation: 4, client: 3,
                             config: TrackBConfig(localEnabled: local, continuationEnabled: continuation), secure: false)
    }

    /// 键入（Track A 真实帧）并在 L1 处理后发组成 metadata。
    @discardableResult
    func type(_ keys: String) throws -> FrameSnapshot {
        for byte in keys.utf8 {
            clock.now += 1
            frame = host.process(.char(byte, nowMs: clock.now))
        }
        let frame = try XCTUnwrap(frame)
        coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: frame.generation)
        return frame
    }

    /// 推进到 debounce 到期并触发 wake，返回唯一 RankRequest。
    func wakeRank() throws -> OwnedRankRequestV2 {
        clock.now += 150
        timers.fireAll()
        return try XCTUnwrap(provider.ranks.last, "debounce wake 后应派发 RankRequest")
    }

    func succeed(_ request: OwnedRankRequestV2, order ids: [UInt64]) {
        clock.now += 10
        coordinator.deliver(AIProviderResult(stamp: request.stamp, status: .success, kind: .rank, error_code: 0,
                                             output: .rank(ids)))
    }

    func fail(_ request: OwnedRankRequestV2) {
        clock.now += 10
        coordinator.deliver(AIProviderResult(stamp: request.stamp, status: .failure, kind: .rank, error_code: 1,
                                             output: .none))
    }

    func continueWith(_ suffix: String) throws {
        let request = try XCTUnwrap(provider.continuations.last, "应派发 ContinuationRequest")
        clock.now += 10
        coordinator.deliver(AIProviderResult(stamp: request.stamp, status: .success, kind: .continuation,
                                             error_code: 0, output: .continuation(suffix)))
    }

    /// Track A 真实按键（提交或导航），返回帧。
    func press(_ event: (UInt64) -> SemanticEvent) throws -> FrameSnapshot {
        clock.now += 1
        let next = try XCTUnwrap(host.process(event(clock.now)))
        frame = next
        return next
    }

    func texts(_ request: OwnedRankRequestV2) -> [String] { request.snapshot.candidates.map(\.text) }
    func reversedIds(_ request: OwnedRankRequestV2) -> [UInt64] {
        request.snapshot.candidates.reversed().map(\.stable_id)
    }
}
