import LingxiIOSShared

public struct KeyboardSize: Equatable, Sendable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct KeyboardInsets: Equatable, Sendable {
    public let top: Double
    public let left: Double
    public let bottom: Double
    public let right: Double

    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
}

public struct KeyboardRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let zero = KeyboardRect(x: 0, y: 0, width: 0, height: 0)
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public func contains(_ other: KeyboardRect) -> Bool {
        other.width >= 0 && other.height >= 0 && other.x >= x && other.y >= y &&
            other.maxX <= maxX && other.maxY <= maxY
    }
}

/// Pure platform snapshot: viewport is portrait host space; canvas width and available height
/// are the constrained keyboard input-view dimensions. Insets are local to that canvas.
public struct KeyboardTraits: Equatable, Sendable {
    public enum Idiom: Equatable, Sendable { case phone, pad, other }
    public enum Appearance: Equatable, Sendable { case light, dark }
    public enum Contrast: Equatable, Sendable { case normal, high }
    public enum ContentSize: Equatable, Sendable { case small, large, accessibility }
    public enum InputContext: Equatable, Sendable { case text, number, email, other }

    public let idiom: Idiom
    public let hostViewport: KeyboardSize
    public let canvasWidth: Double
    public let availableHeight: Double
    public let safeArea: KeyboardInsets
    public let appearance: Appearance
    public let contrast: Contrast
    public let contentSize: ContentSize
    public let inputContext: InputContext
    public let returnAction: KeyboardReturnAction
    public let iPadKeyboardForm: IOSKeyboardForm

    public init(
        idiom: Idiom, hostViewport: KeyboardSize, canvasWidth: Double, availableHeight: Double,
        safeArea: KeyboardInsets, appearance: Appearance, contrast: Contrast,
        contentSize: ContentSize, inputContext: InputContext, returnAction: KeyboardReturnAction,
        iPadKeyboardForm: IOSKeyboardForm = .full
    ) {
        self.idiom = idiom
        self.hostViewport = hostViewport
        self.canvasWidth = canvasWidth
        self.availableHeight = availableHeight
        self.safeArea = safeArea
        self.appearance = appearance
        self.contrast = contrast
        self.contentSize = contentSize
        self.inputContext = inputContext
        self.returnAction = returnAction
        self.iPadKeyboardForm = iPadKeyboardForm
    }

    public var usableBounds: KeyboardRect? {
        let values = [canvasWidth, availableHeight, safeArea.top, safeArea.left, safeArea.bottom, safeArea.right]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 }),
              canvasWidth > 0, availableHeight > 0,
              safeArea.left + safeArea.right < canvasWidth,
              safeArea.top + safeArea.bottom < availableHeight else { return nil }
        return KeyboardRect(
            x: safeArea.left, y: safeArea.top,
            width: canvasWidth - safeArea.left - safeArea.right,
            height: availableHeight - safeArea.top - safeArea.bottom
        )
    }
}
