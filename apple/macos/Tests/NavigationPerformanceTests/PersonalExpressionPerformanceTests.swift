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
final class ExpressionPerformanceTimers: TrackBTimerScheduling {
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

final class ExpressionPerformanceBackend: HostBackend {
    let inner: RustFFIBackend
    var errors: [String: Int] = [:]
    init(_ inner: RustFFIBackend) { self.inner = inner }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { try inner.process(event) }
    func process(_ event: SemanticEvent, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        try inner.process(event, selectionIntent: selectionIntent)
    }
    func setSelectionThreshold(_ threshold: UInt32) throws { try inner.setSelectionThreshold(threshold) }
    func persist() throws { try inner.persist() }
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { try inner.maintain(nowMs: nowMs) }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        try inner.querySlice(expectedGeneration: expectedGeneration, start: start, limit: limit)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        try inner.setView(expectedGeneration: expectedGeneration, start: start, highlight: highlight)
    }
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot { try inner.setScheme(scheme) }
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot { try inner.setJianpin(enabled) }
    func setLearningEnabled(_ enabled: Bool) { inner.setLearningEnabled(enabled) }
    func selectL2Candidate(tokenID: UInt64, generation: UInt64) throws -> FrameSnapshot {
        try inner.selectL2Candidate(tokenID: tokenID, generation: generation)
    }
    func destroy() { inner.destroy() }
    func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch {
        do { return try inner.aiProcess(event, nowMs: nowMs) }
        catch { errors["aiProcess tag=\(event.tag): \(error)", default: 0] += 1; throw error }
    }
    func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch {
        do { return try inner.aiDeliver(result, nowMs: nowMs) }
        catch { errors["aiDeliver: \(error)", default: 0] += 1; throw error }
    }
    func aiSnapshot() throws -> AITransportBatch { try inner.aiSnapshot() }
    func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64) throws -> FrameSnapshot {
        try inner.aiSelectDisplayCandidate(event, nowMs: nowMs)
    }
    func setFirstRowCount(generation: UInt64, firstRowCount: UInt32) -> Bool {
        inner.setFirstRowCount(generation: generation, firstRowCount: firstRowCount)
    }
}

@MainActor
final class ExpressionPerformancePublisher: TrackBPublishing {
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
    func publishL2Overlay(_ overlay: AIL2ValidatedOverlay) -> L2PublicationResult { overlays.append(overlay); return overlay.tokenIDs.isEmpty ? .unchanged : .displayed }
    func clearL2Overlay() {}
}

/// Loaded only for an explicitly injected test profiler; the app has no dependency on it.
final class ExpressionAllocationCounter {
    enum LoadError: Error { case unavailable }
    let begin: @convention(c) () -> Int32
    let end: @convention(c) () -> UInt64
    private let image: UnsafeMutableRawPointer

    init() throws {
        // SwiftPM may strip DYLD_INSERT_LIBRARIES from its test subprocess. An explicit,
        // runner-owned path loads the same validated counter on this test's main thread.
        let path = ProcessInfo.processInfo.environment["LINGXI_ALLOCATION_COUNTER_PATH"]
        let handle = if let path { dlopen(path, RTLD_NOW) } else { dlopen(nil, RTLD_NOW) }
        guard let handle else { throw LoadError.unavailable }
        guard let start = dlsym(handle, "lingxi_alloc_begin"),
              let stop = dlsym(handle, "lingxi_alloc_end") else {
            dlclose(handle)
            throw LoadError.unavailable
        }
        image = handle
        begin = unsafeBitCast(start, to: (@convention(c) () -> Int32).self)
        end = unsafeBitCast(stop, to: (@convention(c) () -> UInt64).self)
    }

    deinit { dlclose(image) }
}

private struct ExpressionPerformanceScenario {
    let name: String
    let typedKeys: String
    let text: String
    let reading: [String]
    let completion: Bool

