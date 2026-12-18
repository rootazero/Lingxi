// PunctuationWidthTests.swift
//
// Task 9：标点全角/半角规则（P4）与中英文切换键 UI 的可测契约。
//
// 覆盖：
// - `CharacterWidthConverter.punctuation(_:mode:)` 只转换显式映射的 ASCII 标点，
//   字母/数字/空格永不转换；中文专有标点（、 “ ” ‘ ’）两种模式都保留。
// - `PunctuationTransformer` 的成对引号与「数字后小数点保持半角」（纯函数 + 上屏状态）。
// - 英文 `handle` 只按标点映射上屏，绝不对整串做 toFullwidth/toHalfwidth。
// - 中文 `handle` 在 event 字符路径独立处理标点，不把 ASCII 字母送成全角，
//   也不把中文标点喂给 Rust 的单字节拼音接口。
// - 行为矩阵：中文 / 双拼 / 英文 / 直输 × 引号 / 方括号 / 常用标点 / 数字后句点。
// - 有候选时 `[`/`]`（keyCode 33/30）连同 Shift 的 `{`/`}` 都留给面板快捷键；
//   无候选时 `[`/`]` 是用户要输入的方括号 `【】`。
// - 有 composition 时先提交组合再插入标点；提交失败不得上屏标点。
// - `'` 在有 composition 时是拼音分隔符（进引擎），不得被当成中文引号。
// - PunctuationMode / InputModeSwitchKey 的 rawValue、CaseIterable、displayName。
// - config.json 临时 store roundtrip 与运行镜像刷新（不推进 L2 revision）。
//
// 硬约束：不读写生产 config / 凭据存储；全部使用 ConfigTestSupport 的临时 store。

import AppKit
@testable import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
import XCTest

@MainActor
final class PunctuationWidthTests: XCTestCase {

    // MARK: - Converter

    func testChineseFullwidthConvertsAsciiPunctuationAndKeepsLettersDigits() {
        let output = CharacterWidthConverter.punctuation("你好, world 123。", mode: .fullwidth)
        XCTAssertEqual(output, "你好， world 123。")
        // 空格、字母、数字永不转换。
        XCTAssertTrue(output.contains(" world 123"))
    }

