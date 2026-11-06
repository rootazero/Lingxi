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
        let path = UIBezierPath(roundedRect: rect, cornerRadius: min(12, rect.height * 0.2))
        let search: Bool
        if case .returnAction(.search) = key.action { search = key.isEnabled } else { search = false }
        let dark = traits.userInterfaceStyle == .dark
        let fill: UIColor = search ? .systemBlue : (dark ? UIColor(white: 0.27, alpha: 1) : .white)
        (pressed ? fill.withAlphaComponent(0.55) : fill).setFill()
        path.fill()
        if traits.accessibilityContrast == .high {
            UIColor.label.setStroke(); path.lineWidth = 1.5; path.stroke()
        }
        let ink: UIColor = !key.isEnabled ? .tertiaryLabel : (search || dark ? .white : .black)
        if let symbol = key.symbolName {
            drawSymbol(symbol, in: rect, pointSize: key.action == .globe ? 27 : 23, color: ink)
        } else if key.action != .space {
            let primary = key.secondaryLegend == nil ? rect : rect.offsetBy(dx: 0, dy: 7)
            let textFont = key.label.count > 2 ? UIFont.systemFont(ofSize: 15) : font(for: traits)
            drawText(key.label, in: primary, font: textFont, color: ink)
        }
        if let legend = key.secondaryLegend {
            drawText(legend, in: CGRect(x: rect.minX, y: rect.minY + 2, width: rect.width, height: 17),
                     font: .systemFont(ofSize: 12), color: ink)
        }
    }

    static func drawSymbol(_ name: String, in rect: CGRect, pointSize: CGFloat, color: UIColor) {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        guard let image = UIImage(systemName: name, withConfiguration: configuration)?.withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        image.draw(in: CGRect(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2,
                              width: image.size.width, height: image.size.height))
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