    static let legacy = ExpressionPerformanceScenario(name: "", typedKeys: "lilin", text: "砾林",
        reading: ["li", "lin"], completion: false)

    static let all = [
        legacy.named("empty"), legacy.named("4096"), legacy.named("full_homophone_bucket"),
        legacy.named("continuous_commits"), legacy.named("maintenance"),
        ExpressionPerformanceScenario(name: "expression_completion_20", typedKeys: "liliyuanshang",
            text: "离离原上草一岁一枯荣野火烧不尽春风吹又生",
            reading: ["li", "li", "yuan", "shang", "cao", "yi", "sui", "yi", "ku", "rong",
                      "ye", "huo", "shao", "bu", "jin", "chun", "feng", "chui", "you", "sheng"],
            completion: true),
        ExpressionPerformanceScenario(name: "expression_completion_64", typedKeys: "tiandixuanhuang",
            text: "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳云腾致雨露结为霜金生丽水玉出昆冈剑号巨阙珠称夜光果珍李柰菜重芥姜",
            reading: ["tian", "di", "xuan", "huang", "yu", "zhou", "hong", "huang",
                      "ri", "yue", "ying", "ze", "chen", "xiu", "lie", "zhang",
                      "han", "lai", "shu", "wang", "qiu", "shou", "dong", "cang",
                      "run", "yu", "cheng", "sui", "lv", "lv", "tiao", "yang",
                      "yun", "teng", "zhi", "yu", "lu", "jie", "wei", "shuang",
                      "jin", "sheng", "li", "shui", "yu", "chu", "kun", "gang",
                      "jian", "hao", "ju", "que", "zhu", "cheng", "ye", "guang",
                      "guo", "zhen", "li", "nai", "cai", "zhong", "jie", "jiang"],
            completion: true),
    ]

    func named(_ name: String) -> ExpressionPerformanceScenario {
        ExpressionPerformanceScenario(name: name, typedKeys: typedKeys, text: text, reading: reading, completion: completion)
    }
}

