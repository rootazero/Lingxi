import Foundation

/// 展开态 span 网格打包（§10.2）。
public enum CandidateGridPacking {
    /// 计算单个候选项占据的列数（span）。
    /// - Parameters:
    ///   - itemWidth: 候选项测量宽度
    ///   - columnWidth: 单列宽度
    ///   - columns: 总列数（通常为 6）
    /// - Returns: span，范围 1…columns
    public static func span(itemWidth: Double, columnWidth: Double, columns: Int) -> Int {
        guard itemWidth.isFinite, itemWidth >= 0,
              columnWidth.isFinite, columnWidth > 0,
              columns > 0 else {
            return 1
        }
        let raw = (itemWidth / columnWidth).rounded(.up)
        return max(1, min(columns, Int(raw)))
    }
    
    /// 将候选项按 span 规则打包成行。
    /// - Parameters:
    ///   - items: 候选项列表
    ///   - columns: 总列数
    ///   - columnWidth: 单列宽度
    /// - Returns: 二维数组，每个子数组是一行
    public static func rows(
        _ items: [CandidateLayoutItem],
        columns: Int,
        columnWidth: Double
    ) -> [[CandidateLayoutItem]] {
        var result: [[CandidateLayoutItem]] = []
        var currentRow: [CandidateLayoutItem] = []
        var currentSpan = 0
        
        for item in items {
            let itemSpan = span(itemWidth: item.width, columnWidth: columnWidth, columns: columns)
            
            // 如果当前行加上新项会超出列数，开始新行
            if currentSpan + itemSpan > columns, !currentRow.isEmpty {
                result.append(currentRow)
                currentRow = []
                currentSpan = 0
            }
            
            currentRow.append(item)
            currentSpan += itemSpan
        }
        
        // 添加最后一行
        if !currentRow.isEmpty {
            result.append(currentRow)
        }
        
        return result
    }
}
