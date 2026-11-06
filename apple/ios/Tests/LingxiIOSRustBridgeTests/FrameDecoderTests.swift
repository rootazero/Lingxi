import CLingxiTrackA
import LingxiIOSShared
import Testing
@testable import LingxiIOSRustBridge

@Test("Event encoder injects time and zeroes every unused ABI payload")
func eventEncoding() throws {
    let cases: [(IOSInputEvent, UInt32, UInt64, UInt64)] = [
        (.char(97, nowMs: 73), 1, 97, 0),
        (.backspace(nowMs: 73), 2, 0, 0),
        (.space(nowMs: 73), 3, 0, 0),
        (.enter(nowMs: 73), 4, 0, 0),
        (.select(index: .max, nowMs: 73), 5, UInt64(UInt32.max), 0),
        (.moveSelection(delta: -1, nowMs: 73), 6, 0, UInt64.max),
        (.movePage(delta: .min, nowMs: 73), 7, 0, 18_446_744_073_709_518_848),
        (.escape(nowMs: 73), 8, 0, 0),
        (.reset(nowMs: 73), 9, 0, 0),
        (.moveSelection(delta: .max, nowMs: 73), 6, 0, 32767)
    ]
    for (event, kind, arg0, arg1) in cases {
        let raw = try EventEncoder.encode(event)
        #expect(raw.size == 40)
        #expect(raw.version == 1)
        #expect(raw.flags == 0)
        #expect(raw.now_ms == 73)
        #expect(raw.kind == kind)
        #expect(raw.arg0 == arg0)
        #expect(raw.arg1 == arg1)
    }
    for byte: UInt8 in [0, 31, 127, 255] {
        #expect(throws: IOSHostError.self) { try EventEncoder.encode(.char(byte, nowMs: 0)) }
    }
    #expect(try EventEncoder.encode(.char(32, nowMs: 0)).arg0 == 32)
    #expect(try EventEncoder.encode(.char(126, nowMs: 0)).arg0 == 126)
}

/// Owns all C storage. The production decoder must not retain any of these pointers.
private final class FrameFixture {
    var raw = LxFrame()
    let segments = UnsafeMutablePointer<LxPreedit>.allocate(capacity: 3)
    let candidates = UnsafeMutablePointer<LxCandidate>.allocate(capacity: 2)
    var storage: [(UnsafeMutablePointer<UInt8>, Int)] = []

    init() {
        segments.initialize(repeating: LxPreedit(), count: 3)
        candidates.initialize(repeating: LxCandidate(), count: 2)
        raw.size = UInt32(MemoryLayout<LxFrame>.size)
        raw.version = 1
        raw.generation = 41
        raw.session_id = 9
        raw.window_start = 12
        raw.highlight = 13
        raw.has_more = 1
        raw.truncated = 1
        raw.persist_hint = 1
        raw.candidate_abi_version = 2
        raw.candidate_stride = 32
        segments[0] = LxPreedit(text: bytes("你"), kind: 0, _pad: 0)
        segments[1] = LxPreedit(text: bytes("hc"), kind: 1, _pad: 0)
        segments[2] = LxPreedit(text: bytes("de"), kind: 2, _pad: 0)
        candidates[0] = LxCandidate(text: bytes("好的"), key_span: 4, kind: 1, source: 0, flags: 0)
        candidates[1] = LxCandidate(text: bytes("👩🏽‍💻"), key_span: 4, kind: 5, source: 1, flags: 0)
        raw.preedit_ptr = UnsafePointer(segments)
        raw.preedit_count = 3
        raw.candidates_ptr = UnsafePointer(candidates)
        raw.candidate_count = 2
        raw.commit = bytes("确定")
    }

    func bytes(_ text: String) -> LxBytes { bytes(Array(text.utf8)) }

    func bytes(_ value: [UInt8]) -> LxBytes {
        let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: value.count)
        pointer.initialize(from: value, count: value.count)
        storage.append((pointer, value.count))
        return LxBytes(ptr: UnsafePointer(pointer), len: UInt32(value.count), _pad: 0)
    }

    func decode() throws(IOSHostError) -> IOSFrame {
        try withUnsafePointer(to: &raw) { (pointer) throws(IOSHostError) in
            try FrameDecoder.decode(pointer)
        }
    }

    func overwrite() {
        for (pointer, count) in storage { pointer.update(repeating: 120, count: count) }
    }

    deinit {
        for (pointer, count) in storage {
            pointer.deinitialize(count: count)
            pointer.deallocate()
        }
        segments.deinitialize(count: 3)
        segments.deallocate()
        candidates.deinitialize(count: 2)
        candidates.deallocate()
    }
}

