import AppKit
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import Testing

/// Regressions for clipping after L2 delivery, not just an already screen-wide L1 panel.
@Suite @MainActor
struct L2SupplementOverflowTests {
    private let supplements = [
        L2SupplementCandidate(text: "船到桥头自然直，车到山前必有路", tokenID: 71),
        L2SupplementCandidate(text: "船到桥头自然直", tokenID: 72),
    ]

    private func makePanel(orientation: CandidateOrientation = .horizontal,
                           texts: [String] = Array(repeating: "船到桥头", count: 9),
                           screenWidth: CGFloat = 600) -> CandidatePanelController {
        _ = NSApplication.shared
        let preferences = CandidateLayoutPreferences(orientation: orientation, horizontalWidth: 400)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
                                             presentation: .offscreen)
        #expect(panel.prepareScreenConstraint(availableWidth: screenWidth))
        let frame = FrameSnapshot(
            generation: 1, sessionId: 1, preedit: [],
            candidates: texts.map { CandidateItem(text: $0, keySpan: 8, kind: .word, source: .owned) },
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let visible = VisibleCandidateSnapshot(
            activation: 1, handleIdentity: 42, generation: 1, candidateRevision: 1,
            layoutRevision: 1, absoluteIndices: Array(0..<UInt32(texts.count)), highlight: 0)
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: visible)
        return panel
    }

    /// Losing the pre-append width check leaves a shortened first L2 cell and zero-width later cells.
    @Test func overflowAfterL2DeliveryKeepsWholeCandidatesAndL1Geometry() throws {
        let panel = makePanel()
        defer { panel.hide() }
        let base = try #require(panel.listView.currentLayout())
        #expect(base.size.width < 600)
        panel.setL2Supplements(supplements)
        let layout = try #require(panel.listView.currentLayout())
        #expect(layout.cells == base.cells)
        #expect(layout.firstRowCount == base.firstRowCount)
        #expect(layout.supplementCells.map(\.index) == [0, 1])
        let first = try #require(layout.supplementCells.first)
        #expect(first.frame.minY >= base.size.height)
        try expectReadableSupplements(panel, layout: layout)
    }

    @Test func aFittingFirstSupplementStaysInPlaceWhileTheSecondWraps() throws {
        let panel = makePanel()
        defer { panel.hide() }
        let base = try #require(panel.listView.currentLayout())
        panel.setL2Supplements([
            L2SupplementCandidate(text: "船到", tokenID: 73), supplements[0],
        ])
        let layout = try #require(panel.listView.currentLayout())
        #expect(layout.cells == base.cells)
        #expect(layout.supplementCells.map(\.index) == [0, 1])
        let first = try #require(layout.supplementCells.first)
        let last = try #require(layout.supplementCells.last)
        #expect(first.frame.minY == base.cells[0].frame.minY)
        #expect(last.frame.minY >= base.size.height)
        try expectReadableSupplements(panel, layout: layout)
    }

    /// The second item must wrap rather than being cropped when the AI row itself fills up.
    @Test(arguments: [CandidateOrientation.horizontal, .vertical])
    func dedicatedRowsWrapWithoutCropping(orientation: CandidateOrientation) throws {
        let panel = makePanel(orientation: orientation,
                              texts: Array(repeating: "船到桥头", count: orientation == .vertical ? 3 : 9),
                              screenWidth: 400)
        defer { panel.hide() }
        panel.setL2Supplements(supplements)
        let layout = try #require(panel.listView.currentLayout())
        let first = try #require(layout.supplementCells.first)
        let last = try #require(layout.supplementCells.last)
        #expect(last.frame.minY >= first.frame.maxY)
        #expect(layout.size.height >= last.frame.maxY)
        try expectReadableSupplements(panel, layout: layout)
    }

    @Test func expandedGridRejectsLateSupplementsWithoutMovingL1OrFooter() throws {
        let panel = makePanel(screenWidth: 400)
        defer { panel.hide() }
        #expect(panel.expandCandidates())
        let base = try #require(panel.listView.currentLayout())
        panel.setL2Supplements(supplements)
        let layout = try #require(panel.listView.currentLayout())
        #expect(layout.cells == base.cells)
        #expect(layout.footer == base.footer)
        #expect(layout.supplementCells.isEmpty)
        #expect(panel.l2Supplements.isEmpty)
        #expect(panel.collapseCandidates())
        #expect(panel.l2Supplements.isEmpty)
    }

    @Test func supplementOnlyRowsKeepAllCandidatesReadable() throws {
        let panel = makePanel(texts: [], screenWidth: 400)
        defer { panel.hide() }
        panel.setL2Supplements(supplements)
        let layout = try #require(panel.listView.currentLayout())
        #expect(layout.cells.isEmpty)
        #expect(layout.supplementCells.map(\.index) == [0, 1])
        try expectReadableSupplements(panel, layout: layout)
    }

    @Test func aSingleScreenWideCandidateStillLeavesTheNextCandidateVisible() throws {
        let panel = makePanel(screenWidth: 400)
        defer { panel.hide() }
        panel.setL2Supplements([
            L2SupplementCandidate(text: String(repeating: "船到桥头", count: 30), tokenID: 71),
            supplements[1],
        ])
        let layout = try #require(panel.listView.currentLayout())
        let first = try #require(layout.supplementCells.first)
        let last = try #require(layout.supplementCells.last)
        #expect(first.frame.width > 0)
        #expect(first.frame.maxX <= layout.size.width)
        #expect(last.frame.minY >= first.frame.maxY)
        #expect(last.frame.width >= panel.listView.supplementWidth(last.text) - 0.01)
        #expect(layout.size.height >= last.frame.maxY)
    }

    @Test(arguments: [CGFloat(0), 1], [1, 2])
    func caretRepositionsTheWindowAfterL2Growth(caretWidth: CGFloat, supplementCount: Int) throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let visible = screen.visibleFrame
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 400)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
                                             presentation: .normal)
        defer { panel.hide() }
        let frame = FrameSnapshot(
            generation: 1, sessionId: 1, preedit: [],
            candidates: ["传到敲头", "传到桥头", "船到桥头"].map {
                CandidateItem(text: $0, keySpan: 8, kind: .word, source: .owned)
            }, commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let caret = CGRect(x: visible.maxX - 410, y: visible.midY, width: caretWidth, height: 20)
        // A previous host read may have a nonzero width; the next read is a valid line caret.
        panel.show(frame: frame, cursorRect: CGRect(x: caret.minX, y: caret.minY, width: 1, height: 20),
                   targetScreen: screen)
        panel.show(frame: frame, cursorRect: caret, targetScreen: screen)
        let window = try #require(panel.listView.window)
        #expect(window.frame.minX == caret.minX)
        panel.setL2Supplements(Array(supplements.prefix(supplementCount)))
        let layout = try #require(panel.listView.currentLayout())
        #expect(layout.size.width > 410)
        #expect(window.frame.maxX <= visible.maxX + 0.5)
        #expect(window.frame.minX < caret.minX)
        let control = try #require(layout.controlFrame)
        #expect(window.frame.minX + control.maxX <= visible.maxX + 0.5)
        #expect(panel.listView.bounds.contains(control))
        #expect(layout.supplementCells.count == supplementCount)
        for cell in layout.supplementCells {
            #expect(cell.frame.width >= panel.listView.supplementWidth(cell.text) - 0.01)
            #expect(window.frame.minX + cell.frame.maxX <= visible.maxX + 0.5)
            #expect(panel.listView.bounds.contains(cell.frame))
        }
    }

    @Test func changingScreenWidthReflowsWithoutLeavingStaleClippedCells() throws {
        let panel = makePanel(screenWidth: 1600)
        defer { panel.hide() }
        panel.setL2Supplements(supplements)
        let wide = try #require(panel.listView.currentLayout())
        #expect(wide.supplementCells.allSatisfy { $0.frame.minY == wide.cells[0].frame.minY })
        #expect(panel.prepareScreenConstraint(availableWidth: 400))
        let narrow = try #require(panel.listView.currentLayout())
        try expectReadableSupplements(panel, layout: narrow)
        #expect(panel.prepareScreenConstraint(availableWidth: 1600))
        #expect(panel.listView.currentLayout() == wide)
        #expect(panel.layoutPreferences.horizontalWidth == 400)
    }

    private func expectReadableSupplements(_ panel: CandidatePanelController,
                                          layout: CandidatePanelLayout) throws {
        #expect(layout.supplementCells.count == 2)
        let limit = try #require(panel.listView.screenWidthLimit)
        #expect(layout.size.width <= limit)
        #expect(panel.listView.measuredSize().width == layout.size.width)
        for cell in layout.supplementCells {
            let textWidth = (cell.text as NSString).size(withAttributes: [
                .font: panel.listView.theme.candidateFont,
            ]).width
            #expect(cell.frame.width >= textWidth + panel.listView.supplementLeadingWidth()
                    + panel.listView.supplementStarReserve() - 0.01)
            #expect(cell.frame.minX >= 0)
            #expect(cell.frame.maxX <= layout.size.width)
            #expect(cell.frame.maxY <= layout.size.height)
            if let control = layout.controlFrame {
                #expect(!control.intersects(cell.frame))
            }
            #expect(layout.numberLabel(forSupplementIndex: cell.index) != nil)
            guard case let .supplement(hit) = layout.hit(at: CGPoint(x: cell.frame.midX, y: cell.frame.midY))
            else { Issue.record("Visible L2 cell must remain hit-testable"); continue }
            #expect(hit == cell.index)
        }
    }
}
