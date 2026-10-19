import AIHostBridge
import CryptoKit
import Foundation
import HostSupport

// 请求期宿主回读校验：解析 Rust 唯一 validator 铸发的 LXR1/123 HostRangeProof，
// 并只在「真实宿主当前快照与 Rust 锚点完全一致」时回显该 proof。绝不自行生成
// digest / document identity / revision；proof 本身只在设备内传递，不交 Provider。

/// 解析后的 HostRangeProof（tag 123）。
struct L3HostRangeProofDecoded: Equatable {
    let sourceSentenceID: UInt64
    let range: NSRange
    let expectedText: String
    let expectedDigest: Data
    let document: LingxiL3DocumentAnchor
    let cursor: LingxiL3CursorAnchor
    let capabilityRevision: UInt64
}

enum L3HostRangeProofError: Error, Equatable { case tag, capacity }

enum L3HostRangeProofCodec {
    static func decode(_ proof: Data) throws -> L3HostRangeProofDecoded {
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
        return L3HostRangeProofDecoded(sourceSentenceID: sourceSentenceID, range: range,
                                       expectedText: expectedText, expectedDigest: expectedDigest,
                                       document: document, cursor: cursor,
                                       capabilityRevision: capabilityRevision)
    }
}

enum L3HostRangeProofVerifier {
    static func digest(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }

    /// 返回 `AIL3HostRangeProof`（回显 Rust 铸发的原 proof）或 nil（fail-closed）。
    @MainActor
    static func verify(rustProof: Data, request: AIL3Request, host: any LingxiL3HostCapability)
        -> AIL3HostRangeProof? {
        guard let decoded = try? L3HostRangeProofCodec.decode(rustProof) else { return nil }
        guard decoded.sourceSentenceID > 0, decoded.capabilityRevision > 0 else { return nil }
        // 与 provider 实际收到的请求一致（同一 expectedText/digest），防 proof 与请求错配。
        guard decoded.expectedText == request.expectedText,
              decoded.expectedDigest == Data(request.expectedUTF8Digest) else { return nil }
        // 锚点自洽 + digest 合法 + 光标在整句之后。
        let digests = [decoded.document.documentID, decoded.document.prefixDigest,
                       decoded.document.suffixDigest, decoded.cursor.surroundingDigest]
        guard decoded.range.location >= 0, decoded.range.location != NSNotFound,
              decoded.range.length > 0, decoded.range.length == decoded.expectedText.utf16.count,
              Self.digest(decoded.expectedText) == decoded.expectedDigest,
              decoded.cursor.selectionEmpty, decoded.cursor.utf16Offset >= NSMaxRange(decoded.range),
              decoded.cursor.documentID == decoded.document.documentID,
              digests.allSatisfy({ $0.count == 32 && $0.contains(where: { $0 != 0 }) })
        else { return nil }
        // 真实宿主能力 + 精确 UTF-16 回读 + 当前快照与 Rust 锚点完全一致。
        guard host.supportsAtomicReplacementAndNativeUndo,
              let snapshot = host.snapshot(for: decoded.range),
              snapshot.document == decoded.document, snapshot.cursor == decoded.cursor,
              host.exactText(in: decoded.range) == decoded.expectedText else { return nil }
        // atomicReady 只表示「请求期宿主回读通过」；真正的原子写由后续 AtomicReplace
        // effect 经 L3AtomicHostAdapter 完成全量复核，这里不冒充写成功。
        return AIL3HostRangeProof(bytes: rustProof, atomicReady: true)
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
