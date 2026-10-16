import AppKit
import HostSupport
import RustHostBridge
@testable import CandidatePanelController
import XCTest

final class CorrectionAccentTests: XCTestCase {
    @MainActor
    func testGeometryAcrossOrientationAppearanceSelectionAndRetina() throws {
        for orientation in [CandidateOrientation.horizontal, .vertical] {
            for appearance in [CandidateTheme.Appearance.light, .dark] {
                for scale: CGFloat in [1, 2] {
                    let theme = CandidateTheme.make(appearance: appearance, reduceMotion: true, accent: .systemOrange)
                    let cell = CGRect(x: orientation == .horizontal ? 20 : 10, y: 40, width: 150, height: theme.rowHeight)
                    let geometry = CorrectionAccent.geometry(cell: cell, numberColumn: 15,
                        pointSize: theme.candidateFont.pointSize, textHeight: 20, baselineLift: 0.5,
                        reserveLeading: true)
                    let symbol = try XCTUnwrap(geometry.symbolRect)
                    XCTAssertEqual(symbol.width, theme.candidateFont.pointSize * 0.9, accuracy: 0.0001)
                    XCTAssertEqual(symbol.height, symbol.width)
                    XCTAssertEqual(geometry.textRect.minX - symbol.maxX, 4, accuracy: 0.0001)
                    XCTAssertEqual(geometry.hitRect, cell)
                    XCTAssertEqual(geometry.textRect.height, 20)
                    let path = CorrectionAccent.starPath(center: CGPoint(x: symbol.midX, y: symbol.midY), side: symbol.width)
                    XCTAssertEqual(path.bounds.width, symbol.width, accuracy: 0.0001)
                    XCTAssertEqual(path.bounds.height, symbol.height, accuracy: 0.0001)
                    XCTAssertEqual(symbol.width * scale, theme.candidateFont.pointSize * 0.9 * scale, accuracy: 0.0001)
                    for selected in [false, true] {
                        let expected = selected ? theme.selectedTextColor : NSColor.controlAccentColor
                        XCTAssertEqual(CorrectionAccent.color(isSelected: selected, selectedForeground: theme.selectedTextColor), expected)
                    }
                }
            }
        }
    }

    @MainActor
    func testVectorPaintsInLightDarkSelectedAndRetinaContexts() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for scale in [1, 2] {
                for selected in [false, true] {
                    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
                        pixelsWide: 40 * scale, pixelsHigh: 40 * scale, bitsPerSample: 8,
                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                    try XCTUnwrap(rep.bitmapData).initialize(repeating: 0, count: rep.bytesPerRow * rep.pixelsHigh)
                    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                    try XCTUnwrap(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
                        CorrectionAccent.draw(in: CGRect(x: 10, y: 10, width: 18, height: 18),
                            isSelected: selected, selectedForeground: .white)
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    XCTAssertGreaterThan(try XCTUnwrap(rep.colorAt(x: 19 * scale, y: 19 * scale)).alphaComponent, 0.95)
                    XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: 0, y: 0)).alphaComponent, 0)
                }
            }
        }
    }

    @MainActor
    func testRankOnlySnapshotHasNoStarOrLeadingEvenForHighBitStableID() throws {
        let view = CandidateListView()
        view.snapshot = FrameSnapshot(generation: 4, sessionId: 1, preedit: [],
            candidates: [CandidateItem(text: "晴湾", keySpan: 4, kind: .word, source: .owned)],
            windowStart: 0, highlight: 0, commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let plain = try XCTUnwrap(view.currentLayout())
        view.visibleSnapshot = try XCTUnwrap(VisibleCandidateSnapshot(activation: 1, handleIdentity: 2,
            generation: 4, candidateRevision: 1, layoutRevision: 1, displayRevision: 8,
            absoluteIndices: [0], highlight: 0, stableIDs: [0: UInt64.max]))
        XCTAssertEqual(view.currentLayout(), plain)
        XCTAssertFalse(view.reservesCorrectionLeading)
        XCTAssertFalse(view.showsCorrectionAccent(for: 0))
        XCTAssertNil(view.correctionGeometry(for: plain.cells[0]).symbolRect)
        let labels = try XCTUnwrap(view.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(labels[0].accessibilityLabel(), "1 晴湾")
    }

    @MainActor
    func testStarDoesNotChangeRowHeightOrShrinkHitTarget() throws {
        let view = CandidateListView()
        view.snapshot = FrameSnapshot(generation: 4, sessionId: 1, preedit: [],
            candidates: [CandidateItem(text: "小舟", keySpan: 4, kind: .word, source: .owned),
                         CandidateItem(text: "晓舟", keySpan: 4, kind: .word, source: .owned)],
            windowStart: 0, highlight: 1, commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let plain = try XCTUnwrap(view.currentLayout())
        view.visibleSnapshot = try XCTUnwrap(VisibleCandidateSnapshot(activation: 1, handleIdentity: 2,
            generation: 4, candidateRevision: 1, layoutRevision: 1, displayRevision: 8,
            absoluteIndices: [0, 1], highlight: 1, stableIDs: [0: 901, 1: 17], correctionIndices: [1]))
        let accented = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(plain.cells.map(\.frame.height), accented.cells.map(\.frame.height))
        for (before, after) in zip(plain.cells, accented.cells) {
            XCTAssertGreaterThanOrEqual(after.frame.width, before.frame.width)
            let geometry = view.correctionGeometry(for: after)
            XCTAssertEqual(geometry.hitRect, after.frame)
        }
        XCTAssertTrue(view.showsCorrectionAccent(for: 1))
        XCTAssertFalse(view.showsCorrectionAccent(for: 0))
        let labels = try XCTUnwrap(view.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(labels[0].accessibilityLabel(), "1 小舟")
        XCTAssertEqual(labels[1].accessibilityLabel(), "2 晓舟 AI 纠错候选")
    }
}
