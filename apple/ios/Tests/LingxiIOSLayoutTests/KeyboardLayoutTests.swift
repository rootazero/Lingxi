import LingxiIOSLayout
import LingxiIOSShared
import Testing

func layoutTraits(
    idiom: KeyboardTraits.Idiom = .phone, width: Double = 440, height: Double = 348,
    viewport: KeyboardSize = KeyboardSize(width: 440, height: 956),
    safeArea: KeyboardInsets = KeyboardInsets(bottom: 34),
    appearance: KeyboardTraits.Appearance = .light,
    contrast: KeyboardTraits.Contrast = .normal,
    contentSize: KeyboardTraits.ContentSize = .large,
    context: KeyboardTraits.InputContext = .text,
    returnAction: KeyboardReturnAction = .return
) -> KeyboardTraits {
    KeyboardTraits(
        idiom: idiom, hostViewport: viewport, canvasWidth: width, availableHeight: height,
        safeArea: safeArea, appearance: appearance, contrast: contrast,
        contentSize: contentSize, inputContext: context, returnAction: returnAction
    )
}

@Test("Measured portrait row structures include both compact arrangements", arguments: [
    (440.0, 348.0, KeyboardTraits.Idiom.phone, KeyboardLayoutMode.iPhonePortrait, [10, 9, 9, 3]),
    (756.0, 340.0, .pad, .iPadCompactPortrait, [11, 10, 11, 5]),
    (834.0, 340.0, .pad, .iPadCompactPortrait, [12, 11, 11, 5]),
    (1032.0, 403.0, .pad, .iPadFullPortrait, [14, 14, 13, 12, 5])
])
func measuredStructures(_ sample: (Double, Double, KeyboardTraits.Idiom, KeyboardLayoutMode, [Int])) {
    let (width, height, idiom, mode, counts) = sample
    let layout = KeyboardLayout.make(traits: layoutTraits(
        idiom: idiom, width: width, height: height,
        viewport: KeyboardSize(width: width, height: 1400),
        safeArea: KeyboardInsets(bottom: idiom == .phone ? 34 : 20)
    ), frame: layoutFrame())
    #expect(layout.mode == mode)
    #expect(layout.rows.map(\.count) == counts)
    #expect(layout.rows[0].first?.action == (mode == .iPadFullPortrait ? .literal("·", raw: false) : (width == 834 ? .tab : .input("q"))))
    #expect(layout.rows[mode == .iPadFullPortrait ? 2 : 1].first?.action ==
        (width == 834 || mode == .iPadFullPortrait ? .switchToLatin : .input("a")))
    #expect(layout.rows.flatMap { $0 }.contains { $0.action == .input("m") })
    #expect(layout.rows.flatMap { $0 }.filter { $0.action == .returnAction(.return) }.count == 1)
    #expect(layout.bottomActions.map(\.action) == [])
    if idiom == .phone {
        #expect(layout.rows[3].map(\.action) == [.numbers, .space, .returnAction(.return)])
        #expect(layout.rows[3].first { $0.action == .space }?.label == "拼")
    }
    if mode == .iPadFullPortrait {
        let digits: [KeyboardKeyAction] = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { .literal($0, raw: true) }
        #expect(layout.rows[0].dropLast().map(\.action) == [.literal("·", raw: false)] + digits +
            [.literal("－", raw: false), .literal("＝", raw: false)])
    }
}

@Test("Phone canvas budget ends at the visible bottom row")
func phoneCanvasBudget() {
    // preferredKeyboardHeight=328, safeArea.bottom=34 → usable=294.
    // Key rows end at y=266 (geometry constant); hit frames extend to usable bottom (294).
    let layout = KeyboardLayout.make(traits: layoutTraits(height: 328, safeArea: KeyboardInsets(bottom: 34)), frame: layoutFrame())
    #expect(layout.mode == .iPhonePortrait)
    #expect(layout.usableBounds.height == 294)
    #expect(layout.rows.last?.last?.visualFrame.maxY == 266)
    #expect(layout.rows.last?.allSatisfy { $0.hitFrame.maxY <= 294 } == true)
}

