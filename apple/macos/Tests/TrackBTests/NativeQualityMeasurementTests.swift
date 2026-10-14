import AIProvider
import Foundation
import XCTest

/// 唯一 Task3 native entry；普通单测默认 skip，authorize/provenance 完成前无 System backend。
final class NativeQualityMeasurementTests: XCTestCase {
    func testAuthorizedPhase() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["LINGXI_NATIVE_FM_QUALITY"] == "1" else {
            throw XCTSkip("native FM phase requires separate user authorization")
        }
        let (manifest, verified) = try nativeVerifiedProvenance(environment: environment)
        let run = try authorize(environment: environment, manifest: manifest, verified: verified)
        let writer = try PrivateArtifactWriter(run: run)
        let summary: PhaseSummary
        do {
            summary = try await runPhase(run, backendFactory: { SystemFoundationModelBackend() }, artifactWriter: writer)
        } catch let failure as PhaseExecutionFailure {
            try await writer.writeSummary(failure.summary)
            try await writer.writeBlocker()
            throw failure
        }
        try await writer.writeSummary(summary)
        XCTAssertTrue(summary.complete, "blocked: model unavailable or incomplete phase; fallback recorded")
        XCTAssertFalse(summary.blocked)
        // 本入口只提供真实测量；Task5 的 AND 门尚未实现，不宣称质量验收通过。
    }
}
