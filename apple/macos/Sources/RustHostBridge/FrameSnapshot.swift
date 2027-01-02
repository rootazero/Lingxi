import Foundation

/// 预编辑段（`lx_preedit`，§14.1）。
///
/// `kind` 决定它是否写入文档：
/// - ``Kind/committed``：**绝不能**送入 `setMarkedText`，只能走提交通道（§7.1）；
/// - ``Kind/pending`` / ``Kind/raw``：作为 marked text（带下划线）显示。
public struct PreeditSegment: Equatable, Sendable {
    public enum Kind: UInt32, Sendable {
        case committed = 0
        case pending = 1
        case raw = 2
    }

    public let text: String
    public let kind: Kind

    public init(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
    }
}

/// 候选词条（`lx_candidate`，§14.1）。
///
/// `kind` / `source` 使用冻结值；Track A 只有 `static` / `owned` 两种来源。
public struct CandidateItem: Equatable, Sendable {
    public enum Kind: UInt32, Sendable {
        case sentence = 0
        case word = 1
        case char = 2
        case raw = 3
        case completion = 4
        /// 本地 emoji 候选（`LX_CAND_KIND_EMOJI`）；普通可选候选，绝不带英文 flag。
        case emoji = 5
        /// Confirmed local expression; selected through the ordinary L1 generation/index route.
        case personalExpression = 6
        /// Host-snapshotted date/calculator candidate, never dictionary learning evidence.
        case utility = 7
        case wubi86 = 8
    }

    public enum Source: UInt32, Sendable {
        case `static` = 0
        case owned = 1
    }

    public let text: String
    /// 该候选对应的按键宽度（用于选择键提示）。
    public let keySpan: Int
    public let kind: Kind
    public let source: Source
    /// 候选 ABI flags。
    ///
    /// 本模块刻意不依赖 `CLingxiTrackA`，因此数值在此重新声明；
    /// `FFIBridgeTests` 会断言它与 `LX_CAND_FLAG_*` 一致。
    public enum Flag {
        public static let english: UInt32 = 1
    }

    /// Candidate ABI flags. `LX_CAND_FLAG_ENGLISH` is the only defined bit today.
    public let flags: UInt32
    public var isEnglish: Bool { flags & Flag.english != 0 }

    /// 本帧该候选的辅助码注释（来自 ``AuxiliaryView`` 的逐行注释）。
    ///
    /// 纯展示元数据：`nil` / 空串表示没有注释；**绝不**进入 ``text``、提交文本、
    /// 按键跨度、无障碍提交文本或候选身份。
    public let auxiliaryCode: String?

    /// 面板展示文本：候选正文 + 可选弱化注释。
    ///
    /// 只有面板渲染使用它；``text`` 保持为可提交的规范文本。
    public var displayText: String {
        guard let auxiliaryCode, !auxiliaryCode.isEmpty else { return text }
        return "\(text) [\(auxiliaryCode)]"
    }

    public init(
        text: String, keySpan: Int, kind: Kind, source: Source, flags: UInt32 = 0,
        auxiliaryCode: String? = nil
    ) {
        self.text = text
        self.keySpan = keySpan
        self.kind = kind
        self.source = source
        self.flags = flags
        self.auxiliaryCode = auxiliaryCode
    }

    /// 附加 / 替换辅助码注释（其余字段不变）。
    public func withAuxiliaryCode(_ value: String?) -> CandidateItem {
        CandidateItem(
            text: text,
            keySpan: keySpan,
            kind: kind,
            source: source,
            flags: flags,
            auxiliaryCode: value
        )
    }
}

/// 帧携带的错误信息（`lx_frame` 的 error_* 字段，§14.1）。
public struct FrameError: Equatable, Sendable {
    public let stage: UInt32
    public let code: UInt32
    public let recoverable: Bool
    public let userVisible: Bool
    public let detail: String

    public init(stage: UInt32, code: UInt32, recoverable: Bool, userVisible: Bool, detail: String) {
        self.stage = stage
        self.code = code
        self.recoverable = recoverable
        self.userVisible = userVisible
        self.detail = detail
    }
}

/// 一次 `lx_host_process` / `lx_host_maintain` 返回的完整帧快照。
///
/// 这是宿主侧的值类型镜像；Task 3 只建立字段契约，解码在 Task 4 接入。
/// `error == nil` 表示 status OK —— 宿主**只**在这种情况下消费按键（§6.3）。
public struct FrameSnapshot: Equatable, Sendable {
    public let generation: UInt64
    public let sessionId: UInt64
    public let preedit: [PreeditSegment]
    public let candidates: [CandidateItem]
    /// 候选窗口起点（FFI 持有的展示层状态，供面板计算绝对下标）。
    public let windowStart: UInt32
    /// 当前高亮候选的**绝对**候选下标（§7.4 / §8）。
    /// 展示时必须转成窗口内相对行号（``highlightedRow``）；不能与相对行号直接比较。
    public let highlight: UInt32
    /// `lx_host_display_pinyin` 的 owned 副本（remaining keys 的标准拼音，无空格）。
    ///
    /// `nil` 表示本帧没有可用的展示拼音（例如不提供 getter 的旧后端）：此时
    /// ``panelEchoText`` 回退到 `preedit` 原始段，行为与此前一致。真实后端总是
    /// 在深拷贝帧之后立即复制 getter 字节；`""` 表示 getter 成功且剩余键为空。
    public let displayPinyin: String?

