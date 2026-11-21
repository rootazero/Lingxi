import LingxiIOSLayout
import LingxiIOSShared
import Testing

private func layerFrame(count: Int) -> IOSFrame {
    layoutFrame(candidates: (0..<count).map { index in
        IOSCandidate(text: "候选\(index)", keySpan: 2, kind: .word, source: .static, flags: 0,
            identity: .init(sessionID: 9, generation: 4, absoluteIndex: UInt32(index)))
    }, preedit: [.init(text: "ni", kind: .pending)], highlight: 0)
}

struct KeyboardLayerTests {
    @Test(arguments: IOSInputScheme.allCases, [KeyboardInputState.Language.chinese, .latin])
    func fullPhoneAlphabetPlacesEmojiBetweenNumbersAndSpace(_ scheme: IOSInputScheme,
                                                            _ language: KeyboardInputState.Language) {
        if scheme == .nineKey && language == .chinese { return }
        for width in [402.0, 440.0] {
            let layout = KeyboardLayout.make(traits: layoutTraits(width: width), frame: layoutFrame(),
                inputState: .init(language: language), scheme: scheme)
            let bottom = layout.rows.last ?? []
            let expected: [KeyboardKeyAction] = scheme == .nineKey
                ? [.numbers, .emoji, .switchToLatin, .space, .returnAction(.return)]
                : [.numbers, .emoji, .space, .returnAction(.return)]
            #expect(bottom.map(\.action) == expected)
            for key in bottom {
                #expect(key.visualFrame.width >= 43)
                #expect(key.accessibilityFrame == key.hitFrame)
            }
            #expect(bottom.contains { $0.action == .emoji && $0.accessibilityLabel == "表情" })
        }
    }

