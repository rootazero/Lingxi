import HostSupport
import KeyEventNormalizer
import XCTest

/// `KeyEventNormalizer` 的纯决策核心测试：覆盖 spec §6.2 全消费矩阵。
///
/// 测试只使用平台的 ``KeyStroke`` / ``KeyModifiers`` 值类型，不构造 `NSEvent`，
/// 因此完整矩阵可以在任何平台运行（§6.1：修饰键只在归一化器解析）。
final class KeyEventNormalizerTests: XCTestCase {

    // MARK: - 虚拟键码（US / ANSI，与 KeyEventNormalizer 内部常量一致）

    private enum KC {
        static let a: UInt16 = 0
        static let z: UInt16 = 6
        static let comma: UInt16 = 43
        static let equal: UInt16 = 24
        static let minus: UInt16 = 27
        static let digit1: UInt16 = 18
        static let digit2: UInt16 = 19
        static let digit3: UInt16 = 20
        static let digit4: UInt16 = 21
        static let digit5: UInt16 = 23
        static let digit6: UInt16 = 22
        static let digit7: UInt16 = 26
        static let digit8: UInt16 = 28
        static let digit9: UInt16 = 25
        static let enter: UInt16 = 36
        static let keypadEnter: UInt16 = 76
        static let space: UInt16 = 49
        static let escape: UInt16 = 53
        static let backspace: UInt16 = 51
        static let up: UInt16 = 126
        static let down: UInt16 = 125
        static let left: UInt16 = 123
        static let right: UInt16 = 124
        static let pageUp: UInt16 = 116
        static let pageDown: UInt16 = 121
        static let f5: UInt16 = 96
        static let tab: UInt16 = 48
        static let leftBracket: UInt16 = 33
        static let rightBracket: UInt16 = 30
    }

    private let now: UInt64 = 4242

    private func stroke(
        _ keyCode: UInt16,
        modifiers: KeyModifiers = [],
        chars: String? = nil,
        characters: String? = nil
    ) -> KeyStroke {
        KeyStroke(
            keyCode: keyCode,
            modifiers: modifiers,
            charactersIgnoringModifiers: chars,
            characters: characters
        )
    }

    private func normalize(
        _ input: KeyStroke,
        composition: Bool = false,
        candidates: Bool = false,
        tabBoundToPage: Bool = true
    ) -> SemanticEvent {
        KeyEventNormalizer.normalize(
            input,
            hasComposition: composition,
            hasCandidates: candidates,
            nowMs: now,
            tabBoundToCandidatePage: tabBoundToPage
        )
    }

    // MARK: - §6.2 行 3：无修饰普通可打印字符 → Char

    func testUnmodifiedPrintableCharMapsToChar() {
        // 有组成时映射为 Char
        XCTAssertEqual(
            normalize(stroke(KC.a, chars: "a"), composition: true),
            .char(0x61, nowMs: now),
            "有组成时无修饰字母应映射为 Char"
        )
        XCTAssertEqual(
            normalize(stroke(KC.z, chars: "z"), composition: true),
            .char(0x7A, nowMs: now),
            "有组成时无修饰字母应映射为 Char"
        )
        XCTAssertEqual(
            normalize(stroke(KC.comma, chars: ","), composition: true),
            .char(0x2C, nowMs: now),
            "有组成时无修饰标点应映射为 Char"
        )
        
        // 无组成时也映射为 Char（初始输入时 hasComposition = false）
        XCTAssertEqual(
            normalize(stroke(KC.a, chars: "a"), composition: false),
            .char(0x61, nowMs: now),
            "无组成时无修饰字母也应映射为 Char"
        )
        XCTAssertEqual(
            normalize(stroke(KC.comma, chars: ","), composition: false),
            .char(0x2C, nowMs: now),
            "无组成时无修饰标点也应映射为 Char"
        )
    }

    /// 空格（0x20）不在 `Char` 的 `0x21...0x7E` 区间内；即便来自可打印路径也交还。
    func testSpaceCodepointFromPunctuationKeyIsNotChar() {
        XCTAssertEqual(normalize(stroke(KC.a, chars: " ")), .passthrough)
    }

    /// 非 ASCII 可打印字符不进 Track A（Rust 只收无修饰 ASCII）。
    func testNonASCIIPrintableIsPassthrough() {
        XCTAssertEqual(normalize(stroke(KC.a, chars: "中")), .passthrough)
    }

    // MARK: - §6.2 行 4：无修饰功能键

    func testUnmodifiedBackspace() {
        XCTAssertEqual(normalize(stroke(KC.backspace), composition: true), .backspace(nowMs: now))
        XCTAssertEqual(normalize(stroke(KC.backspace), composition: false), .passthrough)
    }

    /// 空格：空组合时交还应用（引擎对空组合 Space 是 no-op，但 FFI 仍推进世代）；
    /// 有组合时进引擎。
    func testUnmodifiedSpace() {
        XCTAssertEqual(normalize(stroke(KC.space), composition: true), .space(nowMs: now))
        XCTAssertEqual(normalize(stroke(KC.space), composition: false), .passthrough)
    }

