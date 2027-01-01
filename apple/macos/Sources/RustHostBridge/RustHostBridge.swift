import Dispatch
import Foundation
import HostSupport
import LingxiDictionaryStorage

/// Rust 侧 promoted L2 视图（`lx_host_promoted_l2` 的 Swift 投影）。
///
/// 语义与 C ABI 一致：
/// - `tokenID == 0` ⇒ 无 L2 token（promotion 只是把既有 L1 候选移到目标位置）；
/// - `l1Index == UInt32.max` ⇒ 目标不是既有 L1 候选；
/// - 无 promotion（或 generation 陈旧）由 getter 返回 `nil` 表达。
///
/// 本类型只描述「Rust 认为的 promote 结果」，**不**代表 Swift 已执行重排：
/// 安全展示/提交路径尚未实现，调用方必须显式拒绝而非把 view 当作已置换。
public struct PromotionView: Equatable, Sendable {
    /// 目标 L2 token；`0` 表示无 L2 token。
    public let tokenID: UInt64
    /// 目标 L1 下标；`UInt32.max` 表示非既有 L1 候选。
    public let l1Index: UInt32

    public init(tokenID: UInt64, l1Index: UInt32) {
        self.tokenID = tokenID
        self.l1Index = l1Index
    }

    /// 是否携带已发布的 L2 token。
    public var isL2Token: Bool { tokenID != 0 }

    /// 是否指向既有 L1 候选。
    public var isExistingL1Candidate: Bool { l1Index != UInt32.max }
}

/// Rust 宿主的后端抽象。
///
/// 这是**唯一**允许接触 `lx_host_*` 的能力边界。真实实现
/// （``RustHostBridgeFFI/RustFFIBackend``）只在 macOS 上存在并引用 C 符号；
/// 运行时调优能力（settings UI Task 7）。
///
/// 只有真实导出了对应 C 符号的后端才报告 `true`；其余一律 `false`。
/// 未导出的能力由 UI 显示为「已保存，待运行时接入」，**不**伪造生效。
public struct HostRuntimeCapabilities: Equatable, Sendable {
    public var pageSize: Bool
    public var fuzzyMask: Bool

    public init(pageSize: Bool = false, fuzzyMask: Bool = false) {
        self.pageSize = pageSize
        self.fuzzyMask = fuzzyMask
    }

    public static let none = HostRuntimeCapabilities()
}

