import AIHostBridge
import AppKit
import CandidatePanelController
import Darwin
import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI
import XCTest
@testable import InputController

@MainActor
private final class ExpressionPerformanceTimers: TrackBTimerScheduling {
    var now: UInt64 = 100
    var callbacks: [(UInt64, @MainActor () -> Void)] = []
    func schedule(after milliseconds: UInt64, fire: @escaping @MainActor () -> Void) { callbacks.append((now + milliseconds, fire)) }
    func cancelAll() { callbacks.removeAll() }
    func fire() {
        let current = callbacks.filter { $0.0 <= now }
        callbacks.removeAll { $0.0 <= now }
        current.forEach { $0.1() }
    }
}

@MainActor
private final class ExpressionPerformancePublisher: TrackBPublishing {
    var overlays: [AIL2ValidatedOverlay] = []
    func canPublishInstalledOrder(_ prepared: OwnedPreparedOrder) -> Bool { false }
    func publishInstalledFrame(_ frame: FrameSnapshot) -> TrackBPublication? { nil }
    func resetAfterPublicationFailure() {}
    func showContinuation(_ display: ContinuationDisplay) {}
    func hideContinuation() {}
    func canPublishV2Order(_ prepared: OwnedPreparedOrderV2, geometryRevision: UInt64) -> Bool { false }
    func publishV2Order(_ publication: V2Publication, frame: FrameSnapshot) -> Bool { false }
    func clearV2Order(_ reason: V2PublicationClearReason) {}
    func currentV2Publication() -> V2Publication? { nil }
    func initialV2PageCount() -> UInt32? { 1 }
    func measureV2Preview(_ preview: OwnedDisplayPreviewV2) -> UInt32? { 1 }
    func publishL2Overlay(_ overlay: AIL2ValidatedOverlay) -> Bool { overlays.append(overlay); return true }
    func clearL2Overlay() {}
}

