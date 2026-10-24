import AppKit
import CandidatePanelController
import CryptoKit
import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// Task 1（Swift real-FFI 切片）：真实宿主路径基线。
///
/// 路径：`RustHostBridge`（HostExecutionContext 串行队列 D1）→ `RustFFIBackend`
/// → `lx_host_process` → `FrameSnapshot` 深拷贝 → 用 `CandidateTheme.system.font`
/// 真实测宽构造 `CandidateLayoutItem` → `CandidateLayoutEngine.horizontalRows`。
/// 不含 NSPanel 绘制/IMK 客户端往返；仅在 `LINGXI_NAV_PERF_MEASURE_FFI=1` 时运行。
final class SwiftFFINavigationPerformanceTests: XCTestCase {
    private static let warmups = 100
    private static let samples = 10000
    private static let rounds = 5
    private static let width = 420.0
    private static let numberLabelSpacing = 6.0

    private struct Fixture {
        let name: String
        let tsv: String
        let entryCount: Int?
        let keys: String
    }

    private static func fixtures() throws -> [Fixture] {
        let sampleURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../../../core/assets/sample/sample.tsv")
            .standardizedFileURL
        let sample = try String(contentsOf: sampleURL, encoding: .utf8)
        func homophones(_ n: Int) -> String {
            (0..<n).map { String(format: "测%04d\tni\t%d\n", $0, n - $0) }.joined()
        }
        return [
            Fixture(name: "sample", tsv: sample, entryCount: nil, keys: "hao"),
            Fixture(name: "homophones_128", tsv: homophones(128), entryCount: 128, keys: "ni"),
            Fixture(name: "homophones_4096", tsv: homophones(4096), entryCount: 4096, keys: "ni"),
        ]
    }

    /// 与宿主一致的事件注入器：逻辑 100Hz 时间戳由宿主注入，不 sleep。
    private final class Driver {
        let bridge: RustHostBridge
        private var nowMs: UInt64 = 0
        init(bridge: RustHostBridge) { self.bridge = bridge }

        func send(_ make: (UInt64) -> SemanticEvent) -> FrameSnapshot {
            nowMs += 10
            guard let frame = bridge.process(make(nowMs)) else {
                fatalError("FFI 入口返回非 OK")
            }
            return frame
        }

        @discardableResult
        func feed(_ keys: String) -> FrameSnapshot {
            var last: FrameSnapshot?
            for byte in keys.utf8 { last = send { .char(byte, nowMs: $0) } }
            return last!
        }

        @discardableResult
        func resetFeed(_ keys: String) -> FrameSnapshot {
            _ = send { .reset(nowMs: $0) }
            return feed(keys)
        }

        func page(_ delta: Int16) -> FrameSnapshot { send { .movePage(delta: delta, nowMs: $0) } }
    }

    private struct Laid {
        let rows: [[UInt32]]
        let retained: Int
    }

    /// 与 `CandidatePanelView.layoutItems` 相同口径：编号列 + 文本真实字体测宽。
    @inline(never)
    private static func layout(_ frame: FrameSnapshot, font: NSFont, spacing: Double) -> Laid {
        func measure(_ text: String) -> Double {
            Double((text as NSString).size(withAttributes: [.font: font]).width)
        }
        let labels = frame.candidates.indices.map { measure("\(Int(frame.windowStart) + $0 + 1).") }
        let numberColumn = CandidateNumberColumn.width(labelWidths: labels, spacing: numberLabelSpacing)
        let items = frame.candidates.enumerated().map { offset, candidate in
            CandidateLayoutItem(
                absoluteIndex: frame.windowStart &+ UInt32(offset),
                text: candidate.text,
                width: CandidateNumberColumn.cellWidth(textWidth: measure(candidate.text), numberColumn: numberColumn)
            )
        }
        let rows = CandidateLayoutEngine.horizontalRows(items: items, availableWidth: width, rowLimit: 1, spacing: spacing)
        let utf8 = frame.candidates.reduce(0) { $0 + $1.text.utf8.count }
        let rowBytes = rows.count * MemoryLayout<[UInt32]>.stride
            + rows.reduce(0) { $0 + $1.count * MemoryLayout<UInt32>.stride }
        return Laid(rows: rows, retained: utf8 + items.count * MemoryLayout<CandidateLayoutItem>.stride + rowBytes)
    }

    private static func emit(_ record: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        print("NAV_PERF " + String(decoding: data, as: UTF8.self))
    }

    private static func scope(_ op: String) -> String {
        switch op {
        case "warm_navigation": return "alternating_movePage_plus_minus_1_then_real_font_layout_one_row"
        case "cold_publish": return "untimed_reset_feed_backspace_then_timed_last_char_publish_and_layout"
        case "rebuild": return "reset_plus_full_feed_publish_then_layout"
        case "prefix_scan": return "from_window0_movePage_forward_until_target_absolute_index_layout_each_page"
        default: return "single_page_frame_copy_plus_layout_logical_payload_lower_bound"
        }
    }

