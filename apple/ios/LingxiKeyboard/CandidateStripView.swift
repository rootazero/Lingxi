import LingxiIOSLayout
import LingxiIOSShared
import UIKit

/// Candidate drawing on the parent canvas. No candidate owns a document write or separate view.
@MainActor
enum CandidateStripView {
    static func measuredWidths(frame: LingxiIOSShared.IOSFrame, traits: UITraitCollection) -> [UInt32: Double] {
        let font = KeyboardKeyView.font(for: traits, candidates: true)
        return Dictionary(uniqueKeysWithValues: frame.candidates.map {
            ($0.absoluteIndex, Double(($0.text as NSString).size(withAttributes: [.font: font]).width))
        })
    }

    static func draw(_ strip: CandidateStripLayout, traits: UITraitCollection) {
        guard let context = UIGraphicsGetCurrentContext(), strip.frame.width > 0 else { return }
        context.saveGState()
        context.clip(to: strip.contentFrame.cgRect)
        for cell in strip.cells where cell.visualFrame.width > 0 && cell.visualFrame.height > 0 {
            if cell.isHighlighted {
                UIColor.tertiarySystemFill.setFill()
                UIBezierPath(roundedRect: cell.visualFrame.cgRect.insetBy(dx: 2, dy: 3), cornerRadius: 5).fill()
            }
            KeyboardKeyView.drawText(cell.candidate.text, in: cell.textFrame.cgRect,
                font: KeyboardKeyView.font(for: traits, candidates: true), color: .label)
        }
        context.restoreGState()
        for control in strip.pageControls + (strip.toggle.map { [$0] } ?? []) {
            KeyboardKeyView.drawText(label(control.action), in: control.visualFrame.cgRect,
                                     font: .systemFont(ofSize: 17), color: .label)
        }
    }

    static func label(_ action: CandidateStripLayout.Toggle.Action) -> String {
        switch action { case .expand: "展开候选"; case .collapse: "收起候选"; case .previousPage: "上一页"; case .nextPage: "下一页" }
    }

    static func activation(_ action: CandidateStripLayout.Toggle.Action) -> KeyboardActivation {
        switch action { case .expand, .collapse: .toggle; case .previousPage: .key(.page(-1)); case .nextPage: .key(.page(1)) }
    }
}
