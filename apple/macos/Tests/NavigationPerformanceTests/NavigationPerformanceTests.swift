import AppKit
import CandidatePanelController
import CryptoKit
import Foundation
import XCTest

/// Task 1（Swift 半线）：候选导航性能 baseline 探针与记录门禁。
///
/// 两类测试：
/// - `testBaselineIncludesPrefixAndPeak`：**记录元数据完整性门禁**（始终运行）。
///   校验本 target 旁提交的 `baseline.json` 含契约要求的身份、逐字段 envelope、
///   `prefix_scan` 计时记录与峰值/驻留内存记录。baseline 未生成或缺字段时必须失败。
/// - 测量探针（本文件后续部分）：仅在 `LINGXI_NAV_PERF_MEASURE=1` 时执行
///   （等价 Rust 侧 `--ignored` 门），输出 `NAV_PERF ` 前缀 JSON 行。
///
/// envelope 契约见 `.superpowers/sdd/2026-10-07-macos-candidate-navigation-repair/task-1-lane-contract.md`。
final class NavigationPerformanceTests: XCTestCase {

    func testLocalMetadataSeparatesSuiteRSSAndAccounting() {
        let valid: [String: Any] = [
            "category": "synthetic-layout", "probe": "swift",
            "warmup_count": 100, "sample_count": 10000,
            "metadata": ["scope": "pure_layout", "scale_effect": "metadata_only"],
            "memory": ["retained_bytes": 4096, "retained_basis": "logical_payload_lower_bound",
                       "peak_process_rss_bytes": NSNull()]
        ]
        XCTAssertTrue(Self.validLocalRecord(valid), "套件 RSS 不应强制为逐 case RSS")
        var wrong = valid
        wrong["sample_count"] = 9999
        XCTAssertFalse(Self.validLocalRecord(wrong))
        wrong = valid
        wrong["category"] = "real-FFI"
        XCTAssertFalse(Self.validLocalRecord(wrong))
        wrong = valid
        wrong["metadata"] = ["scope": "ffi"]
        XCTAssertFalse(Self.validLocalRecord(wrong))
    }

    func testLocalLayoutOversizeAndAnchorRoundTrip() {
        let items = (0..<12).map {
            CandidateLayoutItem(absoluteIndex: UInt32($0), text: "布局样本\($0)", width: $0 == 4 ? 840 : 61)
        }
        let rows = CandidateLayoutEngine.horizontalRows(items: items, availableWidth: 280, rowLimit: items.count, spacing: 2)
        XCTAssertEqual(rows.flatMap { $0 }, Array(0..<12).map(UInt32.init))
        XCTAssertTrue(rows.contains([4]))
        let anchors = rows.compactMap { $0.first }
        for i in 1..<anchors.count {
            XCTAssertEqual(rows[i - 1].first, anchors[i - 1])
            let suffix = Array(items[Int(anchors[i])...])
            XCTAssertEqual(CandidateLayoutEngine.horizontalRows(items: suffix, availableWidth: 280, rowLimit: 1, spacing: 2).first, rows[i])
        }
    }

    private static func validLocalRecord(_ record: [String: Any]) -> Bool {
        guard record["category"] as? String == "synthetic-layout",
              record["probe"] as? String == "swift",
              record["warmup_count"] as? Int == 100,
              record["sample_count"] as? Int == 10000,
              let metadata = record["metadata"] as? [String: Any],
              metadata["scope"] as? String == "pure_layout",
              metadata["scale_effect"] as? String == "metadata_only",
              let memory = record["memory"] as? [String: Any],
              memory["retained_bytes"] as? Int != nil,
              memory["retained_basis"] as? String == "logical_payload_lower_bound"
        else { return false }
        return memory["peak_process_rss_bytes"] == nil || memory["peak_process_rss_bytes"] is NSNull
    }