@Test("Phone content excludes the system footer and keeps every key drawable and tappable", arguments: [
    (402.0, 254.0, 49.0, 43.0, 54.0),
    (440.0, 266.0, 53.0, 45.0, 56.0)
])
func phoneHostedContent(_ sample: (Double, Double, Double, Double, Double)) throws {
    for scheme in [IOSInputScheme.quanpin, .nineKey] {
        let layout = KeyboardLayout.make(traits: layoutTraits(
            width: sample.0, height: sample.1,
            viewport: .init(width: sample.0, height: 956), safeArea: .init()
        ), frame: layoutFrame(), scheme: scheme)
        #expect(layout.mode == (scheme == .nineKey ? .iPhoneNineKeyPortrait : .iPhonePortrait))
        let first = try #require(layout.rows.first?.first)
        #expect(first.visualFrame.y == sample.2)
        #expect(first.visualFrame.height == sample.3)
        for (index, row) in layout.rows.enumerated() {
            #expect(row.first?.visualFrame.y == sample.2 + Double(index) * sample.4)
            #expect(row.allSatisfy {
                $0.visualFrame.maxY <= layout.usableBounds.maxY &&
                $0.hitFrame.maxY <= layout.usableBounds.maxY &&
                $0.hitFrame.y <= $0.visualFrame.y && $0.hitFrame.maxY >= $0.visualFrame.maxY &&
                $0.accessibilityFrame == $0.hitFrame
            })
        }
        #expect(layout.rows.last?.last?.visualFrame.maxY == sample.1)
        #expect(layout.bottomActions.isEmpty, "UIKit renders the globe and microphone outside this canvas")
    }
}

@Test("Nine-key profile keeps digit composition in Rust and exposes verified choice identities")
func nineKeyProfile() {
    let choices = [
        IOSPinyinChoice(text: "ni", keySpan: 2, generation: 4, sessionID: 9, stableID: 0),
        IOSPinyinChoice(text: "ning", keySpan: 4, generation: 4, sessionID: 9, stableID: 1)
    ]
    let frame = IOSFrame(
        generation: 4, sessionID: 9, preedit: [], candidates: [], pinyinChoices: choices,
        windowStart: 0, highlight: 0, commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil
    )
    let layout = KeyboardLayout.make(traits: layoutTraits(), frame: frame, scheme: .nineKey)
    #expect(layout.mode == .iPhoneNineKeyPortrait)
    #expect(layout.rows.map(\.count) == [3, 3, 3, 4])
    #expect(layout.rows.prefix(3).flatMap { $0 }.map(\.action) ==
        [.digit(2), .digit(3), .digit(4), .digit(5), .digit(6), .digit(7), .digit(8), .digit(9), .digit(1)])
    #expect(layout.rows[0].map(\.secondaryLegend) == ["abc", "def", "ghi"])
    #expect(layout.pinyinChoiceKeys.map(\.action) == choices.map(KeyboardKeyAction.pinyinChoice))
    #expect(layout.pinyinChoiceKeys.allSatisfy { layout.keys.contains($0) })
    #expect(layout.pinyinChoiceKeys.allSatisfy { $0.visualFrame.x > layout.rows[0].last!.visualFrame.maxX })
    #expect(KeyboardLayout.make(traits: layoutTraits(), frame: frame).mode == .iPhonePortrait)
}

