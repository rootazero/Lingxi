import LingxiIOSLayout
import LingxiIOSShared
import Testing

private let panelLayers: [KeyboardInputState.Layer] = [.numbers, .numbersMore, .symbols]

private func iPadPanelLayout(width: Double, height: Double, layer: KeyboardInputState.Layer) -> KeyboardLayout {
    KeyboardLayout.make(
        traits: layoutTraits(
            idiom: .pad,
            width: width,
            height: height,
            viewport: KeyboardSize(width: width, height: width == 1032 ? 1376 : 1210),
            safeArea: .init(bottom: 20)
        ),
        frame: layoutFrame(),
        inputState: .init(layer: layer, width: .half),
        literalPolicy: .init(chinesePunctuationMode: .halfwidth)
    )
}

@Test("iPad emoji uses five-row grouped content and native search placement", arguments: [
    (756.0, 340.0, 16), (834.0, 340.0, 17), (1032.0, 403.0, 21)
])
func iPadEmojiRowsMatchNativeProfile(_ sample: (Double, Double, Int)) {
    let (width, height, columns) = sample
    let layout = iPadPanelLayout(width: width, height: height, layer: .emoji)
    #expect(layout.rows.count == 6)
    #expect(layout.rows.dropLast().allSatisfy { $0.count == columns })
    #expect(layout.rows.dropLast().map(\.first!.visualFrame.y) == [34, 81, 128, 175, 222])
    #expect(layout.candidateStrip.frame.height == 0)
    #expect(layout.rows.last!.map(\.action) ==
        [.alphabet, .panelSearch, .emoticons] + KeyboardPanelCatalog.EmojiCategory.allCases.map {
            .emojiCategory(Int16($0.rawValue))
        } + [.delete, .hideKeyboard])
}

@Test("iPad emoji search reserves the header without changing footer controls")
func iPadEmojiSearchUsesHeaderSpace() {
    let layout = KeyboardLayout.make(
        traits: layoutTraits(idiom: .pad, width: 756, height: 340,
            viewport: KeyboardSize(width: 756, height: 1210), safeArea: .init(bottom: 20)),
        frame: layoutFrame(), inputState: .init(layer: .emoji, panelSearchPresented: true),
        literalPolicy: .init(chinesePunctuationMode: .halfwidth))
    #expect(layout.candidateStrip.frame.height == 54)
    #expect(layout.rows.dropLast().map(\.first!.visualFrame.y) == [68, 107, 146, 185, 224])
    #expect(layout.rows.last!.map(\.action).contains(.panelSearch))
}

@Test("iPad numeric and symbol rows use measured profile structures", arguments: [
    (756.0, 340.0, [11, 10, 11, 6]),
    (834.0, 340.0, [12, 11, 11, 6]),
    (1032.0, 403.0, [14, 14, 13, 12, 6])
])
func iPadNumericRowsMatchNativeMeasurements(_ sample: (Double, Double, [Int])) {
    let (width, height, counts) = sample
    for layer in panelLayers {
        let layout = iPadPanelLayout(width: width, height: height, layer: layer)
        #expect(layout.rows.map(\.count) == counts, "\(width) \(layer)")
        if layer == .numbers {
            let bodyActions = layout.rows.dropLast().flatMap { $0 }.map(\.action)
            if width < 1000 {
                #expect(bodyActions.contains(.symbols))
            } else {
                #expect(!bodyActions.contains(.symbols))
            }
            #expect(layout.rows.last!.map(\.action).contains(.numbers))
        }
        if layer == .symbols {
            #expect(layout.rows.dropLast().flatMap { $0 }.contains { $0.action == .numbers })
        }
        #expect(layout.rows.dropLast().flatMap { $0 }.contains { key in
            if case .returnAction = key.action { return true }
            return false
        })
    }
}

@Test("iPad numeric navigation remains at the measured switch positions")
func iPadNumericNavigationUsesExplicitPositions() {
    let narrow = iPadPanelLayout(width: 756, height: 340, layer: .numbers)
    #expect(narrow.rows[2].first?.action == .symbols)
    #expect(narrow.rows[2].last?.action == .symbols)

    let wide = iPadPanelLayout(width: 834, height: 340, layer: .numbers)
    #expect(wide.rows[0].first?.action == .tab)
    #expect(wide.rows[1].first?.action == .numbers)
    #expect(wide.rows[2].first?.action == .symbols)
    #expect(wide.rows[2].last?.action == .symbols)
    for (width, height) in [(756.0, 340.0), (834.0, 340.0), (1032.0, 403.0)] {
        #expect(iPadPanelLayout(width: width, height: height, layer: .numbers).rows.last!.map(\.action).contains(.numbers))
    }
}

