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
    /// `config.json`、学习目录或 凭据存储。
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

    /// 真实 `lx_host_display_pinyin` + `lx_host_select_l2_candidate` 的 getter / null / stale 语义。
    ///
    /// 配置只来自 `LINGXI_T7_DICT` 与本次新建的临时 learnDir。覆盖点：
    /// 1. 有剩余键时帧携带无空格展示拼音（getter 字节已立即复制）；
    /// 2. 空合同时 `displayPinyin == ""`（getter 成功且为空），不是 nil；
    /// 3. 没有已发布 L2 token 时选词必须 stale；generation 陈旧也必须 stale；
    /// 4. stale 选词零副作用：仍能继续推进输入。
    func testRealBackendDisplayPinyinAndL2SelectionStaleSemantics() throws {
        guard let dictPath = ProcessInfo.processInfo.environment["LINGXI_T7_DICT"] else {
            throw XCTSkip("设置 LINGXI_T7_DICT 指向原创临时 TSV 构建出的 .lx 后运行真实 FFI 测试")
        }
        let learnURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-l2-select-learn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: learnURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learnURL) }

        let backend = try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: learnURL.path,
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin
        ))
        defer { backend.destroy() }

        let composed = try backend.process(.char(0x6E, nowMs: 1))  // "n"
        let pinyin = try XCTUnwrap(composed.displayPinyin, "真实后端必须有 display_pinyin getter")
        XCTAssertFalse(pinyin.isEmpty)
        XCTAssertFalse(pinyin.contains(" "), "展示拼音必须无空格")
        XCTAssertEqual(composed.markedText, "n", "raw preedit 不变")
        XCTAssertEqual(composed.panelEchoText, pinyin)

        // 没有已发布 L2 token：任何 token 都只能 stale，且不提交。
        XCTAssertThrowsError(
            try backend.selectL2Candidate(tokenID: 1, generation: composed.generation)
        ) { error in
            XCTAssertEqual((error as? BridgeError)?.status, BridgeStatus.staleResult)
        }
        // generation 陈旧同样 stale，即使 token 存在。
        XCTAssertThrowsError(
            try backend.selectL2Candidate(tokenID: 0, generation: composed.generation &+ 1)
        ) { error in
            XCTAssertEqual((error as? BridgeError)?.status, BridgeStatus.staleResult)
        }

        // stale 选词零副作用：继续输入仍推进，旧帧文本仍可读（已深拷贝）。
        let continued = try backend.process(.char(0x69, nowMs: 2))  // "i"
        XCTAssertEqual(composed.markedText, "n")
        XCTAssertEqual(composed.displayPinyin, pinyin)
        XCTAssertEqual(continued.markedText, "ni")
        XCTAssertEqual(continued.displayPinyin, "ni")

        // 提交后空合成：getter 成功且为空串；Enter 沿用既有语义
        //（preedit 清空、文本走 commit），不伪造 committed 段。
        let committed = try backend.process(.enter(nowMs: 3))
        XCTAssertEqual(committed.displayPinyin, "")
        XCTAssertEqual(committed.commit, "ni")
        XCTAssertEqual(committed.preedit.map(\.text), [])
        XCTAssertEqual(committed.panelEchoText, "")
        XCTAssertEqual(committed.markedText, "")
    }
}