    func testChineseHalfwidthConvertsFullwidthPunctuation() {
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("你好，世界！", mode: .halfwidth),
            "你好,世界!"
        )
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("。", mode: .halfwidth),
            "."
        )
    }

    func testEnglishHalfwidthLeavesLettersDigitsAndAsciiPunctuation() {
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("abc,123.def", mode: .halfwidth),
            "abc,123.def"
        )
    }

    func testEnglishFullwidthOnlyConvertsPunctuation() {
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("abc,123.", mode: .fullwidth),
            "abc，123。"
        )
    }

    func testChineseSpecificPunctuationPreservedInBothModes() {
        let text = "、。“”‘’"
        XCTAssertEqual(CharacterWidthConverter.punctuation(text, mode: .fullwidth), text)
        XCTAssertEqual(CharacterWidthConverter.punctuation(text, mode: .halfwidth), "、.“”‘’")
    }

    /// 括号按中文输入法约定映射：`[]` → `【】`、`{}` → `「」`、`<>` → `《》`，
    /// `()` → `（）`；半角模式反向还原。
    func testBracketsMapToChineseBracketForms() {
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("[]{}()<>", mode: .fullwidth),
            "【】「」（）《》"
        )
        XCTAssertEqual(
            CharacterWidthConverter.punctuation("【】「」（）《》", mode: .halfwidth),
            "[]{}()<>"
        )
        for character in "[]{}()<>" {
            XCTAssertTrue(
                CharacterWidthConverter.isConvertiblePunctuation(character),
                "`\(character)` 属于标点映射，中文模式必须能独立上屏"
            )
        }
    }

    func testDunhaoAndYuanInputMappingsAreSemanticNotMechanicalWidth() {
        XCTAssertEqual(CharacterWidthConverter.punctuation("\\$", mode: .fullwidth), "、￥")
        XCTAssertEqual(CharacterWidthConverter.punctuation("、￥", mode: .halfwidth), "、$")
        XCTAssertEqual(CharacterWidthConverter.smartPunctuation("\\", mode: .fullwidth,
                                                              token: "\\", smartEnabled: true), "、")
        XCTAssertEqual(CharacterWidthConverter.smartPunctuation("\\", mode: .fullwidth,
                                                              token: "C:\\", smartEnabled: true), "\\")
    }

    // MARK: - PunctuationTransformer（成对引号 / 数字后小数点）

    /// 成对双引号：`“` / `”` 交替，第三次重新是左引号。
    func testDoubleQuotesAlternateWhenCommitted() {
        var transformer = PunctuationTransformer()
        var output = ""
        for _ in 0..<4 {
            let converted = transformer.convert("\"", mode: .fullwidth)
            output += converted
            transformer.didCommit(converted)
        }
        XCTAssertEqual(output, "“”\u{201C}\u{201D}", "双引号必须成对上屏：开/关交替")
    }

    /// 成对单引号：`‘` / `’` 交替。
    func testSingleQuotesAlternateWhenCommitted() {
        var transformer = PunctuationTransformer()
        var output = ""
        for _ in 0..<3 {
            let converted = transformer.convert("'", mode: .fullwidth)
            output += converted
            transformer.didCommit(converted)
        }
        XCTAssertEqual(output, "\u{2018}\u{2019}\u{2018}")
    }

    /// 状态只从上屏结果推进：未提交的预览不得让引号开关漂移。
    func testQuoteStateOnlyAdvancesOnCommit() {
        var transformer = PunctuationTransformer()
        XCTAssertEqual(transformer.convert("\"", mode: .fullwidth), "“")
        XCTAssertEqual(transformer.convert("\"", mode: .fullwidth), "“", "未上屏的转换不得推进配对状态")
        transformer.didCommit("“")
        XCTAssertEqual(transformer.convert("\"", mode: .fullwidth), "”")
    }

    /// 数字后的 `.` 保持半角小数点；非数字后的 `.` 是 `。`。
    func testPeriodAfterDigitStaysHalfwidth() {
        var transformer = PunctuationTransformer()
        transformer.didCommit("3")
        XCTAssertEqual(transformer.convert(".", mode: .fullwidth), ".", "`3.14` 的小数点不得变成 `。`")
        transformer.didCommit(".")
        XCTAssertEqual(transformer.convert(".", mode: .fullwidth), "。", "小数点之后的句点仍应是 `。`")
    }

    /// 候选/直输文本上屏也会推进状态（`“你好”` 之后下一引号重新是 `“`）。
    func testCommitDerivesQuoteStateFromInsertedText() {
        var transformer = PunctuationTransformer()
        transformer.didCommit("“你好”")
        XCTAssertFalse(transformer.doubleQuoteOpen)
        XCTAssertEqual(transformer.convert("\"", mode: .fullwidth), "“")
        transformer.didCommit("12")
        XCTAssertTrue(transformer.afterDigit)
    }

    /// 半角模式不碰引号与中文专有标点，也不做配对。
    func testHalfwidthModeKeepsQuotesAndBracketsAscii() {
        let transformer = PunctuationTransformer()
        XCTAssertEqual(transformer.convert("\"", mode: .halfwidth), "\"")
        XCTAssertEqual(transformer.convert("[", mode: .halfwidth), "[")
        XCTAssertEqual(transformer.convert("【", mode: .halfwidth), "[")
        XCTAssertEqual(transformer.convert("。", mode: .halfwidth), ".")
        XCTAssertEqual(transformer.convert("、", mode: .halfwidth), "、")
    }

    // MARK: - Catalogs

    func testPunctuationModeRawValuesDefaultsAndCatalog() {
        XCTAssertEqual(PunctuationMode.fullwidth.rawValue, "fullwidth")
        XCTAssertEqual(PunctuationMode.halfwidth.rawValue, "halfwidth")
        XCTAssertEqual(PunctuationMode.allCases, [.fullwidth, .halfwidth])
        XCTAssertEqual(PunctuationMode.allCases.map(\.displayName), ["全角", "半角"])
        XCTAssertTrue(PunctuationMode.allCases.allSatisfy { !$0.displayName.isEmpty })
    }

    func testPunctuationModeToggle() {
        var mode = PunctuationMode.fullwidth
        mode.toggle()
        XCTAssertEqual(mode, .halfwidth)
        mode.toggle()
        XCTAssertEqual(mode, .fullwidth)
    }

    func testInputModeSwitchKeyCatalogAndDefault() {
        XCTAssertEqual(InputModeSwitchKey.default, .shift)
        XCTAssertEqual(InputModeSwitchKey.shift.rawValue, "shift")
        XCTAssertEqual(InputModeSwitchKey.control.rawValue, "control")
        XCTAssertEqual(InputModeSwitchKey.capsLock.rawValue, "capsLock")
        XCTAssertEqual(InputModeSwitchKey.disabled.rawValue, "disabled")
        XCTAssertEqual(
            InputModeSwitchKey.allCases.map(\.displayName),
            ["单按 Shift", "单按 Control", "短按 CapsLock", "禁用"]
        )
    }

    /// P4 偏好控件：下拉目录必须与 CaseIterable 顺序一致（无需实例化窗口）。
    @MainActor
    func testPreferencesPopupCatalogsFollowCaseIterable() {
        XCTAssertEqual(PreferencesWindowController.inputModeSwitchPopupItems(), InputModeSwitchKey.allCases)
        XCTAssertEqual(PreferencesWindowController.punctuationPopupItems(), PunctuationMode.allCases)
        XCTAssertEqual(
            PreferencesWindowController.inputModeSwitchPopupItems().map(\.displayName),
            InputModeSwitchKey.allCases.map(\.displayName)
        )
        XCTAssertEqual(
            PreferencesWindowController.punctuationPopupItems().map(\.displayName),
            ["全角", "半角"]
        )
        // P4 控件归属中文输入页，且不与既有项重复。
        XCTAssertTrue(PreferencesCategory.chineseInput.itemIdentifiers.contains("inputModeSwitchKey"))
        XCTAssertTrue(PreferencesCategory.chineseInput.itemIdentifiers.contains("chinesePunctuationMode"))
        XCTAssertTrue(PreferencesCategory.chineseInput.itemIdentifiers.contains("englishPunctuationMode"))
    }

    // MARK: - config.json roundtrip

    func testConfigurationDefaultsAndRoundtripInTemporaryStore() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-config")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)

        // 默认值必须保持不变（既有契约）。
        let defaults = try store.load()
        XCTAssertEqual(defaults.chinesePunctuationMode, PunctuationMode.fullwidth.rawValue)
        XCTAssertEqual(defaults.englishPunctuationMode, PunctuationMode.halfwidth.rawValue)
        XCTAssertEqual(defaults.inputModeSwitchKey, InputModeSwitchKey.shift.rawValue)

        var config = defaults
        config.chinesePunctuationMode = PunctuationMode.halfwidth.rawValue
        config.englishPunctuationMode = PunctuationMode.fullwidth.rawValue
        config.inputModeSwitchKey = InputModeSwitchKey.control.rawValue
        try store.save(config)

        let reloaded = try store.load()
        XCTAssertEqual(reloaded.chinesePunctuationMode, "halfwidth")
        XCTAssertEqual(reloaded.englishPunctuationMode, "fullwidth")
        XCTAssertEqual(reloaded.inputModeSwitchKey, "control")
    }

    func testInactivePersistHelperWritesOnlyInputModeFields() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-inactive")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        var config = try store.load()
        config.inputScheme = "xiaohe"
        config.jianpinEnabled = false
        try store.save(config)

        let updated = try InputController.persistInputModeSettingsForNextActivation(
            switchKey: .capsLock,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .fullwidth,
            configStore: store
        )

        XCTAssertEqual(updated.inputModeSwitchKey, "capsLock")
        XCTAssertEqual(updated.chinesePunctuationMode, "halfwidth")
        XCTAssertEqual(updated.englishPunctuationMode, "fullwidth")
        // 其它字段保持原值。
        XCTAssertEqual(updated.inputScheme, "xiaohe")
        XCTAssertEqual(updated.jianpinEnabled, false)
        XCTAssertEqual(try store.load(), updated)
    }

    // MARK: - Controller

    func testApplyInputModeSettingsRefreshesRuntimeMirrorWithoutTouchingL2() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-apply")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        let configRevision = controller.l2ConfigRevision
        let capabilityRevision = controller.l2CapabilityRevision

        try controller.applyInputModeSettings(
            switchKey: .control,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .fullwidth
        )

        XCTAssertEqual(controller.config.inputModeSwitchKey, "control")
        XCTAssertEqual(controller.config.chinesePunctuationMode, "halfwidth")
        XCTAssertEqual(controller.config.englishPunctuationMode, "fullwidth")
        XCTAssertEqual(try store.load().chinesePunctuationMode, "halfwidth")
        // 只刷新输入模式镜像：不推进 L2 revision、不触碰 gate。
        XCTAssertEqual(controller.l2ConfigRevision, configRevision)
        XCTAssertEqual(controller.l2CapabilityRevision, capabilityRevision)
        XCTAssertNil(controller.cloudGate, "输入模式设置不得打开或重建 L2 gate")
    }

    func testEnglishHandleUsesPunctuationMappingOnly() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-english")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .fullwidth
        )
        controller.inputMode = .english

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "a", keyCode: 0), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "1", keyCode: 18), client: client))

        // 只有标点转换；字母与数字原样上屏（不得整串 toFullwidth）。
        XCTAssertEqual(client.inserted, ["，", "a", "1"])
    }

    func testEnglishHalfwidthHandleKeepsAsciiPunctuation() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-english-half")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )
        controller.inputMode = .english

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "A", keyCode: 0), client: client))
        XCTAssertEqual(client.inserted, [",", "A"])
    }

    func testKeyboardSymbolsAlwaysStayAsciiInChineseAndEnglishModes() throws {
        let symbols = "@#%^&*-"
        for (inputMode, label) in [(InputMode.chinese, "chinese"), (.english, "english")] {
            for punctuationMode in PunctuationMode.allCases {
                let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-keyboard-symbols-\(label)-\(punctuationMode.rawValue)")
                defer { try? FileManager.default.removeItem(at: directory) }
                let store = ConfigTestSupport.makeStore(in: directory)
                let client = RecordingInsertionClient()
                let controller = makeController(store: store, client: client)
                try controller.applyInputModeSettings(
                    switchKey: .shift,
                    chinesePunctuation: punctuationMode,
                    englishPunctuation: punctuationMode
                )
                controller.inputMode = inputMode

                XCTAssertTrue(
                    controller.handle(keyEvent(characters: symbols, keyCode: 0), client: client),
                    "\(label) / \(punctuationMode.rawValue) 应消费键盘符号"
                )
                XCTAssertEqual(client.inserted, [symbols],
                               "\(label) / \(punctuationMode.rawValue) 必须保持 ASCII 半角")
            }
        }
    }

    func testEnglishShiftMinusAlwaysProducesAsciiUnderscore() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-english-shift-minus")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .fullwidth
        )
        controller.inputMode = .english

        XCTAssertTrue(
            controller.handle(keyEvent(characters: "_", keyCode: 27, modifiers: [.shift]), client: client)
        )
        XCTAssertEqual(client.inserted, ["_"], "英文 Shift+- 必须上屏 ASCII 下划线")
    }

    func testChineseFullwidthHandleConvertsPunctuationWithoutFullwidthLetters() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-chinese")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        // 组合态由引擎维护：字母/数字进去组词，不得以全角字母或全角数字直接上屏。
        let controller = makeController(store: store, client: client, backend: ComposingPunctuationBackend())
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )
        XCTAssertEqual(controller.inputMode, .chinese)

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        // 先组成 “ni”，再按数字选词；字母不进 composition 之外的插入通道。
        _ = controller.handle(keyEvent(characters: "n", keyCode: 45), client: client)
        _ = controller.handle(keyEvent(characters: "i", keyCode: 34), client: client)
        _ = controller.handle(keyEvent(characters: "1", keyCode: 18), client: client)
        _ = controller.handle(keyEvent(characters: "a", keyCode: 0), client: client)

        XCTAssertEqual(client.inserted, ["，"], "只有全角标点上屏；字母/数字交给引擎，不得转全角或直插")
    }

    func testChineseHalfwidthHandleOutputsAsciiPunctuation() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-chinese-half")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: ".", keyCode: 47), client: client))
        XCTAssertEqual(client.inserted, ["."])
    }

    // MARK: - 行为矩阵（中文 / 双拼 / 英文 / 直输）

    /// 中文模式全角：`[]` `{}` `<>` `()` 与 `,` `.` `;` `:` `?` `!` 全部经
    /// **唯一上屏入口**转换（旧行为的 `［］` 与「`[]` 打不出」同时被修正）。
    func testChineseFullwidthPunctuationMatrix() throws {
        let cases: [(String, UInt16, NSEvent.ModifierFlags, String)] = [
            ("[", 33, [], "【"),
            ("]", 30, [], "】"),
            ("{", 33, [.shift], "「"),
            ("}", 30, [.shift], "」"),
            ("<", 43, [.shift], "《"),
            (">", 47, [.shift], "》"),
            ("(", 25, [.shift], "（"),
            (")", 29, [.shift], "）"),
            (",", 43, [], "，"),
            (".", 47, [], "。"),
            (";", 41, [], "；"),
            (":", 41, [.shift], "："),
            ("?", 44, [.shift], "？"),
            ("!", 18, [.shift], "！"),
            ("`", 50, [], "·"),
            ("-", 27, [], "-"), // 键盘符号按主干约定保留 ASCII，不参与标点宽度转换。
            ("_", 27, [.shift], "—"),
        ]
        for (characters, keyCode, modifiers, expected) in cases {
            let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-matrix-\(keyCode)-\(expected)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = ConfigTestSupport.makeStore(in: directory)
            let client = RecordingInsertionClient()
            let controller = makeController(store: store, client: client)
            try controller.applyInputModeSettings(
                switchKey: .shift,
                chinesePunctuation: .fullwidth,
                englishPunctuation: .halfwidth
            )

            XCTAssertTrue(
                controller.handle(keyEvent(characters: characters, keyCode: keyCode, modifiers: modifiers),
                                  client: client),
                "中文模式下 `\(characters)` 必须被标点路径消费"
            )
            XCTAssertEqual(client.inserted, [expected], "中文全角：`\(characters)` → `\(expected)`")
        }
    }

    /// 中文模式：反引号键必须能打出间隔号 `·`。
    ///
    /// 旧行为：反引号既不在宽度表也不在成对引号里 ⇒ 落到 `.char(0x60)`，
    /// 而引擎组成接口只收 `a-z` / `'` ⇒ 按键既不上屏也不提交（静默吞键），
    /// 中文状态下根本打不出这个键。
    func testBacktickProducesMiddleDotInChineseMode() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-middle-dot")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(
            controller.handle(keyEvent(characters: "`", keyCode: 50), client: client),
            "中文模式下反引号必须被标点路径消费，不能静默吞键"
        )
        XCTAssertEqual(client.inserted, ["·"], "中文模式下反引号产出间隔号")
    }

    /// 半角标点模式：反引号保持 ASCII（代码里的反引号仍打得出）。
    func testBacktickStaysAsciiInHalfwidthPunctuationMode() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-middle-dot-halfwidth")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(
            controller.handle(keyEvent(characters: "`", keyCode: 50), client: client),
            "半角标点模式下反引号也必须可上屏"
        )
        XCTAssertEqual(client.inserted, ["`"], "半角标点模式下反引号保持 ASCII")
    }

    /// 中文模式：`“”` 必须成对可达（旧行为下 `"` 被 Rust 丢弃，中文引号根本打不出）。
    func testChineseDoubleQuotePairIsTypeable() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-quote-pair")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        for _ in 0..<3 {
            XCTAssertTrue(
                controller.handle(keyEvent(characters: "\"", keyCode: 39, modifiers: [.shift]), client: client)
            )
        }
        XCTAssertEqual(client.inserted, ["“", "”", "“"], "双引号逐次开/关交替")
    }

    /// 中文模式：`‘’` 同样成对；且不会与拼音分隔符混为一谈（无 composition 时才是指号）。
    func testChineseSingleQuotePairIsTypeableWithoutComposition() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-quote-single")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        for _ in 0..<2 {
            XCTAssertTrue(
                controller.handle(keyEvent(characters: "'", keyCode: 39), client: client)
            )
        }
        XCTAssertEqual(client.inserted, ["‘", "’"])
    }

    /// 任意 composition 中的 `'` 都进入宿主侧 ASCII marked text，不能提前上屏。
    func testSingleQuoteWhileComposingStaysMarkedASCII() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-quote-separator")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "i", keyCode: 34), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "'", keyCode: 39), client: client))
        XCTAssertEqual(backend.raw, "", "混合 ASCII 状态开始前必须清空 Rust composition")
        XCTAssertTrue(client.marked.last == "ni'", "引号必须留在 marked text 中")
        XCTAssertTrue(client.inserted.isEmpty, "引号不得直接上屏")

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        XCTAssertEqual(client.inserted, ["ni‘", "，"], "边界提交待定 composition，并按中文标点模式转换引号")
    }

    /// 直输数字 + `.`：即使关掉智能结构直通，小数点也必须保持半角（标点状态层负责）。
    func testDigitThenPeriodStaysDecimalWithoutSmartStructure() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-decimal-no-smart")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )
        controller.config.smartPunctuationEnabled = false

        XCTAssertTrue(controller.handle(keyEvent(characters: "3", keyCode: 20), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: ".", keyCode: 47), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: ".", keyCode: 47), client: client))
        XCTAssertEqual(client.inserted, ["3", ".", "。"], "`3.` 的小数点保持半角；后续句点仍为 `。`")
    }

    /// 数字后的半角 `,` / `.` 只在短窗口内有效：停顿超过窗口后回到中文全角。
    func testHalfwidthAfterDigitExpiresAfterIdleWindow() throws {
        for (windowMs, slowGap, expected) in [
            (300, UInt64(301), ["3", ",", "4", "，", "5", ".", "。"]),
            (500, UInt64(500), ["3", ",", "4", ",", "5", ".", "."]),
            (500, UInt64(501), ["3", ",", "4", "，", "5", ".", "。"]),
            (1000, UInt64(301), ["3", ",", "4", ",", "5", ".", "."]),
        ] {
            let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-halfwidth-window")
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = ConfigTestSupport.makeStore(in: directory)
            let client = RecordingInsertionClient()
            let controller = makeController(store: store, client: client)
            try controller.applyInputModeSettings(
                switchKey: .shift,
                chinesePunctuation: .fullwidth,
                englishPunctuation: .halfwidth
            )
            controller.config.halfwidthPunctuationWindowMs = windowMs
            final class Clock { var now: UInt64 = 10_000 }
            let clock = Clock()
            controller.expressionClock = { clock.now }
            func press(_ text: String, _ keyCode: UInt16, after gap: UInt64) {
                clock.now += gap
                XCTAssertTrue(controller.handle(keyEvent(characters: text, keyCode: keyCode), client: client))
            }

            press("3", 20, after: 0)
            press(",", 43, after: 100)
            press("4", 21, after: 100)
            press(",", 43, after: slowGap)
            press("5", 23, after: 100)
            press(".", 47, after: 299)
            press(".", 47, after: slowGap)
            XCTAssertEqual(client.inserted, expected, "window \(windowMs) ms")
        }
    }

    func testDefaultHalfwidthWindowAfterCommittedLetters() throws {
        for (gap, expected) in [(1000, ","), (1001, "，")] {
            let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-letter-window")
            defer { try? FileManager.default.removeItem(at: directory) }
            let client = RecordingInsertionClient()
            let controller = makeController(store: ConfigTestSupport.makeStore(in: directory),
                                            client: client, backend: ComposingPunctuationBackend())
            controller.expressionClock = { 10_000 }
            XCTAssertTrue(controller.handle(keyEvent(characters: "a", keyCode: 0), client: client))
            XCTAssertTrue(controller.handle(keyEvent(characters: "\r", keyCode: 36), client: client))
            controller.expressionClock = { 10_000 + UInt64(gap) }
            XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
            XCTAssertEqual(client.inserted, ["a", expected])
        }
    }

    func testHalfwidthPunctuationWindowConfigurationDefaultsAndValidates() throws {
        XCTAssertEqual(LingxiConfiguration.default.halfwidthPunctuationWindowMs, 1000)
        let legacy = try JSONDecoder().decode(LingxiConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.halfwidthPunctuationWindowMs, 1000, "旧配置缺字段时使用默认窗口")
        for value in LingxiConfiguration.halfwidthPunctuationWindowOptions {
            var config = LingxiConfiguration()
            config.halfwidthPunctuationWindowMs = value
            let decoded = try JSONDecoder().decode(LingxiConfiguration.self, from: JSONEncoder().encode(config))
            XCTAssertEqual(decoded.halfwidthPunctuationWindowMs, value)
        }
        let invalid = try JSONDecoder().decode(LingxiConfiguration.self,
                                               from: Data(#"{"halfwidthPunctuationWindowMs": 7}"#.utf8))
        XCTAssertEqual(invalid.halfwidthPunctuationWindowMs, 1000)
    }

    /// 英文模式（全角标点）：括号与成对引号与中文模式一致，字母数字绝不变宽。
    func testEnglishFullwidthModeConvertsBracketsAndPairsQuotes() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-english-full")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .fullwidth
        )
        controller.inputMode = .english

        XCTAssertTrue(controller.handle(keyEvent(characters: "a", keyCode: 0), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "[", keyCode: 33), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "]", keyCode: 30), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "\"", keyCode: 39, modifiers: [.shift]), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "\"", keyCode: 39, modifiers: [.shift]), client: client))
        XCTAssertEqual(client.inserted, ["a", "【", "】", "“", "”"])
    }

    /// 英文半角直输：ASCII 原样上屏，引号不配对、方括号不变宽、数字后句点不变。
    func testEnglishHalfwidthDirectTypingKeepsAscii() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-english-direct")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .halfwidth
        )
        controller.inputMode = .english

        let cases: [(String, UInt16)] = [("a", 0), ("[", 33), ("]", 30), ("\"", 39), (".", 47), ("1", 18)]
        for (characters, keyCode) in cases {
            XCTAssertTrue(controller.handle(keyEvent(characters: characters, keyCode: keyCode), client: client))
        }
        XCTAssertEqual(client.inserted, ["a", "[", "]", "\"", ".", "1"])
    }

    /// 英文半角模式直输的 ASCII 引号不得被当成中文左引号。
    ///
    /// 旧实现的 `didCommit` 把任意 ASCII `"` / `'` 当作「已开」，于是英文模式打过一个
    /// 半角引号再切回中文全角，第一个引号会错成 `”` / `’`。现在只有本层产出的弯引号
    /// 才推进配对状态。
    func testEnglishHalfwidthQuoteDoesNotPolluteChinesePairing() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-quote-halfwidth")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        controller.inputMode = .english
        XCTAssertTrue(
            controller.handle(keyEvent(characters: "\"", keyCode: 39, modifiers: [.shift]), client: client)
        )
        XCTAssertTrue(controller.handle(keyEvent(characters: "'", keyCode: 39), client: client))
        XCTAssertEqual(client.inserted, ["\"", "'"], "英文半角模式直输 ASCII 引号")

        controller.inputMode = .chinese
        for _ in 0..<2 {
            XCTAssertTrue(
                controller.handle(keyEvent(characters: "\"", keyCode: 39, modifiers: [.shift]), client: client)
            )
        }
        for _ in 0..<2 {
            XCTAssertTrue(controller.handle(keyEvent(characters: "'", keyCode: 39), client: client))
        }
        XCTAssertEqual(
            Array(client.inserted.suffix(4)), ["“", "”", "‘", "’"],
            "切回中文后仍从左引号开始：半角 ASCII 引号不进配对状态"
        )
    }

    /// L1 标点状态只由 `.l1` 提交推进；L2 关联 / L3 AI 提交不得污染。
    func testOnlyL1CommitsAdvancePunctuationState() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-state-l1-only")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )
        let doubleQuote = keyEvent(characters: "\"", keyCode: 39, modifiers: [.shift])
        let period = keyEvent(characters: ".", keyCode: 47)

        // L2 / 关联层提交了一个已经上屏的左引号：L1 配对状态不得跳成「已开」。
        controller.advancePunctuationState(committed: "“", source: .l2Candidate)
        XCTAssertTrue(controller.handle(doubleQuote, client: client))
        XCTAssertEqual(client.inserted, ["“"], "L2 提交不推进引号配对")

        // 同理：非 L1 提交的数字不得让小数点保持半角。
        controller.advancePunctuationState(committed: "3", source: .association)
        XCTAssertTrue(controller.handle(period, client: client))
        XCTAssertEqual(client.inserted, ["“", "。"], "L3 提交不推进「数字后小数点」判定")

        // 同一批提交按 `.l1` 标记时才推进。
        controller.advancePunctuationState(committed: "“", source: .l1)
        XCTAssertTrue(controller.handle(doubleQuote, client: client))
        XCTAssertEqual(client.inserted, ["“", "。", "”"], "L1 提交推进引号配对")

        controller.advancePunctuationState(committed: "7", source: .l1)
        XCTAssertTrue(controller.handle(period, client: client))
        XCTAssertEqual(client.inserted, ["“", "。", "”", "."], "L1 数字后的 `.` 保持半角")
    }

    /// 混合 ASCII 状态允许继续输入重复的分隔符，不把它们送进 Rust。
    func testRepeatedSeparatorStaysInMixedASCIIComposition() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-quote-repeated")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )
        let separator = keyEvent(characters: "'", keyCode: 39)

        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "i", keyCode: 34), client: client))
        XCTAssertTrue(controller.handle(separator, client: client))
        XCTAssertTrue(controller.handle(separator, client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "x", keyCode: 7), client: client))
        XCTAssertEqual(client.marked.last, "ni''x")
        XCTAssertTrue(client.inserted.isEmpty)
        XCTAssertEqual(backend.raw, "")
    }

    /// 引擎是否接受 `'` 不再改变混合 ASCII 触发条件。
    func testSeparatorStaysMarkedWhenEngineRejectsKey() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-quote-gate")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend(acceptsSeparator: false)
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "i", keyCode: 34), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "'", keyCode: 39), client: client))
        XCTAssertEqual(backend.raw, "")
        XCTAssertEqual(client.marked.last, "ni'")
        XCTAssertTrue(client.inserted.isEmpty)
    }

    /// `process` 不消费时也不应吞掉已进入混合 ASCII 状态的按键。
    func testSeparatorStaysMarkedWhenEngineDoesNotConsumeKey() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-quote-process-noop")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend(acceptsSeparator: true, processesSeparator: false)
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "i", keyCode: 34), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: "'", keyCode: 39), client: client))
        XCTAssertEqual(backend.raw, "")
        XCTAssertEqual(client.marked.last, "ni'")
        XCTAssertTrue(client.inserted.isEmpty)
    }

    // MARK: - Separator / punctuation transformer

    /// 反向表的不变量：值唯一；中文专有顿号保留，其余标点可逆。
    /// 旧实现用 `Dictionary(uniqueKeysWithValues:)`，值重复时会在静态初始化阶段**直接崩溃**；
    /// 现在改用循环构造，这个测试把重复变成可读的失败。
    func testPunctuationMapValuesAreUniqueAndRoundTrippable() {
        let map = CharacterWidthConverter.asciiPunctuationToFullwidth
        XCTAssertEqual(Set(map.values).count, map.count, "全角侧不得重复，否则反向映射丢字符")
        for (ascii, fullwidth) in map {
            XCTAssertEqual(CharacterWidthConverter.punctuation(String(ascii), mode: .fullwidth),
                           String(fullwidth), "`\(ascii)` 应转成 `\(fullwidth)`")
            XCTAssertEqual(CharacterWidthConverter.punctuation(String(fullwidth), mode: .halfwidth),
                           fullwidth == "、" ? "、" : String(ascii), "中文顿号保留，其余映射可逆")
            XCTAssertTrue(CharacterWidthConverter.isConvertiblePunctuation(ascii))
            if fullwidth != "、" {
                XCTAssertTrue(CharacterWidthConverter.isConvertiblePunctuation(fullwidth))
            }
        }
    }

    // The punctuation-triggered mixed-mode behavior is covered by
    // `testSeparatorStaysMarkedWhenEngineDoesNotConsumeKey` above.

    /// 一个 event 里出现多个引号：逐字符推进配对，而不是整串共用一个开关。
    /// （输入法切换、手写笔、粘贴式事件都可能在 `characters` 里给多个字符。）
    func testMultiCharacterEventPairsQuotesPerCharacter() {
        let transformer = PunctuationTransformer()
        XCTAssertEqual(transformer.convert("\"\"", mode: .fullwidth), "“”")
        XCTAssertEqual(transformer.convert("\"'", mode: .fullwidth), "“‘")
        XCTAssertEqual(transformer.convert("3.5", mode: .fullwidth), "3.5",
                       "同一 event 内的数字后的 `.` 也是小数点")
        XCTAssertEqual(transformer.convert("a.b", mode: .fullwidth), "a。b")
        XCTAssertEqual(transformer.convert("\"\"", mode: .halfwidth), "\"\"",
                       "半角模式不做配对，原样保留")
        XCTAssertFalse(transformer.doubleQuoteOpen, "纯函数不改变自身状态")
    }

    /// 跨 event 的配对靠 `didCommit` 推进，这里验证开关语义与 `convert` 完全一致。
    func testQuoteStateRoundTripThroughDidCommit() {
        var transformer = PunctuationTransformer()
        XCTAssertEqual(transformer.convert("\"", mode: .fullwidth), "“")
        transformer.didCommit("“")
        XCTAssertTrue(transformer.doubleQuoteOpen, "已上屏左引号 → 开")
        XCTAssertEqual(transformer.convert("\"", mode: .fullwidth), "”",
                       "开关打开时下一个 `\"` 是右引号")
        transformer.didCommit("”")
        XCTAssertFalse(transformer.doubleQuoteOpen, "已上屏右引号 → 关")
        XCTAssertEqual(transformer.convert("\"", mode: .fullwidth), "“")
    }

    /// 多字符标点 event 经宿主整串上屏（不拆包、不交给 Rust）。
    func testMultiCharacterQuoteEventCommitsPairedQuotes() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-quote-multi-event")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let controller = makeController(store: store, client: client)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: "\"\"", keyCode: 39), client: client))
        XCTAssertEqual(client.inserted, ["“”"])
    }

    // MARK: - Panel bracket boundary

    /// 有候选时 `[`/`]`（无 Shift）不再抢导航；而 Shift 产生的 `{`/`}` 是真实标点，
    /// 必须按中文全角标点转换，不得被当成括号导航。
    func testShiftedBracesAreRealPunctuationEvenWithCandidates() {
        XCTAssertFalse(InputController.isChinesePunctuationKey(
            characters: "[", keyCode: 33, modifiers: [], hasCandidates: true, hasComposition: true
        ))
        XCTAssertFalse(InputController.isChinesePunctuationKey(
            characters: "]", keyCode: 30, modifiers: [], hasCandidates: true, hasComposition: true
        ))
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "{", keyCode: 33, modifiers: [.shift], hasCandidates: true
        ))
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "}", keyCode: 30, modifiers: [.shift], hasCandidates: true
        ))
    }

    /// 无候选时 `[`/`]` 是用户要输入的中文方括号（旧行为把它们交还应用，导致
    /// 中文模式根本打不出 `[]`）；Shift 产生的花括号仍按标点转换。
    func testPlainBracketsArePunctuationWithoutCandidates() {
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "[", keyCode: 33, modifiers: [], hasCandidates: false
        ))
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "]", keyCode: 30, modifiers: [], hasCandidates: false
        ))
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "{", keyCode: 33, modifiers: [.shift], hasCandidates: false
        ))
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "}", keyCode: 30, modifiers: [.shift], hasCandidates: false
        ))
        // 引号此前不在标点映射表里，`"` 被当作非法 `.char` 交给 Rust 后静默丢弃。
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "\"", keyCode: 39, modifiers: [.shift], hasCandidates: false
        ))
        XCTAssertTrue(InputController.isChinesePunctuationKey(
            characters: "'", keyCode: 39, modifiers: [], hasCandidates: false
        ))
    }

    // MARK: - Composition boundary

    /// 有组成时先走 `.space` 提交，再插入转换后的标点：
    /// 客户端只会看到「已提交的候选」+「标点」，不会在旧 marked text 上叠加标点。
    func testChinesePunctuationCommitsCompositionBeforeInserting() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-compose")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        // 建立 composition（marked text 镜像非空）。
        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        XCTAssertEqual(backend.commitCount, 0)

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        // 先提交候选，再插入全角标点。
        XCTAssertEqual(backend.commitCount, 1)
        XCTAssertEqual(client.inserted, ["你", "，"])
    }

    /// 提交失败（generation 未推进）时不得上屏标点，按键交还应用。
    func testChinesePunctuationReturnsFalseWhenCompositionCommitFails() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-compose-fail")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend(commitSucceeds: false)
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        for (text, code) in [(",", UInt16(43)), ("\\", 42), ("$", 21)] {
            XCTAssertFalse(controller.handle(keyEvent(characters: text, keyCode: code), client: client))
        }
        XCTAssertEqual(backend.commitCount, 3)
        XCTAssertEqual(client.inserted, [])
    }

    /// `process` 返回 `true` 不等于组合已清空（V2 Space no-op / AI 无可见选择）：
    /// generation 推进但 marked text 仍在时，同样不得上屏标点，按键交还应用。
    func testChinesePunctuationReturnsFalseWhenCompositionSurvivesCommit() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-punctuation-compose-stale")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend(clearsCompositionOnCommit: false)
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: "n", keyCode: 45), client: client))
        // process(.space) 消费并为 generation 推进一帧，但没有提交文本、组合仍在。
        for (text, code) in [(",", UInt16(43)), ("\\", 42), ("$", 21)] {
            XCTAssertFalse(controller.handle(keyEvent(characters: text, keyCode: code), client: client))
        }
        XCTAssertEqual(backend.commitCount, 3)
        XCTAssertEqual(client.inserted, [], "组合未清空时不得 insertText（包括标点与候选）")
    }

    // MARK: - v2 结构化 ASCII（smart punctuation）

    /// 转换器层：结构化 token ⇒ 原文；非结构 ⇒ 原 P4 映射；kill switch / 半角模式不改行为。
    func testSmartPunctuationConverterRespectsStructuresAndKillSwitch() {
        XCTAssertEqual(
            CharacterWidthConverter.smartPunctuation(",", mode: .fullwidth,
                                                     token: "1000,", smartEnabled: true),
            ","
        )
        XCTAssertEqual(
            CharacterWidthConverter.smartPunctuation(",", mode: .fullwidth,
                                                     token: "hao,", smartEnabled: true),
            "，"
        )
        XCTAssertEqual(
            CharacterWidthConverter.smartPunctuation(",", mode: .fullwidth,
                                                     token: "1000,", smartEnabled: false),
            "，"
        )
        XCTAssertEqual(
            CharacterWidthConverter.smartPunctuation(":", mode: .halfwidth,
                                                     token: "1000:", smartEnabled: true),
            ":"
        )
        XCTAssertEqual(
            CharacterWidthConverter.smartPunctuation(":", mode: .fullwidth,
                                                     token: "https:", smartEnabled: true),
            ":"
        )
        XCTAssertEqual(
            CharacterWidthConverter.smartPunctuation(":", mode: .fullwidth,
                                                     token: "12:30", smartEnabled: true),
            ":"
        )
    }

    /// 配置默认开启；旧配置（缺键）也是 true；显式 false 可关闭。
    func testSmartPunctuationConfigurationDefaultsAndRoundtrip() throws {
        XCTAssertTrue(LingxiConfiguration.default.smartPunctuationEnabled)

        let legacy = Data(#"{"version":1,"chinesePunctuationMode":"fullwidth"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(LingxiConfiguration.self, from: legacy)
        XCTAssertTrue(decodedLegacy.smartPunctuationEnabled)

        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-smart-punctuation")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        var config = try store.load()
        config.smartPunctuationEnabled = false
        try store.save(config)
        XCTAssertFalse(try store.load().smartPunctuationEnabled)
    }

    /// 小数进行中：数字开头的 token 里的 `.` 保持 ASCII（组合按原文提交）。
    ///
    /// 说明：中文模式下**有组成时**数字键被归一化器映射为 `candidateSlot`（候选槽位），
    /// 所以「1000,」这种多数字结构在 controller 层不可靠地复现；千分位规则由
    /// converter（`smartPunctuation`）与 `AsciiStructureContext` 的边界单测覆盖。
    /// 这里用单数字 + `.` 覆盖 controller 的「结构直通 + 原文提交」路径。
    func testDecimalPeriodStaysAsciiInChineseMode() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-smart-decimal")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: "3", keyCode: 20), client: client))
        XCTAssertTrue(controller.handle(keyEvent(characters: ".", keyCode: 47), client: client))

        XCTAssertEqual(client.inserted, ["3", "."], "小数点的点必须保持半角，组合按原文提交")
    }

    /// URL：首个 `:` 出现时先按原文提交组合（`.enter`），再直通 ASCII 分隔符。
    func testURLLikePrefixCommitsRawBeforeDelimiter() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-smart-url")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        for character in "https" {
            XCTAssertTrue(controller.handle(keyEvent(characters: String(character), keyCode: 1), client: client))
        }
        XCTAssertEqual(backend.commitCount, 0, "前缀阶段不得提交")

        XCTAssertTrue(controller.handle(keyEvent(characters: ":", keyCode: 41), client: client))
        XCTAssertEqual(client.inserted, ["https", ":"])
        XCTAssertFalse(client.inserted.contains { $0.contains("：") })
    }

    /// 普通拼音仍走中文标点：单个英文字母 / 拼音不会让输入进入结构模式。
    func testPlainPinyinStillCommitsChinesePunctuation() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-smart-pinyin")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        for character in "hao" {
            XCTAssertTrue(controller.handle(keyEvent(characters: String(character), keyCode: 4), client: client))
        }
        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        XCTAssertEqual(client.inserted, ["你", "，"])
    }

    /// 显式 Ctrl+. 切换后，本会话不再智能直通：用户这次选的宽度优先。
    func testCtrlDotOverrideDisablesSmartStructureForSession() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-smart-override")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .halfwidth
        )

        // halfwidth → 显式切换为 fullwidth，并置本会话 override。
        XCTAssertTrue(controller.handle(
            keyEvent(characters: ".", keyCode: 47, modifiers: [.control]), client: client
        ))
        XCTAssertEqual(controller.chinesePunctuationModeForTesting, .fullwidth)

        for character in "https" {
            XCTAssertTrue(controller.handle(keyEvent(characters: String(character), keyCode: 4), client: client))
        }
        XCTAssertTrue(controller.handle(keyEvent(characters: ":", keyCode: 41), client: client))
        XCTAssertEqual(client.inserted.last, "：", "显式选择的宽度必须优先于智能直通")
    }

    /// 配置 kill switch：smartPunctuationEnabled = false 时完全回到 P4 行为。
    func testSmartPunctuationConfigDisabledKeepsFullwidth() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-smart-disabled")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )
        controller.config.smartPunctuationEnabled = false

        for character in "https" {
            XCTAssertTrue(controller.handle(keyEvent(characters: String(character), keyCode: 4), client: client))
        }
        XCTAssertTrue(controller.handle(keyEvent(characters: ":", keyCode: 41), client: client))
        XCTAssertEqual(client.inserted.last, "：")
    }

    /// 已上屏内容绝不回改：结构化直通只影响本次上屏字符。
    func testStructuredPassthroughNeverRewritesInsertedText() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-smart-no-rewrite")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let client = RecordingInsertionClient()
        let backend = ComposingPunctuationBackend()
        let controller = makeController(store: store, client: client, backend: backend)
        try controller.applyInputModeSettings(
            switchKey: .shift,
            chinesePunctuation: .fullwidth,
            englishPunctuation: .halfwidth
        )

        XCTAssertTrue(controller.handle(keyEvent(characters: ",", keyCode: 43), client: client))
        XCTAssertEqual(client.inserted, ["，"])
        for character in "12:30" {
            XCTAssertTrue(controller.handle(keyEvent(characters: String(character), keyCode: 18), client: client))
        }
        XCTAssertEqual(client.inserted.first, "，", "早期上屏内容不得被重写")
        XCTAssertFalse(client.inserted.contains { $0.contains("：") })
    }

    // MARK: - Harness

    private func makeController(store: LingxiConfigurationStore,
                                client: RecordingInsertionClient,
                                backend: HostBackend = PunctuationBackend()) -> InputController {
        let bridge = RustHostBridge(
            config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45,
                               scheme: HostConfig.schemeQuanpin),
            queue: HostExecutionContext.shared.queue,
            backend: backend
        )
        let controller = InputController(
            bridge: bridge,
            panel: CandidatePanelController(presentation: .offscreen),
            client: client,
            configStore: store
        )
        controller.replaceL2SettingsStore(L2SettingsStore(configStore: store))
        return controller
    }

    private func keyEvent(characters: String, keyCode: UInt16,
                          modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }
}

