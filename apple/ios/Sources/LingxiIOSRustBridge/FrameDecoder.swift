import CLingxiTrackA
import Foundation
import LingxiIOSShared

/// Accepts the current canonical ABI only. No pointer escapes this boundary.
enum FrameDecoder {
    // The current host configuration uses EngineConfig's 48-key default;
    // each key can contribute at most one segment, plus the pending segment.
    private static let maxPreeditSegments: UInt32 = 49

    static func decode(_ pointer: UnsafePointer<LxFrame>, selectionToken: UInt64 = 0) throws(IOSHostError) -> IOSFrame {
        // Read only the declared header before loading the current struct layout.
        let header = UnsafeRawPointer(pointer)
        guard header.load(as: UInt32.self) == UInt32(MemoryLayout<LxFrame>.size),
              header.load(fromByteOffset: 4, as: UInt32.self) == UInt32(LX_ABI_VERSION)
        else { throw .invalidFrame("frame size/version") }
        let raw = pointer.pointee
        guard raw.candidate_abi_version == UInt32(LX_CANDIDATE_ABI_VERSION),
              raw.candidate_stride == UInt32(MemoryLayout<LxCandidate>.stride),
              raw.preedit_count <= maxPreeditSegments,
              raw.candidate_count <= UInt32(LX_MAX_CANDIDATES_LIMIT),
              raw.has_more <= 1, raw.truncated <= 1, raw.persist_hint <= 1
        else { throw .invalidFrame("frame metadata") }
        let preedit = try decodePreedit(raw.preedit_ptr, count: raw.preedit_count)
        let candidates = try decodeCandidates(raw)
        let pinyinChoices = try decodePinyinChoices(raw)
        let commit = try string(raw.commit)
        return IOSFrame(
            generation: raw.generation, sessionID: raw.session_id,
            preedit: preedit, candidates: candidates, pinyinChoices: pinyinChoices,
            windowStart: raw.window_start, highlight: raw.highlight,
            commit: commit.isEmpty ? nil : commit, selectionToken: selectionToken,
            hasMore: raw.has_more == 1, truncated: raw.truncated == 1,
            persistHint: raw.persist_hint, error: try decodeError(raw)
        )
    }

    private static func decodePreedit(
        _ pointer: UnsafePointer<LxPreedit>?, count: UInt32
    ) throws(IOSHostError) -> [IOSPreeditSegment] {
        guard count > 0 else { return [] }
        guard let pointer else { throw .invalidFrame("null preedit") }
        var result: [IOSPreeditSegment] = []
        for item in UnsafeBufferPointer(start: pointer, count: Int(count)) {
            guard item._pad == 0, let kind = IOSPreeditSegment.Kind(rawValue: item.kind)
            else { throw .invalidFrame("preedit metadata") }
            result.append(IOSPreeditSegment(text: try string(item.text), kind: kind))
        }
        return result
    }

    private static func decodeCandidates(_ raw: LxFrame) throws(IOSHostError) -> [IOSCandidate] {
        guard raw.candidate_count > 0 else { return [] }
        guard let pointer = raw.candidates_ptr else { throw .invalidFrame("null candidates") }
        let lastIndex = UInt64(raw.window_start) + UInt64(raw.candidate_count) - 1
        guard lastIndex <= UInt64(UInt32.max) else { throw .invalidFrame("candidate index overflow") }
        var result: [IOSCandidate] = []
        for row in 0..<Int(raw.candidate_count) {
            let item = pointer[row]
            guard let kind = IOSCandidate.Kind(rawValue: item.kind),
                  let source = IOSCandidate.Source(rawValue: item.source),
                  item.flags & ~UInt32(LX_CAND_FLAGS_ALL) == 0,
                  kind != .emoji || (source == .owned && item.flags == 0)
            else { throw .invalidFrame("candidate metadata") }
            result.append(IOSCandidate(
                text: try string(item.text), keySpan: item.key_span, kind: kind, source: source,
                flags: item.flags, identity: IOSCandidateIdentity(
                    sessionID: raw.session_id, generation: raw.generation,
                    absoluteIndex: raw.window_start + UInt32(row)
                )
            ))
        }
        return result
    }

    private static func decodePinyinChoices(_ raw: LxFrame) throws(IOSHostError) -> [IOSPinyinChoice] {
        guard raw.pinyin_choices_count <= UInt32(LX_MAX_CANDIDATES_LIMIT) else {
            throw .invalidFrame("pinyin choice count")
        }
        guard raw.pinyin_choices_count > 0 else {
            guard raw.pinyin_choices_ptr == nil else { throw .invalidFrame("empty pinyin choices") }
            return []
        }
        guard raw.pinyin_choices_stride == UInt32(MemoryLayout<LxPinyinChoice>.stride),
              let pointer = raw.pinyin_choices_ptr else {
            throw .invalidFrame("pinyin choice storage")
        }
        var result: [IOSPinyinChoice] = []
        result.reserveCapacity(Int(raw.pinyin_choices_count))
        for index in 0..<Int(raw.pinyin_choices_count) {
            let item = pointer[index]
            guard item._pad == 0, item.key_span > 0 else {
                throw .invalidFrame("pinyin choice metadata")
            }
            result.append(IOSPinyinChoice(
                text: try string(item.text), keySpan: item.key_span,
                generation: raw.generation, sessionID: raw.session_id,
                stableID: UInt64(index)
            ))
        }
        return result
    }

    private static func decodeError(_ raw: LxFrame) throws(IOSHostError) -> IOSFrameError? {
        guard raw.error_stage <= UInt32(LX_STAGE_MAINTAIN), raw.error_code <= Internal.rawValue,
              raw.error_flags & ~UInt32(LX_ERROR_FLAG_RECOVERABLE | LX_ERROR_FLAG_USER_VISIBLE) == 0
        else { throw .invalidFrame("error metadata") }
        let detail = try string(raw.error_detail)
        guard raw.error_stage != 0 || raw.error_code != 0 || raw.error_flags != 0 else { return nil }
        return IOSFrameError(
            stage: raw.error_stage, code: raw.error_code,
            recoverable: raw.error_flags & UInt32(LX_ERROR_FLAG_RECOVERABLE) != 0,
            userVisible: raw.error_flags & UInt32(LX_ERROR_FLAG_USER_VISIBLE) != 0, detail: detail
        )
    }

    static func string(_ bytes: LxBytes) throws(IOSHostError) -> String {
        guard bytes._pad == 0 else { throw .invalidFrame("byte padding") }
        guard bytes.len > 0 else { return "" }
        guard let pointer = bytes.ptr else { throw .invalidFrame("null bytes") }
        // Reject malformed UTF-8 and create owned Swift storage (no replacement decoding).
        guard let value = String(bytes: UnsafeBufferPointer(start: pointer, count: Int(bytes.len)), encoding: .utf8)
        else { throw .invalidFrame("invalid UTF-8") }
        return value
    }
}