    private struct LayoutObservation {
        let rows: [[UInt32]]
        // 延长临时全物化/窗口数组寿命至计时后观察；非 allocator 统计。
        let heldItems: [CandidateLayoutItem]?
        let freshStrings: Bool
    }

    private static func fixture(_ count: Int) -> [CandidateLayoutItem] {
        let widths: [Double] = [20, 61, 133, 420]
        return (0..<count).map {
            CandidateLayoutItem(absoluteIndex: UInt32($0), text: "布局探针样本\($0)",
                                width: $0 % 17 == 16 ? 840 : widths[$0 % widths.count])
        }
    }

    private static func rowPayload(_ rows: [[UInt32]]) -> Int {
        rows.count * MemoryLayout<[UInt32]>.stride
            + rows.reduce(0) { $0 + $1.count * MemoryLayout<UInt32>.stride }
    }

    private static func emit(_ record: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        print("NAV_PERF " + String(decoding: data, as: UTF8.self))
    }

    /// 仅纯值旧布局：没有 FFI、字体测量、事件队列或未来 cache API。
    func testSyntheticLayoutMeasurement() throws {
        guard ProcessInfo.processInfo.environment["LINGXI_NAV_PERF_MEASURE"] == "1" else {
            throw XCTSkip("仅显式 gated synthetic-layout 测量")
        }
        let environment = ProcessInfo.processInfo.environment
        let identityPath = try XCTUnwrap(environment["LINGXI_NAV_PERF_IDENTITY"])
        let identityData = try Data(contentsOf: URL(fileURLWithPath: identityPath))
        let identity = try XCTUnwrap(JSONSerialization.jsonObject(with: identityData) as? [String: Any])
        let commit = try XCTUnwrap(identity["source_commit"] as? String)
        let sourceHash = try XCTUnwrap(identity["source_tree_sha256"] as? String)
        XCTAssertEqual(commit.count, 40)
        XCTAssertEqual(sourceHash.count, 64)
        let systemMetadata = try XCTUnwrap(identity["metadata"] as? [String: Any])
        let theme = CandidateTheme.system
        var checksum: UInt64 = 0
        for count in [128, 4096] {
            let items = Self.fixture(count)
            let utf8Bytes = items.reduce(0) { $0 + $1.text.utf8.count }
            let itemSlots = count * MemoryLayout<CandidateLayoutItem>.stride
            let fixtureBytes = items.map { "\($0.absoluteIndex)|\($0.text)|\($0.width)" }.joined(separator: "\n")
            let fixtureHash = SHA256.hash(data: Data(fixtureBytes.utf8)).map { String(format: "%02x", $0) }.joined()
            for width in [280.0, 420.0, 800.0] {
                let allRows = CandidateLayoutEngine.horizontalRows(items: items, availableWidth: width,
                                                                 rowLimit: count, spacing: Double(theme.itemSpacing))
                let anchors = allRows.compactMap { $0.first }
                let retained = itemSlots + utf8Bytes + Self.rowPayload(allRows)
                    + anchors.count * MemoryLayout<UInt32>.stride
                for scale in [1, 2] {
                    for operation in ["forward", "previous_anchor", "cold_publish", "rebuild", "prefix_scan", "expand_collapse"] {
                        let caseID = "layout-n\(count)-w\(Int(width))-s\(scale)-\(operation)"
                        for round in 0..<5 {
                            var metadata = systemMetadata
                            metadata["font_postscript"] = theme.candidateFont.fontName
                            metadata["font_size"] = Double(theme.candidateFont.pointSize)
                            metadata["width"] = width
                            metadata["scale"] = scale
                            metadata["scale_effect"] = "metadata_only"
                            metadata["scope"] = "pure_layout"
                            metadata["measurement_scope"] = Self.scope(operation)
                            metadata["event_timing"] = NSNull()
                            metadata["measured_operation"] = operation
                            metadata["width_basis"] = "synthetic_preassigned_points_not_font_measurement"
                            metadata["spacing"] = Double(theme.itemSpacing)
                            metadata["rss_scope"] = "external_swift_test_command_suite_only"
                            var samples: [UInt64] = []
                            samples.reserveCapacity(10000)
                            var warmups = 0
                            var observed = 0
                            var peakPayload = retained
                            func run(_ iteration: Int, timed: Bool) {
                                let begin = DispatchTime.now().uptimeNanoseconds
                                let result = Self.perform(operation, iteration: iteration, items: items,
                                                          anchors: anchors, width: width, spacing: Double(theme.itemSpacing))
                                let elapsed = DispatchTime.now().uptimeNanoseconds - begin
                                if timed { samples.append(elapsed); observed += 1 } else { warmups += 1 }
                                // 与 timing 同一迭代边界，每次真实输出均观察；计算不计入 timing。
                                let temporary = Self.rowPayload(result.rows)
                                    + (result.heldItems?.count ?? 0) * MemoryLayout<CandidateLayoutItem>.stride
                                    + (result.freshStrings ? utf8Bytes : 0)
                                peakPayload = max(peakPayload, retained + temporary)
                                checksum &+= UInt64(result.rows.count)
                                checksum &+= UInt64(result.rows.first?.first ?? 0)
                                checksum &+= UInt64(result.rows.last?.last ?? 0)
                                withExtendedLifetime(result) {}
                            }
                            for iteration in 0..<100 { run(iteration, timed: false) }
                            for iteration in 0..<10000 { run(iteration, timed: true) }
                            samples.sort()
                            var record: [String: Any] = [
                                "schema_version": 1, "probe": "swift", "category": "synthetic-layout",
                                "case_id": caseID, "operation": ["forward", "previous_anchor"].contains(operation) ? "warm_navigation" : operation,
                                "round": round, "warmup_count": warmups, "sample_count": observed,
                                "fixture_sha256": fixtureHash, "actual_total": items.count,
                                "fixture_entry_count": items.count, "source_commit": commit,
                                "source_tree_sha256": sourceHash, "metadata": metadata,
                                "timing_ns": ["p50": samples[(samples.count - 1) * 50 / 100],
                                              "p95": samples[(samples.count - 1) * 95 / 100],
                                              "p99": samples[(samples.count - 1) * 99 / 100]],
                                "memory": NSNull()
                            ]
                            try Self.emit(record)
                            record["operation"] = "memory"
                            record["timing_ns"] = NSNull()
                            record["memory"] = [
                                "peak_process_rss_bytes": NSNull(), "retained_bytes": retained,
                                "retained_basis": "logical_payload_lower_bound",
                                "observed_peak_payload_bytes": peakPayload,
                                "observation_count": warmups + observed,
                                "accounting_basis": "item_count*MemoryLayout.stride+fixture_UTF8_count+row_count*Array_stride+index_count*UInt32_stride+anchor_payload; simultaneous_result_slots_and_fresh_UTF8",
                                "accounting_exclusions": "allocator_headers_capacity_rounding_COW_string_storage_font_runtime_samples_toolchain; not_allocator_peak"
                            ]
                            XCTAssertTrue(Self.validLocalRecord(record))
                            try Self.emit(record)
                        }
                    }
                }
            }
        }
        print("NAV_PERF_CHECKSUM \(checksum)")
        XCTAssertGreaterThan(checksum, 0)
    }

