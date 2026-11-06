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
        if let frame = strip.diagnosticFrame { drawPartialSettlementDiagnostic(in: frame.cgRect, traits: traits) }
        for control in strip.pageControls + (strip.toggle.map { [$0] } ?? []) {
            KeyboardKeyView.drawText(label(control.action), in: control.visualFrame.cgRect,
                                     font: .systemFont(ofSize: 17), color: .label)
        }
    }

    private static func drawPartialSettlementDiagnostic(in frame: CGRect, traits: UITraitCollection) {
        let scaled = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 15),
            maximumPointSize: 18, compatibleWith: traits)
        let font = UIFont.systemFont(ofSize: max(15, scaled.pointSize))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
        let text = "请先完成选词\n标点未插入" as NSString
        let size = text.boundingRect(with: CGSize(width: frame.width - 12, height: frame.height),
            options: .usesLineFragmentOrigin, attributes: attributes, context: nil).size
        text.draw(with: CGRect(x: frame.minX + 6, y: frame.midY - size.height / 2,
            width: frame.width - 12, height: size.height), options: .usesLineFragmentOrigin,
            attributes: attributes, context: nil)
    }

    static func label(_ action: CandidateStripLayout.Toggle.Action) -> String {
        switch action { case .expand: "展开候选"; case .collapse: "收起候选"; case .previousPage: "上一页"; case .nextPage: "下一页" }
    }

    static func activation(_ action: CandidateStripLayout.Toggle.Action) -> KeyboardActivation {
        switch action { case .expand, .collapse: .toggle; case .previousPage: .key(.page(-1)); case .nextPage: .key(.page(1)) }
    }
}
