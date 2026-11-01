// UserHistoryContext.swift
// UserHistoryContext.swift
//
// 已确认上屏文本的本地短期历史（内存 + 持久化文件）。
//
// 目的：给 L2 提供**语义上下文**（同音歧义、专名/术语消歧），只读取已经由平台
// 回执核实过的自有写入文本；绝不生成整句、绝不复述上下文之外的输入。
//
// 持久化策略：
// - 内存为主：entries 保留在内存，L2 请求直接读取（零延迟）
// - 文件备份：~/Library/Application Support/Lingxi/user_history.jsonl
// - 异步写入：每次 append 成功后异步追加文件，不阻塞输入或 L2 请求
// - 启动加载：从文件加载最近 500 条或最近 24 小时的记录
//
// 预算（低 CPU / 低 token）：
// - 最多 16 个完整段；总 UTF-8 1024 bytes；单段 UTF-8 1024 bytes。
// - 单段超上限整段丢弃，绝不截断；总预算超限从最旧的完整段淘汰。
// - TTL 300 s（用宿主事件时间，不读 wall clock）：过期段在读取时丢弃。
// - 每次提交只处理本次文本，不做 O(历史) 扫描，也不按击键触发。
//
// 段语义：连续提交并入当前开放段；已提交文本末尾由 ``SentenceBoundaryClassifier``
// 判定为句末时关闭该段，下一次提交开启新段。这样 Rust 看到的是"若干完整短句/整句"，
// 而不是逐词碎片。

import AIHostBridge
import Foundation
import HostSupport

struct UserHistoryContext: Equatable {
    /// 宿主本地窗口（Rust 请求窗口更小：8 段 / 512 bytes，由 Rust 自行整段取舍）。
    static let maxSegments = 16
    static let maxTotalBytes = 1024
    static let maxSegmentBytes = 1024
    static let ttlMilliseconds: UInt64 = 300_000

    private struct Segment: Equatable {
        let segmentID: UInt64
        var text: String
        var lastEventMilliseconds: UInt64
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
    private var recentReceipts: [ReceiptKey] = []

    private var stored: [Segment] = []
    private var nextSegmentID: UInt64 = 1
    /// 最后一段是否仍可继续并入（尚未遇到句末）。
    private var openSegment = false
    private let persists: Bool

    init(persist: Bool = true) { self.persists = persist }

    var isEmpty: Bool { stored.isEmpty }
    var segmentCount: Int { stored.count }
    var totalBytes: Int { stored.reduce(0) { $0 + $1.text.utf8.count } }
    /// 测试/诊断：时间正序的段文本（只读）。
    var segmentTexts: [String] { stored.map(\.text) }

    /// 从持久化文件加载历史记录到内存（启动时调用）
    static func loadFromFile(path: String? = nil,
                             config: UserHistoryPersistence.Config = UserHistoryPersistence.configFromStoredConfiguration(),
                             wallNow: TimeInterval = Date().timeIntervalSince1970,
                             eventNow: UInt64) -> UserHistoryContext {
        var context = UserHistoryContext()
        let entries = UserHistoryPersistence.load(at: path, now: wallNow, config: config)

        // 将文件记录转换为 Segment（合并相同 timestamp 的连续记录）
        var currentSegment: UserHistoryContext.Segment?
        for entry in entries {
            let ageMilliseconds = (wallNow - entry.timestamp) * 1000
            guard ageMilliseconds >= 0,
                  ageMilliseconds.isFinite,
                  ageMilliseconds <= Double(eventNow) else { continue }
            let eventMilliseconds = eventNow - UInt64(ageMilliseconds)

            if let segment = currentSegment {
                // 时间戳相同且段未关闭：合并
                if segment.lastEventMilliseconds == eventMilliseconds {
                    currentSegment!.text += entry.text
                } else {
                    // 不同时间戳：关闭当前段，开启新段
                    context.stored.append(segment)
                    currentSegment = UserHistoryContext.Segment(
                        segmentID: context.nextSegmentID,
                        text: entry.text,
                        lastEventMilliseconds: eventMilliseconds
                    )
                    context.nextSegmentID &+= 1
                }
            } else {
                // 第一个段
                currentSegment = UserHistoryContext.Segment(
                    segmentID: context.nextSegmentID,
                    text: entry.text,
                    lastEventMilliseconds: eventMilliseconds
                )
                context.nextSegmentID &+= 1
            }
        }

        // 添加最后一个段
        if let segment = currentSegment {
            context.stored.append(segment)
            context.openSegment = true  // 假设最后一个段是开放的
        }

        // 持久化文件可能来自旧版本或历史测试，加载后仍必须服从 L2 的内存预算。
        // 超大段整段丢弃，再从最旧端淘汰完整段，避免无效上下文使 ContextChanged 被 Rust 拒绝。
        context.stored.removeAll { $0.text.utf8.count > Self.maxSegmentBytes }
        context.openSegment = !context.stored.isEmpty
        context.enforceBounds()

        return context
    }

