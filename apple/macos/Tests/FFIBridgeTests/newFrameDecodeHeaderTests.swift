import CLingxiTrackA
import Foundation
import RustHostBridge
@testable import RustHostBridgeFFI
import XCTest

/// `decode` 的 ABI 头校验：先读偏移 0/4 的 `size` / `version`，再解引用其余字段。
///
/// 这些用例只用**本地伪造**的 `LxFrame`（不连接 Rust staticlib），验证：
/// - 头非法时抛 `malformedABI`（`internalError` / stage `abi`），且**不**解引用
///   `preedit_ptr` / `candidates_ptr`（用例把它们填成必然崩溃的哨兵地址并给出非零
///   数量，若我先读载荷，测试进程会直接崩，而不是通过）。
/// - 头合法时照常深拷贝；`generation == 0` 不是错误（错误帧可能为 0），
///   不额外加 generation 限制。
final class newFrameDecodeHeaderTests: XCTestCase {
    /// 必然不可解引用的哨兵指针（0x1 在 arm64 / x86_64 上都无有效映射）。
    private typealias PreeditPointer = UnsafePointer<LxPreedit>
    private typealias CandidatePointer = UnsafePointer<LxCandidate>

    private static let validSize = UInt32(MemoryLayout<LxFrame>.size)
    private static let validVersion = UInt32(LX_ABI_VERSION)
    private static let sentinelCount: UInt32 = 3

    /// 构造一帧宿主意定义的 `LxFrame`。
    ///
    /// `payloadIsSentinel == true` 时把 preedit / candidates 指针填成非法哨兵并给出
    /// 非零数量：这证明解码在头校验失败时**没有**触碰这些字段。
    private func makeFrame(
        size: UInt32,
        version: UInt32,
        generation: UInt64 = 0,
        sessionId: UInt64 = 0,
        payloadIsSentinel: Bool = false
    ) -> LxFrame {
        let preeditPointer: PreeditPointer? =
            payloadIsSentinel ? PreeditPointer(bitPattern: 0x1) : nil
        let candidatePointer: CandidatePointer? =
            payloadIsSentinel ? CandidatePointer(bitPattern: 0x1) : nil
        let count = payloadIsSentinel ? Self.sentinelCount : 0
        return LxFrame(
            size: size,
            version: version,
            generation: generation,
            session_id: sessionId,
            preedit_ptr: preeditPointer,
            preedit_count: count,
            has_more: payloadIsSentinel ? 1 : 0,
            candidates_ptr: candidatePointer,
            candidate_count: count,
            window_start: payloadIsSentinel ? 7 : 0,
            highlight: payloadIsSentinel ? 99 : 0,
            truncated: 0,
            commit: LxBytes(ptr: nil, len: 0, _pad: 0),
            persist_hint: 0,
            error_stage: 0,
            error_code: 0,
            error_flags: 0,
            error_detail: LxBytes(ptr: nil, len: 0, _pad: 0)
        )
    }

    /// 断言抛出的是 `malformedABI`（`internalError` / stage `abi`），且没有降级成默认 L1 帧。
    private func assertMalformedABI(
        _ frame: LxFrame,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var pointer: UnsafePointer<LxFrame>?
        withUnsafePointer(to: frame) { pointer = $0 }
        guard let pointer else {
            return XCTFail("栈上 frame 地址不可用", file: file, line: line)
        }
        XCTAssertThrowsError(try RustFFIBackend.decode(pointer), file: file, line: line) { error in
            guard let bridgeError = error as? BridgeError else {
                return XCTFail("期望 BridgeError，实际 \(error)", file: file, line: line)
            }
            XCTAssertEqual(bridgeError.status, BridgeStatus.internalError, file: file, line: line)
            XCTAssertEqual(bridgeError.stage, BridgeStage.abi, file: file, line: line)
        }
    }

    func testDecodeRejectsShortDeclaredSizeBeforeTouchingPayload() {
        // size 谎报为 48（v1 时代长度），头校验必须先拒绝：载荷指向哨兵且数量非零，
        // 若先解引用就会崩溃而不是抛错。
        assertMalformedABI(makeFrame(
            size: 48,
            version: Self.validVersion,
            payloadIsSentinel: true
        ))
    }

    func testDecodeRejectsMismatchedVersionBeforeTouchingPayload() {
        assertMalformedABI(makeFrame(
            size: Self.validSize,
            version: Self.validVersion &+ 1,
            payloadIsSentinel: true
        ))
    }

    func testDecodeRejectsZeroHeader() {
        // 旧测试假帧常见形态：整帧 0。必须表现为可捕获的 malformedABI，而非默认帧。
        assertMalformedABI(makeFrame(size: 0, version: 0, payloadIsSentinel: true))
    }

    func testDecodeAcceptsValidHeaderWithoutGenerationRestriction() throws {
        let frame = makeFrame(
            size: Self.validSize,
            version: Self.validVersion,
            generation: 0,
            sessionId: 9
        )
        let snapshot = try withUnsafePointer(to: frame) { try RustFFIBackend.decode($0) }
        XCTAssertEqual(snapshot.generation, 0, "generation == 0 是合法帧（错误帧可能为 0）")
        XCTAssertEqual(snapshot.sessionId, 9)
        XCTAssertTrue(snapshot.preedit.isEmpty)
        XCTAssertTrue(snapshot.candidates.isEmpty)
        XCTAssertNil(snapshot.commit)
        XCTAssertNil(snapshot.error)
        XCTAssertFalse(snapshot.hasMore)
        XCTAssertFalse(snapshot.truncated)
        XCTAssertEqual(snapshot.windowStart, 0)
        XCTAssertEqual(snapshot.highlight, 0)
    }

    func testDecodeCopiesValidHeaderFields() throws {
        var frame = makeFrame(
            size: Self.validSize,
            version: Self.validVersion,
            generation: 42,
            sessionId: 7
        )
        frame.window_start = 5
        frame.highlight = 6
        frame.has_more = 1
        frame.truncated = 1
        frame.persist_hint = 2
        let snapshot = try withUnsafePointer(to: frame) { try RustFFIBackend.decode($0) }
        XCTAssertEqual(snapshot.generation, 42)
        XCTAssertEqual(snapshot.sessionId, 7)
        XCTAssertEqual(snapshot.windowStart, 5)
        XCTAssertEqual(snapshot.highlight, 6)
        XCTAssertTrue(snapshot.hasMore)
        XCTAssertTrue(snapshot.truncated)
        XCTAssertEqual(snapshot.persistHint, 2)
    }
}
