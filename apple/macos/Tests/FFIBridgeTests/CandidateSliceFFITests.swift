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

    /// 真实 `RustFFIBackend.setScheme` / `setJianpin` 的 setter → `lx_host_current_frame`
    /// 集成路径（Task 6 reviewer I1）。
    ///
    /// 配置只来自 `LINGXI_T7_DICT` 与本次新建的临时 learnDir，不读取用户
    /// `config.json`、学习目录或 Keychain。
    ///
    /// 覆盖点：v2 `LxHostConfig` 构造 → 真实 C 符号 → setter 后取回刚发布的帧 →
    /// 帧内文本立即深拷贝（后续使借用失效的调用之后仍可读）→ 后续输入照常推进。
    func testRealBackendSetSchemeAndSetJianpinReturnOwnedFrames() throws {
        guard let dictPath = ProcessInfo.processInfo.environment["LINGXI_T7_DICT"] else {
            throw XCTSkip("设置 LINGXI_T7_DICT 指向原创临时 TSV 构建出的 .lx 后运行真实 FFI 测试")
        }
        let learnURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-task6-learn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: learnURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learnURL) }

        let backend = try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: learnURL.path,
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin,
            jianpinEnabled: true
        ))
        defer { backend.destroy() }

        let initial = try backend.process(.char(0x6E, nowMs: 1))  // "n"
        XCTAssertFalse(initial.markedText.isEmpty, "前置条件：有未提交合成才能验证 setter 的清空语义")

        let schemeFrame = try backend.setScheme(HostConfig.schemeXiaohe)
        // 方案切换清空未提交合成；若取到的是旧帧，这里仍会读到 "n"。
        XCTAssertEqual(schemeFrame.markedText, "", "setScheme 后必须取回刚发布的清空帧")
        XCTAssertGreaterThan(schemeFrame.generation, initial.generation)
        let schemePreedit = schemeFrame.preedit.map(\.text)
        let schemeCandidates = schemeFrame.candidates.map(\.text)

        // setJianpin 入口会终止上一帧的借用；decode 未深拷贝时这里读到的是失效内存。
        let jianpinFrame = try backend.setJianpin(false)
        XCTAssertEqual(schemeFrame.preedit.map(\.text), schemePreedit)
        XCTAssertEqual(schemeFrame.candidates.map(\.text), schemeCandidates)
        XCTAssertGreaterThanOrEqual(jianpinFrame.generation, schemeFrame.generation)
        let jianpinPreedit = jianpinFrame.preedit.map(\.text)

        // setter 之后仍能继续推进输入，帧可解码且 generation 不回退。
        let continued = try backend.process(.char(0x68, nowMs: 2))  // "h"
        XCTAssertGreaterThanOrEqual(continued.generation, jianpinFrame.generation)
        XCTAssertEqual(jianpinFrame.preedit.map(\.text), jianpinPreedit)

        let continuedPreedit = continued.preedit.map(\.text)
        XCTAssertFalse(continuedPreedit.isEmpty, "setter 之后输入必须仍产生可解码的 preedit")

        try backend.persist()
        XCTAssertEqual(continued.preedit.map(\.text), continuedPreedit)
    }
}
