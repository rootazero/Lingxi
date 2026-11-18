import LingxiIOSShared

/// Explicit portrait iPad panel rows. These rows intentionally do not derive their
/// content from the alphabet row counts: panel semantics and native key cadence differ.
enum IPadPanelGeometry {
    static func rows(mode: KeyboardLayoutMode, width: Double, action: KeyboardReturnAction,
                     state: KeyboardInputState, policy: KeyboardLiteralPolicySnapshot) -> [KeyboardGeometry.Row] {
        guard mode == .iPadCompactPortrait || mode == .iPadFullPortrait else { return [] }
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
