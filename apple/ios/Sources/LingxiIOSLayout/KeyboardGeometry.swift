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

    static func mode(traits: KeyboardTraits, bounds: KeyboardRect) -> KeyboardLayoutMode {
        let viewport = traits.hostViewport
        guard viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > viewport.width,
              traits.canvasWidth <= viewport.width, traits.availableHeight <= viewport.height,
              traits.inputContext == .text else { return .unsupported }
        // These support envelopes and breakpoints are project calibration, not Apple thresholds.
        switch traits.idiom {
        case .phone where (320...500).contains(bounds.width) && (314...400).contains(bounds.height):
            return .iPhonePortrait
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
        case .iPhonePortrait: return phoneRows(action: action)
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

    private static func phoneRows(action: KeyboardReturnAction) -> [Row] {
        let edge = 20.0 / 3
        return [
            Row(keys: text("qwertyuiop"), y: 53, height: 45, left: edge, right: edge, gap: 6),
            Row(keys: text("asdfghjkl"), y: 109, height: 45, left: 28, right: 28, gap: 6),
            Row(keys: [key(.shift, 50.0 / (112.0 / 3))] + text("zxcvbnm") + [key(.delete, 151.0 / 112)],
                y: 165, height: 45, left: edge, right: edge, gap: 6, outerGap: 44.0 / 3),
            // Unsupported emoji panel removed; space absorbs that surface rather than a dead slot.
            Row(keys: [key(.numbers, 48), key(.space, 264.667), key(.returnAction(action), 102.333)],
                y: 221, height: 45, left: edge, right: edge, gap: 6)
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

    static func place(_ rows: [Row], in bounds: KeyboardRect, stripHeight: Double) -> [[KeyboardKeyLayout]] {
        rows.enumerated().map { rowIndex, row in
            let unit = (bounds.width - row.left - row.right - row.gaps.reduce(0, +)) /
                row.keys.reduce(0) { $0 + $1.weight }
            let top = rowIndex == 0 ? stripHeight : (rows[rowIndex - 1].y + rows[rowIndex - 1].height + row.y) / 2
            let bottom = rowIndex == rows.count - 1 ? row.y + row.height + 4 : (row.y + row.height + rows[rowIndex + 1].y) / 2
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
        case .input(let value): label = value; enabled = true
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
        case .returnAction(.unsupported): label = "不可用"; enabled = false
        }
        return KeyboardKeyLayout(
            action: action, visualFrame: visual, hitFrame: hit, accessibilityFrame: hit,
            label: label, accessibilityLabel: label, isEnabled: enabled, accessibilityIdentifier: identifier
        )
    }
}
