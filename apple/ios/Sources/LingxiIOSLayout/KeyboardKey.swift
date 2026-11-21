import LingxiIOSShared

public enum KeyboardKeyAction: Equatable, Sendable {
    case input(String)
    case digit(UInt8)
    case pinyinChoice(IOSPinyinChoice)
    case choosePinyin
    case punctuation
    case emoji
    case emoticons
    case literal(String, raw: Bool)
    case candidateSlot(Int)
    case page(Int16)
    case panelPage(Int16)
    case emojiCategory(Int16)
    case panelSearch
    case alphabet
    case symbols
    case width(KeyboardInputState.Width)
    case shift
    case delete
    case tab
    case switchToLatin
    case numbers
    case numbersMore
    case globe
    case dictation
    case space
    case confirmCandidate
    case returnAction(KeyboardReturnAction)
    case hideKeyboard
}

public struct KeyboardKeyLayout: Equatable, Sendable {
    public let action: KeyboardKeyAction
    public let visualFrame: KeyboardRect
    public let hitFrame: KeyboardRect
    public let accessibilityFrame: KeyboardRect
    public let label: String
    public let accessibilityLabel: String
    public let isEnabled: Bool
    public let accessibilityIdentifier: String
    public let symbolName: String?
    public let secondaryLegend: String?
    public let usesNineKeyStyle: Bool

    public init(
        action: KeyboardKeyAction, visualFrame: KeyboardRect, hitFrame: KeyboardRect,
        accessibilityFrame: KeyboardRect, label: String, accessibilityLabel: String,
        isEnabled: Bool, accessibilityIdentifier: String, symbolName: String? = nil, secondaryLegend: String? = nil,
        usesNineKeyStyle: Bool = false
    ) {
        self.action = action
        self.visualFrame = visualFrame
        self.hitFrame = hitFrame
        self.accessibilityFrame = accessibilityFrame
        self.label = label
        self.accessibilityLabel = accessibilityLabel
        self.isEnabled = isEnabled
        self.accessibilityIdentifier = accessibilityIdentifier
        self.symbolName = symbolName
        self.secondaryLegend = secondaryLegend
        self.usesNineKeyStyle = usesNineKeyStyle
    }
}