@Test("Nine-key choice keys retain stable accessibility identities")
func nineKeyChoiceAccessibility() {
    let choices = (0..<3).map { index in
        IOSPinyinChoice(text: ["ni", "ning", "nin"][index], keySpan: UInt32(index + 1), generation: 7, sessionID: 11, stableID: UInt64(index + 4))
    }
    let frame = IOSFrame(generation: 7, sessionID: 11, preedit: [], candidates: [], pinyinChoices: choices,
        commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
    let layout = KeyboardLayout.make(traits: layoutTraits(), frame: frame, scheme: .nineKey)
    #expect(layout.pinyinChoiceKeys.map(\.accessibilityIdentifier) == ["pinyin-choice-4", "pinyin-choice-5", "pinyin-choice-6"])
    #expect(layout.pinyinChoiceKeys.map(\.accessibilityLabel) == ["ni", "ning", "nin"])
    #expect(Set(layout.keys.map(\.accessibilityIdentifier)).count == layout.keys.count)
}

@Test("Canvas glyphs retain semantic labels and legends describe actual Shift output")
func glyphPresentation() throws {
    let layout = KeyboardLayout.make(traits: layoutTraits(), frame: layoutFrame())
    let keys = layout.rows.flatMap { $0 } + layout.bottomActions
    #expect(keys.first { $0.action == .returnAction(.return) }?.symbolName == "return")
    #expect(keys.first { $0.action == .delete }?.symbolName == "delete.left")
    #expect(keys.first { $0.action == .globe } == nil)
    #expect(keys.first { $0.action == .space }?.label == "拼")
    #expect(keys.first { $0.action == .delete }?.accessibilityLabel == "删除")
    let traits = layoutTraits(idiom: .pad, width: 1032, height: 403,
        viewport: .init(width: 1032, height: 1376), safeArea: .init(bottom: 20))
    let full = KeyboardLayout.make(traits: traits, frame: layoutFrame())
    #expect(full.rows[0].first { $0.label == "1" }?.secondaryLegend == "！")
    #expect(full.rows.flatMap { $0 }.first { $0.action == .tab }?.symbolName == "arrow.right.to.line")
    #expect(full.rows.flatMap { $0 }.first { $0.action == .hideKeyboard }?.symbolName == "keyboard.chevron.compact.down")
    let search = KeyboardLayout.make(traits: layoutTraits(returnAction: .search(enabled: true)), frame: layoutFrame())
    #expect(search.rows.flatMap { $0 }.first { $0.action == .returnAction(.search(enabled: true)) }?.symbolName == "magnifyingglass")
    let go = KeyboardLayout.make(traits: layoutTraits(returnAction: .go(enabled: true)), frame: layoutFrame())
    #expect(go.rows.flatMap { $0 }.first { $0.action == .returnAction(.go(enabled: true)) }?.symbolName == "arrow.right")
}

@Test("Compact iPad keys expose the measured native secondary legends")
func compactIPadSecondaryLegends() {
    let expected = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5", "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        "a": "@", "s": "#", "d": "¥", "f": "/", "g": "(", "h": ")", "j": "\"", "k": "\"", "l": "'",
        "z": "%", "x": "-", "c": "~", "v": "…", "b": "`", "n": ";", "m": ":", "，": "!", "。": "?"
    ]
    for (width, viewportHeight) in [(756.0, 1158.0), (834.0, 1210.0)] {
        let layout = KeyboardLayout.make(traits: layoutTraits(
            idiom: .pad, width: width, height: 340,
            viewport: .init(width: width, height: viewportHeight), safeArea: .init(bottom: 20)
        ), frame: layoutFrame())
        let legends = Dictionary(uniqueKeysWithValues: layout.rows.flatMap { $0 }.compactMap { key in
            key.secondaryLegend.map { (key.label, $0) }
        })
        #expect(legends == expected)
    }
}

@Test("Local safe area and constrained canvas, not host screen, own geometry")
func constrainedCanvas() {
    let layout = KeyboardLayout.make(traits: layoutTraits(
        idiom: .pad, width: 780, height: 350,
        viewport: KeyboardSize(width: 1032, height: 1376),
        safeArea: KeyboardInsets(top: 5, left: 12, bottom: 20, right: 12)
    ), frame: layoutFrame())
    #expect(layout.mode == .iPadCompactPortrait)
    #expect(layout.usableBounds == KeyboardRect(x: 12, y: 5, width: 756, height: 325))
    #expect(layout.candidateStripFrame == KeyboardRect(x: 12, y: 5, width: 756, height: 54))
    #expect(layout.rows[0][0].visualFrame.y == 68)
    #expect(layout.rows[0][0].visualFrame.x == 18)
    #expect(layout.rows[0].count == 11)
}