    private static func scope(_ operation: String) -> String {
        switch operation {
        case "forward": return "known_next_anchor_copy_at_most_45_items_then_one_row_greedy; harness_anchor_table"
        case "previous_anchor": return "known_previous_anchor_copy_at_most_45_items_then_one_row_greedy; harness_anchor_table"
        case "cold_publish": return "fresh_full_synthetic_materialization_then_first_five_rows; no_FFI"
        case "rebuild": return "retained_full_items_greedy_all_rows_rebuild"
        case "prefix_scan": return "unknown_anchor_greedy_all_rows_from_zero_then_find_near_end_index"
        default: return "known_anchor_45_item_window_greedy_five_rows_then_one_row; no_UI"
        }
    }

    @inline(never)
    private static func perform(_ operation: String, iteration: Int, items: [CandidateLayoutItem],
                                anchors: [UInt32], width: Double, spacing: Double) -> LayoutObservation {
        switch operation {
        case "cold_publish":
            let fresh = fixture(items.count)
            return LayoutObservation(rows: CandidateLayoutEngine.horizontalRows(items: fresh, availableWidth: width, rowLimit: 5, spacing: spacing), heldItems: fresh, freshStrings: true)
        case "rebuild":
            return LayoutObservation(rows: CandidateLayoutEngine.horizontalRows(items: items, availableWidth: width, rowLimit: items.count, spacing: spacing), heldItems: nil, freshStrings: false)
        case "prefix_scan":
            let rows = CandidateLayoutEngine.horizontalRows(items: items, availableWidth: width, rowLimit: items.count, spacing: spacing)
            let target = UInt32(items.count - 1 - iteration % min(items.count, 45))
            let found = rows.firstIndex { $0.contains(target) }
            // 保留完整扫描临时数组，found 被消费以免 release 优化移除查找。
            var observed = rows
            observed.append(found.map { [UInt32($0)] } ?? [])
            return LayoutObservation(rows: observed, heldItems: nil, freshStrings: false)
        default:
            let position = operation == "previous_anchor"
                ? (anchors.count - 1 - iteration % anchors.count)
                : iteration % anchors.count
            let start = Int(anchors[position])
            let window = Array(items[start..<min(start + CandidateLayoutEngine.maximumCandidateWindow, items.count)])
            if operation == "expand_collapse" {
                let expanded = CandidateLayoutEngine.horizontalRows(items: window, availableWidth: width, rowLimit: 5, spacing: spacing)
                let collapsed = CandidateLayoutEngine.horizontalRows(items: window, availableWidth: width, rowLimit: 1, spacing: spacing)
                return LayoutObservation(rows: expanded + collapsed, heldItems: window, freshStrings: false)
            }
            return LayoutObservation(rows: CandidateLayoutEngine.horizontalRows(items: window, availableWidth: width, rowLimit: 1, spacing: spacing), heldItems: window, freshStrings: false)
        }
    }

