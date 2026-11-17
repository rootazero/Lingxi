import Foundation

/// Offline emoji catalog generated from Unicode Emoji 18.0 `emoji-test.txt`.
/// The extension owns this data locally; it does not query Apple emoji services or the network.
public enum KeyboardPanelCatalog {
    public struct Item: Equatable, Sendable {
        public let value: String
        public let label: String

        public init(_ value: String, label: String? = nil) {
            self.value = value
            self.label = label ?? value
        }
    }

    public enum EmojiCategory: Int, CaseIterable, Equatable, Sendable {
        case frequentlyUsed
        case smileysAndPeople
        case animalsAndNature
        case foodAndDrink
        case activities
        case travelAndPlaces
        case objects
        case symbols
        case flags

        public var title: String {
            switch self {
            case .frequentlyUsed: "Frequently Used"
            case .smileysAndPeople: "Smileys & People"
            case .animalsAndNature: "Animals & Nature"
            case .foodAndDrink: "Food & Drink"
            case .travelAndPlaces: "Travel & Places"
            case .activities: "Activities"
            case .objects: "Objects"
            case .symbols: "Symbols"
            case .flags: "Flags"
            }
        }

        public var symbolName: String {
            switch self {
            case .frequentlyUsed: "clock"
            case .smileysAndPeople: "face.smiling"
            case .animalsAndNature: "teddybear"
            case .foodAndDrink: "fork.knife"
            case .travelAndPlaces: "car"
            case .activities: "soccerball"
            case .objects: "lightbulb"
            case .symbols: "character.book.closed"
            case .flags: "flag"
            }
        }

        public var footerLabel: String {
            switch self {
            case .frequentlyUsed: "★"
            case .smileysAndPeople: "☺︎"
            case .animalsAndNature: "🐻"
            case .foodAndDrink: "🍎"
            case .travelAndPlaces: "🚗"
            case .activities: "⚽"
            case .objects: "💡"
            case .symbols: "❤️"
            case .flags: "🏳️"
            }
        }
    }

    public static func items(for layer: KeyboardInputState.Layer, page: Int = 0, pageSize: Int = 28) -> [Item] {
        guard pageSize > 0 else { return [] }
        if layer == .emoji { return emojiItems(page: page, pageSize: pageSize) }
        let values = allItems(for: layer)
        let maxPage = values.isEmpty ? 0 : (values.count - 1) / pageSize
        let start = min(max(0, page), maxPage) * pageSize
        return Array(values.dropFirst(start).prefix(pageSize))
    }

    public static func items(for layer: KeyboardInputState.Layer,
                            category: EmojiCategory, page: Int = 0, pageSize: Int = 28) -> [Item] {
        guard pageSize > 0 else { return [] }
        if layer != .emoji { return items(for: layer, page: page, pageSize: pageSize) }
        let values = emojiItems(for: category)
        let maxPage = values.isEmpty ? 0 : (values.count - 1) / pageSize
        let start = min(max(0, page), maxPage) * pageSize
        return Array(values.dropFirst(start).prefix(pageSize))
    }

    public static func pageCount(for layer: KeyboardInputState.Layer, pageSize: Int = 28) -> Int {
        guard pageSize > 0 else { return 0 }
        if layer == .emoji { return emojiPageCount(pageSize: pageSize) }
        return max(1, (allItems(for: layer).count + pageSize - 1) / pageSize)
    }

    public static func pageCount(for layer: KeyboardInputState.Layer,
                                 category: EmojiCategory, pageSize: Int = 28) -> Int {
        guard pageSize > 0 else { return 0 }
        if layer != .emoji { return pageCount(for: layer, pageSize: pageSize) }
        return categoryPageCount(category, pageSize: pageSize)
    }

