import Foundation

/// Small offline panel catalog owned by the keyboard extension.
/// Values are stable local strings; no system emoji database, search, history, or network is involved.
public enum KeyboardPanelCatalog {
    public struct Item: Equatable, Sendable {
        public let value: String
        public let label: String

        public init(_ value: String, label: String? = nil) {
            self.value = value
            self.label = label ?? value
        }
    }

    public static func items(for layer: KeyboardInputState.Layer, page: Int = 0, pageSize: Int = 28) -> [Item] {
        guard pageSize > 0 else { return [] }
        let values = allItems(for: layer)
        let maxPage = values.isEmpty ? 0 : (values.count - 1) / pageSize
        let start = min(max(0, page), maxPage) * pageSize
        return Array(values.dropFirst(start).prefix(pageSize))
    }

    public static func pageCount(for layer: KeyboardInputState.Layer, pageSize: Int = 28) -> Int {
        guard pageSize > 0 else { return 0 }
        return max(1, (allItems(for: layer).count + pageSize - 1) / pageSize)
    }

    private static func allItems(for layer: KeyboardInputState.Layer) -> [Item] {
        switch layer {
        case .numbersMore:
            return ["-", "/", ":", ";", "(", ")", "¥", "&", "@", "\"", "#", "%", "^", "*", "+", "=", "_", "\\", "|", "~", "<", ">", "$", "€", "£", "•"].map { Item($0) }
        case .symbols:
            return ["[", "]", "{", "}", "#", "%", "^", "*", "+", "=", "_", "\\", "|", "~", "<", ">", "$", "€", "£", "•", ".", ",", "?", "!", "'"].map { Item($0) }
        case .punctuation:
            return [",", ".", "?", "!", "'", ":", ";", "、", "…", "—", "，", "。", "？", "！"].map { Item($0) }
        case .emoji:
            return ["😀", "😂", "🥰", "😎", "🤔", "😴", "👍", "🙏", "👏", "🙌", "💪", "❤️", "🎉", "✨", "🔥", "✅", "❌", "💡", "📌", "🚀", "🍎", "☕️", "🌈", "🐱", "🐶", "🌸", "🌙", "⭐️", "🎵", "❤️‍🔥"].map { Item($0) }
        case .emoticons:
            return ["^_^", "^o^", "(笑)", "T_T", ">_<", "-_-", "•‿•", "(._.)", "♡", "¯\\_(ツ)_/¯", "(ง'̀-'́)ง", "(╥﹏╥)", "(づ｡◕‿‿◕｡)づ", "(¬‿¬)", "(｡♥‿♥｡)"].map { Item($0) }
        case .alphabet, .numbers:
            return []
        }
    }
}
