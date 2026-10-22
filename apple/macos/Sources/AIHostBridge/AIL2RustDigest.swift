import Foundation

/// Rust `core/crates/format/src/ai_contract.rs::digest` 的 1:1 镜像。
///
/// 四个 domain-separated FNV-1a lane，每个 lane 输出 8 字节 LE，合计 32 字节。
/// **不是 SHA-256**（历史注释里"SHA-256 风格"的措辞与实现不符）；改动 Rust 端
/// 算法必须同步改这里并升 wire schema。
///
/// 用途：overlay（kind 28）的 association 绑定复核——Rust 端
/// `AssociationAnchor::binding_digest()` 用同一算法从 request stamp 派生，
/// Swift 端必须能算出同一个值，否则 overlay 的 association 身份无法复核。
public enum AIL2RustDigest {
    private static let fnvOffsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static let fnvPrime: UInt64 = 0x0000_0100_0000_01b3
    private static let laneSalt: UInt64 = 0x9e37_79b9_7f4a_7c15

    /// 32 字节 domain-separated 绑定指纹（**不是**认证 MAC）。
    public static func digest(_ bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        for lane in 0..<4 {
            var hash = fnvOffsetBasis ^ (UInt64(lane) &* laneSalt)
            for byte in bytes {
                hash = (hash ^ UInt64(byte)) &* fnvPrime
            }
            let le = hash.littleEndian
            withUnsafeBytes(of: le) { raw in
                for (offset, byte) in raw.enumerated() { out[lane * 8 + offset] = byte }
            }
        }
        return out
    }

    /// Rust `core/crates/ai/src/l2_contract.rs::AssociationAnchor::binding_digest`
    /// 的 1:1 镜像：`digest("lingxi:association:v1" + composition_revision_le
    /// + remaining_key_digest + context_revision_le + context_digest)`。
    ///
    /// 绑定/相等指纹：host 不能凭它铸造接受权威，只用于 overlay 侧复核
    /// association 是否绑定在当前 request/context 上。
    public static func associationBindingDigest(compositionRevision: UInt64,
                                               remainingKeyDigest: [UInt8],
                                               contextRevision: UInt64,
                                               contextDigest: [UInt8]) -> [UInt8] {
        var bytes = Array("lingxi:association:v1".utf8)
        bytes.append(contentsOf: withUnsafeBytes(of: compositionRevision.littleEndian) { Array($0) })
        bytes.append(contentsOf: remainingKeyDigest)
        bytes.append(contentsOf: withUnsafeBytes(of: contextRevision.littleEndian) { Array($0) })
        bytes.append(contentsOf: contextDigest)
        return digest(bytes)
    }
}
