import Foundation

/// Track C 选区证明的失败原因（契约 §4.2、§5：C 文本 ≤4096 UTF-8 bytes 且 ≤4000 UTF-16 units）。
public enum UTF16RangeProofError: Error, Equatable, Sendable {
    case notFound
    case empty
    case tooLong
    case lengthMismatch
    case splitsCluster
    /// 有界上下文在选区边界处被截断，无法证明边界（失败即关闭）。
    case insufficientContext
}

/// 已核对的选区：UTF-16 范围、其精确原文，且两端都落在字形簇边界（不拆代理对或 ZWJ 序列）。
///
/// 只做有界读取的结构证明，不读全文、不按文本搜索位置；ownership 证明由 Rust 保留。
public struct UTF16RangeProof: Equatable, Sendable {
    public static let maxUTF8Bytes = 4096
    public static let maxUTF16Units = 4000

    public let location: Int
    public let length: Int
    public let text: String

    /// - Parameters:
    ///   - range: 宿主报告的选区（文档 UTF-16 坐标）。
    ///   - selected: 该范围读出的精确原文。
    ///   - context: 覆盖选区两侧少量邻接字符的有界读取，用于判定边界。
    ///   - contextOffset: `context` 首字符的文档 UTF-16 坐标。
    ///   - documentLength: 文档 UTF-16 总长；`nil` 表示 `context` 即整篇（测试用）。
    ///     读取窗口在文档内部被截断时，紧邻选区的那个字形簇必须完整落在窗口内，
    ///     否则窗口边缘的孤立代理/ZWJ 会伪造边界，拒绝为 `insufficientContext`。
    public static func make(range: NSRange, selected: String, context: String,
                            contextOffset: Int, documentLength: Int? = nil) throws -> UTF16RangeProof {
        guard range.location != NSNotFound else { throw UTF16RangeProofError.notFound }
        guard range.length > 0, !selected.isEmpty else { throw UTF16RangeProofError.empty }
        guard selected.utf16.count == range.length else { throw UTF16RangeProofError.lengthMismatch }
        guard selected.utf8.count <= maxUTF8Bytes, range.length <= maxUTF16Units else {
            throw UTF16RangeProofError.tooLong
        }
        let start = range.location - contextOffset
        let end = start + range.length
        let units = Array(context.utf16)
        guard start >= 0, end <= units.count else { throw UTF16RangeProofError.lengthMismatch }
        // 先判边界：拆开代理对/ZWJ 序列的范围不能再按文本比较（孤立代理会被替换为 U+FFFD）。
        let boundaries = clusterBoundaries(context)
        guard boundaries.contains(start), boundaries.contains(end), !hasLoneSurrogate(units[start..<end]) else {
            throw UTF16RangeProofError.splitsCluster
        }
        let truncatedLeft = contextOffset > 0
        let truncatedRight = documentLength.map { contextOffset + units.count < $0 } ?? false
        try requireCompleteNeighbours(boundaries: boundaries, start: start, end: end, count: units.count,
                                      truncatedLeft: truncatedLeft, truncatedRight: truncatedRight)
        guard String(decoding: units[start..<end], as: UTF16.self) == selected else {
            throw UTF16RangeProofError.lengthMismatch
        }
        return UTF16RangeProof(location: range.location, length: range.length, text: selected)
    }

    /// 左侧紧邻选区的簇不得从截断的窗口起点开始；右侧紧邻的簇不得延伸到截断的窗口终点。
    private static func requireCompleteNeighbours(boundaries: Set<Int>, start: Int, end: Int, count: Int,
                                                  truncatedLeft: Bool, truncatedRight: Bool) throws {
        if truncatedLeft {
            let previous = boundaries.filter { $0 < start }.max()
            guard let previous, previous > 0 else { throw UTF16RangeProofError.insufficientContext }
        }
        if truncatedRight {
            let next = boundaries.filter { $0 > end }.min()
            guard let next, next < count else { throw UTF16RangeProofError.insufficientContext }
        }
    }

    /// 字形簇（Character）边界的 UTF-16 偏移集合，含首尾。
    private static func clusterBoundaries(_ text: String) -> Set<Int> {
        var offsets: Set<Int> = [0]
        var offset = 0
        for character in text {
            offset += character.utf16.count
            offsets.insert(offset)
        }
        return offsets
    }

    private static func hasLoneSurrogate(_ units: ArraySlice<UInt16>) -> Bool {
        !isWellFormed(units)
    }

    private static func isWellFormed(_ units: ArraySlice<UInt16>) -> Bool {
        var iterator = units.makeIterator()
        var decoder = UTF16()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue: continue
            case .emptyInput: return true
            case .error: return false
            }
        }
    }
}