/// 纯测试可以注入一个 fake，从而在没有 Rust 静态库时也能验证桥接逻辑。
///
/// 语义约定（与 C ABI 一致）：
/// - `process` / `maintain` 抛 ``BridgeError`` 表示入口返回了非 `OK` 状态
///   （此时 Rust 侧未改写 `out_frame`，调用方保留的上一有效帧不变）；
///   帧内 `error != nil` 表示「入口成功但帧级错误」，不抛异常。
/// - 返回的 ``FrameSnapshot`` 必须已经**深拷贝**全部借用字节，调用后可安全跨界。
public protocol HostBackend: AnyObject {
    /// Return the live persist hint after the host acknowledges a deferred write.
    @discardableResult
    func finishSelection(token: UInt64, accepted: Bool) throws -> UInt32
    func utilities(_ command: UtilityCommand, context: UtilityContext) throws -> UtilityUpdateSnapshot
    func process(_ event: SemanticEvent, selectionIntent: SelectionIntent) throws -> FrameSnapshot
    func setSelectionThreshold(_ threshold: UInt32) throws
    func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64, selectionIntent: SelectionIntent) throws -> FrameSnapshot
    func selectL2Candidate(tokenID: UInt64, generation: UInt64, selectionIntent: SelectionIntent) throws -> FrameSnapshot
    func selectL2PromotionTarget(generation: UInt64, displayRevision: UInt64, stableID: UInt64,
                                 selectionIntent: SelectionIntent) throws -> FrameSnapshot
    /// 推进一次事件。
    func process(_ event: SemanticEvent) throws -> FrameSnapshot
    /// 落盘学习层。
    func persist() throws
    func setStatisticsDay(_ day: UInt32) throws
    func setLearningDay(_ day: UInt32) throws
    func recordEnglishExposure(generation: UInt64, word: String) throws
    func recordTextCommit(_ text: String, kind: UInt32) throws
    func observeExpressionOutput(receiptID: UInt64, generation: UInt64, fieldScope: UInt64, nowMs: UInt64, verified: Bool) throws
    func clearExpressionMemory() throws
    func statistics() throws -> StatisticsSnapshot
    func statistics(on day: UInt32) throws -> StatisticsSnapshot
    /// 空闲维护。
    func maintain(nowMs: UInt64) throws -> FrameSnapshot
    /// 查询候选切片；返回值已经复制全部 Rust borrowed memory。
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot
    /// 设置候选视图；返回值已经复制全部 Rust borrowed memory。
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot
    /// 切换输入方案（settings UI Task 6）。成功时返回刚发布的帧（已深拷贝）。
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot
    func isWubi86Ready() throws -> Bool
    func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32) throws -> FrameSnapshot
    /// 与 `selectWubiChecked` 相同的 staleness / bounds 校验，额外要求调用方显式声明
    /// 本次提交是否可进入学习（`allowLearning == false` 时后端绝不调用 learner，
    /// 也绝不触碰全局学习开关、绝不为此额外发帧）。调用方在选中的候选文本命中本地
    /// 隐私敏感规则时传 `false`。
    func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32, allowLearning: Bool) throws -> FrameSnapshot
    /// 切换简拼（settings UI Task 6）。成功时返回刚发布的帧（已深拷贝）。
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot
    /// 安全输入下关闭学习（ABI v1 无对应入口，由后端在 `persist` 层抑制写盘）。
    func setLearningEnabled(_ enabled: Bool)
    func setLearningEnabledAndReadFrame(_ enabled: Bool) throws -> FrameSnapshot?
    /// 选择一枚已发布 L2 token 并上屏（普通候选提交，不要求 L3 原子替换回执）。
    ///
    /// `generation` 是调用方持有的期望 generation；与 current 不一致、L2 与
    /// mixed_v2 / 已安装展示排序互斥、或 overlay 不持该 token 时后端必须失败
    /// （`STALE_RESULT`），零提交、零学习、零状态变更。成功返回的帧已完成深拷贝。
    func selectL2Candidate(tokenID: UInt64, generation: UInt64) throws -> FrameSnapshot
    /// 释放句柄。
    func destroy()
    /// Track B/C（契约 §11.2）：处理一条 AI 事件；`nowMs` 写入 native event.now_ms。
    /// 返回值已复制全部 Rust borrowed batch/effects/payload。
    func aiManualL2(_ identity: AITransportIdentity, nowMs: UInt64) throws -> (action: UInt32, batch: AITransportBatch)
    func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch
    /// 投递一条物理 Provider 返回；`nowMs` 是宿主物理回调时刻。
    func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch
    /// 取当前 batch 快照（不推进时间）。
    func aiSnapshot() throws -> AITransportBatch
    /// Track B/C（契约 §11.2）：宿主选择 L1/Correction 候选（Task 5 唯一 C 选择入口）。
    /// 真实 backend 调 `lx_host_select_candidate_v2` 一次并立即 owned-copy 帧。
    /// 失败零写入零学习，由调用方按 stale 处理。
    func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64) throws -> FrameSnapshot
    /// 上报 UI 真实首行 L1 条数（`lx_host_set_first_row_count`）。
    ///
    /// 纯展示度量：成功不会改变 generation、不重排候选；generation 陈旧或 count
    /// 非法由 Rust 拒绝（返回 `false`），调用方**不**重置引擎、不重试。
    /// 返回 `true` 表示本次包含的度量已被 Rust 接受。
    func setFirstRowCount(generation: UInt64, firstRowCount: UInt32) -> Bool
    /// 读取当前 generation 的 promoted L2 视图（`lx_host_promoted_l2`）。
    ///
    /// 无 promotion 或 generation 陈旧 ⇒ `nil`。读取**不**执行重排、不激活配置。
    func promotionView(generation: UInt64) -> PromotionView?

    // MARK: - L2 promotion（统一展示投影，Track A/B 冻结 wire）

    /// 读取 `generation` 的 promotion readiness（`lx_host_l2_promotion_readiness`）。
    ///
    /// `nil` ⇒ 无 readiness（generation 陈旧 / 无 gate / 后端不支持）。只读：不应用、
    /// 不重排、不激活配置。生产链路在 risk 未测量时返回 `canApply == false` 的 pending。
    func l2PromotionReadiness(generation: UInt64) -> L2PromotionReadiness?

    /// 应用 pending promotion 并返回安装投影后的帧（`lx_host_apply_l2_promotion`）。
    ///
    /// 这是写操作：stale generation / 无 pending / `(displayRevision, stableID)` 不匹配 /
    /// 拒绝（risk 未测量、calibration = None）时 Rust 零副作用地返回 `STALE_RESULT`，
    /// 后端必须抛错——Swift 侧没有任何绕过入口。
    func applyL2Promotion(
        generation: UInt64,
        displayRevision: UInt64,
        stableID: UInt64
    ) throws -> FrameSnapshot

    /// 读取已安装投影快照（`lx_host_l2_promotion_snapshot`）。
    ///
    /// `nil` ⇒ 本 generation 无已安装投影。只读：不执行重排、不授予执行权。
    func l2PromotionSnapshot(generation: UInt64) -> L2PromotionSnapshot?

    /// 按 `(displayRevision, stableID)` 选择投影槽位并返回新帧
    /// （`lx_host_select_l2_promotion_target`）。
    ///
    /// 写操作（可能上屏）；Rust 侧重跑完整 stamp / 过期 / 域校验，失败零副作用并抛错。
    func selectL2PromotionTarget(
        generation: UInt64,
        displayRevision: UInt64,
        stableID: UInt64
    ) throws -> FrameSnapshot

    /// 宿主是否应消费该按键（Track A `lx_host_can_accept_input_key`）。
    ///
    /// fail-closed：未接入该 ABI 的后端一律返回 `false`（调用方**不**消费按键）。
    func canAcceptInputKey(_ key: UInt8) -> Bool

    /// 当前后端导出的运行时调优能力（settings UI Task 7）。
    ///
    /// 未接入 v3 ABI 的后端返回 ``HostRuntimeCapabilities/none``，UI 据此把
    /// 「已保存」与「已生效」分开显示，不谎报生效。
    func runtimeCapabilities() -> HostRuntimeCapabilities
    /// 运行时切换每页候选数（`lx_host_set_page_size`，冻结签名 `(host, u32) -> LxStatus`）。
    func setPageSize(_ pageSize: UInt32) throws -> FrameSnapshot
    /// 运行时安装模糊音位掩码（`lx_host_set_fuzzy_mask`，冻结签名 `(host, u32) -> LxStatus`）。
    func setFuzzyMask(_ mask: UInt32) throws -> FrameSnapshot

    /// 替换基础词库与扩展词库，保持输入法进程和 bridge 继续运行。
    func reloadDictionaries(_ config: HostConfig) throws -> FrameSnapshot

    /// 清除学习统计与上下文（`lx_host_clear_learning_statistics`）。
    ///
    /// 语义（冻结）：保留用户词条；只清 counts / ngram 与 short-context 统计。
    /// 组合进行中（active composition）时 Rust 返回 `INVALID_ARGUMENT` 且零副作用
    ///（不丢已上屏上下文、不改 generation、不发布新帧）。成功返回已深拷贝的帧。
    ///
    /// UI 文案必须写“清除学习统计与上下文，保留用户词条”，不得宣称已抹除全部文本。
    func clearLearningStatistics() throws -> FrameSnapshot
    func clearPersonalExpressions() throws -> FrameSnapshot

    // MARK: - 辅助码（auxiliary code）

    /// 应用辅助码运行时设置（`lx_host_set_auxiliary_config`）。
    ///
    /// 语义（冻结）：设置未变化时 Rust **不**发布新帧（返回 nil）；
    /// 设置变化时 Rust 发布新帧（代数 +1）。Swift 侧只搬运配置，不解释语义。
    func setAuxiliaryConfig(_ config: AuxiliaryConfig) throws -> FrameSnapshot?

    /// 装载辅助码表（`lx_host_load_auxiliary_table`）。
    ///
    /// `path == nil` 或空串表示**卸载**当前表；解析失败时 Rust 保留旧表与旧帧，
    /// Swift 必须把错误原样上抛，不得清空已有表。
    func loadAuxiliaryTable(path: String?, rule: AuxiliaryRule) throws -> AuxiliaryImportStats

    /// 预览辅助码表（`lx_auxiliary_inspect_table`）：**不改变任何宿主状态**。
    func inspectAuxiliaryTable(path: String, rule: AuxiliaryRule) throws -> AuxiliaryImportStats

    /// 读取当前帧的辅助码侧视图（`lx_host_auxiliary_view`）。
    ///
    /// 必须带上期望代数；代数不符时 Rust 返回 `STALE_RESULT`，Swift 视为 nil。
    /// 返回值里的借用字节必须已经深拷贝。
    func auxiliaryView(expectedGeneration: UInt64) throws -> AuxiliaryView?

    /// 后端是否导出辅助码 ABI（默认否，UI 据此禁用相关控件）。
    var auxiliarySupported: Bool { get }
}

