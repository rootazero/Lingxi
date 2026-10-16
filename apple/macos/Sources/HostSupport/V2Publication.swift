import Foundation

// Task 31：V2 owned publication 的纯值镜像。
//
// HostSupport 不知道 AIHostBridge 的 V2 桥接 DTO（`DisplayOrderV2` /
// `DisplayCandidate` / `DisplayTarget` 留在 AIHostBridge/CloudL2Contract.swift）。
// 装配时由 ``V2PublicationAdapter``（位于 AIHostBridge）从 `DisplayInstallResultV2`
// 翻译成本文件的纯 Sendable 值；面板 / 导航 / 选择 / 学习只读本类型，不直接接触
// 桥接 DTO，也不需要为单元测试引用 AIHostBridge。
//
// 设计原则（来自 task-9-owned-publication-next）：
// 1. 不可变 Sendable：构造后任何字段都不可变；`Equatable` 仅作测试与一致性比对。
// 2. 原子发布：`receipt / order / stamp / visibleEntries / highlight` 在构造时
//    一次性绑定，调用方以整个值作为「当前 publication」的全部信息。
// 3. 构造器只保存纯值；display / geometry revision、身份绑定、stableID、
//    source / target 与分页几何等不变量由装配方在桥接边界负责。
// 4. `sourceRaw` 与 `CloudL2Contract.DisplaySource.rawValue` 1:1（`0` = l1，`1` =
//    correction）；来源表示 provenance，选择目标独立保存在 baseIndex / correctionToken。
// 5. 字段命名采用 Swift 侧既有 camelCase（与 `FrameSnapshot` / `CandidateSliceSnapshot` 一致），
//    仅在对接 AIHostBridge 的适配器中转译为 wire 的 snake_case。

/// V2 publication 的 receipt 子结构；与 `AIInstallReceipt` 字段一致但去类型耦合。
public struct V2PublicationReceipt: Equatable, Sendable {
    public let preparedRequestID: UInt64
    public let publicationRevision: UInt64
    public let frameGeneration: UInt64

    public init(preparedRequestID: UInt64, publicationRevision: UInt64, frameGeneration: UInt64) {
        self.preparedRequestID = preparedRequestID
        self.publicationRevision = publicationRevision
        self.frameGeneration = frameGeneration
    }
}

/// 请求戳的纯值镜像：独立 handleEpoch + 全部 15 个 AI identity 字段。
/// HostSupport 不依赖 AIHostBridge；边界 adapter 逐字段转换，不能丢弃 retained identity。
public struct V2RequestStamp: Equatable, Sendable {
    public let handleEpoch: UInt64
    public let sessionID: UInt64
    public let generation: UInt64
    public let requestID: UInt64
    public let cohortID: UInt64
    public let clientToken: UInt64
    public let activationToken: UInt64
    public let inputEpoch: UInt64
    public let compositionRevision: UInt64
    public let contextRevision: UInt64
    public let candidateRevision: UInt64
    public let publicationRevision: UInt64
    public let anchorRevision: UInt64
    public let frameGeneration: UInt64
    public let transactionID: UInt64
    public let applyNonce: UInt64

    public init(handleEpoch: UInt64, sessionID: UInt64, generation: UInt64, requestID: UInt64,
                cohortID: UInt64, clientToken: UInt64, activationToken: UInt64, inputEpoch: UInt64,
                compositionRevision: UInt64, contextRevision: UInt64, candidateRevision: UInt64,
                publicationRevision: UInt64, anchorRevision: UInt64, frameGeneration: UInt64,
                transactionID: UInt64, applyNonce: UInt64) {
        self.handleEpoch = handleEpoch
        self.sessionID = sessionID
        self.generation = generation
        self.requestID = requestID
        self.cohortID = cohortID
        self.clientToken = clientToken
        self.activationToken = activationToken
        self.inputEpoch = inputEpoch
        self.compositionRevision = compositionRevision
        self.contextRevision = contextRevision
        self.candidateRevision = candidateRevision
        self.publicationRevision = publicationRevision
        self.anchorRevision = anchorRevision
        self.frameGeneration = frameGeneration
        self.transactionID = transactionID
        self.applyNonce = applyNonce
    }
}

/// V2 publication 的条目；sourceRaw 表示来源，baseIndex / correctionToken 表示互斥的
/// 选择目标。correction 来源的 L1 去重项保留 baseIndex，不要求带 correctionToken。
public struct V2PublicationEntry: Equatable, Sendable {
    public let absoluteIndex: UInt32
    public let stableID: UInt64
    public let text: String
    public let sourceRaw: UInt32
    public let baseIndex: UInt32?
    public let correctionToken: UInt64?

