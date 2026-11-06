import LingxiIOSLayout
import UIKit

extension KeyboardRect {
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// Drawing helpers/value keys, deliberately not a UIView/UIControl per key.
@MainActor
enum KeyboardKeyView {
    static func font(for traits: UITraitCollection, candidates: Bool = false) -> UIFont {
        let base = UIFont.systemFont(ofSize: candidates ? 20 : 22)
        // Bounded project type calibration; not a measured native font or key animation.
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base,
            maximumPointSize: candidates ? 32 : 28, compatibleWith: traits)
    }

    static func draw(_ key: KeyboardKeyLayout, pressed: Bool, traits: UITraitCollection) {
        let rect = key.visualFrame.cgRect
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 5)
        (pressed ? UIColor.tertiarySystemFill : UIColor.secondarySystemBackground).setFill()
        path.fill()
        if traits.accessibilityContrast == .high {
            UIColor.label.setStroke(); path.lineWidth = 1.5; path.stroke()
        }
        let textFont = key.label.count > 2 ? UIFont.systemFont(ofSize: 15) : font(for: traits)
        drawText(key.label, in: rect, font: textFont,
                 color: key.isEnabled ? .label : .tertiaryLabel)
    }

    static func drawText(_ text: String, in rect: CGRect, font: UIFont, color: UIColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let height = min(rect.height, font.lineHeight)
        (text as NSString).draw(in: CGRect(x: rect.minX + 3, y: rect.midY - height / 2,
            width: max(0, rect.width - 6), height: height),
            withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    static func configureBubble(_ layer: CAShapeLayer, key: KeyboardKeyLayout, scale: CGFloat) {
        let rect = key.visualFrame.cgRect
        let bubble = CGRect(x: rect.midX - max(28, rect.width / 2), y: rect.minY - 54,
                            width: max(56, rect.width), height: 52)
        layer.path = UIBezierPath(roundedRect: bubble, cornerRadius: 9).cgPath
        layer.fillColor = UIColor.secondarySystemBackground.cgColor
        layer.strokeColor = UIColor.separator.cgColor
        layer.isHidden = false
        if let text = layer.sublayers?.first as? CATextLayer {
            text.frame = bubble.insetBy(dx: 2, dy: 5)
            text.string = key.label
            text.fontSize = 30
            text.foregroundColor = UIColor.label.cgColor
            text.contentsScale = scale
        }
    }
}