@Test("Measured visible surfaces remain within capture uncertainty", arguments: [
    (440.0, 348.0, KeyboardTraits.Idiom.phone, [53.0, 109, 165, 221], [45.0, 45, 45, 45], 6.667, 37.333),
    (756.0, 340.0, .pad, [63.0, 127.5, 192, 256.5], [55.5, 55.5, 55.5, 55.5], 6.0, 55.5),
    (834.0, 340.0, .pad, [63.0, 127.5, 192, 256.5], [55.5, 55.5, 55.5, 55.5], 75.0, 56.0),
    (1032.0, 403.0, .pad, [61.0, 113.5, 181.5, 249.5, 318], [45.5, 61, 61, 61.5, 61], 113.0, 64.0)
])
func measuredSurfaces(_ sample: (Double, Double, KeyboardTraits.Idiom, [Double], [Double], Double, Double)) {
    let (width, height, idiom, starts, heights, qX, qWidth) = sample
    let layout = KeyboardLayout.make(traits: layoutTraits(
        idiom: idiom, width: width, height: height,
        viewport: KeyboardSize(width: width, height: 1400), safeArea: KeyboardInsets(bottom: 20)
    ), frame: layoutFrame())
    #expect(layout.rows.map { $0[0].visualFrame.y } == starts)
    #expect(layout.rows.map { $0[0].visualFrame.height } == heights)
    let q = layout.rows.flatMap { $0 }.first { $0.action == .input("q") }!
    #expect(abs(q.visualFrame.x - qX) < 0.6)
    #expect(abs(q.visualFrame.width - qWidth) < 0.6)
}

@Test("Phone Shift and Delete use the measured nonuniform outside letter gaps")
func phoneOuterLetterGaps() {
    let layout = KeyboardLayout.make(traits: layoutTraits(), frame: layoutFrame())
    let row = layout.rows[2]
    #expect(abs(row[0].visualFrame.width - 50) < 0.6)
    #expect(abs(row[1].visualFrame.x - 71.333) < 0.6)
    #expect(abs(row[1].visualFrame.width - 37.333) < 0.6)
    #expect(abs(row[8].visualFrame.x - 383.333) < 0.6)
}

@Test("Calibrated widths keep a single nonoverlapping hit/accessibility geometry", arguments: [
    (320.0, KeyboardTraits.Idiom.phone), (440.0, .phone), (500.0, .phone),
    (700.0, .pad), (756.0, .pad), (794.0, .pad), (795.0, .pad), (834.0, .pad),
    (949.0, .pad), (950.0, .pad), (1032.0, .pad), (1100.0, .pad)
])
func containedGeometry(_ sample: (Double, KeyboardTraits.Idiom)) {
    let (width, idiom) = sample
    let layout = KeyboardLayout.make(traits: layoutTraits(
        idiom: idiom, width: width, height: idiom == .phone ? 348 : 430,
        viewport: KeyboardSize(width: 1200, height: 1600), safeArea: KeyboardInsets(bottom: 20)
    ), frame: layoutFrame())
    #expect(layout.mode != .unsupported)
    let keys = layout.rows.flatMap { $0 } + layout.bottomActions
    #expect(Set(keys.map(\.accessibilityIdentifier)).count == keys.count)
    for key in keys {
        #expect(layout.usableBounds.contains(key.hitFrame))
        #expect(key.hitFrame.contains(key.visualFrame))
        #expect(key.accessibilityFrame == key.hitFrame)
        #expect(key.visualFrame.width > 0 && key.visualFrame.height > 0)
    }
    for pair in zip(keys, keys.indices) {
        for other in keys.dropFirst(pair.1 + 1) {
            #expect(min(pair.0.hitFrame.maxX, other.hitFrame.maxX) <= max(pair.0.hitFrame.x, other.hitFrame.x) + 0.000001 ||
                min(pair.0.hitFrame.maxY, other.hitFrame.maxY) <= max(pair.0.hitFrame.y, other.hitFrame.y) + 0.000001)
        }
    }
}