    // MARK: - 记录门禁（RED → GREEN）

    /// baseline 记录必须包含 prefix（前向参考扫描）与 peak（内存峰值）观测，
    /// 且每条记录携带完整身份与实测计数。
    func testBaselineIncludesPrefixAndPeak() throws {
        let recordURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("baseline.json")
        guard let data = FileManager.default.contents(atPath: recordURL.path) else {
            XCTFail("baseline.json 缺失：尚未运行测量探针生成 Swift 半线 baseline 记录（\(recordURL.lastPathComponent)）")
            return
        }
        let parsed = try JSONSerialization.jsonObject(with: data)
        guard let root = parsed as? [String: Any] else {
            XCTFail("baseline.json 顶层必须是 JSON 对象")
            return
        }

        // 顶层身份
        XCTAssertEqual(root["schema_version"] as? Int, 1, "schema_version 必须为 1")
        XCTAssertEqual(root["probe"] as? String, "swift", "probe 必须为 swift")
        // 2026-10-08 修订（spec，c987d54）：Swift 侧有两个独立 producer——`swift`（synthetic-layout）
        // 与 `swiftffi`（real-FFI，case_id 前缀 `swiftffi-`），各有自己的冻结身份与 suite RSS，
        // 不得拼成单一身份；`swiftffi` 不含 prefix_scan，prefix 由 `swift` 的 synthetic-layout 覆盖。
        guard let producers = root["producers"] as? [String: [String: Any]] else {
            XCTFail("缺 producers（swift / swiftffi 各自身份）")
            return
        }
        let expectedCategory = ["swift": "synthetic-layout", "swiftffi": "real-FFI"]
        XCTAssertEqual(Set(producers.keys), Set(expectedCategory.keys), "producers 必须恰为 swift 与 swiftffi")
        for (name, producer) in producers {
            XCTAssertEqual((producer["source_commit"] as? String)?.count, 40, "\(name) source_commit 必须是 40 位 hex")
            XCTAssertEqual((producer["source_tree_sha256"] as? String)?.count, 64, "\(name) source_tree_sha256 必须是 64 位 hex")
            // 外部峰值：/usr/bin/time -l 的 maximum resident set size（不是 phys_footprint）
            let externalPeak = producer["external_peak_process_rss_bytes"] as? Int
            XCTAssertNotNil(externalPeak, "\(name) 缺 external_peak_process_rss_bytes（/usr/bin/time -l 峰值）")
            XCTAssertGreaterThan(externalPeak ?? 0, 0, "\(name) 外部 RSS 峰值不得为 0 或缺失")
        }
        func producerName(_ record: [String: Any]) -> String {
            (record["case_id"] as? String)?.hasPrefix("swiftffi-") == true ? "swiftffi" : "swift"
        }

        guard let records = root["records"] as? [[String: Any]], !records.isEmpty else {
            XCTFail("records 缺失或为空")
            return
        }

        let categories = Set(records.compactMap { $0["category"] as? String })
        XCTAssertTrue(categories.contains("real-FFI"), "缺 real-FFI 类别记录")
        XCTAssertTrue(categories.contains("synthetic-layout"), "缺 synthetic-layout 类别记录")

        var hasPrefixScan = false
        var recordsPerProducer: [String: Int] = [:]
        // 外部 suite RSS 在顶层验证；逐 case 只验证独立 payload accounting。
        var hasMemoryAccounting = false
        var hasMemoryRetained = false
        // 每个 case_id+operation+fixture 组合必须 round 0...4 齐全
        var roundsPerCase: [String: Set<Int>] = [:]

        for (index, record) in records.enumerated() {
            let label = "records[\(index)] (\(record["case_id"] as? String ?? "?"))"
            XCTAssertEqual(record["schema_version"] as? Int, 1, label)
            XCTAssertEqual(record["probe"] as? String, "swift", label)
            XCTAssertFalse((record["case_id"] as? String)?.isEmpty ?? true, "\(label) 缺 case_id")
            XCTAssertTrue(
                ["real-Engine", "real-FFI", "synthetic-layout"].contains(record["category"] as? String ?? ""),
                "\(label) category 非法"
            )
            XCTAssertFalse((record["operation"] as? String)?.isEmpty ?? true, "\(label) 缺 operation")
            guard let round = record["round"] as? Int, (0...4).contains(round) else {
                XCTFail("\(label) round 缺失或越界（须 0...4）")
                continue
            }
            XCTAssertEqual((record["fixture_sha256"] as? String)?.count, 64, "\(label) fixture_sha256 须 64 位 hex")
            XCTAssertGreaterThan(record["actual_total"] as? Int ?? 0, 0, "\(label) actual_total 必须实测且 > 0")
            let name = producerName(record)
            recordsPerProducer[name, default: 0] += 1
            XCTAssertEqual(record["category"] as? String, expectedCategory[name], "\(label) category 与 producer \(name) 不符")
            XCTAssertEqual(record["source_commit"] as? String, producers[name]?["source_commit"] as? String,
                           "\(label) source_commit 与 producer \(name) 不一致")
            XCTAssertEqual(record["source_tree_sha256"] as? String, producers[name]?["source_tree_sha256"] as? String,
                           "\(label) source_tree_sha256 与 producer \(name) 不一致")
            guard record["metadata"] is [String: Any] else {
                XCTFail("\(label) 缺 metadata")
                continue
            }

            let operation = record["operation"] as? String ?? ""
            let timing = record["timing_ns"] as? [String: Any]
            let memory = record["memory"] as? [String: Any]

            if operation == "memory" {
                XCTAssertNil(timing, "\(label) memory 记录不应带 timing_ns")
                XCTAssertNotNil(memory, "\(label) memory 记录缺 memory 字段")
                if let memory {
                    let retained = memory["retained_bytes"] as? Int
                    let payloadPeak = memory["observed_peak_payload_bytes"] as? Int
                    XCTAssertNotNil(retained, "\(label) retained_bytes 缺失")
                    XCTAssertNotNil(memory["retained_basis"], "\(label) 须注明 retained_bytes 的测算口径")
                    XCTAssertNotNil(memory["accounting_basis"], "\(label) 缺 accounting_basis")
                    XCTAssertGreaterThanOrEqual(payloadPeak ?? -1, retained ?? 0, "\(label) 缺逐 case 临时 payload accounting")
                    XCTAssertEqual(memory["observation_count"] as? Int, 10100, "\(label) 须观察同一迭代边界")
                    XCTAssertTrue(memory["peak_process_rss_bytes"] == nil || memory["peak_process_rss_bytes"] is NSNull,
                                  "\(label) suite RSS 不得冒充逐 case RSS")
                    hasMemoryAccounting = hasMemoryAccounting || payloadPeak != nil
                    hasMemoryRetained = hasMemoryRetained || retained != nil
                }
            } else {
                XCTAssertNil(memory, "\(label) 计时记录不应带 memory 字段")
                XCTAssertNotNil(timing, "\(label) 计时记录缺 timing_ns")
                // 计时记录必须遵守 brief 的实测计数纪律
                XCTAssertEqual(record["warmup_count"] as? Int, 100, "\(label) warmup_count 须实测为 100")
                XCTAssertEqual(record["sample_count"] as? Int, 10000, "\(label) sample_count 须实测为 10000")
                if let timing {
                    guard let p50 = timing["p50"] as? Int,
                          let p95 = timing["p95"] as? Int,
                          let p99 = timing["p99"] as? Int else {
                        XCTFail("\(label) timing_ns 缺 p50/p95/p99")
                        continue
                    }
                    XCTAssertGreaterThan(p50, 0, "\(label) p50 不得为 0")
                    XCTAssertLessThanOrEqual(p50, p95, "\(label) p50<=p95<=p99 顺序")
                    XCTAssertLessThanOrEqual(p95, p99, "\(label) p50<=p95<=p99 顺序")
                }
                if operation == "prefix_scan" {
                    XCTAssertEqual(name, "swift", "\(label) swiftffi 的 prefix_scan 不是冻结口径")
                    hasPrefixScan = true
                }
            }

            let fixtureKey = (record["fixture_entry_count"] as? Int).map(String.init) ?? "none"
            let caseKey = "\(record["case_id"] ?? "?")|\(operation)|\(fixtureKey)"
            roundsPerCase[caseKey, default: []].insert(round)
        }

        for name in expectedCategory.keys {
            XCTAssertGreaterThan(recordsPerProducer[name] ?? 0, 0, "缺 producer \(name) 的记录")
        }
        XCTAssertTrue(hasPrefixScan, "缺 prefix_scan 计时记录（旧全表物化后前向 greedy 参考成本）")
        XCTAssertTrue(hasMemoryAccounting, "缺逐 case 临时内存 payload accounting（非 allocator peak）")
        XCTAssertTrue(hasMemoryRetained, "缺驻留内存观测（retained_bytes）")
        for (caseKey, rounds) in roundsPerCase {
            XCTAssertEqual(rounds, Set(0...4), "\(caseKey) 的 5 个独立轮不齐全：\(rounds.sorted())")
        }
    }
}
