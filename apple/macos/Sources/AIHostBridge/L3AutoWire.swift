import Foundation
import RustHostBridge
import HostSupport

/// 宿主控制面，不是 Provider JSON；只有 nested providerBody (106) 可以交给提供方。
public enum AIL3AutoEffect: Equatable, Sendable {
    case wake(requestID: UInt64, due: UInt64, deadline: UInt64)
    case request(requestID: UInt64, deadline: UInt64, mode: UInt32, providerBody: Data, hostRangeProof: Data)
    case cancel(requestID: UInt64)
    /// 仅来自 Rust 唯一 validator 的 LXR1/127，不接受 Provider 原始 response 充当写命令。
    case atomicReplace(requestID: UInt64, rustRequest: Data)
}
private struct L3Reader {
    let data: [UInt8]; var offset = 0
    init(_ data: Data, tag: UInt32) throws {
        guard data.count <= 12_288 else { throw AIWireError.capacity }
        self.data = Array(data)
        guard try u32() == 1, try u32() == 0x3152584c, try u32() == tag else { throw AIWireError.tag }
    }
    mutating func u32() throws -> UInt32 { UInt32(try uint(4)) }
    mutating func u64() throws -> UInt64 { try uint(8) }
    mutating func uint(_ count: Int) throws -> UInt64 {
        guard offset <= data.count - count else { throw AIWireError.tag }
        var value: UInt64 = 0
        for i in 0..<count { value |= UInt64(data[offset+i]) << (i*8) }
        offset += count; return value
    }
    mutating func blob() throws -> Data {
        let length = Int(try u32())
        guard length <= 8192, offset <= data.count-length else { throw AIWireError.capacity }
        defer { offset += length }; return Data(data[offset..<offset+length])
    }
    func finish() throws { guard offset == data.count else { throw AIWireError.tag } }
}
extension AIL3AutoEffect {
    static func decode(_ effect: AITransportEffect) throws -> Self {
        switch effect.kind {
        case 70, 72:
            var r = try L3Reader(effect.payload, tag: 135)
            let id = try r.u64(), due = try r.u64(), deadline = try r.u64()
            try r.finish()
            guard id > 0 else { throw AIWireError.tag }
            if effect.kind == 72 { return .cancel(requestID: id) }
            guard due < deadline else { throw AIWireError.tag }
            return .wake(requestID: id, due: due, deadline: deadline)
        case 71:
            var r = try L3Reader(effect.payload, tag: 137)
            let id = try r.u64(), deadline = try r.u64(), mode = try r.u32()
            let body = try r.blob()
            let hostRangeProof = try r.blob()
            try r.finish()
            _ = try L3Reader(body, tag: 106)
            _ = try L3Reader(hostRangeProof, tag: 123)
            guard id > 0, (1...3).contains(mode), mode == effect.arg0 else { throw AIWireError.tag }
            return .request(requestID: id, deadline: deadline, mode: mode, providerBody: body,
                            hostRangeProof: hostRangeProof)
        case 73:
            _ = try L3Reader(effect.payload, tag: 127)
            return .atomicReplace(requestID: effect.arg1, rustRequest: effect.payload)
        default: throw AIWireError.tag
        }
    }
}

extension RustAIHostBridge {
    public func l3AutoTimer(owner: AIRequestStamp, requestID: UInt64, due: UInt64, deadline: UInt64) throws -> OwnedAIBatch {
        var w = AIL2WireResultWriter()
        w.appendU32(1); w.appendU32(0x3152584c); w.appendU32(135)
        w.appendU64(requestID); w.appendU64(due); w.appendU64(deadline)
        return try sendProducedSpanFact(owner: owner, kind: 73, body: Data(w.bytes))
    }
    /// rangeProof 必须来自真实宿主只读回读，不由 provider 构造；IMK probe unavailable 时没有调用者。
    public func deliverAutoL3(owner: AIRequestStamp, requestID: UInt64, providerBody: Data,
                              hostRangeProof: Data, atomicReady: Bool) throws -> OwnedAIBatch {
        _ = try L3Reader(providerBody, tag: 105); _ = try L3Reader(hostRangeProof, tag: 123)
        guard providerBody.count <= 8192, hostRangeProof.count <= 8192 else { throw AIWireError.capacity }
        var w = AIL2WireResultWriter()
        w.appendU32(1); w.appendU32(0x3152584c); w.appendU32(136); w.appendU64(requestID)
        w.appendU32(UInt32(providerBody.count)); for b in providerBody { w.appendU8(b) }; w.appendListPadding(providerBody.count)
        w.appendU32(UInt32(hostRangeProof.count)); for b in hostRangeProof { w.appendU8(b) }; w.appendListPadding(hostRangeProof.count)
        w.appendU32(atomicReady ? 1 : 0)
        return try sendProducedSpanFact(owner: owner, kind: 74, body: Data(w.bytes))
    }
}