@Test("Appearance and content size never destabilize key geometry", arguments: [
    KeyboardTraits.Appearance.light, .dark
], [KeyboardTraits.ContentSize.small, .large, .accessibility])
func traitStability(_ appearance: KeyboardTraits.Appearance, _ size: KeyboardTraits.ContentSize) {
    for (width, height, idiom) in [(440.0, 348.0, KeyboardTraits.Idiom.phone), (756, 340, .pad), (834, 340, .pad), (1032, 403, .pad)] {
        let traits = layoutTraits(
            idiom: idiom, width: width, height: height, viewport: KeyboardSize(width: width, height: 1400),
            safeArea: KeyboardInsets(bottom: idiom == .phone ? 34 : 20),
            appearance: appearance, contrast: .high, contentSize: size
        )
        let layout = KeyboardLayout.make(traits: traits, frame: layoutFrame())
        let ordinary = KeyboardLayout.make(traits: layoutTraits(
            idiom: idiom, width: width, height: height, viewport: KeyboardSize(width: width, height: 1400),
            safeArea: KeyboardInsets(bottom: idiom == .phone ? 34 : 20)
        ), frame: layoutFrame())
        #expect(layout.rows == ordinary.rows)
        #expect(layout.traits == traits)
        #expect(layout.candidateStripFrame == ordinary.candidateStripFrame)
        #expect(layout == KeyboardLayout.make(traits: traits, frame: layoutFrame()))
    }
}

@Test("Shared Return action controls labels and enabled state", arguments: [
    (KeyboardReturnAction.return, "换行", true),
    (.search(enabled: true), "搜索", true), (.search(enabled: false), "搜索", false),
    (.go(enabled: true), "前往", true), (.go(enabled: false), "前往", false),
    (.unsupported, "不可用", false)
])
func returnStates(_ sample: (KeyboardReturnAction, String, Bool)) {
    let (action, label, enabled) = sample
    let layout = KeyboardLayout.make(traits: layoutTraits(returnAction: action), frame: layoutFrame())
    let key = layout.rows.flatMap { $0 }.first { $0.action == .returnAction(action) }!
    #expect(key.label == label)
    #expect(key.accessibilityLabel == label)
    #expect(key.isEnabled == enabled)
}

@Test("Unsupported host/canvas/context combinations expose no active geometry", arguments: [
    layoutTraits(width: 319), layoutTraits(width: 501, viewport: KeyboardSize(width: 600, height: 1000)),
    layoutTraits(height: 216, safeArea: KeyboardInsets()), layoutTraits(height: 226, safeArea: KeyboardInsets()),
    layoutTraits(height: 280), layoutTraits(height: 265), layoutTraits(viewport: KeyboardSize(width: 956, height: 440)),
    layoutTraits(viewport: KeyboardSize(width: 0, height: 0)),
    layoutTraits(viewport: KeyboardSize(width: 300, height: 1000)),
    layoutTraits(idiom: .pad, width: 440), layoutTraits(idiom: .other),
    layoutTraits(idiom: .pad, width: 1032, height: 340, viewport: KeyboardSize(width: 1032, height: 1376)),
    layoutTraits(idiom: .pad, width: 1101, height: 430, viewport: KeyboardSize(width: 1200, height: 1600)),
    layoutTraits(width: .nan), layoutTraits(height: .infinity),
    layoutTraits(safeArea: KeyboardInsets(left: -1)), layoutTraits(safeArea: KeyboardInsets(left: 200, right: 200)),
    layoutTraits(context: .number), layoutTraits(context: .email), layoutTraits(context: .other),
    layoutTraits(width: 450), layoutTraits(height: 1000),
    layoutTraits(viewport: KeyboardSize(width: .infinity, height: 1000))
])
func unsupportedBounds(_ traits: KeyboardTraits) {
    let layout = KeyboardLayout.make(traits: traits, frame: layoutFrame())
    #expect(layout.mode == .unsupported)
    #expect(layout.rows.isEmpty)
    #expect(layout.bottomActions.allSatisfy { $0.action == .globe || $0.action == .hideKeyboard })
    #expect(layout.candidateStrip.cells.isEmpty)
    #expect(layout.candidateStripFrame == .zero)
}