    /// 送入 `setMarkedText` 的文本：**只**含 Pending / Raw。
    /// Committed 段只能用于面板内联回显，绝不能作为 marked text（§7.1）。
    ///
    /// 双拼下原始 `preedit` 是按键序列（`hcde`），但 v2.0 §5.2 / §5.3 要求显示
    /// `display_pinyin`（小鹤方案下 `hcde → haode`）。回车 / 选词仍是 raw_input；
    /// 本 getter 只影响宿主 preedit，绝不会被上屏路径读到。
    ///
    /// getter 不可用（`displayPinyin == nil`，旧后端）时回退到原始 preedit 拼接，
    /// 保持回归期兼容。
    public var markedText: String {
        if let displayPinyin {
            return displayPinyin
        }
        return preedit.filter { $0.kind != .committed }.map(\.text).joined()
    }

    /// 面板内联回显文本。
    ///
    /// 优先使用「Committed 段原文 + 剩余键展示拼音」：已上屏的部分只在 `preedit`
    /// 的 committed 段里，剩余键由 `displayPinyin` 提供规范化拼音。getter 不可用
    /// （`displayPinyin == nil`，旧后端）时回退到全部 `preedit` 段拼接，保持旧行为。
    public var panelEchoText: String {
        let committed = preedit.filter { $0.kind == .committed }.map(\.text).joined()
        let base = displayPinyin.map { committed + $0 } ?? preedit.map(\.text).joined()
        return base + (auxiliarySegment ?? "")
    }

    /// 已输入辅助码但没有候选匹配；面板据此显示“无匹配候选”。
    public var matchesNothing: Bool {
        guard candidates.isEmpty, let auxiliaryView else { return false }
        return auxiliaryView.isActive && !auxiliaryView.code.isEmpty
    }

    /// 高亮候选在 `candidates` 内的相对行号（§7.4 / §8）。
    ///
    /// `highlight` 是**绝对**候选下标，必须减去 `windowStart` 才能与本窗口的行号比较。
    /// 无符号下溢（`highlight < windowStart`）或越界（≥ 候选数）时返回 `nil`，
    /// 表示本帧没有可高亮的行。
    public var highlightedRow: Int? {
        guard !candidates.isEmpty, highlight >= windowStart else { return nil }
        let relative = highlight - windowStart
        guard relative < UInt32(candidates.count) else { return nil }
        return Int(relative)
    }

    /// 本窗口内的相对行 `row` 是否为当前高亮行。
    public func isHighlighted(row: Int) -> Bool {
        highlightedRow == row
    }

    /// 非空时表示本帧有已提交文本（唯一写入文档的通道，§7.1）。
    public let commit: String?
    public let selectionToken: UInt64
    public let hasMore: Bool
    public let truncated: Bool
    public let persistHint: UInt32
    public let error: FrameError?

    /// 本帧已安装的 L2 promotion 投影快照（`lx_host_l2_promotion_snapshot`）。
    ///
    /// `nil` 表示本帧**没有**已安装投影（Rust 返回 stale / 无 projection），此时
    /// 候选表就是纯 L1 基线。后端只有在 getter 成功且严格解码通过后才填充此字段；
    /// stale / malformed 一律抛错，绝不把 L2 token 帧降级伪装成普通 L1 可选帧。
    ///
    /// 只读：持有本字段**不**授予执行权；每次 select 都由 Rust 重跑
    /// `(displayRevision, stableID)` 与完整 stamp 校验。
    public let promotionSnapshot: L2PromotionSnapshot?

    /// 本帧的辅助码侧视图（`lx_host_auxiliary_view` 的深拷贝结果）。
    ///
    /// 只有在视图严格匹配本帧（代数 / 窗口起点 / 行数 / 注释数）且解码成功后才填充；
    /// `nil` 表示该帧没有可用辅助视图，候选 ``CandidateItem/auxiliaryCode`` 全为 nil。
    public let auxiliaryView: AuxiliaryView?

    /// 面板专用的辅助段文本（引导符 + 当前码，例如 `;kf`）。
    ///
    /// 只在辅助态激活时非 nil；**只**用于候选面板的组合区回显，绝不进入
    /// 面板专用；绝不进入 ``markedText``、``commit`` 或候选 ``CandidateItem/text``。
    public let auxiliarySegment: String?