// MARK: - Backend / client

private final class PunctuationBackend: HostBackend {
    func frame() -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 1, preedit: [], candidates: [],
                      windowStart: 0, highlight: 0, commit: nil, hasMore: false,
                      truncated: false, persistHint: 0, error: nil)
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { frame() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame() }
    func querySlice(expectedGeneration: UInt64, start: UInt32,
                    limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 1, total: 0, actualStart: 0,
                              items: [], hasMore: false)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        frame()
    }
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot { frame() }
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot { frame() }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

/// 可组合的标点测试后端：`.char` 建立 composition，`.space` 提交候选。
///
/// - `commitSucceeds == false`：`.space` 返回未推进的帧，模拟提交未被消费（帧级 no-op）。
/// - `clearsCompositionOnCommit == false`：`.space` **推进** generation 但保留 composition
///   且不返回 commit，模拟 V2 已安装时的 Space no-op / AI 无可见选择路径——
///   即 `process` 返回 `true` 但 marked text 未清空。
private final class ComposingPunctuationBackend: HostBackend {
    private var generation: UInt64 = 1
    private var composing = false
    /// `.char` 累积的原始 ASCII（模拟「Enter 按原文提交」的引擎语义）。
    private(set) var raw = ""
    private let commitSucceeds: Bool
    private let clearsCompositionOnCommit: Bool
    /// 模拟引擎 `can_accept_input_key`：默认接受 `'`（分隔符），可关闭以覆盖门闩失败路径。
    private let acceptsSeparator: Bool
    /// 模拟「门闩说行，`process` 却不消费」的引擎（帧不推进）。
    private let processesSeparator: Bool
    private(set) var commitCount = 0