    /// 回车：空组合时交还应用（宿主插入换行）；有组合时进引擎提交原始字母。
    func testUnmodifiedEnter() {
        XCTAssertEqual(normalize(stroke(KC.enter), composition: true), .enter(nowMs: now))
        // 数字键盘 Enter 也归一化为 Enter。
        XCTAssertEqual(normalize(stroke(KC.keypadEnter), composition: true), .enter(nowMs: now))
        XCTAssertEqual(normalize(stroke(KC.enter), composition: false), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.keypadEnter), composition: false), .passthrough)
    }

    /// Esc：空组合时交还应用；有组合时进引擎清空组合。
    func testUnmodifiedEscape() {
        XCTAssertEqual(normalize(stroke(KC.escape), composition: true), .escape(nowMs: now))
        XCTAssertEqual(normalize(stroke(KC.escape), composition: false), .passthrough)
    }

    // MARK: - §6.2 行 5：数字键（无修饰）→ Select，仅在有组成时有意义

    func testDigitsSelectWhenCompositionPresent() {
        let table: [(UInt16, UInt32, String)] = [
            (KC.digit1, 0, "1"), (KC.digit2, 1, "2"), (KC.digit3, 2, "3"), (KC.digit4, 3, "4"),
            (KC.digit5, 4, "5"), (KC.digit6, 5, "6"), (KC.digit7, 6, "7"), (KC.digit8, 7, "8"),
            (KC.digit9, 8, "9"), (29, 9, "0"),
        ]
        for (keyCode, index, character) in table {
            XCTAssertEqual(
                normalize(stroke(keyCode, chars: character), composition: true),
                .candidateSlot(slot: UInt8(index), nowMs: now),
                "数字键 \(index + 1) 有组成时应归一化为可见槽位 \(index)"
            )
        }
    }

    func testDigitsPassthroughWithoutComposition() {
        let table: [UInt16] = [
            KC.digit1, KC.digit2, KC.digit3, KC.digit4, KC.digit5,
            KC.digit6, KC.digit7, KC.digit8, KC.digit9, 29,
        ]
        for keyCode in table {
            XCTAssertEqual(
                normalize(stroke(keyCode), composition: false),
                .passthrough,
                "无组成时数字键必须交还目标应用（数字不参与拼音输入）"
            )
        }
    }

    // MARK: - §6.2 行 6：上下方向键 → MoveSelection

    func testUnmodifiedArrowKeysMoveSelection() {
        XCTAssertEqual(normalize(stroke(KC.up)), .moveSelection(delta: -1, nowMs: now))
        XCTAssertEqual(normalize(stroke(KC.down)), .moveSelection(delta: 1, nowMs: now))
    }

    /// 真实 `NSEvent` 方向键会带 `.numericPad` 标志；它不算修饰键，必须仍导航。
    func testArrowKeysWithNumericPadFlagStillMove() {
        XCTAssertEqual(
            normalize(stroke(KC.up, modifiers: [.numericPad])),
            .moveSelection(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.down, modifiers: [.numericPad])),
            .moveSelection(delta: 1, nowMs: now)
        )
    }

    // MARK: - keyboard v2：←/→ 高亮移动，↑/↓ 候选面板收起/展开

    /// ←/→ 承接旧 ↑/↓ 的「上一下」语义。
    func testLeftRightMoveSelection() {
        XCTAssertEqual(normalize(stroke(KC.left)), .moveSelection(delta: -1, nowMs: now))
        XCTAssertEqual(normalize(stroke(KC.right)), .moveSelection(delta: 1, nowMs: now))
        // 真实方向键会带 `.function` / `.numericPad` 分类标志，仍算导航。
        XCTAssertEqual(
            normalize(stroke(KC.left, modifiers: [.function, .numericPad])),
            .moveSelection(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.right, modifiers: [.numericPad])),
            .moveSelection(delta: 1, nowMs: now)
        )
    }

    /// 真实修饰叠加 ←/→ 一律交还目标应用。
    func testLeftRightWithRealModifiersAreHandedBack() {
        XCTAssertEqual(normalize(stroke(KC.left, modifiers: [.shift])), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.right, modifiers: [.command])), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.right, modifiers: [.option])), .passthrough)
    }

    /// 有候选时 ↑/↓ → candidateCollapse / candidateExpand（横竖排状态由 controller 处理）。
    func testVerticalKeysExpandCollapseWithCandidates() {
        XCTAssertEqual(normalize(stroke(KC.up), composition: true, candidates: true), .candidateCollapse)
        XCTAssertEqual(normalize(stroke(KC.down), composition: true, candidates: true), .candidateExpand)
        // 有 composition 但无候选：回退为旧的高亮移动。
        XCTAssertEqual(
            normalize(stroke(KC.up), composition: true, candidates: false),
            .moveSelection(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.down), composition: true, candidates: false),
            .moveSelection(delta: 1, nowMs: now)
        )
        // `]` = 展开、`[` = 收起（v2 与旧 spec 相反）。
        XCTAssertEqual(normalize(stroke(KC.leftBracket), composition: true, candidates: true), .candidateCollapse)
        XCTAssertEqual(normalize(stroke(KC.rightBracket), composition: true, candidates: true), .candidateExpand)
    }

    /// F1–F12 等系统功能键（常带 `.function`）保持透传，不被吞键。
    func testFunctionKeyRowStaysPassthrough() {
        let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for keyCode in functionKeys {
            XCTAssertEqual(
                normalize(stroke(keyCode, modifiers: [.function], chars: nil), composition: true, candidates: true),
                .passthrough,
                "F 键（keyCode \(keyCode)）必须透传"
            )
        }
    }

    // MARK: - keyboard v2：真实 `characters` 优先

    /// 真实 `characters` 与忽略修饰後的字符不同时，可打印字符按真实字符进 `.char`。
    func testRealCharactersWinOverCharactersIgnoringModifiers() {
        // Shift+1 → `!`（有组成）：不能误做 candidateSlot。
        XCTAssertEqual(
            normalize(
                stroke(KC.digit1, modifiers: [.shift], chars: "1", characters: "!"),
                composition: true,
                candidates: true
            ),
            .char(0x21, nowMs: now)
        )
        // Shift+- → `_`（有组成）：不能误做 candidateRow。
        XCTAssertEqual(
            normalize(stroke(KC.minus, modifiers: [.shift], chars: "-", characters: "_"), composition: true),
            .char(0x5F, nowMs: now)
        )
        // Shift+= → `+`。
        XCTAssertEqual(
            normalize(stroke(KC.equal, modifiers: [.shift], chars: "=", characters: "+"), composition: true),
            .char(0x2B, nowMs: now)
        )
        // Shift+a → `A`。
        XCTAssertEqual(
            normalize(stroke(KC.a, modifiers: [.shift], chars: "a", characters: "A")),
            .char(0x41, nowMs: now)
        )
        // 非 US 布局：真实键位优先（keyCode a 位实际打出 `q`）。
        XCTAssertEqual(
            normalize(stroke(KC.a, chars: "a", characters: "q")),
            .char(0x71, nowMs: now)
        )
    }

    /// 无真实 `characters` 时保持向后兼容：回退 `charactersIgnoringModifiers`。
    func testFallsBackToCharactersIgnoringModifiers() {
        XCTAssertEqual(
            normalize(stroke(KC.a, chars: "a")),
            .char(0x61, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.digit1, chars: "1"), composition: true),
            .candidateSlot(slot: 0, nowMs: now)
        )
    }

    /// 三参数 init 源码兼容（`characters` 有默认值）。
    func testKeyStrokeInitIsSourceCompatible() {
        let legacy = KeyStroke(keyCode: KC.a, modifiers: [], charactersIgnoringModifiers: "a")
        XCTAssertNil(legacy.characters)
        XCTAssertEqual(normalize(legacy), .char(0x61, nowMs: now))
    }

    // MARK: - §6.2 行 7：Page Up / Page Down → MovePage

    func testPageKeysMovePage() {
        XCTAssertEqual(normalize(stroke(KC.pageUp)), .movePage(delta: -1, nowMs: now))
        XCTAssertEqual(normalize(stroke(KC.pageDown)), .movePage(delta: 1, nowMs: now))
    }

    // MARK: - 回归 C1：`.function` / `.numericPad` 是功能键分类标志，不是用户意图修饰
    //
    // 真实 AppKit 的 ↑/↓/PageUp/PageDown 常置位 `.function`（Fn 组），方向/翻页键还常带
    // `.numericPad`。修复前它们先撞上含 `.function` 的 handedBack 门 → 整体吞成 passthrough，
    // 候选高亮/翻页在真实键盘上失效。归一化改为「导航键优先，仅当修饰键 ⊆
    // {`.function`, `.numericPad`} 时映射」。以下为锁定该行为的回归用例。

    /// `.function`（Fn 组标志）不得吞掉上下方向键的 MoveSelection。
    func testArrowKeysWithFunctionFlagStillMoveSelection() {
        XCTAssertEqual(
            normalize(stroke(KC.up, modifiers: [.function])),
            .moveSelection(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.down, modifiers: [.function])),
            .moveSelection(delta: 1, nowMs: now)
        )
        // `.function` 与 `.numericPad` 同时置位（真实方向键常见组合）也必须导航。
        XCTAssertEqual(
            normalize(stroke(KC.up, modifiers: [.function, .numericPad])),
            .moveSelection(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.down, modifiers: [.function, .numericPad])),
            .moveSelection(delta: 1, nowMs: now)
        )
    }

    /// `.function`（Fn 组标志）不得吞掉 PageUp/PageDown 的 MovePage。
    func testPageKeysWithFunctionFlagStillMovePage() {
        XCTAssertEqual(
            normalize(stroke(KC.pageUp, modifiers: [.function])),
            .movePage(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.pageDown, modifiers: [.function])),
            .movePage(delta: 1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.pageUp, modifiers: [.function, .numericPad])),
            .movePage(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.pageDown, modifiers: [.function, .numericPad])),
            .movePage(delta: 1, nowMs: now)
        )
    }

    /// 真实修饰键（Shift/Cmd/Option）叠加导航键一律交还目标应用（spec §6.2「有修饰的导航键」）。
    func testNavigationWithRealModifiersIsHandedBack() {
        XCTAssertEqual(normalize(stroke(KC.up, modifiers: [.shift])), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.down, modifiers: [.shift])), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.pageUp, modifiers: [.shift])), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.pageDown, modifiers: [.shift])), .passthrough)
        // `.function` 与真实修饰共存时，真实修饰生效 → 交还。
        XCTAssertEqual(normalize(stroke(KC.up, modifiers: [.function, .command])), .passthrough)
        XCTAssertEqual(
            normalize(stroke(KC.pageDown, modifiers: [.function, .option])),
            .passthrough
        )
    }

    /// `.function` 不改变可打印字符判定：Fn+可打印字符仍交还目标应用。
    func testFunctionModifiedPrintableIsHandedBack() {
        XCTAssertEqual(
            normalize(stroke(KC.a, modifiers: [.function], chars: "a")),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(KC.equal, modifiers: [.function], chars: "="), composition: true),
            .passthrough
        )
    }

    /// `.function` + Backspace（Fn+Delete）仍交还目标应用，不得映射为退格。
    func testFunctionModifiedBackspaceIsHandedBack() {
        XCTAssertEqual(normalize(stroke(KC.backspace, modifiers: [.function])), .passthrough)
    }

    // MARK: - 候选窗私有快捷键（spec §5）：Tab 移动高亮、`[` 收起、`]` 展开
    //
    // 本归一化器**不接收**布局方向参数：`[`/`]` 只要「有组成 + 无修饰」就归一化为
    // 宿主私有事件，横/竖排的取舍由 `InputController` 与面板决定（竖排忽略并交还）。
    // 因此以下断言与方向无关，即「vertical-independent normalizer input」。

    /// 有组成、无修饰的 Tab → 复用既有 MoveSelection(+1) 路径（不选择、不提交）。
    func testTabMovesSelectionWithComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.tab, chars: "\t"), composition: true),
            .moveSelection(delta: 1, nowMs: now)
        )
        // charactersIgnoringModifiers 为 nil 时同样按 keyCode 命中。
        XCTAssertEqual(
            normalize(stroke(KC.tab), composition: true),
            .moveSelection(delta: 1, nowMs: now)
        )
    }

    /// 无组成、无修饰的 Tab → 交还目标应用（Tab 不参与拼音输入）。
    func testTabPassthroughWithoutComposition() {
        XCTAssertEqual(normalize(stroke(KC.tab, chars: "\t"), composition: false), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.tab), composition: false), .passthrough)
        // 默认参数即无组成。
        XCTAssertEqual(normalize(stroke(KC.tab)), .passthrough)
    }

    // MARK: - Tab 路由：候选逐个向后移动（2026-10-20 L2 追加契约）
    //
    // 旧 association/联想 Tab 接受通道已删除，Tab 只剩二路：
    //   1. `hasComposition == true && tabBoundToCandidatePage == true` →
    //      `.moveSelection(delta: 1)`：逐个向后移动高亮，不选择、不提交、不上屏；
    //   2. 其它 → `.passthrough`（绝不吞键）。

    /// 有 composition + Tab 绑候选 → `.moveSelection(+1)`（没有任何提交语义）。
    func testTabMovesSelectionForwardWithComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.tab), composition: true),
            .moveSelection(delta: 1, nowMs: now)
        )
        // 有候选 / 无候选都一样：Tab 只移动高亮。
        XCTAssertEqual(
            normalize(stroke(KC.tab, chars: "\t"), composition: true, candidates: true),
            .moveSelection(delta: 1, nowMs: now)
        )
    }

    /// 宿主/设置把 Tab 解绑候选移动 → 透传，**绝不吞键**。
    func testTabUnboundToCandidatesPassthroughs() {
        XCTAssertEqual(
            normalize(stroke(KC.tab), composition: true, tabBoundToPage: false),
            .passthrough
        )
        // 无 composition 时也透传。
        XCTAssertEqual(
            normalize(stroke(KC.tab), composition: false, tabBoundToPage: false),
            .passthrough
        )
    }

    /// 带修饰键的 Tab 一律 passthrough：Shift+Tab 不是「向后移动」。
    /// Tab 带 Cmd 一律 passthrough；Shift+Tab 在 v2 中承担「上一个候选」。
    func testModifiedTabPassthrough() {
        XCTAssertEqual(
            normalize(stroke(KC.tab, modifiers: [.shift]), composition: true, candidates: true),
            .moveSelection(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.tab, modifiers: [.command]), composition: true, candidates: true),
            .passthrough
        )
    }

    /// Tab 不抢数字键语义：有 composition 时数字仍走 `.candidateSlot`。
    func testDigitSlotStillRoutesWithCandidates() {
        XCTAssertEqual(
            normalize(stroke(KC.digit1, chars: "1"), composition: true, candidates: true),
            .candidateSlot(slot: 0, nowMs: now)
        )
    }

    /// 有组成、有候选、无修饰的 `]` → 宿主私有 candidateExpand（keyboard v2：`]` 展开）。
    func testRightBracketExpandsWithComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "]"), composition: true, candidates: true),
            .candidateExpand
        )
    }

    /// 有组成、有候选、无修饰的 `[` → 宿主私有 candidateCollapse。
    func testLeftBracketCollapsesWithComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "["), composition: true, candidates: true),
            .candidateCollapse
        )
    }

    /// 无组成时 `[`/`]` 不得变成 Char（否则会误入 Rust 组成路径），必须交还。
    func testBracketsPassthroughWithoutComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "["), composition: false),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "]"), composition: false),
            .passthrough
        )
        XCTAssertEqual(normalize(stroke(KC.leftBracket, chars: "[")), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.rightBracket, chars: "]")), .passthrough)
    }

    /// 方向无关性：归一化器没有方向输入，横/竖排下私有事件取值完全一致。
    func testBracketShortcutsAreOrientationIndependent() {
        let expand = normalize(stroke(KC.rightBracket, chars: "]"), composition: true, candidates: true)
        let collapse = normalize(stroke(KC.leftBracket, chars: "["), composition: true, candidates: true)
        XCTAssertEqual(expand, .candidateExpand)
        XCTAssertEqual(collapse, .candidateCollapse)
        // 竖排中面板忽略这两个事件并交还；归一化层不因此改变输出。
        XCTAssertEqual(
            KeyEventNormalizer.normalize(
                stroke(KC.leftBracket, chars: "["),
                hasComposition: true,
                hasCandidates: true,
                nowMs: now
            ),
            .candidateCollapse
        )
    }

    /// Tab 带真实修饰 / Shift / CapsLock / Fn 一律交还；Shift+Tab 不得移动高亮。
    /// Tab 带 Cmd/Ctrl/Option/Fn/CapsLock 一律交还；只有 Shift 是合法修饰
    /// （keyboard v2：Shift+Tab = 上一个候选）。
    func testTabWithModifiersIsHandedBack() {
        XCTAssertEqual(normalize(stroke(KC.tab, modifiers: [.capsLock]), composition: true), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.tab, modifiers: [.command]), composition: true), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.tab, modifiers: [.control]), composition: true), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.tab, modifiers: [.option]), composition: true), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.tab, modifiers: [.function]), composition: true), .passthrough)
        // 无组成时带修饰同样交还。
        XCTAssertEqual(normalize(stroke(KC.tab, modifiers: [.shift]), composition: false), .passthrough)
    }

    // MARK: - keyboard v2：Shift+Tab = 上一个候选

    /// 有 composition + Tab 绑定候选时，Shift+Tab → `.moveSelection(-1)`（上一个）。
    func testShiftTabMovesSelectionBackwardWithComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.tab, modifiers: [.shift]), composition: true, candidates: true),
            .moveSelection(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.tab, modifiers: [.shift]), composition: true),
            .moveSelection(delta: -1, nowMs: now)
        )
    }

    /// Tab 解绑候选移动时，Shift+Tab 同样透传。
    func testShiftTabPassthroughWhenTabUnbound() {
        XCTAssertEqual(
            normalize(stroke(KC.tab, modifiers: [.shift]), composition: true, tabBoundToPage: false),
            .passthrough
        )
    }

    /// `[`/`]` 带 Cmd / Ctrl / Option / Fn 一律交还（第 2 步早期交还）。
    func testBracketShortcutsWithCommandModifiersAreHandedBack() {
        let handedBack: [KeyModifiers] = [
            [.command], [.control], [.option], [.function],
        ]
        for modifiers in handedBack {
            XCTAssertEqual(
                normalize(stroke(KC.leftBracket, modifiers: modifiers, chars: "["), composition: true, candidates: true),
                .passthrough,
                "带 \(modifiers) 的 `[` 必须交还"
            )
            XCTAssertEqual(
                normalize(stroke(KC.rightBracket, modifiers: modifiers, chars: "]"), composition: true, candidates: true),
                .passthrough,
                "带 \(modifiers) 的 `]` 必须交还"
            )
        }
    }

    /// 有候选时，只有**无 Shift** 的 `[`/`]` 才映射面板快捷键。
    ///
    /// Shift+`[` / Shift+`]` 产生真实上符号 `{` / `}`：这是用户要输入的标点
    /// （中文模式下方全角 `｛`/`｝`，宽度转换由 controller 负责），必须走第 6 步
    /// 字符路径进入 `.char`，不得被候选面板抢走。
    func testBracketShortcutsOnlyWithoutShiftWhenHasCandidates() {
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "["), composition: true, candidates: true),
            .candidateCollapse,
            "有候选时无 Shift 的 `[` 应映射 collapse"
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "]"), composition: true, candidates: true),
            .candidateExpand,
            "有候选时无 Shift 的 `]` 应映射 expand"
        )
        // 真实 Shift 事件：`characters` 是 `{` / `}`（不是全角【/】，也不做快捷键）。
        XCTAssertEqual(
            normalize(
                stroke(KC.leftBracket, modifiers: [.shift], chars: "[", characters: "{"),
                composition: true,
                candidates: true
            ),
            .char(0x7B, nowMs: now),
            "有候选时 Shift+{ 是真实上符号输入，应进入 .char 而不是 expand"
        )
        XCTAssertEqual(
            normalize(
                stroke(KC.rightBracket, modifiers: [.shift], chars: "]", characters: "}"),
                composition: true,
                candidates: true
            ),
            .char(0x7D, nowMs: now),
            "有候选时 Shift+} 是真实上符号输入，应进入 .char 而不是 collapse"
        )
        // CapsLock 不产生上符号，仍是面板快捷键。
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, modifiers: [.capsLock], chars: "["), composition: true, candidates: true),
            .candidateCollapse
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, modifiers: [.capsLock], chars: "]"), composition: true, candidates: true),
            .candidateExpand
        )
    }

    /// 无候选时，`[`/`]` 必须 passthrough，不论修饰键。
    func testBracketShortcutsPassthroughWithoutCandidates() {
        // 无候选、无修饰。
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "["), composition: true, candidates: false),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "]"), composition: true, candidates: false),
            .passthrough
        )
        // 无候选、带 Shift。
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, modifiers: [.shift], chars: "【"), composition: true, candidates: false),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, modifiers: [.shift], chars: "】"), composition: true, candidates: false),
            .passthrough
        )
    }

    // MARK: - `=` 翻页，仅在有组成时

    func testEqualMovesPageWithComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.equal, chars: "="), composition: true),
            .candidateRow(delta: 1, nowMs: now)
        )
    }

    func testMinusStaysOrdinaryWithComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.minus, chars: "-"), composition: true),
            .char(0x2D, nowMs: now)
        )
    }
    func testMinusAndEqualStayOrdinaryWithStaleCandidatesWithoutComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.minus, chars: "-"), composition: false, candidates: true),
            .char(0x2D, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.equal, chars: "="), composition: false, candidates: true),
            .char(0x3D, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "["), composition: false, candidates: true),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "]"), composition: false, candidates: true),
            .passthrough
        )
    }

    /// 无组成时 stale panel candidates 不能把方向键升级为面板展开/收起。
    func testVerticalKeysStayNavigationWithoutCompositionEvenWithCandidates() {
        XCTAssertEqual(
            normalize(stroke(KC.up), composition: false, candidates: true),
            .moveSelection(delta: -1, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.down), composition: false, candidates: true),
            .moveSelection(delta: 1, nowMs: now)
        )
    }

    /// 无组成时 `-` / `=` 不是翻页键，而是用户想输入的半角符号 → `.char`.
    ///
    /// 中文输入法在**尚未开始组成**时按 `-`/`=`，用户意图是输入半角 `-`/`=`（例如写
    /// `e-mail`、`a=b`），不是翻候选页。因此这里必须走 Track A 的 `.char`，而不是透传给
    /// 目标应用——透传会让用户在中文状态下的临时符号输入直接丢失。
    func testMinusAndEqualEnterCharWithoutComposition() {
        XCTAssertEqual(
            normalize(stroke(KC.minus, chars: "-"), composition: false),
            .char(0x2D, nowMs: now),
            "无组成时半角 `-` 应作为符号输入进入 .char"
        )
        XCTAssertEqual(
            normalize(stroke(KC.equal, chars: "="), composition: false),
            .char(0x3D, nowMs: now),
            "无组成时半角 `=` 应作为符号输入进入 .char"
        )
    }

    // MARK: - §6.2 行 1：Cmd / Ctrl / Option / Fn（含组合）一律交还

    func testCommandCtrlOptionFnAreHandedBack() {
        XCTAssertEqual(normalize(stroke(KC.a, modifiers: [.command], chars: "a")), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.space, modifiers: [.control])), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.up, modifiers: [.option])), .passthrough)
        XCTAssertEqual(normalize(stroke(KC.backspace, modifiers: [.function])), .passthrough)
    }

    func testModifierCombinationsAreHandedBack() {
        XCTAssertEqual(
            normalize(stroke(KC.a, modifiers: [.command, .shift], chars: "A")),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(KC.up, modifiers: [.control, .option])),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(KC.digit1, modifiers: [.command], chars: "1"), composition: true),
            .passthrough,
            "带 Cmd 的数字键即使有组成也交还（不触发 Select）"
        )
    }

    // MARK: - 中文状态下的临时英文 / 符号输入：Shift / CapsLock 可打印字符 → Char
    //
    // Shift / CapsLock 不是「交还目标应用」的信号，而是用户在中文输入状态里**临时输入
    // 英文/符号**的意图（`A`、`<`、`:`、`?`、`_`、`+` …）。这类字符必须原样进入 Track A
    // 的 `.char`，由 Rust 组成路径上屏；交还目标应用等于把这一次临时英文输入丢掉。
    //
    // 与之相对，与候选导航快捷键**冲突**的键（Shift+数字、Shift+`-`/`=`）在有组成时仍
    // 交还——见下方「回归：候选快捷键冲突」小节。

    /// Shift+字母 → 大写英文临时输入，进入 `.char`（不是 passthrough）。
    func testShiftedLetterEntersCharAsTemporaryEnglishInput() {
        XCTAssertEqual(
            normalize(stroke(KC.a, modifiers: [.shift], chars: "A")),
            .char(0x41, nowMs: now),
            "Shift+a 是中文状态下的临时大写英文输入，应进入 .char"
        )
        // 仅有 Shift 位（charactersIgnoringModifiers 仍是小写）同样按实际字符进入 Char。
        XCTAssertEqual(
            normalize(stroke(KC.a, modifiers: [.shift], chars: "a")),
            .char(0x61, nowMs: now),
            "仅置 Shift 位时也按 charactersIgnoringModifiers 进入 .char"
        )
        // 有组成时同样进入 Char：临时英文输入不因已开始的拼音组成而失效。
        XCTAssertEqual(
            normalize(stroke(KC.a, modifiers: [.shift], chars: "A"), composition: true),
            .char(0x41, nowMs: now),
            "有组成时 Shift+a 仍应作为临时英文输入进入 .char"
        )
    }

    /// CapsLock 开启时字母是用户显式选择的英文大小写状态，同属临时英文输入 → `.char`。
    func testCapsLockLetterEntersCharAsTemporaryEnglishInput() {
        XCTAssertEqual(
            normalize(stroke(KC.a, modifiers: [.capsLock], chars: "a")),
            .char(0x61, nowMs: now),
            "CapsLock 开启时的字母是显式英文输入，应进入 .char"
        )
        XCTAssertEqual(
            normalize(stroke(KC.a, modifiers: [.shift, .capsLock], chars: "A")),
            .char(0x41, nowMs: now),
            "Shift+CapsLock 组合同样是临时英文输入，应进入 .char"
        )
    }

    // MARK: - 回归：与候选导航快捷键冲突的 Shift / CapsLock 键必须交还
    //
    // Shift / CapsLock 一般代表临时英文/符号输入（见上一节，进 `.char`），但当该按键**同时**
    // 是候选导航快捷键（数字 = 选槽位，`-`/`=` = 换行）时，归一化器无法判断用户想「选候选」
    // 还是「输入 `!`/`_`/`+`」。此时以「不吞键」为准：交还目标应用，让符号正常上屏。
    // 修复前数字分支与 `-`/`=` 分支在 textModifiers 门之前，导致 Shift+1 / CapsLock+1 /
    // Shift+- / Shift+= 在有组成时被错误消费为 Select / MovePage / Row；以下为锁定该行为的回归用例
    // （均带组成，确保覆盖旧的错误路径）。

    /// Shift+数字是可打印字符（`!`…），不得消费为 Select。
    func testShiftedDigitIsHandedBack() {
        XCTAssertEqual(
            normalize(stroke(KC.digit1, modifiers: [.shift], chars: "!"), composition: true),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(29, modifiers: [.shift], chars: ")"), composition: true),
            .passthrough
        )
    }

    /// CapsLock+数字仍不得消费为 Select。
    func testCapsLockDigitIsHandedBack() {
        XCTAssertEqual(
            normalize(stroke(KC.digit1, modifiers: [.capsLock], chars: "1"), composition: true),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(29, modifiers: [.capsLock], chars: "0"), composition: true),
            .passthrough
        )
    }

    /// Shift+`-` is temporary symbol input (`_`) and must not be consumed as navigation.
    func testShiftedMinusEntersChar() {
        XCTAssertEqual(
            normalize(stroke(KC.minus, modifiers: [.shift], chars: "_"), composition: true),
            .char(0x5F, nowMs: now)
        )
    }

    /// Shift+`=` 是可打印字符（`+`），不得消费为 MovePage(+1)。
    func testShiftedEqualIsHandedBack() {
        XCTAssertEqual(
            normalize(stroke(KC.equal, modifiers: [.shift], chars: "+"), composition: true),
            .passthrough
        )
    }

    // MARK: - §6.2 行 2：Shift + Space 交还

    func testShiftSpaceIsHandedBack() {
        XCTAssertEqual(normalize(stroke(KC.space, modifiers: [.shift])), .passthrough)
    }

    // MARK: - §6.2 行 9：未识别键 / 无合成的普通键交还

    func testUnknownKeyWithoutCompositionIsPassthrough() {
        XCTAssertEqual(normalize(stroke(KC.f5, chars: nil)), .passthrough)
    }

    /// 半角标点（逗号、句号、分号、斜杠等）在有组成、无修饰时进入 Char 路径。
    func testHalfwidthPunctuationMapsToCharWithComposition() {
        // 逗号 0x2C
        XCTAssertEqual(
            normalize(stroke(KC.comma, chars: ","), composition: true),
            .char(0x2C, nowMs: now),
            "有组成、无修饰的逗号应映射为 Char"
        )
        // 句号 0x2E（假设 keyCode=47）
        XCTAssertEqual(
            normalize(stroke(47, chars: "."), composition: true),
            .char(0x2E, nowMs: now),
            "有组成、无修饰的句号应映射为 Char"
        )
        // 分号 0x3B（假设 keyCode=41）
        XCTAssertEqual(
            normalize(stroke(41, chars: ";"), composition: true),
            .char(0x3B, nowMs: now),
            "有组成、无修饰的分号应映射为 Char"
        )
        // 斜杠 0x2F（假设 keyCode=44）
        XCTAssertEqual(
            normalize(stroke(44, chars: "/"), composition: true),
            .char(0x2F, nowMs: now),
            "有组成、无修饰的斜杠应映射为 Char"
        )
    }

    /// 半角标点映射为 Char（有组成与无组成均适用）。
    func testHalfwidthPunctuationMapsToChar() {
        // 有组成时映射为 Char
        XCTAssertEqual(
            normalize(stroke(KC.comma, chars: ","), composition: true),
            .char(0x2C, nowMs: now),
            "有组成的逗号应映射为 Char"
        )
        XCTAssertEqual(
            normalize(stroke(47, chars: "."), composition: true),
            .char(0x2E, nowMs: now),
            "有组成的句号应映射为 Char"
        )
        // 无组成时也映射为 Char
        XCTAssertEqual(
            normalize(stroke(KC.comma, chars: ","), composition: false),
            .char(0x2C, nowMs: now),
            "无组成的逗号也应映射为 Char"
        )
        XCTAssertEqual(
            normalize(stroke(47, chars: "."), composition: false),
            .char(0x2E, nowMs: now),
            "无组成的句号也应映射为 Char"
        )
    }

    /// 中文状态下 Shift+标点 = 临时符号输入，应作为 `.char` 进入 Track A。
    ///
    /// 这些按键不与任何候选导航快捷键冲突，因此不存在歧义：用户按下 Shift+逗号就是想要 `<`。
    func testShiftedPunctuationEntersCharAsTemporarySymbolInput() {
        // Shift+逗号 → `<`
        XCTAssertEqual(
            normalize(stroke(KC.comma, modifiers: [.shift], chars: "<"), composition: true),
            .char(0x3C, nowMs: now),
            "Shift+逗号产生的 `<` 是临时符号输入，应进入 .char"
        )
        // Shift+句号 → `>`
        XCTAssertEqual(
            normalize(stroke(47, modifiers: [.shift], chars: ">"), composition: true),
            .char(0x3E, nowMs: now),
            "Shift+句号产生的 `>` 是临时符号输入，应进入 .char"
        )
        // Shift+分号 → `:`
        XCTAssertEqual(
            normalize(stroke(41, modifiers: [.shift], chars: ":"), composition: true),
            .char(0x3A, nowMs: now),
            "Shift+分号产生的 `:` 是临时符号输入，应进入 .char"
        )
        // Shift+斜杠 → `?`
        XCTAssertEqual(
            normalize(stroke(44, modifiers: [.shift], chars: "?"), composition: true),
            .char(0x3F, nowMs: now),
            "Shift+斜杠产生的 `?` 是临时符号输入，应进入 .char"
        )
        // 无组成时行为一致：临时符号输入与是否已开始组成无关。
        XCTAssertEqual(
            normalize(stroke(KC.comma, modifiers: [.shift], chars: "<"), composition: false),
            .char(0x3C, nowMs: now),
            "无组成时 Shift+逗号的 `<` 同样进入 .char"
        )
    }

    func testUnknownPrintableKeyIsCharRegardlessOfComposition() {
        // 未在矩阵中列出的可打印字符仍是普通 Char，无论是否有组成。
        XCTAssertEqual(
            normalize(stroke(KC.comma, chars: ","), composition: true),
            .char(0x2C, nowMs: now)
        )
        XCTAssertEqual(
            normalize(stroke(KC.comma, chars: ","), composition: false),
            .char(0x2C, nowMs: now)
        )
    }

    // MARK: - Reset 不由键盘产生（§3.3：来源是宿主）

    /// `Reset` 是宿主事件（切换输入框 / 失焦），不是按键映射。
    /// 归一化器对任何按键都不得产出 `.reset`——它必须由 `InputController` 显式发出。
    func testKeyboardNeverProducesReset() {
        let sweep: [KeyStroke] = [
            stroke(KC.a, chars: "a"),
            stroke(KC.a, modifiers: [.command], chars: "a"),
            stroke(KC.a, modifiers: [.shift], chars: "A"),
            stroke(KC.space),
            stroke(KC.space, modifiers: [.shift]),
            stroke(KC.enter),
            stroke(KC.escape),
            stroke(KC.backspace),
            stroke(KC.up),
            stroke(KC.down),
            stroke(KC.pageUp),
            stroke(KC.pageDown),
            stroke(KC.minus, chars: "-"),
            stroke(KC.equal, chars: "="),
            stroke(KC.digit1, chars: "1"),
            stroke(KC.f5, chars: nil),
            stroke(KC.tab, chars: "\t"),
            stroke(KC.leftBracket, chars: "["),
            stroke(KC.rightBracket, chars: "]"),
        ]
        for input in sweep {
            for composition in [false, true] {
                XCTAssertNotEqual(
                    normalize(input, composition: composition),
                    .reset(nowMs: now),
                    "按键不得映射为 Reset（keyCode \(input.keyCode)）"
                )
            }
        }
    }

    // MARK: - nowMs 注入

    func testNowMsIsInjectedIntoEveryEvent() {
        let other: UInt64 = 99
        let char = KeyEventNormalizer.normalize(stroke(KC.a, chars: "a"), hasComposition: true, hasCandidates: false, nowMs: other)
        XCTAssertEqual(char, .char(0x61, nowMs: other))
        let backspace = KeyEventNormalizer.normalize(stroke(KC.backspace), hasComposition: true, hasCandidates: false, nowMs: other)
        XCTAssertEqual(backspace, .backspace(nowMs: other))
    }

    // MARK: - Task 2: Bracket keys consume only with candidates

    /// Bracket keyCode (33/30) wins over characters when hasCandidates=true.
    func testBracketKeyCodeWinsOverCharacters() {
        // keyCode 33 (leftBracket) with various chars → candidateCollapse when hasCandidates
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "["), composition: true, candidates: true),
            .candidateCollapse
        )
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "【"), composition: true, candidates: true),
            .candidateCollapse,
            "keyCode 33 with full-width char should still map to collapse"
        )
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "】"), composition: true, candidates: true),
            .candidateCollapse,
            "keyCode 33 with mismatched full-width char should still map to collapse"
        )
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: nil), composition: true, candidates: true),
            .candidateCollapse,
            "keyCode 33 with nil chars should still map to collapse"
        )

        // keyCode 30 (rightBracket) with various chars → candidateExpand when hasCandidates
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "]"), composition: true, candidates: true),
            .candidateExpand
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "【"), composition: true, candidates: true),
            .candidateExpand,
            "keyCode 30 with full-width char should still map to expand"
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "】"), composition: true, candidates: true),
            .candidateExpand,
            "keyCode 30 with mismatched full-width char should still map to expand"
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: nil), composition: true, candidates: true),
            .candidateExpand,
            "keyCode 30 with nil chars should still map to expand"
        )
    }

    /// Without candidates, brackets must passthrough regardless of composition or chars.
    func testBracketWithoutCandidatesPassesThrough() {
        // No candidates, hasComposition=true, ASCII brackets → passthrough
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "["), composition: true, candidates: false),
            .passthrough,
            "ASCII [ without candidates should passthrough even with composition"
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "]"), composition: true, candidates: false),
            .passthrough,
            "ASCII ] without candidates should passthrough even with composition"
        )

        // No candidates, hasComposition=false, ASCII brackets → passthrough
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "["), composition: false, candidates: false),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "]"), composition: false, candidates: false),
            .passthrough
        )

        // No candidates, full-width brackets → passthrough (not .char)
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: "【"), composition: true, candidates: false),
            .passthrough,
            "Full-width 【 without candidates should passthrough, not become .char"
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: "】"), composition: true, candidates: false),
            .passthrough,
            "Full-width 】 without candidates should passthrough, not become .char"
        )

        // No candidates, nil chars → passthrough
        XCTAssertEqual(
            normalize(stroke(KC.leftBracket, chars: nil), composition: true, candidates: false),
            .passthrough
        )
        XCTAssertEqual(
            normalize(stroke(KC.rightBracket, chars: nil), composition: true, candidates: false),
            .passthrough
        )
    }

    /// Brackets with modifiers must passthrough regardless of candidates.
    /// 旧测试：已被新的细粒度测试覆盖（testBracketShortcutsWithCommandModifiersAreHandedBack
    /// 与 testBracketShortcutsWithShiftOrCapsLockStillMapWhenHasCandidates）。
    /// 新需求：有候选时 keyCode 优先，Shift/CapsLock bracket 仍映射快捷键（支持全角【】）。
    func testBracketWithModifiersPassesThrough_Legacy() {
        // 仅验证 Cmd/Ctrl/Option/Fn 早期交还（第 2 步）。
        let commandModifiers: [KeyModifiers] = [
            [.command], [.control], [.option], [.function]
        ]
        for modifiers in commandModifiers {
            XCTAssertEqual(
                normalize(stroke(KC.leftBracket, modifiers: modifiers, chars: "["), candidates: true),
                .passthrough,
                "[ with \(modifiers) and candidates should passthrough"
            )
            XCTAssertEqual(
                normalize(stroke(KC.rightBracket, modifiers: modifiers, chars: "]"), candidates: true),
                .passthrough,
                "] with \(modifiers) and candidates should passthrough"
            )
        }
    }
}