/// Actual release FFI and offscreen production panel. No microphone, AX or IMK activation.
@MainActor
final class PersonalExpressionPerformanceTests: XCTestCase {
    func testFivePersonalExpressionScenarios() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LINGXI_EXPRESSION_PERF"] == "1" else { throw XCTSkip("Explicit expression performance measurement") }
        let samples = 1000
        let warmups = 100
        var records: [[String: Any]] = []
        for scenario in ["empty", "4096", "full_homophone_bucket", "continuous_commits", "maintenance"] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("expression-perf-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let dictionary = directory.appendingPathComponent("dict.tsv")
            try "里\tli\t9000\n临\tlin\t9000\n砾\tli\t100\n林\tlin\t100\n好\thao\t100\n啊\ta\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
            let sounds = ["hao", "li", "lin", "a"]
            let count = scenario == "4096" ? 4096 : (scenario == "empty" ? 0 : 4)
            let rows = (0..<count).map { index -> String in
                let syllables = scenario == "4096" ? (0..<6).map { sounds[(index >> ($0 * 2)) & 3] } : ["li", "lin"]
                let text = String(repeating: "好", count: syllables.count - 1) + String(UnicodeScalar(0x4e00 + index)!)
                return "\(syllables.joined(separator: " "))\t\(text)\t1\t\(index + 1)\n"
            }.joined()
            if count > 0 {
                try ("# learning v1 tick=\(count)\n" + rows).write(to: directory.appendingPathComponent("expressions-v1.tsv"), atomically: true, encoding: .utf8)
            }
            let config = HostConfig(dictPath: dictionary.path, learnDir: directory.path, pageSize: 45, scheme: HostConfig.schemeQuanpin)
            let host = RustHostBridge(config: config, queue: DispatchQueue(label: "expression-perf"), backend: try RustFFIBackend(config: config,
                englishPath: directory.appendingPathComponent("none-en").path, emojiPath: directory.appendingPathComponent("none-emoji").path))
            let panel = CandidatePanelController(presentation: .offscreen)
            defer { panel.hide() }
            let timers = ExpressionPerformanceTimers()
            var now: UInt64 = 100
            let initial = try XCTUnwrap(host.process(.reset(nowMs: now)))
            var pending: (AIL2Request, AIRequestStamp)?
            var providerRequests = 0
            let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { now })
            let port = TrackBProviderPort(rank: { _ in XCTFail("legacy rank") }, continuation: { _ in XCTFail("legacy continuation") },
                cancel: { _ in }, revoke: { _ in }, invalidate: {},
                l2: { providerRequests += 1; pending = ($0, $1) })
            let coordinator = TrackBCoordinator(bridge: bridge, handleEpoch: 7, provider: port, timers: timers, clock: { now })
            let publisher = ExpressionPerformancePublisher()
            coordinator.publisher = publisher
            coordinator.host = (session: 1, activation: 4, client: 3)
            coordinator.generation = initial.generation
            coordinator.inputEpoch = 1
            coordinator.ingestKeyMetadata(.activate(identity: try XCTUnwrap(coordinator.idleStamp()).identity,
                activation_token: 4, client_token: 3, session_id: 1), now_ms: now)
            coordinator.ingestKeyMetadata(.configChanged(identity: try XCTUnwrap(coordinator.idleStamp()).identity,
                config_revision: 1, provider_capability_revision: 1, local_enabled: true, continuation_enabled: false,
                cloud_policy: .disabled), now_ms: now)
            coordinator.cloudPolicy = CloudPolicy(targetConfigured: true, secureInputActive: false, aiEnabled: true, mode: .local,
                consentRevision: 1, origin: "fixture", fieldScope: "fixture", consentGranted: true, configuration: nil)
            coordinator.updateL2Config(L2ConfigV2(configRevision: 1, capabilityRevision: 1, aiEnabled: true, mode: .local,
                continuationEnabled: false, tailSlots: 2, cloudPolicy: .disabled, consentRevision: 1, cloudReady: false,
                localModelIdentity: nil), now_ms: now)
            XCTAssertEqual(coordinator.rejectedEvents, 0, "performance lifecycle admission")
            var key: [Double] = []
            var visible: [Double] = []
            var validation: [Double] = []
            var maintenance: [Double] = []
            var missingRequests = 0
            var missingRequestReasons: [String: Int] = [:]
            var rejectedDeliveries = 0
            var before = rusage()
            getrusage(RUSAGE_SELF, &before)
            for iteration in 0..<(warmups + samples) {
                now += 1000
                timers.now = now
                let reset = try XCTUnwrap(host.process(.reset(nowMs: now)))
                coordinator.compositionChanged(.key(.otherMutation), frameGeneration: reset.generation)
                timers.cancelAll()
                pending = nil
                var frame: FrameSnapshot?
                var firstVisible: Double?
                let first = DispatchTime.now().uptimeNanoseconds
                for byte in "lilin".utf8 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    frame = try XCTUnwrap(host.process(.char(byte, nowMs: now)))
                    let end = DispatchTime.now().uptimeNanoseconds
                    if iteration >= warmups { key.append(Double(end - start) / 1_000_000) }
                    let current = try XCTUnwrap(frame)
                    XCTAssertTrue(host.setFirstRowCount(generation: current.generation, firstRowCount: 1))
                    coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: current.generation)
                    if firstVisible == nil, !current.candidates.isEmpty {
                        panel.show(frame: current, cursorRect: .zero, targetScreen: nil)
                        firstVisible = Double(DispatchTime.now().uptimeNanoseconds - first) / 1_000_000
                    }
                }
                let current = try XCTUnwrap(frame)
                panel.show(frame: current, cursorRect: .zero, targetScreen: nil)
                if iteration >= warmups { visible.append(try XCTUnwrap(firstVisible, "First actual candidate frame must be observed")) }
                now += 150
                timers.now = now
                timers.fire()
                if let request = pending {
                    let delivery = try AIL2WireResultEncoder.delivery(.init(stamp: request.0.stamp,
                        words: [.init(text: "砾林", normalized_syllables: ["li", "lin"])], associations: []), owner: request.1)
                    let rejected = coordinator.rejectedEvents
                    let start = DispatchTime.now().uptimeNanoseconds
                    coordinator.deliverL2(delivery)
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    if coordinator.rejectedEvents != rejected || coordinator.l2Overlay == nil { rejectedDeliveries += 1 }
                    else if iteration >= warmups { validation.append(elapsed) }
                    publisher.overlays.removeAll(keepingCapacity: true)
                } else {
                    missingRequestReasons["provider-port-not-called", default: 0] += 1
                    missingRequests += 1
                }
                if scenario == "continuous_commits" {
                    _ = try XCTUnwrap(host.process(.select(index: 0, nowMs: now)))
                }
                if scenario == "maintenance" {
                    let start = DispatchTime.now().uptimeNanoseconds
                    try host.persist()
                    if iteration >= warmups { maintenance.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
                }
            }
            var after = rusage()
            getrusage(RUSAGE_SELF, &after)
            func distribution(_ values: [Double]) -> [String: Any] {
                let sorted = values.sorted()
                guard !sorted.isEmpty else { return ["samples": 0, "status": "not-observed"] }
                return ["samples": sorted.count, "p50_ms": sorted[Int(Double(sorted.count - 1) * 0.50)],
                    "p95_ms": sorted[Int(Double(sorted.count - 1) * 0.95)], "p99_ms": sorted[Int(Double(sorted.count - 1) * 0.99)]]
            }
            func cpu(_ value: rusage) -> Double {
                Double(value.ru_utime.tv_sec + value.ru_stime.tv_sec) + Double(value.ru_utime.tv_usec + value.ru_stime.tv_usec) / 1_000_000
            }
            var record: [String: Any] = ["scenario": scenario, "warmups": warmups, "host_key": distribution(key),
                "offscreen_first_candidates": distribution(visible), "l2_validate_apply": distribution(validation),
                "provider_requests": providerRequests, "missing_l2_requests_including_warmups": missingRequests,
                "missing_l2_request_reasons": missingRequestReasons,
                "lifecycle_rejected_events": coordinator.rejectedEvents,
                "lifecycle_rejection_reason": coordinator.rejectedEvents == 0 ? NSNull() : "coordinator-exposes-count-only",
                "cpu_seconds": cpu(after) - cpu(before), "process_lifetime_peak_rss_bytes": after.ru_maxrss,
                "per_key_allocations": NSNull(), "allocation_limitation": "No cumulative allocation counter; RSS is not allocation count",
                "scope": "release Rust FFI + Swift host + offscreen production panel; not foreground IMK latency"]
            if !maintenance.isEmpty { record["maintenance"] = distribution(maintenance) }
            records.append(record)
            // Preserve all independent scenarios even if one admission gate fails.
            try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys, .prettyPrinted])
                .write(to: URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_PERF_OUTPUT"])))
            XCTAssertEqual(missingRequests, 0, "Unmeasured L2 requests: \(scenario)")
            XCTAssertEqual(rejectedDeliveries, 0, "Rejected L2 measurements: \(scenario)")
            XCTAssertEqual(coordinator.rejectedEvents, 0, "Rejected scheduler events: \(scenario)")
        }
        let data = try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_PERF_OUTPUT"])))
    }
}
