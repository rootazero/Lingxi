import Foundation

// 复用既有 Swift tag 123 解码；只核对 Rust proof 与宿主事实，不铸发权限。
public struct LingxiL3RustHostRangeProof: Equatable {
    public let sourceSentenceID: UInt64
    public let range: NSRange
    public let expectedText: String
    /// Rust schema v1 四 lane FNV-1a binding；不是宿主锚点 SHA256。
    public let expectedDigest: Data
    public let document: LingxiL3DocumentAnchor
    public let cursor: LingxiL3CursorAnchor
    public let capabilityRevision: UInt64
}

public enum L3HostRangeProofError: Error, Equatable { case tag, capacity }

public enum L3HostRangeProofCodec {
    public static func decode(_ proof: Data) throws -> LingxiL3RustHostRangeProof {
        var r = try ProofReader(proof)
        let sourceSentenceID = try r.u64()
        let start = try r.u64()
        let end = try r.u64()
        let expectedText = try r.string()
        let expectedDigest = try r.digest()
        let cursorDocumentID = try r.digest()
        let cursorOffset = try r.u64()
        let selectionEmpty = try r.u32()
        let surrounding = try r.digest()
        let documentID = try r.digest()
        let revision = try r.u64()
        let prefix = try r.digest()
        let suffix = try r.digest()
        let capabilityRevision = try r.u64()
        try r.finish()

        guard sourceSentenceID > 0, capabilityRevision > 0,
              end >= start, start <= UInt64(Int.max), end <= UInt64(Int.max),
              Int(end) - Int(start) == expectedText.utf16.count,
              selectionEmpty == 0 || selectionEmpty == 1,
              cursorOffset <= UInt64(Int.max),
              cursorDocumentID == documentID else { throw L3HostRangeProofError.tag }

        let range = NSRange(location: Int(start), length: Int(end) - Int(start))
        let document = LingxiL3DocumentAnchor(documentID: documentID, revision: revision,
                                              prefixDigest: prefix, suffixDigest: suffix)
        let cursor = LingxiL3CursorAnchor(documentID: cursorDocumentID, utf16Offset: Int(cursorOffset),
                                          selectionEmpty: selectionEmpty == 1,
                                          surroundingDigest: surrounding)
        return LingxiL3RustHostRangeProof(sourceSentenceID: sourceSentenceID, range: range,
                                       expectedText: expectedText, expectedDigest: expectedDigest,
                                       document: document, cursor: cursor,
                                       capabilityRevision: capabilityRevision)
    }
}


extension LingxiL3RustHostRangeProof {
    public static func decode(_ proof: Data) throws -> Self { try L3HostRangeProofCodec.decode(proof) }
    public func matches(range: NSRange, text: String, snapshot: LingxiL3HostSnapshot) -> Bool {
        sourceSentenceID > 0 && capabilityRevision > 0 && self.range == range
            && expectedText.utf8.elementsEqual(text.utf8)
            && LingxiL3WireBindingDigestV1.digestUTF8(text) == expectedDigest
            && document == snapshot.document && cursor == snapshot.cursor
            && LingxiL3XPCCodec.valid(snapshot) && cursor.selectionEmpty
            && cursor.utf16Offset >= NSMaxRange(range)
    }
}
private struct ProofReader {
    let data: [UInt8]
    var offset = 0

    init(_ data: Data) throws {
        guard data.count <= 8192 else { throw L3HostRangeProofError.capacity }
        self.data = Array(data)
        guard try u32() == 1, try u32() == 0x3152584c, try u32() == 123 else {
            throw L3HostRangeProofError.tag
        }
    }
    mutating func u32() throws -> UInt32 { UInt32(try uint(4)) }
    mutating func u64() throws -> UInt64 { try uint(8) }
    mutating func uint(_ count: Int) throws -> UInt64 {
        guard offset <= data.count - count else { throw L3HostRangeProofError.tag }
        var value: UInt64 = 0
        for i in 0..<count { value |= UInt64(data[offset + i]) << (i * 8) }
        offset += count; return value
    }
    mutating func digest() throws -> Data {
        guard offset <= data.count - 32 else { throw L3HostRangeProofError.tag }
        defer { offset += 32 }
        return Data(data[offset..<offset + 32])
    }
    mutating func string() throws -> String {
        let length = Int(try u32())
        guard length <= 4096, offset <= data.count - length else { throw L3HostRangeProofError.capacity }
        let bytes = data[offset..<offset + length]
        offset += length
        let padding = (4 - length % 4) % 4
        guard offset <= data.count - padding else { throw L3HostRangeProofError.tag }
        for i in 0..<padding where data[offset + i] != 0 { throw L3HostRangeProofError.tag }
        offset += padding
        guard let text = String(bytes: bytes, encoding: .utf8) else { throw L3HostRangeProofError.tag }
        return text
    }
    func finish() throws { guard offset == data.count else { throw L3HostRangeProofError.tag } }
}
