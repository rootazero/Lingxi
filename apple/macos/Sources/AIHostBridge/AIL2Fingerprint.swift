import Foundation
import HostSupport

// Dispatcher-only metadata fingerprinting. Provider result proof and selectable
// identity are reconstructed by Rust; this type must not mirror that proof.
public enum AIL2Fingerprint {
    /// 任意字节序列的 32 字节 FNV-1a 4-lane digest（仅供 dispatcher 内部
    /// 派生 request_id / cancel token 等元数据用；不进 L2 result wire）。
    public static func fnv1a4(_ data: Data) -> AIL2Digest {
        var f = FNV1a4()
        f.absorbBytes(data)
        return f.finalize()
    }
}

// MARK: - FNV-1a 4-lane

private struct FNV1a4 {
    // 4 lane 累加器，全部以 offset basis 初始化。Rust `fnv1a_4` 用 4 个独立
    // 累加器并按 `byte & 0x3` 分桶，最后 bitwise XOR；这里 1:1 对齐。
    private static let offset: UInt64 = 0xcbf29ce484222325
    private static let prime: UInt64 = 0x100000001b3
    private static let laneSalt: UInt64 = 0x9e3779b97f4a7c15
    private var lanes: (UInt64, UInt64, UInt64, UInt64) = (
        offset,
        offset ^ laneSalt,
        offset ^ (laneSalt &* 2),
        offset ^ (laneSalt &* 3)
    )

    mutating func absorbByte(_ byte: UInt8) {
        let value = UInt64(byte)
        lanes.0 = (lanes.0 ^ value) &* Self.prime
        lanes.1 = (lanes.1 ^ value) &* Self.prime
        lanes.2 = (lanes.2 ^ value) &* Self.prime
        lanes.3 = (lanes.3 ^ value) &* Self.prime
    }

    mutating func absorbBytes<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        for b in bytes { absorbByte(b) }
    }

    func finalize() -> AIL2Digest {
        var out = AIL2Digest(repeating: 0, count: 32)
        for lane in 0..<4 {
            let hash: UInt64
            switch lane {
            case 0: hash = lanes.0
            case 1: hash = lanes.1
            case 2: hash = lanes.2
            default: hash = lanes.3
            }
            var le = hash.littleEndian
            withUnsafeBytes(of: &le) { ptr in
                for j in 0..<8 { out[lane * 8 + j] = ptr[j] }
            }
        }
        return out
    }
}
