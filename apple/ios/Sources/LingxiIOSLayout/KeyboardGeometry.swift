import LingxiIOSShared

/// Measured visible surfaces plus bounded project interpolation. See the tracked baseline JSON.
/// Hit regions are our gap-midpoint policy, not measurements of native hit targets.
enum KeyboardGeometry {
    struct Key {
        let action: KeyboardKeyAction
        let weight: Double
    }

    struct Row {
        let keys: [Key]
        let y: Double
        let height: Double
        let left: Double
        let right: Double
        let gaps: [Double]

        init(keys: [Key], y: Double, height: Double, left: Double, right: Double, gap: Double, outerGap: Double? = nil) {
            self.keys = keys
            self.y = y
            self.height = height
            self.left = left
            self.right = right
            self.gaps = (0..<(keys.count - 1)).map { index in
                index == 0 || index == keys.count - 2 ? outerGap ?? gap : gap
            }
        }
    }

    static func mode(traits: KeyboardTraits, bounds: KeyboardRect,
                     scheme: IOSInputScheme = .quanpin) -> KeyboardLayoutMode {
        let viewport = traits.hostViewport
        guard viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > viewport.width,
              traits.canvasWidth <= viewport.width, traits.availableHeight <= viewport.height,
              traits.inputContext == .text else { return .unsupported }

        // These support envelopes and breakpoints are project calibration, not Apple thresholds.
        switch traits.idiom {
        case .phone where (320...500).contains(bounds.width) &&
            (phoneMetrics(width: bounds.width).contentHeight...400).contains(bounds.height):
            return scheme == .nineKey ? .iPhoneNineKeyPortrait : .iPhonePortrait
        case .pad where (700..<950).contains(bounds.width) && (320...430).contains(bounds.height):
            return .iPadCompactPortrait
        case .pad where (950...1100).contains(bounds.width) && (383...460).contains(bounds.height):
            return .iPadFullPortrait
        default:
            return .unsupported
        }
    }

    static func rows(mode: KeyboardLayoutMode, width: Double, action: KeyboardReturnAction) -> [Row] {
        switch mode {
        case .iPhonePortrait: return phoneRows(width: width, action: action)
        case .iPhoneNineKeyPortrait: return nineKeyRows(width: width, action: action)
        case .iPadCompactPortrait: return compactRows(wide: width >= 795, action: action)
        case .iPadFullPortrait: return fullRows(action: action)
        case .unsupported: return []
        }
    }

    private static func key(_ action: KeyboardKeyAction, _ weight: Double = 1) -> Key {
        Key(action: action, weight: weight)
    }

    private static func text(_ values: String) -> [Key] {
        values.map { key(.input(String($0))) }
    }

    static func phoneMetrics(width: Double) -> (top: Double, height: Double, contentHeight: Double) {
        // 402pt: measured hosted content=254, key height=43. 440pt: measured keys=45.
        // Interpolate between these samples; the content must stop at the last visible row.
        // The 402pt native key surfaces extend 4pt farther into the system footer; keep
        // our keys inside the extension so drawing, touch and accessibility stay aligned.
        let fraction = min(1, max(0, (width - 402) / 38))
        return (49 + 4 * fraction, 43 + 2 * fraction, 254 + 12 * fraction)
    }

    private static func nineKeyRows(width: Double, action: KeyboardReturnAction) -> [Row] {
        // Project calibration pending native measurement; Rust owns the numeric composition.
        let metrics = phoneMetrics(width: width)
        let pitch = metrics.height + 11
        return [
            Row(keys: [key(.digit(2)), key(.digit(3)), key(.digit(4))], y: metrics.top, height: metrics.height, left: 7, right: 7, gap: 6),
            Row(keys: [key(.digit(5)), key(.digit(6)), key(.digit(7))], y: metrics.top + pitch, height: metrics.height, left: 7, right: 7, gap: 6),
            Row(keys: [key(.digit(8)), key(.digit(9)), key(.digit(1))], y: metrics.top + 2 * pitch, height: metrics.height, left: 7, right: 7, gap: 6),
            Row(keys: [key(.numbers, 48), key(.space, 210), key(.returnAction(action), 102), key(.delete, 48)],
                y: metrics.top + 3 * pitch, height: metrics.height, left: 7, right: 7, gap: 6)
        ]
    }

