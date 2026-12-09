// UserHistoryContext.swift
//
// 近期上屏（已回读核实）的本地短期历史：只作为 L2 的**语义上下文**，不生成整句。
//
// 设计依据：`docs/superpowers/specs/2026-12-09-l2-typing-context-design.md`
// （生产数据和生命周期 1-5）与
// `docs/superpowers/plans/2026-12-09-l2-typing-context.md`（任务 1）。
//
// 生命周期要点：
// - 只接受宿主自己写入、并用 `OwnCommitReceipt.verify` 回读核实的上屏（UTF-8 逐字节相等）。
// - 按 `sessionId` / activation / 客户端 token 绑定同一编辑目标；UTF-16 范围必须与链尾相接。
// - 原始回车、粘贴、语音、L2/续写上屏与失败提交打断连续链（`breakChain()`）。
// - 敏感文本（验证码、令牌、支付卡）一旦命中：立即撤销线上上下文并清空开放段。
// - TTL 300 s（宿主事件时钟）；窗口为 8 段 / 512 UTF-8 字节，只取**完整**回执，绝不截断。
// - 生产激活只建立空快照；磁盘文件不参与生产推理（历史文件读取仅保留为旧格式兼容入口，
//   持久化写入由后续任务接管）。

import AIHostBridge
import Foundation
import HostSupport

struct UserHistoryContext: Equatable {
    /// 生产请求窗口（与 Rust `ContextRecord::request_window` 的 8 段 / 512 字节一致）。
    static let maxSegments = 8
    static let maxTotalBytes = 512
    static let maxSegmentBytes = 512
    static let ttlMilliseconds: UInt64 = 300_000

    /// 编辑目标身份：同一目标内的提交才允许成链。
    struct Target: Equatable, Sendable {
        let session: UInt64
        let activation: UInt64
        let client: UInt64
    }

    /// 一条已核实的上屏回执（链的最小单位）。
    struct Entry: Equatable {
        let segmentID: UInt64
        let text: String
        let range: AIUtf16Span
        let timestamp: UInt64
        /// 该回执是否结束了一个语义段（句末）。
        let closed: Bool
    }

    /// 最近一次 `accept` 是否以**撤销**收场（敏感命中 / 单笔超限）：
    /// 调用方据此撤销线上上下文（而不是普通“不入链”）。
    private(set) var revoked = false

    /// 已通过敏感筛查的**关闭**语义段：持久化层（后续任务）的唯一入口。
    struct ScreenedSegment: Equatable {
        let segmentID: UInt64
        let text: String
        let receipt: OwnCommitReceipt
        let timestamp: UInt64
    }

    private struct SemanticSegment: Equatable {
        let segmentID: UInt64
        let text: String
        let bytes: Int
    }

    private struct ReceiptKey: Hashable {
        let location: UInt64
        let length: UInt64
        let text: String

        init(_ receipt: OwnCommitReceipt) {
            self.location = receipt.range.location
            self.length = receipt.range.length
            self.text = receipt.text
        }
    }

    private static let maxTrackedReceipts = 32

    /// 当前绑定的编辑目标（未绑定时为 nil）。
    private(set) var target: Target?
    private var entries: [Entry] = []
    private var nextSegmentID: UInt64 = 1
    private var recentReceipts: [ReceiptKey] = []
    /// 已筛查通过的关闭段；持久化层从这里取数据（生产不直接写盘）。
    private(set) var screenedClosedSegments: [ScreenedSegment] = []
    /// 兼容旧调用方（测试 / 旧持久化路径）；生产不再使用。
    private let persists: Bool

    init(persist: Bool = true) { self.persists = persist }

    // MARK: - 状态

    var isEmpty: Bool { entries.isEmpty }
    var entryCount: Int { entries.count }
    var totalBytes: Int { entries.reduce(0) { $0 + $1.text.utf8.count } }
    /// 测试/诊断：时间正序的回执文本（只读）。
    var segmentTexts: [String] { entries.map(\.text) }
    /// 当前链上的回执（只读）：供宿主在请求发出 / 结果使用前复核证据。
    var liveEntries: [Entry] { entries }
    /// 是否还有活的上下文（用于发送 / 发布前的失效判断）。
    var hasLiveContext: Bool { !entries.isEmpty }

    /// 最近一条到期的时间点；无上下文时为 nil。
    var expiresAt: UInt64? {
        entries.map(\.timestamp).map { $0 + Self.ttlMilliseconds }.min()
    }

    /// 绑定编辑目标；目标变化（应用切换、重新激活、客户端替换）立即清空旧链。
    mutating func bind(target: Target) {
        guard self.target != target else { return }
        self.target = target
        clear()
    }

    mutating func clear() {
        entries.removeAll(keepingCapacity: false)
        recentReceipts.removeAll(keepingCapacity: false)
        screenedClosedSegments.removeAll(keepingCapacity: false)
    }

