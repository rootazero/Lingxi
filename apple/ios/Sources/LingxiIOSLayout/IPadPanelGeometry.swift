import LingxiIOSShared

/// Explicit portrait iPad panel rows. These rows intentionally do not derive their
/// content from the alphabet row counts: panel semantics and native key cadence differ.
enum IPadPanelGeometry {
    static func rows(mode: KeyboardLayoutMode, width: Double, action: KeyboardReturnAction,
                     state: KeyboardInputState, policy: KeyboardLiteralPolicySnapshot) -> [KeyboardGeometry.Row] {
        guard mode == .iPadCompactPortrait || mode == .iPadFullPortrait else { return [] }
        if state.layer == .emoji || state.layer == .emoticons {
            return emojiRows(mode: mode, width: width, state: state)
        }
        let base = KeyboardGeometry.rows(mode: mode, width: width, action: action)
        let body = panelBody(mode: mode, width: width, action: action, state: state, policy: policy)
        let bodyRows = body.enumerated().map { index, keys in
            let source = base[index]
            return KeyboardGeometry.Row(keys: keys, y: source.y, height: source.height,
                left: source.left, right: source.right, gap: source.gaps.first ?? 7)
        }
        let bottom = panelBottom(mode: mode, width: width, state: state, base: base.last)
        return bodyRows + [bottom]
    }

    private static func emojiRows(mode: KeyboardLayoutMode, width: Double,
                                  state: KeyboardInputState) -> [KeyboardGeometry.Row] {
        let columns = max(8, Int(width / 47))
        let recentColumns = 6
        let grouped = state.layer == .emoji && state.emojiCategory == .frequentlyUsed
        let recent = grouped ? ipadRecentEmoji : emojiValues(state: state, category: .frequentlyUsed, pageSize: recentColumns * 5)
        let smileys = emojiValues(state: state, category: .smileysAndPeople, pageSize: columns * 5)
        let contentTop = state.panelSearchPresented ? 68.0 : 34.0
        let pitch = state.panelSearchPresented ? 39.0 : 47.0
        let body: [KeyboardGeometry.Row] = (0..<5).compactMap { index in
            let values: [String]
            let left: Double
            let right: Double
            let gaps: [Double]
            if grouped {
                let recentRow = Array(recent.dropFirst(index * recentColumns).prefix(recentColumns))
                let smileyColumns = max(1, columns - recentColumns)
                let smileyRow = Array(smileys.dropFirst(index * smileyColumns).prefix(smileyColumns))
                values = recentRow + smileyRow
                left = 8
                right = 8
                gaps = Array(repeating: 3, count: max(0, values.count - 1))
            } else {
                values = Array(emojiValues(state: state, category: state.emojiCategory, pageSize: columns * 5)
                    .dropFirst(index * columns).prefix(columns))
                left = 8
                right = 8
                gaps = Array(repeating: 3, count: max(0, values.count - 1))
            }
            guard !values.isEmpty else { return nil }
            return KeyboardGeometry.Row(keys: values.map { KeyboardGeometry.Key(action: .literal($0, raw: true), weight: 1) },
                y: contentTop + Double(index) * pitch, height: 31, left: left, right: right, gaps: gaps)
        }
        let footer: [KeyboardGeometry.Key] = [
            KeyboardGeometry.Key(action: .alphabet, weight: 1),
            KeyboardGeometry.Key(action: .panelSearch, weight: 1),
            KeyboardGeometry.Key(action: .emoticons, weight: 1)
        ] + KeyboardPanelCatalog.EmojiCategory.allCases.map {
            KeyboardGeometry.Key(action: .emojiCategory(Int16($0.rawValue)), weight: 1)
        } + [
            KeyboardGeometry.Key(action: .delete, weight: 1),
            KeyboardGeometry.Key(action: .hideKeyboard, weight: 1)
        ]
        return body + [KeyboardGeometry.Row(keys: footer, y: 277, height: 38, left: 4, right: 4, gap: 2)]
    }

    // Keep the iPad recent panel deterministic; host emoji history is private and unavailable to the extension.
    private static let ipadRecentEmoji = [
        "😂", "😏", "💕", "👍", "🙈", "😴",
        "❤️", "😊", "😔", "✌️", "😎", "😁",
        "😍", "😘", "😉", "🎶", "😛", "😒",
        "😭", "😃", "😌", "👀", "😊", "👌",
        "😩", "😳", "🤷", "😑", "👋", "😂"
    ]

    private static func emojiValues(state: KeyboardInputState,
                                    category: KeyboardPanelCatalog.EmojiCategory,
                                    pageSize: Int) -> [String] {
        if !state.emojiSearchText.isEmpty {
            return KeyboardPanelCatalog.search(state.emojiSearchText, layer: state.layer,
                                               page: state.panelPage, pageSize: pageSize).map(\.value)
        }
        return KeyboardPanelCatalog.items(for: state.layer, category: category,
                                          page: state.panelPage, pageSize: pageSize).map(\.value)
    }

    private static func panelBody(mode: KeyboardLayoutMode, width: Double, action: KeyboardReturnAction,
                                  state: KeyboardInputState, policy: KeyboardLiteralPolicySnapshot) -> [[KeyboardGeometry.Key]] {
        if state.layer == .symbols {
            return symbolBody(mode: mode, width: width, action: action, state: state, policy: policy)
        }
        return numberBody(mode: mode, width: width, action: action, state: state, policy: policy)
    }