/// 旧 fake backend 无需实现 AI 方法：默认一律抛 `internalError` + `abi`。
public extension HostBackend {
    func finishSelection(token: UInt64, accepted: Bool) throws -> UInt32 {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    func setLearningEnabledAndReadFrame(_ enabled: Bool) throws -> FrameSnapshot? {
        setLearningEnabled(enabled)
        return nil
    }

    func utilities(_ command: UtilityCommand, context: UtilityContext) throws -> UtilityUpdateSnapshot {
        throw UtilityBridgeError.unsupportedBackend
    }

    func setSelectionThreshold(_ threshold: UInt32) throws {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    // Legacy adapters may serve passive calls, but must not pretend to support active votes.
    func process(_ event: SemanticEvent, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard selectionIntent == .passive else { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }
        return try process(event)
    }
    func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard selectionIntent == .passive else { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }
        return try aiSelectDisplayCandidate(event, nowMs: nowMs)
    }
    func selectL2Candidate(tokenID: UInt64, generation: UInt64, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard selectionIntent == .passive else { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }
        return try selectL2Candidate(tokenID: tokenID, generation: generation)
    }
    func selectL2PromotionTarget(generation: UInt64, displayRevision: UInt64, stableID: UInt64,
                                 selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard selectionIntent == .passive else { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }
        return try selectL2PromotionTarget(generation: generation, displayRevision: displayRevision, stableID: stableID)
    }

    func observeExpressionOutput(receiptID: UInt64, generation: UInt64, fieldScope: UInt64, nowMs: UInt64, verified: Bool) throws {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }
    func clearExpressionMemory() throws {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }
    func setStatisticsDay(_ day: UInt32) throws { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }
    func setLearningDay(_ day: UInt32) throws { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }
    func recordEnglishExposure(generation: UInt64, word: String) throws { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }
    func recordTextCommit(_ text: String, kind: UInt32) throws { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }
    func statistics(on day: UInt32) throws -> StatisticsSnapshot { try statistics() }
    func statistics() throws -> StatisticsSnapshot { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }

    func aiManualL2(_ identity: AITransportIdentity, nowMs: UInt64) throws -> (action: UInt32, batch: AITransportBatch) {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    func aiSnapshot() throws -> AITransportBatch {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// Task 5：旧 fake 默认 fail-closed（不实现 V2 select 路径）。Task 4 的真实 backend
    /// 在 `RustFFIBackend` 内直接调用静态导入的 C 符号 `lx_host_select_candidate_v2`
    ///（cbindgen 在 `lingxi_track_b_ai.h` 中声明），无运行时 dlsym fallback。
    func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    func reloadDictionaries(_ config: HostConfig) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// Task 6：旧 fake 与任何未接入 v2 配置的后端均 fail-closed。
    ///
    /// 设置变更是写操作，不允许伪造成功——没有真实 `lx_host_set_scheme` 实现时
    /// 默认抛 `internalError` + `abi`，调用方保留旧帧与旧 UI 状态。
    func isWubi86Ready() throws -> Bool { false }

    func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.invalidEvent, stage: BridgeStage.event)
    }

    /// `allowLearning == true` 转发到旧 3 参重载：未重实现新入口的后端（测试 mock 等）对这种请求保持原有行为。
    ///
    /// `allowLearning == false` 必须 fail-closed（抛错）：旧 3 参重载没有不学习语义，若静静转发就会
    /// 丢弃调用方的不学习要求。真实后端（`RustFFIBackend`）自己重写本方法把 `allowLearning` 传到
    /// Rust；需要验证可学习选择的测试 mock 必须同样显式重写本方法并记录该参数。
    func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32, allowLearning: Bool) throws -> FrameSnapshot {
        guard allowLearning else {
            throw BridgeError.from(status: BridgeStatus.invalidEvent, stage: BridgeStage.event)
        }
        return try selectWubiChecked(sessionID: sessionID, generation: generation, index: index)
    }

    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// Task 6：与 ``setScheme(_:)`` 相同的 fail-closed 默认实现（见其文档）。
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// L2 选词：旧 fake / 未接入新导出的后端一律 fail-closed。
    ///
    /// 这是写操作（会上屏），绝不返回伪造帧；调用方据此按 stale/失败处理并保留旧状态。
    func selectL2Candidate(tokenID: UInt64, generation: UInt64) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// 首行度量默认 no-op：旧 fake 没有 Rust 度量状态，不谎报「已接受」。
    func setFirstRowCount(generation: UInt64, firstRowCount: UInt32) -> Bool { false }