    /// 打断连续链（原始回车、粘贴、语音、L2/续写上屏、失败提交、输入方案切换）。
    mutating func breakChain() {
        entries.removeAll(keepingCapacity: false)
        recentReceipts.removeAll(keepingCapacity: false)
    }

    /// A native editing boundary closes the current semantic segment without inventing a receipt.
    mutating func closeSegment() { /* 语义段由句末标点闭合；编辑边界不改写已核实回执。 */ }

    // MARK: - 采集

    /// 接受一条已核实的自有上屏回执。
    ///
    /// - Returns: `true` 表示该回执进入上下文链；`false` 表示被拒绝（并可能撤销旧上下文）。
    @discardableResult
    mutating func accept(_ receipt: OwnCommitReceipt, now: UInt64) -> Bool {
        expire(now: now)
        revoked = false
        let text = receipt.text
        guard !text.isEmpty else { return false }

        // 重复回执（同一位置、同一范围、同一文本）不重复入链。
        let key = ReceiptKey(receipt)
        if recentReceipts.contains(key) { return false }

        // UTF-16 相邻性：不与链尾相接说明链已被外部编辑打断。
        // 相邻性必须先于拼接筛查：不相邻的范围绝不允许被拼成一段文本。
        if let last = entries.last, last.range.location + last.range.length != receipt.range.location {
            breakChain()
        }

        // 单笔超限：不得跨过该笔倒取旧证据（当前模式走无历史路径）。
        guard text.utf8.count <= Self.maxSegmentBytes else {
            clear()
            revoked = true
            return false
        }

        // 敏感筛查：本次上屏 + 与链尾**实际连续**的拼接文本。
        let combined = (entries.last?.text ?? "") + text
        guard InputPrivacyPolicy.sensitiveKinds(in: text).isEmpty,
              InputPrivacyPolicy.sensitiveKinds(in: combined).isEmpty else {
            // 敏感命中：撤销线上上下文，后续上下文从下一笔新验证的提交重建。
            clear()
            revoked = true
            return false
        }

        // 只接受真 L1 中文确认项与白名单确定性标点；英文/数字等不进入链，
        // 且打断连续链（否则链会跨过一段非中文文本继续拼接）。
        guard Self.isAdmissible(text) else {
            breakChain()
            return false
        }

        recentReceipts.append(key)
        if recentReceipts.count > Self.maxTrackedReceipts {
            recentReceipts.removeFirst()
        }

        let closed = Self.endsSentence(text)
        let entry = Entry(segmentID: nextSegmentID, text: text, range: receipt.range,
                          timestamp: now, closed: closed)
        nextSegmentID &+= 1
        entries.append(entry)

        if closed {
            screenedClosedSegments.append(ScreenedSegment(segmentID: entry.segmentID, text: text,
                                                          receipt: receipt, timestamp: now))
        }
        return true
    }

    /// 兼容旧调用方：文本与回执一致时按 `accept` 处理。
    @discardableResult
    mutating func append(text: String, receipt: OwnCommitReceipt?, now: UInt64) -> Bool {
        guard let receipt, receipt.text == text else { return false }
        let accepted = accept(receipt, now: now)
        if accepted, persists {
            UserHistoryPersistence.append(entry: UserHistoryPersistence.Entry(
                timestamp: Date().timeIntervalSince1970,
                text: text,
                receipt: receipt
            ))
        }
        return accepted
    }

    // MARK: - 投影

    /// 按当前 provider 投影出一份 `AIContextRecord`（冻结快照；调用方不得在按键路径重复生成）。
    ///
    /// - 本地模式：距组合起点最近的**完整回执**，8 段 / 512 UTF-8 字节内；不截断。
    /// - 云端模式：最近的**完整语义段**，同一 8 段 / 512 字节约束；最新语义段超限时为空历史。
    func snapshot(mode: L2ProviderMode) -> AIContextRecord {
        switch mode {
        case .local:
            var chosen: [Entry] = []
            var bytes = 0
            for entry in entries.reversed() {
                let size = entry.text.utf8.count
                if chosen.count >= Self.maxSegments { break }
                if bytes + size > Self.maxTotalBytes { break }
                bytes += size
                chosen.append(entry)
            }
            return AIContextRecord(segments: chosen.reversed().map {
                AIContextSegment(segment_id: $0.segmentID, text: $0.text)
            })
        case .cloud:
            let segments = semanticSegments()
            guard let newest = segments.last else { return AIContextRecord(segments: []) }
            // 最新语义段本身超限时保持现行空历史行为，不回退到更旧的文本。
            guard newest.bytes <= Self.maxTotalBytes else { return AIContextRecord(segments: []) }
            var chosen: [SemanticSegment] = []
            var bytes = 0
            for segment in segments.reversed() {
                if chosen.count >= Self.maxSegments { break }
                if bytes + segment.bytes > Self.maxTotalBytes { break }
                bytes += segment.bytes
                chosen.append(segment)
            }
            return AIContextRecord(segments: chosen.reversed().map {
                AIContextSegment(segment_id: $0.segmentID, text: $0.text)
            })
        }
    }