    public init(absoluteIndex: UInt32, stableID: UInt64, text: String, sourceRaw: UInt32,
                baseIndex: UInt32?, correctionToken: UInt64?) {
        self.absoluteIndex = absoluteIndex
        self.stableID = stableID
        self.text = text
        self.sourceRaw = sourceRaw
        self.baseIndex = baseIndex
        self.correctionToken = correctionToken
    }

    public var isCorrection: Bool { sourceRaw == 1 }
    public var isL1: Bool { sourceRaw == 0 }
}

/// V2 owned publication：原子绑定 receipt / order / stamp / 视口条目 / 高亮。
/// 由 `TrackBCoordinator.installAndPublishV2` 在桥接 `finalizeDisplay` 成功后
/// 一次性装配；之后所有面板 / 导航 / 选择 / 学习都通过本值读取。
public struct V2Publication: Equatable, Sendable {
    public let receipt: V2PublicationReceipt
    public let stamp: V2RequestStamp
    public let displayRevision: UInt64
    public let geometryRevision: UInt64
    public let firstPageCount: UInt32
    public let tailSlots: UInt32
    public let highlight: UInt32
    public let totalCount: UInt32
    public let visibleEntries: [V2PublicationEntry]

    public init(receipt: V2PublicationReceipt, stamp: V2RequestStamp, displayRevision: UInt64,
                geometryRevision: UInt64, firstPageCount: UInt32, tailSlots: UInt32,
                highlight: UInt32, totalCount: UInt32, visibleEntries: [V2PublicationEntry]) {
        self.receipt = receipt
        self.stamp = stamp
        self.displayRevision = displayRevision
        self.geometryRevision = geometryRevision
        self.firstPageCount = firstPageCount
        self.tailSlots = tailSlots
        self.highlight = highlight
        self.totalCount = totalCount
        self.visibleEntries = visibleEntries
    }

    // MARK: - 派生

    /// `displayRevision` 即 receipt.publicationRevision；保留别名便于阅读。
    public var publicationRevision: UInt64 { receipt.publicationRevision }

    /// 全部视口 stableID → absoluteIndex 双向索引（O(n) 构造；面板/导航热路径只读）。
    public var stableIDsByAbsolute: [UInt32: UInt64] {
        var result: [UInt32: UInt64] = [:]
        result.reserveCapacity(visibleEntries.count)
        for entry in visibleEntries { result[entry.absoluteIndex] = entry.stableID }
        return result
    }

    /// correction 视口条目对应的 absoluteIndex 集合。
    public var correctionIndices: Set<UInt32> {
        Set(visibleEntries.lazy.filter(\.isCorrection).map(\.absoluteIndex))
    }

    /// 仅 L1 来源条目的 absoluteIndex；correction 来源的 L1 去重项不在本集合。
    public var l1Indices: [UInt32] {
        visibleEntries.lazy.filter(\.isL1).map(\.absoluteIndex)
    }

    // MARK: - 查找

    public func entry(forAbsolute absoluteIndex: UInt32) -> V2PublicationEntry? {
        visibleEntries.first(where: { $0.absoluteIndex == absoluteIndex })
    }

    public func stableID(forAbsolute absoluteIndex: UInt32) -> UInt64? {
        entry(forAbsolute: absoluteIndex)?.stableID
    }

    public func contains(absoluteIndex: UInt32) -> Bool {
        entry(forAbsolute: absoluteIndex) != nil
    }

    /// 与候选选择载荷（V2 path）一致性检查：displayRevision / geometryRevision /
    /// handleEpoch / highlight / stableID 全部对齐。
    /// `activation` 留作调用方在最终入口（InputController）以 `currentActivation` 比对。
    public func matches(displayRevision: UInt64, geometryRevision: UInt64,
                        handleEpoch: UInt64) -> Bool {
        self.displayRevision == displayRevision
            && self.geometryRevision == geometryRevision
            && self.stamp.handleEpoch == handleEpoch
    }
}

/// V2 publication 的清除触发条件汇总；TrackBCoordinator 在以下事件时必须清空当前
/// V2 publication（与既有 L1 reset / composition change / secureChanged 同步）：
///
/// - `compositionChanged`（键入/删除）→ 用户组成已变，旧 V2 视口整体失效；
/// - `committed`（L1 上屏）→ 标点/字面量已写，旧 V2 视口不再匹配新 generation；
/// - `navigated` 仅推进 generation（不主动清：用户可能在 V2 视口内继续导航）；
/// - `reset` / `deactivate` / `revoke` / `secureChanged(true)` → 旧 UI 关停；
/// - `.rankPreparedV2` 再次触发后，旧 publication 由新的 `installAndPublishV2` 覆盖。
public enum V2PublicationClearReason: Equatable, Sendable {
    case compositionChange
    case commit
    case reset
    case secureInputEntered
    case superseded
    case deactivated
}