    private static func numberBody(mode: KeyboardLayoutMode, width: Double, action: KeyboardReturnAction,
                                   state: KeyboardInputState, policy: KeyboardLiteralPolicySnapshot) -> [[KeyboardGeometry.Key]] {
        if mode == .iPadCompactPortrait {
            let wide = width >= 795
            let first = literals(Array("1234567890").map(String.init), state: state, policy: policy)
                + controls([.delete])
            let second = literals(["@", "#", "¥", "/", "(", ")", "“", "”", ","], state: state, policy: policy)
            let third = literals(["%", "-", "~", "…", "\\", ";", ":", "!", "?"], state: state, policy: policy)
            if wide {
                return [
                    controls([.numbers]) + first,
                    controls([.numbers]) + second + controls([.returnAction(action)]),
                    controls([.symbols]) + third + controls([.numbers])
                ]
            }
            return [first, second + controls([.returnAction(action)]), controls([.symbols]) + third + controls([.numbers])]
        }
        return [
            literals(["·", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "="], state: state, policy: policy) + controls([.delete]),
            literals(["-", "/", ":", ";", "(", ")", "¥", "&", "@", "\"", "#", "%", "^"], state: state, policy: policy) + controls([.delete]),
            literals(["&", "$", "€", "*", "【", "】", "「", "」", "•", "—", "+", "="], state: state, policy: policy) + controls([.returnAction(action)]),
            controls([.numbers, .emoticons]) + literals(["·", "«", "»", "!", "?", ";", ":", "'", ","], state: state, policy: policy) + controls([.numbers])
        ]
    }

    private static func symbolBody(mode: KeyboardLayoutMode, width: Double, action: KeyboardReturnAction,
                                   state: KeyboardInputState, policy: KeyboardLiteralPolicySnapshot) -> [[KeyboardGeometry.Key]] {
        if mode == .iPadCompactPortrait {
            let wide = width >= 795
            let first = literals(["^", "_", "|", "\\", "<", ">", "{", "}", ",", "."], state: state, policy: policy)
                + controls([.delete])
            let second = literals(["&", "$", "€", "*", "【", "】", "「", "」", "•"], state: state, policy: policy)
                + controls([.returnAction(action)])
            let third = controls([.numbers, .emoticons])
                + literals(["—", "+", "=", "·", "«", "»", "!", "?"], state: state, policy: policy)
                + controls([.numbers])
            if wide {
                return [controls([.numbers]) + first, controls([.numbers]) + second, third]
            }
            return [first, second, third]
        }
        return [
            literals(["^", "_", "|", "\\", "<", ">", "{", "}", ",", ".", "#", "%", "*"], state: state, policy: policy) + controls([.delete]),
            literals(["&", "$", "€", "*", "【", "】", "「", "」", "•", "—", "+", "=", "#"], state: state, policy: policy) + controls([.returnAction(action)]),
            controls([.numbers, .emoticons]) + literals(["·", "«", "»", "!", "?", ";", ":", "'", ",", "."], state: state, policy: policy) + controls([.numbers]),
            literals(["[", "]", "{", "}", "#", "%", "^", "*", "+", "=", "~"], state: state, policy: policy) + controls([.delete])
        ]
    }

    private static func literals(_ values: [String], state: KeyboardInputState,
                                policy: KeyboardLiteralPolicySnapshot) -> [KeyboardGeometry.Key] {
        values.map { KeyboardGeometry.Key(action: state.literal($0, policy: policy), weight: 1) }
    }

    private static func controls(_ actions: [KeyboardKeyAction]) -> [KeyboardGeometry.Key] {
        actions.map { KeyboardGeometry.Key(action: $0, weight: 1) }
    }

    private static func panelBottom(mode: KeyboardLayoutMode, width: Double, state: KeyboardInputState,
                                    base: KeyboardGeometry.Row?) -> KeyboardGeometry.Row {
        if state.layer == .emoji || state.layer == .emoticons {
            return emojiRows(mode: mode, width: width, state: state).last ?? KeyboardGeometry.Row(keys: [], y: 277, height: 38, left: 4, right: 4, gap: 2)
        }
        let source = base ?? KeyboardGeometry.Row(keys: [], y: 0, height: 0, left: 0, right: 0, gap: 7)
        let weights: [Double]
        if mode == .iPadFullPortrait {
            weights = [93.5, 93.5, 93.5, 427, 145, 144.5]
        } else if width >= 795 {
            weights = [59.5, 60, 60, 418.5, 89, 89]
        } else {
            weights = [57, 57, 57, 330, 91.5, 91.5]
        }
        let numberAction: KeyboardKeyAction = state.layer == .symbols ? .numbers : .numbersMore
        let actions: [KeyboardKeyAction] = [.globe, .emoji, .dictation, .space, numberAction, .hideKeyboard]
        let keys = zip(actions, weights).map { KeyboardGeometry.Key(action: $0.0, weight: $0.1) }
        return KeyboardGeometry.Row(keys: keys, y: source.y, height: source.height,
            left: source.left, right: source.right, gap: source.gaps.first ?? 7)
    }
}