@Test("Decoder owns Chinese, emoji, commit, preedit and error bytes after storage dies")
func deepCopy() throws {
    let copied: IOSFrame = try {
        let fixture = FrameFixture()
        fixture.raw.error_stage = 7
        fixture.raw.error_code = 8
        fixture.raw.error_flags = 3
        fixture.raw.error_detail = fixture.bytes("storage unavailable")
        let frame = try fixture.decode()
        fixture.overwrite()
        #expect(frame.candidates.map(\.text) == ["好的", "👩🏽‍💻"])
        return frame
    }()
    #expect(copied.generation == 41)
    #expect(copied.sessionID == 9)
    #expect(copied.preedit.map(\.kind) == [.committed, .pending, .raw])
    #expect(copied.markedText == "hcde")
    #expect(copied.commit == "确定")
    #expect(copied.hasMore && copied.truncated && copied.persistHint == 1)
    #expect(copied.highlightedRow == 1)
    #expect(copied.candidates[1].isEmoji)
    #expect(copied.candidates.map(\.absoluteIndex) == [12, 13])
    #expect(copied.candidates[0].identity == IOSCandidateIdentity(sessionID: 9, generation: 41, absoluteIndex: 12))
    #expect(copied.error == IOSFrameError(
        stage: 7, code: 8, recoverable: true, userVisible: true, detail: "storage unavailable"
    ))
}

@Test("Empty null slices produce empty values, not stale text")
func emptyFrame() throws {
    let fixture = FrameFixture()
    fixture.raw.preedit_ptr = nil
    fixture.raw.preedit_count = 0
    fixture.raw.candidates_ptr = nil
    fixture.raw.candidate_count = 0
    fixture.raw.window_start = 0
    fixture.raw.highlight = 0
    fixture.raw.commit = LxBytes()
    let copied = try fixture.decode()
    #expect(copied.preedit.isEmpty)
    #expect(copied.candidates.isEmpty)
    #expect(copied.commit == nil)
    #expect(copied.error == nil)
    #expect(copied.highlightedRow == nil)
}

private enum InvalidFrame: CaseIterable {
    case size, version, candidateVersion, candidateStride, preeditCount, candidateCount
    case nullPreedit, nullCandidates, nullText, invalidUTF8, bytesPadding, preeditPadding
    case preeditKind, candidateKind, source, flags, emojiEnglish, emojiStatic
    case overflow, hasMore, truncated, persistHint, errorStage, errorCode, errorFlags
}

@Test("Malformed ABI is rejected before unsafe traversal", arguments: InvalidFrame.allCases)
private func malformedFrame(_ invalid: InvalidFrame) {
    let fixture = FrameFixture()
    switch invalid {
    case .size: fixture.raw.size = 112
    case .version: fixture.raw.version = 99
    case .candidateVersion: fixture.raw.candidate_abi_version = 1
    case .candidateStride: fixture.raw.candidate_stride = 16
    case .preeditCount: fixture.raw.preedit_count = .max
    case .candidateCount: fixture.raw.candidate_count = 65
    case .nullPreedit: fixture.raw.preedit_ptr = nil
    case .nullCandidates: fixture.raw.candidates_ptr = nil
    case .nullText: fixture.raw.commit = LxBytes(ptr: nil, len: 1, _pad: 0)
    case .invalidUTF8: fixture.candidates[0].text = fixture.bytes([0xC3, 0x28])
    case .bytesPadding: fixture.raw.commit._pad = 1
    case .preeditPadding: fixture.segments[0]._pad = 1
    case .preeditKind: fixture.segments[0].kind = 3
    case .candidateKind: fixture.candidates[0].kind = 7
    case .source: fixture.candidates[0].source = 2
    case .flags: fixture.candidates[0].flags = 2
    case .emojiEnglish: fixture.candidates[1].flags = 1
    case .emojiStatic: fixture.candidates[1].source = 0
    case .overflow: fixture.raw.window_start = .max
    case .hasMore: fixture.raw.has_more = 2
    case .truncated: fixture.raw.truncated = 2
    case .persistHint: fixture.raw.persist_hint = 2
    case .errorStage: fixture.raw.error_stage = 9
    case .errorCode: fixture.raw.error_code = 9
    case .errorFlags: fixture.raw.error_flags = 4
    }
    #expect(throws: IOSHostError.self) { try fixture.decode() }
}

@Test("Short rejected frame header is not read as a full current frame")
func shortHeader() {
    let header = UnsafeMutableRawPointer.allocate(byteCount: 8, alignment: 8)
    defer { header.deallocate() }
    header.storeBytes(of: UInt32(8), as: UInt32.self)
    header.storeBytes(of: UInt32(1), toByteOffset: 4, as: UInt32.self)
    #expect(throws: IOSHostError.self) {
        try FrameDecoder.decode(UnsafePointer(header.assumingMemoryBound(to: LxFrame.self)))
    }
}
