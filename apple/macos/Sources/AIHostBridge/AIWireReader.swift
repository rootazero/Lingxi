import Foundation

/// LE wire reader：先校验 `schema = 1`；全部范围 checked，`finish()` 拒绝尾随字节。
struct AIWireReader {
    private let bytes: [UInt8]
    private var position = 0

    init(_ data: Data) throws {
        bytes = Array(data)
        guard try u32() == 1 else { throw AIWireError.schema }
    }

    private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        let (end, overflow) = position.addingReportingOverflow(count)
        guard !overflow else { throw AIWireError.overflow }
        guard end <= bytes.count else { throw AIWireError.truncated }
        defer { position = end }
        return bytes[position..<end]
    }

    mutating func u8() throws -> UInt8 { try take(1).first ?? 0 }

    mutating func u32() throws -> UInt32 {
        try take(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    mutating func u64() throws -> UInt64 {
        try take(8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    mutating func bool() throws -> Bool {
        switch try u8() {
        case 0: return false
        case 1: return true
        default: throw AIWireError.tag
        }
    }

    mutating func enumeration<T: RawRepresentable>(_ type: T.Type) throws -> T where T.RawValue == UInt32 {
        guard let value = T(rawValue: try u32()) else { throw AIWireError.tag }
        return value
    }

    /// count 先按「每项至少 `minimum` 字节」与剩余长度比对，防止伪造大 count。
    mutating func count(max: Int, minimum: Int) throws -> Int {
        let count = Int(try u32())
        guard count <= max else { throw AIWireError.capacity }
        guard count * minimum <= bytes.count - position else { throw AIWireError.truncated }
        return count
    }

    mutating func string(cap: Int, utf16Cap: Int? = nil) throws -> String {
        let length = Int(try u32())
        guard length <= cap else { throw AIWireError.capacity }
        let raw = try take(length)
        let padding = (4 - length % 4) % 4
        guard try take(padding).allSatisfy({ $0 == 0 }) else { throw AIWireError.padding }
        guard let text = String(validating: raw, as: UTF8.self) else { throw AIWireError.utf8 }
        guard utf16Cap.map({ text.utf16.count <= $0 }) ?? true else { throw AIWireError.capacity }
        return text
    }

    mutating func optional<T>(_ read: (inout AIWireReader) throws -> T) throws -> T? {
        try bool() ? read(&self) : nil
    }

    func finish() throws {
        guard position == bytes.count else { throw AIWireError.trailing }
    }

    // MARK: 记录（契约 §5.4 字段顺序）

    mutating func span() throws -> AIUtf16Span {
        let span = AIUtf16Span(location: try u64(), length: try u64())
        guard !span.location.addingReportingOverflow(span.length).overflow else { throw AIWireError.field }
        return span
    }

    mutating func candidate() throws -> AICandidate {
        let candidate = AICandidate(stable_id: try u64(), base_index: try u32(), key_span: try u32(),
                                    kind: try enumeration(AICandidateKind.self),
                                    text: try string(cap: AIWireLimit.candidateText))
        guard candidate.stable_id != 0, candidate.key_span != 0 else { throw AIWireError.field }
        guard candidate.key_span <= UInt32(UInt16.max) else { throw AIWireError.overflow }
        return candidate
    }

    mutating func anchor() throws -> AIFullSpanAnchor {
        let anchor = AIFullSpanAnchor(candidate: try candidate(), phonetic_len: try u32(), marked_range: try span(),
                                      expected_preedit: try string(cap: AIWireLimit.anchorText),
                                      expected_commit: try string(cap: AIWireLimit.anchorText))
        try AIWireValidation.anchor(anchor)
        return anchor
    }

    mutating func snapshot() throws -> AIFullSnapshot {
        let phonetic = try string(cap: AIWireLimit.phonetic)
        let count = try count(max: AIWireLimit.candidates, minimum: 24)
        var candidates: [AICandidate] = []
        candidates.reserveCapacity(count)
        for _ in 0..<count { candidates.append(try candidate()) }
        return AIFullSnapshot(phonetic: phonetic, candidates: candidates, anchor: try optional { try $0.anchor() })
    }

    mutating func ids() throws -> [UInt64] {
        let count = try count(max: AIWireLimit.candidates, minimum: 8)
        return try (0..<count).map { _ in try u64() }
    }

    mutating func order() throws -> AICandidateOrder {
        AICandidateOrder(ids: try ids(), anchor: try optional { try $0.anchor() })
    }

    mutating func context() throws -> AIContextRecord {
        let count = try count(max: AIWireLimit.contextSegments, minimum: 12)
        var remaining = AIWireLimit.contextBytes
        var segments: [AIContextSegment] = []
        for _ in 0..<count {
            let id = try u64()
            let text = try string(cap: remaining)
            remaining -= text.utf8.count
            segments.append(AIContextSegment(segment_id: id, text: text))
        }
        return AIContextRecord(segments: segments)
    }

    mutating func proof() throws -> AICommitProof {
        AICommitProof(segment_id: try u64(), source: try enumeration(AIProofSource.self), range: try span(),
                      original: try string(cap: AIWireLimit.rewriteBytes, utf16Cap: AIWireLimit.rewriteUTF16),
                      expected_replacement_range: try span())
    }

    mutating func target() throws -> AICPreviewTarget {
        AICPreviewTarget(original: try string(cap: AIWireLimit.rewriteBytes, utf16Cap: AIWireLimit.rewriteUTF16),
                         redacted: try string(cap: AIWireLimit.rewriteBytes, utf16Cap: AIWireLimit.rewriteUTF16),
                         selected_range: try span(), proof: try optional { try $0.proof() },
                         config_revision: try u64(), confirm_nonce: try u64())
    }

    mutating func rewriteText() throws -> String {
        try string(cap: AIWireLimit.rewriteBytes, utf16Cap: AIWireLimit.rewriteUTF16)
    }
}