    /// promotion 视图默认无（默认无校准的生产路径也恒为 `nil`）。
    func promotionView(generation: UInt64) -> PromotionView? { nil }

    // MARK: - L2 promotion 的 fail-closed 默认实现
    //
    // 旧 fake 与未接入新导出的后端一律「没有 readiness / 没有投影 / 写操作抛错 /
    // 不消费按键」。绝不伪造 success：伪造一个空投影或假的 `true` 会让调用方以为
    // 展示层已按 promotion 重排，从而把 L2 token 帧当成普通 L1 候选。

    func l2PromotionReadiness(generation: UInt64) -> L2PromotionReadiness? { nil }

    func applyL2Promotion(
        generation: UInt64,
        displayRevision: UInt64,
        stableID: UInt64
    ) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    func l2PromotionSnapshot(generation: UInt64) -> L2PromotionSnapshot? { nil }

    func selectL2PromotionTarget(
        generation: UInt64,
        displayRevision: UInt64,
        stableID: UInt64
    ) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// `lx_host_can_accept_input_key` 已由 `lingxi_track_a.h` 静态声明并在 release 归档
    /// 导出，真实 backend 直接调用；本默认实现仅保留给没有该能力的 fake。
    func canAcceptInputKey(_ key: UInt8) -> Bool { false }

