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

    static func font(for key: KeyboardKeyLayout, traits: UITraitCollection) -> UIFont {
        if key.usesNineKeyStyle {
            let base = UIFont.systemFont(ofSize: 15)
            return UIFontMetrics(forTextStyle: .body).scaledFont(for: base, maximumPointSize: 22, compatibleWith: traits)
        }
        if key.action == .numbers {
            let base = UIFont.systemFont(ofSize: 17, weight: .medium)
            return UIFontMetrics(forTextStyle: .body).scaledFont(for: base, maximumPointSize: 24, compatibleWith: traits)
        }
        let navigation: Bool = switch key.action {
        case .alphabet, .numbersMore, .width: true
        default: false
        }
        if navigation || key.action == .space || key.action == .switchToLatin || key.label.count > 2 {
            let base = UIFont.systemFont(ofSize: 15)
            return UIFontMetrics(forTextStyle: .body).scaledFont(for: base, maximumPointSize: 22, compatibleWith: traits)
        }
        return font(for: traits)
    }

    static func draw(_ key: KeyboardKeyLayout, pressed: Bool, traits: UITraitCollection) {
        let rect = key.visualFrame.cgRect
        if case .pinyinChoice = key.action {
            if pressed {
                UIColor.tertiarySystemFill.setFill()
                UIBezierPath(roundedRect: rect.insetBy(dx: 3, dy: 3), cornerRadius: 10).fill()
            }
            drawText(key.label, in: rect, font: .systemFont(ofSize: 16), color: .label)
            return
        }
        let path = UIBezierPath(roundedRect: rect, cornerRadius: key.usesNineKeyStyle ? 11 : min(12, rect.height * 0.2))
        let composingReturn = key.usesNineKeyStyle && key.label == "确 认"
        let search: Bool
        if case .returnAction(.search) = key.action { search = key.isEnabled && !composingReturn } else { search = false }
        let disabledReturn: Bool
        if case .returnAction = key.action { disabledReturn = !key.isEnabled } else { disabledReturn = false }
        let dark = traits.userInterfaceStyle == .dark
        let fill: UIColor = search ? .systemBlue :
            (key.usesNineKeyStyle && disabledReturn ? UIColor(white: dark ? 0.2 : 0.735, alpha: 1) :
                (dark ? UIColor(white: 0.27, alpha: 1) : .white))
        (pressed ? fill.withAlphaComponent(0.55) : fill).setFill()
        path.fill()
        if traits.accessibilityContrast == .high {
            UIColor.label.setStroke(); path.lineWidth = 1.5; path.stroke()
        }
        let ink: UIColor = !key.isEnabled ? .tertiaryLabel : (search || dark ? .white : .black)
        if key.symbolName == "return" {
            drawReturnGlyph(in: rect, color: ink)
        } else if let symbol = key.symbolName {
            drawSymbol(symbol, in: rect, pointSize: key.action == .globe ? 27 : 23, color: ink)
        } else if key.action == .space && !key.usesNineKeyStyle {
            let labelRect = CGRect(x: rect.maxX - 50, y: rect.maxY - 27, width: 42, height: 20)
            drawText(key.label, in: labelRect, font: font(for: key, traits: traits), color: .secondaryLabel)
        } else if case .digit = key.action {
            drawText(key.label.replacingOccurrences(of: " ", with: ""), in: rect,
                font: font(for: key, traits: traits), color: ink, tracking: 2)
        } else {
            let primary = key.secondaryLegend == nil ? rect : rect.offsetBy(dx: 0, dy: 7)
            drawText(key.label, in: primary, font: font(for: key, traits: traits), color: ink)
        }
        if let legend = key.secondaryLegend {
            drawText(legend, in: CGRect(x: rect.minX, y: rect.minY + 2, width: rect.width, height: 17),
                     font: .systemFont(ofSize: 12), color: ink)
        }
    }

    private static func drawReturnGlyph(in rect: CGRect, color: UIColor) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: center.x + 12, y: center.y - 9))
        path.addLine(to: CGPoint(x: center.x + 12, y: center.y))
        path.addLine(to: CGPoint(x: center.x - 10, y: center.y))
        path.move(to: CGPoint(x: center.x - 10, y: center.y))
        path.addLine(to: CGPoint(x: center.x - 2, y: center.y - 8))
        path.move(to: CGPoint(x: center.x - 10, y: center.y))
        path.addLine(to: CGPoint(x: center.x - 2, y: center.y + 8))
        color.setStroke()
        path.lineWidth = 3
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    static func drawSymbol(_ name: String, in rect: CGRect, pointSize: CGFloat, color: UIColor) {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        guard let image = UIImage(systemName: name, withConfiguration: configuration)?.withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        image.draw(in: CGRect(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2,
                              width: image.size.width, height: image.size.height))
    }

    static func drawText(_ text: String, in rect: CGRect, font: UIFont, color: UIColor, tracking: CGFloat = 0) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let height = min(rect.height, font.lineHeight)
        (text as NSString).draw(in: CGRect(x: rect.minX + 3, y: rect.midY - height / 2,
            width: max(0, rect.width - 6), height: height),
            withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph, .kern: tracking])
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
