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
        payloadIsSentinel: Bool = false,
        candidateVersion: UInt32 = UInt32(LX_CANDIDATE_ABI_VERSION),
        candidateStride: UInt32 = UInt32(MemoryLayout<LxCandidate>.size)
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
            error_detail: LxBytes(ptr: nil, len: 0, _pad: 0),
            candidate_abi_version: candidateVersion,
            candidate_stride: candidateStride,
            pinyin_choices_ptr: nil,
            pinyin_choices_count: 0,
            pinyin_choices_stride: UInt32(MemoryLayout<LxPinyinChoice>.stride)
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

    // MARK: - 候选 ABI v2

    /// 用当前 `LxFrame` 解码一组候选（不连接 Rust staticlib）。
    private func decodeFrame(
        candidateVersion: UInt32 = UInt32(LX_CANDIDATE_ABI_VERSION),
        stride: UInt32 = UInt32(MemoryLayout<LxCandidate>.size),
        candidates: [LxCandidate] = []
    ) throws -> FrameSnapshot {
        try candidates.withUnsafeBufferPointer { buffer in
            let frame = LxFrame(
                size: UInt32(MemoryLayout<LxFrame>.size),
                version: UInt32(LX_ABI_VERSION),
                generation: 1,
                session_id: 2,
                preedit_ptr: nil,
                preedit_count: 0,
                has_more: 0,
                candidates_ptr: buffer.baseAddress,
                candidate_count: UInt32(buffer.count),
                window_start: 0,
                highlight: 0,
                truncated: 0,
                commit: LxBytes(ptr: nil, len: 0, _pad: 0),
                persist_hint: 0,
                error_stage: 0,
                error_code: 0,
                error_flags: 0,
                error_detail: LxBytes(ptr: nil, len: 0, _pad: 0),
                candidate_abi_version: candidateVersion,
                candidate_stride: stride,
                pinyin_choices_ptr: nil,
                pinyin_choices_count: 0,
                pinyin_choices_stride: UInt32(MemoryLayout<LxPinyinChoice>.stride)
            )
            return try withUnsafePointer(to: frame) { try RustFFIBackend.decode($0) }
        }
    }

    /// 用旧 112 字节 `LxFrameV1` 解码（旧候选布局兼容路径）。
    private func decodeLegacyFrame(candidates: [LxCandidateV1]) throws -> FrameSnapshot {
        try candidates.withUnsafeBufferPointer { buffer in
            let frame = LxFrameV1(
                size: UInt32(MemoryLayout<LxFrameV1>.size),
                version: UInt32(LX_ABI_VERSION),
                generation: 3,
                session_id: 4,
                preedit_ptr: nil,
                preedit_count: 0,
                has_more: 0,
                candidates_ptr: buffer.baseAddress,
                candidate_count: UInt32(buffer.count),
                window_start: 0,
                highlight: 0,
                truncated: 0,
                commit: LxBytes(ptr: nil, len: 0, _pad: 0),
                persist_hint: 0,
                error_stage: 0,
                error_code: 0,
                error_flags: 0,
                error_detail: LxBytes(ptr: nil, len: 0, _pad: 0)
            )
            return try withUnsafePointer(to: frame) { pointer in
                try RustFFIBackend.decode(
                    UnsafeRawPointer(pointer).assumingMemoryBound(to: LxFrame.self)
                )
            }
        }
    }

    private func candidate(
        kind: UInt32 = UInt32(CandidateItem.Kind.word.rawValue),
        source: UInt32 = UInt32(CandidateItem.Source.static.rawValue),
        flags: UInt32 = 0
    ) -> LxCandidate {
        LxCandidate(
            text: LxBytes(ptr: nil, len: 0, _pad: 0),
            key_span: 1,
            kind: kind,
            source: source,
            flags: flags
        )
    }

    private func legacyCandidate(
        kind: UInt32 = UInt32(CandidateItem.Kind.word.rawValue),
        source: UInt32 = UInt32(CandidateItem.Source.static.rawValue),
        pad: UInt32 = 0
    ) -> LxCandidateV1 {
        LxCandidateV1(
            text: LxBytes(ptr: nil, len: 0, _pad: 0),
            key_span: 1,
            kind: kind,
            source: source,
            _pad: pad
        )
    }

    private func assertMalformedABI(
        _ body: () throws -> FrameSnapshot,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            guard let bridgeError = error as? BridgeError else {
                return XCTFail("期望 BridgeError，实际 \(error)", file: file, line: line)
            }
            XCTAssertEqual(bridgeError.status, BridgeStatus.internalError, file: file, line: line)
            XCTAssertEqual(bridgeError.stage, BridgeStage.abi, file: file, line: line)
        }
    }

    func testDecodeCurrentFrameAcceptsEnglishFlag() throws {
        XCTAssertEqual(CandidateItem.Flag.english, UInt32(LX_CAND_FLAG_ENGLISH), "Swift 镜像值必须与 C 头一致")
        let snapshot = try decodeFrame(candidates: [candidate(flags: UInt32(LX_CAND_FLAG_ENGLISH))])
        XCTAssertEqual(snapshot.candidates.count, 1)
        XCTAssertTrue(snapshot.candidates[0].isEnglish)
        XCTAssertEqual(snapshot.candidates[0].flags, UInt32(LX_CAND_FLAG_ENGLISH))
    }

    func testDecodeCurrentFrameAcceptsEmojiKindWithoutEnglishFlag() throws {
        let snapshot = try decodeFrame(candidates: [candidate(
            kind: UInt32(LX_CAND_KIND_EMOJI),
            source: UInt32(CandidateItem.Source.owned.rawValue)
        )])
        XCTAssertEqual(snapshot.candidates.map(\.kind), [.emoji])
        XCTAssertFalse(snapshot.candidates[0].isEnglish)
    }

    func testDecodeRejectsEmojiKindWithEnglishFlag() {
        // Rust 从不给 emoji 加英文 flag；该组合说明 ABI 被破坏，不能当英文学习/AI 锚点处理。
        assertMalformedABI {
            try decodeFrame(candidates: [candidate(
                kind: UInt32(LX_CAND_KIND_EMOJI),
                source: UInt32(CandidateItem.Source.owned.rawValue),
                flags: UInt32(LX_CAND_FLAG_ENGLISH)
            )])
        }
    }

    func testDecodeRejectsUnknownCandidateABIVersion() {
        assertMalformedABI {
            try decodeFrame(candidateVersion: UInt32(LX_CANDIDATE_ABI_VERSION_V1))
        }
    }

    func testDecodeRejectsCandidateStrideMismatch() {
        assertMalformedABI {
            try decodeFrame(stride: UInt32(MemoryLayout<LxCandidate>.size) + 8)
        }
    }

    func testDecodeRejectsUnknownCandidateKind() {
        assertMalformedABI { try decodeFrame(candidates: [candidate(kind: 9)]) }
    }

    func testDecodeRejectsUnknownCandidateSource() {
        assertMalformedABI { try decodeFrame(candidates: [candidate(source: 9)]) }
    }

    func testDecodeRejectsUndefinedCandidateFlags() {
        assertMalformedABI {
            try decodeFrame(candidates: [candidate(flags: UInt32(LX_CAND_FLAGS_ALL) << 1)])
        }
    }

    func testDecodeLegacyFrameNeverReadsPaddingAsFlags() throws {
        let snapshot = try decodeLegacyFrame(candidates: [legacyCandidate(pad: UInt32.max)])
        XCTAssertEqual(snapshot.candidates.count, 1)
        XCTAssertEqual(snapshot.candidates[0].flags, 0, "LxCandidateV1._pad 是填充，不得解释为 flags")
        XCTAssertFalse(snapshot.candidates[0].isEnglish)
    }

    func testDecodeLegacyFrameStillRejectsUnknownKind() {
        assertMalformedABI { try decodeLegacyFrame(candidates: [legacyCandidate(kind: 9)]) }
    }
}
