import Foundation

/// L2 promotion 投影槽位的目标域（冻结 wire 的 `kind`）。
///
/// - `1` = 完整 L1 基线里的既有候选（`reference` 是 base index）；
/// - `2` = 当前 generation 已注册并 published 的 L2 token（`reference` 是 token id）。
///
/// 两个域**永不互转**：L2 新词绝不允许被映射成 L1 绝对下标（反之亦然），
/// 因为 L1 下标只对 `cached_candidate_snapshot` 有意义，L2 token 只对 Engine
/// 注册表有意义。
public enum L2PromotionTarget: Equatable, Sendable {
    /// 既有 L1 候选（wire kind = 1）。
    case l1Base(index: UInt32)
    /// 已注册 L2 token（wire kind = 2）。
    case l2Token(id: UInt64)

    /// wire 上的稳定 kind：1 = L1，2 = L2 token。
    public var kindCode: UInt32 {
        switch self {
        case .l1Base: return 1
        case .l2Token: return 2
        }
    }

    /// wire 上的目标引用（L1 base index 或 L2 token id）。
    public var reference: UInt64 {
        switch self {
        case let .l1Base(index): return UInt64(index)
        case let .l2Token(id): return id
        }
    }

    /// 是否是已发布的 L2 token 槽位。
    public var isL2Token: Bool {
        if case .l2Token = self { return true }
        return false
    }
}

/// 投影表里的一个槽位（冻结 wire：`u64 stable_id, u32 kind, u32 flags, u64 reference`）。
///
/// `stableID` 是 Rust 分配的**永不复用**opaque id（0 保留 = 无 id）；同一 generation
/// 内的旧 payload 靠 `displayRevision` + `stableID` 拒绝，不靠候选文本或下标。
public struct L2PromotionSlot: Equatable, Sendable {
    public let stableID: UInt64
    public let target: L2PromotionTarget
    /// AI 确认标记（wire flags bit 0）。**不**授予执行权，仅用于展示标记。
    public let aiPromoted: Bool

    public init(stableID: UInt64, target: L2PromotionTarget, aiPromoted: Bool) {
        self.stableID = stableID
        self.target = target
        self.aiPromoted = aiPromoted
    }
}

/// L2 promotion readiness（冻结 wire：`[u32 schema=3][u32 kind=29]` + 56 字节，共 64）。
///
/// `flags` 位：1 = gate 已配置、2 = 有 pending、4 = 已安装投影。`rejection` 是
/// `PromotionRejection::code()`（0 = 无拒绝），`dimension` 是 `RiskDimension::code()`。
/// `rejection != 0` 的 pending **不可**应用（Swift 侧不得绕过）。
///
/// 只读：本类型不授予执行权，也不代表 Swift 已重排候选。
public struct L2PromotionReadiness: Equatable, Sendable {
    /// `flags` 冻结位（其余位保留，必须为 0）。
    public struct Flags: OptionSet, Sendable {
        public let rawValue: UInt32

        public init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        /// bit 0：promotion gate 已配置。
        public static let gateConfigured = Flags(rawValue: 1)
        /// bit 1：本输入存在可应用的 pending grant。
        public static let pending = Flags(rawValue: 2)
        /// bit 2：当前 generation 已安装投影表。
        public static let installed = Flags(rawValue: 4)
        /// 全部已知位。
        public static let known: Flags = [.gateConfigured, .pending, .installed]
    }

    public let flags: Flags
    public let rejection: UInt32
    public let dimension: UInt32
    public let frameGeneration: UInt64
    /// 即将生效（pending）或已安装的展示 revision，直接回传给 apply / select。
    public let displayRevision: UInt64
    /// pending / 已安装的 promoted stable id（0 = 无）。
    public let stableID: UInt64
    /// 目标域（`nil` = 本输入无 promotion 目标）。
    public let target: L2PromotionTarget?

    public init(
        flags: Flags,
        rejection: UInt32,
        dimension: UInt32,
        frameGeneration: UInt64,
        displayRevision: UInt64,
        stableID: UInt64,
        target: L2PromotionTarget?
    ) {
        self.flags = flags
        self.rejection = rejection
        self.dimension = dimension
        self.frameGeneration = frameGeneration
        self.displayRevision = displayRevision
        self.stableID = stableID
        self.target = target
    }

    /// 本输入是否有 pending grant。
    public var isPending: Bool { flags.contains(.pending) }

    /// 当前 generation 是否已安装投影。
    public var isInstalled: Bool { flags.contains(.installed) }

