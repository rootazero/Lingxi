import CoreGraphics
@testable import CandidatePanelController
import Testing

struct CandidateSupplementPackingTests {
    private func cell(_ index: Int, width: CGFloat) -> CandidateSupplementCell {
        CandidateSupplementCell(index: index, text: "候选\(index)",
            frame: CGRect(x: 0, y: 0, width: width, height: 20),
            isEnglish: index == 1, type: index == 0 ? .correction : .association)
    }

    @Test func exactFitStaysOnTheSameRow() {
        let cells = CandidateSupplementPacking.pack([cell(0, width: 40), cell(1, width: 45)],
            origin: CGPoint(x: 10, y: 5), rightEdge: 100, spacing: CGSize(width: 5, height: 3))
        #expect(cells.map(\.frame) == [CGRect(x: 10, y: 5, width: 40, height: 20),
                                      CGRect(x: 55, y: 5, width: 45, height: 20)])
        #expect(cells.map(\.index) == [0, 1])
        #expect(cells.map(\.type) == [.correction, .association])
        #expect(cells.map(\.isEnglish) == [false, true])
        #expect(cells.map(\.text) == ["候选0", "候选1"])
    }

    @Test func overflowMovesAnIntactCellToTheNextRow() {
        let cells = CandidateSupplementPacking.pack([cell(0, width: 40), cell(1, width: 46)],
            origin: CGPoint(x: 10, y: 5), rightEdge: 100, spacing: CGSize(width: 5, height: 3))
        #expect(cells.map(\.frame) == [CGRect(x: 10, y: 5, width: 40, height: 20),
                                      CGRect(x: 10, y: 28, width: 46, height: 20)])
    }

    @Test func onlyAnIndividuallyOversizedCellIsClamped() {
        let cells = CandidateSupplementPacking.pack([cell(0, width: 200), cell(1, width: 20)],
            origin: CGPoint(x: 10, y: 5), rightEdge: 100, spacing: CGSize(width: 5, height: 3))
        #expect(cells.map(\.frame) == [CGRect(x: 10, y: 5, width: 90, height: 20),
                                      CGRect(x: 10, y: 28, width: 20, height: 20)])
    }

    @Test func anUnconstrainedRowHasNoArtificialGrowthCap() {
        let cells = CandidateSupplementPacking.pack([cell(0, width: 200), cell(1, width: 300)],
            origin: CGPoint(x: 10, y: 5), rightEdge: nil, spacing: CGSize(width: 5, height: 3))
        #expect(cells.map(\.frame) == [CGRect(x: 10, y: 5, width: 200, height: 20),
                                      CGRect(x: 215, y: 5, width: 300, height: 20)])
    }

    @Test func wrappedRowsUseTheTallestCellBeforeAdvancing() {
        let tall = CandidateSupplementCell(index: 1, text: "tall",
            frame: CGRect(x: 0, y: 0, width: 30, height: 40))
        let cells = CandidateSupplementPacking.pack([cell(0, width: 20), tall, cell(2, width: 80)],
            origin: .zero, rightEdge: 60, spacing: CGSize(width: 5, height: 3))
        #expect(cells.map(\.frame) == [CGRect(x: 0, y: 0, width: 20, height: 20),
                                      CGRect(x: 25, y: 0, width: 30, height: 40),
                                      CGRect(x: 0, y: 43, width: 60, height: 20)])
    }

    @Test(arguments: [CGFloat.nan, .infinity, 0, -1])
    func invalidScreenBoundsFailClosed(rightEdge: CGFloat) {
        #expect(CandidateSupplementPacking.pack([cell(0, width: 40)], origin: .zero,
            rightEdge: rightEdge, spacing: .zero).isEmpty)
    }

    @Test func invalidMeasuredCellsFailClosed() {
        #expect(CandidateSupplementPacking.pack([cell(0, width: .nan)], origin: .zero,
            rightEdge: 100, spacing: .zero).isEmpty)
    }

    @Test func emptyInputProducesNoCells() {
        #expect(CandidateSupplementPacking.pack([], origin: .zero, rightEdge: 100, spacing: .zero).isEmpty)
    }
}