    /// 兼容旧调用方：等价于本地模式快照 + TTL 淘汰。
    mutating func record(now: UInt64) -> AIContextRecord {
        expire(now: now)
        return snapshot(mode: .local)
    }

    // MARK: - 失效

    /// TTL 淘汰：到期（含恰好 300_000 ms）的回执不再进入发送或发布。
    mutating func expire(now: UInt64) {
        guard !entries.isEmpty else { return }
        entries.removeAll { now >= $0.timestamp + Self.ttlMilliseconds }
    }

    // MARK: - 内部

    /// 语义段分组：连续回执直到句末标点闭合。
    private func semanticSegments() -> [SemanticSegment] {
        var segments: [SemanticSegment] = []
        var currentID: UInt64?
        var currentText = ""
        for entry in entries {
            if currentID == nil { currentID = entry.segmentID }
            currentText += entry.text
            if entry.closed {
                segments.append(SemanticSegment(segmentID: currentID!, text: currentText,
                                                bytes: currentText.utf8.count))
                currentID = nil
                currentText = ""
            }
        }
        if currentID != nil {
            segments.append(SemanticSegment(segmentID: currentID!, text: currentText,
                                            bytes: currentText.utf8.count))
        }
        return segments
    }

    /// 真 L1 中文确认项与白名单确定性标点；其它（英文、数字、表情等）不进入历史链。
    static func isAdmissible(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF,
                 0x20000...0x2A6DF, 0x2A700...0x2EBEF:
                continue // CJK 汉字
            case 0x3000...0x303F, 0xFF01...0xFF65:
                continue // CJK 标点 / 全角形式
            case 0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E:
                continue // 半角确定性标点（键盘直接上屏的标点符号）
            case 0x0020:
                continue // 半角空格（上下拼接允许）
            default:
                return false
            }
        }
        return true
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        let context = String(text.dropLast())
        if last.isWhitespace
            || last.unicodeScalars.allSatisfy({ CharacterSet.punctuationCharacters.contains($0) }) {
            return true
        }
        return SentenceBoundaryClassifier.classify(last, rawASCIIContext: context) != nil
    }

    // MARK: - 旧格式读取（仅兼容；生产激活不调用）

    /// 从持久化文件加载历史记录到内存（**仅**旧格式读取兼容入口；生产激活不建立此状态）。
    static func loadFromFile(path: String? = nil,
                             config: UserHistoryPersistence.Config = UserHistoryPersistence.configFromStoredConfiguration(),
                             wallNow: TimeInterval = Date().timeIntervalSince1970,
                             eventNow: UInt64) -> UserHistoryContext {
        var context = UserHistoryContext()
        let entries = UserHistoryPersistence.load(at: path, now: wallNow, config: config)

        struct Restored {
            var id: UInt64
            var text: String
            var bytes: Int
            var timestamp: UInt64
        }
        var current: Restored?
        func flush() {
            guard let current else { return }
            // 旧格式读取只保留中文与确定性标点；英文 / 数字等不进入历史链。
            guard UserHistoryContext.isAdmissible(current.text),
                  current.text.utf8.count <= UserHistoryContext.maxSegmentBytes else { return }
            context.entries.append(
                UserHistoryContext.Entry(
                    segmentID: current.id,
                    text: current.text,
                    range: AIUtf16Span(location: 0, length: UInt64(current.text.utf16.count)),
                    timestamp: current.timestamp,
                    closed: true))
        }
        for entry in entries {
            let ageMilliseconds = (wallNow - entry.timestamp) * 1000
            guard ageMilliseconds >= 0,
                  ageMilliseconds.isFinite,
                  ageMilliseconds <= Double(eventNow) else { continue }
            let eventMilliseconds = eventNow - UInt64(ageMilliseconds)
            if var segment = current, segment.timestamp == eventMilliseconds {
                // 同一时刻的连续记录合并为一段；超限整段丢弃，不截断。
                guard segment.bytes + entry.text.utf8.count <= UserHistoryContext.maxSegmentBytes else { continue }
                segment.text += entry.text
                segment.bytes += entry.text.utf8.count
                current = segment
            } else {
                flush()
                current = Restored(id: context.nextSegmentID, text: entry.text,
                                   bytes: entry.text.utf8.count, timestamp: eventMilliseconds)
                context.nextSegmentID &+= 1
            }
        }
        flush()
        return context
    }
}