    public static func search(_ query: String, page: Int = 0, pageSize: Int = 40) -> [Item] {
        guard pageSize > 0 else { return [] }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return items(for: .emoji, page: page, pageSize: pageSize) }
        let values = EmojiCategory.allCases.flatMap { emojiItems(for: $0) }
            .filter { $0.value.contains(needle) || $0.label.localizedCaseInsensitiveContains(needle) }
        let start = min(max(0, page), max(0, (values.count - 1) / pageSize)) * pageSize
        return Array(values.dropFirst(start).prefix(pageSize))
    }

    public static func emojiCategory(forPage page: Int, pageSize: Int = 28) -> EmojiCategory {
        guard pageSize > 0 else { return .frequentlyUsed }
        var remaining = max(0, page)
        for category in EmojiCategory.allCases {
            let count = categoryPageCount(category, pageSize: pageSize)
            if remaining < count { return category }
            remaining -= count
        }
        return .flags
    }

    public static func emojiPageStart(for category: EmojiCategory, pageSize: Int = 28) -> Int {
        guard pageSize > 0, category.rawValue > 0 else { return 0 }
        return EmojiCategory.allCases.prefix(through: category.rawValue - 1)
            .reduce(0) { $0 + categoryPageCount($1, pageSize: pageSize) }
    }

    private static func emojiItems(page: Int, pageSize: Int) -> [Item] {
        var remaining = max(0, page)
        for category in EmojiCategory.allCases {
            let values = emojiItems(for: category)
            let count = max(1, (values.count + pageSize - 1) / pageSize)
            if remaining < count {
                return Array(values.dropFirst(remaining * pageSize).prefix(pageSize))
            }
            remaining -= count
        }
        return []
    }

    private static func emojiPageCount(pageSize: Int) -> Int {
        EmojiCategory.allCases.reduce(0) { $0 + categoryPageCount($1, pageSize: pageSize) }
    }

    private static func categoryPageCount(_ category: EmojiCategory, pageSize: Int) -> Int {
        let count = emojiItems(for: category).count
        return max(1, (count + pageSize - 1) / pageSize)
    }

    private static func emojiItems(for category: EmojiCategory) -> [Item] {
        switch category {
        case .frequentlyUsed: return [
        Item("❤️"), Item("😏"), Item("😭"), Item("😳"), Item("🤷"), Item("😑"), Item("😀"), Item("🥺"),
        Item("😌"), Item("👌"), Item("😩"), Item("👍"), Item("🙈"), Item("😴"), Item("😃"), Item("😅"),
        Item("😛"), Item("😉"), Item("💕"), Item("✌️"), Item("😎"), Item("😁"), Item("😂"), Item("😜"),
        Item("😂"), Item("😊"), Item("😔"), Item("😉"), Item("🎶"), Item("😋"), Item("😁"), Item("🤣"),
        Item("😍"), Item("😘"), Item("😁"), Item("😌"), Item("👀"), Item("👋"), Item("😆"), Item("🥲"),
        ]
        case .smileysAndPeople: return [
        Item("😀"), Item("😃"), Item("😄"), Item("😁"), Item("😆"), Item("😅"), Item("🤣"), Item("😂"),
        Item("🙂"), Item("🙃"), Item("🫠"), Item("😉"), Item("😊"), Item("😇"), Item("🥰"),
        Item("😍"), Item("🤩"), Item("😘"), Item("😗"), Item("☺️"), Item("😚"), Item("😙"), Item("🥲"),
        Item("😋"), Item("😛"), Item("😜"), Item("🤪"), Item("😝"), Item("🤑"), Item("🤗"), Item("🤭"),
        Item("🫢"), Item("🫣"), Item("🤫"), Item("🤔"), Item("🫡"), Item("🤐"), Item("🤨"), Item("😐"),
        Item("😑"), Item("😶"), Item("🫥"), Item("😶‍🌫️"), Item("😏"), Item("😒"), Item("🙄"), Item("😬"),
        Item("😮‍💨"), Item("🤥"), Item("🫨"), Item("🙂‍↔️"), Item("🙂‍↕️"), Item("😌"), Item("😔"), Item("😪"),
        Item("🤤"), Item("😴"), Item("🫩"), Item("😷"), Item("🤒"), Item("🤕"), Item("🤢"), Item("🤮"),
        Item("🤧"), Item("🥵"), Item("🥶"), Item("🥴"), Item("😵"), Item("😵‍💫"), Item("🤯"), Item("🤠"),
        Item("🥳"), Item("🥸"), Item("😎"), Item("🤓"), Item("🧐"), Item("😕"), Item("🫤"), Item("😟"),
        Item("🙁"), Item("☹️"), Item("😮"), Item("😯"), Item("😲"), Item("😳"), Item("🫪"), Item("🥺"),
        Item("🥹"), Item("😦"), Item("😧"), Item("😨"), Item("😰"), Item("😥"), Item("😢"), Item("😭"),
        Item("😱"), Item("😖"), Item("😣"), Item("😞"), Item("😓"), Item("😩"), Item("😫"), Item("🥱"),
        Item("😤"), Item("😡"), Item("😠"), Item("🤬"), Item("😈"), Item("👿"), Item("💀"), Item("☠️"),
        Item("💩"), Item("🤡"), Item("👹"), Item("👺"), Item("👻"), Item("👽"), Item("👾"), Item("🤖"),
        Item("😺"), Item("😸"), Item("😹"), Item("😻"), Item("😼"), Item("😽"), Item("🙀"), Item("😿"),
        Item("😾"), Item("🙈"), Item("🙉"), Item("🙊"), Item("💌"), Item("💘"), Item("💝"), Item("💖"),
        Item("💗"), Item("💓"), Item("💞"), Item("💕"), Item("💟"), Item("❣️"), Item("💔"), Item("❤️‍🔥"),
        Item("❤️‍🩹"), Item("❤️"), Item("🩷"), Item("🧡"), Item("💛"), Item("💚"), Item("💙"), Item("🩵"),
        Item("💜"), Item("🤎"), Item("🖤"), Item("🩶"), Item("🤍"), Item("💋"), Item("💯"), Item("💢"),
        Item("🫯"), Item("💥"), Item("💫"), Item("💦"), Item("💨"), Item("🕳️"), Item("💬"), Item("👁️‍🗨️"),
        Item("🗨️"), Item("🗯️"), Item("💭"), Item("💤"), Item("👋"), Item("👋🏻"), Item("👋🏼"), Item("👋🏽"),
        Item("👋🏾"), Item("👋🏿"), Item("🤚"), Item("🤚🏻"), Item("🤚🏼"), Item("🤚🏽"), Item("🤚🏾"), Item("🤚🏿"),
        Item("🖐️"), Item("🖐🏻"), Item("🖐🏼"), Item("🖐🏽"), Item("🖐🏾"), Item("🖐🏿"), Item("✋"), Item("✋🏻"),
        Item("✋🏼"), Item("✋🏽"), Item("✋🏾"), Item("✋🏿"), Item("🖖"), Item("🖖🏻"), Item("🖖🏼"), Item("🖖🏽"),
        Item("🖖🏾"), Item("🖖🏿"), Item("🫱"), Item("🫱🏻"), Item("🫱🏼"), Item("🫱🏽"), Item("🫱🏾"), Item("🫱🏿"),
        Item("🫲"), Item("🫲🏻"), Item("🫲🏼"), Item("🫲🏽"), Item("🫲🏾"), Item("🫲🏿"), Item("🫳"), Item("🫳🏻"),
        Item("🫳🏼"), Item("🫳🏽"), Item("🫳🏾"), Item("🫳🏿"), Item("🫴"), Item("🫴🏻"), Item("🫴🏼"), Item("🫴🏽"),
        Item("🫴🏾"), Item("🫴🏿"), Item("🫷"), Item("🫷🏻"), Item("🫷🏼"), Item("🫷🏽"), Item("🫷🏾"), Item("🫷🏿"),
        Item("🫸"), Item("🫸🏻"), Item("🫸🏼"), Item("🫸🏽"), Item("🫸🏾"), Item("🫸🏿"), Item("👌"), Item("👌🏻"),
        Item("👌🏼"), Item("👌🏽"), Item("👌🏾"), Item("👌🏿"), Item("🤌"), Item("🤌🏻"), Item("🤌🏼"), Item("🤌🏽"),
        Item("🤌🏾"), Item("🤌🏿"), Item("🤏"), Item("🤏🏻"), Item("🤏🏼"), Item("🤏🏽"), Item("🤏🏾"), Item("🤏🏿"),
        Item("✌️"), Item("✌🏻"), Item("✌🏼"), Item("✌🏽"), Item("✌🏾"), Item("✌🏿"), Item("🤞"), Item("🤞🏻"),
        Item("🤞🏼"), Item("🤞🏽"), Item("🤞🏾"), Item("🤞🏿"), Item("🫰"), Item("🫰🏻"), Item("🫰🏼"), Item("🫰🏽"),
        Item("🫰🏾"), Item("🫰🏿"), Item("🤟"), Item("🤟🏻"), Item("🤟🏼"), Item("🤟🏽"), Item("🤟🏾"), Item("🤟🏿"),
        Item("🤘"), Item("🤘🏻"), Item("🤘🏼"), Item("🤘🏽"), Item("🤘🏾"), Item("🤘🏿"), Item("🤙"), Item("🤙🏻"),
        Item("🤙🏼"), Item("🤙🏽"), Item("🤙🏾"), Item("🤙🏿"), Item("👈"), Item("👈🏻"), Item("👈🏼"), Item("👈🏽"),
        Item("👈🏾"), Item("👈🏿"), Item("👉"), Item("👉🏻"), Item("👉🏼"), Item("👉🏽"), Item("👉🏾"), Item("👉🏿"),
        Item("👆"), Item("👆🏻"), Item("👆🏼"), Item("👆🏽"), Item("👆🏾"), Item("👆🏿"), Item("🖕"), Item("🖕🏻"),
        Item("🖕🏼"), Item("🖕🏽"), Item("🖕🏾"), Item("🖕🏿"), Item("👇"), Item("👇🏻"), Item("👇🏼"), Item("👇🏽"),
        Item("👇🏾"), Item("👇🏿"), Item("☝️"), Item("☝🏻"), Item("☝🏼"), Item("☝🏽"), Item("☝🏾"), Item("☝🏿"),
        Item("🫵"), Item("🫵🏻"), Item("🫵🏼"), Item("🫵🏽"), Item("🫵🏾"), Item("🫵🏿"), Item("👍"), Item("👍🏻"),
        Item("👍🏼"), Item("👍🏽"), Item("👍🏾"), Item("👍🏿"), Item("👎"), Item("👎🏻"), Item("👎🏼"), Item("👎🏽"),
        Item("👎🏾"), Item("👎🏿"),
        Item("✊"), Item("✊🏻"),
        Item("✊🏼"), Item("✊🏽"), Item("✊🏾"), Item("✊🏿"), Item("👊"), Item("👊🏻"), Item("👊🏼"), Item("👊🏽"),
        Item("👊🏾"), Item("👊🏿"), Item("🤛"), Item("🤛🏻"), Item("🤛🏼"), Item("🤛🏽"), Item("🤛🏾"), Item("🤛🏿"),
        Item("🤜"), Item("🤜🏻"), Item("🤜🏼"), Item("🤜🏽"), Item("🤜🏾"), Item("🤜🏿"), Item("👏"), Item("👏🏻"),
        Item("👏🏼"), Item("👏🏽"), Item("👏🏾"), Item("👏🏿"), Item("🙌"), Item("🙌🏻"), Item("🙌🏼"), Item("🙌🏽"),
        Item("🙌🏾"), Item("🙌🏿"), Item("🫶"), Item("🫶🏻"), Item("🫶🏼"), Item("🫶🏽"), Item("🫶🏾"), Item("🫶🏿"),
        Item("👐"), Item("👐🏻"), Item("👐🏼"), Item("👐🏽"), Item("👐🏾"), Item("👐🏿"), Item("🤲"), Item("🤲🏻"),
        Item("🤲🏼"), Item("🤲🏽"), Item("🤲🏾"), Item("🤲🏿"), Item("🤝"), Item("🤝🏻"), Item("🤝🏼"), Item("🤝🏽"),
        Item("🤝🏾"), Item("🤝🏿"), Item("🫱🏻‍🫲🏼"), Item("🫱🏻‍🫲🏽"), Item("🫱🏻‍🫲🏾"), Item("🫱🏻‍🫲🏿"), Item("🫱🏼‍🫲🏻"), Item("🫱🏼‍🫲🏽"),
        Item("🫱🏼‍🫲🏾"), Item("🫱🏼‍🫲🏿"), Item("🫱🏽‍🫲🏻"), Item("🫱🏽‍🫲🏼"), Item("🫱🏽‍🫲🏾"), Item("🫱🏽‍🫲🏿"), Item("🫱🏾‍🫲🏻"), Item("🫱🏾‍🫲🏼"),
        Item("🫱🏾‍🫲🏽"), Item("🫱🏾‍🫲🏿"), Item("🫱🏿‍🫲🏻"), Item("🫱🏿‍🫲🏼"), Item("🫱🏿‍🫲🏽"), Item("🫱🏿‍🫲🏾"), Item("🙏"), Item("🙏🏻"),
        Item("🙏🏼"), Item("🙏🏽"), Item("🙏🏾"), Item("🙏🏿"), Item("✍️"), Item("✍🏻"), Item("✍🏼"), Item("✍🏽"),
        Item("✍🏾"), Item("✍🏿"), Item("💅"), Item("💅🏻"), Item("💅🏼"), Item("💅🏽"), Item("💅🏾"), Item("💅🏿"),
        Item("🤳"), Item("🤳🏻"), Item("🤳🏼"), Item("🤳🏽"), Item("🤳🏾"), Item("🤳🏿"), Item("💪"), Item("💪🏻"),
        Item("💪🏼"), Item("💪🏽"), Item("💪🏾"), Item("💪🏿"), Item("🦾"), Item("🦿"), Item("🦵"), Item("🦵🏻"),
        Item("🦵🏼"), Item("🦵🏽"), Item("🦵🏾"), Item("🦵🏿"), Item("🦶"), Item("🦶🏻"), Item("🦶🏼"), Item("🦶🏽"),
        Item("🦶🏾"), Item("🦶🏿"), Item("👂"), Item("👂🏻"), Item("👂🏼"), Item("👂🏽"), Item("👂🏾"), Item("👂🏿"),
        Item("🦻"), Item("🦻🏻"), Item("🦻🏼"), Item("🦻🏽"), Item("🦻🏾"), Item("🦻🏿"), Item("👃"), Item("👃🏻"),
        Item("👃🏼"), Item("👃🏽"), Item("👃🏾"), Item("👃🏿"), Item("🧠"), Item("🫀"), Item("🫁"), Item("🦷"),
        Item("🦴"), Item("👀"), Item("👁️"), Item("👅"), Item("👄"), Item("🫦"), Item("👶"), Item("👶🏻"),
        Item("👶🏼"), Item("👶🏽"), Item("👶🏾"), Item("👶🏿"), Item("🧒"), Item("🧒🏻"), Item("🧒🏼"), Item("🧒🏽"),
        Item("🧒🏾"), Item("🧒🏿"), Item("👦"), Item("👦🏻"), Item("👦🏼"), Item("👦🏽"), Item("👦🏾"), Item("👦🏿"),
        Item("👧"), Item("👧🏻"), Item("👧🏼"), Item("👧🏽"), Item("👧🏾"), Item("👧🏿"), Item("🧑"), Item("🧑🏻"),
        Item("🧑🏼"), Item("🧑🏽"), Item("🧑🏾"), Item("🧑🏿"), Item("👱"), Item("👱🏻"), Item("👱🏼"), Item("👱🏽"),
        Item("👱🏾"), Item("👱🏿"), Item("👨"), Item("👨🏻"), Item("👨🏼"), Item("👨🏽"), Item("👨🏾"), Item("👨🏿"),
        Item("🧔"), Item("🧔🏻"), Item("🧔🏼"), Item("🧔🏽"), Item("🧔🏾"), Item("🧔🏿"), Item("🧔‍♂️"), Item("🧔🏻‍♂️"),
        Item("🧔🏼‍♂️"), Item("🧔🏽‍♂️"), Item("🧔🏾‍♂️"), Item("🧔🏿‍♂️"), Item("🧔‍♀️"), Item("🧔🏻‍♀️"), Item("🧔🏼‍♀️"), Item("🧔🏽‍♀️"),
        Item("🧔🏾‍♀️"), Item("🧔🏿‍♀️"), Item("👨‍🦰"), Item("👨🏻‍🦰"), Item("👨🏼‍🦰"), Item("👨🏽‍🦰"), Item("👨🏾‍🦰"), Item("👨🏿‍🦰"),
        Item("👨‍🦱"), Item("👨🏻‍🦱"), Item("👨🏼‍🦱"), Item("👨🏽‍🦱"), Item("👨🏾‍🦱"), Item("👨🏿‍🦱"), Item("👨‍🦳"), Item("👨🏻‍🦳"),
        Item("👨🏼‍🦳"), Item("👨🏽‍🦳"), Item("👨🏾‍🦳"), Item("👨🏿‍🦳"), Item("👨‍🦲"), Item("👨🏻‍🦲"), Item("👨🏼‍🦲"), Item("👨🏽‍🦲"),
        Item("👨🏾‍🦲"), Item("👨🏿‍🦲"), Item("👩"), Item("👩🏻"), Item("👩🏼"), Item("👩🏽"), Item("👩🏾"), Item("👩🏿"),
        Item("👩‍🦰"), Item("👩🏻‍🦰"), Item("👩🏼‍🦰"), Item("👩🏽‍🦰"), Item("👩🏾‍🦰"), Item("👩🏿‍🦰"), Item("🧑‍🦰"), Item("🧑🏻‍🦰"),
        Item("🧑🏼‍🦰"), Item("🧑🏽‍🦰"), Item("🧑🏾‍🦰"), Item("🧑🏿‍🦰"), Item("👩‍🦱"), Item("👩🏻‍🦱"), Item("👩🏼‍🦱"), Item("👩🏽‍🦱"),
        Item("👩🏾‍🦱"), Item("👩🏿‍🦱"), Item("🧑‍🦱"), Item("🧑🏻‍🦱"), Item("🧑🏼‍🦱"), Item("🧑🏽‍🦱"), Item("🧑🏾‍🦱"), Item("🧑🏿‍🦱"),
        Item("👩‍🦳"), Item("👩🏻‍🦳"), Item("👩🏼‍🦳"), Item("👩🏽‍🦳"), Item("👩🏾‍🦳"), Item("👩🏿‍🦳"), Item("🧑‍🦳"), Item("🧑🏻‍🦳"),
        Item("🧑🏼‍🦳"), Item("🧑🏽‍🦳"), Item("🧑🏾‍🦳"), Item("🧑🏿‍🦳"), Item("👩‍🦲"), Item("👩🏻‍🦲"), Item("👩🏼‍🦲"), Item("👩🏽‍🦲"),
        Item("👩🏾‍🦲"), Item("👩🏿‍🦲"), Item("🧑‍🦲"), Item("🧑🏻‍🦲"), Item("🧑🏼‍🦲"), Item("🧑🏽‍🦲"), Item("🧑🏾‍🦲"), Item("🧑🏿‍🦲"),
        Item("👱‍♀️"), Item("👱🏻‍♀️"), Item("👱🏼‍♀️"), Item("👱🏽‍♀️"), Item("👱🏾‍♀️"), Item("👱🏿‍♀️"), Item("👱‍♂️"), Item("👱🏻‍♂️"),
        Item("👱🏼‍♂️"), Item("👱🏽‍♂️"), Item("👱🏾‍♂️"), Item("👱🏿‍♂️"), Item("🧓"), Item("🧓🏻"), Item("🧓🏼"), Item("🧓🏽"),
        Item("🧓🏾"), Item("🧓🏿"), Item("👴"), Item("👴🏻"), Item("👴🏼"), Item("👴🏽"), Item("👴🏾"), Item("👴🏿"),
        Item("👵"), Item("👵🏻"), Item("👵🏼"), Item("👵🏽"), Item("👵🏾"), Item("👵🏿"), Item("🙍"), Item("🙍🏻"),
        Item("🙍🏼"), Item("🙍🏽"), Item("🙍🏾"), Item("🙍🏿"), Item("🙍‍♂️"), Item("🙍🏻‍♂️"), Item("🙍🏼‍♂️"), Item("🙍🏽‍♂️"),
        Item("🙍🏾‍♂️"), Item("🙍🏿‍♂️"), Item("🙍‍♀️"), Item("🙍🏻‍♀️"), Item("🙍🏼‍♀️"), Item("🙍🏽‍♀️"), Item("🙍🏾‍♀️"), Item("🙍🏿‍♀️"),
        Item("🙎"), Item("🙎🏻"), Item("🙎🏼"), Item("🙎🏽"), Item("🙎🏾"), Item("🙎🏿"), Item("🙎‍♂️"), Item("🙎🏻‍♂️"),
        Item("🙎🏼‍♂️"), Item("🙎🏽‍♂️"), Item("🙎🏾‍♂️"), Item("🙎🏿‍♂️"), Item("🙎‍♀️"), Item("🙎🏻‍♀️"), Item("🙎🏼‍♀️"), Item("🙎🏽‍♀️"),
        Item("🙎🏾‍♀️"), Item("🙎🏿‍♀️"), Item("🙅"), Item("🙅🏻"), Item("🙅🏼"), Item("🙅🏽"), Item("🙅🏾"), Item("🙅🏿"),
        Item("🙅‍♂️"), Item("🙅🏻‍♂️"), Item("🙅🏼‍♂️"), Item("🙅🏽‍♂️"), Item("🙅🏾‍♂️"), Item("🙅🏿‍♂️"), Item("🙅‍♀️"), Item("🙅🏻‍♀️"),
        Item("🙅🏼‍♀️"), Item("🙅🏽‍♀️"), Item("🙅🏾‍♀️"), Item("🙅🏿‍♀️"), Item("🙆"), Item("🙆🏻"), Item("🙆🏼"), Item("🙆🏽"),
        Item("🙆🏾"), Item("🙆🏿"), Item("🙆‍♂️"), Item("🙆🏻‍♂️"), Item("🙆🏼‍♂️"), Item("🙆🏽‍♂️"), Item("🙆🏾‍♂️"), Item("🙆🏿‍♂️"),
        Item("🙆‍♀️"), Item("🙆🏻‍♀️"), Item("🙆🏼‍♀️"), Item("🙆🏽‍♀️"), Item("🙆🏾‍♀️"), Item("🙆🏿‍♀️"), Item("💁"), Item("💁🏻"),
        Item("💁🏼"), Item("💁🏽"), Item("💁🏾"), Item("💁🏿"), Item("💁‍♂️"), Item("💁🏻‍♂️"), Item("💁🏼‍♂️"), Item("💁🏽‍♂️"),
        Item("💁🏾‍♂️"), Item("💁🏿‍♂️"), Item("💁‍♀️"), Item("💁🏻‍♀️"), Item("💁🏼‍♀️"), Item("💁🏽‍♀️"), Item("💁🏾‍♀️"), Item("💁🏿‍♀️"),
        Item("🙋"), Item("🙋🏻"), Item("🙋🏼"), Item("🙋🏽"), Item("🙋🏾"), Item("🙋🏿"), Item("🙋‍♂️"), Item("🙋🏻‍♂️"),
        Item("🙋🏼‍♂️"), Item("🙋🏽‍♂️"), Item("🙋🏾‍♂️"), Item("🙋🏿‍♂️"), Item("🙋‍♀️"), Item("🙋🏻‍♀️"), Item("🙋🏼‍♀️"), Item("🙋🏽‍♀️"),
        Item("🙋🏾‍♀️"), Item("🙋🏿‍♀️"), Item("🧏"), Item("🧏🏻"), Item("🧏🏼"), Item("🧏🏽"), Item("🧏🏾"), Item("🧏🏿"),
        Item("🧏‍♂️"), Item("🧏🏻‍♂️"), Item("🧏🏼‍♂️"), Item("🧏🏽‍♂️"), Item("🧏🏾‍♂️"), Item("🧏🏿‍♂️"), Item("🧏‍♀️"), Item("🧏🏻‍♀️"),
        Item("🧏🏼‍♀️"), Item("🧏🏽‍♀️"), Item("🧏🏾‍♀️"), Item("🧏🏿‍♀️"), Item("🙇"), Item("🙇🏻"), Item("🙇🏼"), Item("🙇🏽"),
        Item("🙇🏾"), Item("🙇🏿"), Item("🙇‍♂️"), Item("🙇🏻‍♂️"), Item("🙇🏼‍♂️"), Item("🙇🏽‍♂️"), Item("🙇🏾‍♂️"), Item("🙇🏿‍♂️"),
        Item("🙇‍♀️"), Item("🙇🏻‍♀️"), Item("🙇🏼‍♀️"), Item("🙇🏽‍♀️"), Item("🙇🏾‍♀️"), Item("🙇🏿‍♀️"), Item("🤦"), Item("🤦🏻"),
        Item("🤦🏼"), Item("🤦🏽"), Item("🤦🏾"), Item("🤦🏿"), Item("🤦‍♂️"), Item("🤦🏻‍♂️"), Item("🤦🏼‍♂️"), Item("🤦🏽‍♂️"),
        Item("🤦🏾‍♂️"), Item("🤦🏿‍♂️"), Item("🤦‍♀️"), Item("🤦🏻‍♀️"), Item("🤦🏼‍♀️"), Item("🤦🏽‍♀️"), Item("🤦🏾‍♀️"), Item("🤦🏿‍♀️"),
        Item("🤷"), Item("🤷🏻"), Item("🤷🏼"), Item("🤷🏽"), Item("🤷🏾"), Item("🤷🏿"), Item("🤷‍♂️"), Item("🤷🏻‍♂️"),
        Item("🤷🏼‍♂️"), Item("🤷🏽‍♂️"), Item("🤷🏾‍♂️"), Item("🤷🏿‍♂️"), Item("🤷‍♀️"), Item("🤷🏻‍♀️"), Item("🤷🏼‍♀️"), Item("🤷🏽‍♀️"),
        Item("🤷🏾‍♀️"), Item("🤷🏿‍♀️"), Item("🧑‍⚕️"), Item("🧑🏻‍⚕️"), Item("🧑🏼‍⚕️"), Item("🧑🏽‍⚕️"), Item("🧑🏾‍⚕️"), Item("🧑🏿‍⚕️"),
        Item("👨‍⚕️"), Item("👨🏻‍⚕️"), Item("👨🏼‍⚕️"), Item("👨🏽‍⚕️"), Item("👨🏾‍⚕️"), Item("👨🏿‍⚕️"), Item("👩‍⚕️"), Item("👩🏻‍⚕️"),
        Item("👩🏼‍⚕️"), Item("👩🏽‍⚕️"), Item("👩🏾‍⚕️"), Item("👩🏿‍⚕️"), Item("🧑‍🎓"), Item("🧑🏻‍🎓"), Item("🧑🏼‍🎓"), Item("🧑🏽‍🎓"),
        Item("🧑🏾‍🎓"), Item("🧑🏿‍🎓"), Item("👨‍🎓"), Item("👨🏻‍🎓"), Item("👨🏼‍🎓"), Item("👨🏽‍🎓"), Item("👨🏾‍🎓"), Item("👨🏿‍🎓"),
        Item("👩‍🎓"), Item("👩🏻‍🎓"), Item("👩🏼‍🎓"), Item("👩🏽‍🎓"), Item("👩🏾‍🎓"), Item("👩🏿‍🎓"), Item("🧑‍🏫"), Item("🧑🏻‍🏫"),
        Item("🧑🏼‍🏫"), Item("🧑🏽‍🏫"), Item("🧑🏾‍🏫"), Item("🧑🏿‍🏫"), Item("👨‍🏫"), Item("👨🏻‍🏫"), Item("👨🏼‍🏫"), Item("👨🏽‍🏫"),
        Item("👨🏾‍🏫"), Item("👨🏿‍🏫"), Item("👩‍🏫"), Item("👩🏻‍🏫"), Item("👩🏼‍🏫"), Item("👩🏽‍🏫"), Item("👩🏾‍🏫"), Item("👩🏿‍🏫"),
        Item("🧑‍⚖️"), Item("🧑🏻‍⚖️"), Item("🧑🏼‍⚖️"), Item("🧑🏽‍⚖️"), Item("🧑🏾‍⚖️"), Item("🧑🏿‍⚖️"), Item("👨‍⚖️"), Item("👨🏻‍⚖️"),
        Item("👨🏼‍⚖️"), Item("👨🏽‍⚖️"), Item("👨🏾‍⚖️"), Item("👨🏿‍⚖️"), Item("👩‍⚖️"), Item("👩🏻‍⚖️"), Item("👩🏼‍⚖️"), Item("👩🏽‍⚖️"),
        Item("👩🏾‍⚖️"), Item("👩🏿‍⚖️"), Item("🧑‍🌾"), Item("🧑🏻‍🌾"), Item("🧑🏼‍🌾"), Item("🧑🏽‍🌾"), Item("🧑🏾‍🌾"), Item("🧑🏿‍🌾"),
        Item("👨‍🌾"), Item("👨🏻‍🌾"), Item("👨🏼‍🌾"), Item("👨🏽‍🌾"), Item("👨🏾‍🌾"), Item("👨🏿‍🌾"), Item("👩‍🌾"), Item("👩🏻‍🌾"),
        Item("👩🏼‍🌾"), Item("👩🏽‍🌾"), Item("👩🏾‍🌾"), Item("👩🏿‍🌾"), Item("🧑‍🍳"), Item("🧑🏻‍🍳"), Item("🧑🏼‍🍳"), Item("🧑🏽‍🍳"),
        Item("🧑🏾‍🍳"), Item("🧑🏿‍🍳"), Item("👨‍🍳"), Item("👨🏻‍🍳"), Item("👨🏼‍🍳"), Item("👨🏽‍🍳"), Item("👨🏾‍🍳"), Item("👨🏿‍🍳"),
        Item("👩‍🍳"), Item("👩🏻‍🍳"), Item("👩🏼‍🍳"), Item("👩🏽‍🍳"), Item("👩🏾‍🍳"), Item("👩🏿‍🍳"), Item("🧑‍🔧"), Item("🧑🏻‍🔧"),
        Item("🧑🏼‍🔧"), Item("🧑🏽‍🔧"), Item("🧑🏾‍🔧"), Item("🧑🏿‍🔧"), Item("👨‍🔧"), Item("👨🏻‍🔧"), Item("👨🏼‍🔧"), Item("👨🏽‍🔧"),
        Item("👨🏾‍🔧"), Item("👨🏿‍🔧"), Item("👩‍🔧"), Item("👩🏻‍🔧"), Item("👩🏼‍🔧"), Item("👩🏽‍🔧"), Item("👩🏾‍🔧"), Item("👩🏿‍🔧"),
        Item("🧑‍🏭"), Item("🧑🏻‍🏭"), Item("🧑🏼‍🏭"), Item("🧑🏽‍🏭"), Item("🧑🏾‍🏭"), Item("🧑🏿‍🏭"), Item("👨‍🏭"), Item("👨🏻‍🏭"),
        Item("👨🏼‍🏭"), Item("👨🏽‍🏭"), Item("👨🏾‍🏭"), Item("👨🏿‍🏭"), Item("👩‍🏭"), Item("👩🏻‍🏭"), Item("👩🏼‍🏭"), Item("👩🏽‍🏭"),
        Item("👩🏾‍🏭"), Item("👩🏿‍🏭"), Item("🧑‍💼"), Item("🧑🏻‍💼"), Item("🧑🏼‍💼"), Item("🧑🏽‍💼"), Item("🧑🏾‍💼"), Item("🧑🏿‍💼"),
        Item("👨‍💼"), Item("👨🏻‍💼"), Item("👨🏼‍💼"), Item("👨🏽‍💼"), Item("👨🏾‍💼"), Item("👨🏿‍💼"), Item("👩‍💼"), Item("👩🏻‍💼"),
        Item("👩🏼‍💼"), Item("👩🏽‍💼"), Item("👩🏾‍💼"), Item("👩🏿‍💼"), Item("🧑‍🔬"), Item("🧑🏻‍🔬"), Item("🧑🏼‍🔬"), Item("🧑🏽‍🔬"),
        Item("🧑🏾‍🔬"), Item("🧑🏿‍🔬"), Item("👨‍🔬"), Item("👨🏻‍🔬"), Item("👨🏼‍🔬"), Item("👨🏽‍🔬"), Item("👨🏾‍🔬"), Item("👨🏿‍🔬"),
        Item("👩‍🔬"), Item("👩🏻‍🔬"), Item("👩🏼‍🔬"), Item("👩🏽‍🔬"), Item("👩🏾‍🔬"), Item("👩🏿‍🔬"), Item("🧑‍💻"), Item("🧑🏻‍💻"),
        Item("🧑🏼‍💻"), Item("🧑🏽‍💻"), Item("🧑🏾‍💻"), Item("🧑🏿‍💻"), Item("👨‍💻"), Item("👨🏻‍💻"), Item("👨🏼‍💻"), Item("👨🏽‍💻"),
        Item("👨🏾‍💻"), Item("👨🏿‍💻"), Item("👩‍💻"), Item("👩🏻‍💻"), Item("👩🏼‍💻"), Item("👩🏽‍💻"), Item("👩🏾‍💻"), Item("👩🏿‍💻"),
        Item("🧑‍🎤"), Item("🧑🏻‍🎤"), Item("🧑🏼‍🎤"), Item("🧑🏽‍🎤"), Item("🧑🏾‍🎤"), Item("🧑🏿‍🎤"), Item("👨‍🎤"), Item("👨🏻‍🎤"),
        Item("👨🏼‍🎤"), Item("👨🏽‍🎤"), Item("👨🏾‍🎤"), Item("👨🏿‍🎤"), Item("👩‍🎤"), Item("👩🏻‍🎤"), Item("👩🏼‍🎤"), Item("👩🏽‍🎤"),
        Item("👩🏾‍🎤"), Item("👩🏿‍🎤"), Item("🧑‍🎨"), Item("🧑🏻‍🎨"), Item("🧑🏼‍🎨"), Item("🧑🏽‍🎨"), Item("🧑🏾‍🎨"), Item("🧑🏿‍🎨"),
        Item("👨‍🎨"), Item("👨🏻‍🎨"), Item("👨🏼‍🎨"), Item("👨🏽‍🎨"), Item("👨🏾‍🎨"), Item("👨🏿‍🎨"), Item("👩‍🎨"), Item("👩🏻‍🎨"),
        Item("👩🏼‍🎨"), Item("👩🏽‍🎨"), Item("👩🏾‍🎨"), Item("👩🏿‍🎨"), Item("🧑‍✈️"), Item("🧑🏻‍✈️"), Item("🧑🏼‍✈️"), Item("🧑🏽‍✈️"),
        Item("🧑🏾‍✈️"), Item("🧑🏿‍✈️"), Item("👨‍✈️"), Item("👨🏻‍✈️"), Item("👨🏼‍✈️"), Item("👨🏽‍✈️"), Item("👨🏾‍✈️"), Item("👨🏿‍✈️"),
        Item("👩‍✈️"), Item("👩🏻‍✈️"), Item("👩🏼‍✈️"), Item("👩🏽‍✈️"), Item("👩🏾‍✈️"), Item("👩🏿‍✈️"), Item("🧑‍🚀"), Item("🧑🏻‍🚀"),
        Item("🧑🏼‍🚀"), Item("🧑🏽‍🚀"), Item("🧑🏾‍🚀"), Item("🧑🏿‍🚀"), Item("👨‍🚀"), Item("👨🏻‍🚀"), Item("👨🏼‍🚀"), Item("👨🏽‍🚀"),
        Item("👨🏾‍🚀"), Item("👨🏿‍🚀"), Item("👩‍🚀"), Item("👩🏻‍🚀"), Item("👩🏼‍🚀"), Item("👩🏽‍🚀"), Item("👩🏾‍🚀"), Item("👩🏿‍🚀"),
        Item("🧑‍🚒"), Item("🧑🏻‍🚒"), Item("🧑🏼‍🚒"), Item("🧑🏽‍🚒"), Item("🧑🏾‍🚒"), Item("🧑🏿‍🚒"), Item("👨‍🚒"), Item("👨🏻‍🚒"),
        Item("👨🏼‍🚒"), Item("👨🏽‍🚒"), Item("👨🏾‍🚒"), Item("👨🏿‍🚒"), Item("👩‍🚒"), Item("👩🏻‍🚒"), Item("👩🏼‍🚒"), Item("👩🏽‍🚒"),
        Item("👩🏾‍🚒"), Item("👩🏿‍🚒"), Item("👮"), Item("👮🏻"), Item("👮🏼"), Item("👮🏽"), Item("👮🏾"), Item("👮🏿"),
        Item("👮‍♂️"), Item("👮🏻‍♂️"), Item("👮🏼‍♂️"), Item("👮🏽‍♂️"), Item("👮🏾‍♂️"), Item("👮🏿‍♂️"), Item("👮‍♀️"), Item("👮🏻‍♀️"),
        Item("👮🏼‍♀️"), Item("👮🏽‍♀️"), Item("👮🏾‍♀️"), Item("👮🏿‍♀️"), Item("🕵️"), Item("🕵🏻"), Item("🕵🏼"), Item("🕵🏽"),
        Item("🕵🏾"), Item("🕵🏿"), Item("🕵️‍♂️"), Item("🕵🏻‍♂️"), Item("🕵🏼‍♂️"), Item("🕵🏽‍♂️"), Item("🕵🏾‍♂️"), Item("🕵🏿‍♂️"),
        Item("🕵️‍♀️"), Item("🕵🏻‍♀️"), Item("🕵🏼‍♀️"), Item("🕵🏽‍♀️"), Item("🕵🏾‍♀️"), Item("🕵🏿‍♀️"), Item("💂"), Item("💂🏻"),
        Item("💂🏼"), Item("💂🏽"), Item("💂🏾"), Item("💂🏿"), Item("💂‍♂️"), Item("💂🏻‍♂️"), Item("💂🏼‍♂️"), Item("💂🏽‍♂️"),
        Item("💂🏾‍♂️"), Item("💂🏿‍♂️"), Item("💂‍♀️"), Item("💂🏻‍♀️"), Item("💂🏼‍♀️"), Item("💂🏽‍♀️"), Item("💂🏾‍♀️"), Item("💂🏿‍♀️"),
        Item("🥷"), Item("🥷🏻"), Item("🥷🏼"), Item("🥷🏽"), Item("🥷🏾"), Item("🥷🏿"), Item("👷"), Item("👷🏻"),
        Item("👷🏼"), Item("👷🏽"), Item("👷🏾"), Item("👷🏿"), Item("👷‍♂️"), Item("👷🏻‍♂️"), Item("👷🏼‍♂️"), Item("👷🏽‍♂️"),
        Item("👷🏾‍♂️"), Item("👷🏿‍♂️"), Item("👷‍♀️"), Item("👷🏻‍♀️"), Item("👷🏼‍♀️"), Item("👷🏽‍♀️"), Item("👷🏾‍♀️"), Item("👷🏿‍♀️"),
        Item("🫅"), Item("🫅🏻"), Item("🫅🏼"), Item("🫅🏽"), Item("🫅🏾"), Item("🫅🏿"), Item("🤴"), Item("🤴🏻"),
        Item("🤴🏼"), Item("🤴🏽"), Item("🤴🏾"), Item("🤴🏿"), Item("👸"), Item("👸🏻"), Item("👸🏼"), Item("👸🏽"),
        Item("👸🏾"), Item("👸🏿"), Item("👳"), Item("👳🏻"), Item("👳🏼"), Item("👳🏽"), Item("👳🏾"), Item("👳🏿"),
        Item("👳‍♂️"), Item("👳🏻‍♂️"), Item("👳🏼‍♂️"), Item("👳🏽‍♂️"), Item("👳🏾‍♂️"), Item("👳🏿‍♂️"), Item("👳‍♀️"), Item("👳🏻‍♀️"),
        Item("👳🏼‍♀️"), Item("👳🏽‍♀️"), Item("👳🏾‍♀️"), Item("👳🏿‍♀️"), Item("👲"), Item("👲🏻"), Item("👲🏼"), Item("👲🏽"),
        Item("👲🏾"), Item("👲🏿"), Item("🧕"), Item("🧕🏻"), Item("🧕🏼"), Item("🧕🏽"), Item("🧕🏾"), Item("🧕🏿"),
        Item("🤵"), Item("🤵🏻"), Item("🤵🏼"), Item("🤵🏽"), Item("🤵🏾"), Item("🤵🏿"), Item("🤵‍♂️"), Item("🤵🏻‍♂️"),
        Item("🤵🏼‍♂️"), Item("🤵🏽‍♂️"), Item("🤵🏾‍♂️"), Item("🤵🏿‍♂️"), Item("🤵‍♀️"), Item("🤵🏻‍♀️"), Item("🤵🏼‍♀️"), Item("🤵🏽‍♀️"),
        Item("🤵🏾‍♀️"), Item("🤵🏿‍♀️"), Item("👰"), Item("👰🏻"), Item("👰🏼"), Item("👰🏽"), Item("👰🏾"), Item("👰🏿"),
        Item("👰‍♂️"), Item("👰🏻‍♂️"), Item("👰🏼‍♂️"), Item("👰🏽‍♂️"), Item("👰🏾‍♂️"), Item("👰🏿‍♂️"), Item("👰‍♀️"), Item("👰🏻‍♀️"),
        Item("👰🏼‍♀️"), Item("👰🏽‍♀️"), Item("👰🏾‍♀️"), Item("👰🏿‍♀️"), Item("🤰"), Item("🤰🏻"), Item("🤰🏼"), Item("🤰🏽"),
        Item("🤰🏾"), Item("🤰🏿"), Item("🫃"), Item("🫃🏻"), Item("🫃🏼"), Item("🫃🏽"), Item("🫃🏾"), Item("🫃🏿"),
        Item("🫄"), Item("🫄🏻"), Item("🫄🏼"), Item("🫄🏽"), Item("🫄🏾"), Item("🫄🏿"), Item("🤱"), Item("🤱🏻"),
        Item("🤱🏼"), Item("🤱🏽"), Item("🤱🏾"), Item("🤱🏿"), Item("👩‍🍼"), Item("👩🏻‍🍼"), Item("👩🏼‍🍼"), Item("👩🏽‍🍼"),
        Item("👩🏾‍🍼"), Item("👩🏿‍🍼"), Item("👨‍🍼"), Item("👨🏻‍🍼"), Item("👨🏼‍🍼"), Item("👨🏽‍🍼"), Item("👨🏾‍🍼"), Item("👨🏿‍🍼"),
        Item("🧑‍🍼"), Item("🧑🏻‍🍼"), Item("🧑🏼‍🍼"), Item("🧑🏽‍🍼"), Item("🧑🏾‍🍼"), Item("🧑🏿‍🍼"), Item("👼"), Item("👼🏻"),
        Item("👼🏼"), Item("👼🏽"), Item("👼🏾"), Item("👼🏿"), Item("🎅"), Item("🎅🏻"), Item("🎅🏼"), Item("🎅🏽"),
        Item("🎅🏾"), Item("🎅🏿"), Item("🤶"), Item("🤶🏻"), Item("🤶🏼"), Item("🤶🏽"), Item("🤶🏾"), Item("🤶🏿"),
        Item("🧑‍🎄"), Item("🧑🏻‍🎄"), Item("🧑🏼‍🎄"), Item("🧑🏽‍🎄"), Item("🧑🏾‍🎄"), Item("🧑🏿‍🎄"), Item("🦸"), Item("🦸🏻"),
        Item("🦸🏼"), Item("🦸🏽"), Item("🦸🏾"), Item("🦸🏿"), Item("🦸‍♂️"), Item("🦸🏻‍♂️"), Item("🦸🏼‍♂️"), Item("🦸🏽‍♂️"),
        Item("🦸🏾‍♂️"), Item("🦸🏿‍♂️"), Item("🦸‍♀️"), Item("🦸🏻‍♀️"), Item("🦸🏼‍♀️"), Item("🦸🏽‍♀️"), Item("🦸🏾‍♀️"), Item("🦸🏿‍♀️"),
        Item("🦹"), Item("🦹🏻"), Item("🦹🏼"), Item("🦹🏽"), Item("🦹🏾"), Item("🦹🏿"), Item("🦹‍♂️"), Item("🦹🏻‍♂️"),
        Item("🦹🏼‍♂️"), Item("🦹🏽‍♂️"), Item("🦹🏾‍♂️"), Item("🦹🏿‍♂️"), Item("🦹‍♀️"), Item("🦹🏻‍♀️"), Item("🦹🏼‍♀️"), Item("🦹🏽‍♀️"),
        Item("🦹🏾‍♀️"), Item("🦹🏿‍♀️"), Item("🧙"), Item("🧙🏻"), Item("🧙🏼"), Item("🧙🏽"), Item("🧙🏾"), Item("🧙🏿"),
        Item("🧙‍♂️"), Item("🧙🏻‍♂️"), Item("🧙🏼‍♂️"), Item("🧙🏽‍♂️"), Item("🧙🏾‍♂️"), Item("🧙🏿‍♂️"), Item("🧙‍♀️"), Item("🧙🏻‍♀️"),
        Item("🧙🏼‍♀️"), Item("🧙🏽‍♀️"), Item("🧙🏾‍♀️"), Item("🧙🏿‍♀️"), Item("🧚"), Item("🧚🏻"), Item("🧚🏼"), Item("🧚🏽"),
        Item("🧚🏾"), Item("🧚🏿"), Item("🧚‍♂️"), Item("🧚🏻‍♂️"), Item("🧚🏼‍♂️"), Item("🧚🏽‍♂️"), Item("🧚🏾‍♂️"), Item("🧚🏿‍♂️"),
        Item("🧚‍♀️"), Item("🧚🏻‍♀️"), Item("🧚🏼‍♀️"), Item("🧚🏽‍♀️"), Item("🧚🏾‍♀️"), Item("🧚🏿‍♀️"), Item("🧛"), Item("🧛🏻"),
        Item("🧛🏼"), Item("🧛🏽"), Item("🧛🏾"), Item("🧛🏿"), Item("🧛‍♂️"), Item("🧛🏻‍♂️"), Item("🧛🏼‍♂️"), Item("🧛🏽‍♂️"),
        Item("🧛🏾‍♂️"), Item("🧛🏿‍♂️"), Item("🧛‍♀️"), Item("🧛🏻‍♀️"), Item("🧛🏼‍♀️"), Item("🧛🏽‍♀️"), Item("🧛🏾‍♀️"), Item("🧛🏿‍♀️"),
        Item("🧜"), Item("🧜🏻"), Item("🧜🏼"), Item("🧜🏽"), Item("🧜🏾"), Item("🧜🏿"), Item("🧜‍♂️"), Item("🧜🏻‍♂️"),
        Item("🧜🏼‍♂️"), Item("🧜🏽‍♂️"), Item("🧜🏾‍♂️"), Item("🧜🏿‍♂️"), Item("🧜‍♀️"), Item("🧜🏻‍♀️"), Item("🧜🏼‍♀️"), Item("🧜🏽‍♀️"),
        Item("🧜🏾‍♀️"), Item("🧜🏿‍♀️"), Item("🧝"), Item("🧝🏻"), Item("🧝🏼"), Item("🧝🏽"), Item("🧝🏾"), Item("🧝🏿"),
        Item("🧝‍♂️"), Item("🧝🏻‍♂️"), Item("🧝🏼‍♂️"), Item("🧝🏽‍♂️"), Item("🧝🏾‍♂️"), Item("🧝🏿‍♂️"), Item("🧝‍♀️"), Item("🧝🏻‍♀️"),
        Item("🧝🏼‍♀️"), Item("🧝🏽‍♀️"), Item("🧝🏾‍♀️"), Item("🧝🏿‍♀️"), Item("🧞"), Item("🧞‍♂️"), Item("🧞‍♀️"), Item("🧟"),
        Item("🧟‍♂️"), Item("🧟‍♀️"), Item("🧌"), Item("🫈"), Item("💆"), Item("💆🏻"), Item("💆🏼"), Item("💆🏽"),
        Item("💆🏾"), Item("💆🏿"), Item("💆‍♂️"), Item("💆🏻‍♂️"), Item("💆🏼‍♂️"), Item("💆🏽‍♂️"), Item("💆🏾‍♂️"), Item("💆🏿‍♂️"),
        Item("💆‍♀️"), Item("💆🏻‍♀️"), Item("💆🏼‍♀️"), Item("💆🏽‍♀️"), Item("💆🏾‍♀️"), Item("💆🏿‍♀️"), Item("💇"), Item("💇🏻"),
        Item("💇🏼"), Item("💇🏽"), Item("💇🏾"), Item("💇🏿"), Item("💇‍♂️"), Item("💇🏻‍♂️"), Item("💇🏼‍♂️"), Item("💇🏽‍♂️"),
        Item("💇🏾‍♂️"), Item("💇🏿‍♂️"), Item("💇‍♀️"), Item("💇🏻‍♀️"), Item("💇🏼‍♀️"), Item("💇🏽‍♀️"), Item("💇🏾‍♀️"), Item("💇🏿‍♀️"),
        Item("🚶"), Item("🚶🏻"), Item("🚶🏼"), Item("🚶🏽"), Item("🚶🏾"), Item("🚶🏿"), Item("🚶‍♂️"), Item("🚶🏻‍♂️"),
        Item("🚶🏼‍♂️"), Item("🚶🏽‍♂️"), Item("🚶🏾‍♂️"), Item("🚶🏿‍♂️"), Item("🚶‍♀️"), Item("🚶🏻‍♀️"), Item("🚶🏼‍♀️"), Item("🚶🏽‍♀️"),
        Item("🚶🏾‍♀️"), Item("🚶🏿‍♀️"), Item("🚶‍➡️"), Item("🚶🏻‍➡️"), Item("🚶🏼‍➡️"), Item("🚶🏽‍➡️"), Item("🚶🏾‍➡️"), Item("🚶🏿‍➡️"),
        Item("🚶‍♀️‍➡️"), Item("🚶🏻‍♀️‍➡️"), Item("🚶🏼‍♀️‍➡️"), Item("🚶🏽‍♀️‍➡️"), Item("🚶🏾‍♀️‍➡️"), Item("🚶🏿‍♀️‍➡️"), Item("🚶‍♂️‍➡️"), Item("🚶🏻‍♂️‍➡️"),
        Item("🚶🏼‍♂️‍➡️"), Item("🚶🏽‍♂️‍➡️"), Item("🚶🏾‍♂️‍➡️"), Item("🚶🏿‍♂️‍➡️"), Item("🧍"), Item("🧍🏻"), Item("🧍🏼"), Item("🧍🏽"),
        Item("🧍🏾"), Item("🧍🏿"), Item("🧍‍♂️"), Item("🧍🏻‍♂️"), Item("🧍🏼‍♂️"), Item("🧍🏽‍♂️"), Item("🧍🏾‍♂️"), Item("🧍🏿‍♂️"),
        Item("🧍‍♀️"), Item("🧍🏻‍♀️"), Item("🧍🏼‍♀️"), Item("🧍🏽‍♀️"), Item("🧍🏾‍♀️"), Item("🧍🏿‍♀️"), Item("🧎"), Item("🧎🏻"),
        Item("🧎🏼"), Item("🧎🏽"), Item("🧎🏾"), Item("🧎🏿"), Item("🧎‍♂️"), Item("🧎🏻‍♂️"), Item("🧎🏼‍♂️"), Item("🧎🏽‍♂️"),
        Item("🧎🏾‍♂️"), Item("🧎🏿‍♂️"), Item("🧎‍♀️"), Item("🧎🏻‍♀️"), Item("🧎🏼‍♀️"), Item("🧎🏽‍♀️"), Item("🧎🏾‍♀️"), Item("🧎🏿‍♀️"),
        Item("🧎‍➡️"), Item("🧎🏻‍➡️"), Item("🧎🏼‍➡️"), Item("🧎🏽‍➡️"), Item("🧎🏾‍➡️"), Item("🧎🏿‍➡️"), Item("🧎‍♀️‍➡️"), Item("🧎🏻‍♀️‍➡️"),
        Item("🧎🏼‍♀️‍➡️"), Item("🧎🏽‍♀️‍➡️"), Item("🧎🏾‍♀️‍➡️"), Item("🧎🏿‍♀️‍➡️"), Item("🧎‍♂️‍➡️"), Item("🧎🏻‍♂️‍➡️"), Item("🧎🏼‍♂️‍➡️"), Item("🧎🏽‍♂️‍➡️"),
        Item("🧎🏾‍♂️‍➡️"), Item("🧎🏿‍♂️‍➡️"), Item("🧑‍🦯"), Item("🧑🏻‍🦯"), Item("🧑🏼‍🦯"), Item("🧑🏽‍🦯"), Item("🧑🏾‍🦯"), Item("🧑🏿‍🦯"),
        Item("🧑‍🦯‍➡️"), Item("🧑🏻‍🦯‍➡️"), Item("🧑🏼‍🦯‍➡️"), Item("🧑🏽‍🦯‍➡️"), Item("🧑🏾‍🦯‍➡️"), Item("🧑🏿‍🦯‍➡️"), Item("👨‍🦯"), Item("👨🏻‍🦯"),
        Item("👨🏼‍🦯"), Item("👨🏽‍🦯"), Item("👨🏾‍🦯"), Item("👨🏿‍🦯"), Item("👨‍🦯‍➡️"), Item("👨🏻‍🦯‍➡️"), Item("👨🏼‍🦯‍➡️"), Item("👨🏽‍🦯‍➡️"),
        Item("👨🏾‍🦯‍➡️"), Item("👨🏿‍🦯‍➡️"), Item("👩‍🦯"), Item("👩🏻‍🦯"), Item("👩🏼‍🦯"), Item("👩🏽‍🦯"), Item("👩🏾‍🦯"), Item("👩🏿‍🦯"),
        Item("👩‍🦯‍➡️"), Item("👩🏻‍🦯‍➡️"), Item("👩🏼‍🦯‍➡️"), Item("👩🏽‍🦯‍➡️"), Item("👩🏾‍🦯‍➡️"), Item("👩🏿‍🦯‍➡️"), Item("🧑‍🦼"), Item("🧑🏻‍🦼"),
        Item("🧑🏼‍🦼"), Item("🧑🏽‍🦼"), Item("🧑🏾‍🦼"), Item("🧑🏿‍🦼"), Item("🧑‍🦼‍➡️"), Item("🧑🏻‍🦼‍➡️"), Item("🧑🏼‍🦼‍➡️"), Item("🧑🏽‍🦼‍➡️"),
        Item("🧑🏾‍🦼‍➡️"), Item("🧑🏿‍🦼‍➡️"), Item("👨‍🦼"), Item("👨🏻‍🦼"), Item("👨🏼‍🦼"), Item("👨🏽‍🦼"), Item("👨🏾‍🦼"), Item("👨🏿‍🦼"),
        Item("👨‍🦼‍➡️"), Item("👨🏻‍🦼‍➡️"), Item("👨🏼‍🦼‍➡️"), Item("👨🏽‍🦼‍➡️"), Item("👨🏾‍🦼‍➡️"), Item("👨🏿‍🦼‍➡️"), Item("👩‍🦼"), Item("👩🏻‍🦼"),
        Item("👩🏼‍🦼"), Item("👩🏽‍🦼"), Item("👩🏾‍🦼"), Item("👩🏿‍🦼"), Item("👩‍🦼‍➡️"), Item("👩🏻‍🦼‍➡️"), Item("👩🏼‍🦼‍➡️"), Item("👩🏽‍🦼‍➡️"),
        Item("👩🏾‍🦼‍➡️"), Item("👩🏿‍🦼‍➡️"), Item("🧑‍🦽"), Item("🧑🏻‍🦽"), Item("🧑🏼‍🦽"), Item("🧑🏽‍🦽"), Item("🧑🏾‍🦽"), Item("🧑🏿‍🦽"),
        Item("🧑‍🦽‍➡️"), Item("🧑🏻‍🦽‍➡️"), Item("🧑🏼‍🦽‍➡️"), Item("🧑🏽‍🦽‍➡️"), Item("🧑🏾‍🦽‍➡️"), Item("🧑🏿‍🦽‍➡️"), Item("👨‍🦽"), Item("👨🏻‍🦽"),
        Item("👨🏼‍🦽"), Item("👨🏽‍🦽"), Item("👨🏾‍🦽"), Item("👨🏿‍🦽"), Item("👨‍🦽‍➡️"), Item("👨🏻‍🦽‍➡️"), Item("👨🏼‍🦽‍➡️"), Item("👨🏽‍🦽‍➡️"),
        Item("👨🏾‍🦽‍➡️"), Item("👨🏿‍🦽‍➡️"), Item("👩‍🦽"), Item("👩🏻‍🦽"), Item("👩🏼‍🦽"), Item("👩🏽‍🦽"), Item("👩🏾‍🦽"), Item("👩🏿‍🦽"),
        Item("👩‍🦽‍➡️"), Item("👩🏻‍🦽‍➡️"), Item("👩🏼‍🦽‍➡️"), Item("👩🏽‍🦽‍➡️"), Item("👩🏾‍🦽‍➡️"), Item("👩🏿‍🦽‍➡️"), Item("🏃"), Item("🏃🏻"),
        Item("🏃🏼"), Item("🏃🏽"), Item("🏃🏾"), Item("🏃🏿"), Item("🏃‍♂️"), Item("🏃🏻‍♂️"), Item("🏃🏼‍♂️"), Item("🏃🏽‍♂️"),
        Item("🏃🏾‍♂️"), Item("🏃🏿‍♂️"), Item("🏃‍♀️"), Item("🏃🏻‍♀️"), Item("🏃🏼‍♀️"), Item("🏃🏽‍♀️"), Item("🏃🏾‍♀️"), Item("🏃🏿‍♀️"),
        Item("🏃‍➡️"), Item("🏃🏻‍➡️"), Item("🏃🏼‍➡️"), Item("🏃🏽‍➡️"), Item("🏃🏾‍➡️"), Item("🏃🏿‍➡️"), Item("🏃‍♀️‍➡️"), Item("🏃🏻‍♀️‍➡️"),
        Item("🏃🏼‍♀️‍➡️"), Item("🏃🏽‍♀️‍➡️"), Item("🏃🏾‍♀️‍➡️"), Item("🏃🏿‍♀️‍➡️"), Item("🏃‍♂️‍➡️"), Item("🏃🏻‍♂️‍➡️"), Item("🏃🏼‍♂️‍➡️"), Item("🏃🏽‍♂️‍➡️"),
        Item("🏃🏾‍♂️‍➡️"), Item("🏃🏿‍♂️‍➡️"), Item("🧑‍🩰"), Item("🧑🏻‍🩰"), Item("🧑🏼‍🩰"), Item("🧑🏽‍🩰"), Item("🧑🏾‍🩰"), Item("🧑🏿‍🩰"),
        Item("💃"), Item("💃🏻"), Item("💃🏼"), Item("💃🏽"), Item("💃🏾"), Item("💃🏿"), Item("🕺"), Item("🕺🏻"),
        Item("🕺🏼"), Item("🕺🏽"), Item("🕺🏾"), Item("🕺🏿"), Item("🕴️"), Item("🕴🏻"), Item("🕴🏼"), Item("🕴🏽"),
        Item("🕴🏾"), Item("🕴🏿"), Item("👯"), Item("👯🏻"), Item("👯🏼"), Item("👯🏽"), Item("👯🏾"), Item("👯🏿"),
        Item("👯‍♂️"), Item("👯🏻‍♂️"), Item("👯🏼‍♂️"), Item("👯🏽‍♂️"), Item("👯🏾‍♂️"), Item("👯🏿‍♂️"), Item("👯‍♀️"), Item("👯🏻‍♀️"),
        Item("👯🏼‍♀️"), Item("👯🏽‍♀️"), Item("👯🏾‍♀️"), Item("👯🏿‍♀️"), Item("🧑🏻‍🐰‍🧑🏼"), Item("🧑🏻‍🐰‍🧑🏽"), Item("🧑🏻‍🐰‍🧑🏾"), Item("🧑🏻‍🐰‍🧑🏿"),
        Item("🧑🏼‍🐰‍🧑🏻"), Item("🧑🏼‍🐰‍🧑🏽"), Item("🧑🏼‍🐰‍🧑🏾"), Item("🧑🏼‍🐰‍🧑🏿"), Item("🧑🏽‍🐰‍🧑🏻"), Item("🧑🏽‍🐰‍🧑🏼"), Item("🧑🏽‍🐰‍🧑🏾"), Item("🧑🏽‍🐰‍🧑🏿"),
        Item("🧑🏾‍🐰‍🧑🏻"), Item("🧑🏾‍🐰‍🧑🏼"), Item("🧑🏾‍🐰‍🧑🏽"), Item("🧑🏾‍🐰‍🧑🏿"), Item("🧑🏿‍🐰‍🧑🏻"), Item("🧑🏿‍🐰‍🧑🏼"), Item("🧑🏿‍🐰‍🧑🏽"), Item("🧑🏿‍🐰‍🧑🏾"),
        Item("👨🏻‍🐰‍👨🏼"), Item("👨🏻‍🐰‍👨🏽"), Item("👨🏻‍🐰‍👨🏾"), Item("👨🏻‍🐰‍👨🏿"), Item("👨🏼‍🐰‍👨🏻"), Item("👨🏼‍🐰‍👨🏽"), Item("👨🏼‍🐰‍👨🏾"), Item("👨🏼‍🐰‍👨🏿"),
        Item("👨🏽‍🐰‍👨🏻"), Item("👨🏽‍🐰‍👨🏼"), Item("👨🏽‍🐰‍👨🏾"), Item("👨🏽‍🐰‍👨🏿"), Item("👨🏾‍🐰‍👨🏻"), Item("👨🏾‍🐰‍👨🏼"), Item("👨🏾‍🐰‍👨🏽"), Item("👨🏾‍🐰‍👨🏿"),
        Item("👨🏿‍🐰‍👨🏻"), Item("👨🏿‍🐰‍👨🏼"), Item("👨🏿‍🐰‍👨🏽"), Item("👨🏿‍🐰‍👨🏾"), Item("👩🏻‍🐰‍👩🏼"), Item("👩🏻‍🐰‍👩🏽"), Item("👩🏻‍🐰‍👩🏾"), Item("👩🏻‍🐰‍👩🏿"),
        Item("👩🏼‍🐰‍👩🏻"), Item("👩🏼‍🐰‍👩🏽"), Item("👩🏼‍🐰‍👩🏾"), Item("👩🏼‍🐰‍👩🏿"), Item("👩🏽‍🐰‍👩🏻"), Item("👩🏽‍🐰‍👩🏼"), Item("👩🏽‍🐰‍👩🏾"), Item("👩🏽‍🐰‍👩🏿"),
        Item("👩🏾‍🐰‍👩🏻"), Item("👩🏾‍🐰‍👩🏼"), Item("👩🏾‍🐰‍👩🏽"), Item("👩🏾‍🐰‍👩🏿"), Item("👩🏿‍🐰‍👩🏻"), Item("👩🏿‍🐰‍👩🏼"), Item("👩🏿‍🐰‍👩🏽"), Item("👩🏿‍🐰‍👩🏾"),
        Item("🧖"), Item("🧖🏻"), Item("🧖🏼"), Item("🧖🏽"), Item("🧖🏾"), Item("🧖🏿"), Item("🧖‍♂️"), Item("🧖🏻‍♂️"),
        Item("🧖🏼‍♂️"), Item("🧖🏽‍♂️"), Item("🧖🏾‍♂️"), Item("🧖🏿‍♂️"), Item("🧖‍♀️"), Item("🧖🏻‍♀️"), Item("🧖🏼‍♀️"), Item("🧖🏽‍♀️"),
        Item("🧖🏾‍♀️"), Item("🧖🏿‍♀️"), Item("🧗"), Item("🧗🏻"), Item("🧗🏼"), Item("🧗🏽"), Item("🧗🏾"), Item("🧗🏿"),
        Item("🧗‍♂️"), Item("🧗🏻‍♂️"), Item("🧗🏼‍♂️"), Item("🧗🏽‍♂️"), Item("🧗🏾‍♂️"), Item("🧗🏿‍♂️"), Item("🧗‍♀️"), Item("🧗🏻‍♀️"),
        Item("🧗🏼‍♀️"), Item("🧗🏽‍♀️"), Item("🧗🏾‍♀️"), Item("🧗🏿‍♀️"), Item("🤺"), Item("🏇"), Item("🏇🏻"), Item("🏇🏼"),
        Item("🏇🏽"), Item("🏇🏾"), Item("🏇🏿"), Item("⛷️"), Item("🏂"), Item("🏂🏻"), Item("🏂🏼"), Item("🏂🏽"),
        Item("🏂🏾"), Item("🏂🏿"), Item("🏌️"), Item("🏌🏻"), Item("🏌🏼"), Item("🏌🏽"), Item("🏌🏾"), Item("🏌🏿"),
        Item("🏌️‍♂️"), Item("🏌🏻‍♂️"), Item("🏌🏼‍♂️"), Item("🏌🏽‍♂️"), Item("🏌🏾‍♂️"), Item("🏌🏿‍♂️"), Item("🏌️‍♀️"), Item("🏌🏻‍♀️"),
        Item("🏌🏼‍♀️"), Item("🏌🏽‍♀️"), Item("🏌🏾‍♀️"), Item("🏌🏿‍♀️"), Item("🏄"), Item("🏄🏻"), Item("🏄🏼"), Item("🏄🏽"),
        Item("🏄🏾"), Item("🏄🏿"), Item("🏄‍♂️"), Item("🏄🏻‍♂️"), Item("🏄🏼‍♂️"), Item("🏄🏽‍♂️"), Item("🏄🏾‍♂️"), Item("🏄🏿‍♂️"),
        Item("🏄‍♀️"), Item("🏄🏻‍♀️"), Item("🏄🏼‍♀️"), Item("🏄🏽‍♀️"), Item("🏄🏾‍♀️"), Item("🏄🏿‍♀️"), Item("🚣"), Item("🚣🏻"),
        Item("🚣🏼"), Item("🚣🏽"), Item("🚣🏾"), Item("🚣🏿"), Item("🚣‍♂️"), Item("🚣🏻‍♂️"), Item("🚣🏼‍♂️"), Item("🚣🏽‍♂️"),
        Item("🚣🏾‍♂️"), Item("🚣🏿‍♂️"), Item("🚣‍♀️"), Item("🚣🏻‍♀️"), Item("🚣🏼‍♀️"), Item("🚣🏽‍♀️"), Item("🚣🏾‍♀️"), Item("🚣🏿‍♀️"),
        Item("🏊"), Item("🏊🏻"), Item("🏊🏼"), Item("🏊🏽"), Item("🏊🏾"), Item("🏊🏿"), Item("🏊‍♂️"), Item("🏊🏻‍♂️"),
        Item("🏊🏼‍♂️"), Item("🏊🏽‍♂️"), Item("🏊🏾‍♂️"), Item("🏊🏿‍♂️"), Item("🏊‍♀️"), Item("🏊🏻‍♀️"), Item("🏊🏼‍♀️"), Item("🏊🏽‍♀️"),
        Item("🏊🏾‍♀️"), Item("🏊🏿‍♀️"), Item("⛹️"), Item("⛹🏻"), Item("⛹🏼"), Item("⛹🏽"), Item("⛹🏾"), Item("⛹🏿"),
        Item("⛹️‍♂️"), Item("⛹🏻‍♂️"), Item("⛹🏼‍♂️"), Item("⛹🏽‍♂️"), Item("⛹🏾‍♂️"), Item("⛹🏿‍♂️"), Item("⛹️‍♀️"), Item("⛹🏻‍♀️"),
        Item("⛹🏼‍♀️"), Item("⛹🏽‍♀️"), Item("⛹🏾‍♀️"), Item("⛹🏿‍♀️"), Item("🏋️"), Item("🏋🏻"), Item("🏋🏼"), Item("🏋🏽"),
        Item("🏋🏾"), Item("🏋🏿"), Item("🏋️‍♂️"), Item("🏋🏻‍♂️"), Item("🏋🏼‍♂️"), Item("🏋🏽‍♂️"), Item("🏋🏾‍♂️"), Item("🏋🏿‍♂️"),
        Item("🏋️‍♀️"), Item("🏋🏻‍♀️"), Item("🏋🏼‍♀️"), Item("🏋🏽‍♀️"), Item("🏋🏾‍♀️"), Item("🏋🏿‍♀️"), Item("🚴"), Item("🚴🏻"),
        Item("🚴🏼"), Item("🚴🏽"), Item("🚴🏾"), Item("🚴🏿"), Item("🚴‍♂️"), Item("🚴🏻‍♂️"), Item("🚴🏼‍♂️"), Item("🚴🏽‍♂️"),
        Item("🚴🏾‍♂️"), Item("🚴🏿‍♂️"), Item("🚴‍♀️"), Item("🚴🏻‍♀️"), Item("🚴🏼‍♀️"), Item("🚴🏽‍♀️"), Item("🚴🏾‍♀️"), Item("🚴🏿‍♀️"),
        Item("🚵"), Item("🚵🏻"), Item("🚵🏼"), Item("🚵🏽"), Item("🚵🏾"), Item("🚵🏿"), Item("🚵‍♂️"), Item("🚵🏻‍♂️"),
        Item("🚵🏼‍♂️"), Item("🚵🏽‍♂️"), Item("🚵🏾‍♂️"), Item("🚵🏿‍♂️"), Item("🚵‍♀️"), Item("🚵🏻‍♀️"), Item("🚵🏼‍♀️"), Item("🚵🏽‍♀️"),
        Item("🚵🏾‍♀️"), Item("🚵🏿‍♀️"), Item("🤸"), Item("🤸🏻"), Item("🤸🏼"), Item("🤸🏽"), Item("🤸🏾"), Item("🤸🏿"),
        Item("🤸‍♂️"), Item("🤸🏻‍♂️"), Item("🤸🏼‍♂️"), Item("🤸🏽‍♂️"), Item("🤸🏾‍♂️"), Item("🤸🏿‍♂️"), Item("🤸‍♀️"), Item("🤸🏻‍♀️"),
        Item("🤸🏼‍♀️"), Item("🤸🏽‍♀️"), Item("🤸🏾‍♀️"), Item("🤸🏿‍♀️"), Item("🤼"), Item("🤼🏻"), Item("🤼🏼"), Item("🤼🏽"),
        Item("🤼🏾"), Item("🤼🏿"), Item("🤼‍♂️"), Item("🤼🏻‍♂️"), Item("🤼🏼‍♂️"), Item("🤼🏽‍♂️"), Item("🤼🏾‍♂️"), Item("🤼🏿‍♂️"),
        Item("🤼‍♀️"), Item("🤼🏻‍♀️"), Item("🤼🏼‍♀️"), Item("🤼🏽‍♀️"), Item("🤼🏾‍♀️"), Item("🤼🏿‍♀️"), Item("🧑🏻‍🫯‍🧑🏼"), Item("🧑🏻‍🫯‍🧑🏽"),
        Item("🧑🏻‍🫯‍🧑🏾"), Item("🧑🏻‍🫯‍🧑🏿"), Item("🧑🏼‍🫯‍🧑🏻"), Item("🧑🏼‍🫯‍🧑🏽"), Item("🧑🏼‍🫯‍🧑🏾"), Item("🧑🏼‍🫯‍🧑🏿"), Item("🧑🏽‍🫯‍🧑🏻"), Item("🧑🏽‍🫯‍🧑🏼"),
        Item("🧑🏽‍🫯‍🧑🏾"), Item("🧑🏽‍🫯‍🧑🏿"), Item("🧑🏾‍🫯‍🧑🏻"), Item("🧑🏾‍🫯‍🧑🏼"), Item("🧑🏾‍🫯‍🧑🏽"), Item("🧑🏾‍🫯‍🧑🏿"), Item("🧑🏿‍🫯‍🧑🏻"), Item("🧑🏿‍🫯‍🧑🏼"),
        Item("🧑🏿‍🫯‍🧑🏽"), Item("🧑🏿‍🫯‍🧑🏾"), Item("👨🏻‍🫯‍👨🏼"), Item("👨🏻‍🫯‍👨🏽"), Item("👨🏻‍🫯‍👨🏾"), Item("👨🏻‍🫯‍👨🏿"), Item("👨🏼‍🫯‍👨🏻"), Item("👨🏼‍🫯‍👨🏽"),
        Item("👨🏼‍🫯‍👨🏾"), Item("👨🏼‍🫯‍👨🏿"), Item("👨🏽‍🫯‍👨🏻"), Item("👨🏽‍🫯‍👨🏼"), Item("👨🏽‍🫯‍👨🏾"), Item("👨🏽‍🫯‍👨🏿"), Item("👨🏾‍🫯‍👨🏻"), Item("👨🏾‍🫯‍👨🏼"),
        Item("👨🏾‍🫯‍👨🏽"), Item("👨🏾‍🫯‍👨🏿"), Item("👨🏿‍🫯‍👨🏻"), Item("👨🏿‍🫯‍👨🏼"), Item("👨🏿‍🫯‍👨🏽"), Item("👨🏿‍🫯‍👨🏾"), Item("👩🏻‍🫯‍👩🏼"), Item("👩🏻‍🫯‍👩🏽"),
        Item("👩🏻‍🫯‍👩🏾"), Item("👩🏻‍🫯‍👩🏿"), Item("👩🏼‍🫯‍👩🏻"), Item("👩🏼‍🫯‍👩🏽"), Item("👩🏼‍🫯‍👩🏾"), Item("👩🏼‍🫯‍👩🏿"), Item("👩🏽‍🫯‍👩🏻"), Item("👩🏽‍🫯‍👩🏼"),
        Item("👩🏽‍🫯‍👩🏾"), Item("👩🏽‍🫯‍👩🏿"), Item("👩🏾‍🫯‍👩🏻"), Item("👩🏾‍🫯‍👩🏼"), Item("👩🏾‍🫯‍👩🏽"), Item("👩🏾‍🫯‍👩🏿"), Item("👩🏿‍🫯‍👩🏻"), Item("👩🏿‍🫯‍👩🏼"),
        Item("👩🏿‍🫯‍👩🏽"), Item("👩🏿‍🫯‍👩🏾"), Item("🤽"), Item("🤽🏻"), Item("🤽🏼"), Item("🤽🏽"), Item("🤽🏾"), Item("🤽🏿"),
        Item("🤽‍♂️"), Item("🤽🏻‍♂️"), Item("🤽🏼‍♂️"), Item("🤽🏽‍♂️"), Item("🤽🏾‍♂️"), Item("🤽🏿‍♂️"), Item("🤽‍♀️"), Item("🤽🏻‍♀️"),
        Item("🤽🏼‍♀️"), Item("🤽🏽‍♀️"), Item("🤽🏾‍♀️"), Item("🤽🏿‍♀️"), Item("🤾"), Item("🤾🏻"), Item("🤾🏼"), Item("🤾🏽"),
        Item("🤾🏾"), Item("🤾🏿"), Item("🤾‍♂️"), Item("🤾🏻‍♂️"), Item("🤾🏼‍♂️"), Item("🤾🏽‍♂️"), Item("🤾🏾‍♂️"), Item("🤾🏿‍♂️"),
        Item("🤾‍♀️"), Item("🤾🏻‍♀️"), Item("🤾🏼‍♀️"), Item("🤾🏽‍♀️"), Item("🤾🏾‍♀️"), Item("🤾🏿‍♀️"), Item("🤹"), Item("🤹🏻"),
        Item("🤹🏼"), Item("🤹🏽"), Item("🤹🏾"), Item("🤹🏿"), Item("🤹‍♂️"), Item("🤹🏻‍♂️"), Item("🤹🏼‍♂️"), Item("🤹🏽‍♂️"),
        Item("🤹🏾‍♂️"), Item("🤹🏿‍♂️"), Item("🤹‍♀️"), Item("🤹🏻‍♀️"), Item("🤹🏼‍♀️"), Item("🤹🏽‍♀️"), Item("🤹🏾‍♀️"), Item("🤹🏿‍♀️"),
        Item("🧘"), Item("🧘🏻"), Item("🧘🏼"), Item("🧘🏽"), Item("🧘🏾"), Item("🧘🏿"), Item("🧘‍♂️"), Item("🧘🏻‍♂️"),
        Item("🧘🏼‍♂️"), Item("🧘🏽‍♂️"), Item("🧘🏾‍♂️"), Item("🧘🏿‍♂️"), Item("🧘‍♀️"), Item("🧘🏻‍♀️"), Item("🧘🏼‍♀️"), Item("🧘🏽‍♀️"),
        Item("🧘🏾‍♀️"), Item("🧘🏿‍♀️"), Item("🛀"), Item("🛀🏻"), Item("🛀🏼"), Item("🛀🏽"), Item("🛀🏾"), Item("🛀🏿"),
        Item("🛌"), Item("🛌🏻"), Item("🛌🏼"), Item("🛌🏽"), Item("🛌🏾"), Item("🛌🏿"), Item("🧑‍🤝‍🧑"), Item("🧑🏻‍🤝‍🧑🏻"),
        Item("🧑🏻‍🤝‍🧑🏼"), Item("🧑🏻‍🤝‍🧑🏽"), Item("🧑🏻‍🤝‍🧑🏾"), Item("🧑🏻‍🤝‍🧑🏿"), Item("🧑🏼‍🤝‍🧑🏻"), Item("🧑🏼‍🤝‍🧑🏼"), Item("🧑🏼‍🤝‍🧑🏽"), Item("🧑🏼‍🤝‍🧑🏾"),
        Item("🧑🏼‍🤝‍🧑🏿"), Item("🧑🏽‍🤝‍🧑🏻"), Item("🧑🏽‍🤝‍🧑🏼"), Item("🧑🏽‍🤝‍🧑🏽"), Item("🧑🏽‍🤝‍🧑🏾"), Item("🧑🏽‍🤝‍🧑🏿"), Item("🧑🏾‍🤝‍🧑🏻"), Item("🧑🏾‍🤝‍🧑🏼"),
        Item("🧑🏾‍🤝‍🧑🏽"), Item("🧑🏾‍🤝‍🧑🏾"), Item("🧑🏾‍🤝‍🧑🏿"), Item("🧑🏿‍🤝‍🧑🏻"), Item("🧑🏿‍🤝‍🧑🏼"), Item("🧑🏿‍🤝‍🧑🏽"), Item("🧑🏿‍🤝‍🧑🏾"), Item("🧑🏿‍🤝‍🧑🏿"),
        Item("👭"), Item("👭🏻"), Item("👩🏻‍🤝‍👩🏼"), Item("👩🏻‍🤝‍👩🏽"), Item("👩🏻‍🤝‍👩🏾"), Item("👩🏻‍🤝‍👩🏿"), Item("👩🏼‍🤝‍👩🏻"), Item("👭🏼"),
        Item("👩🏼‍🤝‍👩🏽"), Item("👩🏼‍🤝‍👩🏾"), Item("👩🏼‍🤝‍👩🏿"), Item("👩🏽‍🤝‍👩🏻"), Item("👩🏽‍🤝‍👩🏼"), Item("👭🏽"), Item("👩🏽‍🤝‍👩🏾"), Item("👩🏽‍🤝‍👩🏿"),
        Item("👩🏾‍🤝‍👩🏻"), Item("👩🏾‍🤝‍👩🏼"), Item("👩🏾‍🤝‍👩🏽"), Item("👭🏾"), Item("👩🏾‍🤝‍👩🏿"), Item("👩🏿‍🤝‍👩🏻"), Item("👩🏿‍🤝‍👩🏼"), Item("👩🏿‍🤝‍👩🏽"),
        Item("👩🏿‍🤝‍👩🏾"), Item("👭🏿"), Item("👫"), Item("👫🏻"), Item("👩🏻‍🤝‍👨🏼"), Item("👩🏻‍🤝‍👨🏽"), Item("👩🏻‍🤝‍👨🏾"), Item("👩🏻‍🤝‍👨🏿"),
        Item("👩🏼‍🤝‍👨🏻"), Item("👫🏼"), Item("👩🏼‍🤝‍👨🏽"), Item("👩🏼‍🤝‍👨🏾"), Item("👩🏼‍🤝‍👨🏿"), Item("👩🏽‍🤝‍👨🏻"), Item("👩🏽‍🤝‍👨🏼"), Item("👫🏽"),
        Item("👩🏽‍🤝‍👨🏾"), Item("👩🏽‍🤝‍👨🏿"), Item("👩🏾‍🤝‍👨🏻"), Item("👩🏾‍🤝‍👨🏼"), Item("👩🏾‍🤝‍👨🏽"), Item("👫🏾"), Item("👩🏾‍🤝‍👨🏿"), Item("👩🏿‍🤝‍👨🏻"),
        Item("👩🏿‍🤝‍👨🏼"), Item("👩🏿‍🤝‍👨🏽"), Item("👩🏿‍🤝‍👨🏾"), Item("👫🏿"), Item("👬"), Item("👬🏻"), Item("👨🏻‍🤝‍👨🏼"), Item("👨🏻‍🤝‍👨🏽"),
        Item("👨🏻‍🤝‍👨🏾"), Item("👨🏻‍🤝‍👨🏿"), Item("👨🏼‍🤝‍👨🏻"), Item("👬🏼"), Item("👨🏼‍🤝‍👨🏽"), Item("👨🏼‍🤝‍👨🏾"), Item("👨🏼‍🤝‍👨🏿"), Item("👨🏽‍🤝‍👨🏻"),
        Item("👨🏽‍🤝‍👨🏼"), Item("👬🏽"), Item("👨🏽‍🤝‍👨🏾"), Item("👨🏽‍🤝‍👨🏿"), Item("👨🏾‍🤝‍👨🏻"), Item("👨🏾‍🤝‍👨🏼"), Item("👨🏾‍🤝‍👨🏽"), Item("👬🏾"),
        Item("👨🏾‍🤝‍👨🏿"), Item("👨🏿‍🤝‍👨🏻"), Item("👨🏿‍🤝‍👨🏼"), Item("👨🏿‍🤝‍👨🏽"), Item("👨🏿‍🤝‍👨🏾"), Item("👬🏿"), Item("💏"), Item("💏🏻"),
        Item("💏🏼"), Item("💏🏽"), Item("💏🏾"), Item("💏🏿"), Item("🧑🏻‍❤️‍💋‍🧑🏼"), Item("🧑🏻‍❤️‍💋‍🧑🏽"), Item("🧑🏻‍❤️‍💋‍🧑🏾"), Item("🧑🏻‍❤️‍💋‍🧑🏿"),
        Item("🧑🏼‍❤️‍💋‍🧑🏻"), Item("🧑🏼‍❤️‍💋‍🧑🏽"), Item("🧑🏼‍❤️‍💋‍🧑🏾"), Item("🧑🏼‍❤️‍💋‍🧑🏿"), Item("🧑🏽‍❤️‍💋‍🧑🏻"), Item("🧑🏽‍❤️‍💋‍🧑🏼"), Item("🧑🏽‍❤️‍💋‍🧑🏾"), Item("🧑🏽‍❤️‍💋‍🧑🏿"),
        Item("🧑🏾‍❤️‍💋‍🧑🏻"), Item("🧑🏾‍❤️‍💋‍🧑🏼"), Item("🧑🏾‍❤️‍💋‍🧑🏽"), Item("🧑🏾‍❤️‍💋‍🧑🏿"), Item("🧑🏿‍❤️‍💋‍🧑🏻"), Item("🧑🏿‍❤️‍💋‍🧑🏼"), Item("🧑🏿‍❤️‍💋‍🧑🏽"), Item("🧑🏿‍❤️‍💋‍🧑🏾"),
        Item("👩‍❤️‍💋‍👨"), Item("👩🏻‍❤️‍💋‍👨🏻"), Item("👩🏻‍❤️‍💋‍👨🏼"), Item("👩🏻‍❤️‍💋‍👨🏽"), Item("👩🏻‍❤️‍💋‍👨🏾"), Item("👩🏻‍❤️‍💋‍👨🏿"), Item("👩🏼‍❤️‍💋‍👨🏻"), Item("👩🏼‍❤️‍💋‍👨🏼"),
        Item("👩🏼‍❤️‍💋‍👨🏽"), Item("👩🏼‍❤️‍💋‍👨🏾"), Item("👩🏼‍❤️‍💋‍👨🏿"), Item("👩🏽‍❤️‍💋‍👨🏻"), Item("👩🏽‍❤️‍💋‍👨🏼"), Item("👩🏽‍❤️‍💋‍👨🏽"), Item("👩🏽‍❤️‍💋‍👨🏾"), Item("👩🏽‍❤️‍💋‍👨🏿"),
        Item("👩🏾‍❤️‍💋‍👨🏻"), Item("👩🏾‍❤️‍💋‍👨🏼"), Item("👩🏾‍❤️‍💋‍👨🏽"), Item("👩🏾‍❤️‍💋‍👨🏾"), Item("👩🏾‍❤️‍💋‍👨🏿"), Item("👩🏿‍❤️‍💋‍👨🏻"), Item("👩🏿‍❤️‍💋‍👨🏼"), Item("👩🏿‍❤️‍💋‍👨🏽"),
        Item("👩🏿‍❤️‍💋‍👨🏾"), Item("👩🏿‍❤️‍💋‍👨🏿"), Item("👨‍❤️‍💋‍👨"), Item("👨🏻‍❤️‍💋‍👨🏻"), Item("👨🏻‍❤️‍💋‍👨🏼"), Item("👨🏻‍❤️‍💋‍👨🏽"), Item("👨🏻‍❤️‍💋‍👨🏾"), Item("👨🏻‍❤️‍💋‍👨🏿"),
        Item("👨🏼‍❤️‍💋‍👨🏻"), Item("👨🏼‍❤️‍💋‍👨🏼"), Item("👨🏼‍❤️‍💋‍👨🏽"), Item("👨🏼‍❤️‍💋‍👨🏾"), Item("👨🏼‍❤️‍💋‍👨🏿"), Item("👨🏽‍❤️‍💋‍👨🏻"), Item("👨🏽‍❤️‍💋‍👨🏼"), Item("👨🏽‍❤️‍💋‍👨🏽"),
        Item("👨🏽‍❤️‍💋‍👨🏾"), Item("👨🏽‍❤️‍💋‍👨🏿"), Item("👨🏾‍❤️‍💋‍👨🏻"), Item("👨🏾‍❤️‍💋‍👨🏼"), Item("👨🏾‍❤️‍💋‍👨🏽"), Item("👨🏾‍❤️‍💋‍👨🏾"), Item("👨🏾‍❤️‍💋‍👨🏿"), Item("👨🏿‍❤️‍💋‍👨🏻"),
        Item("👨🏿‍❤️‍💋‍👨🏼"), Item("👨🏿‍❤️‍💋‍👨🏽"), Item("👨🏿‍❤️‍💋‍👨🏾"), Item("👨🏿‍❤️‍💋‍👨🏿"), Item("👩‍❤️‍💋‍👩"), Item("👩🏻‍❤️‍💋‍👩🏻"), Item("👩🏻‍❤️‍💋‍👩🏼"), Item("👩🏻‍❤️‍💋‍👩🏽"),
        Item("👩🏻‍❤️‍💋‍👩🏾"), Item("👩🏻‍❤️‍💋‍👩🏿"), Item("👩🏼‍❤️‍💋‍👩🏻"), Item("👩🏼‍❤️‍💋‍👩🏼"), Item("👩🏼‍❤️‍💋‍👩🏽"), Item("👩🏼‍❤️‍💋‍👩🏾"), Item("👩🏼‍❤️‍💋‍👩🏿"), Item("👩🏽‍❤️‍💋‍👩🏻"),
        Item("👩🏽‍❤️‍💋‍👩🏼"), Item("👩🏽‍❤️‍💋‍👩🏽"), Item("👩🏽‍❤️‍💋‍👩🏾"), Item("👩🏽‍❤️‍💋‍👩🏿"), Item("👩🏾‍❤️‍💋‍👩🏻"), Item("👩🏾‍❤️‍💋‍👩🏼"), Item("👩🏾‍❤️‍💋‍👩🏽"), Item("👩🏾‍❤️‍💋‍👩🏾"),
        Item("👩🏾‍❤️‍💋‍👩🏿"), Item("👩🏿‍❤️‍💋‍👩🏻"), Item("👩🏿‍❤️‍💋‍👩🏼"), Item("👩🏿‍❤️‍💋‍👩🏽"), Item("👩🏿‍❤️‍💋‍👩🏾"), Item("👩🏿‍❤️‍💋‍👩🏿"), Item("💑"), Item("💑🏻"),
        Item("💑🏼"), Item("💑🏽"), Item("💑🏾"), Item("💑🏿"), Item("🧑🏻‍❤️‍🧑🏼"), Item("🧑🏻‍❤️‍🧑🏽"), Item("🧑🏻‍❤️‍🧑🏾"), Item("🧑🏻‍❤️‍🧑🏿"),
        Item("🧑🏼‍❤️‍🧑🏻"), Item("🧑🏼‍❤️‍🧑🏽"), Item("🧑🏼‍❤️‍🧑🏾"), Item("🧑🏼‍❤️‍🧑🏿"), Item("🧑🏽‍❤️‍🧑🏻"), Item("🧑🏽‍❤️‍🧑🏼"), Item("🧑🏽‍❤️‍🧑🏾"), Item("🧑🏽‍❤️‍🧑🏿"),
        Item("🧑🏾‍❤️‍🧑🏻"), Item("🧑🏾‍❤️‍🧑🏼"), Item("🧑🏾‍❤️‍🧑🏽"), Item("🧑🏾‍❤️‍🧑🏿"), Item("🧑🏿‍❤️‍🧑🏻"), Item("🧑🏿‍❤️‍🧑🏼"), Item("🧑🏿‍❤️‍🧑🏽"), Item("🧑🏿‍❤️‍🧑🏾"),
        Item("👩‍❤️‍👨"), Item("👩🏻‍❤️‍👨🏻"), Item("👩🏻‍❤️‍👨🏼"), Item("👩🏻‍❤️‍👨🏽"), Item("👩🏻‍❤️‍👨🏾"), Item("👩🏻‍❤️‍👨🏿"), Item("👩🏼‍❤️‍👨🏻"), Item("👩🏼‍❤️‍👨🏼"),
        Item("👩🏼‍❤️‍👨🏽"), Item("👩🏼‍❤️‍👨🏾"), Item("👩🏼‍❤️‍👨🏿"), Item("👩🏽‍❤️‍👨🏻"), Item("👩🏽‍❤️‍👨🏼"), Item("👩🏽‍❤️‍👨🏽"), Item("👩🏽‍❤️‍👨🏾"), Item("👩🏽‍❤️‍👨🏿"),
        Item("👩🏾‍❤️‍👨🏻"), Item("👩🏾‍❤️‍👨🏼"), Item("👩🏾‍❤️‍👨🏽"), Item("👩🏾‍❤️‍👨🏾"), Item("👩🏾‍❤️‍👨🏿"), Item("👩🏿‍❤️‍👨🏻"), Item("👩🏿‍❤️‍👨🏼"), Item("👩🏿‍❤️‍👨🏽"),
        Item("👩🏿‍❤️‍👨🏾"), Item("👩🏿‍❤️‍👨🏿"), Item("👨‍❤️‍👨"), Item("👨🏻‍❤️‍👨🏻"), Item("👨🏻‍❤️‍👨🏼"), Item("👨🏻‍❤️‍👨🏽"), Item("👨🏻‍❤️‍👨🏾"), Item("👨🏻‍❤️‍👨🏿"),
        Item("👨🏼‍❤️‍👨🏻"), Item("👨🏼‍❤️‍👨🏼"), Item("👨🏼‍❤️‍👨🏽"), Item("👨🏼‍❤️‍👨🏾"), Item("👨🏼‍❤️‍👨🏿"), Item("👨🏽‍❤️‍👨🏻"), Item("👨🏽‍❤️‍👨🏼"), Item("👨🏽‍❤️‍👨🏽"),
        Item("👨🏽‍❤️‍👨🏾"), Item("👨🏽‍❤️‍👨🏿"), Item("👨🏾‍❤️‍👨🏻"), Item("👨🏾‍❤️‍👨🏼"), Item("👨🏾‍❤️‍👨🏽"), Item("👨🏾‍❤️‍👨🏾"), Item("👨🏾‍❤️‍👨🏿"), Item("👨🏿‍❤️‍👨🏻"),
        Item("👨🏿‍❤️‍👨🏼"), Item("👨🏿‍❤️‍👨🏽"), Item("👨🏿‍❤️‍👨🏾"), Item("👨🏿‍❤️‍👨🏿"), Item("👩‍❤️‍👩"), Item("👩🏻‍❤️‍👩🏻"), Item("👩🏻‍❤️‍👩🏼"), Item("👩🏻‍❤️‍👩🏽"),
        Item("👩🏻‍❤️‍👩🏾"), Item("👩🏻‍❤️‍👩🏿"), Item("👩🏼‍❤️‍👩🏻"), Item("👩🏼‍❤️‍👩🏼"), Item("👩🏼‍❤️‍👩🏽"), Item("👩🏼‍❤️‍👩🏾"), Item("👩🏼‍❤️‍👩🏿"), Item("👩🏽‍❤️‍👩🏻"),
        Item("👩🏽‍❤️‍👩🏼"), Item("👩🏽‍❤️‍👩🏽"), Item("👩🏽‍❤️‍👩🏾"), Item("👩🏽‍❤️‍👩🏿"), Item("👩🏾‍❤️‍👩🏻"), Item("👩🏾‍❤️‍👩🏼"), Item("👩🏾‍❤️‍👩🏽"), Item("👩🏾‍❤️‍👩🏾"),
        Item("👩🏾‍❤️‍👩🏿"), Item("👩🏿‍❤️‍👩🏻"), Item("👩🏿‍❤️‍👩🏼"), Item("👩🏿‍❤️‍👩🏽"), Item("👩🏿‍❤️‍👩🏾"), Item("👩🏿‍❤️‍👩🏿"), Item("👨‍👩‍👦"), Item("👨‍👩‍👧"),
        Item("👨‍👩‍👧‍👦"), Item("👨‍👩‍👦‍👦"), Item("👨‍👩‍👧‍👧"), Item("👨‍👨‍👦"), Item("👨‍👨‍👧"), Item("👨‍👨‍👧‍👦"), Item("👨‍👨‍👦‍👦"), Item("👨‍👨‍👧‍👧"),
        Item("👩‍👩‍👦"), Item("👩‍👩‍👧"), Item("👩‍👩‍👧‍👦"), Item("👩‍👩‍👦‍👦"), Item("👩‍👩‍👧‍👧"), Item("👨‍👦"), Item("👨‍👦‍👦"), Item("👨‍👧"),
        Item("👨‍👧‍👦"), Item("👨‍👧‍👧"), Item("👩‍👦"), Item("👩‍👦‍👦"), Item("👩‍👧"), Item("👩‍👧‍👦"), Item("👩‍👧‍👧"), Item("🗣️"),
        Item("👤"), Item("👥"), Item("🫂"), Item("👪"), Item("🧑‍🧑‍🧒"), Item("🧑‍🧑‍🧒‍🧒"), Item("🧑‍🧒"), Item("🧑‍🧒‍🧒"),
        Item("👣"), Item("🫆"),
        ]
        case .animalsAndNature: return [
        Item("🐵"), Item("🐒"), Item("🦍"), Item("🦧"), Item("🐶"), Item("🐕"), Item("🦮"), Item("🐕‍🦺"),
        Item("🐩"), Item("🐺"), Item("🦊"), Item("🦝"), Item("🐱"), Item("🐈"), Item("🐈‍⬛"), Item("🦁"),
        Item("🐯"), Item("🐅"), Item("🐆"), Item("🐴"), Item("🫎"), Item("🫏"), Item("🐎"), Item("🦄"),
        Item("🦓"), Item("🦌"), Item("🦬"), Item("🐮"), Item("🐂"), Item("🐃"), Item("🐄"), Item("🐷"),
        Item("🐖"), Item("🐗"), Item("🐽"), Item("🐏"), Item("🐑"), Item("🐐"), Item("🐪"), Item("🐫"),
        Item("🦙"), Item("🦒"), Item("🐘"), Item("🦣"), Item("🦏"), Item("🦛"), Item("🐭"), Item("🐁"),
        Item("🐀"), Item("🐹"), Item("🐰"), Item("🐇"), Item("🐿️"), Item("🦫"), Item("🦔"), Item("🦇"),
        Item("🐻"), Item("🐻‍❄️"), Item("🐨"), Item("🐼"), Item("🦥"), Item("🦦"), Item("🦨"), Item("🦘"),
        Item("🦡"), Item("🐾"), Item("🦃"), Item("🐔"), Item("🐓"), Item("🐣"), Item("🐤"), Item("🐥"),
        Item("🐦"), Item("🐧"), Item("🕊️"), Item("🦅"), Item("🦆"), Item("🦢"), Item("🦉"), Item("🦤"),
        Item("🪶"), Item("🦩"), Item("🦚"), Item("🦜"), Item("🪽"), Item("🐦‍⬛"), Item("🪿"), Item("🐦‍🔥"),
        Item("🐸"), Item("🐊"), Item("🐢"), Item("🦎"), Item("🐍"), Item("🐲"), Item("🐉"), Item("🦕"),
        Item("🦖"), Item("🐳"), Item("🐋"), Item("🐬"), Item("🫍"), Item("🦭"), Item("🐟"), Item("🐠"),
        Item("🐡"), Item("🦈"), Item("🐙"), Item("🐚"), Item("🪸"), Item("🪼"), Item("🦀"), Item("🦞"),
        Item("🦐"), Item("🦑"), Item("🦪"), Item("🐌"), Item("🦋"), Item("🐛"), Item("🐜"),
        Item("🐝"), Item("🪲"), Item("🐞"), Item("🦗"), Item("🪳"), Item("🕷️"), Item("🕸️"), Item("🦂"),
        Item("🦟"), Item("🪰"), Item("🪱"), Item("🦠"), Item("💐"), Item("🌸"), Item("💮"), Item("🪷"),
        Item("🏵️"), Item("🌹"), Item("🥀"), Item("🌺"), Item("🌻"), Item("🌼"), Item("🌷"), Item("🪻"),
        Item("🌱"), Item("🪴"), Item("🌲"), Item("🌳"), Item("🌴"), Item("🌵"), Item("🌾"), Item("🌿"),
        Item("☘️"), Item("🍀"), Item("🍁"), Item("🍂"), Item("🍃"), Item("🪹"), Item("🪺"), Item("🍄"),
        Item("🪾"),
        ]
        case .foodAndDrink: return [
        Item("🍇"), Item("🍈"), Item("🍉"), Item("🍊"), Item("🍋"), Item("🍋‍🟩"), Item("🍌"), Item("🍍"),
        Item("🥭"), Item("🍎"), Item("🍏"), Item("🍐"), Item("🍑"), Item("🍒"), Item("🍓"), Item("🫐"),
        Item("🥝"), Item("🍅"), Item("🫒"), Item("🥥"), Item("🥑"), Item("🍆"), Item("🥔"), Item("🥕"),
        Item("🌽"), Item("🌶️"), Item("🫑"), Item("🥒"), Item("🥬"), Item("🥦"), Item("🧄"),
        Item("🧅"), Item("🥜"), Item("🫘"), Item("🌰"), Item("🫚"), Item("🫛"), Item("🍄‍🟫"), Item("🫜"),
        Item("🍞"), Item("🥐"), Item("🥖"), Item("🫓"), Item("🥨"), Item("🥯"), Item("🥞"), Item("🧇"),
        Item("🧀"), Item("🍖"), Item("🍗"), Item("🥩"), Item("🥓"), Item("🍔"), Item("🍟"), Item("🍕"),
        Item("🌭"), Item("🥪"), Item("🌮"), Item("🌯"), Item("🫔"), Item("🥙"), Item("🧆"), Item("🥚"),
        Item("🍳"), Item("🥘"), Item("🍲"), Item("🫕"), Item("🥣"), Item("🥗"), Item("🍿"), Item("🧈"),
        Item("🧂"), Item("🥫"), Item("🍱"), Item("🍘"), Item("🍙"), Item("🍚"), Item("🍛"), Item("🍜"),
        Item("🍝"), Item("🍠"), Item("🍢"), Item("🍣"), Item("🍤"), Item("🍥"), Item("🥮"), Item("🍡"),
        Item("🥟"), Item("🥠"), Item("🥡"), Item("🍦"), Item("🍧"), Item("🍨"), Item("🍩"), Item("🍪"),
        Item("🎂"), Item("🍰"), Item("🧁"), Item("🥧"), Item("🍫"), Item("🍬"), Item("🍭"), Item("🍮"),
        Item("🍯"), Item("🍼"), Item("🥛"), Item("☕"), Item("🫖"), Item("🍵"), Item("🍶"), Item("🍾"),
        Item("🍷"), Item("🍸"), Item("🍹"), Item("🍺"), Item("🍻"), Item("🥂"), Item("🥃"), Item("🫗"),
        Item("🥤"), Item("🧋"), Item("🧃"), Item("🧉"), Item("🧊"), Item("🥢"), Item("🍽️"), Item("🍴"),
        Item("🥄"), Item("🔪"), Item("🫙"), Item("🏺"),
        ]
        case .travelAndPlaces: return [
        Item("🌍"), Item("🌎"), Item("🌏"), Item("🌐"), Item("🗺️"), Item("🗾"), Item("🧭"), Item("🏔️"),
        Item("⛰️"), Item("🛘"), Item("🌋"), Item("🗻"), Item("🏕️"), Item("🏖️"), Item("🏜️"), Item("🏝️"),
        Item("🏞️"), Item("🏟️"), Item("🏛️"), Item("🏗️"), Item("🧱"), Item("🪨"), Item("🪵"), Item("🛖"),
        Item("🏘️"), Item("🏚️"), Item("🏠"), Item("🏡"), Item("🏢"), Item("🏣"), Item("🏤"), Item("🏥"),
        Item("🏦"), Item("🏨"), Item("🏩"), Item("🏪"), Item("🏫"), Item("🏬"), Item("🏭"), Item("🏯"),
        Item("🏰"), Item("💒"), Item("🗼"), Item("🗽"), Item("⛪"), Item("🕌"), Item("🛕"), Item("🕍"),
        Item("⛩️"), Item("🕋"), Item("⛲"), Item("⛺"), Item("🌁"), Item("🌃"), Item("🏙️"), Item("🌄"),
        Item("🌅"), Item("🌆"), Item("🌇"), Item("🌉"), Item("♨️"), Item("🎠"), Item("🛝"), Item("🎡"),
        Item("🎢"), Item("💈"), Item("🎪"), Item("🚂"), Item("🚃"), Item("🚄"), Item("🚅"), Item("🚆"),
        Item("🚇"), Item("🚈"), Item("🚉"), Item("🚊"), Item("🚝"), Item("🚞"), Item("🚋"), Item("🚌"),
        Item("🚍"), Item("🚎"), Item("🚐"), Item("🚑"), Item("🚒"), Item("🚓"), Item("🚔"), Item("🚕"),
        Item("🚖"), Item("🚗"), Item("🚘"), Item("🚙"), Item("🛻"), Item("🚚"), Item("🚛"), Item("🚜"),
        Item("🏎️"), Item("🏍️"), Item("🛵"), Item("🦽"), Item("🦼"), Item("🛺"), Item("🚲"), Item("🛴"),
        Item("🛹"), Item("🛼"), Item("🚏"), Item("🛣️"), Item("🛤️"), Item("🛢️"), Item("⛽"), Item("🛞"),
        Item("🚨"), Item("🚥"), Item("🚦"), Item("🛑"), Item("🚧"), Item("⚓"), Item("🛟"),
        Item("⛵"), Item("🛶"), Item("🚤"), Item("🛳️"), Item("⛴️"), Item("🛥️"), Item("🚢"), Item("✈️"),
        Item("🛩️"), Item("🛫"), Item("🛬"), Item("🪂"), Item("💺"), Item("🚁"), Item("🚟"), Item("🚠"),
        Item("🚡"), Item("🛰️"), Item("🚀"), Item("🛸"), Item("🛎️"), Item("🧳"), Item("⌛"), Item("⏳"),
        Item("⌚"), Item("⏰"), Item("⏱️"), Item("⏲️"), Item("🕰️"), Item("🕛"), Item("🕧"), Item("🕐"),
        Item("🕜"), Item("🕑"), Item("🕝"), Item("🕒"), Item("🕞"), Item("🕓"), Item("🕟"), Item("🕔"),
        Item("🕠"), Item("🕕"), Item("🕡"), Item("🕖"), Item("🕢"), Item("🕗"), Item("🕣"), Item("🕘"),
        Item("🕤"), Item("🕙"), Item("🕥"), Item("🕚"), Item("🕦"), Item("🌑"), Item("🌒"), Item("🌓"),
        Item("🌔"), Item("🌕"), Item("🌖"), Item("🌗"), Item("🌘"), Item("🌙"), Item("🌚"), Item("🌛"),
        Item("🌜"), Item("🌡️"), Item("☀️"), Item("🌝"), Item("🌞"), Item("🪐"), Item("⭐"), Item("🌟"),
        Item("🌠"), Item("🌌"), Item("☁️"), Item("⛅"), Item("⛈️"), Item("🌤️"), Item("🌥️"), Item("🌦️"),
        Item("🌧️"), Item("🌨️"), Item("🌩️"), Item("🌪️"), Item("🌫️"), Item("🌬️"), Item("🌀"), Item("🌈"),
        Item("🌂"), Item("☂️"), Item("☔"), Item("⛱️"), Item("⚡"), Item("❄️"), Item("☃️"), Item("⛄"),
        Item("☄️"), Item("🔥"), Item("💧"), Item("🌊"),
        ]
        case .activities: return [
        Item("🎃"), Item("🎄"), Item("🎆"), Item("🎇"), Item("🧨"), Item("✨"), Item("🎈"), Item("🎉"),
        Item("🎊"), Item("🎋"), Item("🎍"), Item("🎎"), Item("🎏"), Item("🎐"), Item("🎑"), Item("🧧"),
        Item("🎀"), Item("🎁"), Item("🎗️"), Item("🎟️"), Item("🎫"), Item("🎖️"), Item("🏆"), Item("🏅"),
        Item("🥇"), Item("🥈"), Item("🥉"), Item("⚽"), Item("⚾"), Item("🥎"), Item("🏀"), Item("🏐"),
        Item("🏈"), Item("🏉"), Item("🎾"), Item("🥏"), Item("🎳"), Item("🏏"), Item("🏑"), Item("🏒"),
        Item("🥍"), Item("🏓"), Item("🏸"), Item("🥊"), Item("🥋"), Item("🥅"), Item("⛳"), Item("⛸️"),
        Item("🎣"), Item("🤿"), Item("🎽"), Item("🎿"), Item("🛷"), Item("🥌"), Item("🎯"), Item("🪀"),
        Item("🪁"), Item("🔫"), Item("🎱"), Item("🔮"), Item("🪄"), Item("🎮"), Item("🕹️"), Item("🎰"),
        Item("🎲"), Item("🧩"), Item("🧸"), Item("🪅"), Item("🪩"), Item("🪆"), Item("♠️"), Item("♥️"),
        Item("♦️"), Item("♣️"), Item("♟️"), Item("🃏"), Item("🀄"), Item("🎴"), Item("🎭"), Item("🖼️"),
        Item("🎨"), Item("🧵"), Item("🪡"), Item("🧶"), Item("🪢"),
        ]
        case .objects: return [
        Item("👓"), Item("🕶️"), Item("🥽"), Item("🥼"), Item("🦺"), Item("👔"), Item("👕"), Item("👖"),
        Item("🧣"), Item("🧤"), Item("🧥"), Item("🧦"), Item("👗"), Item("👘"), Item("🥻"), Item("🩱"),
        Item("🩲"), Item("🩳"), Item("👙"), Item("👚"), Item("🪭"), Item("👛"), Item("👜"), Item("👝"),
        Item("🛍️"), Item("🎒"), Item("🩴"), Item("👞"), Item("👟"), Item("🥾"), Item("🥿"), Item("👠"),
        Item("👡"), Item("🩰"), Item("👢"), Item("🪮"), Item("👑"), Item("👒"), Item("🎩"), Item("🎓"),
        Item("🧢"), Item("🪖"), Item("⛑️"), Item("📿"), Item("💄"), Item("💍"), Item("💎"), Item("🔇"),
        Item("🔈"), Item("🔉"), Item("🔊"), Item("📢"), Item("📣"), Item("📯"), Item("🔔"), Item("🔕"),
        Item("🎼"), Item("🎵"), Item("🎶"), Item("🎙️"), Item("🎚️"), Item("🎛️"), Item("🎤"), Item("🎧"),
        Item("📻"), Item("🎷"), Item("🎺"), Item("🪊"), Item("🪗"), Item("🎸"), Item("🎹"), Item("🎻"),
        Item("🪕"), Item("🥁"), Item("🪘"), Item("🪇"), Item("🪈"), Item("🪉"), Item("📱"), Item("📲"),
        Item("☎️"), Item("📞"), Item("📟"), Item("📠"), Item("🔋"), Item("🪫"), Item("🔌"), Item("💻"),
        Item("🖥️"), Item("🖨️"), Item("⌨️"), Item("🖱️"), Item("🖲️"), Item("💽"), Item("💾"), Item("💿"),
        Item("📀"), Item("🧮"), Item("🎥"), Item("🎞️"), Item("📽️"), Item("🎬"), Item("📺"), Item("📷"),
        Item("📸"), Item("📹"), Item("📼"), Item("🔍"), Item("🔎"), Item("🕯️"), Item("💡"), Item("🔦"),
        Item("🏮"), Item("🪔"), Item("📔"), Item("📕"), Item("📖"), Item("📗"), Item("📘"), Item("📙"),
        Item("📚"), Item("📓"), Item("📒"), Item("📃"), Item("📜"), Item("📄"), Item("📰"), Item("🗞️"),
        Item("📑"), Item("🔖"), Item("🏷️"), Item("🪙"), Item("💰"), Item("🪎"), Item("💴"), Item("💵"),
        Item("💶"), Item("💷"), Item("💸"), Item("💳"), Item("🧾"), Item("💹"), Item("✉️"), Item("📧"),
        Item("📨"), Item("📩"), Item("📤"), Item("📥"), Item("📦"), Item("📫"), Item("📪"), Item("📬"),
        Item("📭"), Item("📮"), Item("🗳️"), Item("✏️"), Item("✒️"), Item("🖋️"), Item("🖊️"), Item("🖌️"),
        Item("🖍️"), Item("📝"), Item("💼"), Item("📁"), Item("📂"), Item("🗂️"), Item("📅"),
        Item("📆"), Item("🗒️"), Item("🗓️"), Item("📇"), Item("📈"), Item("📉"), Item("📊"), Item("📋"),
        Item("📌"), Item("📍"), Item("📎"), Item("🖇️"), Item("📏"), Item("📐"), Item("✂️"), Item("🗃️"),
        Item("🗄️"), Item("🗑️"), Item("🔒"), Item("🔓"), Item("🔏"), Item("🔐"), Item("🔑"), Item("🗝️"),
        Item("🔨"), Item("🪓"), Item("⛏️"), Item("⚒️"), Item("🛠️"), Item("🗡️"), Item("⚔️"),
        Item("💣"), Item("🪃"), Item("🏹"), Item("🛡️"), Item("🪚"), Item("🔧"), Item("🪛"), Item("🔩"),
        Item("⚙️"), Item("🗜️"), Item("⚖️"), Item("🦯"), Item("🔗"), Item("⛓️‍💥"), Item("⛓️"), Item("🪝"),
        Item("🧰"), Item("🧲"), Item("🪜"), Item("🪏"), Item("⚗️"), Item("🧪"), Item("🧫"), Item("🧬"),
        Item("🔬"), Item("🔭"), Item("📡"), Item("💉"), Item("🩸"), Item("💊"), Item("🩹"), Item("🩼"),
        Item("🩺"), Item("🩻"), Item("🚪"), Item("🛗"), Item("🪞"), Item("🪟"), Item("🛏️"), Item("🛋️"),
        Item("🪑"), Item("🚽"), Item("🪠"), Item("🚿"), Item("🛁"), Item("🪤"), Item("🪒"), Item("🧴"),
        Item("🧷"), Item("🧹"), Item("🧺"), Item("🧻"), Item("🪣"), Item("🧼"), Item("🫧"), Item("🪥"),
        Item("🧽"), Item("🧯"), Item("🛒"), Item("🚬"), Item("⚰️"), Item("🪦"), Item("⚱️"), Item("🧿"),
        Item("🪬"), Item("🗿"), Item("🪧"), Item("🪪"),
        ]
        case .symbols: return [
        Item("🏧"), Item("🚮"), Item("🚰"), Item("♿"), Item("🚹"), Item("🚺"), Item("🚻"), Item("🚼"),
        Item("🚾"), Item("🛂"), Item("🛃"), Item("🛄"), Item("🛅"), Item("⚠️"), Item("🚸"), Item("⛔"),
        Item("🚫"), Item("🚳"), Item("🚭"), Item("🚯"), Item("🚱"), Item("🚷"), Item("📵"), Item("🔞"),
        Item("☢️"), Item("☣️"), Item("⬆️"), Item("↗️"), Item("➡️"), Item("↘️"), Item("⬇️"), Item("↙️"),
        Item("⬅️"), Item("↖️"), Item("↕️"), Item("↔️"), Item("↩️"), Item("↪️"), Item("⤴️"), Item("⤵️"),
        Item("🔃"), Item("🔄"), Item("🔙"), Item("🔚"), Item("🔛"), Item("🔜"), Item("🔝"), Item("🛐"),
        Item("⚛️"), Item("🕉️"), Item("✡️"), Item("☸️"), Item("☯️"), Item("✝️"), Item("☦️"), Item("☪️"),
        Item("☮️"), Item("🕎"), Item("🔯"), Item("🪯"), Item("♈"), Item("♉"), Item("♊"), Item("♋"),
        Item("♌"), Item("♍"), Item("♎"), Item("♏"), Item("♐"), Item("♑"), Item("♒"), Item("♓"),
        Item("⛎"), Item("🔀"), Item("🔁"), Item("🔂"), Item("▶️"), Item("⏩"), Item("⏭️"), Item("⏯️"),
        Item("◀️"), Item("⏪"), Item("⏮️"), Item("🔼"), Item("⏫"), Item("🔽"), Item("⏬"), Item("⏸️"),
        Item("⏹️"), Item("⏺️"), Item("⏏️"), Item("🎦"), Item("🔅"), Item("🔆"), Item("📶"), Item("🛜"),
        Item("📳"), Item("📴"), Item("♀️"), Item("♂️"), Item("⚧️"), Item("✖️"), Item("➕"), Item("➖"),
        Item("➗"), Item("🟰"), Item("♾️"), Item("‼️"), Item("⁉️"), Item("❓"), Item("❔"), Item("❕"),
        Item("❗"), Item("〰️"), Item("💱"), Item("💲"), Item("⚕️"), Item("♻️"), Item("⚜️"), Item("🔱"),
        Item("📛"), Item("🔰"), Item("⭕"), Item("✅"), Item("☑️"), Item("✔️"), Item("❌"), Item("❎"),
        Item("➰"), Item("➿"), Item("〽️"), Item("✳️"), Item("✴️"), Item("❇️"), Item("©️"), Item("®️"),
        Item("™️"), Item("🫟"), Item("#️⃣"), Item("*️⃣"), Item("0️⃣"), Item("1️⃣"), Item("2️⃣"), Item("3️⃣"),
        Item("4️⃣"), Item("5️⃣"), Item("6️⃣"), Item("7️⃣"), Item("8️⃣"), Item("9️⃣"), Item("🔟"), Item("🔠"),
        Item("🔡"), Item("🔢"), Item("🔣"), Item("🔤"), Item("🅰️"), Item("🆎"), Item("🅱️"), Item("🆑"),
        Item("🆒"), Item("🆓"), Item("ℹ️"), Item("🆔"), Item("Ⓜ️"), Item("🆕"), Item("🆖"), Item("🅾️"),
        Item("🆗"), Item("🅿️"), Item("🆘"), Item("🆙"), Item("🆚"), Item("🈁"), Item("🈂️"), Item("🈷️"),
        Item("🈶"), Item("🈯"), Item("🉐"), Item("🈹"), Item("🈚"), Item("🈲"), Item("🉑"), Item("🈸"),
        Item("🈴"), Item("🈳"), Item("㊗️"), Item("㊙️"), Item("🈺"), Item("🈵"), Item("🔴"), Item("🟠"),
        Item("🟡"), Item("🟢"), Item("🔵"), Item("🟣"), Item("🟤"), Item("⚫"), Item("⚪"), Item("🟥"),
        Item("🟧"), Item("🟨"), Item("🟩"), Item("🟦"), Item("🟪"), Item("🟫"), Item("⬛"), Item("⬜"),
        Item("◼️"), Item("◻️"), Item("◾"), Item("◽"), Item("▪️"), Item("▫️"), Item("🔶"), Item("🔷"),
        Item("🔸"), Item("🔹"), Item("🔺"), Item("🔻"), Item("💠"), Item("🔘"), Item("🔳"), Item("🔲"),
        ]
        case .flags: return [
        Item("🏁"), Item("🚩"), Item("🎌"), Item("🏴"), Item("🏳️"), Item("🏳️‍🌈"), Item("🏳️‍⚧️"), Item("🏴‍☠️"),
        Item("🇦🇨"), Item("🇦🇩"), Item("🇦🇪"), Item("🇦🇫"), Item("🇦🇬"), Item("🇦🇮"), Item("🇦🇱"), Item("🇦🇲"),
        Item("🇦🇴"), Item("🇦🇶"), Item("🇦🇷"), Item("🇦🇸"), Item("🇦🇹"), Item("🇦🇺"), Item("🇦🇼"), Item("🇦🇽"),
        Item("🇦🇿"), Item("🇧🇦"), Item("🇧🇧"), Item("🇧🇩"), Item("🇧🇪"), Item("🇧🇫"), Item("🇧🇬"), Item("🇧🇭"),
        Item("🇧🇮"), Item("🇧🇯"), Item("🇧🇱"), Item("🇧🇲"), Item("🇧🇳"), Item("🇧🇴"), Item("🇧🇶"), Item("🇧🇷"),
        Item("🇧🇸"), Item("🇧🇹"), Item("🇧🇻"), Item("🇧🇼"), Item("🇧🇾"), Item("🇧🇿"), Item("🇨🇦"), Item("🇨🇨"),
        Item("🇨🇩"), Item("🇨🇫"), Item("🇨🇬"), Item("🇨🇭"), Item("🇨🇮"), Item("🇨🇰"), Item("🇨🇱"), Item("🇨🇲"),
        Item("🇨🇳"), Item("🇨🇴"), Item("🇨🇵"), Item("🇨🇶"), Item("🇨🇷"), Item("🇨🇺"), Item("🇨🇻"), Item("🇨🇼"),
        Item("🇨🇽"), Item("🇨🇾"), Item("🇨🇿"), Item("🇩🇪"), Item("🇩🇬"), Item("🇩🇯"), Item("🇩🇰"), Item("🇩🇲"),
        Item("🇩🇴"), Item("🇩🇿"), Item("🇪🇦"), Item("🇪🇨"), Item("🇪🇪"), Item("🇪🇬"), Item("🇪🇭"), Item("🇪🇷"),
        Item("🇪🇸"), Item("🇪🇹"), Item("🇪🇺"), Item("🇫🇮"), Item("🇫🇯"), Item("🇫🇰"), Item("🇫🇲"), Item("🇫🇴"),
        Item("🇫🇷"), Item("🇬🇦"), Item("🇬🇧"), Item("🇬🇩"), Item("🇬🇪"), Item("🇬🇫"), Item("🇬🇬"), Item("🇬🇭"),
        Item("🇬🇮"), Item("🇬🇱"), Item("🇬🇲"), Item("🇬🇳"), Item("🇬🇵"), Item("🇬🇶"), Item("🇬🇷"), Item("🇬🇸"),
        Item("🇬🇹"), Item("🇬🇺"), Item("🇬🇼"), Item("🇬🇾"), Item("🇭🇰"), Item("🇭🇲"), Item("🇭🇳"), Item("🇭🇷"),
        Item("🇭🇹"), Item("🇭🇺"), Item("🇮🇨"), Item("🇮🇩"), Item("🇮🇪"), Item("🇮🇱"), Item("🇮🇲"), Item("🇮🇳"),
        Item("🇮🇴"), Item("🇮🇶"), Item("🇮🇷"), Item("🇮🇸"), Item("🇮🇹"), Item("🇯🇪"), Item("🇯🇲"), Item("🇯🇴"),
        Item("🇯🇵"), Item("🇰🇪"), Item("🇰🇬"), Item("🇰🇭"), Item("🇰🇮"), Item("🇰🇲"), Item("🇰🇳"), Item("🇰🇵"),
        Item("🇰🇷"), Item("🇰🇼"), Item("🇰🇾"), Item("🇰🇿"), Item("🇱🇦"), Item("🇱🇧"), Item("🇱🇨"), Item("🇱🇮"),
        Item("🇱🇰"), Item("🇱🇷"), Item("🇱🇸"), Item("🇱🇹"), Item("🇱🇺"), Item("🇱🇻"), Item("🇱🇾"), Item("🇲🇦"),
        Item("🇲🇨"), Item("🇲🇩"), Item("🇲🇪"), Item("🇲🇫"), Item("🇲🇬"), Item("🇲🇭"), Item("🇲🇰"), Item("🇲🇱"),
        Item("🇲🇲"), Item("🇲🇳"), Item("🇲🇴"), Item("🇲🇵"), Item("🇲🇶"), Item("🇲🇷"), Item("🇲🇸"), Item("🇲🇹"),
        Item("🇲🇺"), Item("🇲🇻"), Item("🇲🇼"), Item("🇲🇽"), Item("🇲🇾"), Item("🇲🇿"), Item("🇳🇦"), Item("🇳🇨"),
        Item("🇳🇪"), Item("🇳🇫"), Item("🇳🇬"), Item("🇳🇮"), Item("🇳🇱"), Item("🇳🇴"), Item("🇳🇵"), Item("🇳🇷"),
        Item("🇳🇺"), Item("🇳🇿"), Item("🇴🇲"), Item("🇵🇦"), Item("🇵🇪"), Item("🇵🇫"), Item("🇵🇬"), Item("🇵🇭"),
        Item("🇵🇰"), Item("🇵🇱"), Item("🇵🇲"), Item("🇵🇳"), Item("🇵🇷"), Item("🇵🇸"), Item("🇵🇹"), Item("🇵🇼"),
        Item("🇵🇾"), Item("🇶🇦"), Item("🇷🇪"), Item("🇷🇴"), Item("🇷🇸"), Item("🇷🇺"), Item("🇷🇼"), Item("🇸🇦"),
        Item("🇸🇧"), Item("🇸🇨"), Item("🇸🇩"), Item("🇸🇪"), Item("🇸🇬"), Item("🇸🇭"), Item("🇸🇮"), Item("🇸🇯"),
        Item("🇸🇰"), Item("🇸🇱"), Item("🇸🇲"), Item("🇸🇳"), Item("🇸🇴"), Item("🇸🇷"), Item("🇸🇸"), Item("🇸🇹"),
        Item("🇸🇻"), Item("🇸🇽"), Item("🇸🇾"), Item("🇸🇿"), Item("🇹🇦"), Item("🇹🇨"), Item("🇹🇩"), Item("🇹🇫"),
        Item("🇹🇬"), Item("🇹🇭"), Item("🇹🇯"), Item("🇹🇰"), Item("🇹🇱"), Item("🇹🇲"), Item("🇹🇳"), Item("🇹🇴"),
        Item("🇹🇷"), Item("🇹🇹"), Item("🇹🇻"), Item("🇹🇼"), Item("🇹🇿"), Item("🇺🇦"), Item("🇺🇬"), Item("🇺🇲"),
        Item("🇺🇳"), Item("🇺🇸"), Item("🇺🇾"), Item("🇺🇿"), Item("🇻🇦"), Item("🇻🇨"), Item("🇻🇪"), Item("🇻🇬"),
        Item("🇻🇮"), Item("🇻🇳"), Item("🇻🇺"), Item("🇼🇫"), Item("🇼🇸"), Item("🇽🇰"), Item("🇾🇪"), Item("🇾🇹"),
        Item("🇿🇦"), Item("🇿🇲"), Item("🇿🇼"), Item("🏴󠁧󠁢󠁥󠁮󠁧󠁿"), Item("🏴󠁧󠁢󠁳󠁣󠁴󠁿"), Item("🏴󠁧󠁢󠁷󠁬󠁳󠁿"),
        ]
        }
    }

    private static func allItems(for layer: KeyboardInputState.Layer) -> [Item] {
        switch layer {
        case .numbersMore:
            return ["-", "/", ":", ";", "(", ")", "¥", "&", "@", "\"", "#", "%", "^", "*", "+", "=", "_", "\\", "|", "~", "<", ">", "$", "€", "£", "•"].map { Item($0) }
        case .symbols:
            return ["[", "]", "{", "}", "#", "%", "^", "*", "+", "=", "_", "\\", "|", "~", "<", ">", "$", "€", "£", "•", ".", ",", "?", "!", "'"].map { Item($0) }
        case .punctuation:
            return [",", ".", "?", "!", "'", ":", ";", "、", "…", "—", "，", "。", "？", "！"].map { Item($0) }
        case .emoji, .alphabet, .numbers:
            return []
        case .emoticons:
            return ["^_^", "^o^", "(笑)", "T_T", ">_<", "-_-", "•‿•", "(._.)", "♡", "¯\\_(ツ)_/¯", "(ง'̀-'́)ง", "(╥﹏╥)", "(づ｡◕‿‿｡)づ", "(¬‿¬)", "(｡♥‿♥｡)"].map { Item($0) }
        }
    }
}