    func testRealFFINavigationMeasurement() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LINGXI_NAV_PERF_MEASURE_FFI"] == "1" else {
            throw XCTSkip("仅显式 gated Swift real-FFI 测量")
        }
        let identityData = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_NAV_PERF_IDENTITY"])))
        let identity = try XCTUnwrap(JSONSerialization.jsonObject(with: identityData) as? [String: Any])
        let commit = try XCTUnwrap(identity["source_commit"] as? String)
        let tree = try XCTUnwrap(identity["source_tree_sha256"] as? String)
        XCTAssertEqual(commit.count, 40)
        XCTAssertEqual(tree.count, 64)
        let systemMetadata = try XCTUnwrap(identity["metadata"] as? [String: Any])
        let theme = CandidateTheme.system
        let spacing = Double(theme.itemSpacing)
        var checksum: UInt64 = 0

        for fixture in try Self.fixtures() {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("lingxi-swiftffi-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let dictURL = dir.appendingPathComponent("fixture.tsv")
            try fixture.tsv.write(to: dictURL, atomically: true, encoding: .utf8)
            let fixtureHash = SHA256.hash(data: Data(fixture.tsv.utf8)).map { String(format: "%02x", $0) }.joined()
            let bridge = try RustHostBridge(config: HostConfig(dictPath: dictURL.path, learnDir: "",
                                                               pageSize: 45, scheme: HostConfig.schemeQuanpin))
            let driver = Driver(bridge: bridge)
            driver.resetFeed(fixture.keys)
            let last = driver.page(Int16.max)
            XCTAssertFalse(last.hasMore, "fixture 超出一次最大翻页")
            let total = Int(last.windowStart) + last.candidates.count
            XCTAssertGreaterThan(total, 1)
            let caseID = "swiftffi-" + fixture.name

            for op in ["warm_navigation", "cold_publish", "rebuild", "memory"] {
                for round in 0..<Self.rounds {
                    driver.resetFeed(fixture.keys)
                    var timings: [UInt64] = []
                    timings.reserveCapacity(Self.samples)
                    var retainedPeak = 0
                    var warm = 0
                    var observed = 0
                    func run(_ i: Int, timed: Bool) {
                        // prepare（不计时）
                        switch op {
                        case "cold_publish":
                            driver.resetFeed(fixture.keys)
                            _ = driver.send { .backspace(nowMs: $0) }
                        case "prefix_scan":
                            _ = driver.page(Int16.min)
                        default: break
                        }
                        let begin = DispatchTime.now().uptimeNanoseconds
                        var laid: Laid
                        switch op {
                        case "warm_navigation":
                            laid = Self.layout(driver.page(i % 2 == 0 ? 1 : -1), font: theme.candidateFont, spacing: spacing)
                        case "cold_publish":
                            let key = fixture.keys.utf8.last!
                            laid = Self.layout(driver.send { .char(key, nowMs: $0) }, font: theme.candidateFont, spacing: spacing)
                        case "rebuild":
                            laid = Self.layout(driver.resetFeed(fixture.keys), font: theme.candidateFont, spacing: spacing)
                        case "prefix_scan":
                            let target = UInt32(total - 1 - i % min(total, 45))
                            var frame = driver.page(0)
                            laid = Self.layout(frame, font: theme.candidateFont, spacing: spacing)
                            while UInt32(Int(frame.windowStart) + frame.candidates.count) <= target {
                                frame = driver.page(1)
                                laid = Self.layout(frame, font: theme.candidateFont, spacing: spacing)
                            }
                        default:
                            laid = Self.layout(driver.page(0), font: theme.candidateFont, spacing: spacing)
                        }
                        let elapsed = DispatchTime.now().uptimeNanoseconds - begin
                        if timed { timings.append(elapsed); observed += 1 } else { warm += 1 }
                        retainedPeak = max(retainedPeak, laid.retained)
                        checksum &+= UInt64(laid.rows.first?.first ?? 0) &+ UInt64(laid.rows.count)
                    }
                    // 每次迭代独立 autoreleasepool：AppKit 测宽的自动释放对象不得跨样本累积（曾致 21GB footprint）。
                    for i in 0..<Self.warmups { autoreleasepool { run(i, timed: false) } }
                    for i in 0..<Self.samples { autoreleasepool { run(i, timed: true) } }
                    timings.sort()
                    var metadata = systemMetadata
                    metadata["scope"] = "swift_queue_bridge_ffi_copy_real_font_layout"
                    metadata["measurement_scope"] = Self.scope(op)
                    metadata["font_postscript"] = theme.candidateFont.fontName
                    metadata["font_size"] = Double(theme.candidateFont.pointSize)
                    metadata["width"] = Self.width
                    metadata["scale"] = 1
                    metadata["page_size"] = 45
                    metadata["spacing"] = spacing
                    metadata["event_timing"] = NSNull()
                    metadata["logical_100hz_injection"] = true
                    metadata["fixture"] = fixture.name
                    var record: [String: Any] = [
                        "schema_version": 1, "probe": "swift", "category": "real-FFI",
                        "case_id": caseID, "operation": op, "round": round,
                        "warmup_count": warm, "sample_count": observed,
                        "fixture_sha256": fixtureHash, "actual_total": total,
                        "fixture_entry_count": fixture.entryCount.map { $0 as Any } ?? NSNull(),
                        "source_commit": commit, "source_tree_sha256": tree, "metadata": metadata,
                    ]
                    if op == "memory" {
                        record["timing_ns"] = NSNull()
                        record["memory"] = [
                            "peak_process_rss_bytes": NSNull(), "retained_bytes": retainedPeak,
                            "retained_basis": "logical_payload_lower_bound",
                            "observed_peak_payload_bytes": retainedPeak,
                            "observation_count": warm + observed,
                            "accounting_basis": "frame_candidate_UTF8+CandidateLayoutItem_stride*count+row_payload",
                            "accounting_exclusions": "FrameSnapshot_struct_overhead_allocator_COW_font_cache; not_allocator_peak",
                        ]
                    } else {
                        record["memory"] = NSNull()
                        record["timing_ns"] = [
                            "p50": timings[(timings.count - 1) * 50 / 100],
                            "p95": timings[(timings.count - 1) * 95 / 100],
                            "p99": timings[(timings.count - 1) * 99 / 100],
                        ]
                    }
                    try Self.emit(record)
                }
            }
        }
        print("NAV_PERF_CHECKSUM \(checksum)")
        XCTAssertGreaterThan(checksum, 0)
    }
}