    private static func phoneRows(width: Double, action: KeyboardReturnAction) -> [Row] {
        let edge = 20.0 / 3
        let metrics = phoneMetrics(width: width)
        let pitch = metrics.height + 11
        return [
            Row(keys: text("qwertyuiop"), y: metrics.top, height: metrics.height, left: edge, right: edge, gap: 6),
            Row(keys: text("asdfghjkl"), y: metrics.top + pitch, height: metrics.height, left: 28, right: 28, gap: 6),
            Row(keys: [key(.shift, 50.0 / (112.0 / 3))] + text("zxcvbnm") + [key(.delete, 151.0 / 112)],
                y: metrics.top + 2 * pitch, height: metrics.height, left: edge, right: edge, gap: 6, outerGap: 44.0 / 3),
            Row(keys: [key(.numbers, 48), key(.space, 264.667), key(.returnAction(action), 102.333)],
                y: metrics.top + 3 * pitch, height: metrics.height, left: edge, right: edge, gap: 6)
        ]
    }

    private static func compactRows(wide: Bool, action: KeyboardReturnAction) -> [Row] {
        let edge = wide ? 9.0 : 6.0
        let gap = wide ? 10.0 : 12.0
        let top = (wide ? [key(.tab)] : []) + text("qwertyuiop") + [key(.delete, wide ? 89.0 / 56 : 69.0 / 55.5)]
        let home = (wide ? [key(.switchToLatin, 89.0 / 56)] : []) + text("asdfghjkl") +
            [key(.returnAction(action), wide ? 122.0 / 56 : 109.5 / 55.5)]
        let lower = [key(.shift, wide ? 109.0 / 56 : 1)] + text("zxcvbnm,。") +
            [key(.shift, wide ? 102.5 / 56 : 69.0 / 55.5)]
        // Native mic omitted; its space and adjacent gap are absorbed into space.
        let bottom = wide ? [key(.globe, 59.5), key(.numbers, 60), key(.space, 478.5), key(.numbers, 89), key(.hideKeyboard, 89)] :
            [key(.globe, 57), key(.numbers, 57), key(.space, 399), key(.numbers, 91.5), key(.hideKeyboard, 91.5)]
        return [
            Row(keys: top, y: 63, height: 55.5, left: edge, right: edge, gap: gap),
            Row(keys: home, y: 127.5, height: 55.5, left: wide ? edge : 33, right: edge, gap: gap),
            Row(keys: lower, y: 192, height: 55.5, left: edge, right: edge, gap: gap),
            Row(keys: bottom, y: 256.5, height: 55.5, left: edge, right: edge, gap: gap)
        ]
    }

    private static func fullRows(action: KeyboardReturnAction) -> [Row] {
        let top = text("·1234567890-=") + [key(.delete, 102.5 / 64)]
        let qwerty = [key(.tab, 102.5 / 64)] + text("qwertyuiop【】、")
        let home = [key(.switchToLatin, 118.5 / 64)] + text("asdfghjkl;'") + [key(.returnAction(action), 118.5 / 64)]
        let lower = [key(.shift, 154.0 / 64)] + text("zxcvbnm,。/") + [key(.shift, 154.0 / 64)]
        let bottom = [key(.globe, 93.5), key(.numbers, 93.5), key(.space, 520.5), key(.numbers, 145), key(.hideKeyboard, 144.5)]
        return [
            Row(keys: top, y: 61, height: 45.5, left: 3.5, right: 3.5, gap: 7),
            Row(keys: qwerty, y: 113.5, height: 61, left: 3.5, right: 3.5, gap: 7),
            Row(keys: home, y: 181.5, height: 61, left: 3.5, right: 3.5, gap: 7),
            Row(keys: lower, y: 249.5, height: 61.5, left: 3.5, right: 3.5, gap: 7),
            Row(keys: bottom, y: 318, height: 61, left: 3.5, right: 3.5, gap: 7)
        ]
    }

