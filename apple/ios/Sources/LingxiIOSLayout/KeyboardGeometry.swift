import LingxiIOSShared

/// Measured visible surfaces plus bounded project interpolation. See the tracked baseline JSON.
/// Hit regions are our gap-midpoint policy, not measurements of native hit targets.
enum KeyboardGeometry {
    struct Key {
        let action: KeyboardKeyAction
        let weight: Double
    }

    struct Segment {
        let keys: [Key]
        let x: Double
        let width: Double
        let gaps: [Double]

        init(keys: [Key], x: Double, width: Double, gap: Double, outerGap: Double? = nil) {
            self.keys = keys
            self.x = x
            self.width = width
            self.gaps = keys.count < 2 ? [] : (0..<(keys.count - 1)).map { index in
                index == 0 || index == keys.count - 2 ? outerGap ?? gap : gap
            }
        }
    }

    struct Row {
        let keys: [Key]
        let y: Double
        let height: Double
        let left: Double
        let right: Double
        let gaps: [Double]
        let segments: [Segment]?

        init(keys: [Key], y: Double, height: Double, left: Double, right: Double, gap: Double, outerGap: Double? = nil) {
            self.keys = keys
            self.y = y
            self.height = height
            self.left = left
            self.right = right
            self.gaps = keys.count < 2 ? [] : (0..<(keys.count - 1)).map { index in
                index == 0 || index == keys.count - 2 ? outerGap ?? gap : gap
            }
            self.segments = nil
        }

        init(keys: [Key], y: Double, height: Double, left: Double, right: Double, gaps: [Double]) {
            self.keys = keys
            self.y = y
            self.height = height
            self.left = left
            self.right = right
            self.gaps = gaps
            self.segments = nil
        }

        init(segments: [Segment], y: Double, height: Double) {
            self.keys = segments.flatMap(\.keys)
            self.y = y
            self.height = height
            self.left = 0
            self.right = 0
            self.gaps = []
            self.segments = segments
        }

        func offset(y: Double) -> Row {
            if let segments {
                return Row(segments: segments, y: self.y + y, height: height)
            }
            return Row(keys: keys, y: self.y + y, height: height, left: left, right: right, gaps: gaps)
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
            (phoneMetrics(width: bounds.width, nineKey: scheme == .nineKey).contentHeight...400).contains(bounds.height):
            return scheme == .nineKey ? .iPhoneNineKeyPortrait : .iPhonePortrait
        case .pad where (700..<950).contains(bounds.width) && (245...430).contains(bounds.height):
            return traits.iPadKeyboardForm == .split ? .iPadSplitPortrait : .iPadCompactPortrait
        case .pad where (950...1100).contains(bounds.width) && (383...460).contains(bounds.height):
            return traits.iPadKeyboardForm == .split ? .iPadSplitPortrait : .iPadFullPortrait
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
        case .iPadSplitPortrait: return IPadSplitGeometry.rows(width: width, action: action, state: .init(), policy: .init())
        case .unsupported: return []
        }
    }

    private static func key(_ action: KeyboardKeyAction, _ weight: Double = 1) -> Key {
        Key(action: action, weight: weight)
    }

    private static func text(_ values: String) -> [Key] {
        values.map { key(.input(String($0))) }
    }

    static func phoneMetrics(width: Double, nineKey: Bool = false, emoji: Bool = false) -> (top: Double, height: Double, contentHeight: Double) {
        // 402pt: measured hosted content=254, key height=43. 440pt: measured keys=45.
        // Interpolate between these samples; the content must stop at the last visible row.
        // Emoji uses the taller native panel envelope measured from the same 402pt reference.
        let fraction = min(1, max(0, (width - 402) / 38))
        let emojiHeight = emoji ? 60.0 : 0
        return (49 + 4 * fraction + (nineKey ? 40 : 0),
                43 + 2 * fraction + (nineKey ? 4 : 0),
                254 + 12 * fraction + (nineKey ? 44 : 0) + emojiHeight)
    }