    /// Task 7：未接入 v3 ABI 的后端没有运行时调优能力。
    func runtimeCapabilities() -> HostRuntimeCapabilities { .none }

    /// Task 7：没有 `lx_host_set_page_size` 导出时 fail-closed（写操作不得伪造成功）。
    func setPageSize(_ pageSize: UInt32) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// Task 7：没有 `lx_host_set_fuzzy_mask` 导出时 fail-closed。
    func setFuzzyMask(_ mask: UInt32) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    func clearPersonalExpressions() throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// 清除学习统计：未接入该导出的后端一律 fail-closed。
    ///
    /// 这是写操作（会清 counts / ngram），绝不返回伪造帧；调用方保留旧帧与旧 UI。
    func clearLearningStatistics() throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }
}

/// Rust 引擎的 Swift 门面（Task 4：真桥接）。
///
/// ## 边界约定
/// - 只有本类型（及其后端）接触 `lx_host_*`；其余 Swift 代码只看到
///   ``FrameSnapshot`` / ``SemanticEvent`` 等值类型。
/// - 传给 Rust 的只有字节、整数与枚举，绝不传 Apple 类型（spec §4）。
/// - 所有对后端句柄的调用都串行化在 ``queue`` 上（决策 D1）。
///
/// ## 所有权 / 生命周期
/// - 帧字节在后端调用返回前完成深拷贝；``FrameSnapshot`` 不持有任何 FFI 内存。
/// - `deinit` 在 ``queue`` 上调用 `destroy`，保证句柄释放与在途调用不重叠。
public final class RustHostBridge {
    /// 宿主配置（创建时使用的值；供诊断/测试观察）。
    public let config: HostConfig

    private let queue: DispatchQueue
    private let backend: HostBackend
    /// 本宿主经 ``applyAuxiliaryRuntime(config:table:)`` 装载的内容；只在宿主队列上读写。
    private var auxiliaryLoad = AuxiliaryLoadedTable.unknown

    /// 用于识别「当前线程已在宿主队列上」，避免重入 `queue.sync` 死锁。
    private static let queueMarker = DispatchSpecificKey<UInt8>()

    /// 注入式设计：纯测试用 fake backend，生产用 `RustHostBridgeFFI` 的便利初始化器。
    public init(config: HostConfig, queue: DispatchQueue, backend: HostBackend) {
        self.config = config
        self.queue = queue
        self.backend = backend
        queue.setSpecific(key: Self.queueMarker, value: 1)
    }

    deinit {
        // 不能在 deinit 的转义闭包里捕获 self，先取出后端引用。
        let backend = self.backend
        performOnQueue { backend.destroy() }
    }

    /// 推进一次按键，返回该次调用的帧快照。
    ///
    /// 返回 `nil` 表示入口返回了非 `OK` 状态（调用方**不得消费**该按键，§6.3）。
    /// 帧级错误通过 ``FrameSnapshot/error`` 表达，仍在返回值内。
    ///
    /// 宿主私有事件（``SemanticEvent/passthrough`` / ``candidateCollapse`` /
    /// ``candidateExpand``）没有 `LX_EV_*` 标签，**绝不允许**进入 backend；正常
    /// 由 `InputController` 在路由层拦截，此处是防御性第二道闸门，返回 `nil`。
    public func process(_ event: SemanticEvent) -> FrameSnapshot? {
        guard event.isFFIEncodable else { return nil }
        return performOnQueue { try? backend.process(event) }
    }

    public func process(_ event: SemanticEvent, selectionIntent: SelectionIntent) -> FrameSnapshot? {
        guard event.isFFIEncodable else { return nil }
        return performOnQueue { try? backend.process(event, selectionIntent: selectionIntent) }
    }