    static func presentedRows(mode: KeyboardLayoutMode, width: Double, action: KeyboardReturnAction,
                              state: KeyboardInputState, policy: KeyboardLiteralPolicySnapshot,
                              frame: IOSFrame) -> [Row] {
        let base = rows(mode: mode, width: width, action: action)
        guard !base.isEmpty else { return [] }
        if mode == .iPhoneNineKeyPortrait { return base }
        if state.layer != .alphabet { return symbolRows(base: base, state: state, policy: policy) }
        let composing = frame.preedit.contains { !$0.text.isEmpty }
        return base.enumerated().map { rowIndex, row in
            let keys = row.keys.enumerated().map { column, key -> Key in
                let result: KeyboardKeyAction
                if mode == .iPadCompactPortrait && width < 795 && rowIndex == base.count - 1 && column == 3 {
                    result = .switchToLatin
                } else if case .input(let text) = key.action {
                    result = alphabetAction(text, state: state, policy: policy, composing: composing,
                                            hasCandidates: !frame.candidates.isEmpty)
                } else { result = key.action }
                return Key(action: result, weight: key.weight)
            }
            let presented = keys.flatMap { value -> [Key] in
                guard rowIndex == base.count - 1, value.action == .space,
                      state.language == .chinese, frame.auxiliary.enabled, frame.auxiliary.available else { return [value] }
                return [key(.input(frame.auxiliary.trigger), 60), key(.space, value.weight - 60)]
            }
            return Row(keys: presented, y: row.y, height: row.height, left: row.left, right: row.right,
                       gap: row.gaps.count > 1 ? row.gaps[1] : 6, outerGap: row.gaps.first)
        }
    }

    private static func alphabetAction(_ text: String, state: KeyboardInputState,
                                      policy: KeyboardLiteralPolicySnapshot, composing: Bool,
                                      hasCandidates: Bool) -> KeyboardKeyAction {
        let ascii = ["【": "[", "】": "]", "、": "\\", "。": "."][text] ?? text
        if ascii.count == 1, let byte = ascii.utf8.first, (97...122).contains(byte) {
            return state.letterAction(ascii, policy: policy)
        }
        if state.shiftHeld, let shifted = KeyboardInputState.shifted[ascii] {
            return state.literal(shifted, policy: policy, forcedShift: true)
        }
        if state.language == .chinese && composing {
            if let digit = Int(ascii), (0...9).contains(digit) { return .candidateSlot(digit == 0 ? 9 : digit - 1) }
            if hasCandidates && (ascii == "-" || ascii == "=") { return .page(ascii == "-" ? -1 : 1) }
            if ascii == "'" { return .input(ascii) }
        }
        return state.literal(ascii, policy: policy)
    }

    private static func symbolRows(base: [Row], state: KeyboardInputState,
                                   policy: KeyboardLiteralPolicySnapshot) -> [Row] {
        let glyphs = state.layer == .numbers ? ["1234567890", "-/:;()¥&@\"", ".,?!'"] :
            ["[]{}#%^*+=", "_\\|~<>$€£•", ".,?!'"]
        let main = Array(base.dropLast())
        let first = main[0], last = main[main.count - 1]
        let result = glyphs.enumerated().map { index, text in
            let glyphKeys = text.map { key(state.literal(String($0), policy: policy)) }
            let keys = index == 2 ? [key(state.layer == .numbers ? .symbols : .numbers, 1.4), key(.width(state.width), 1.4)] +
                glyphKeys + [key(.delete, 1.4)] : glyphKeys
            let y = first.y + (last.y - first.y) * Double(index) / 2
            return Row(keys: keys, y: y, height: main[min(index, main.count - 1)].height,
                       left: first.left, right: first.right, gap: first.gaps.first ?? 6)
        }
        let bottom = base[base.count - 1]
        return result + [Row(keys: bottom.keys.map { value in
            Key(action: value.action == .numbers ? .alphabet : value.action, weight: value.weight)
        }, y: bottom.y, height: bottom.height, left: bottom.left, right: bottom.right, gap: bottom.gaps.first ?? 6)]
    }