    /// 是否可应用：pending 且无拒绝，并具备完整的 `(displayRevision, stableID, target)`。
    ///
    /// 生产链路在 risk 未测量（`RiskUnmeasured`）/ calibration = None 时始终带非零
    /// `rejection`，因此 `canApply == false`；Swift 侧**没有**任何绕过入口。
    public var canApply: Bool {
        isPending && rejection == 0 && displayRevision != 0 && stableID != 0 && target != nil
    }
}

/// 投影表携带的原始 L2 stamp 身份头（冻结 wire 的 stamp 前缀）。
///
/// 只暴露身份字段，不含任何文本；`l1CandidateDigest` 是 32 字节的基线候选摘要。
public struct L2PromotionStamp: Equatable, Sendable {
    public let generation: UInt64
    public let compositionRevision: UInt64
    public let l1Revision: UInt64
    public let contextRevision: UInt64
    public let remainingKeySpanStart: UInt64
    public let remainingKeySpanEnd: UInt64
    /// 32 字节 L1 候选摘要。
    public let l1CandidateDigest: [UInt8]

    public init(
        generation: UInt64,
        compositionRevision: UInt64,
        l1Revision: UInt64,
        contextRevision: UInt64,
        remainingKeySpanStart: UInt64,
        remainingKeySpanEnd: UInt64,
        l1CandidateDigest: [UInt8]
    ) {
        self.generation = generation
        self.compositionRevision = compositionRevision
        self.l1Revision = l1Revision
        self.contextRevision = contextRevision
        self.remainingKeySpanStart = remainingKeySpanStart
        self.remainingKeySpanEnd = remainingKeySpanEnd
        self.l1CandidateDigest = l1CandidateDigest
    }
}

/// 已安装投影的 owned snapshot（冻结 wire：`[u32 schema=3][u32 kind=30]`）。
///
/// 槽位表是「统一展示投影」的唯一权威：首槽是 promoted 槽位，其余是完整 L1 基线
///（以及最多 2 个 L2 补充槽）。**只读**：snapshot 本身不授予执行权；每次 select 都在
/// Rust 侧重跑 `(displayRevision, stableID)` 与完整 stamp 校验。
public struct L2PromotionSnapshot: Equatable, Sendable {
    public let frameGeneration: UInt64
    public let displayRevision: UInt64
    public let promotedStableID: UInt64
    public let stamp: L2PromotionStamp
    public let slots: [L2PromotionSlot]

    public init(
        frameGeneration: UInt64,
        displayRevision: UInt64,
        promotedStableID: UInt64,
        stamp: L2PromotionStamp,
        slots: [L2PromotionSlot]
    ) {
        self.frameGeneration = frameGeneration
        self.displayRevision = displayRevision
        self.promotedStableID = promotedStableID
        self.stamp = stamp
        self.slots = slots
    }

    /// 按 opaque stable id 查槽位（不按文本、不按下标）。
    public func slot(stableID: UInt64) -> L2PromotionSlot? {
        slots.first { $0.stableID == stableID }
    }

    /// promoted 槽位（`promotedStableID` 必在表内，解码时已强制校验）。
    public var promotedSlot: L2PromotionSlot? {
        slot(stableID: promotedStableID)
    }
}

/// promotion wire 的解码失败原因（永不携带文本/路径等 PII）。
public enum L2PromotionWireError: Error, Equatable, Sendable {
    /// 字节不足。
    case truncated
    /// 尾部多余字节。
    case trailing
    /// 信封 schema 不是 3。
    case schema
    /// 信封 kind 不是本解码器期望的 29 / 30。
    case kind
    /// 槽位数量超过上限。
    case capacity
    /// 保留位 / 保留字节非 0。
    case reserved
    /// 目标 kind 未知。
    case invalidTarget
    /// 目标引用越界（L1 下标超出 u32）或非法（L2 token id 为 0）。
    case invalidReference
    /// stable id 为 0（0 保留 = 无 id）。
    case zeroID
    /// stable id 重复。
    case duplicateID
    /// 目标域重复（同一 L1 base / 同一 L2 token 出现两次）。
    case duplicateTarget
    /// `promotedStableID` 不在槽位表内。
    case missingPromotedSlot
    /// snapshot / readiness 的 generation 与调用方期望不一致。
    case generationMismatch
}

