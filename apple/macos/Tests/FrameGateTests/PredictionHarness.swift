// 与 TrackBTests/TrackBHarness.swift 同内容：SwiftPM 测试 target 之间不能共享源文件。
//
// Task 8：TrackBProviderPort 已迁到 V2（OwnedRankRequestV2 / OwnedContinuationRequestV2），
// 本夹具也必须用 V2 才能通过编译；语义与 TrackBTests 完全一致。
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

    /// 推进到 debounce 到期并触发 wake，返回唯一 RankRequestV2。
    func wakeRank() throws -> OwnedRankRequestV2 {
        clock.now += 150
        timers.fireAll()
        return try XCTUnwrap(provider.ranks.last, "debounce wake 后应派发 RankRequestV2")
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

    /// 独立续写（association / continuation）生产入口已退役：`provider.continuations` 必须始终为空。
    /// 保留一个显式断言入口，避免调用方误以为仍可注入续写结果。
    func assertNoContinuationDispatched(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(provider.continuations.isEmpty, "退役续写不得派发 ContinuationRequestV2",
                      file: file, line: line)
        XCTAssertTrue(publisher.displays.isEmpty, "退役续写不得展示", file: file, line: line)
        XCTAssertNil(coordinator.ready, "退役续写不得产生可接受记录", file: file, line: line)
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