    @discardableResult
    public func finishSelection(token: UInt64, accepted: Bool) throws -> UInt32 {
        try performOnQueue { try backend.finishSelection(token: token, accepted: accepted) }
    }

    public func utilities(_ command: UtilityCommand, context: UtilityContext) throws -> UtilityUpdateSnapshot {
        try performOnQueue { try backend.utilities(command, context: context) }
    }

    public func selectL2Candidate(tokenID: UInt64, generation: UInt64, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        try performOnQueue { try backend.selectL2Candidate(tokenID: tokenID, generation: generation, selectionIntent: selectionIntent) }
    }

    public func selectL2PromotionTarget(generation: UInt64, displayRevision: UInt64, stableID: UInt64,
                                       selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        try performOnQueue {
            try backend.selectL2PromotionTarget(generation: generation, displayRevision: displayRevision,
                                                 stableID: stableID, selectionIntent: selectionIntent)
        }
    }

    /// 持久化学习状态；失败抛 ``BridgeError``。
    public func persist() throws {
        try performOnQueue { try backend.persist() }
    }

    public func setStatisticsDay(_ day: UInt32) throws {
        try performOnQueue { try backend.setStatisticsDay(day) }
    }

    public func setLearningDay(_ day: UInt32) throws {
        try performOnQueue { try backend.setLearningDay(day) }
    }

    public func recordEnglishExposure(generation: UInt64, word: String) throws {
        try performOnQueue { try backend.recordEnglishExposure(generation: generation, word: word) }
    }

    public func recordTextCommit(_ text: String, kind: UInt32) throws {
        try performOnQueue { try backend.recordTextCommit(text, kind: kind) }
    }

    public func observeExpressionOutput(receiptID: UInt64, generation: UInt64, fieldScope: UInt64, nowMs: UInt64, verified: Bool) throws {
        try performOnQueue { try backend.observeExpressionOutput(receiptID: receiptID, generation: generation, fieldScope: fieldScope, nowMs: nowMs, verified: verified) }
    }

    public func clearExpressionMemory() throws {
        try performOnQueue { try backend.clearExpressionMemory() }
    }

    public func statistics(on day: UInt32) throws -> StatisticsSnapshot {
        try performOnQueue { try backend.statistics(on: day) }
    }

    public func statistics() throws -> StatisticsSnapshot {
        try performOnQueue { try backend.statistics() }
    }

    public func maintain(nowMs: UInt64) -> FrameSnapshot? {
        performOnQueue { try? backend.maintain(nowMs: nowMs) }
    }