/// L2 promotion 冻结 wire 的严格解码器。
///
/// 与 Rust `core/crates/ffi/src/ai_wire/l2_promotion_wire.rs` 一一对应并且**对称校验**：
/// 长度精确、schema/kind、保留位、数量上限、双方唯一 id、目标域、尾部字节。任何
/// 不符都以 ``L2PromotionWireError`` 失败闭合——绝不“尽力解析”出一个看起来可用的
/// 投影表（那会把 L2 token 帧伪造成普通 L1 候选）。
public enum L2PromotionWire {
    /// 信封 schema（`L2_SCHEMA`）。
    public static let schemaVersion: UInt32 = 3
    /// readiness 信封 kind。
    public static let readinessKind: UInt32 = 29
    /// snapshot 信封 kind。
    public static let snapshotKind: UInt32 = 30
    /// 每个信封的字节预算（与 Rust `L2_PROMOTION_OWNED_WIRE_BYTES` 一致）。
    public static let wireBudget = 32 * 1024
    /// 槽位上限：完整 L1 基线（512）+ 最多 2 个 L2 补充槽。
    public static let slotCapacity = 512 + 2
    /// readiness 固定字节数（8 字节头 + 56 字节记录）。
    public static let readinessBytes = 64
    /// snapshot 固定前缀字节数（8 字节头 + generation/revision/id + stamp + 数量）。
    public static let snapshotPrefixBytes = 116
    /// 单槽字节数（u64 + u32 + u32 + u64）。
    public static let slotBytes = 24
    /// 槽位数组按 4 字节对齐补齐。
    private static let alignment = 4

    /// 解码 readiness 信封。
    ///
    /// - Parameter expectedGeneration: 非 `nil` 时要求 `frameGeneration` 与之相等。
    public static func decodeReadiness(
        _ bytes: [UInt8],
        expectedGeneration: UInt64? = nil
    ) throws -> L2PromotionReadiness {
        guard bytes.count >= readinessBytes else { throw L2PromotionWireError.truncated }
        guard bytes.count == readinessBytes else { throw L2PromotionWireError.trailing }
        var reader = ByteReader(bytes)
        try readHeader(&reader, kind: readinessKind)
        let flagsRaw = try reader.u32()
        guard flagsRaw & ~L2PromotionReadiness.Flags.known.rawValue == 0 else {
            throw L2PromotionWireError.reserved
        }
        let rejection = try reader.u32()
        let dimension = try reader.u32()
        guard try reader.u32() == 0 else { throw L2PromotionWireError.reserved }
        let frameGeneration = try reader.u64()
        let displayRevision = try reader.u64()
        let stableID = try reader.u64()
        let targetKind = try reader.u32()
        guard try reader.u32() == 0 else { throw L2PromotionWireError.reserved }
        let reference = try reader.u64()
        guard reader.offset == bytes.count else { throw L2PromotionWireError.trailing }
        if let expectedGeneration, frameGeneration != expectedGeneration {
            throw L2PromotionWireError.generationMismatch
        }
        let target = try decodeTarget(
            kind: targetKind,
            reference: reference,
            stableID: stableID,
            allowNone: true
        )
        return L2PromotionReadiness(
            flags: L2PromotionReadiness.Flags(rawValue: flagsRaw),
            rejection: rejection,
            dimension: dimension,
            frameGeneration: frameGeneration,
            displayRevision: displayRevision,
            stableID: stableID,
            target: target
        )
    }