    mutating func clear() {
        stored.removeAll(keepingCapacity: false)
        recentReceipts.removeAll(keepingCapacity: false)
        openSegment = false
    }

    /// A native editing boundary closes the segment without inventing a receipt or text.
    mutating func closeSegment() { openSegment = false }

    /// 仅接受已核实（非空且与 receipt 文本一致）的上屏回执。
    /// `receipt == nil`、空文本、secure 路径（根本不产生 receipt）或超单段上限一律忽略。
    mutating func append(text: String, receipt: OwnCommitReceipt?, now: UInt64) {
        expire(now: now)
        guard let receipt, receipt.text == text, !text.isEmpty,
              text.utf8.count <= Self.maxSegmentBytes
        else { return }

        let receiptKey = ReceiptKey(receipt)
        guard !recentReceipts.contains(receiptKey) else { return }
        recentReceipts.append(receiptKey)
        if recentReceipts.count > Self.maxTrackedReceipts {
            recentReceipts.removeFirst()
        }

        if openSegment, let last = stored.last {
            let merged = last.text.utf8.count + text.utf8.count
            if merged > Self.maxSegmentBytes {
                // 单段超上限：整段丢弃，绝不截断。本次提交随该段一同丢弃。
                stored.removeLast()
                openSegment = false
                enforceBounds()
                return
            }
            stored[stored.count - 1].text += text
            stored[stored.count - 1].lastEventMilliseconds = now
            closeIfSentenceEnded(in: stored[stored.count - 1].text)
        } else {
            stored.append(Segment(segmentID: nextSegmentID, text: text, lastEventMilliseconds: now))
            nextSegmentID &+= 1
            openSegment = true
            closeIfSentenceEnded(in: text)
        }
        enforceBounds()

        // 异步持久化到文件；内存测试与非持久化调用方显式禁用。
        guard persists else { return }
        UserHistoryPersistence.append(entry: UserHistoryPersistence.Entry(
            timestamp: Date().timeIntervalSince1970,
            text: text,
            receipt: receipt
        ))
    }

    /// 时间正序输出；读取时执行 TTL 淘汰，不产生截断。
    mutating func record(now: UInt64) -> AIContextRecord {
        expire(now: now)
        let openID = openSegment ? stored.last?.segmentID : nil
        stored.removeAll { !InputPrivacyPolicy.sensitiveKinds(in: $0.text).isEmpty }
        if stored.isEmpty || stored.last?.segmentID != openID {
            openSegment = false
        }
        return AIContextRecord(segments: stored.map {
            AIContextSegment(segment_id: $0.segmentID, text: $0.text)
        })
    }

    // MARK: - 内部

    private mutating func closeIfSentenceEnded(in mergedText: String) {
        guard let last = mergedText.last else { return }
        let rawASCIIContext = String(mergedText.dropLast())
        if last.isWhitespace || last.unicodeScalars.allSatisfy({ CharacterSet.punctuationCharacters.contains($0) })
            || SentenceBoundaryClassifier.classify(last, rawASCIIContext: rawASCIIContext) != nil {
            openSegment = false
        }
    }

    /// 只淘汰最旧的**完整**段；当前开放段永远保留（其自身受单段/总预算约束）。
    private mutating func enforceBounds() {
        while stored.count > Self.maxSegments || totalBytes > Self.maxTotalBytes {
            let evictable = stored.count - (openSegment ? 1 : 0)
            guard evictable > 0 else { break }
            stored.removeFirst()
        }
    }

    private mutating func expire(now: UInt64) {
        guard !stored.isEmpty else { return }
        let openID = openSegment ? stored.last?.segmentID : nil
        stored.removeAll { segment in
            segment.lastEventMilliseconds <= now
                && now - segment.lastEventMilliseconds >= Self.ttlMilliseconds
        }
        if openSegment, stored.last?.segmentID != openID { openSegment = false }
    }
}