/// Actual release FFI and offscreen production panel. No microphone, AX or IMK activation.
@MainActor
final class PersonalExpressionPerformanceTests: XCTestCase {
    func testFivePersonalExpressionScenarios() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LINGXI_EXPRESSION_PERF"] == "1" else { throw XCTSkip("Explicit expression performance measurement") }
        let samples = 1000
        let warmups = 100
        // activate() loads host-local history, so this opt-in measurement must run
        // with an isolated Foundation home (also used by the replay driver).
        guard let testHome = env["CFFIXED_USER_HOME"], testHome.hasPrefix("/tmp/lingxi-task9/") else {
            throw XCTSkip("Expression performance requires an isolated synthetic home")
        }
        let scenarios = ExpressionPerformanceScenario.all
        let selected = env["LINGXI_EXPRESSION_PERF_SCENARIO"]
        if let selected { _ = try XCTUnwrap(scenarios.first { $0.name == selected }, "Unknown performance scenario") }
        let allocationCounter = env["LINGXI_EXPRESSION_ALLOCATIONS"] == "1" ? try ExpressionAllocationCounter() : nil
        var records: [[String: Any]] = []
        for scenario in scenarios.filter({ selected == nil || $0.name == selected }) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("expression-perf-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let dictionary = directory.appendingPathComponent("dict.tsv")
            let completionWords = scenario.completion
                ? zip(scenario.text, scenario.reading).map { "\($0.0)\t\($0.1)\t1\n" }.joined()
                : ""
            try ("里\tli\t9000\n临\tlin\t9000\n砾\tli\t100\n林\tlin\t100\n好\thao\t100\n啊\ta\t100\n" + completionWords)
                .write(to: dictionary, atomically: true, encoding: .utf8)
            let sounds = ["hao", "li", "lin", "a"]
            let count = scenario.name == "4096" ? 4096 : (scenario.name == "empty" ? 0 : 4)
            let rows = (0..<count).map { index -> String in
                let syllables = scenario.name == "4096" ? (0..<6).map { sounds[(index >> ($0 * 2)) & 3] } : ["li", "lin"]
                let text = String(repeating: "好", count: syllables.count - 1) + String(UnicodeScalar(0x4e00 + index)!)
                return "\(syllables.joined(separator: " "))\t\(text)\t1\t\(index + 1)\n"
            }.joined()
            if count > 0 {
                try ("# learning v1 tick=\(count)\n" + rows).write(to: directory.appendingPathComponent("expressions-v1.tsv"), atomically: true, encoding: .utf8)
            }
            let config = HostConfig(dictPath: dictionary.path, learnDir: directory.path, pageSize: 45, scheme: HostConfig.schemeQuanpin)
            let backend = ExpressionPerformanceBackend(try RustFFIBackend(config: config,
                englishPath: directory.appendingPathComponent("none-en").path, emojiPath: directory.appendingPathComponent("none-emoji").path))
            let host = RustHostBridge(config: config, queue: DispatchQueue(label: "expression-perf"), backend: backend)
            let panel = CandidatePanelController(presentation: .offscreen)
            defer { panel.hide() }
            let timers = ExpressionPerformanceTimers()
            var now: UInt64 = 100
            _ = try XCTUnwrap(host.process(.reset(nowMs: now)))
            var pending: (AIL2Request, AIRequestStamp)?
            var providerRequests = 0
            let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { now })
            let port = TrackBProviderPort(rank: { _ in XCTFail("legacy rank") },
                cancel: { _ in }, revoke: { _ in }, invalidate: {},
                l2: { providerRequests += 1; pending = ($0, $1) })
            let coordinator = TrackBCoordinator(bridge: bridge, handleEpoch: 7, provider: port, timers: timers, clock: { now })
            let publisher = ExpressionPerformancePublisher()
            coordinator.publisher = publisher
            coordinator.activate(session: 1, activation: 4, client: 3,
                config: TrackBConfig(localEnabled: true, continuationEnabled: false), secure: false)
            coordinator.cloudPolicy = CloudPolicy(targetConfigured: true, secureInputActive: false, aiEnabled: true, mode: .local,
                consentRevision: 1, origin: "fixture", fieldScope: "fixture", consentGranted: true, configuration: nil)
            coordinator.updateL2Config(L2ConfigV2(configRevision: 1, capabilityRevision: 1, aiEnabled: true, mode: .local,
                continuationEnabled: false, tailSlots: 2, cloudPolicy: .disabled, consentRevision: 1, cloudReady: false,
                localModelIdentity: nil), now_ms: now)
            XCTAssertEqual(coordinator.rejectedEvents, 0, "performance lifecycle admission")
            var key: [Double] = []
            var allocations: [UInt64] = []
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
                for byte in scenario.typedKeys.utf8 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    if let allocationCounter, allocationCounter.begin() != 0 {
                        XCTFail("Allocation counter is unavailable, replaced or on the wrong thread")
                        return
                    }
                    let next = host.process(.char(byte, nowMs: now))
                    let events = allocationCounter?.end()
                    if let events {
                        guard events != UInt64.max else {
                            XCTFail("Allocation counter lost ownership")
                            return
                        }
                        if iteration >= warmups { allocations.append(events) }
                    }
                    frame = try XCTUnwrap(next)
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
                    let words: [AIL2ProviderRawWord] = scenario.completion
                        ? [.init(text: scenario.text, typed_syllables: Array(scenario.reading.prefix(4)),
                                 normalized_syllables: scenario.reading, type: .expressionCompletion)]
                        : [.init(text: scenario.text, normalized_syllables: scenario.reading)]
                    let delivery = try AIL2WireResultEncoder.delivery(.init(stamp: request.0.stamp,
                        words: words, associations: []), owner: request.1)
                    let rejected = coordinator.rejectedEvents
                    let start = DispatchTime.now().uptimeNanoseconds
                    coordinator.deliverL2(delivery)
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    if coordinator.rejectedEvents != rejected || coordinator.l2Overlay == nil {
                        rejectedDeliveries += 1
                    } else {
                        if scenario.completion {
                            XCTAssertTrue(coordinator.l2Overlay?.candidates.contains { $0.text == scenario.text } ?? false,
                                "\(scenario.name): the Rust proof must publish the completion")
                        }
                        if iteration >= warmups { validation.append(elapsed) }
                    }
                    publisher.overlays.removeAll(keepingCapacity: true)
                } else {
                    missingRequestReasons["provider-port-not-called", default: 0] += 1
                    missingRequests += 1
                }
                if scenario.name == "continuous_commits" {
                    let committed = try XCTUnwrap(host.process(.select(index: 0, nowMs: now)))
                    coordinator.committed(frameGeneration: committed.generation, receipt: nil)
                }
                if scenario.name == "maintenance" {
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
            var record: [String: Any] = ["scenario": scenario.name, "warmups": warmups, "host_key": distribution(key),
                "delivery": ["kind": scenario.completion ? "expression_completion" : "exact",
                             "typed_syllables": scenario.completion ? scenario.reading.prefix(4).joined(separator: " ")
                                 : scenario.reading.joined(separator: " "),
                             "text_scalars": scenario.text.unicodeScalars.count],
                "offscreen_first_candidates": distribution(visible), "l2_validate_apply": distribution(validation),
                "provider_requests": providerRequests, "missing_l2_requests_including_warmups": missingRequests,
                "missing_l2_request_reasons": missingRequestReasons,
                "lifecycle_rejected_events": coordinator.rejectedEvents,
                "lifecycle_rejection_errors": backend.errors,
                "cpu_seconds": cpu(after) - cpu(before), "process_lifetime_peak_rss_bytes": after.ru_maxrss,
                "process_id": getpid(), "single_scenario_selected": selected != nil,
                "rss_scope": "Process high-water RSS includes XCTest/framework/fixture setup, warmups and measurement; run one scenario per fresh process for isolation",
                "allocation_instrumented": allocationCounter != nil,
                "latency_scope": allocationCounter == nil ? "uninstrumented" : "allocation profiler active; exclude these timings from latency acceptance",
                "per_key_allocations": NSNull(), "allocation_limitation": "Not instrumented; use the opt-in test profiling script",
                "scope": "release Rust FFI + Swift host + offscreen production panel; not foreground IMK latency"]
            if allocationCounter != nil {
                XCTAssertEqual(allocations.count, samples * scenario.typedKeys.utf8.count)
                let sorted = allocations.sorted()
                record["per_key_allocations"] = ["samples": allocations.count,
                    "total_events": allocations.reduce(0, +), "events": allocations,
                    "p50_events": sorted[Int(Double(sorted.count - 1) * 0.50)],
                    "p95_events": sorted[Int(Double(sorted.count - 1) * 0.95)],
                    "p99_events": sorted[Int(Double(sorted.count - 1) * 0.99)],
                    "scope": "Successful libmalloc allocation events on the main thread inside synchronous host.process(char); includes realloc, excludes frees, background threads, direct VM allocation, coordinator and panel work"] as [String: Any]
                record["allocation_limitation"] = "macOS malloc_logger SPI; validated by the helper probe; events are churn, not net/live allocation counts or bytes"
            }
            if !maintenance.isEmpty { record["maintenance"] = distribution(maintenance) }
            records.append(record)
            // Preserve all independent scenarios even if one admission gate fails.
            try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys, .prettyPrinted])
                .write(to: URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_PERF_OUTPUT"])))
            XCTAssertEqual(missingRequests, 0, "Unmeasured L2 requests: \(scenario.name)")
            XCTAssertEqual(rejectedDeliveries, 0, "Rejected L2 measurements: \(scenario.name)")
            XCTAssertEqual(coordinator.rejectedEvents, 0, "Rejected scheduler events: \(scenario.name)")
        }
        let data = try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_PERF_OUTPUT"])))
    }
}