    public init(
        generation: UInt64,
        sessionId: UInt64,
        preedit: [PreeditSegment],
        candidates: [CandidateItem],
        windowStart: UInt32 = 0,
        highlight: UInt32 = 0,
        displayPinyin: String? = nil,
        commit: String?,
        selectionToken: UInt64 = 0,
        hasMore: Bool,
        truncated: Bool,
        persistHint: UInt32,
        error: FrameError?,
        promotionSnapshot: L2PromotionSnapshot? = nil,
        auxiliaryView: AuxiliaryView? = nil,
        auxiliarySegment: String? = nil
    ) {
        self.generation = generation
        self.sessionId = sessionId
        self.preedit = preedit
        self.candidates = candidates
        self.windowStart = windowStart
        self.highlight = highlight
        self.displayPinyin = displayPinyin
        self.commit = commit
        self.selectionToken = selectionToken
        self.hasMore = hasMore
        self.truncated = truncated
        self.persistHint = persistHint
        self.error = error
        self.promotionSnapshot = promotionSnapshot
        self.auxiliaryView = auxiliaryView
        self.auxiliarySegment = auxiliarySegment
    }

    /// 把深拷贝完成的帧补上展示拼音（getter 字节已由后端复制）。
    public func withDisplayPinyin(_ value: String?) -> FrameSnapshot {
        FrameSnapshot(
            generation: generation,
            sessionId: sessionId,
            preedit: preedit,
            candidates: candidates,
            windowStart: windowStart,
            highlight: highlight,
            displayPinyin: value,
            commit: commit,
            selectionToken: selectionToken,
            hasMore: hasMore,
            truncated: truncated,
            persistHint: persistHint,
            error: error,
            promotionSnapshot: promotionSnapshot,
            auxiliaryView: auxiliaryView,
            auxiliarySegment: auxiliarySegment
        )
    }

    /// 把深拷贝完成的帧补上已安装投影快照（其余字段不变）。
    public func withPromotionSnapshot(_ value: L2PromotionSnapshot?) -> FrameSnapshot {
        FrameSnapshot(
            generation: generation,
            sessionId: sessionId,
            preedit: preedit,
            candidates: candidates,
            windowStart: windowStart,
            highlight: highlight,
            displayPinyin: displayPinyin,
            commit: commit,
            selectionToken: selectionToken,
            hasMore: hasMore,
            truncated: truncated,
            persistHint: persistHint,
            error: error,
            promotionSnapshot: value,
            auxiliaryView: auxiliaryView,
            auxiliarySegment: auxiliarySegment
        )
    }

    /// 把深拷贝完成的帧补上辅助码侧视图与逐候选注释（其余字段不变）。
    ///
    /// 视图必须严格匹配本帧（``AuxiliaryView/matches(frame:)``）：过期 / 错位视图
    /// 一律丢弃，绝不沿用旧标签（注释错位比没有注释更糟）。匹配时把绝对下标
    /// `windowStart + i` 的注释写进对应候选的 ``CandidateItem/auxiliaryCode``，
    /// 并把「引导符 + 码」作为面板专用 ``auxiliarySegment`` 附上。
    public func withAuxiliaryView(_ value: AuxiliaryView?) -> FrameSnapshot {
        guard let value, value.matches(frame: self) else {
            return FrameSnapshot(
                generation: generation,
                sessionId: sessionId,
                preedit: preedit,
                candidates: candidates,
                windowStart: windowStart,
                highlight: highlight,
                displayPinyin: displayPinyin,
                commit: commit,
                selectionToken: selectionToken,
                hasMore: hasMore,
                truncated: truncated,
                persistHint: persistHint,
                error: error,
                promotionSnapshot: promotionSnapshot,
                auxiliaryView: nil,
                auxiliarySegment: nil
            )
        }
        let annotated = candidates.enumerated().map { offset, item in
            item.withAuxiliaryCode(value.annotation(forAbsoluteIndex: windowStart + UInt32(offset)))
        }
        let segment: String?
        if value.isActive {
            segment = String(UnicodeScalar(value.trigger)) + value.code
        } else {
            segment = nil
        }
        return FrameSnapshot(
            generation: generation,
            sessionId: sessionId,
            preedit: preedit,
            candidates: annotated,
            windowStart: windowStart,
            highlight: highlight,
            displayPinyin: displayPinyin,
            commit: commit,
            selectionToken: selectionToken,
            hasMore: hasMore,
            truncated: truncated,
            persistHint: persistHint,
            error: error,
            promotionSnapshot: promotionSnapshot,
            auxiliaryView: value,
            auxiliarySegment: segment
        )
    }
}
