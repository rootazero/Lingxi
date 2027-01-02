import LingxiIOSLayout
import LingxiIOSShared
import UIKit

/// Host-only status copy. At most four material states, two four-character summaries
/// per line; complete explanations remain in accessibility, never truncated into success.
@MainActor
struct KeyboardStatusPresentation {
    let explanation: String
    let visibleText: String
    let wide: Bool

    static func make(fallback: String?, noLearning: String?, processOnly: String?, noRetry: String?,
                     error: KeyboardSessionError?, inactive: String?, auxiliary: String? = nil) -> Self? {
        let explanations = [inactive, KeyboardInteractionRouter.diagnostic(for: error), noLearning, auxiliary,
                            processOnly, noRetry, fallback].compactMap { $0 }
        guard !explanations.isEmpty else { return nil }
        let action: String? = switch error {
        case .compositionNotSettled: "标点未入"
        case .staleCandidate: "候选已变"
        case .staleContact: "按键取消"
        case .noCandidates: "暂无候选"
        case .inactive, .engine, .candidateTokenRequired: "输入失败"
        case nil: inactive == nil ? nil : "引擎停用"
        }
        let material = [action, noLearning == nil ? nil : "学习关闭", auxiliary == nil ? nil : "辅助码不可用",
                        processOnly == nil ? nil : "方案未存", noRetry == nil ? nil : "暂停重试"].compactMap { $0 }
        // The concrete learning/config/retry states take precedence over generic fallback;
        // its full reason is retained even when all four material summaries are present.
        let summaries = material + (fallback != nil && material.count < 4 ? ["配置回退"] : [])
        let wide = summaries.count > 2
        let perLine = wide ? 2 : 1
        let lines = stride(from: 0, to: summaries.count, by: perLine).map {
            summaries[$0..<min($0 + perLine, summaries.count)].joined(separator: " ")
        }
        return Self(explanation: explanations.joined(), visibleText: lines.joined(separator: "\n"), wide: wide)
    }
}

/// Candidate drawing on the parent canvas. No candidate owns a document write or separate view.
@MainActor
enum CandidateStripView {
    static func measuredWidths(frame: LingxiIOSShared.IOSFrame, traits: UITraitCollection) -> [UInt32: Double] {
        let font = KeyboardKeyView.font(for: traits, candidates: true)
        return Dictionary(uniqueKeysWithValues: frame.candidates.map {
            ($0.absoluteIndex, Double(($0.text as NSString).size(withAttributes: [.font: font]).width))
        })
    }

    // L1 cells always reserve at least 10.5 pt of trailing padding, even before AI arrives.
    private static let markerWidth = 10.0

    static func labelFrame(for cell: CandidateStripLayout.Cell) -> CGRect {
        var label = cell.textFrame.cgRect
        if cell.candidate.isAI { label.size.width = max(0, label.width - markerWidth) }
        return label
    }

    static func measuredWidths(items: [IOSCandidatePresentation], traits: UITraitCollection) -> [Double] {
        let font = KeyboardKeyView.font(for: traits, candidates: true)
        return items.map { Double(($0.text as NSString).size(withAttributes: [.font: font]).width) }
    }

    static func items(frame: IOSFrame, expanded: Bool, ai: KeyboardAIContext?) -> [IOSCandidatePresentation] {
        guard ai?.acceptsCandidates != false else { return [] }
        if !expanded, let ai { return ai.items }
        return IOSCandidatePresentation.localItems(in: frame)
    }

    /// Hide only presentation pinyin; the session retains the original frame for marked and commit text.
    static func presentationFrame(_ frame: LingxiIOSShared.IOSFrame, showsPinyin: Bool) -> LingxiIOSShared.IOSFrame {
        showsPinyin ? frame : frame.withDisplayPinyin("")
    }

    /// Read-only text in the empty candidate area; it has no cell, so it cannot be selected.
    static func notice(for frame: LingxiIOSShared.IOSFrame?, in strip: CandidateStripLayout) -> String? {
        frame?.matchesNothing == true && strip.cells.isEmpty ? "无匹配候选" : nil
    }

    static func draw(_ strip: CandidateStripLayout, traits: UITraitCollection, statusMessage: String? = nil,
                     panelEchoText: String = "", notice: String? = nil) {
        guard let context = UIGraphicsGetCurrentContext(), strip.frame.width > 0 else { return }
        context.saveGState()
        context.clip(to: strip.contentFrame.cgRect)
        for cell in strip.cells where cell.visualFrame.width > 0 && cell.visualFrame.height > 0 {
            if cell.isHighlighted {
                let fill = strip.isPhoneRow
                    ? UIColor.secondarySystemGroupedBackground.withAlphaComponent(0.75) : .tertiarySystemFill
                fill.setFill()
                UIBezierPath(roundedRect: cell.highlightFrame.cgRect,
                    cornerRadius: strip.isPhoneRow ? 10 : 5).fill()
            }
            let textFrame = cell.textFrame.cgRect
            if cell.candidate.isAI {
                KeyboardKeyView.drawSymbol("sparkle", in: CGRect(x: textFrame.maxX - markerWidth, y: textFrame.midY - 5,
                    width: markerWidth, height: markerWidth), pointSize: 9, color: .secondaryLabel)
            }
            KeyboardKeyView.drawText(cell.candidate.text, in: labelFrame(for: cell),
                font: KeyboardKeyView.font(for: traits, candidates: true), color: .label)
        }
        if let notice {
            KeyboardKeyView.drawText(notice, in: strip.contentFrame.cgRect,
                font: .systemFont(ofSize: 15), color: .secondaryLabel)
        }
        context.restoreGState()
        if let frame = strip.diagnosticFrame, let statusMessage {
            drawStatus(statusMessage, in: frame.cgRect, traits: traits)
        }
        if let frame = strip.panelEchoFrame {
            KeyboardKeyView.drawText(panelEchoText, in: frame.cgRect.insetBy(dx: 6, dy: 0),
                font: .systemFont(ofSize: 13), color: .secondaryLabel)
        }
        for control in strip.pageControls + (strip.toggle.map { [$0] } ?? []) {
            let symbol: String
            switch control.action {
            case .expand: symbol = "chevron.down"
            case .collapse: symbol = "chevron.up"
            case .previousPage: symbol = "chevron.left"
            case .nextPage: symbol = "chevron.right"
            }
            KeyboardKeyView.drawSymbol(symbol, in: control.visualFrame.cgRect, pointSize: 18, color: .label)
        }
    }

    static func statusFont(for traits: UITraitCollection) -> UIFont {
        let scaled = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 15),
            maximumPointSize: 18, compatibleWith: traits)
        return UIFont.systemFont(ofSize: max(15, scaled.pointSize))
    }

    static func statusText(_ message: String) -> String {
        message == KeyboardInteractionRouter.diagnostic(for: .compositionNotSettled)
            ? "请先完成选词\n标点未插入" : message
    }

    private static func drawStatus(_ message: String, in frame: CGRect, traits: UITraitCollection) {
        let font = statusFont(for: traits)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
        let text = statusText(message) as NSString
        let context = UIGraphicsGetCurrentContext()
        context?.saveGState(); context?.clip(to: frame)
        defer { context?.restoreGState() }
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