    private static func nineKeyRows(width: Double, action: KeyboardReturnAction,
                                    state: KeyboardInputState = .init(), policy: KeyboardLiteralPolicySnapshot = .init(),
                                    composing: Bool = false) -> [Row] {
        let metrics = phoneMetrics(width: width, nineKey: true, emoji: state.layer == .emoji)
        let pitch = metrics.height + 7
        let edge = 23.0 / 3
        let unit = (width - 2 * edge - 24) / 5
        if state.layer == .emoji {
            let values = KeyboardPanelCatalog.items(for: state.layer, category: state.emojiCategory,
                                                    page: state.panelPage, pageSize: 28)
                .map { key(state.literal($0.value, policy: policy)) }
            let rows = (0..<4).compactMap { index -> Row? in
                let keys = Array(values.dropFirst(index * 7).prefix(7))
                guard !keys.isEmpty else { return nil }
                return Row(keys: keys, y: 89 + Double(index) * 43, height: 40,
                           left: edge, right: edge, gap: 4)
            }
            let footer = Row(
                keys: [key(.alphabet, 1.5), key(.emoticons, 1.4)] + KeyboardPanelCatalog.EmojiCategory.allCases.map {
                    key(.emojiCategory(Int16($0.rawValue)))
                } + [key(.delete, 1.2)],
                y: 273, height: 35, left: edge, right: edge, gap: 2)
            return rows + [footer]
        }
        let alphabet = state.layer == .alphabet
        let confirmation: KeyboardKeyAction = composing ? .confirmCandidate : .returnAction(action)
        let glyphValues: [String] = switch state.layer {
        case .numbers: Array("123456789").map(String.init)
        case .alphabet: []
        default: KeyboardPanelCatalog.items(for: state.layer, category: state.emojiCategory,
                                            page: state.panelPage, pageSize: 9).map(\.value)
        }
        let panelValues = (0..<3).map { index in Array(glyphValues.dropFirst(index * 3).prefix(3)) }
        let values: [[Key]] = alphabet ? [
            [key(.punctuation), key(.digit(2)), key(.digit(3))],
            [key(.digit(4)), key(.digit(5)), key(.digit(6))],
            [key(.digit(7)), key(.digit(8)), key(.digit(9))]
        ] : panelValues.map { row in row.map { key(state.literal($0, policy: policy)) } }
        let firstAction: KeyboardKeyAction = state.panelPage > 0 ? .panelPage(-1) : panelBackAction(for: state.layer)
        let secondAction: KeyboardKeyAction = switch state.layer {
        case .numbers: .numbersMore
        case .numbersMore: .numbers
        default: .numbers
        }
        let pageSize = state.layer == .emoji ? 28 : 9
        let pageCount = KeyboardPanelCatalog.pageCount(for: state.layer, category: state.emojiCategory, pageSize: pageSize)
        let lastAction: KeyboardKeyAction = state.panelPage + 1 < pageCount ? .panelPage(1) : (composing ? .input("'") : .emoticons)
        let bottomSecond: KeyboardKeyAction = alphabet ? .choosePinyin :
            (state.layer == .numbers ? state.literal("0", policy: policy) : .alphabet)
        return [
            Row(keys: [key(firstAction)] + values[0] + [key(.delete)],
                y: metrics.top, height: metrics.height, left: edge, right: edge, gap: 6),
            Row(keys: [key(secondAction)] + values[1] + [key(lastAction)],
                y: metrics.top + pitch, height: metrics.height, left: edge, right: edge, gap: 6),
            Row(keys: [key(.switchToLatin)] + values[2] + [key(confirmation)],
                y: metrics.top + 2 * pitch, height: metrics.height, left: edge, right: edge, gap: 6),
            Row(keys: [key(.emoji), key(bottomSecond), key(.space, 2 + 6 / unit), key(confirmation)],
                y: metrics.top + 3 * pitch, height: metrics.height, left: edge, right: edge, gap: 6)
        ]
    }

    private static func panelBackAction(for layer: KeyboardInputState.Layer) -> KeyboardKeyAction {
        switch layer {
        case .numbersMore: .numbers
        case .alphabet, .numbers: .alphabet
        case .symbols, .punctuation, .emoji, .emoticons: .alphabet
        }
    }