    /// 解码已安装投影的 snapshot 信封。
    ///
    /// - Parameter expectedGeneration: 非 `nil` 时要求 `frameGeneration` 与之相等。
    public static func decodeSnapshot(
        _ bytes: [UInt8],
        expectedGeneration: UInt64? = nil
    ) throws -> L2PromotionSnapshot {
        guard bytes.count >= snapshotPrefixBytes else { throw L2PromotionWireError.truncated }
        var reader = ByteReader(bytes)
        try readHeader(&reader, kind: snapshotKind)
        let frameGeneration = try reader.u64()
        let displayRevision = try reader.u64()
        let promotedStableID = try reader.u64()
        let stamp = L2PromotionStamp(
            generation: try reader.u64(),
            compositionRevision: try reader.u64(),
            l1Revision: try reader.u64(),
            contextRevision: try reader.u64(),
            remainingKeySpanStart: try reader.u64(),
            remainingKeySpanEnd: try reader.u64(),
            l1CandidateDigest: Array(try reader.take(32))
        )
        if let expectedGeneration, frameGeneration != expectedGeneration {
            throw L2PromotionWireError.generationMismatch
        }
        guard displayRevision != 0 else { throw L2PromotionWireError.invalidReference }
        guard promotedStableID != 0 else { throw L2PromotionWireError.zeroID }
        let count = Int(try reader.u32())
        guard count <= slotCapacity else { throw L2PromotionWireError.capacity }
        guard count > 0 else { throw L2PromotionWireError.missingPromotedSlot }
        let padding = (alignment - count % alignment) % alignment
        let expected = snapshotPrefixBytes + count * slotBytes + padding
        guard bytes.count >= expected else { throw L2PromotionWireError.truncated }
        guard bytes.count == expected else { throw L2PromotionWireError.trailing }

        var slots: [L2PromotionSlot] = []
        slots.reserveCapacity(count)
        var seenIDs = Set<UInt64>()
        var seenTargets = Set<UInt64>()
        for _ in 0..<count {
            let stableID = try reader.u64()
            let kind = try reader.u32()
            let flags = try reader.u32()
            let reference = try reader.u64()
            guard stableID != 0 else { throw L2PromotionWireError.zeroID }
            guard seenIDs.insert(stableID).inserted else { throw L2PromotionWireError.duplicateID }
            guard flags & ~1 == 0 else { throw L2PromotionWireError.reserved }
            let target = try decodeTarget(
                kind: kind,
                reference: reference,
                stableID: stableID,
                allowNone: false
            )
            guard let target else { throw L2PromotionWireError.invalidTarget }
            // 目标域用 (kind, reference) 打包成唯一键；两个域数值范围不重叠（kind 高位）。
            let key = (UInt64(target.kindCode) << 56) | reference
            guard seenTargets.insert(key).inserted else {
                throw L2PromotionWireError.duplicateTarget
            }
            slots.append(L2PromotionSlot(stableID: stableID, target: target, aiPromoted: flags & 1 == 1))
        }
        // 补齐字节必须为 0，且不得越过信封末尾。
        for _ in 0..<padding {
            guard try reader.u8() == 0 else { throw L2PromotionWireError.reserved }
        }
        guard reader.offset == bytes.count else { throw L2PromotionWireError.trailing }
        guard slots.contains(where: { $0.stableID == promotedStableID }) else {
            throw L2PromotionWireError.missingPromotedSlot
        }
        return L2PromotionSnapshot(
            frameGeneration: frameGeneration,
            displayRevision: displayRevision,
            promotedStableID: promotedStableID,
            stamp: stamp,
            slots: slots
        )
    }

    // MARK: - 内部

    private static func readHeader(_ reader: inout ByteReader, kind expected: UInt32) throws {
        guard try reader.u32() == schemaVersion else { throw L2PromotionWireError.schema }
        guard try reader.u32() == expected else { throw L2PromotionWireError.kind }
    }

    private static func decodeTarget(
        kind: UInt32,
        reference: UInt64,
        stableID: UInt64,
        allowNone: Bool
    ) throws -> L2PromotionTarget? {
        switch kind {
        case 0:
            guard allowNone else { throw L2PromotionWireError.invalidTarget }
            // “无目标”必须整段为零引用（与 Rust 对称）：kind=0 且 reference=0 即无目标；
            // `stable_id` 由生产端照写，不影响“无目标”语义。
            guard reference == 0 else { throw L2PromotionWireError.invalidTarget }
            return nil
        case 1:
            guard stableID != 0 else { throw L2PromotionWireError.zeroID }
            guard reference <= UInt64(UInt32.max) else { throw L2PromotionWireError.invalidReference }
            return .l1Base(index: UInt32(reference))
        case 2:
            guard stableID != 0 else { throw L2PromotionWireError.zeroID }
            guard reference != 0 else { throw L2PromotionWireError.invalidReference }
            return .l2Token(id: reference)
        default:
            throw L2PromotionWireError.invalidTarget
        }
    }

    /// 小端顺序读器（只读、越界即 `truncated`）。
    private struct ByteReader {
        let bytes: [UInt8]
        var offset = 0

        init(_ bytes: [UInt8]) {
            self.bytes = bytes
        }

        mutating func u8() throws -> UInt8 {
            guard offset < bytes.count else { throw L2PromotionWireError.truncated }
            defer { offset += 1 }
            return bytes[offset]
        }

        mutating func u32() throws -> UInt32 {
            UInt32(truncatingIfNeeded: try u64(width: 4))
        }

        mutating func u64() throws -> UInt64 {
            try u64(width: 8)
        }

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, offset + count <= bytes.count else {
                throw L2PromotionWireError.truncated
            }
            defer { offset += count }
            return bytes[offset..<(offset + count)]
        }

        private mutating func u64(width: Int) throws -> UInt64 {
            let slice = try take(width)
            var value: UInt64 = 0
            for (shift, byte) in slice.enumerated() {
                value |= UInt64(byte) << (8 * UInt64(shift))
            }
            return value
        }
    }
}
