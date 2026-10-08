import Dispatch
import Foundation
import HostSupport
import RustHostBridge
import XCTest

private final class SliceRecordingBackend: HostBackend {
    enum Failure: Error { case stale }

    var trace: [String] = []
    var slice: CandidateSliceSnapshot
    var sliceError: Error?
    var maintainFrame = FrameSnapshot.fixture()

    init(slice: CandidateSliceSnapshot) {
        self.slice = slice
    }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        if case .select = event { trace.append("select") }
        return .fixture()
    }

    func persist() throws {}

    func maintain(nowMs: UInt64) throws -> FrameSnapshot {
        trace.append("maintain")
        return maintainFrame
    }

    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        trace.append("query")
        if let sliceError { throw sliceError }
        return slice
    }

    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        trace.append("setView")
        return maintainFrame
    }

    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

final class CandidateSliceBridgeTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.candidate-slice.queue")

    func testSliceIsOwnedBeforeNextBackendCall() throws {
        let first = CandidateItem(text: "复制前", keySpan: 1, kind: .word, source: .owned)
        let backend = SliceRecordingBackend(slice: CandidateSliceSnapshot(
            generation: 4, sessionId: 0, total: 47, actualStart: 46, items: [first], hasMore: false
        ))
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        let copied = try bridge.querySlice(expectedGeneration: 4, start: 46, limit: 1)
        backend.slice = CandidateSliceSnapshot(generation: 5, sessionId: 0, total: 0, actualStart: 0, items: [], hasMore: false)
        _ = try bridge.setView(expectedGeneration: 4, start: 0, highlight: 0)

        XCTAssertEqual(copied.actualStart, 46)
        XCTAssertEqual(copied.items.count, 1)
        XCTAssertEqual(copied.items[0].text, "复制前")
    }

    func testFailedQueryDoesNotChangePreviouslyCopiedSnapshot() throws {
        let backend = SliceRecordingBackend(slice: CandidateSliceSnapshot(
            generation: 8, sessionId: 0, total: 47, actualStart: 46,
            items: [CandidateItem(text: "保持", keySpan: 1, kind: .word, source: .static)], hasMore: false
        ))
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)
        let copied = try bridge.querySlice(expectedGeneration: 8, start: 46, limit: 1)
        backend.sliceError = SliceRecordingBackend.Failure.stale

        XCTAssertThrowsError(try bridge.querySlice(expectedGeneration: 7, start: 0, limit: 1))
        XCTAssertEqual(copied.items[0].text, "保持")
        XCTAssertEqual(copied.actualStart, 46)
    }

    func testBackendTransactionIsContiguous() throws {
        let backend = SliceRecordingBackend(slice: CandidateSliceSnapshot(
            generation: 1, sessionId: 0, total: 2, actualStart: 0, items: [], hasMore: false
        ))
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        try bridge.withBackendTransaction { backend in
            _ = try backend.querySlice(expectedGeneration: 1, start: 0, limit: 1)
            _ = try backend.process(.select(index: 0, nowMs: 1))
            _ = try backend.maintain(nowMs: 2)
        }

        XCTAssertEqual(backend.trace, ["query", "select", "maintain"])
    }

    func testStaleGenerationIsPropagated() throws {
        let backend = SliceRecordingBackend(slice: .fixture())
        backend.sliceError = SliceRecordingBackend.Failure.stale
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        XCTAssertThrowsError(try bridge.querySlice(expectedGeneration: 0, start: 0, limit: 1))
    }

    private func config() -> HostConfig {
        HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 45, scheme: HostConfig.schemeQuanpin)
    }
}

private extension CandidateSliceSnapshot {
    static func fixture() -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 0, total: 0, actualStart: 0, items: [], hasMore: false)
    }
}

private extension FrameSnapshot {
    static func fixture() -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: [], commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
    }
}
