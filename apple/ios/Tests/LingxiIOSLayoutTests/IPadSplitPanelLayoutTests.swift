import LingxiIOSLayout
import LingxiIOSShared
import Testing

private let splitLayers: [KeyboardInputState.Layer] = [.alphabet, .numbers, .numbersMore, .symbols, .emoji, .emoticons]

@Test("iPad split mode uses two key groups with an empty center gap", arguments: [
    (756.0, 340.0), (834.0, 340.0), (1032.0, 403.0)
])
func iPadSplitRowsLeaveCenterGap(_ sample: (Double, Double)) {
    let (width, height) = sample
    for layer in splitLayers {
        let layout = splitLayout(width: width, height: height, layer: layer)
        #expect(layout.mode == .iPadSplitPortrait)
        #expect(!layout.rows.isEmpty)
        for row in layout.rows {
            let keys = row.sorted { $0.visualFrame.x < $1.visualFrame.x }
            #expect(keys.count >= 2)
            let gaps = zip(keys, keys.dropFirst()).map { $1.visualFrame.x - $0.visualFrame.maxX }
            #expect(gaps.max() ?? 0 >= 68, "split gap missing for \(width) \(layer)")
            for key in keys {
                #expect(layout.usableBounds.contains(key.visualFrame))
                #expect(key.hitFrame.contains(key.visualFrame))
                #expect(key.accessibilityFrame == key.hitFrame)
            }
        }
    }
}

@Test("iPad split alphabet footer preserves emoji and dictation actions")
func iPadSplitAlphabetFooterPreservesSystemActions() {
    let layout = splitLayout(width: 834, height: 340, layer: .alphabet)
    let footer = layout.rows.last!.map(\.action)
    #expect(footer.contains(.globe))
    #expect(footer.contains(.emoji))
    #expect(footer.contains(.dictation))
    #expect(footer.contains(.space))
    #expect(footer.contains(.hideKeyboard))
    #expect(layout.rows.last!.first { $0.action == .emoji }?.symbolName == "face.smiling")
    #expect(layout.rows.last!.first { $0.action == .dictation }?.symbolName == "mic.fill")
}
@Test("iPad split footer keeps one semantic action per rendered key")
func iPadSplitFooterActionsRemainDistinct() {
    for layer in splitLayers {
        let layout = splitLayout(width: 834, height: 340, layer: layer)
        let footer = layout.rows.last!.map(\.action)
        #expect(footer.contains(.hideKeyboard))
        if layer == .emoji || layer == .emoticons {
            #expect(footer.contains(.panelSearch))
            #expect(footer.contains(.alphabet))
        } else {
            #expect(footer.contains(.globe))
            #expect(footer.filter { $0 == .space }.count >= 1)
        }
        #expect(Set(layout.keys.map(\.accessibilityIdentifier)).count == layout.keys.count)
    }
}

@Test("full iPad form remains the contiguous layout")
func iPadFullFormRemainsDefault() {
    let traits = layoutTraits(idiom: .pad, width: 834, height: 340,
        viewport: KeyboardSize(width: 834, height: 1210), safeArea: .init(bottom: 20))
    let layout = KeyboardLayout.make(traits: traits, frame: splitFrame(), inputState: .init(layer: .alphabet))
    #expect(layout.mode == .iPadCompactPortrait)
    #expect(layout.rows.first!.map(\.action).contains(.tab))
}

private func splitLayout(width: Double, height: Double, layer: KeyboardInputState.Layer) -> KeyboardLayout {
    let traits = layoutTraits(idiom: .pad, width: width, height: height,
        viewport: KeyboardSize(width: width, height: width == 1032 ? 1376 : 1210),
        safeArea: .init(bottom: 20), iPadKeyboardForm: .split)
    return KeyboardLayout.make(traits: traits, frame: splitFrame(), inputState: .init(layer: layer),
        literalPolicy: .init(chinesePunctuationMode: .halfwidth))
}

private func splitFrame() -> IOSFrame {
    IOSFrame(
        generation: 1, sessionID: 1, preedit: [], candidates: [], pinyinChoices: [],
        windowStart: 0, highlight: 0, commit: nil, hasMore: false, truncated: false,
        persistHint: 0, error: nil
    )
}

private extension KeyboardRect {
    func contains(_ other: KeyboardRect) -> Bool {
        x <= other.x && y <= other.y && maxX >= other.maxX && maxY >= other.maxY
    }
}
