// OwnCommitReceipt.swift
//
// Task 3 跟进 A：IMK `insertText` 不返回结果；本类型在插入后立即用客户端的插入点与回读
// 核实“这段文本确实由本输入法写入且位于插入点之前”，核实成功才产生 `AICommitProof`。
// 任一条件不满足返回 nil（fail-closed）：宿主上报 Unknown + 无 proof，绝不伪造区间。
// Apple 类型（NSRange / IMKTextInput）只在宿主侧出现；Rust 只看到 UTF-16 区间与文本。

import AIHostBridge
import Foundation
import InputMethodKit
import os.log

public struct OwnCommitReceipt: Equatable, Sendable {
    /// 与 Rust `MAX_REWRITE_BYTES` / `MAX_UTF16_UNITS` 一致（transaction.rs）。
    static let maxBytes = 4096
    static let maxUTF16Units = 4000

    public let text: String
    public let range: AIUtf16Span

    /// - Parameters:
    ///   - postInsertSelection: 插入后客户端 `selectedRange()`；必须是长度 0 的有效插入点。
    ///   - readback: 回读客户端指定区间文本（`attributedSubstring(from:)`）；不可读返回 nil。
    public static func verify(text: String, postInsertSelection: NSRange,
                       readback: (NSRange) -> String?) -> OwnCommitReceipt? {
        let units = text.utf16.count
        guard units > 0, units <= maxUTF16Units, text.utf8.count <= maxBytes else { return nil }
        guard postInsertSelection.location != NSNotFound, postInsertSelection.length == 0,
              postInsertSelection.location >= units else { return nil }
        let candidateRange = NSRange(location: postInsertSelection.location - units, length: units)
        // 逐字节比较：Swift 的 String `==` 是规范等价（可把不同字节的同一字形判为相等），
        // 会让“读回内容与写入内容不是同一串字节”的回执被误判为已核实。
        guard let readbackText = readback(candidateRange),
              readbackText.utf8.elementsEqual(text.utf8) else { return nil }
        return OwnCommitReceipt(text: text, range: AIUtf16Span(location: UInt64(candidateRange.location), length: UInt64(units)))
    }

    /// 替换区间与写入区间相同：Edit Transaction 只回退这一段自有文本。
    public func proof(segmentID: UInt64) -> AICommitProof {
        AICommitProof(segment_id: segmentID, source: .ownCommit, range: range, original: text,
                      expected_replacement_range: range)
    }

    /// 插入后立即采样客户端：安全输入时不回读任何文档内容，直接 nil。
    /// 回读只取刚写入的那一段，结果只进本地 Rust 运行时，不出设备。
    static func capture(text: String, client: any IMKTextInput, secure: Bool, expectedStart: Int? = nil) -> OwnCommitReceipt? {
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "TrackBEdge")
        guard !secure else {
            os_log(.error, log: logger, "[RECEIPT] capture rejected: secure=true")
            return nil
        }
        let selectedRange = client.selectedRange()
        os_log(.error, log: logger, "[RECEIPT] capture: text.count=%{public}d selectedRange=%{public}@", text.utf16.count, NSStringFromRange(selectedRange))
        if let expectedStart {
            guard selectedRange.location != NSNotFound, selectedRange.location >= text.utf16.count,
                  selectedRange.location - text.utf16.count == expectedStart else { return nil }
        }
        let result = verify(text: text, postInsertSelection: selectedRange) { range in
            client.attributedSubstring(from: range)?.string
        }
        os_log(.error, log: logger, "[RECEIPT] verified=%{public}d", result != nil)
        return result
    }
}