@Test("iPad alphabet and panel footers use emoji and numeric navigation without abc keycap mutation", arguments: [
    (756.0, 340.0), (834.0, 340.0), (1032.0, 403.0)
])
func iPadPanelFooterMatchesRequestedNavigation(_ sample: (Double, Double)) {
    let (width, height) = sample
    for layer in [KeyboardInputState.Layer.alphabet] + panelLayers {
        let layout = iPadPanelLayout(width: width, height: height, layer: layer)
        let actions = layout.rows.last!.map(\.action)
        let numberAction: KeyboardKeyAction = .numbers
        let language: [KeyboardKeyAction] = width == 756 && layer == .alphabet ? [.switchToLatin] : []
        #expect(actions == [.globe, .emoji, .dictation] + language + [.space, numberAction, .hideKeyboard])
    }
}

func iPadSymbolRowsMatchNativeMeasurements() {
    for (width, height) in [(756.0, 340.0), (834.0, 340.0), (1032.0, 403.0)] {
        let layout = iPadPanelLayout(width: width, height: height, layer: .symbols)
        let labels = Set(layout.rows.dropLast().flatMap { $0 }.map(\.label))
        for glyph in ["^", "_", "|", "\\", "<", ">", "{", "}"] {
            #expect(labels.contains(glyph), "\(width) is missing \(glyph)")
        }
    }
}

@Test("iPad panel hit and accessibility geometry share visible non-overlapping bounds", arguments: [
    (756.0, 340.0), (834.0, 340.0), (1032.0, 403.0)
])
func iPadPanelHitsAndAccessibilityShareGeometry(_ sample: (Double, Double)) {
    let (width, height) = sample
    for layer in panelLayers {
        let layout = iPadPanelLayout(width: width, height: height, layer: layer)
        let keys = layout.keys
        #expect(Set(keys.map(\.accessibilityIdentifier)).count == keys.count)
        for key in keys {
            #expect(key.hitFrame.contains(key.visualFrame))
            #expect(key.accessibilityFrame == key.hitFrame)
            #expect(layout.usableBounds.contains(key.visualFrame))
        }
        for (index, key) in keys.enumerated() {
            for other in keys.dropFirst(index + 1) {
                #expect(key.hitFrame.intersection(other.hitFrame) == nil,
                    "\(width) \(layer) key \(index) \(key.hitFrame.x),\(key.hitFrame.width) overlaps \(other.accessibilityIdentifier) \(other.hitFrame.x),\(other.hitFrame.width)")
            }
        }
    }
}

@Test("iPad symbols never fall back to alphabet rows")
func iPadSymbolsHaveNoFallbackAlphabetRows() {
    for (width, height) in [(756.0, 340.0), (834.0, 340.0), (1032.0, 403.0)] {
        let layout = iPadPanelLayout(width: width, height: height, layer: .symbols)
        #expect(layout.rows.dropLast().allSatisfy { row in
            row.allSatisfy { key in
                if case .alphabet = key.action { return false }
                return true
            }
        })
    }
}

private extension KeyboardRect {
    func contains(_ other: KeyboardRect) -> Bool {
        x <= other.x && y <= other.y && maxX >= other.maxX && maxY >= other.maxY
    }

    func intersection(_ other: KeyboardRect) -> KeyboardRect? {
        let x = max(self.x, other.x)
        let y = max(self.y, other.y)
        let maxX = min(self.maxX, other.maxX)
        let maxY = min(self.maxY, other.maxY)
        guard maxX - x > 1e-9, maxY - y > 1e-9 else { return nil }
        return KeyboardRect(x: x, y: y, width: maxX - x, height: maxY - y)
    }

    var isEmpty: Bool { width <= 0 || height <= 0 }
}

private func layoutFrame() -> IOSFrame {
    IOSFrame(
        generation: 1, sessionID: 1, preedit: [], candidates: [], pinyinChoices: [],
        windowStart: 0, highlight: 0, commit: nil, hasMore: false, truncated: false,
        persistHint: 0, error: nil
    )
}
