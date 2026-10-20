import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// L2 promotion 真实 staticlib 集成测试（生产默认配置）。
///
/// 生产链路没有可用的 risk calibration：readiness 只会是「带非零 rejection 的 pending」
/// 或「什么都没有」。本文件验证**拒绝**语义：
/// - `apply` 不带任何 test-only 强制符号也绝不会安装投影（零副作用，抛 `STALE_RESULT`）；
/// - 每次取帧的 `promotionSnapshot` 是 `nil`（没有投影时不能被伪造）；
/// - 陈旧 / 任意 `(displayRevision, stableID)` 只能被 Rust 拒绝，Swift 侧无绕过入口。
///
/// 没有明确提供原创 TSV 词库时跳过，避免把环境缺失伪装成成功。
final class L2PromotionFFITests: XCTestCase {
    private func makeBackend() throws -> (RustFFIBackend, URL) {
        guard let dictPath = ProcessInfo.processInfo.environment["LINGXI_T7_DICT"] else {
            throw XCTSkip("设置 LINGXI_T7_DICT 指向原创临时 TSV 构建出的 .lx 后运行真实 FFI 测试")
        }
        let learnURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-l2promo-learn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: learnURL, withIntermediateDirectories: true)
        let backend = try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: learnURL.path,
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin
        ))
        return (backend, learnURL)
    }

    /// 生产（无校准）路径：readiness 不可应用、apply / select 一律被拒绝且零副作用。
    func testNoCalibrationReadinessIsNotApplicableAndApplyIsRejected() throws {
        let (backend, learnURL) = try makeBackend()
        let backendBox = backend
        defer {
            backendBox.destroy()
            try? FileManager.default.removeItem(at: learnURL)
        }

        let frame = try backend.process(.char(0x6E, nowMs: 1))  // "n"
        let generation = frame.generation
        XCTAssertGreaterThan(generation, 0)
        // 没有已安装投影：帧上必须为 nil（不得伪造空投影）。
        XCTAssertNil(frame.promotionSnapshot)

        // 无已安装投影 ⇒ snapshot getter 为 nil（Rust STALE_RESULT），不是抛错。
        XCTAssertNil(backend.l2PromotionSnapshot(generation: generation))

        let readiness = backend.l2PromotionReadiness(generation: generation)
        if let readiness {
            XCTAssertEqual(readiness.frameGeneration, generation)
            XCTAssertFalse(
                readiness.canApply,
                "生产（risk 未测量 / calibration 缺失）不得出现可应用的 readiness"
            )
            XCTAssertFalse(readiness.isInstalled, "未安装投影时不得声称 installed")
            if readiness.isPending {
                XCTAssertNotEqual(readiness.rejection, 0, "pending 必须携带拒绝码")
            }
        }

        // 任何 apply 都必须被 Rust 拒绝（stale / 无 pending / 拒绝码），并零副作用。
        XCTAssertThrowsError(try backend.applyL2Promotion(
            generation: generation, displayRevision: 1, stableID: 1
        ))
        XCTAssertNil(backend.l2PromotionSnapshot(generation: generation))

        // 没有投影时 select 也必须被拒绝。
        XCTAssertThrowsError(try backend.selectL2PromotionTarget(
            generation: generation, displayRevision: 1, stableID: 1
        ))

        // 拒绝不得破坏正常输入：状态与帧仍可用。
        let after = try backend.process(.char(0x69, nowMs: 2))  // "i"
        XCTAssertTrue(after.generation >= generation)
        XCTAssertNil(after.promotionSnapshot)
    }

    /// 陈旧 generation 的只读 getter 与写入口都是 fail-closed。
    func testStaleGenerationIsRejected() throws {
        let (backend, learnURL) = try makeBackend()
        let backendBox = backend
        defer {
            backendBox.destroy()
            try? FileManager.default.removeItem(at: learnURL)
        }

        let frame = try backend.process(.char(0x6E, nowMs: 1))
        let stale = frame.generation &+ 1_000
        XCTAssertNil(backend.l2PromotionReadiness(generation: stale))
        XCTAssertNil(backend.l2PromotionSnapshot(generation: stale))
        XCTAssertThrowsError(try backend.applyL2Promotion(
            generation: stale, displayRevision: 0, stableID: 0
        ))
        XCTAssertThrowsError(try backend.selectL2PromotionTarget(
            generation: stale, displayRevision: 0, stableID: 0
        ))
    }

    /// `canAcceptInputKey` 是真实静态导出（`lingxi_track_a.h`），销毁句柄后必须 fail-closed。
    func testCanAcceptInputKeyIsStaticCallAndFailsClosedAfterDestroy() throws {
        let (backend, learnURL) = try makeBackend()
        defer { try? FileManager.default.removeItem(at: learnURL) }

        _ = try backend.process(.char(0x6E, nowMs: 1))
        _ = backend.canAcceptInputKey(0x6E)  // 必须真实调用且不崩溃
        backend.destroy()
        XCTAssertFalse(backend.canAcceptInputKey(0x6E), "销毁句柄后不得接受按键")
    }
}
