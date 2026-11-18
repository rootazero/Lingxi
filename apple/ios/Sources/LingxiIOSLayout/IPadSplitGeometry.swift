import LingxiIOSShared

/// Geometry for Lingxi's explicit split iPad form. The two side segments share the
/// existing row cadence but leave a real, non-interactive center gap.
enum IPadSplitGeometry {
    static func rows(width: Double, action: KeyboardReturnAction, state: KeyboardInputState,
                     policy: KeyboardLiteralPolicySnapshot) -> [KeyboardGeometry.Row] {
        let source: [KeyboardGeometry.Row]
        switch state.layer {
        case .numbers, .numbersMore, .symbols, .punctuation, .emoji, .emoticons:
            source = IPadPanelGeometry.rows(mode: .iPadCompactPortrait, width: width, action: action,
                                            state: state, policy: policy)
        default:
            source = KeyboardGeometry.rows(mode: .iPadCompactPortrait, width: width, action: action)
        }
        return source.map { split($0, width: width) }
    }

    private static func split(_ row: KeyboardGeometry.Row, width: Double) -> KeyboardGeometry.Row {
        guard row.keys.count > 1 else { return row }
        let splitIndex = (row.keys.count + 1) / 2
        let leftKeys = Array(row.keys.prefix(splitIndex))
        let rightKeys = Array(row.keys.dropFirst(splitIndex))
        let outer = max(8, min(16, width * 0.012))
        let centerGap = max(68, min(104, width * 0.10))
        let sideWidth = max(1, (width - outer * 2 - centerGap) / 2)
        let gap = row.gaps.first ?? 7
        return KeyboardGeometry.Row(
            segments: [
                KeyboardGeometry.Segment(keys: leftKeys, x: outer, width: sideWidth, gap: gap),
                KeyboardGeometry.Segment(keys: rightKeys, x: outer + sideWidth + centerGap, width: sideWidth, gap: gap)
            ], y: row.y, height: row.height)
    }
}
