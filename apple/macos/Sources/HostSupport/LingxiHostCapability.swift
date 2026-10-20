import Foundation

// Lingxi L3 cooperating-host capability contract.
//
// 这是「机构宿主」向灵犀 L3 自动纠错提供可信原子写能力的公开、稳定契约。
// 普通 macOS IMK 客户端不实现本契约；只有在宿主应用显式声明并提供可证明的
// document identity / revision / anchors / 精确 UTF-16 回读 / 原生撤销组时，
// 引擎才允许 L3 原子纠错写入。默认 fail-closed：不实现 = unavailable。
//
// 硬约束（宿主必须遵守，否则能力被判为 unavailable）：
//   1. 每次外部编辑（非灵犀写入）都必须推进 `LingxiL3DocumentAnchor.revision`，
//      并相应更新 prefix/suffix digest；否则快照判过期。
//   2. 本契约的 prefix/suffix/surrounding 是 host-only 32 字节 SHA256 锚点，
//      Rust 仅保留/比对；不是 frozen expected_utf8_digest（v1 四 lane FNV-1a）。
//      documentID 是宿主持有的 32 字节身份；非 32 字节或全零视为无效。
//   3. `exactText(in:)` 必须返回该 range 的精确 UTF-16 内容；任何截断、折叠、
//      规范化、近似都直接判失败（零写入）。
//   4. `replaceOneSentence` 必须：先复核 expectedText/expectedSnapshot 完全一致，
//      才执行「一次整句」替换；任何前置校验失败必须零变异并返回 nil。
//   5. 写入成功后必须注册原生撤销组，并调用 `nativeUndo` 回调告知引擎；
//      未注册撤销组或伪造回调均视为失败。
//   6. 本契约及其数据永不出设备；尤其不得把引擎/提供方的 absolute range、
//      document identity、revision、proof 泄漏给任何网络提供方。
//
// 所有字段为有界 Foundation 值类型；不依赖任何 Provider / Rust 类型。

/// 宿主持有的文档锚点：身份 + 单调 revision + 前后文摘要。
public struct LingxiL3DocumentAnchor: Equatable, Sendable, Codable {
    /// 32 字节文档身份摘要（宿主生成并持有，不得伪造为普通 IMK 的临时身份）。
    public let documentID: Data
    /// 单调递增 revision；每次外部编辑必须推进。
    public let revision: UInt64
    /// 目标句前文的 host-only SHA256 锚点，不是 Rust wire/binding digest。
    public let prefixDigest: Data
    /// 目标句后文的 host-only SHA256 锚点，不是 Rust wire/binding digest。
    public let suffixDigest: Data

    public init(documentID: Data, revision: UInt64, prefixDigest: Data, suffixDigest: Data) {
        self.documentID = documentID
        self.revision = revision
        self.prefixDigest = prefixDigest
        self.suffixDigest = suffixDigest
    }
}

/// 宿主持有的光标锚点：光标位置 + 空选区标记 + 周边摘要。
public struct LingxiL3CursorAnchor: Equatable, Sendable, Codable {
    /// 与文档锚点一致的 32 字节文档身份摘要。
    public let documentID: Data
    /// 光标 UTF-16 偏移（应位于整句之后）。
    public let utf16Offset: Int
    /// 选区是否为空。
    public let selectionEmpty: Bool
    /// 光标周边的 host-only SHA256 锚点，不是 Rust wire/binding digest。
    public let surroundingDigest: Data

    public init(documentID: Data, utf16Offset: Int, selectionEmpty: Bool, surroundingDigest: Data) {
        self.documentID = documentID
        self.utf16Offset = utf16Offset
        self.selectionEmpty = selectionEmpty
        self.surroundingDigest = surroundingDigest
    }
}

/// 宿主在某一时刻的完整快照：会话/激活 + 文档 + 光标。
public struct LingxiL3HostSnapshot: Equatable, Sendable, Codable {
    public let session: UInt64
    public let activation: UInt64
    public let document: LingxiL3DocumentAnchor
    public let cursor: LingxiL3CursorAnchor

    public init(session: UInt64, activation: UInt64,
                document: LingxiL3DocumentAnchor, cursor: LingxiL3CursorAnchor) {
        self.session = session
        self.activation = activation
        self.document = document
        self.cursor = cursor
    }
}

/// 一次成功原子写后的确认：新 range + 写后快照。
public struct LingxiL3AtomicWriteConfirmation: Equatable, Sendable, Codable {
    public let newRange: NSRange
    public let postWrite: LingxiL3HostSnapshot

    public init(newRange: NSRange, postWrite: LingxiL3HostSnapshot) {
        self.newRange = newRange
        self.postWrite = postWrite
    }
}

/// 机构宿主实现的可信原子写能力。
///
/// 引擎在判定当前 client 是否「显式实现」本能力后才开启 L3 写入路径；
/// 未实现或返回 nil 一律 fail-closed。实现方必须在 MainActor 上提供精确
/// UTF-16 回读与一次整句 compare/replace，并自行注册原生撤销组。
@MainActor
public protocol LingxiL3HostCapability: AnyObject {
    /// 仅当宿主能证明精确 UTF-16 compare/replace 且能注册原生撤销组时为 true。
    var supportsAtomicReplacementAndNativeUndo: Bool { get }

    /// 返回 range 处的宿主持有快照；无法证明（越界/身份不一致）返回 nil。
    func snapshot(for range: NSRange) -> LingxiL3HostSnapshot?

    /// 精确 UTF-16 回读；任何截断/短读/不匹配返回 nil。
    func exactText(in range: NSRange) -> String?

    /// 一次整句 compare/replace。必须自行复核 expectedText/expectedSnapshot
    /// 完全一致后再写；失败零变异返回 nil；成功后注册原生撤销组并回调
    /// `nativeUndo`。
    func replaceOneSentence(
        range: NSRange,
        expectedText: String,
        replacementText: String,
        expectedSnapshot: LingxiL3HostSnapshot,
        transactionID: UInt64,
        nativeUndo: @escaping @MainActor () -> Void
    ) -> LingxiL3AtomicWriteConfirmation?
}