    /// 设置候选视图。
    public func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        try performOnQueue { try backend.setView(expectedGeneration: expectedGeneration, start: start, highlight: highlight) }
    }

    /// 切换输入方案（settings UI Task 6）；失败抛 ``BridgeError``，调用方保留旧帧。
    ///
    /// 整个 setter → `lx_host_current_frame` 序列在本 bridge 的串行 queue 上完成，
    /// 因此满足 ABI 的「同一 handle 连续调用」契约；不要绕过本类型直接持有后端并发调用。
    public func isWubi86Ready() throws -> Bool {
        try performOnQueue { try backend.isWubi86Ready() }
    }

    public func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32) throws -> FrameSnapshot {
        try performOnQueue {
            try backend.selectWubiChecked(sessionID: sessionID, generation: generation, index: index)
        }
    }

    /// 与 ``selectWubiChecked(sessionID:generation:index:)`` 一样在串行 queue 上完成，
    /// 额外带学习门禁覆盖（见协议文档）。
    public func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32, allowLearning: Bool) throws -> FrameSnapshot {
        try performOnQueue {
            try backend.selectWubiChecked(sessionID: sessionID, generation: generation, index: index, allowLearning: allowLearning)
        }
    }

    public func setScheme(_ scheme: UInt32) throws -> FrameSnapshot {
        try performOnQueue { try backend.setScheme(scheme) }
    }

    /// 切换简拼（settings UI Task 6）；失败抛 ``BridgeError``，调用方保留旧帧。
    ///
    /// 与 ``setScheme(_:)`` 一样在串行 queue 上完成 setter + 取帧的连续两步。
    public func setJianpin(_ enabled: Bool) throws -> FrameSnapshot {
        try performOnQueue { try backend.setJianpin(enabled) }
    }

    /// 重新加载基础词库与扩展词库；只替换 Rust 后端句柄，不重启输入法进程。
    public func reloadDictionaries(_ config: HostConfig) throws -> FrameSnapshot {
        try performOnQueue {
            // 热替换可能换掉句柄，新句柄没有码表。
            auxiliaryLoad = .unknown
            return try backend.reloadDictionaries(config)
        }
    }

    /// 运行时调优能力（settings UI Task 7）：透传后端探测结果。
    public var runtimeCapabilities: HostRuntimeCapabilities {
        performOnQueue { backend.runtimeCapabilities() }
    }

    /// 运行时切换每页候选数（Task 7）；未导出该符号时抛 ``BridgeError``。
    public func setPageSize(_ pageSize: UInt32) throws -> FrameSnapshot {
        try performOnQueue { try backend.setPageSize(pageSize) }
    }

    public func setSelectionThreshold(_ threshold: UInt32) throws {
        try performOnQueue { try backend.setSelectionThreshold(threshold) }
    }

    /// 运行时安装模糊音掩码（Task 7）；未导出该符号时抛 ``BridgeError``。
    public func setFuzzyMask(_ mask: UInt32) throws -> FrameSnapshot {
        try performOnQueue { try backend.setFuzzyMask(mask) }
    }

    /// 查询候选切片。
    public func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        try performOnQueue { try backend.querySlice(expectedGeneration: expectedGeneration, start: start, limit: limit) }
    }

    /// 选择一枚已发布 L2 token 并上屏（普通候选提交）。
    ///
    /// 与其它帧入口一样在宿主串行 queue 上完成；失败抛 ``BridgeError``
    ///（stale 由调用方判定并保留旧帧）。成功返回已深拷贝的帧。
    public func selectL2Candidate(tokenID: UInt64, generation: UInt64) throws -> FrameSnapshot {
        try performOnQueue {
            try backend.selectL2Candidate(tokenID: tokenID, generation: generation)
        }
    }

    /// 在同一宿主队列上连续执行一个后端事务。
    ///
    /// body 内部的后端调用不会被另一个 bridge 操作插入；已在队列上时复用
    /// re-entry marker，避免 shared sync 递归死锁。
    public func withBackendTransaction<T>(_ body: (any HostBackend) throws -> T) rethrows -> T {
        try performOnQueue { try body(backend) }
    }

    /// 安全输入下关闭学习（spec §7.3）。
    public func setLearningEnabled(_ enabled: Bool) {
        performOnQueue { backend.setLearningEnabled(enabled) }
    }

    /// Wubi privacy transitions may revoke the currently displayed candidate identities.
    public func setLearningEnabledAndReadFrame(_ enabled: Bool) throws -> FrameSnapshot? {
        try performOnQueue { try backend.setLearningEnabledAndReadFrame(enabled) }
    }

    /// 上报真实首行 L1 条数；整个调用在宿主串行 queue 上完成。
    ///
    /// 返回 `false` 表示 Rust 拒绝（generation 陈旧 / count 非法 / 后端不支持）。
    /// 拒绝是正常结果：不改 generation、不清引擎状态，调用方不得据此自愈或重试循环。
    public func setFirstRowCount(generation: UInt64, firstRowCount: UInt32) -> Bool {
        performOnQueue { backend.setFirstRowCount(generation: generation, firstRowCount: firstRowCount) }
    }

    /// 读取 promoted L2 视图（`nil` = 无 promotion / generation 陈旧 / 后端不支持）。
    /// 只读 getter：不执行重排、不改 generation、不激活任何配置。
    public func promotionView(generation: UInt64) -> PromotionView? {
        performOnQueue { backend.promotionView(generation: generation) }
    }

    // MARK: - L2 promotion

    /// 读取 promotion readiness；`nil` = 无 readiness / generation 陈旧 / 后端不支持。
    public func l2PromotionReadiness(generation: UInt64) -> L2PromotionReadiness? {
        performOnQueue { backend.l2PromotionReadiness(generation: generation) }
    }

    /// 应用 pending promotion；Rust 拒绝时零副作用并抛 ``BridgeError``。
    public func applyL2Promotion(
        generation: UInt64,
        displayRevision: UInt64,
        stableID: UInt64
    ) throws -> FrameSnapshot {
        try performOnQueue {
            try backend.applyL2Promotion(
                generation: generation,
                displayRevision: displayRevision,
                stableID: stableID
            )
        }
    }

    /// 读取已安装投影快照；`nil` = 本 generation 无已安装投影。只读。
    public func l2PromotionSnapshot(generation: UInt64) -> L2PromotionSnapshot? {
        performOnQueue { backend.l2PromotionSnapshot(generation: generation) }
    }

    /// 按 `(displayRevision, stableID)` 选择投影槽位；Rust 侧校验失败零副作用并抛错。
    public func selectL2PromotionTarget(
        generation: UInt64,
        displayRevision: UInt64,
        stableID: UInt64
    ) throws -> FrameSnapshot {
        try performOnQueue {
            try backend.selectL2PromotionTarget(
                generation: generation,
                displayRevision: displayRevision,
                stableID: stableID
            )
        }
    }

    /// 该按键是否应被宿主消费（Track A `lx_host_can_accept_input_key`）。
    /// fail-closed：后端未接入该 ABI 时恒为 `false`。
    public func canAcceptInputKey(_ key: UInt8) -> Bool {
        performOnQueue { backend.canAcceptInputKey(key) }
    }

    /// 清除学习统计与上下文（保留用户词条）；失败抛 ``BridgeError``，旧帧不变。
    public func clearLearningStatistics() throws -> FrameSnapshot {
        try performOnQueue { try backend.clearLearningStatistics() }
    }

    /// 清空个人表达与近期表达记忆；不删除旧词库或其它统计。
    public func clearPersonalExpressions() throws -> FrameSnapshot {
        try performOnQueue { try backend.clearPersonalExpressions() }
    }

    // MARK: - 辅助码

    /// 应用辅助码设置；Rust 未发布新帧时返回 nil。
    public func setAuxiliaryConfig(_ config: AuxiliaryConfig) throws -> FrameSnapshot? {
        try performOnQueue { try backend.setAuxiliaryConfig(config) }
    }

    /// 装载 / 卸载辅助码表。
    public func loadAuxiliaryTable(path: String?, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        try performOnQueue {
            auxiliaryLoad = .unknown
            return try backend.loadAuxiliaryTable(path: path, rule: rule)
        }
    }

    /// 应用辅助码运行时状态：先写配置，再装载选定的码表。规则：
    /// - 总开关与注释都关闭 ⇒ 卸载，且不解析码表（`table` 不求值）。
    /// - 已装载同一张表 ⇒ 不调用装载 ABI，组合、候选与 generation 不变。
    /// - 任何一步失败 ⇒ 先卸载旧表，再上抛原因（L1 不受影响，不换用别的表）。
    ///
    /// Rust 的 `lx_host_load_auxiliary_table` 在解析失败时按 ABI 契约**原子保留**旧表
    ///（供直接调用 ABI 的调用方使用），因此平台层必须自己卸载。
    ///
    /// 比较、装载或卸载与记录在同一次队列操作内完成，``reloadDictionaries(_:)`` 插不进来。
    public func applyAuxiliaryRuntime(
        config: AuxiliaryConfig,
        table: @autoclosure () throws -> AuxiliaryTableResolution
    ) throws {
        // 解析码表要读文件并计算摘要，放在进入宿主队列之前。
        var resolution: Result<AuxiliaryTableResolution, any Error>?
        if config.enabled || config.showAnnotations { resolution = Result { try table() } }
        try performOnQueue {
            do {
                _ = try backend.setAuxiliaryConfig(config)
                switch try resolution?.get() {
                case nil:
                    try unloadAuxiliaryRuntime()
                case let .unavailable(_, reason):
                    throw AuxiliaryTableLibraryError.unavailable(reason)
                case let .available(item):
                    guard auxiliaryLoad != .table(item) else { return }
                    _ = try loadAuxiliaryTable(path: item.tableURL.path, rule: item.manifest.wordRule)
                    auxiliaryLoad = .table(item)
                }
            } catch {
                try? unloadAuxiliaryRuntime()
                throw error
            }
        }
    }

    /// 卸载本宿主的码表；已经卸载时不调用 ABI。
    func unloadAuxiliaryRuntime() throws {
        try performOnQueue {
            guard auxiliaryLoad != .nothing else { return }
            _ = try loadAuxiliaryTable(path: nil, rule: .none)
            auxiliaryLoad = .nothing
        }
    }

    /// 预览辅助码表（无副作用）。
    public func inspectAuxiliaryTable(path: String, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        try performOnQueue { try backend.inspectAuxiliaryTable(path: path, rule: rule) }
    }

    /// 读取辅助码侧视图；代数不符时返回 nil。
    public func auxiliaryView(expectedGeneration: UInt64) throws -> AuxiliaryView? {
        try performOnQueue { try backend.auxiliaryView(expectedGeneration: expectedGeneration) }
    }

    /// 后端是否导出辅助码 ABI。
    public var auxiliarySupported: Bool {
        performOnQueue { backend.auxiliarySupported }
    }

    /// 在宿主队列上同步执行；若已在队列上则直接执行（避免死锁）。
    private func performOnQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: Self.queueMarker) != nil {
            return try body()
        }
        return try queue.sync(execute: body)
    }
}