    init(commitSucceeds: Bool = true, clearsCompositionOnCommit: Bool = true,
         acceptsSeparator: Bool = true, processesSeparator: Bool = true) {
        self.commitSucceeds = commitSucceeds
        self.clearsCompositionOnCommit = clearsCompositionOnCommit
        self.acceptsSeparator = acceptsSeparator
        self.processesSeparator = processesSeparator
    }

    func canAcceptInputKey(_ key: UInt8) -> Bool {
        key == 0x27 ? acceptsSeparator : (key >= 0x61 && key <= 0x7A)
    }

    func frame() -> FrameSnapshot { snapshot(commit: nil) }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        switch event {
        case .reset:
            generation &+= 1
            composing = false
            raw = ""
            return snapshot(commit: nil)
        case let .char(byte, _):
            // 分隔符被引擎拒收：帧不推进、编码不变，模拟「门闩通过但 process 返回 false」。
            if byte == 0x27, !processesSeparator { return snapshot(commit: nil) }
            generation &+= 1
            composing = true
            raw.append(Character(UnicodeScalar(byte)))
            return snapshot(commit: nil)
        case .enter:
            // 原文提交：`.enter` 把已键入的原始 ASCII 直接上屏（不做中文候选）。
            guard composing else { return snapshot(commit: nil) }
            commitCount += 1
            let committed = raw
            raw = ""
            composing = false
            generation &+= 1
            return snapshot(commit: committed.isEmpty ? nil : committed)
        case .space:
            guard composing else { return snapshot(commit: nil) }
            commitCount += 1
            raw = ""
            guard commitSucceeds else { return snapshot(commit: nil) }
            generation &+= 1
            guard clearsCompositionOnCommit else {
                // 按键被消费、generation 推进，但 marked text 仍在、没有提交文本。
                return snapshot(commit: nil)
            }
            composing = false
            return snapshot(commit: "你")
        default:
            return snapshot(commit: nil)
        }
    }

    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame() }
    func querySlice(expectedGeneration: UInt64, start: UInt32,
                    limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: generation, sessionId: 1, total: 0, actualStart: 0,
                               items: [], hasMore: false)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        frame()
    }
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot { frame() }
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot { frame() }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}

    private func snapshot(commit: String?) -> FrameSnapshot {
        FrameSnapshot(
            generation: generation,
            sessionId: 1,
            preedit: composing ? [PreeditSegment(text: "ni", kind: .pending)] : [],
            candidates: [],
            commit: commit,
            hasMore: false,
            truncated: false,
            persistHint: 0,
            error: nil
        )
    }
}