    static func decorate(_ key: KeyboardKeyLayout, state: KeyboardInputState,
                         frame: IOSFrame, textEnabled: Bool, mode: KeyboardLayoutMode,
                         candidateCount: Int? = nil, spaceLabel: String = "拼", auxiliaryAdmissible: Bool = false) -> KeyboardKeyLayout {
        let label: String
        let available: Bool
        switch key.action {
        case .pinyinChoice(let choice):
            label = choice.text
            available = choice.keySpan > 0
        case .digit(let value):
            label = String(value)
            available = true
        case .input(let text) where frame.auxiliary.enabled && frame.auxiliary.available && text == frame.auxiliary.trigger:
            label = "辅"; available = auxiliaryAdmissible
        case .switchToLatin: label = state.language == .chinese ? "abc" : "拼音"; available = true
        case .space: label = spaceLabel; available = true
        case .alphabet: label = state.language == .chinese ? "拼音" : "ABC"; available = true
        case .shift:
            label = state.letterCase == .caps ? "大写锁定" : (state.letterCase == .upper || state.shiftHeld ? "单次大写" : "大写")
            available = true
        case .candidateSlot(let slot): label = key.label; available = slot < (candidateCount ?? frame.candidates.count)
        case .tab:
            label = frame.preedit.isEmpty ? "制表" : (state.shiftHeld ? "上一个候选" : "下一个候选")
            available = frame.preedit.isEmpty || !frame.candidates.isEmpty
        default: label = key.label; available = true
        }
        let system = key.action == .globe || key.action == .hideKeyboard
        return KeyboardKeyLayout(action: key.action, visualFrame: key.visualFrame, hitFrame: key.hitFrame,
            accessibilityFrame: key.accessibilityFrame, label: label, accessibilityLabel: label,
            isEnabled: key.isEnabled && available && (system || textEnabled), accessibilityIdentifier: key.accessibilityIdentifier,
            symbolName: symbol(key.action, state: state), secondaryLegend: secondaryLegend(key, state: state, mode: mode))
    }

    private static func symbol(_ action: KeyboardKeyAction, state: KeyboardInputState) -> String? {
        switch action {
        case .digit(let value):
            ["2": "abc", "3": "def", "4": "ghi", "5": "jkl", "6": "mno", "7": "pqrs", "8": "tuv", "9": "wxyz", "1": "·"][String(value)]
        case .pinyinChoice: nil
        case .returnAction(.return): "return"
        case .returnAction(.search): "magnifyingglass"
        case .returnAction(.go): "arrow.right"
        case .shift: state.letterCase == .caps ? "capslock.fill" :
            (state.letterCase == .upper || state.shiftHeld ? "shift.fill" : "shift")
        case .delete: "delete.left"
        case .globe: "globe"
        case .tab: "arrow.right.to.line"
        case .hideKeyboard: "keyboard.chevron.compact.down"
        case .page(let delta): delta < 0 ? "chevron.left" : "chevron.right"
        default: nil
        }
    }

    private static func secondaryLegend(_ key: KeyboardKeyLayout, state: KeyboardInputState, mode: KeyboardLayoutMode) -> String? {
        if mode == .iPhoneNineKeyPortrait, case .digit(let value) = key.action {
            return ["2": "abc", "3": "def", "4": "ghi", "5": "jkl", "6": "mno", "7": "pqrs", "8": "tuv", "9": "wxyz"][String(value)]
        }
        guard state.layer == .alphabet, !state.shiftHeld else { return nil }
        if mode == .iPadCompactPortrait {
            return compactSecondaryLegends[key.label]
        }
        guard mode == .iPadFullPortrait else { return nil }
        let ascii = ["【": "[", "】": "]", "、": "\\", "。": "."][key.label] ?? key.label
        // Reverse full-width primary presentation; the legend is the REAL supported Shift action.
        let primary = KeyboardInputState.fullwidth.first { $0.value == ascii }?.key ?? ascii
        guard let shifted = KeyboardInputState.shifted[primary],
              case .literal(let glyph, _) = state.literal(shifted, policy: .init(), forcedShift: true) else { return nil }
        return glyph
    }

