/// Platform presentation only. No language engine, clock, document or ASCII classifier lives here.
import LingxiIOSShared

public struct KeyboardInputState: Equatable, Sendable {
    public enum Language: Equatable, Sendable { case chinese, latin }
    public enum Layer: Equatable, Sendable { case alphabet, numbers, numbersMore, symbols, punctuation, emoji, emoticons }
    public enum LetterCase: Equatable, Sendable { case lower, upper, caps }
    public enum Width: String, CaseIterable, Sendable { case auto, half, full }

    public let language: Language
    public let layer: Layer
    public let letterCase: LetterCase
    public let width: Width
    public let shiftHeld: Bool
    public let panelPage: Int
    public let emojiCategory: KeyboardPanelCatalog.EmojiCategory
    public let emojiSearchText: String
    public let panelSearchPresented: Bool

    public init(language: Language = .chinese, layer: Layer = .alphabet,
                letterCase: LetterCase = .lower, width: Width = .auto, shiftHeld: Bool = false,
                panelPage: Int = 0, emojiCategory: KeyboardPanelCatalog.EmojiCategory = .frequentlyUsed,
                emojiSearchText: String = "", panelSearchPresented: Bool = false) {
        self.language = language
        self.layer = layer
        self.letterCase = letterCase
        self.width = width
        self.shiftHeld = shiftHeld
        self.panelPage = max(0, panelPage)
        self.emojiCategory = emojiCategory
        self.emojiSearchText = emojiSearchText
        self.panelSearchPresented = panelSearchPresented
    }

    public func replacing(language: Language? = nil, layer: Layer? = nil,
                          letterCase: LetterCase? = nil, width: Width? = nil,
                          shiftHeld: Bool? = nil, panelPage: Int? = nil,
                          emojiCategory: KeyboardPanelCatalog.EmojiCategory? = nil,
                          emojiSearchText: String? = nil,
                          panelSearchPresented: Bool? = nil) -> Self {
        Self(language: language ?? self.language, layer: layer ?? self.layer,
             letterCase: letterCase ?? self.letterCase, width: width ?? self.width,
             shiftHeld: shiftHeld ?? self.shiftHeld, panelPage: panelPage ?? self.panelPage,
             emojiCategory: emojiCategory ?? self.emojiCategory,
             emojiSearchText: emojiSearchText ?? self.emojiSearchText,
             panelSearchPresented: panelSearchPresented ?? self.panelSearchPresented)
    }

    public var widthLabel: String {
        switch width { case .auto: "自动"; case .half: "半角"; case .full: "全角" }
    }

    /// A physical ASCII letter, shared by layout presentation and acceptance-time routing.
    public func letterAction(_ lowercase: String, policy: KeyboardLiteralPolicySnapshot) -> KeyboardKeyAction {
        if shiftHeld || letterCase != .lower { return .literal(lowercase.uppercased(), raw: true) }
        return language == .latin || (policy.asciiActive && width != .full) ?
            .literal(lowercase, raw: true) : .input(lowercase)
    }

    public func literal(_ glyph: String, policy: KeyboardLiteralPolicySnapshot,
                        forcedShift: Bool = false) -> KeyboardKeyAction {
        if policy.engineKeys.contains(glyph) { return .input(glyph) }
        let alphanumeric = glyph.utf8.count == 1 && glyph.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
        if alphanumeric { return .literal(glyph, raw: true) }
        let structural = !forcedShift && width != .full && policy.smartPunctuationEnabled &&
            policy.rawKeys.contains(glyph)
        let mode = language == .chinese ? policy.chinesePunctuationMode : policy.englishPunctuationMode
        let full = forcedShift ? language == .chinese :
            width == .full || (width == .auto && mode == .fullwidth && !structural)
        let raw = structural || (language == .latin && !full)
        return .literal(full ? Self.fullwidth[glyph] ?? glyph : glyph, raw: raw)
    }

    /// Exact project glyph tables, iOS spec §7.6; not a hardware-layout or Apple-constant claim.
    public static let fullwidth: [String: String] = [
        "-": "－", "/": "／", ":": "：", ";": "；", "(": "（", ")": "）", "¥": "￥",
        "&": "＆", "@": "＠", "\"": "＂", ".": "。", ",": "，", "?": "？", "!": "！", "'": "＇",
        "[": "【", "]": "】", "{": "｛", "}": "｝", "#": "＃", "%": "％", "^": "＾", "*": "＊",
        "+": "＋", "=": "＝", "_": "＿", "\\": "、", "|": "｜", "~": "～", "<": "《", ">": "》", "$": "＄"
    ]
    public static let shifted: [String: String] = [
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
        "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?"
    ]
}

/// Effective local host policy, computed from bounded own-input evidence by the Session.
/// Layout depends only on these values, never the source-linked platform classifier.
public struct KeyboardLiteralPolicySnapshot: Equatable, Sendable {
    public let rawKeys: Set<String>
    public let engineKeys: Set<String>
    public let asciiActive: Bool
    public let chinesePunctuationMode: IOSPunctuationMode
    public let englishPunctuationMode: IOSPunctuationMode
    public let smartPunctuationEnabled: Bool

    public init(rawKeys: Set<String> = [], engineKeys: Set<String> = [], asciiActive: Bool = false,
                chinesePunctuationMode: IOSPunctuationMode = .fullwidth,
                englishPunctuationMode: IOSPunctuationMode = .halfwidth,
                smartPunctuationEnabled: Bool = true) {
        self.rawKeys = rawKeys
        self.engineKeys = engineKeys
        self.asciiActive = asciiActive
        self.chinesePunctuationMode = chinesePunctuationMode
        self.englishPunctuationMode = englishPunctuationMode
        self.smartPunctuationEnabled = smartPunctuationEnabled
    }

    public func withEngineKeys(_ keys: Set<String>) -> Self {
        Self(rawKeys: rawKeys, engineKeys: keys, asciiActive: asciiActive,
            chinesePunctuationMode: chinesePunctuationMode,
            englishPunctuationMode: englishPunctuationMode, smartPunctuationEnabled: smartPunctuationEnabled)
    }

    public func withConfiguration(_ configuration: IOSConfiguration) -> Self {
        Self(rawKeys: rawKeys, engineKeys: engineKeys, asciiActive: asciiActive,
            chinesePunctuationMode: configuration.chinesePunctuationMode,
            englishPunctuationMode: configuration.englishPunctuationMode,
            smartPunctuationEnabled: configuration.smartPunctuationEnabled)
    }
}
