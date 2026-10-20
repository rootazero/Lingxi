import AIHostBridge
import Foundation

/// 冻结 schema v1 的 Rust `format::ai_contract::digest`，不是 SHA256 或认证 MAC。
/// 仅用于本地 wire/binding 比对与回执；不能铸发 ledger 权限，不能交给网络 Provider。
/// 宿主 prefix/suffix/surrounding 的不透明锚点另用 host-only SHA256，不可混用。
enum L3WireBindingDigestV1 {
    /// 原样处理 UTF-8（不规范化）；计算量受 L3 wire 文本字节上限约束。
    /// 空串有合法 fingerprint，但不因此成为合法的 L3 句子/range。
    static func digestUTF8(_ text: String) -> Data? {
        guard text.utf8.count <= AIL3ProviderLimit.textBytes else { return nil }
        var output = Data()
        output.reserveCapacity(32)
        for lane in UInt64(0)..<4 {
            var hash: UInt64 = 0xcbf29ce484222325 ^ (lane &* 0x9e3779b97f4a7c15)
            for byte in text.utf8 {
                hash = (hash ^ UInt64(byte)) &* 0x100000001b3
            }
            // 每个 lane 独立输出 u64 LE；不依赖机器字节序或内存对齐。
            for shift in stride(from: 0, to: 64, by: 8) {
                output.append(UInt8(truncatingIfNeeded: hash >> shift))
            }
        }
        return output
    }
}