    // Native compact iPad uses fixed secondary legends above the alphabet glyphs;
    // these are presentation values, not alternate actions or Shift semantics.
    private static let compactSecondaryLegends: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5", "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        "a": "@", "s": "#", "d": "¥", "f": "/", "g": "(", "h": ")", "j": "\"", "k": "\"", "l": "'",
        "z": "%", "x": "-", "c": "~", "v": "…", "b": "`", "n": ";", "m": ":", "，": "!", "。": "?"
    ]

    static func placePinyinChoices(_ choices: [IOSPinyinChoice], in bounds: KeyboardRect,
                                   mainBounds: KeyboardRect, stripHeight: Double) -> [KeyboardKeyLayout] {
        guard !choices.isEmpty else { return [] }
        let x = mainBounds.maxX + 4
        let width = max(0, bounds.maxX - x - 4)
        let gap = 4.0
        let top = bounds.y + stripHeight + 4
        let height = min(44.0, max(0, (bounds.maxY - top - gap * Double(choices.count - 1)) / Double(choices.count)))
        return choices.enumerated().map { index, choice in
            let y = top + Double(index) * (height + gap)
            let rect = KeyboardRect(x: x, y: y, width: width, height: height)
            return makeKey(action: .pinyinChoice(choice), visual: rect, hit: rect, identifier: "pinyin-choice-\(choice.stableID)")
        }
    }

    static func place(_ rows: [Row], in bounds: KeyboardRect, stripHeight: Double) -> [[KeyboardKeyLayout]] {
        rows.enumerated().map { rowIndex, row in
            let unit = (bounds.width - row.left - row.right - row.gaps.reduce(0, +)) /
                row.keys.reduce(0) { $0 + $1.weight }
            let top = rowIndex == 0 ? stripHeight : (rows[rowIndex - 1].y + rows[rowIndex - 1].height + row.y) / 2
            let bottom = rowIndex == rows.count - 1 ? min(row.y + row.height + 4, bounds.height) : (row.y + row.height + rows[rowIndex + 1].y) / 2
            return row.keys.enumerated().map { column, key in
                let prefix = row.keys.prefix(column).reduce(0) { $0 + $1.weight }
                let x = bounds.x + row.left + unit * prefix + row.gaps.prefix(column).reduce(0, +)
                let visual = KeyboardRect(x: x, y: bounds.y + row.y, width: unit * key.weight, height: row.height)
                let left = column == 0 ? bounds.x : x - row.gaps[column - 1] / 2
                let right = column == row.keys.count - 1 ? bounds.maxX : visual.maxX + row.gaps[column] / 2
                let hit = KeyboardRect(x: left, y: bounds.y + top, width: right - left, height: bottom - top)
                return makeKey(action: key.action, visual: visual, hit: hit, identifier: "key-\(rowIndex)-\(column)")
            }
        }
    }

    static func makeKey(action: KeyboardKeyAction, visual: KeyboardRect, hit: KeyboardRect, identifier: String) -> KeyboardKeyLayout {
        let label: String
        let enabled: Bool
        switch action {
        case .input(let value), .literal(let value, _): label = value; enabled = true
        case .digit(let value): label = String(value); enabled = true
        case .pinyinChoice(let choice): label = choice.text; enabled = true
        case .candidateSlot(let slot): label = slot == 9 ? "0" : String(slot + 1); enabled = true
        case .page(let delta): label = delta < 0 ? "上一页" : "下一页"; enabled = true
        case .alphabet: label = "ABC"; enabled = true
        case .symbols: label = "#+="; enabled = true
        case .width(let value):
            label = KeyboardInputState(width: value).widthLabel; enabled = true
        case .shift: label = "大写"; enabled = true
        case .delete: label = "删除"; enabled = true
        case .tab: label = "制表"; enabled = true
        case .switchToLatin: label = "abc"; enabled = true
        case .numbers: label = "123"; enabled = true
        case .globe: label = "切换键盘"; enabled = true
        case .space: label = "空格"; enabled = true
        case .hideKeyboard: label = "隐藏键盘"; enabled = true
        case .returnAction(.return): label = "换行"; enabled = true
        case .returnAction(.search(let allowed)): label = "搜索"; enabled = allowed
        case .returnAction(.go(let allowed)): label = "前往"; enabled = allowed
        case .returnAction(.unsupported): label = "不可用"; enabled = false
        }
        return KeyboardKeyLayout(
            action: action, visualFrame: visual, hitFrame: hit, accessibilityFrame: hit,
            label: label, accessibilityLabel: label, isEnabled: enabled, accessibilityIdentifier: identifier
        )
    }
}
