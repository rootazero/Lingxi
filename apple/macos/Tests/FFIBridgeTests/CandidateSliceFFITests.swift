import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// 真实 staticlib 连接测试。没有明确提供原创 TSV 词库时跳过，避免把环境缺失伪装成成功。
final class CandidateSliceFFITests: XCTestCase {
    func testOwnedSliceSurvivesSubsequentCalls() throws {
        guard let dictPath = ProcessInfo.processInfo.environment["LINGXI_T7_DICT"] else {
            throw XCTSkip("设置 LINGXI_T7_DICT 指向原创临时 TSV 构建出的 .lx 后运行真实 FFI 测试")
        }
        let learnURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-t7-learn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: learnURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learnURL) }

        let backend = try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: learnURL.path,
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin
        ))
        defer { backend.destroy() }

        let frame = try backend.process(.char(0x6E, nowMs: 1))
        let first = try backend.querySlice(expectedGeneration: frame.generation, start: 0, limit: 45)
        let copied = first.items.map(\.text)
        let next = try backend.querySlice(expectedGeneration: first.generation, start: first.actualStart, limit: 1)
        XCTAssertEqual(first.items.map(\.text), copied)
        XCTAssertLessThanOrEqual(next.items.count, 1)

        let total = first.total
        let view = try backend.setView(
            expectedGeneration: first.generation,
            start: total == 0 ? 0 : 0,
            highlight: total == 0 ? 0 : 0
        )
        XCTAssertEqual(view.generation, first.generation)
        try backend.persist()
        _ = try backend.maintain(nowMs: 2)
    }
}