    static func placeNineKey(_ rows: [Row], in bounds: KeyboardRect, stripHeight: Double) -> [[KeyboardKeyLayout]] {
        var placed = place(rows, in: bounds, stripHeight: stripHeight)
        guard placed.count == 4, let upper = placed[2].last, let lower = placed[3].last else { return placed }
        // One surface and one target cover both rows; never draw a second return underneath.
        let visual = KeyboardRect(x: upper.visualFrame.x, y: upper.visualFrame.y,
            width: upper.visualFrame.width, height: lower.visualFrame.maxY - upper.visualFrame.y)
        let hit = KeyboardRect(x: upper.hitFrame.x, y: upper.hitFrame.y,
            width: upper.hitFrame.width, height: lower.hitFrame.maxY - upper.hitFrame.y)
        placed[2][placed[2].count - 1] = makeKey(action: upper.action, visual: visual, hit: hit,
            identifier: upper.accessibilityIdentifier)
        placed[3].removeLast()
        return placed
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
            Row(keys: [key(.numbers, 48), key(.emoji, 48), key(.switchToLatin, 48), key(.space, 156.667), key(.returnAction(action), 102.333)],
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
        let bottom = wide ? [
            key(.globe, 59.5), key(.emoji, 60), key(.dictation, 60), key(.space, 418.5),
            key(.numbers, 89), key(.hideKeyboard, 89)
        ] : [
            key(.globe, 57), key(.emoji, 57), key(.dictation, 57), key(.switchToLatin, 57), key(.space, 266),
            key(.numbers, 91.5), key(.hideKeyboard, 91.5)
        ]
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
        let bottom = [
            key(.globe, 93.5), key(.emoji, 93.5), key(.dictation, 93.5), key(.space, 427),
            key(.numbers, 145), key(.hideKeyboard, 144.5)
        ]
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
        if mode == .iPhoneNineKeyPortrait {
            if state.language == .latin {
                let latin = phoneRows(width: width, action: action).enumerated().map { index, row in
                    let keys = index == 3 ? [key(.numbers, 50), key(.emoji, 50), key(.switchToLatin, 50), key(.space, 160), key(.returnAction(action), 100)] : row.keys.map {
                        if case .input(let text) = $0.action { return key(state.letterAction(text, policy: policy), $0.weight) }
                        return $0
                    }
                    return Row(keys: keys, y: row.y + 44, height: row.height, left: row.left,
                        right: row.right, gap: row.gaps.count > 1 ? row.gaps[1] : 6, outerGap: row.gaps.first)
                }
                return state.layer == .alphabet ? latin : panelRows(base: latin, state: state, policy: policy, action: action)
            }
            return nineKeyRows(width: width, action: action, state: state, policy: policy,
                composing: !frame.preedit.isEmpty)
        }
        if mode == .iPhonePortrait {
            switch state.layer {
            case .numbers, .numbersMore, .symbols, .punctuation:
                return phonePanelRows(width: width, state: state, action: action)
            case .emoji, .emoticons:
                return phoneEmojiRows(width: width, state: state, action: action)
            default:
                break
            }
        }
        if mode == .iPadSplitPortrait {
            let split = IPadSplitGeometry.rows(width: width, action: action, state: state, policy: policy)
            guard state.layer == .alphabet else { return split }
            let composing = frame.preedit.contains { !$0.text.isEmpty }
            return split.enumerated().map { rowIndex, row in
                let keys = row.keys.enumerated().map { _, key -> Key in
                    guard case .input(let text) = key.action else { return key }
                    return Key(action: alphabetAction(text, state: state, policy: policy, composing: composing,
                                                     hasCandidates: !frame.candidates.isEmpty), weight: key.weight)
                }
                let presented = keys.flatMap { value -> [Key] in
                    guard rowIndex == split.count - 1, value.action == .space,
                          state.language == .chinese, frame.auxiliary.enabled, frame.auxiliary.available else { return [value] }
                    return [key(.input(frame.auxiliary.trigger), 60), key(.space, value.weight - 60)]
                }
                guard let segments = row.segments else {
                    return Row(keys: presented, y: row.y, height: row.height, left: row.left, right: row.right, gaps: row.gaps)
                }
                var offset = 0
                let mapped = segments.map { segment in
                    let segmentKeys = Array(presented[offset..<(offset + segment.keys.count)])
                    offset += segment.keys.count
                    return Segment(keys: segmentKeys, x: segment.x, width: segment.width, gap: segment.gaps.first ?? 6,
                                   outerGap: segment.gaps.first)
                }
                return Row(segments: mapped, y: row.y, height: row.height)
            }
        }
        if mode == .iPadCompactPortrait || mode == .iPadFullPortrait {
            switch state.layer {
            case .numbers, .numbersMore, .symbols, .punctuation, .emoji, .emoticons:
                return IPadPanelGeometry.rows(mode: mode, width: width, action: action, state: state, policy: policy)
            default:
                break
            }
        }
        if state.layer != .alphabet { return panelRows(base: base, state: state, policy: policy, action: action) }
        let composing = frame.preedit.contains { !$0.text.isEmpty }
        return base.enumerated().map { rowIndex, row in
            let keys = row.keys.enumerated().map { column, key -> Key in
                let result: KeyboardKeyAction
                if case .input(let text) = key.action {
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

    private static func phoneEmojiRows(width: Double, state: KeyboardInputState,
                                       action: KeyboardReturnAction) -> [Row] {
        let metrics = phoneMetrics(width: width, emoji: true)
        let edge = 3.0
        let gap = 4.0
        let cellHeight = 34.0
        let pitch = 39.0
        let contentTop = metrics.top + 30.0
        let panelLayer: KeyboardInputState.Layer = state.layer == .emoticons ? .emoticons : .emoji
        let columns = panelLayer == .emoticons ? 6 : 9
        let pageSize = columns * 5
        let values = state.emojiSearchText.isEmpty
            ? panelLayer == .emoji
                ? KeyboardPanelCatalog.items(for: .emoji, category: state.emojiCategory, page: state.panelPage, pageSize: pageSize)
                : KeyboardPanelCatalog.items(for: .emoticons, category: state.emojiCategory,
                                             page: state.panelPage, pageSize: pageSize)
            : KeyboardPanelCatalog.search(state.emojiSearchText, layer: panelLayer, page: state.panelPage, pageSize: pageSize)
        let literals = values.map { key(.literal($0.value, raw: true)) }
        let rows = (0..<5).compactMap { index -> Row? in
            let keys = Array(literals.dropFirst(index * columns).prefix(columns))
            guard !keys.isEmpty else { return nil }
            let gaps = keys.count == 9 ? [4, 4, 4, 4, 4, 17, 4, 4] : Array(repeating: gap, count: max(0, keys.count - 1))
            let rowRight = keys.count == 9 ? -24.0 : edge
            return Row(keys: keys, y: contentTop + Double(index) * pitch, height: cellHeight,
                       left: edge, right: rowRight, gaps: gaps)
        }
        let panelSwitch: KeyboardKeyAction = panelLayer == .emoji ? .emoticons : .emoji
        let footer = [key(.alphabet, 1.4), key(panelSwitch, 1.4)] + KeyboardPanelCatalog.EmojiCategory.allCases.map {
            key(.emojiCategory(Int16($0.rawValue)))
        } + [key(.delete, 1.4)]
        return rows + [Row(keys: footer, y: contentTop + 5 * pitch + 4,
                           height: 34, left: edge, right: edge, gap: 2)]
    }

    private static func phonePanelRows(width: Double, state: KeyboardInputState,
                                       action: KeyboardReturnAction) -> [Row] {
        let metrics = phoneMetrics(width: width)
        let pitch = metrics.height + 11
        let edge = 8.0
        let gap = 9.0
        let literal = { (value: String) in key(.literal(value, raw: true)) }
        let footer = [key(.alphabet, 48), key(.emoji, 48), key(.space, 210.667), key(.returnAction(action), 102.333)]
        let rows: [[Key]]
        switch state.layer {
        case .numbers, .numbersMore, .punctuation:
            rows = [
                Array("1234567890").map { literal(String($0)) },
                ["-", "/", ":", ";", "(", ")", "¥", "&", "“", "”"].map(literal),
                [key(.symbols, 1.1), literal("°"), literal(","), literal("\\"), literal("?"), literal("!"), literal("."), key(.delete, 1.1)]
            ]
        case .symbols:
            rows = [
                ["【", "】", "{", "}", "#", "%", "^", "*", "+", "="].map(literal),
                ["_", "—", "\\", "|", "~", "«", "»", "$", "&", "."].map(literal),
                [key(.numbers, 1.1), literal("…"), literal(","), literal("^_^"), literal("?"), literal("!"), literal("'"), key(.delete, 1.1)]
            ]
        default:
            return []
        }
        let body = rows.enumerated().map { index, keys in
            Row(keys: keys, y: metrics.top + Double(index) * pitch, height: metrics.height,
                left: edge, right: edge, gap: gap, outerGap: index == 2 ? 12.0 : nil)
        }
        return body + [Row(keys: footer, y: metrics.top + 3 * pitch, height: metrics.height,
                           left: edge, right: edge, gap: gap)]
    }

    private static func panelRows(base: [Row], state: KeyboardInputState,
                                  policy: KeyboardLiteralPolicySnapshot,
                                  action: KeyboardReturnAction) -> [Row] {
        if state.layer == .emoji && base.count == 4 {
            let values = KeyboardPanelCatalog.items(for: state.layer, category: state.emojiCategory,
                                                    page: state.panelPage, pageSize: 28)
                .map { key(state.literal($0.value, policy: policy)) }
            let rows = (0..<4).map { index in
                Row(keys: Array(values.dropFirst(index * 7).prefix(7)),
                    y: 48 + Double(index) * 43, height: 39, left: 8, right: 8, gap: 4)
            }
            let footer = Row(
                keys: [key(.alphabet, 1.5), key(.emoticons, 1.4)] + KeyboardPanelCatalog.EmojiCategory.allCases.map {
                    key(.emojiCategory(Int16($0.rawValue)))
                } + [key(.delete, 1.2)],
                y: 225, height: 37, left: 8, right: 8, gap: 2)
            return rows + [footer]
        }
        let main = Array(base.dropLast())
        let panelPageSize = state.layer == .emoji ? 28 : 9
        let values: [Key] = state.layer == .numbers
            ? "1234567890-/:;()¥&@\".,?!'".map { key(state.literal(String($0), policy: policy)) }
            : KeyboardPanelCatalog.items(for: state.layer, category: state.emojiCategory,
                                          page: state.panelPage, pageSize: panelPageSize)
                .map { key(state.literal($0.value, policy: policy)) }
        let sizes = Array(main.prefix(3)).map { $0.keys.count }
        func chunk(_ offset: Int, _ count: Int) -> [Key] {
            Array(values.dropFirst(offset).prefix(count))
        }
        func nonEmpty(_ keys: [Key]) -> [Key] { keys.isEmpty ? [key(.alphabet)] : keys }
        let firstRow = nonEmpty(chunk(0, sizes[0]))
        let secondRow = nonEmpty(chunk(sizes[0], sizes[1]))
        let thirdRow = nonEmpty(chunk(sizes[0] + sizes[1], sizes[2]))
        let pageCount = KeyboardPanelCatalog.pageCount(for: state.layer, category: state.emojiCategory, pageSize: panelPageSize)
        let pageControls = pageCount > 1 ? [key(.panelPage(-1)), key(.panelPage(1))] : []
        let returnKey = key(.returnAction(action))
        let widthAction: KeyboardKeyAction = .width(state.width)
        let bottom: [Key] = switch state.layer {
        case .numbers: [key(.alphabet), key(.numbersMore), key(.symbols), key(widthAction), key(.emoji), key(.space, 2), returnKey]
        case .numbersMore: [key(.alphabet), key(.numbers), key(.symbols), key(widthAction), key(.emoji), key(.space, 2), returnKey]
        case .symbols, .punctuation: [key(.alphabet), key(.numbers), key(widthAction), key(.emoji), key(.space, 2), returnKey]
        case .emoji:
            [key(.alphabet, 1.5), key(.emoticons, 1.4)] + KeyboardPanelCatalog.EmojiCategory.allCases.map { key(.emojiCategory(Int16($0.rawValue))) } + [key(.delete, 1.2)]
        case .emoticons: [key(.alphabet)] + pageControls + [key(.emoji), key(.numbers), key(.space, 2), returnKey]
        case .alphabet: [key(.numbers), key(.space, 2), returnKey]
        }
        let rows = [firstRow, secondRow, thirdRow]
        return rows.enumerated().map { index, keys in
            let row = main[index]
            return Row(keys: keys, y: row.y, height: row.height, left: row.left, right: row.right,
                       gap: row.gaps.first ?? 6)
        } + [Row(keys: bottom, y: base[base.count - 1].y, height: base[base.count - 1].height,
                 left: base[base.count - 1].left, right: base[base.count - 1].right,
                 gap: base[base.count - 1].gaps.first ?? 6)]
    }

    static func decorate(_ key: KeyboardKeyLayout, state: KeyboardInputState,
                         frame: IOSFrame, textEnabled: Bool, mode: KeyboardLayoutMode,
                         candidateCount: Int? = nil, spaceLabel: String = "拼", auxiliaryAdmissible: Bool = false) -> KeyboardKeyLayout {
        let label: String
        let available: Bool
        let nineKey = mode == .iPhoneNineKeyPortrait && state.language == .chinese
        let composing = frame.preedit.contains { !$0.text.isEmpty }
        switch key.action {
        case .pinyinChoice(let choice):
            label = choice.text
            available = choice.keySpan > 0
        case .digit(let value):
            label = [2: "A B C", 3: "D E F", 4: "G H I", 5: "J K L", 6: "M N O", 7: "P Q R S", 8: "T U V", 9: "W X Y Z"][Int(value)] ?? String(value)
            available = true
        case .choosePinyin: label = "选拼音"; available = true
        case .punctuation: label = "，。?!"; available = true
        case .emoji: label = "表情"; available = true
        case .dictation: label = "听写"; available = true
        case .emoticons: label = "颜文字"; available = true
        case .symbols where nineKey: label = "#@¥"; available = true
        case .input("'") where nineKey: label = "分 隔"; available = composing
        case .confirmCandidate: label = "确 认"; available = composing && !frame.candidates.isEmpty
        case .input(let text) where frame.auxiliary.enabled && frame.auxiliary.available && text == frame.auxiliary.trigger:
            label = "辅"; available = auxiliaryAdmissible
        case .switchToLatin: label = state.language == .chinese ? (nineKey ? "ABC" : "abc") : "拼音"; available = true
        case .space: label = nineKey ? (composing ? "选 定" : "空 格") : spaceLabel; available = true
        case .alphabet:
            label = (mode == .iPadCompactPortrait || mode == .iPadFullPortrait || mode == .iPadSplitPortrait) &&
                (state.layer == .emoji || state.layer == .emoticons) ? "A B C" :
                (state.language == .chinese ? "拼音" : "ABC")
            available = true
        case .shift:
            label = state.letterCase == .caps ? "大写锁定" : (state.letterCase == .upper || state.shiftHeld ? "单次大写" : "大写")
            available = true
        case .candidateSlot(let slot): label = key.label; available = slot < (candidateCount ?? frame.candidates.count)
        case .page(let delta): label = delta < 0 ? "上一页" : "下一页"; available = true
        case .panelPage(let delta): label = delta < 0 ? "上一组" : "下一组"; available = true
        case .emojiCategory(let category):
            label = KeyboardPanelCatalog.EmojiCategory(rawValue: Int(category))?.footerLabel ?? "表情分类"
            available = true
        case .panelSearch: label = "搜索表情"; available = true
        case .numbersMore: label = "更多"; available = true
        case .tab:
            label = frame.preedit.isEmpty ? "制表" : (state.shiftHeld ? "上一个候选" : "下一个候选")
            available = frame.preedit.isEmpty || !frame.candidates.isEmpty
        default: label = key.label; available = true
        }
        let system = key.action == .globe || key.action == .hideKeyboard
        let accessibilityLabel = key.action == .numbers
            ? (state.layer == .numbers ? "返回字母键盘" : "数字键盘")
            : label
        let glyph: String? = switch key.action {
        case .returnAction where nineKey && composing: nil
        default: symbol(key.action, state: state)
        }
        return KeyboardKeyLayout(action: key.action, visualFrame: key.visualFrame, hitFrame: key.hitFrame,
            accessibilityFrame: key.accessibilityFrame, label: label, accessibilityLabel: accessibilityLabel,
            isEnabled: key.isEnabled && available && (system || textEnabled), accessibilityIdentifier: key.accessibilityIdentifier,
            symbolName: glyph,
            secondaryLegend: secondaryLegend(key, state: state, mode: mode), usesNineKeyStyle: nineKey)
    }

    private static func symbol(_ action: KeyboardKeyAction, state: KeyboardInputState) -> String? {
        switch action {
        case .digit: nil
        case .emoji: "face.smiling"
        case .emoticons: nil
        case .pinyinChoice: nil
        case .returnAction(.return): "return"
        case .returnAction(.search): "magnifyingglass"
        case .returnAction(.go): "arrow.right"
        case .shift: state.letterCase == .caps ? "capslock.fill" :
            (state.letterCase == .upper || state.shiftHeld ? "shift.fill" : "shift")
        case .delete: "delete.left"
        case .globe: "globe"
        case .dictation: "mic.fill"
        case .tab: "arrow.right.to.line"
        case .hideKeyboard: "keyboard.chevron.compact.down"
        case .page(let delta): delta < 0 ? "chevron.left" : "chevron.right"
        case .emojiCategory(let rawValue): KeyboardPanelCatalog.EmojiCategory(rawValue: Int(rawValue))?.symbolName
        case .panelSearch: "magnifyingglass"
        case .panelPage: nil
        default: nil
        }
    }

    private static func secondaryLegend(_ key: KeyboardKeyLayout, state: KeyboardInputState, mode: KeyboardLayoutMode) -> String? {
        if mode == .iPhoneNineKeyPortrait { return nil }
        guard state.layer == .alphabet, !state.shiftHeld else { return nil }
        if mode == .iPadCompactPortrait || mode == .iPadSplitPortrait {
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
                                   scrollOffset: Double = 0) -> [KeyboardKeyLayout] {
        let widths = choices.map { max(41, Double($0.text.count) * 9 + 20) }
        let offset = min(max(0, scrollOffset), max(0, widths.reduce(0, +) - bounds.width))
        return choices.enumerated().compactMap { index, choice in
            let x = bounds.x + widths.prefix(index).reduce(0, +) - offset
            let left = max(bounds.x, x)
            let right = min(bounds.maxX, x + widths[index])
            guard right > left else { return nil }
            let rect = KeyboardRect(x: left, y: bounds.y, width: right - left, height: 38)
            return makeKey(action: .pinyinChoice(choice), visual: rect, hit: rect, identifier: "pinyin-choice-\(choice.stableID)")
        }
    }

    static func place(_ rows: [Row], in bounds: KeyboardRect, stripHeight: Double) -> [[KeyboardKeyLayout]] {
        rows.enumerated().map { rowIndex, row in
            let top = rowIndex == 0 ? stripHeight : (rows[rowIndex - 1].y + rows[rowIndex - 1].height + row.y) / 2
            let bottom = rowIndex == rows.count - 1 ? min(row.y + row.height + 4, bounds.height) : (row.y + row.height + rows[rowIndex + 1].y) / 2
            if let segments = row.segments {
                return segments.enumerated().flatMap { segmentIndex, segment in
                    let unit = (segment.width - segment.gaps.reduce(0, +)) /
                        segment.keys.reduce(0) { $0 + $1.weight }
                    return segment.keys.enumerated().map { column, key in
                        let prefix = segment.keys.prefix(column).reduce(0) { $0 + $1.weight }
                        let x = bounds.x + segment.x + unit * prefix + segment.gaps.prefix(column).reduce(0, +)
                        let visual = KeyboardRect(x: x, y: bounds.y + row.y, width: unit * key.weight, height: row.height)
                        let hitLeft = bounds.x + segment.x + (column == 0 ? 0 : x - (bounds.x + segment.x) - segment.gaps[column - 1] / 2)
                        let hitRight = column == segment.keys.count - 1 ? bounds.x + segment.x + segment.width : visual.maxX + segment.gaps[column] / 2
                        let hitTop = bounds.y + top
                        let hitBottom = bounds.y + bottom
                        let hit = KeyboardRect(x: min(hitLeft, visual.x), y: min(hitTop, visual.y),
                            width: max(hitRight, visual.maxX) - min(hitLeft, visual.x),
                            height: max(hitBottom, visual.maxY) - min(hitTop, visual.y))
                        return makeKey(action: key.action, visual: visual, hit: hit,
                            identifier: "key-\(rowIndex)-\(segmentIndex)-\(column)")
                    }
                }
            }
            let unit = (bounds.width - row.left - row.right - row.gaps.reduce(0, +)) /
                row.keys.reduce(0) { $0 + $1.weight }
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
        case .choosePinyin: label = "选拼音"; enabled = true
        case .punctuation: label = "，。?!"; enabled = true
        case .emoji: label = "表情"; enabled = true
        case .dictation: label = "听写"; enabled = true
        case .emoticons: label = "颜文字"; enabled = true
        case .candidateSlot(let slot): label = slot == 9 ? "0" : String(slot + 1); enabled = true
        case .page(let delta): label = delta < 0 ? "上一页" : "下一页"; enabled = true
        case .panelPage(let delta): label = delta < 0 ? "上一组" : "下一组"; enabled = true
        case .emojiCategory(let category):
            label = KeyboardPanelCatalog.EmojiCategory(rawValue: Int(category))?.footerLabel ?? "表情分类"
            enabled = true
        case .panelSearch: label = "搜索表情"; enabled = true
        case .numbersMore: label = "更多"; enabled = true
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
        case .confirmCandidate: label = "确认候选"; enabled = true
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
