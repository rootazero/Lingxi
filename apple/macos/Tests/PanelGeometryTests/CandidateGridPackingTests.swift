import Testing
@testable import CandidatePanelController

@Suite("CandidateGridPacking span calculation")
struct CandidateGridPackingTests {
    
    @Test("span ceil and clamp to 1…6")
    func testSpanCeilAndClamp() throws {
        // span = ceil(itemWidth / columnWidth), clamped to 1…6
        let columnWidth = 61.0
        
        #expect(CandidateGridPacking.span(itemWidth: 0, columnWidth: columnWidth, columns: 6) == 1)
        #expect(CandidateGridPacking.span(itemWidth: 61, columnWidth: columnWidth, columns: 6) == 1)
        #expect(CandidateGridPacking.span(itemWidth: 62, columnWidth: columnWidth, columns: 6) == 2)
        #expect(CandidateGridPacking.span(itemWidth: 1000, columnWidth: columnWidth, columns: 6) == 6)
    }
    
    @Test("overwide item owns row")
    func testOverwideItemOwnsRow() throws {
        let items = [
            CandidateLayoutItem(absoluteIndex: 0, text: "一二三四五六七八", width: 400),
            CandidateLayoutItem(absoluteIndex: 1, text: "字", width: 20),
            CandidateLayoutItem(absoluteIndex: 2, text: "词", width: 20),
        ]
        let rows = CandidateGridPacking.rows(items, columns: 6, columnWidth: 61)
        
        #expect(rows.count == 2)
        #expect(rows[0].count == 1)
        #expect(rows[0][0].absoluteIndex == 0)
        #expect(rows[1].count == 2)
        #expect(rows[1][0].absoluteIndex == 1)
        #expect(rows[1][1].absoluteIndex == 2)
    }
    
    @Test("row chain and layout agree on span boundaries")
    func testRowChainAndLayoutAgree() throws {
        // Both should use same span packing when mode is spanGrid
        let items = (0..<20).map { i in
            CandidateLayoutItem(absoluteIndex: UInt32(i), text: "候选\(i)", width: i % 3 == 0 ? 80.0 : 50.0)
        }
        
        let columnWidth = 61.0
        let packingRows = CandidateGridPacking.rows(items, columns: 6, columnWidth: columnWidth)
        
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, 
                                      availableWidth: 366, spacing: 0,
                                      packing: .spanGrid(columns: 6, columnWidth: columnWidth))
        let batch = RowBatch(start: 0, total: UInt32(items.count), items: items, hasMore: false)
        try chain.append(batch)
        
        // Verify boundaries match
        for (rowIdx, packingRow) in packingRows.enumerated() {
            guard let first = packingRow.first, let last = packingRow.last else { continue }
            let chainRow = chain.row(containing: first.absoluteIndex)
            #expect(chainRow?.start == first.absoluteIndex)
            #expect(chainRow?.end == last.absoluteIndex + 1)
        }
    }
}
