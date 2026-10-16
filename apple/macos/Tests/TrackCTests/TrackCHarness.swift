import AIHostBridge
import Foundation
import HostSupport
import InputController
import RustHostBridge
import RustHostBridgeFFI
import XCTest

@MainActor
final class CClock { var now: UInt64 = 10 }

@MainActor
final class CTimers: TrackBTimerScheduling {
    private(set) var pending: [@MainActor () -> Void] = []
    func schedule(after milliseconds: UInt64, fire: @escaping @MainActor () -> Void) { pending.append(fire) }
    func cancelAll() { pending.removeAll() }
}

/// 发送端替身：记录 Scheduler 产生的唯一 RewriteRequest 与最后闸门结果；不访问网络。
@MainActor
final class RecordingSender {
    var opensGate = true
    /// 在发送端求值最后闸门之前运行（模拟两次闸门检查之间宿主状态变化）。
    var beforeGate: (@MainActor () -> Void)?
    private(set) var attempted: [OwnedRewriteRequest] = []
    private(set) var started: [OwnedRewriteRequest] = []
    private(set) var gateResults: [Bool] = []
    private(set) var cancelled: [AIRequestStamp] = []

    var port: TrackCSendPort {
        TrackCSendPort(
            start: { [unowned self] request, gate in
                self.attempted.append(request)
                self.beforeGate?()
                let open = gate() && self.opensGate
                self.gateResults.append(open)
                guard open else { return false }
                self.started.append(request)
                return true
            },
            cancel: { [unowned self] stamp in self.cancelled.append(stamp) })
    }
}

/// 转发到真实 Rust 桥接并记录事件种类（只记录 case 名，不记录文本）。
@MainActor
final class RecordingBridge: AIHostBridgeProtocol {
    private let inner: RustAIHostBridge
    private(set) var events: [String] = []

    init(_ inner: RustAIHostBridge) { self.inner = inner }

    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch {
        events.append(String(describing: event).prefix { $0 != "(" }.description)
        return try inner.process(event, now_ms: now_ms)
    }
    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch {
        try inner.deliver(result, now_ms: now_ms)
    }
    func previewDisplay(_ prepared: OwnedPreparedOrderV2, firstPageCount: UInt32,
                        geometryRevision: UInt64, includeCorrections: Bool) throws -> OwnedDisplayPreviewV2 {
        try inner.previewDisplay(prepared, firstPageCount: firstPageCount,
                                 geometryRevision: geometryRevision, includeCorrections: includeCorrections)
    }
    func finalizeDisplay(_ preview: OwnedDisplayPreviewV2) throws -> DisplayInstallResultV2 {
        try inner.finalizeDisplay(preview)
    }
    func selectDisplayCandidate(stamp: AIRequestStamp, displayRevision: UInt64,
                                geometryRevision: UInt64, stableID: UInt64) throws -> FrameSnapshot {
        try inner.selectDisplayCandidate(stamp: stamp, displayRevision: displayRevision,
                                        geometryRevision: geometryRevision, stableID: stableID)
    }
    func snapshot() throws -> OwnedAIBatch { try inner.snapshot() }
    func install(_ prepared: OwnedPreparedOrder) throws -> InstallResult { try inner.install(prepared) }
    func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> ContinuationAcceptResult {
        try inner.acceptContinuation(ready, stamp: stamp)
    }
}

/// 宿主替身：选区/安全/激活/配置事实可改；复制与结果展示只记录。
@MainActor
final class FakeCHost: TrackCHosting {
    var gate: TrackCGateState
    private(set) var copies: [String] = []
    private(set) var results: [RewriteResult] = []
    private(set) var failures = 0

    init(gate: TrackCGateState) { self.gate = gate }

    func currentGate() -> TrackCGateState { gate }
    func copy(_ text: String) -> Bool {
        copies.append(text)
        return true
    }
    func showRewriteResult(_ result: RewriteResult) { results.append(result) }
    func showRewriteFailure() { failures += 1 }
}

/// 真实 RustFFIBackend + Track B/C 协调器；C 走 MockOnly 策略、记录发送端。
@MainActor
final class TrackCHarness {
    static let original = "原创句子"
    let host: RustHostBridge
    let clock = CClock()
    let sender = RecordingSender()
    let timers = CTimers()
    let fake: FakeCHost
    let trackB: TrackBCoordinator
    let trackC: TrackCCoordinator
    let bridge: RecordingBridge

    init(test: XCTestCase, policy: AICloudPolicy = .mockOnly) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dict = root.appendingPathComponent("core/assets/sample/sample.tsv")
        let learn = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-trackc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: learn) }
        let config = HostConfig(dictPath: dict.path, learnDir: learn.path, pageSize: 45, scheme: HostConfig.schemeQuanpin)
        host = RustHostBridge(config: config, queue: DispatchQueue(label: "test.trackc.\(UUID().uuidString)"),
                              backend: try RustFFIBackend(config: config))
        let clock = self.clock
        let bridge = RecordingBridge(RustAIHostBridge(host: host, handleEpoch: 7, clock: { clock.now }))
        self.bridge = bridge
        trackB = TrackBCoordinator(bridge: bridge, handleEpoch: 7,
            provider: TrackBProviderPort(rank: { _ in }, continuation: { _ in }, cancel: { _ in }, revoke: { _ in }),
            timers: timers, clock: { clock.now })
        trackB.activate(session: 1, activation: 4, client: 3,
                        config: TrackBConfig(localEnabled: true, continuationEnabled: false, cloudPolicy: policy),
                        secure: false)
        fake = FakeCHost(gate: TrackCGateState(secure: false, activation: 4, client: 3,
            selection: AIUtf16Span(location: 2, length: UInt64(Self.original.utf16.count)),
            selectedText: Self.original, configRevision: trackB.configRevision, policy: policy))
        trackC = TrackCCoordinator(bridge: bridge, trackB: trackB, handleEpoch: 7, sender: sender.port,
                                   clock: { clock.now })
        trackC.host = fake
    }

    func target(redacted: String = TrackCHarness.original) -> AICPreviewTarget {
        AICPreviewTarget(original: Self.original, redacted: redacted,
                         selected_range: AIUtf16Span(location: 2, length: UInt64(Self.original.utf16.count)),
                         proof: nil, config_revision: trackB.configRevision, confirm_nonce: 0)
    }

    func preview(redacted: String = TrackCHarness.original) throws -> RewritePreview {
        clock.now += 1
        let stamp = try XCTUnwrap(trackB.idleStamp())
        return try trackC.prepareRewritePreview(target(redacted: redacted), stamp: stamp, now_ms: clock.now)
    }

    /// 预览→确认发送→Provider 成功，返回展示给用户的结果。
    func result(_ text: String = "改写后的原创句子") throws -> RewriteResult {
        let preview = try preview()
        clock.now += 1
        try trackC.confirmAndSend(preview, now_ms: clock.now)
        let request = try XCTUnwrap(sender.started.last)
        clock.now += 10
        trackC.deliver(AIProviderResult(stamp: request.stamp, status: .success, kind: .rewrite, error_code: 0,
                                        output: .rewrite(text)))
        return try XCTUnwrap(fake.results.last, "成功结果须经 Rust 校验后展示")
    }
}