/// 只记录 `insertText`；不接触真实客户端。
private final class RecordingInsertionClient: NSObject, IMKTextInput {
    private(set) var inserted: [String] = []
    private(set) var marked: [String] = []

    func insertText(_ string: Any!, replacementRange: NSRange) {
        guard let text = string as? String else { return }
        inserted.append(text)
    }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        if let text = string as? String { marked.append(text) }
    }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { NSAttributedString(string: "") }
    func length() -> Int { 0 }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 0, y: 0, width: 1, height: 1)
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.punctuation" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "punctuation-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}


extension PunctuationWidthTests {
    func testConfiguredShiftedAuxiliaryTriggersUseActualProducedByteBeforePunctuation() {
        for key in [UInt8(ascii: ":"), UInt8(ascii: "?")] {
            let text = String(UnicodeScalar(key))
            var queried: [UInt8] = []
            XCTAssertEqual(InputController.acceptedAuxiliaryOrPinyinKey(characters: text, modifiers: [.shift],
                configuredTrigger: key, accepts: { queried.append($0); return true }), key)
            XCTAssertEqual(queried, [key])
            XCTAssertNil(InputController.acceptedAuxiliaryOrPinyinKey(characters: text, modifiers: [.shift],
                configuredTrigger: UInt8(ascii: ";"), accepts: { _ in XCTFail("unconfigured punctuation must not query"); return true }))
            for modifier: NSEvent.ModifierFlags in [.command, .control, .option, .function] {
                XCTAssertNil(InputController.acceptedAuxiliaryOrPinyinKey(characters: text,
                    modifiers: [.shift, modifier], configuredTrigger: key, accepts: { _ in XCTFail("modifier must be handed back"); return true }))
            }
        }
        // A legal double-pinyin semicolon reaches the core even when '/' is the auxiliary trigger.
        XCTAssertEqual(InputController.acceptedAuxiliaryOrPinyinKey(characters: ";", modifiers: [],
            configuredTrigger: UInt8(ascii: "/"), accepts: { $0 == 59 }), 59)
        XCTAssertNil(InputController.acceptedAuxiliaryOrPinyinKey(characters: ";", modifiers: [],
            configuredTrigger: UInt8(ascii: "/"), accepts: { _ in false }))
    }
}
