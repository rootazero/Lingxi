import AIHostBridge
import Foundation
import HostSupport

// 请求期宿主回读校验：解析 Rust 唯一 validator 铸发的 LXR1/123 HostRangeProof，
// 并只在「真实宿主当前快照与 Rust 锚点完全一致」时回显该 proof。绝不自行生成
// wire proof / document identity / revision；只重算冻结 binding digest 作比对，
// 不产生权限。proof 本身只在设备内传递，不交 Provider。

/// 解析后的 HostRangeProof（tag 123）。
typealias L3HostRangeProofDecoded = LingxiL3RustHostRangeProof

enum L3HostRangeProofVerifier {
    /// 返回 `AIL3HostRangeProof`（回显 Rust 铸发的原 proof）或 nil（fail-closed）。
    @MainActor
    static func verify(rustProof: Data, request: AIL3Request, host: any LingxiL3HostCapability)
        -> AIL3HostRangeProof? {
        guard let decoded = try? L3HostRangeProofCodec.decode(rustProof) else { return nil }
        guard decoded.sourceSentenceID > 0, decoded.capabilityRevision > 0 else { return nil }
        // 与 retained Rust 请求一致；网络 Provider 不接收本地 digest/range/proof。
        guard decoded.expectedText.utf8.elementsEqual(request.expectedText.utf8),
              decoded.expectedDigest == Data(request.expectedUTF8Digest) else { return nil }
        // 锚点自洽 + digest 合法 + 光标在整句之后。
        let digests = [decoded.document.documentID, decoded.document.prefixDigest,
                       decoded.document.suffixDigest, decoded.cursor.surroundingDigest]
        guard decoded.range.location >= 0, decoded.range.location != NSNotFound,
              decoded.range.length > 0, decoded.range.length == decoded.expectedText.utf16.count,
              L3WireBindingDigestV1.digestUTF8(decoded.expectedText) == decoded.expectedDigest,
              decoded.cursor.selectionEmpty, decoded.cursor.utf16Offset >= NSMaxRange(decoded.range),
              decoded.cursor.documentID == decoded.document.documentID,
              digests.allSatisfy({ $0.count == 32 && $0.contains(where: { $0 != 0 }) })
        else { return nil }
        // 真实宿主能力 + 精确 UTF-16 回读 + 当前快照与 Rust 锚点完全一致。
        guard host.supportsAtomicReplacementAndNativeUndo,
              let snapshot = host.snapshot(for: decoded.range),
              snapshot.document == decoded.document, snapshot.cursor == decoded.cursor,
              let exact = host.exactText(in: decoded.range),
              exact.utf8.elementsEqual(decoded.expectedText.utf8),
              L3WireBindingDigestV1.digestUTF8(exact) == decoded.expectedDigest else { return nil }
        // atomicReady 只表示「请求期宿主回读通过」；真正的原子写由后续 AtomicReplace
        // effect 经 L3AtomicHostAdapter 完成全量复核，这里不冒充写成功。
        return AIL3HostRangeProof(bytes: rustProof, atomicReady: true)
    }
}