    @Test(arguments: [KeyboardInputState.Layer.numbers, .numbersMore, .symbols, .emoji, .emoticons])
    func phonePanelsExposeEmojiCategoryAndEmoticonNavigation(_ layer: KeyboardInputState.Layer) {
        let state = KeyboardInputState(layer: layer)
        let layout = KeyboardLayout.make(traits: layoutTraits(), frame: layerFrame(count: 2), inputState: state)
        if layer == .emoji || layer == .emoticons {
            for category in KeyboardPanelCatalog.EmojiCategory.allCases {
                #expect(layout.keys.contains { $0.action == .emojiCategory(Int16(category.rawValue)) })
            }
            let footer = layout.rows.last?.map(\.action) ?? []
            #expect(footer.first == .alphabet)
            #expect(footer.dropFirst().first == (layer == .emoji ? .emoticons : .emoji))
            #expect(footer.dropLast().contains { action in
                if case .emojiCategory = action { return true }
                return false
            })
            #expect(footer.last == .delete)
            #expect(layout.keys.contains { key in
                if case .literal(let value, _) = key.action { return value.unicodeScalars.count > 1 }
                return false
            })
        } else {
            #expect(layout.keys.contains { $0.action == .emoji })
        }
    }


    @Test func emojiPanelUsesNativeHeightAndFooterEntry() {
        let state = KeyboardInputState(layer: .emoji)
        let layout = KeyboardLayout.make(traits: layoutTraits(), frame: layerFrame(count: 2), inputState: state)
        #expect(KeyboardLayout.phoneContentHeight(canvasWidth: 402, inputState: state) == 314)
        #expect(layout.rows.count == 6)
        #expect(layout.rows.dropLast().dropLast().allSatisfy { $0.count == 9 })
        #expect(layout.rows.dropLast().last?.count == 9)
        #expect(layout.rows.last?.last?.action == .delete)
        #expect(layout.rows.last?.first?.action == .alphabet)
        #expect(layout.rows.last?.dropFirst().first?.action == .emoticons)
        #expect(layout.rows.last?.dropFirst(2).first?.action == .emojiCategory(Int16(KeyboardPanelCatalog.EmojiCategory.frequentlyUsed.rawValue)))
    }

    @Test func emoticonPanelUsesUnifiedFooterAndDenseGrid() {
        let state = KeyboardInputState(layer: .emoticons)
        let layout = KeyboardLayout.make(traits: layoutTraits(), frame: layerFrame(count: 2), inputState: state)
        #expect(layout.rows.dropLast().allSatisfy { $0.count == 6 })
        #expect(layout.rows.last?.map(\.action).dropFirst().first == .emoji)
        #expect(KeyboardPanelCatalog.search("T_T", layer: .emoticons).contains { $0.value == "T_T" })
    }

    @Test func emoticonCategoriesStayKaomojiAndExposeNetworkGroups() {
        let counts = KeyboardPanelCatalog.EmojiCategory.allCases.map { category in
            KeyboardPanelCatalog.items(for: .emoticons, category: category, pageSize: 400).count
        }
        #expect(counts == [31, 50, 44, 21, 42, 42, 36, 47, 32])
        #expect(KeyboardPanelCatalog.items(for: .emoticons, category: .animalsAndNature, pageSize: 400)
            .contains { $0.value == "(=^･ω･^=)" })
        #expect(KeyboardPanelCatalog.items(for: .emoticons, category: .foodAndDrink, pageSize: 400)
            .contains { $0.value == "(っ˘ڡ˘ς)" })
        #expect(KeyboardPanelCatalog.items(for: .emoticons, category: .flags, pageSize: 400)
            .contains { $0.value == "ヾ(・ω・)メ(・ω・)ノ" })
        #expect(KeyboardPanelCatalog.pageCount(for: .emoticons, category: .smileysAndPeople, pageSize: 30) == 2)
        #expect(KeyboardPanelCatalog.pageCount(for: .emoticons, category: .foodAndDrink, pageSize: 30) == 1)
    }
    @Test(arguments: [KeyboardInputState.Layer.numbersMore, .emoji, .emoticons])
    func everyPanelExposesNavigationAndRealContent(_ layer: KeyboardInputState.Layer) {
        let state = KeyboardInputState(layer: layer)
        let layout = KeyboardLayout.make(traits: layoutTraits(), frame: layerFrame(count: 2), inputState: state)
        #expect(!layout.rows.isEmpty)
        #expect(layout.keys.contains { $0.action == .alphabet })
        #expect(layout.keys.contains { if case .literal = $0.action { true } else { false } })
        if layer == .emoji || layer == .emoticons {
            if layer == .emoticons {
                #expect(layout.keys.contains { key in
                    if case .literal(let value, _) = key.action { return value == "^_^" }
                    return false
                })
            }
        }
    }

    @Test(arguments: [KeyboardInputState.Layer.numbers, .symbols])
    func phoneSymbolPagesUseNativeRowsAndFooter(_ layer: KeyboardInputState.Layer) {
        let state = KeyboardInputState(layer: layer)
        let layout = KeyboardLayout.make(traits: layoutTraits(), frame: layoutFrame(), inputState: state)
        let rows = layout.rows
        let keys = rows.flatMap { $0 }
        #expect(rows.map(\.count) == [10, 10, 8, 4])
        #expect(rows[3].map(\.action) == [.alphabet, .emoji, .space, .returnAction(.return)])
        #expect(rows[0].allSatisfy { if case .literal = $0.action { true } else { false } })
        #expect(rows[1].allSatisfy { if case .literal = $0.action { true } else { false } })
        #expect(rows[2].last?.action == .delete)
        #expect(rows[2].dropLast().contains { key in
            if case .literal = key.action { return true }
            return false
        })
        let pageAction: KeyboardKeyAction = layer == .numbers ? .symbols : .numbers
        #expect(rows[2].contains { $0.action == pageAction })
        #expect(!keys.contains { key in
            if case .width = key.action { return true }
            return false
        })
        for key in keys {
            #expect(layout.usableBounds.contains(key.hitFrame))
            #expect(key.hitFrame.contains(key.visualFrame))
            #expect(key.accessibilityFrame == key.hitFrame)
        }
    }

    @Test(arguments: [("@", "＠"), (".", "。"), ("\\", "、"), ("[", "【"), ("€", "€")])
    func fullwidthGlyphsAreOwnedByTheModel(_ sample: (String, String)) {
        let (ascii, full) = sample
        let state = KeyboardInputState(width: .full)
        #expect(state.literal(ascii, policy: .init()) == .literal(full, raw: false))
        #expect(state.literal(ascii, policy: .init(rawKeys: [ascii], asciiActive: true)) == .literal(full, raw: false))
        #expect(KeyboardInputState().literal(ascii, policy: .init(rawKeys: [ascii])) == .literal(ascii, raw: true))
    }

    @Test func capsDoesNotShiftDigitsButHeldShiftDoesAndOriginalSlotsAreExplicit() {
        let traits = layoutTraits(idiom: .pad, width: 1032, height: 403,
            viewport: .init(width: 1032, height: 1376), safeArea: .init(bottom: 20))
        let frame = layerFrame(count: 3)
        let caps = KeyboardLayout.make(traits: traits, frame: frame,
            inputState: .init(letterCase: .caps))
        #expect(caps.rows[0][1].action == .candidateSlot(0))
        #expect(caps.rows[0][4].isEnabled == false)
        #expect(caps.rows.flatMap { $0 }.contains { $0.action == .literal("Q", raw: true) })
        let held = KeyboardLayout.make(traits: traits, frame: frame,
            inputState: .init(shiftHeld: true))
        #expect(held.rows[0][2].action == .literal("＠", raw: false))
        #expect(held.rows[0][11].action == .literal("＿", raw: false))
        let latin = KeyboardLayout.make(traits: traits, frame: frame,
            inputState: .init(language: .latin, shiftHeld: true))
        #expect(latin.rows[0][2].action == .literal("@", raw: true))
    }

    @Test func nativeDisplayTargetsEnableTheirOwnDigitSlotWithoutAnL1Index() throws {
        let traits = layoutTraits(idiom: .pad, width: 1032, height: 403,
            viewport: .init(width: 1032, height: 1376), safeArea: .init(bottom: 20))
        let frame = layerFrame(count: 3)
        let items = frame.candidates.map(IOSCandidatePresentation.init) + [
            .init(text: "建议", target: .l2(tokenID: 88, generation: frame.generation), isAI: true)
        ]
        let layout = KeyboardLayout.make(traits: traits, frame: frame, candidateItems: items)
        #expect(layout.keys.first { $0.action == .candidateSlot(3) }?.isEnabled == true)
        #expect(layout.candidateStrip.cells.last?.candidate.absoluteIndex == nil)
        let promoted = [IOSCandidatePresentation(text: "建议", target: .promotion(stableID: 44,
            displayRevision: 7, generation: frame.generation), isAI: true)]
        let projectedFrame = IOSFrame(generation: frame.generation, sessionID: frame.sessionID, preedit: frame.preedit,
            candidates: frame.candidates, windowStart: 0, highlight: 0, commit: nil, hasMore: false,
            truncated: false, persistHint: 0, error: nil)
        let projection = KeyboardLayout.make(traits: traits, frame: projectedFrame, candidateItems: promoted)
        #expect(projection.candidateStrip.cells.first?.isHighlighted == true)
    }

    @Test func expandedPanelReallyWrapsAndHidesCoveredKeysWithoutLosingOrder() {
        let frame = layerFrame(count: 20)
        let layout = KeyboardLayout.make(traits: layoutTraits(), frame: frame, candidatesExpanded: true)
        #expect(layout.rows.count == 1)
        #expect(layout.candidateStrip.frame.height > 150)
        let cells = layout.candidateStrip.cells
        #expect(cells.map { $0.candidate.absoluteIndex } == Array(0..<20).map(UInt32.init))
        #expect(Set(cells.map { $0.visualFrame.y }).count > 1)
        for cell in cells {
            #expect(layout.candidateStrip.contentFrame.contains(cell.hitFrame))
            #expect(cell.hitFrame == cell.accessibilityFrame)
        }
        let scrolled = KeyboardLayout.make(traits: layoutTraits(), frame: frame,
            candidateScrollOffset: 10000, candidatesExpanded: true)
        #expect(scrolled.candidateStrip.scrollOffset > 0)
        #expect(scrolled.candidateStrip.cells.last!.hitFrame.height > 0)
    }

    @Test(arguments: [(440.0, 348.0, KeyboardTraits.Idiom.phone), (756, 340, .pad), (834, 340, .pad), (1032, 403, .pad)],
          [KeyboardInputState.Layer.alphabet, .numbers, .symbols])
    func everyLayerKeepsReachableLanguageAndValidNonoverlappingTargets(_ profile: (Double, Double, KeyboardTraits.Idiom),
                                                                     _ layer: KeyboardInputState.Layer) {
        let layout = KeyboardLayout.make(traits: layoutTraits(idiom: profile.2, width: profile.0, height: profile.1,
            viewport: .init(width: profile.0, height: 1400), safeArea: .init(bottom: profile.2 == .phone ? 34 : 20)),
            frame: layerFrame(count: 3), inputState: .init(layer: layer))
        let keys = layout.rows.flatMap { $0 } + layout.bottomActions
        let languageActions: [KeyboardKeyAction] = profile.2 == .phone ? [.space] : [.emoji, .alphabet, .switchToLatin]
        #expect(keys.contains { languageActions.contains($0.action) || (layer != .alphabet && $0.action == .alphabet) })
        for (index, key) in keys.enumerated() {
            #expect(layout.usableBounds.contains(key.hitFrame))
            #expect(key.hitFrame.contains(key.visualFrame))
            if case .input(let text) = key.action {
                #expect(text.utf8.count == 1 && text.utf8.allSatisfy { (97...122).contains($0) || $0 == 39 })
            }
            for other in keys.dropFirst(index + 1) {
                #expect(min(key.hitFrame.maxX, other.hitFrame.maxX) <= max(key.hitFrame.x, other.hitFrame.x) + 0.000001 ||
                    min(key.hitFrame.maxY, other.hitFrame.maxY) <= max(key.hitFrame.y, other.hitFrame.y) + 0.000001)
            }
        }
    }

    @Test func collapsingRevealsHighlightedCandidateWithoutChangingRustOrder() {
        let source = layerFrame(count: 20)
        let frame = layoutFrame(candidates: source.candidates, preedit: source.preedit, highlight: 18)
        let layout = KeyboardLayout.make(traits: layoutTraits(), frame: frame, revealHighlight: true)
        let highlighted = layout.candidateStrip.cells.first { $0.isHighlighted }!
        #expect(highlighted.candidate.absoluteIndex == 18)
        #expect(highlighted.visualFrame.width == 136)
        #expect(layout.candidateStrip.cells.map(\.candidate) == source.candidates.map(IOSCandidatePresentation.init))
        let returning = KeyboardLayout.make(traits: layoutTraits(), frame: source,
            candidateScrollOffset: 2000, revealHighlight: true)
        #expect(returning.candidateStrip.cells[0].visualFrame.width == 136)
    }

    @Test func unsupportedShapeKeepsOnlyWorkingSystemExits() {
        let layout = KeyboardLayout.make(traits: layoutTraits(
            viewport: .init(width: 956, height: 440)), frame: layoutFrame())
        #expect(layout.mode == .unsupported)
        #expect(layout.rows.isEmpty && layout.candidateStrip.cells.isEmpty)
        #expect(layout.bottomActions.map(\.action) == [.globe, .hideKeyboard])
        #expect(layout.bottomActions.allSatisfy { $0.isEnabled && layout.usableBounds.contains($0.hitFrame) })
    }
}
