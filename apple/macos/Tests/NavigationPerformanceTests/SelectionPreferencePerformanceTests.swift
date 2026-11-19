import AIHostBridge
import AppKit
import CandidatePanelController
import Darwin
import Foundation
import HostSupport
@testable import InputController
import RustHostBridge
import RustHostBridgeFFI
import Testing

/// Synthetic offline profiling only. No IMK activation, platform input capture, network transport,
/// or SecureInputState override. Direct offscreen rendering is not an InputController privacy test.
@MainActor
private final class SelectionPerformanceClock {
    var now: UInt64 = 100
}

@MainActor
struct SelectionPreferencePerformanceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_SELECTION_PERF"] == "1"))
    func selectionPreferenceScenarios() throws {
        let env = ProcessInfo.processInfo.environment
        let scenario = try #require(env["LINGXI_SELECTION_PERF_SCENARIO"])
        #expect(["empty", "4096", "four_challengers", "multiple_readings", "continuous_commits", "maintenance", "domain_prefix"].contains(scenario))
        let home = try #require(env["CFFIXED_USER_HOME"])
        #expect(home.hasPrefix("/tmp/lingxi-l1-ranking/"))
        let base = try #require(env["LINGXI_L1_BASE"])
        let domain = try #require(env["LINGXI_L1_DOMAIN"])
        let output = try #require(env["LINGXI_SELECTION_PERF_OUTPUT"])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("selection-perf-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try writePreferences(scenario: scenario, directory: dir)
        let config = HostConfig(dictPath: base, learnDir: dir.path, pageSize: 8,
                                scheme: HostConfig.schemeQuanpin, domainPath: domain)
        let backend = ExpressionPerformanceBackend(try RustFFIBackend(config: config,
            englishPath: dir.appendingPathComponent("none-en").path, emojiPath: dir.appendingPathComponent("none-emoji").path))
        let host = RustHostBridge(config: config, queue: DispatchQueue(label: "selection-perf"), backend: backend)
        let panel = CandidatePanelController(presentation: .offscreen)
        defer { panel.hide() }
        let timers = ExpressionPerformanceTimers()
        let clock = SelectionPerformanceClock()
        var pending: (AIL2Request, AIRequestStamp)?
        var requests = 0
        let ai = RustAIHostBridge(host: host, handleEpoch: 7, clock: { clock.now })
        let port = TrackBProviderPort(rank: { _ in Issue.record("Unexpected legacy rank") },
            continuation: { _ in Issue.record("Unexpected continuation") }, cancel: { _ in }, revoke: { _ in },
            invalidate: {}, l2: { requests += 1; pending = ($0, $1) })
        let coordinator = TrackBCoordinator(bridge: ai, handleEpoch: 7, provider: port, timers: timers, clock: { clock.now })
        let publisher = ExpressionPerformancePublisher()
        coordinator.publisher = publisher
        coordinator.activate(session: 1, activation: 4, client: 3,
            config: TrackBConfig(localEnabled: true, continuationEnabled: false), secure: false)
        coordinator.cloudPolicy = CloudPolicy(targetConfigured: true, secureInputActive: false, aiEnabled: true,
            mode: .local, consentRevision: 1, origin: "fixture", fieldScope: "fixture", consentGranted: true, configuration: nil)
        coordinator.updateL2Config(L2ConfigV2(configRevision: 1, capabilityRevision: 1, aiEnabled: true, mode: .local,
            continuationEnabled: false, tailSlots: 2, cloudPolicy: .disabled, consentRevision: 1,
            cloudReady: false, localModelIdentity: nil), now_ms: clock.now)
        #expect(coordinator.rejectedEvents == 0)
        let keys = scenario == "domain_prefix" ? "chuandaoqiao" : (scenario == "multiple_readings" ? "xian" : "hao")
        let warmups = 200, samples = 2000
        let counter = env["LINGXI_EXPRESSION_ALLOCATIONS"] == "1" ? try ExpressionAllocationCounter() : nil
        var keyTimes: [Double] = [], firstCandidates: [Double] = [], l2Times: [Double] = [], maintenance: [Double] = []
        var allocationEvents: [UInt64] = []
        var missing = 0, rejected = 0
        var firstInputCandidateTotal: UInt32 = 0
        if let path = env["LINGXI_SELECTION_PROFILE_PIPE"] {
            // Opt-in, test-owned sampler handshake. Never used by the app or latency acceptance.
            let pipe = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            try pipe.write(contentsOf: Data("\(ProcessInfo.processInfo.processIdentifier)\n".utf8))
            try pipe.close()
        }
        for iteration in 0..<(warmups + samples) {
            clock.now += 1000
            timers.now = clock.now
            let reset = try #require(host.process(.reset(nowMs: clock.now)))
            coordinator.compositionChanged(.key(.otherMutation), frameGeneration: reset.generation)
            timers.cancelAll(); pending = nil
            let inputStart = DispatchTime.now().uptimeNanoseconds
            var first: Double?
            var frame: FrameSnapshot?
            for byte in keys.utf8 {
                let start = DispatchTime.now().uptimeNanoseconds
                if let counter, counter.begin() != 0 { Issue.record("Allocation counter ownership failed"); return }
                let next = host.process(.char(byte, nowMs: clock.now))
                let allocations = counter?.end()
                let end = DispatchTime.now().uptimeNanoseconds
                frame = next
                if let allocations { #expect(allocations != UInt64.max); if iteration >= warmups { allocationEvents.append(allocations) } }
                if iteration >= warmups { keyTimes.append(Double(end - start) / 1_000_000) }
                let current = try #require(frame)
                #expect(host.setFirstRowCount(generation: current.generation, firstRowCount: 1))
                coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: current.generation)
                if first == nil, !current.candidates.isEmpty {
                    panel.show(frame: current, cursorRect: .zero, targetScreen: nil)
                    first = Double(DispatchTime.now().uptimeNanoseconds - inputStart) / 1_000_000
                }
            }
            let current = try #require(frame)
            if iteration == 0 {
                firstInputCandidateTotal = try host.querySlice(expectedGeneration: current.generation, start: 0, limit: 1).total
            }
            panel.show(frame: current, cursorRect: .zero, targetScreen: nil)
            if iteration >= warmups { firstCandidates.append(try #require(first)) }
            clock.now += 150; timers.now = clock.now; timers.fire()
            if let request = pending {
                let reading = request.0.payload.normalized_pinyin.split(separator: " ").map(String.init)
                let text: String
                switch reading.joined(separator: " ") {
                case "hao": text = "耗"
                case "xian": text = "闲"
                case "xi an": text = "西安"
                case "chuan dao qiao": text = "传到桥"
                default: Issue.record("Unexpected synthetic request reading"); return
                }
                let delivery = try AIL2WireResultEncoder.delivery(.init(stamp: request.0.stamp,
                    words: [.init(text: text, normalized_syllables: reading)], associations: []), owner: request.1)
                let before = coordinator.rejectedEvents
                let start = DispatchTime.now().uptimeNanoseconds
                coordinator.deliverL2(delivery)
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                if coordinator.rejectedEvents != before || coordinator.l2Overlay == nil { rejected += 1 }
                else if iteration >= warmups { l2Times.append(elapsed) }
                publisher.overlays.removeAll(keepingCapacity: true)
            } else { missing += 1 }
            if scenario == "continuous_commits" {
                let committed = try #require(host.process(.select(index: 0, nowMs: clock.now), selectionIntent: .explicit))
                coordinator.committed(frameGeneration: committed.generation, receipt: nil)
            }
            if scenario == "maintenance" {
                let start = DispatchTime.now().uptimeNanoseconds
                try host.persist()
                _ = host.maintain(nowMs: clock.now)
                if iteration >= warmups { maintenance.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
            }
        }
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        var record: [String: Any] = ["scenario": scenario, "warmups": warmups, "samples": samples,
            "host_key": distribution(keyTimes), "offscreen_first_candidates": distribution(firstCandidates),
            "l2_validate_apply": distribution(l2Times), "maintenance": distribution(maintenance),
            "process_id": ProcessInfo.processInfo.processIdentifier, "process_lifetime_peak_rss_bytes": usage.ru_maxrss,
            "provider_requests": requests, "first_input_candidate_total": firstInputCandidateTotal,
            "missing_l2_requests_including_warmups": missing,
            "rejected_l2_deliveries_including_warmups": rejected, "lifecycle_rejected_events": coordinator.rejectedEvents,
            "allocation_instrumented": counter != nil, "single_scenario_selected": true,
            "latency_scope": "Release Rust FFI + owned Swift copy; direct offscreen production renderer, NOT real IMK/controller/screen latency; L2 uses synthetic local provider port, no network"]
        if !allocationEvents.isEmpty {
            let sorted = allocationEvents.sorted()
            record["per_key_allocations"] = ["samples": sorted.count, "p50": sorted[(sorted.count - 1) / 2],
                "p95": sorted[Int(Double(sorted.count - 1) * 0.95)], "p99": sorted[Int(Double(sorted.count - 1) * 0.99)],
                "maximum": sorted.last!, "events": allocationEvents]
        }
        try JSONSerialization.data(withJSONObject: [record], options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: output))
        #expect(firstCandidates.count == samples)
        #expect(keyTimes.count == samples * keys.utf8.count)
        if counter == nil, env["LINGXI_SELECTION_PROFILE_PIPE"] == nil {
            let keyP95 = try #require((record["host_key"] as? [String: Any])?["p95_ms"] as? Double)
            let visibleP95 = try #require((record["offscreen_first_candidates"] as? [String: Any])?["p95_ms"] as? Double)
            #expect(keyP95 <= 5, "Host-key P95 must meet the approved 5ms budget")
            #expect(visibleP95 <= 20, "Direct offscreen P95 must meet 20ms; this is not real-screen acceptance")
            if !l2Times.isEmpty {
                let l2P95 = try #require((record["l2_validate_apply"] as? [String: Any])?["p95_ms"] as? Double)
                #expect(l2P95 <= 2, "Successful L2 validation/application P95 must meet 2ms")
            }
        }
        #expect(missing == 0 && rejected == 0, "Missing/rejected L2 work cannot masquerade as fast successful validation")
    }

    private func distribution(_ values: [Double]) -> [String: Any] {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return ["samples": 0, "status": "not-observed"] }
        return ["samples": sorted.count, "p50_ms": sorted[Int(Double(sorted.count - 1) * 0.50)],
            "p95_ms": sorted[Int(Double(sorted.count - 1) * 0.95)], "p99_ms": sorted[Int(Double(sorted.count - 1) * 0.99)]]
    }

    private func writePreferences(scenario: String, directory: URL) throws {
        var rows: [String] = []
        if scenario == "4096" {
            let sounds = ["a", "ai", "an", "ang", "ao", "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biao"]
            for index in 0..<4095 {
                let reading = (0..<3).map { sounds[(index >> ($0 * 4)) & 15] }.joined(separator: " ")
                let scalar = try #require(UnicodeScalar(0x4e00 + index))
                rows.append("\(reading)\t甲甲\(String(scalar))\tP\t0\t0\t\(index + 2)\t\(index + 2)\n")
            }
            rows.append("hao\t好\tP\t0\t0\t1\t1\n")
        } else if scenario == "four_challengers" {
            rows.append("hao\t好\tP\t0\t0\t1\t1\n")
            for text in ["豪", "浩", "耗", "号"] { rows.append("hao\t\(text)\tV\t1\t1\t0\t2\n") }
        } else if scenario == "multiple_readings" {
            rows = ["xi an\t西安\tP\t0\t0\t1\t1\n", "xian\t先\tP\t0\t0\t2\t2\n"]
        }
        if !rows.isEmpty {
            try ("# learning v1 tick=5000\n" + rows.joined()).write(to: directory.appendingPathComponent("selection-preferences-v1.tsv"), atomically: true, encoding: .utf8)
        }
    }
}
