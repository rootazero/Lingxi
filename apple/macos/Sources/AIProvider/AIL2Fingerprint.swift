import Foundation
import AIHostBridge
import HostSupport

// Task 5 L2 切片：Swift 镜像的 L2 candidate proof_digest 计算
// （Rust `core/crates/ai/src/format.rs::ai_contract::ValidatedL2Candidate::digest_for`）。
//
// digest 不是 SHA-256，是 FNV-1a 4-lane（256-bit）—— 4 个并行 64-bit
// 累加器，每个使用 FNV-1a 64-bit 基础常数（offset 0xcbf29ce484222325，
// prime 0x100000001b3），由 `lane = byte & 0x3` 选路；lane=3 之外字节点
// 都走 lane 0 之后的桶，最后做 4-lane 间 bitwise XOR。
//
// 输入域：`candidate.text || u32(syllable_count) || (s for s in syllables)
// || u64(key_span.start) || u64(key_span.end) || stamp 字段拼接`。stamp
// 拼接顺序必须与 Rust `digest_for` 严格一致；任何字段重排都会产生
// 不匹配的 digest，导致 `L2Result::validate_against` 在 host 侧拒为
// `TrackBCError::Proof`。
//
// 约束：
// - 纯函数，无 IO，无随机性。
// - 输出 32 字节；非零（零 digest 视作 invalid → 拒为 result）。
// - 串行足够快；这是 swift path 上唯一一处需要 4-lane FNV，不重复造
//   通用哈希工具。

public typealias AIL2Digest = [UInt8]

public enum AIL2Fingerprint {
    /// 计算 L2 candidate 的 `proof_digest`，与 Rust `digest_for` 字节级一致。
    public static func digestForCandidate(
        text: String,
        normalized_syllables: [String],
        key_span: AIL2ByteSpan,
        stamp: AIL2RequestStamp
    ) -> AIL2Digest {
        var f = FNV1a4()
        // Mirrors `ValidatedL2Candidate::digest_for`: registration stamp first,
        // then scheme/text/syllables/proof kind. The provider request schema and
        // request identity are deliberately excluded from this proof digest.
        f.absorbBytes(stamp.raw_key_digest)
        f.absorbBytes(stamp.normalized_key_digest)
        f.absorbU64(stamp.engine_instance)
        f.absorbU64(stamp.dictionary_epoch)
        f.absorbU64(stamp.composition_revision)
        f.absorbU64(stamp.generation)
        f.absorbU64(stamp.context_revision)
        f.absorbU64(key_span.start)
        f.absorbU64(key_span.end)
        f.absorbBytes(Array(stamp.scheme.utf8))
        f.absorbByte(0)
        f.absorbBytes(Array(text.utf8))
        for syllable in normalized_syllables {
            f.absorbByte(0)
            f.absorbBytes(Array(syllable.utf8))
        }
        f.absorbByte(0) // ProofKind::Exact
        return f.finalize()
    }

    /// 任意字节序列的 32 字节 FNV-1a 4-lane digest（仅供 dispatcher 内部
    /// 派生 request_id / cancel token 等元数据用；不进 wire）。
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

    mutating func absorbBytes(_ data: [UInt8]) {
        for b in data { absorbByte(b) }
    }

    mutating func absorbBytes(_ data: Data) {
        data.withUnsafeBytes { buf in
            for b in buf { absorbByte(b) }
        }
    }

    mutating func absorbU32(_ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { absorbBytes($0) }
    }

    mutating func absorbU64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { absorbBytes($0) }
    }

    mutating func absorbString(_ s: String) {
        // 与 Rust `absorb_str` 一致：先写 [u32 len_le]，再写 utf8 字节。
        let utf8 = Array(s.utf8)
        absorbU32(UInt32(utf8.count))
        absorbBytes(utf8)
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
