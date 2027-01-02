// ControllerInputV2Tests.swift
//
// v2 输入链路端到端契约（真实 `InputController.handle` + 伪 IMK 客户端写入）。
//
// 覆盖：
// - `SupplementSpaceDisposition`：focus nil → passThrough；focus 有效但 payload 缺失
//   → consumeAndClear；focus 有效 + stamped payload → submit 同一 payload。
// - 中文模式无 composition 的连续 ASCII 数字 / 千分位 / 日期必须原样上屏，
//   不得丢字，也不得把结构（`,` `-`）转成全角。
// - `Shift+A` 无 composition 直通大写 `A`，`inputMode` 仍为 `.chinese`；
//   有 composition 时进入宿主侧 ASCII marked text，按一次空格确认整段输入。
// - 有 composition 时无 Shift 数字仍然是候选槽位选择（不是上屏数字）。
// - 有候选时 `Shift+[`（真实 `characters == "{"`）输入全角上符号，不展开面板；
//   无 Shift 的 `[` 仍是 expand。
//
// 硬约束：不读写生产 config / 凭据存储；全部使用临时目录里的
// `LingxiConfigurationStore`。

import AppKit
import os

@testable import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
import RustHostBridgeFFI
import XCTest

@MainActor
final class ControllerInputV2Tests: XCTestCase {

    // MARK: - Native editing / shifted punctuation regressions

    func testEmptyCompositionDeletePassesThroughInBothModesWithoutWritesOrEngineCalls() throws {
        for english in [false, true] {
            let h = try makeHarness()
            if english { tapShift(h) }
            XCTAssertEqual(h.controller.inputMode, english ? .english : .chinese)
            let calls = h.backend.events.count
            let marks = h.client.marked.count
            for _ in 0..<5 {
                XCTAssertFalse(h.controller.handle(keyEvent("\u{7f}", keyCode: 51), client: h.client))
            }
            XCTAssertTrue(h.client.inserted.isEmpty, "Delete belongs to the app, including selections/emoji")
            XCTAssertEqual(h.client.marked.count, marks)
            XCTAssertEqual(h.backend.events.count, calls, "An empty Delete must not depend on FFI generation")
        }
    }

    func testCompositionDeleteThenNativeDelete() throws {
        let h = try makeHarness()
        for (text, code) in [("n", 45), ("i", 34)] as [(String, UInt16)] {
            XCTAssertTrue(h.controller.handle(keyEvent(text, keyCode: code), client: h.client))
        }
        for expected in ["n", ""] {
            XCTAssertTrue(h.controller.handle(keyEvent("\u{7f}", keyCode: 51), client: h.client))
            XCTAssertEqual(h.backend.raw, expected)
            XCTAssertEqual(h.client.marked.last, expected)
        }
        let calls = h.backend.events.count
        let marks = h.client.marked.count
        XCTAssertFalse(h.controller.handle(keyEvent("\u{7f}", keyCode: 51), client: h.client))
        XCTAssertEqual(h.backend.events.count, calls)
        XCTAssertEqual(h.client.marked.count, marks)
        XCTAssertTrue(h.client.inserted.isEmpty)
    }

    func testModifiedDeleteAndForwardDeletePassThrough() throws {
        for english in [false, true] {
            let h = try makeHarness()
            if english { tapShift(h) }
            for modifiers: NSEvent.ModifierFlags in [[.command], [.option], [.control], [.function]] {
                XCTAssertFalse(h.controller.handle(keyEvent("\u{7f}", keyCode: 51, modifiers: modifiers), client: h.client))
            }
            XCTAssertFalse(h.controller.handle(keyEvent("\u{f728}", keyCode: 117), client: h.client))
            XCTAssertTrue(h.client.inserted.isEmpty)
        }
    }

    func testEnglishRejectsControlAndFunctionCharactersButAcceptsText() throws {
        let h = try makeHarness()
        tapShift(h)
        for (text, code) in [("\u{7f}", 51), ("\r", 36), ("\t", 48), ("\u{1b}", 53),
                             ("\u{f702}", 123), ("\u{f704}", 122), ("x\u{0}", 0)] as [(String, UInt16)] {
            XCTAssertFalse(h.controller.handle(keyEvent(text, keyCode: code), client: h.client), text.debugDescription)
        }
        XCTAssertTrue(h.client.inserted.isEmpty)
        for text in ["A", " ", "é", "👩🏽‍💻"] {
            XCTAssertTrue(h.controller.handle(keyEvent(text, keyCode: 0), client: h.client))
        }
        XCTAssertEqual(h.client.inserted, ["A", " ", "é", "👩🏽‍💻"])
    }

    func testChineseBackslashAndCurrencyWithSmartPunctuationEnabledAndDisabled() throws {
        for smart in [false, true] {
            for (text, code, ignoring, flags, expected) in [
                ("\\", UInt16(42), "\\", NSEvent.ModifierFlags(), "、"),
                ("$", UInt16(21), "4", NSEvent.ModifierFlags.shift, "￥")
            ] {
                let h = try makeHarness()
                var config = try h.store.load()
                config.smartPunctuationEnabled = smart
                try h.store.save(config)
                h.controller.reloadConfigurationMirrorFromStore()
                XCTAssertTrue(h.controller.handle(keyEvent(text, charactersIgnoringModifiers: ignoring,
                                                          keyCode: code, modifiers: flags), client: h.client))
                XCTAssertEqual(h.client.inserted, [expected])
            }
        }
    }

    func testASCIIEnglishCandidatePeriodStaysMarkedAndContinuesAsFilename() throws {
        let h = try makeHarness(backendCandidates: ["Claude"])
        for (text, code) in zip(Array("claude"), [8, 0, 2, 2, 1, 37]) {
            XCTAssertTrue(h.controller.handle(keyEvent(String(text), keyCode: UInt16(code)), client: h.client))
        }
        XCTAssertTrue(h.controller.handle(keyEvent(".", keyCode: 47), client: h.client))
        XCTAssertEqual(h.client.marked.last, "claude.")
        XCTAssertTrue(h.client.inserted.isEmpty)

        for (text, code) in [("m", 46), ("d", 2)] {
            XCTAssertTrue(h.controller.handle(keyEvent(text, keyCode: UInt16(code)), client: h.client))
        }
        XCTAssertEqual(h.client.marked.last, "claude.md")
        XCTAssertTrue(h.client.inserted.isEmpty)
        XCTAssertEqual(h.backend.raw, "", "Filename continuation must bypass Rust composition")

        XCTAssertFalse(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertEqual(h.client.inserted, ["claude.md"])
        XCTAssertEqual(h.backend.raw, "", "The mixed state resets the Rust composition before host overlay input")
    }

    func testMixedASCIIEnterCommitsWithoutForwardingNewline() throws {
        let h = try makeHarness(backendCandidates: ["Claude"])
        for (text, code) in zip(Array("claude"), [8, 0, 2, 2, 1, 37]) {
            XCTAssertTrue(h.controller.handle(keyEvent(String(text), keyCode: UInt16(code)), client: h.client))
        }
        XCTAssertTrue(h.controller.handle(keyEvent(".", keyCode: 47), client: h.client))
        for (text, code) in [("m", 46), ("d", 2)] {
            XCTAssertTrue(h.controller.handle(keyEvent(text, keyCode: UInt16(code)), client: h.client))
        }

        XCTAssertTrue(h.controller.handle(keyEvent("\r", keyCode: 36), client: h.client))
        XCTAssertEqual(h.client.inserted, ["claude.md"])
        XCTAssertEqual(h.client.marked.last, "claude.md")
    }

    /// `@` 已把本地部分上屏后，`.` 开启的混合 ASCII 组合只能包含未上屏的按键，
    /// 否则回车会再次提交 `zhangsan@`，得到 `zhangsan@zhangsan@example.com`。
    func testEmailDomainPeriodDoesNotRepeatCommittedLocalPart() throws {
        let h = try makeHarness(backendCandidates: ["走过"])
        func type(_ text: String) {
            for character in text {
                XCTAssertTrue(h.controller.handle(keyEvent(String(character), keyCode: 0), client: h.client))
            }
        }
        type("zhangsan")
        XCTAssertTrue(h.controller.handle(keyEvent("@", charactersIgnoringModifiers: "2", keyCode: 19,
                                                   modifiers: .shift), client: h.client))
        type("example")
        XCTAssertTrue(h.controller.handle(keyEvent(".", keyCode: 47), client: h.client))
        XCTAssertEqual(h.client.marked.last, "example.")
        type("com")
        XCTAssertTrue(h.controller.handle(keyEvent("\r", keyCode: 36), client: h.client))
        XCTAssertEqual(h.client.inserted.joined(), "zhangsan@example.com")
    }

    func testURLHostPeriodDoesNotRepeatCommittedScheme() throws {
        let h = try makeHarness(backendCandidates: ["你"])
        for character in "https://www.example.com" {
            let text = String(character)
            let keyCode: UInt16 = text == ":" ? 41 : text == "/" ? 44 : text == "." ? 47 : 0
            let flags: NSEvent.ModifierFlags = text == ":" ? .shift : []
            XCTAssertTrue(h.controller.handle(keyEvent(text, charactersIgnoringModifiers: text == ":" ? ";" : text,
                                                       keyCode: keyCode, modifiers: flags), client: h.client))
        }
        XCTAssertTrue(h.controller.handle(keyEvent("\r", keyCode: 36), client: h.client))
        XCTAssertEqual(h.client.inserted.joined(), "https://www.example.com")
    }

    func testASCIIEnglishCandidatePeriodFallsBackToChinesePeriod() throws {
        let h = try makeHarness(backendCandidates: ["Claude"])
        for (text, code) in zip(Array("claude"), [8, 0, 2, 2, 1, 37]) {
            XCTAssertTrue(h.controller.handle(keyEvent(String(text), keyCode: UInt16(code)), client: h.client))
        }
        XCTAssertTrue(h.controller.handle(keyEvent(".", keyCode: 47), client: h.client))
        XCTAssertEqual(h.client.marked.last, "claude.")

        XCTAssertFalse(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertEqual(h.client.inserted, ["claude。"])
    }
    func testAnyCompositionPeriodStaysMarkedAndContinuesAsASCII() throws {
        let h = try makeHarness(backendCandidates: ["好"])
        for (text, code) in [("h", 4), ("a", 0), ("o", 1)] {
            XCTAssertTrue(h.controller.handle(keyEvent(text, keyCode: UInt16(code)), client: h.client))
        }
        XCTAssertTrue(h.controller.handle(keyEvent(".", keyCode: 47), client: h.client))
        XCTAssertTrue(h.client.inserted.isEmpty, "Punctuation must remain marked while composition is active")
        XCTAssertEqual(h.client.marked.last, "hao.")

        XCTAssertTrue(h.controller.handle(keyEvent("m", keyCode: 46), client: h.client))
        XCTAssertEqual(h.client.marked.last, "hao.m")
        XCTAssertTrue(h.client.inserted.isEmpty)
        XCTAssertEqual(h.backend.raw, "", "ASCII continuation must bypass Rust composition")
    }

    func testSlashAndApostropheAlsoStayMarkedDuringComposition() throws {
        for (separator, keyCode) in [("/", UInt16(44)), ("'", UInt16(39))] {
            let h = try makeHarness(backendCandidates: ["你"])
            XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
            XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
            XCTAssertTrue(h.controller.handle(keyEvent(separator, keyCode: keyCode), client: h.client))
            XCTAssertEqual(h.client.marked.last, "ni" + separator)
            XCTAssertTrue(h.client.inserted.isEmpty)

            XCTAssertTrue(h.controller.handle(keyEvent("x", keyCode: 7), client: h.client))
            XCTAssertEqual(h.client.marked.last, "ni" + separator + "x")
            XCTAssertTrue(h.client.inserted.isEmpty)
            XCTAssertEqual(h.backend.raw, "", "QuanPin mixed ASCII must continue to reset Rust composition")
        }
    }

    func testXiaoheApostropheUsesRustDisplayCandidatesAndRawEnterThroughController() throws {
        let (controller, client, panel, directory) = try makeRealFFIHarness(inputScheme: "xiaohe")
        defer { try? FileManager.default.removeItem(at: directory) }

        for (text, keyCode) in [("n", 45), ("i", 34), ("'", 39), ("h", 4), ("c", 8)] as [(String, UInt16)] {
            XCTAssertTrue(controller.handle(keyEvent(text, keyCode: keyCode), client: client))
        }

        let frame = try XCTUnwrap(MainActor.assumeIsolated { panel.currentFrame })
        XCTAssertEqual(frame.rawComposition, "ni'hc", "Apostrophe and both syllables must remain in Rust")
        XCTAssertEqual(frame.markedText, "ni'hao")
        XCTAssertEqual(frame.panelEchoText, "ni'hao")
        XCTAssertEqual(client.marked.last, "ni'hao")
        XCTAssertTrue(frame.candidates.contains { $0.text == "你好" })

        XCTAssertTrue(controller.handle(keyEvent("\r", keyCode: 36), client: client))
        XCTAssertEqual(client.inserted, ["ni'hc"], "Enter must commit raw keys, not display pinyin")
    }

    func testPreferredWubiWithoutTableUsesXiaoheApostropheRoute() throws {
        let (controller, client, panel, directory) = try makeRealFFIHarness(
            inputScheme: "xiaohe", prefersWubi: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (text, keyCode) in [("n", 45), ("i", 34), ("'", 39), ("h", 4), ("c", 8)] as [(String, UInt16)] {
            XCTAssertTrue(controller.handle(keyEvent(text, keyCode: keyCode), client: client))
        }
        XCTAssertEqual(controller.wubiFallbackReason, .tableUnavailable)
        XCTAssertEqual(MainActor.assumeIsolated { panel.currentFrame?.rawComposition }, "ni'hc")
        XCTAssertTrue(client.inserted.isEmpty)
    }

    func testSelectingXiaoheSuppressesOldWubiFallbackWarning() throws {
        let (controller, client, _, directory) = try makeRealFFIHarness(prefersWubi: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let note = "Dictionary status"
        XCTAssertTrue(controller.handle(keyEvent("n", keyCode: 45), client: client))
        XCTAssertEqual(controller.wubiFallbackReason, .tableUnavailable)
        XCTAssertTrue(controller.dictionaryAvailabilityStatus(note).contains("没有可用的五笔 86 码表"))

        try controller.applySettings(scheme: "xiaohe", jianpin: false)
        XCTAssertEqual(controller.config.inputScheme, "xiaohe")
        XCTAssertFalse(controller.isWubiActive)
        XCTAssertEqual(controller.dictionaryAvailabilityStatus(note), note)
    }

    func testXiaoheApostropheRouteWorksAfterEscape() throws {
        let (controller, client, panel, directory) = try makeRealFFIHarness(inputScheme: "xiaohe")
        defer { try? FileManager.default.removeItem(at: directory) }

        for (text, keyCode) in [("n", 45), ("i", 34)] as [(String, UInt16)] {
            XCTAssertTrue(controller.handle(keyEvent(text, keyCode: keyCode), client: client))
        }
        XCTAssertTrue(controller.handle(keyEvent("\u{1b}", keyCode: 53), client: client))

        for (text, keyCode) in [("n", 45), ("i", 34), ("'", 39), ("h", 4), ("c", 8)] as [(String, UInt16)] {
            XCTAssertTrue(controller.handle(keyEvent(text, keyCode: keyCode), client: client))
        }
        let frame = try XCTUnwrap(MainActor.assumeIsolated { panel.currentFrame })
        XCTAssertEqual(frame.rawComposition, "ni'hc")
        XCTAssertEqual(client.marked.last, "ni'hao")
    }

    func testXiaoheApostropheWithoutCompositionMatchesQuanPinPunctuationRoute() throws {
        let xiaohe = try makeHarness()
        try xiaohe.controller.applySettings(scheme: "xiaohe", jianpin: true)
        let quanpin = try makeHarness()

        XCTAssertTrue(xiaohe.controller.handle(keyEvent("'", keyCode: 39), client: xiaohe.client))
        XCTAssertTrue(quanpin.controller.handle(keyEvent("'", keyCode: 39), client: quanpin.client))
        XCTAssertEqual(xiaohe.client.inserted, quanpin.client.inserted)
        XCTAssertEqual(xiaohe.backend.raw, "")
    }

    func testXiaohePeriodAndSlashStillUseMixedASCIIComposition() throws {
        for (separator, keyCode) in [(".", UInt16(47)), ("/", UInt16(44))] {
            let h = try makeHarness(backendCandidates: ["你"])
            try h.controller.applySettings(scheme: "xiaohe", jianpin: true)
            for (text, code) in [("n", 45), ("i", 34)] as [(String, UInt16)] {
                XCTAssertTrue(h.controller.handle(keyEvent(text, keyCode: code), client: h.client))
            }
            XCTAssertTrue(h.controller.handle(keyEvent(separator, keyCode: keyCode), client: h.client))
            XCTAssertTrue(h.controller.handle(keyEvent("x", keyCode: 7), client: h.client))
            XCTAssertEqual(h.client.marked.last, "ni" + separator + "x")
            XCTAssertEqual(h.backend.raw, "")
        }
    }

    func testXiaoheApostropheInEnglishModeStaysASCII() throws {
        let h = try makeHarness()
        try h.controller.applySettings(scheme: "xiaohe", jianpin: true)
        tapShift(h)

        XCTAssertTrue(h.controller.handle(keyEvent("'", keyCode: 39), client: h.client))
        XCTAssertEqual(h.client.inserted, ["'"])
        XCTAssertEqual(h.backend.raw, "")
    }

    func testMixedASCIICompositionIsClearedAtSessionBoundary() throws {
        let h = try makeHarness(backendCandidates: ["Claude"])
        for (text, code) in zip(Array("claude"), [8, 0, 2, 2, 1, 37]) {
            XCTAssertTrue(h.controller.handle(keyEvent(String(text), keyCode: UInt16(code)), client: h.client))
        }
        XCTAssertTrue(h.controller.handle(keyEvent(".", keyCode: 47), client: h.client))
        XCTAssertEqual(h.client.marked.last, "claude.")

        h.controller.deactivateServer(h.client)
        h.controller.activateServer(h.client)
        XCTAssertTrue(h.controller.handle(keyEvent("m", keyCode: 46), client: h.client))
        XCTAssertEqual(h.client.marked.last, "m")
        XCTAssertEqual(h.backend.raw, "m")
    }
    func testMixedASCIICompositionHandlesBackspaceAndEscape() throws {
        let h = try makeHarness(backendCandidates: ["Claude"])
        for (text, code) in zip(Array("claude"), [8, 0, 2, 2, 1, 37]) {
            XCTAssertTrue(h.controller.handle(keyEvent(String(text), keyCode: UInt16(code)), client: h.client))
        }
        XCTAssertTrue(h.controller.handle(keyEvent(".", keyCode: 47), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("m", keyCode: 46), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("\u{7f}", keyCode: 51), client: h.client))
        XCTAssertEqual(h.client.marked.last, "claude.")

        XCTAssertTrue(h.controller.handle(keyEvent("\u{1b}", keyCode: 53), client: h.client))
        XCTAssertEqual(h.client.marked.last, "")
        XCTAssertTrue(h.client.inserted.isEmpty)
    }
    func testBackslashAfterCompositionCommitsCandidateBeforeDunhao() throws {
        let h = try makeHarness()
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("\\", keyCode: 42), client: h.client))
        XCTAssertEqual(h.client.inserted, ["你", "、"], "Ordinary pinyin is not a filesystem path")
        XCTAssertEqual(h.backend.raw, "")
    }

    func testCurrencyDuringCompositionCommitsCandidate() throws {
        let h = try makeHarness()
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("$", charactersIgnoringModifiers: "4", keyCode: 21,
                                                   modifiers: [.shift]), client: h.client))
        XCTAssertEqual(h.client.inserted, ["你", "￥"])
    }

    func testBackslashAndCurrencyRemainAsciiInHalfwidthAndEnglish() throws {
        for english in [false, true] {
            let h = try makeHarness()
            try h.controller.applyInputModeSettings(switchKey: .shift, chinesePunctuation: .halfwidth,
                                                   englishPunctuation: .halfwidth)
            if english { tapShift(h) }
            XCTAssertTrue(h.controller.handle(keyEvent("\\", keyCode: 42), client: h.client))
            XCTAssertTrue(h.controller.handle(keyEvent("$", charactersIgnoringModifiers: "4", keyCode: 21,
                                                       modifiers: [.shift]), client: h.client))
            XCTAssertEqual(h.client.inserted, ["\\", "$"])
        }
    }

    func testBackslashInEstablishedPathStaysAscii() throws {
        let h = try makeHarness()
        for (text, code) in [("/", 44), ("a", 0), ("\\", 42)] as [(String, UInt16)] {
            XCTAssertTrue(h.controller.handle(keyEvent(text, keyCode: code), client: h.client))
        }
        XCTAssertEqual(h.client.inserted.joined(), "/a\\")
    }

    func testShiftChordsDoNotSwitchModeOnRelease() throws {
        for (text, code, ignoring, expected) in [("$", UInt16(21), "4", "￥"), ("A", 0, "a", "A")] {
            let h = try makeHarness()
            XCTAssertFalse(h.controller.handle(flagsEvent([.shift], timestamp: 100), client: h.client))
            XCTAssertTrue(h.controller.handle(keyEvent(text, charactersIgnoringModifiers: ignoring,
                                                       keyCode: code, modifiers: [.shift]), client: h.client))
            XCTAssertFalse(h.controller.handle(flagsEvent([], timestamp: 100.1), client: h.client))
            if text == "A" {
                XCTAssertTrue(h.client.inserted.isEmpty, "Shift 字母保持 marked，不应直接上屏")
                XCTAssertEqual(h.client.marked.last, "A")
            } else {
                XCTAssertEqual(h.client.inserted, [expected])
            }
            XCTAssertEqual(h.controller.inputMode, .chinese)
        }
    }

    func testModifierChordCannotBecomeTapWhenOtherModifierReleasedFirst() throws {
        let h = try makeHarness()
        for (flags, time) in [(NSEvent.ModifierFlags.shift, 100.0), ([.shift, .control], 100.02),
                              ([.shift], 100.04), ([], 100.1)] {
            _ = h.controller.handle(flagsEvent(flags, timestamp: time), client: h.client)
        }
        XCTAssertEqual(h.controller.inputMode, .chinese)
        tapShift(h)
        XCTAssertEqual(h.controller.inputMode, .english, "A genuine independent tap still switches")
    }

    func testActivationDiscardsUnfinishedShiftTap() throws {
        let h = try makeHarness()
        _ = h.controller.handle(flagsEvent([.shift], timestamp: 100), client: h.client)
        h.controller.activateServer(h.client)
        _ = h.controller.handle(flagsEvent([], timestamp: 100.1), client: h.client)
        XCTAssertEqual(h.controller.inputMode, .chinese)
    }

    func testEmptyDeleteWithRealFFIStillPassesThroughWithoutWrites() throws {
        let (controller, client, _, directory) = try makeRealFFIHarness()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertFalse(controller.handle(keyEvent("\u{7f}", keyCode: 51), client: client))
        XCTAssertTrue(client.inserted.isEmpty)
        XCTAssertTrue(client.marked.isEmpty)
    }

    // MARK: - 空组合的编辑键必须交还应用（回车换行 / 空格 / Esc）

    /// 空组合回车（含小键盘回车）必须交还应用，让宿主插入换行。
    ///
    /// 回归：引擎对空组合的 Enter 不提交任何内容，但 FFI 的 `handle_key` 仍无条件推进
    /// generation（core/crates/ffi/src/host.rs），宿主据此判定「按键已被消费」→ 回车
    /// 被吞，应用里无法换行。与 Delete 键同源（a2e9227）。
    func testEmptyReturnPassesThroughWithoutWritesAndWithoutReachingFFI() throws {
        let h = try makeHarness()
        for keyCode in [UInt16(36), UInt16(76)] {
            let processes = h.backend.events.filter { $0 == "process" }.count
            XCTAssertFalse(h.controller.handle(keyEvent("\r", keyCode: keyCode), client: h.client),
                           "空组合回车必须交还应用（keyCode \(keyCode)）")
            XCTAssertTrue(h.client.inserted.isEmpty)
            XCTAssertTrue(h.client.marked.isEmpty)
            XCTAssertEqual(h.backend.events.filter { $0 == "process" }.count, processes,
                           "空组合回车不得进 FFI（keyCode \(keyCode)）")
        }
    }

    /// 空组合空格必须交还应用：引擎对空组合 Space（`select(0)` 越界）是 no-op，
    /// 但 FFI 仍推进 generation → 会被判为已消费而吞键。
    func testEmptySpacePassesThroughWithoutWritesAndWithoutReachingFFI() throws {
        let h = try makeHarness()
        let processes = h.backend.events.filter { $0 == "process" }.count
        XCTAssertFalse(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertTrue(h.client.inserted.isEmpty)
        XCTAssertTrue(h.client.marked.isEmpty)
        XCTAssertEqual(h.backend.events.filter { $0 == "process" }.count, processes,
                       "空组合空格不得进 FFI")
    }

    func testApplyingWubiWaitsForCurrentCompositionAndPreservesFallbackPreference() throws {
        let h = try makeHarness()
        h.backend.wubiReady = true
        try MainActor.assumeIsolated {
            try h.controller.applySettings(scheme: "xiaohe", jianpin: false)
        }
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        try MainActor.assumeIsolated {
            try h.controller.applySettings(scheme: "wubi", jianpin: false)
        }
        XCTAssertFalse(h.controller.isWubiActive)
        XCTAssertEqual(h.backend.raw, "n")
        XCTAssertEqual(try h.store.load().inputScheme, "wubi")
        XCTAssertEqual(try h.store.load().wubiFallbackScheme, "xiaohe")

        XCTAssertTrue(h.controller.handle(keyEvent("\r", keyCode: 36), client: h.client))
        XCTAssertEqual(h.client.inserted, ["n"])
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        XCTAssertTrue(h.controller.isWubiActive)
        XCTAssertEqual(h.backend.raw, "a")
    }

    func testWubiOverflowAndZAreConsumedWithoutChangingComposition() throws {
        let h = try makeHarness()
        h.backend.wubiReady = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        for (text, code) in [("a", 0), ("b", 11), ("c", 8), ("d", 2)] as [(String, UInt16)] {
            XCTAssertTrue(h.controller.handle(keyEvent(text, keyCode: code), client: h.client))
        }
        XCTAssertTrue(h.controller.isWubiActive)
        let marked = h.client.marked
        XCTAssertTrue(h.controller.handle(keyEvent("e", keyCode: 14), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("z", keyCode: 6), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertEqual(h.backend.raw, "abcd")
        XCTAssertEqual(h.client.marked, marked)
        XCTAssertTrue(h.client.inserted.isEmpty, "Space cannot fall back to hidden engine candidates")
    }

    func testWubiSpaceUsesVisibleIdentityAndRejectsAheadOfPanelBackend() throws {
        for stale in [false, true] {
            let h = try makeHarness(backendCandidates: ["你"], backendEmitsSlices: true)
            h.backend.wubiReady = true
            var stored = try h.store.load()
            stored.inputScheme = "wubi"
            try h.store.save(stored)
            h.controller.reloadConfigurationMirrorFromStore()
            XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
            let frame = try XCTUnwrap(MainActor.assumeIsolated { h.panel.currentFrame })
            XCTAssertNotNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })
            if stale { h.backend.advanceGeneration() }
            XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
            XCTAssertEqual(h.backend.checkedSelectionGeneration, frame.generation)
            XCTAssertEqual(h.client.inserted, stale ? [] : ["你"])
        }
    }

    func testWubiLearningToggleRepaintsBeforeNextKeyAndRejectsOldPayload() throws {
        let h = try makeHarness(backendCandidates: ["你"], backendEmitsSlices: true)
        h.backend.wubiReady = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        let old = try XCTUnwrap(MainActor.assumeIsolated { h.panel.visibleSelectionPayload(forSlot: 0) })
        XCTAssertEqual(h.backend.learningFrameReads, 0)
        let markedBefore = h.client.marked

        stored.learningPaused = true
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        let fresh = try XCTUnwrap(MainActor.assumeIsolated { h.panel.visibleSelectionPayload(forSlot: 0) })
        XCTAssertNotEqual(fresh.generation, old.generation)
        XCTAssertEqual(h.backend.learningFrameReads, 1)
        XCTAssertEqual(h.client.marked, markedBefore)
        XCTAssertTrue(h.controller.selectCandidate(payload: old))
        XCTAssertNil(h.backend.checkedSelectionGeneration)
        XCTAssertTrue(h.controller.selectCandidate(payload: fresh))
        XCTAssertEqual(h.backend.checkedSelectionGeneration, fresh.generation)
        XCTAssertEqual(h.client.inserted, ["你"])
        XCTAssertEqual(h.backend.learningFrameReads, 1)
    }

    func testWubiSpaceConsumesIdentityRevokedByPreSelectionPrivacyRefresh() throws {
        let secure = OSAllocatedUnfairLock(initialState: false)
        let h = try makeHarness(backendCandidates: ["你"], backendEmitsSlices: true,
                                secureInputProvider: { secure.withLock { $0 } })
        h.backend.wubiReady = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        XCTAssertNotNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })

        secure.withLock { $0 = true }
        XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertEqual(h.backend.learningFrameReads, 1)
        XCTAssertNil(h.backend.checkedSelectionGeneration)
        XCTAssertNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })
        XCTAssertTrue(h.client.inserted.isEmpty)
        XCTAssertEqual(h.backend.raw, "a")
    }

    func testWubiPrivacyRefreshInsideApplyOnlyPaintsRefreshedFrame() throws {
        let h = try makeHarness(backendCandidates: ["password"], backendEmitsSlices: true)
        h.backend.wubiReady = true
        h.backend.learningRefreshCommit = "must not be inserted"
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        XCTAssertEqual(h.backend.learningFrameReads, 1)
        XCTAssertEqual(h.backend.learningFlags.last, false)
        XCTAssertTrue(h.client.inserted.isEmpty)
        let displayed = try XCTUnwrap(MainActor.assumeIsolated { h.panel.currentFrame })
        XCTAssertEqual(displayed.generation, h.backend.learningFrameGeneration)
    }

    func testWubiSecureEntryRevokesSelectionWithLearningAlreadyPaused() throws {
        let secure = OSAllocatedUnfairLock(initialState: false)
        let h = try makeHarness(backendCandidates: ["你"], backendEmitsSlices: true,
                                secureInputProvider: { secure.withLock { $0 } })
        h.backend.wubiReady = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        stored.learningPaused = true
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        let old = try XCTUnwrap(MainActor.assumeIsolated { h.panel.visibleSelectionPayload(forSlot: 0) })
        let reads = h.backend.learningFrameReads
        secure.withLock { $0 = true }

        XCTAssertTrue(h.controller.selectCandidate(payload: old))
        XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })
        XCTAssertNil(h.backend.checkedSelectionGeneration)
        XCTAssertEqual(h.backend.learningFrameReads, reads)
        XCTAssertEqual(h.backend.raw, "a")
        XCTAssertTrue(h.client.inserted.isEmpty)
    }

    func testWubiFirstSecureShortcutHidesCandidatesBeforePassingThrough() throws {
        let secure = OSAllocatedUnfairLock(initialState: false)
        let h = try makeHarness(backendCandidates: ["你"], backendEmitsSlices: true,
                                secureInputProvider: { secure.withLock { $0 } })
        h.backend.wubiReady = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        stored.learningPaused = true
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        XCTAssertNotNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })

        secure.withLock { $0 = true }
        XCTAssertFalse(h.controller.handle(keyEvent("c", keyCode: 8, modifiers: [.command]), client: h.client))
        XCTAssertNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })
        XCTAssertNil(h.backend.checkedSelectionGeneration)
        XCTAssertTrue(h.client.inserted.isEmpty)
    }

    func testWubiFirstSecureManualShortcutHidesCandidatesBeforePassingThrough() throws {
        let secure = OSAllocatedUnfairLock(initialState: false)
        let h = try makeHarness(backendCandidates: ["你"], backendEmitsSlices: true,
                                secureInputProvider: { secure.withLock { $0 } })
        h.backend.wubiReady = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        stored.learningPaused = true
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        XCTAssertNotNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })

        secure.withLock { $0 = true }
        XCTAssertFalse(h.controller.handle(flagsEvent(.control, timestamp: 1), client: h.client))
        XCTAssertFalse(h.controller.handle(keyEvent("/", keyCode: 44, modifiers: [.control]), client: h.client))
        XCTAssertFalse(h.controller.handle(flagsEvent([], timestamp: 1.1), client: h.client))
        XCTAssertNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })
        XCTAssertNil(h.backend.checkedSelectionGeneration)
        XCTAssertTrue(h.client.inserted.isEmpty)
    }

    func testWubiInsertTextReentryCannotRepaintAfterSameGenerationRevocation() throws {
        let secure = OSAllocatedUnfairLock(initialState: false)
        let h = try makeHarness(backendCandidates: ["你"], backendEmitsSlices: true,
                                secureInputProvider: { secure.withLock { $0 } })
        h.backend.wubiReady = true
        h.backend.retainsCompositionAfterSelection = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        stored.learningPaused = true
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        let old = try XCTUnwrap(MainActor.assumeIsolated { h.panel.visibleSelectionPayload(forSlot: 0) })
        let markedBefore = h.client.marked
        let readsBefore = h.backend.learningFrameReads
        h.client.onNextInsertText = {
            secure.withLock { $0 = true }
            XCTAssertTrue(h.controller.selectCandidate(payload: old))
            XCTAssertNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })
        }

        XCTAssertTrue(h.controller.selectCandidate(payload: old))
        XCTAssertNil(MainActor.assumeIsolated { h.panel.visibleSnapshot })
        XCTAssertEqual(h.backend.learningFrameReads, readsBefore)
        XCTAssertEqual(h.client.marked, markedBefore)
        XCTAssertEqual(h.client.inserted, ["你"])
    }

    func testWubiReentrantMarkedTextKeepsNewerPrivacyFrameWithoutReplayingCommit() throws {
        let h = try makeHarness(backendCandidates: ["你"], backendEmitsSlices: true)
        h.backend.wubiReady = true
        h.backend.retainsCompositionAfterSelection = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        let old = try XCTUnwrap(MainActor.assumeIsolated { h.panel.visibleSelectionPayload(forSlot: 0) })
        stored.learningPaused = true
        try h.store.save(stored)
        h.backend.learningRefreshCommit = "你"
        var refreshedGeneration: UInt64?
        h.client.onNextMarkedText = {
            h.controller.reloadConfigurationMirrorFromStore()
            refreshedGeneration = MainActor.assumeIsolated { h.panel.visibleSnapshot?.generation }
        }

        XCTAssertTrue(h.controller.selectCandidate(payload: old))
        let fresh = try XCTUnwrap(MainActor.assumeIsolated { h.panel.visibleSelectionPayload(forSlot: 0) })
        XCTAssertEqual(fresh.generation, try XCTUnwrap(refreshedGeneration))
        XCTAssertEqual(fresh.generation, h.backend.learningFrameGeneration)
        XCTAssertGreaterThan(fresh.generation, old.generation + 1)
        XCTAssertEqual(h.client.inserted, ["你"])
    }

    func testIssuedTranslationPlanCannotReplayAfterWubiRoundTrip() throws {
        let h = try makeHarness()
        let target = HostExecutionContext.shared.sync { h.controller.utilityTargetToken(h.client) }
        let plan = try JSONDecoder().decode(UtilityFrameSnapshot.self, from: Data("""
        {"version":1,"revision":1,"mode":"closed","query":"","items":[],"has_more":false,
         "requested_item_ids":[],"commit_plan":{"id":4,"target_token":\(target),"text":"late",
         "origin":"translation","format":"preserve"}}
        """.utf8))
        h.controller.utilityFrameSnapshot = plan
        h.backend.wubiReady = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        _ = h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client)
        XCTAssertTrue(h.controller.isWubiActive)
        XCTAssertNil(h.controller.utilityFrameSnapshot)
        h.backend.wubiReady = false
        _ = h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client)
        XCTAssertFalse(h.controller.isWubiActive)
        h.controller.utilityFrameSnapshot = plan
        h.controller.applyUtilityState(client: h.client)
        XCTAssertTrue(h.client.inserted.isEmpty)
    }

    func testWubiReadinessLossDiscardsShiftEnglishAndReportsTableStatus() throws {
        let h = try makeHarness()
        h.backend.wubiReady = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()

        XCTAssertTrue(h.controller.handle(keyEvent("A", charactersIgnoringModifiers: "a", keyCode: 0,
                                                    modifiers: [.shift]), client: h.client))
        XCTAssertTrue(h.controller.isWubiActive)
        XCTAssertEqual(h.client.marked.last, "A")
        XCTAssertEqual(h.controller.dictionaryAvailabilityStatus("词库可用。"), "词库可用。")

        h.backend.wubiReady = false
        _ = h.controller.handle(keyEvent("b", keyCode: 11), client: h.client)
        XCTAssertFalse(h.controller.isWubiActive)
        XCTAssertFalse(h.client.marked.last?.contains("A") ?? false, "Old Shift-English text must not reappear")
        XCTAssertEqual(h.controller.dictionaryAvailabilityStatus("词库可用。"),
                       "词库可用。 五笔 86 状态：没有可用的五笔 86 码表，请检查词库管理。")
        _ = h.controller.handle(keyEvent("\r", keyCode: 36), client: h.client)
        XCTAssertFalse(h.client.inserted.joined().contains("A"), "Old Shift-English text must not commit")
        XCTAssertEqual(try h.store.load().inputScheme, "wubi")
    }

    func testWubiShiftEnglishVisibleNumberCommits() throws {
        let h = try makeHarness()
        h.backend.wubiReady = true
        var stored = try h.store.load()
        stored.inputScheme = "wubi"
        try h.store.save(stored)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.handle(keyEvent("A", charactersIgnoringModifiers: "a", keyCode: 0,
                                                    modifiers: [.shift]), client: h.client))
        XCTAssertTrue(h.controller.isWubiActive)
        XCTAssertTrue(h.controller.handle(keyEvent("1", keyCode: 18), client: h.client))
        XCTAssertEqual(h.client.inserted, ["A"])
    }

    func testEmptyEscapePassesThroughWithoutWritesAndWithoutReachingFFI() throws {
        let h = try makeHarness()
        let processes = h.backend.events.filter { $0 == "process" }.count
        XCTAssertFalse(h.controller.handle(keyEvent("\u{1b}", keyCode: 53), client: h.client))
        XCTAssertTrue(h.client.inserted.isEmpty)
        XCTAssertTrue(h.client.marked.isEmpty)
        XCTAssertEqual(h.backend.events.filter { $0 == "process" }.count, processes,
                       "空组合 Esc 不得进 FFI")
    }

    /// 有组合时回车归引擎：上屏原始字母，**不**插入换行（spec §5.3 / §7.4）。
    func testReturnWithCompositionCommitsRawInputWithoutNewline() throws {
        let h = try makeHarness()
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
        XCTAssertEqual(h.backend.raw, "ni")
        XCTAssertTrue(h.controller.handle(keyEvent("\r", keyCode: 36), client: h.client))
        XCTAssertEqual(h.client.inserted, ["ni"])
        XCTAssertFalse(h.client.inserted.contains("\n"), "有组合的回车不得插入换行")
    }

    /// 真实 FFI：空组合回车 / 空格 / Esc 仍须交还应用（端到端，不只是 mock）。
    func testEmptyEditingKeysWithRealFFIStillPassThroughWithoutWrites() throws {
        let (controller, client, _, directory) = try makeRealFFIHarness()
        defer { try? FileManager.default.removeItem(at: directory) }
        for (characters, keyCode) in [("\r", UInt16(36)), ("\r", UInt16(76)), (" ", UInt16(49)),
                                      ("\u{1b}", UInt16(53))] {
            XCTAssertFalse(controller.handle(keyEvent(characters, keyCode: keyCode), client: client),
                           "空组合编辑键必须交还应用（keyCode \(keyCode)）")
        }
        XCTAssertTrue(client.inserted.isEmpty)
        XCTAssertTrue(client.marked.isEmpty)
    }

    /// 真实 FFI：有组合时回车上屏原始字母，不插入换行。
    func testReturnWithCompositionAndRealFFICommitsRawInput() throws {
        let (controller, client, _, directory) = try makeRealFFIHarness()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(controller.handle(keyEvent("n", keyCode: 45), client: client))
        XCTAssertTrue(controller.handle(keyEvent("i", keyCode: 34), client: client))
        XCTAssertTrue(controller.handle(keyEvent("\r", keyCode: 36), client: client))
        XCTAssertEqual(client.inserted, ["ni"])
        XCTAssertFalse(client.inserted.contains("\n"))
    }

    /// 真实 FFI harness：真实 `RustFFIBackend` + 真实 `RustHostBridge`。
    private func makeRealFFIHarness(
        inputScheme: String = "quanpin", prefersWubi: Bool = false
    ) throws -> (InputController, RecordingInsertionClient, CandidatePanelController, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let scheme = try XCTUnwrap(InputController.schemeCode(for: inputScheme))
        let config = HostConfig(dictPath: root.appendingPathComponent("core/assets/sample/sample.tsv").path,
                                learnDir: directory.path, pageSize: 45, scheme: scheme)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue,
                                    backend: try RustFFIBackend(config: config))
        let client = RecordingInsertionClient()
        let panel = CandidatePanelController(presentation: .offscreen)
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        var stored = LingxiConfiguration.default
        stored.inputScheme = prefersWubi ? "wubi" : inputScheme
        if prefersWubi { stored.lastSuccessfulNonWubiScheme = inputScheme }
        try store.save(stored)
        let controller = InputController(bridge: bridge, panel: panel, client: client, configStore: store)
        return (controller, client, panel, directory)
    }

    private func tapShift(_ h: Harness) {
        _ = h.controller.handle(flagsEvent([.shift], timestamp: 200), client: h.client)
        _ = h.controller.handle(flagsEvent([], timestamp: 200.1), client: h.client)
    }

    private func flagsEvent(_ modifiers: NSEvent.ModifierFlags, timestamp: TimeInterval) -> NSEvent {
        NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: modifiers, timestamp: timestamp,
                        windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: 56)!
    }

    // MARK: - SupplementSpaceDisposition

    func testSupplementSpaceDispositionPassesThroughWithoutFocus() {
        XCTAssertEqual(
            InputController.supplementSpaceDisposition(focus: nil, payload: nil),
            .passThrough
        )
        // focus 为 nil 时即使有 payload 也不属于 L2 域。
        XCTAssertEqual(
            InputController.supplementSpaceDisposition(focus: nil, payload: Self.stampedPayload()),
            .passThrough
        )
    }

    func testSupplementSpaceDispositionConsumesAndClearsStalePayload() {
        XCTAssertEqual(
            InputController.supplementSpaceDisposition(focus: 3, payload: nil),
            .consumeAndClear
        )
        XCTAssertEqual(
            InputController.supplementSpaceDisposition(focus: 0, payload: nil),
            .consumeAndClear,
            "focus == 0 也是有效槽位，不能当成 nil"
        )
    }

    func testSupplementSpaceDispositionSubmitsExactStampedPayload() {
        let payload = Self.stampedPayload()
        XCTAssertEqual(
            InputController.supplementSpaceDisposition(focus: 2, payload: payload),
            .submit(payload)
        )
    }

    // MARK: - 连续数字 / 结构化 ASCII

    func testPlainDigitRunWithoutCompositionIsInsertedVerbatim() throws {
        let h = try makeHarness()
        for (character, keyCode) in zip("1234", [18, 19, 20, 21] as [UInt16]) {
            XCTAssertTrue(
                h.controller.handle(keyEvent(String(character), keyCode: keyCode), client: h.client),
                "无 composition 的数字 \(character) 必须由控制器消费并上屏"
            )
        }
        XCTAssertEqual(h.client.inserted, ["1", "2", "3", "4"])
        XCTAssertTrue(h.backend.rejected.isEmpty, "数字不得被送进只支持 a-z 的 Rust 组成接口")
        XCTAssertTrue(h.client.inserted.joined() == "1234")
    }

    func testThousandsSeparatedNumberKeepsAsciiStructure() throws {
        let h = try makeHarness()
        let keys: [(String, UInt16)] = [
            ("1", 18), ("2", 19), ("3", 20), ("4", 21),
            (",", 43),
            ("5", 23), ("6", 22), ("7", 26),
            (".", 47),
            ("8", 28), ("0", 29),
        ]
        for (character, keyCode) in keys {
            XCTAssertTrue(
                h.controller.handle(keyEvent(String(character), keyCode: keyCode), client: h.client),
                "结构化数字片段中的 `\(character)` 必须被消费"
            )
        }
        let output = h.client.inserted.joined()
        XCTAssertEqual(output, "1234,567.80", "千分位 / 小数必须保持半角 ASCII，不能变全角")
        XCTAssertFalse(output.contains("，"))
        XCTAssertFalse(output.contains("。"))
        XCTAssertTrue(h.backend.rejected.isEmpty)
    }

    /// 日期结构不得被拆成全角或丢数字。
    ///
    /// 2026-10-20 修复后的契约：`-` 已列入 `CharacterWidthConverter.asciiPunctuationToFullwidth`，
    /// 无 composition 时走 smartASCII 结构化直通（`"2026-"` 是结构边界），
    /// 以**原文半角**上屏，不再作为非法 `.char` 被 Rust 静默丢弃。
    func testIsoDateKeepsAsciiHyphens() throws {
        let h = try makeHarness()
        let keys: [(String, UInt16)] = [
            ("2", 19), ("0", 29), ("2", 19), ("6", 22),
            ("-", 27),
            ("1", 18), ("0", 29),
            ("-", 27),
            ("2", 19), ("0", 29),
        ]
        for (character, keyCode) in keys {
            XCTAssertTrue(
                h.controller.handle(keyEvent(String(character), keyCode: keyCode), client: h.client),
                "日期片段中的 `\(character)` 必须被消费"
            )
        }
        let output = h.client.inserted.joined()
        XCTAssertEqual(output, "2026-10-20", "日期结构（含连字符）必须保持半角 ASCII 原文")
        XCTAssertEqual(output.filter(\.isNumber), "20261020")
        XCTAssertFalse(output.contains("２"), "数字不得变全角")
        XCTAssertFalse(output.contains("ｰ") || output.contains("－"), "标点不得变全角")
        XCTAssertTrue(h.backend.rejected.isEmpty, "`-` 不得再作为非法字符送给 Rust 组成接口")
    }

    // MARK: - `-` / `=` 与 Shift 符号

    /// 无 composition 的 `=`：全角模式上屏 `＝`，显式半角模式原样 `=`。
    func testEqualsWithoutCompositionIsInserted() throws {
        let fullwidth = try makeHarness()
        XCTAssertTrue(
            fullwidth.controller.handle(
                keyEvent("=", charactersIgnoringModifiers: "=", keyCode: 24),
                client: fullwidth.client
            )
        )
        XCTAssertEqual(fullwidth.client.inserted, ["＝"], "中文全角模式下 `=` 应上屏全角等号")
        XCTAssertTrue(fullwidth.backend.rejected.isEmpty, "`=` 不得被送进只支持 a-z 的组成接口")

        let halfwidth = try makeHarness()
        let switchKey = InputModeSwitchKey(rawValue: halfwidth.controller.config.inputModeSwitchKey)
            ?? InputModeSwitchKey.shift
        try halfwidth.controller.applyInputModeSettings(
            switchKey: switchKey,
            chinesePunctuation: .halfwidth,
            englishPunctuation: .halfwidth
        )
        XCTAssertEqual(halfwidth.controller.chinesePunctuationModeForTesting, .halfwidth)
        XCTAssertTrue(
            halfwidth.controller.handle(
                keyEvent("=", charactersIgnoringModifiers: "=", keyCode: 24),
                client: halfwidth.client
            )
        )
        XCTAssertEqual(halfwidth.client.inserted, ["="], "显式半角模式必须原样 `=`")
        XCTAssertTrue(halfwidth.backend.rejected.isEmpty)
    }

    /// @#%^&*- 必须在已有中文组合时也直接以 ASCII 半角上屏，不再把 `-` 当候选翻页键。
    func testWubiOrdinaryPunctuationCommitsRawBeforePunctuation() throws {
        for candidates in [["甲"], []] {
            let h = try makeHarness(backendCandidates: candidates, backendEmitsSlices: true)
            h.backend.wubiReady = true
            try MainActor.assumeIsolated {
                try h.controller.applySettings(scheme: "wubi", jianpin: false)
            }
            XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
            XCTAssertTrue(h.controller.handle(keyEvent("b", keyCode: 11), client: h.client))
            let punctuation = keyEvent("!", charactersIgnoringModifiers: "1",
                                       keyCode: 18, modifiers: [.shift])
            XCTAssertTrue(h.controller.handle(punctuation, client: h.client))
            XCTAssertEqual(h.client.inserted, ["ab", "！"])
            XCTAssertTrue(h.backend.raw.isEmpty)
            XCTAssertNil(h.backend.checkedSelectionGeneration)
        }
    }

    func testWubiPunctuationReturnsKeyWhenRawCommitKeepsComposition() throws {
        let h = try makeHarness(backendCandidates: ["甲"], backendEmitsSlices: true)
        h.backend.wubiReady = true
        h.backend.retainsCompositionAfterEnter = true
        try MainActor.assumeIsolated {
            try h.controller.applySettings(scheme: "wubi", jianpin: false)
        }
        XCTAssertTrue(h.controller.handle(keyEvent("a", keyCode: 0), client: h.client))
        let punctuation = keyEvent("!", charactersIgnoringModifiers: "1",
                                   keyCode: 18, modifiers: [.shift])
        XCTAssertFalse(h.controller.handle(punctuation, client: h.client))
        XCTAssertEqual(h.backend.raw, "a")
        XCTAssertTrue(h.client.inserted.isEmpty)
        XCTAssertNil(h.backend.checkedSelectionGeneration)
    }

    func testKeyboardPunctuationStaysAsciiDuringComposition() throws {
        let cases: [(String, String, UInt16, NSEvent.ModifierFlags)] = [
            ("@", "2", 19, [.shift]),
            ("#", "3", 20, [.shift]),
            ("%", "5", 23, [.shift]),
            ("^", "6", 22, [.shift]),
            ("&", "7", 26, [.shift]),
            ("*", "8", 28, [.shift]),
            ("-", "-", 27, [])
        ]
        for (character, ignoring, keyCode, modifiers) in cases {
            let h = try makeHarness(backendCandidates: ["你", "你"])
            XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
            XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
            XCTAssertTrue(
                h.controller.handle(
                    keyEvent(character, charactersIgnoringModifiers: ignoring,
                             keyCode: keyCode, modifiers: modifiers),
                    client: h.client
                ),
                "组合中的 `\(character)` 必须被输入法消费"
            )
            XCTAssertEqual(h.client.inserted.last, character,
                           "组合中的 `\(character)` 必须保持 ASCII 半角")
        }
    }

    /// 用户指定的键盘符号在中文状态下始终按 ASCII 半角上屏，忽略全角标点设置。
    func testShiftSymbolsStayAsciiInChineseMode() throws {
        let cases: [(String, String, UInt16)] = [
            ("@", "2", 19),  // Shift+2
            ("#", "3", 20),  // Shift+3
            ("%", "5", 23),  // Shift+5
            ("^", "6", 22),  // Shift+6
            ("&", "7", 26),  // Shift+7
            ("*", "8", 28),  // Shift+8
            ("-", "-", 27)
        ]
        for (characters, ignoring, keyCode) in cases {
            let h = try makeHarness()
            XCTAssertTrue(
                h.controller.handle(
                    keyEvent(characters, charactersIgnoringModifiers: ignoring,
                             keyCode: keyCode, modifiers: characters == "-" ? [] : [.shift]),
                    client: h.client
                ),
                "符号 `\(characters)` 必须被标点路径消费"
            )
            XCTAssertEqual(h.client.inserted, [characters], "`\(characters)` 必须保持 ASCII 半角")
            XCTAssertTrue(h.backend.rejected.isEmpty, "符号不得喂给只接受 a-z 的组成接口")
        }
    }

    // MARK: - Shift + 字母

    func testShiftLetterWithoutCompositionTypesUppercaseInChineseMode() throws {
        let h = try makeHarness()
        XCTAssertTrue(
            h.controller.handle(
                keyEvent("A", charactersIgnoringModifiers: "a", keyCode: 0, modifiers: [.shift]),
                client: h.client
            )
        )
        XCTAssertTrue(h.client.inserted.isEmpty, "首个 Shift 字母不得直接上屏")
        XCTAssertEqual(h.client.marked.last, "A", "首个 Shift 字母必须保留为 marked text")
        XCTAssertEqual(h.controller.inputMode, .chinese, "临时英文/大写不得切走中文模式")
        XCTAssertEqual(h.backend.raw, "", "大写英文不得喂给 Rust 拼音组合")
        XCTAssertTrue(h.backend.rejected.isEmpty, "大写字母不得喂给只接受 a-z 的组成接口")
    }

    func testShiftEnglishMixedCaseWordPreservesTypedCaseOnReturn() throws {
        let h = try makeHarness()
        h.controller.englishLexicon = EnglishLexiconProvider(
            data: Data("claude\tcspell-software-terms\n".utf8)
        )

        let keys: [(String, UInt16, NSEvent.ModifierFlags)] = [
            ("C", 8, [.shift]),
            ("l", 37, []),
            ("A", 0, [.shift]),
            ("u", 32, []),
            ("d", 2, []),
            ("E", 14, [.shift])
        ]
        for (character, keyCode, modifiers) in keys {
            XCTAssertTrue(
                h.controller.handle(
                    keyEvent(character, charactersIgnoringModifiers: character.lowercased(),
                             keyCode: keyCode, modifiers: modifiers),
                    client: h.client
                )
            )
        }

        XCTAssertEqual(h.client.marked.last, "ClAudE")
        XCTAssertEqual(MainActor.assumeIsolated { h.panel.leadEnglish?.text }, "ClAudE")
        XCTAssertTrue(h.controller.handle(keyEvent("\r", keyCode: 36), client: h.client))
        XCTAssertEqual(h.client.inserted, ["ClAudE"])
    }

    func testShiftLetterWithoutLexiconStillShowsTypedCandidate() throws {
        let h = try makeHarness()
        h.controller.englishLexicon = EnglishLexiconProvider(data: Data())

        XCTAssertTrue(
            h.controller.handle(
                keyEvent("J", charactersIgnoringModifiers: "j", keyCode: 38, modifiers: [.shift]),
                client: h.client
            )
        )

        XCTAssertEqual(MainActor.assumeIsolated { h.panel.leadEnglish?.text }, "J",
                       "词库没有匹配时，Shift 输入本身仍必须是首个可见候选")
        XCTAssertNotNil(MainActor.assumeIsolated { h.panel.listView.currentLayout() },
                        "只有输入本身时也必须有可绘制的候选布局")
    }

    func testShiftPrefixCandidateUsesUppercaseDisplay() throws {
        let h = try makeHarness()
        h.controller.englishLexicon = EnglishLexiconProvider(
            data: Data("hkey\tesdb-60\n".utf8)
        )

        XCTAssertTrue(
            h.controller.handle(
                keyEvent("H", charactersIgnoringModifiers: "h", keyCode: 4, modifiers: [.shift]),
                client: h.client
            )
        )

        XCTAssertEqual(MainActor.assumeIsolated { h.panel.leadEnglish?.text }, "H")
        XCTAssertEqual(MainActor.assumeIsolated { h.panel.l2Supplements.map(\.text) }, ["HKEY"],
                       "Shift 输入的英文补充候选必须完整显示为大写")
    }

    /// 正常帧的英文精确词 / 补全只由 Rust 产出：即使中文候选为空、本地词表可用，
    /// Swift 也不得再注入英文补充槽或 lead（旧双来源路径已移除）。
    func testNormalFrameNeverInjectsSwiftEnglishSupplements() throws {
        let h = try makeHarness()
        h.controller.englishLexicon = EnglishLexiconProvider(
            data: Data("app\tesdb-40\napplication\tesdb-60\n".utf8)
        )

        typeKeys("appl", into: h)

        XCTAssertTrue(MainActor.assumeIsolated { h.panel.l2Supplements }.isEmpty,
                      "正常帧不得由 Swift 词表注入英文补充候选")
        XCTAssertNil(MainActor.assumeIsolated { h.panel.leadEnglish },
                     "正常帧不得由 Swift 词表注入 lead")
    }

    func testShiftEnglishWordShowsCandidateAndSpaceCommitsIt() throws {
        let h = try makeHarness()

        for (character, keyCode) in [("C", 8), ("L", 37), ("A", 0), ("U", 32), ("D", 2), ("E", 14)] {
            XCTAssertTrue(
                h.controller.handle(
                    keyEvent(character, charactersIgnoringModifiers: character.lowercased(),
                             keyCode: UInt16(keyCode), modifiers: [.shift]),
                    client: h.client
                )
            )
        }

        XCTAssertEqual(h.client.marked.last, "CLAUDE")
        XCTAssertEqual(MainActor.assumeIsolated { h.panel.leadEnglish?.text }, "CLAUDE",
                       "精确英文词必须在候选框首位显示，并保留 Shift 的大小写")
        XCTAssertTrue(h.client.inserted.isEmpty)

        XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertEqual(h.client.inserted, ["CLAUDE"])
        XCTAssertTrue(h.client.marked.last == "" || h.client.marked.last == "CLAUDE")
        XCTAssertEqual(h.backend.raw, "")
    }

    func testShiftLetterWithCompositionStaysMarkedUntilSpace() throws {
        let h = try makeHarness(backendCandidates: ["你"])
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
        XCTAssertEqual(h.backend.raw, "ni", "fixture 必须确认 composition 已建立")

        XCTAssertTrue(
            h.controller.handle(
                keyEvent("A", charactersIgnoringModifiers: "a", keyCode: 0, modifiers: [.shift]),
                client: h.client
            )
        )
        XCTAssertTrue(h.client.inserted.isEmpty, "活动中文组合中的 Shift 字母不得提前提交")
        XCTAssertEqual(h.client.marked.last, "niA")
        XCTAssertEqual(h.backend.raw, "", "混合 ASCII 组合必须脱离 Rust 拼音组合")
        XCTAssertEqual(h.controller.inputMode, .chinese)
        XCTAssertNil(h.backend.lastSelectedIndex, "Shift 大写路径不得选任何 L1 候选")

        XCTAssertFalse(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client),
                       "Space 应确认混合组合后交还给目标应用继续处理")
        XCTAssertEqual(h.client.inserted, ["niA"])
        XCTAssertEqual(h.client.marked.last, "niA")
    }

    // MARK: - composition 中的数字仍是候选槽位

    /// composition 中无 Shift 的数字仍是候选槽位（不得当普通字符上屏）。
    ///
    /// 面板没有真实窗口/可见快照时（headless XCTest，`panel.visibleSnapshot == nil`），
    /// controller 无法真正派发选择，因此这里断言可观察的路由结果：按键被候选路径消费、
    /// 数字没有上屏、没有以普通字符送进组成接口。真正的 `lastSelectedIndex` 断言需要
    /// 真实 UI harness（见 TrackBTests/InputControllerV2UITests）。
    func testDigitDuringCompositionRoutesToCandidatePathNotText() throws {
        let h = try makeHarness(backendCandidates: ["你", "你"])
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
        XCTAssertEqual(h.backend.raw, "ni")

        XCTAssertTrue(
            h.controller.handle(keyEvent("1", keyCode: 18), client: h.client),
            "有 composition 时数字 1 必须被消费"
        )
        XCTAssertTrue(h.client.inserted.isEmpty, "数字不得在 composition 中当普通字符上屏")
        XCTAssertTrue(h.backend.rejected.isEmpty, "数字不得作为普通字符送进只支持 a-z 的组成接口")
        XCTAssertEqual(h.backend.raw, "ni", "数字不是组成字符，raw 不得变化")
        XCTAssertEqual(h.controller.inputMode, .chinese)
    }

    // MARK: - 括号：Shift 是真实上符号

    func testShiftedLeftBracketWithCandidatesInsertsFullwidthBrace() throws {
        let h = try makeHarness(backendCandidates: ["你"])
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))

        XCTAssertTrue(
            h.controller.handle(
                keyEvent("{", charactersIgnoringModifiers: "[", keyCode: 33, modifiers: [.shift]),
                client: h.client
            ),
            "Shift+{ 是标点输入，必须被消费"
        )
        XCTAssertEqual(h.client.inserted.last, "「", "中文全角模式下 Shift+{ 应上屏全角左角括号")
        XCTAssertFalse(MainActor.assumeIsolated { h.panel.isExpanded },
                       "Shift+{ 不得抢走候选面板展开快捷键")
    }

    func testPlainLeftBracketWithCandidatesIsConsumedAsPanelDirective() throws {
        let h = try makeHarness(backendCandidates: ["你"])
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))

        XCTAssertTrue(
            h.controller.handle(
                keyEvent("[", charactersIgnoringModifiers: "[", keyCode: 33),
                client: h.client
            ),
            "无 Shift 的 `[` 在有候选时是面板快捷键，必须被消费"
        )
        // headless 下没有可见快照，`isExpanded` 无法变真；可观察的契约是：
        // 按键被面板路径吃掉、不上屏、也不进组成接口（expand/collapse 的映射本身
        // 由 KeyEventNormalizerTests 断言）。
        XCTAssertTrue(h.client.inserted.isEmpty, "快捷键不得上屏任何文本")
        XCTAssertTrue(h.backend.rejected.isEmpty)
        XCTAssertEqual(h.backend.raw, "ni", "面板快捷键不得改变 raw")
    }

    // MARK: - 隐私 / 学习闩门（P2）

    /// 真实 Shift 大写路径先保留为 marked text；确认后通过 `commitGeneratedText` 输出
    /// `PASSWORD`：自产敏感文本必须把 learning 关掉，且**在 Rust process 之前**。
    func testSensitiveOwnCommittedTextDisablesLearningBeforeNextRustProcess() throws {
        let h = try makeHarness()
        for character in ["P", "A", "S", "S", "W", "O", "R", "D"] {
            XCTAssertTrue(
                h.controller.handle(
                    keyEvent(character, charactersIgnoringModifiers: character.lowercased(),
                             keyCode: 0, modifiers: [.shift]),
                    client: h.client
                ),
                "Shift 大写 `\(character)` 必须被消费并直写上屏"
            )
        }
        XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertEqual(h.client.inserted.joined(), "PASSWORD")
        XCTAssertEqual(h.controller.privacyOwnCommittedContextForTesting, "PASSWORD")
        XCTAssertEqual(h.backend.learningFlags.last, false, "自产敏感文本必须关学习")

        // 紧接的普通拼音：setLearning(false) 必须在 Rust process 之前发生。
        let start = h.backend.events.count
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
        let slice = Array(h.backend.events[start...])
        guard let processIndex = slice.firstIndex(of: "process") else {
            return XCTFail("拼音字母必须进 Rust process；实际事件：\(slice)")
        }
        guard let learnIndex = slice[..<processIndex].lastIndex(of: "setLearning(false)") else {
            return XCTFail("process 之前必须 setLearning(false)；实际事件：\(slice)")
        }
        XCTAssertLessThan(learnIndex, processIndex)
        XCTAssertEqual(h.backend.learningFlags.last, false)
        XCTAssertTrue(h.backend.rejected.isEmpty)
    }

    /// 普通输入不得误关学习（fake 客户端有真实 bundle id，不命中 unknownBundle）。
    func testOrdinaryInputKeepsLearningEnabled() throws {
        let h = try makeHarness()
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
        XCTAssertEqual(h.backend.learningFlags.last, true, "普通拼音不得关学习")
        XCTAssertFalse(h.backend.learningFlags.contains(false), "本次会话不应出现 setLearning(false)")
    }

    func testSecureInputTransitionsControlLearningAndPanelWithoutStoppingL1() throws {
        let secure = OSAllocatedUnfairLock(initialState: false)
        let h = try makeHarness(backendCandidates: ["你"], backendEmitsSlices: true,
                                secureInputProvider: { secure.withLock { $0 } })
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertEqual(h.backend.learningFlags.last, true)
        XCTAssertNotNil(h.panel.visibleSnapshot)

        secure.withLock { $0 = true }
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
        XCTAssertEqual(h.backend.learningFlags.last, false)
        XCTAssertNil(h.panel.visibleSnapshot)
        XCTAssertEqual(h.backend.raw, "ni", "安全输入仍须保持 L1 可用")

        secure.withLock { $0 = false }
        XCTAssertTrue(h.controller.handle(keyEvent("h", keyCode: 4), client: h.client))
        XCTAssertEqual(h.backend.learningFlags.last, true)
        XCTAssertNotNil(h.panel.visibleSnapshot)
    }

    /// 会话边界（activate / deactivate / reset）必须丢弃自产上下文。
    func testSessionBoundaryClearsOwnCommittedPrivacyContext() throws {
        let h = try makeHarness()
        for character in ["P", "A", "S", "S"] {
            XCTAssertTrue(
                h.controller.handle(
                    keyEvent(character, charactersIgnoringModifiers: character.lowercased(),
                             keyCode: 0, modifiers: [.shift]),
                    client: h.client
                )
            )
        }
        XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertEqual(h.controller.privacyOwnCommittedContextForTesting, "PASS")
        h.controller.activateServer(h.client)
        XCTAssertEqual(h.controller.privacyOwnCommittedContextForTesting, "",
                       "新会话不得继承上一会话的自产敏感文本")
        XCTAssertEqual(h.backend.learningFlags.last, true, "清空后普通上下文不应继续关学习")
    }

    /// 敏感上下文下的 L1 payload 选择入口：bridge.select 之前即已收紧策略。
    func testSensitivePayloadSelectionRefreshesPolicyBeforeSelect() throws {
        let h = try makeHarness()
        for character in ["P", "A", "S", "S", "W", "O", "R", "D"] {
            XCTAssertTrue(
                h.controller.handle(
                    keyEvent(character, charactersIgnoringModifiers: character.lowercased(),
                             keyCode: 0, modifiers: [.shift]),
                    client: h.client
                )
            )
        }
        XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        let start = h.backend.events.count
        let payload = CandidateSelectionPayload(
            activation: 0, handleIdentity: 0, generation: 0,
            candidateRevision: 0, layoutRevision: 0, absoluteIndex: 0
        )
        XCTAssertTrue(h.controller.selectCandidate(payload: payload), "stale 载荷仍然消费")
        let slice = Array(h.backend.events[start...])
        XCTAssertTrue(slice.contains("setLearning(false)"),
                      "payload 入口必须在 select 之前刷新策略；实际事件：\(slice)")
        XCTAssertEqual(h.backend.learningFlags.last, false)
    }

    // MARK: - 隐私热路径：内存镜像 vs 磁盘

    /// 源码契约：`refreshPrivacyPolicy`（每 key / selection / apply 都走）不得读盘。
    ///
    /// `LingxiConfigurationStore` 是 final 且直连文件，无法在测试里逐次计数；
    /// 这里直接锁住源码不变量：热路径函数体内不得出现 `configStore.load()`，
    /// 且必须按内存镜像（`configMirrorLoaded` / `config`）判定。
    func testPrivacyHotPathUsesMemoryMirrorOnly() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // FrameGateTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // macos
        let source = try String(contentsOf: root.appendingPathComponent("Sources/InputController/InputController.swift"),
                                encoding: .utf8)
        guard let start = source.range(of: "func refreshPrivacyPolicy(") else {
            return XCTFail("找不到 refreshPrivacyPolicy 定义")
        }
        // 函数体到下一个 `\n    // MARK:` 或下一个 `\n    private func ` 之前（首个闭合足够判定）。
        let tail = source[start.lowerBound...]
        guard let end = tail.range(of: "\n    // MARK: -") ?? tail.range(of: "\n    private func ") else {
            return XCTFail("找不到 refreshPrivacyPolicy 的结束边界")
        }
        let body = String(tail[..<end.lowerBound])
        // 只看代码：注释里可以提到 `configStore.load()`（说明为什么不能调）。
        let code = body.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        XCTAssertFalse(code.contains("configStore.load"),
                       "隐私热路径不得逐键读盘；实际函数体：\(code)")
        XCTAssertTrue(code.contains("configMirrorLoaded"),
                      "热路径必须按镜像装载状态判定")
        XCTAssertTrue(code.contains("configuration: config"),
                      "热路径必须用内存镜像 `config` 做判定")
        XCTAssertTrue(code.contains("InputPrivacyPolicy.evaluate"),
                      "判定必须仍走统一隐私策略入口")
    }

    /// 镜像从未成功装载（读盘失败）⇒ 保守禁止 AI 与学习，但 L1 输入照常。
    func testUnloadedConfigMirrorFailsClosedForAIAndLearningButKeepsL1() throws {
        let h = try makeHarness(storeIsUnreadable: true)
        XCTAssertFalse(h.controller.configMirrorLoaded,
                       "读盘失败必须保持「未装载」，否则会按默认配置放行 AI")
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))

        let decision = try XCTUnwrap(h.controller.privacyDecisionForTesting)
        XCTAssertFalse(decision.aiAllowed, "无配置时必须禁止 AI")
        XCTAssertFalse(decision.learningAllowed, "无配置时必须禁止学习")
        XCTAssertEqual(h.backend.learningFlags.last, false, "无配置时 Rust 学习闩门必须关")
        // L1 照常：字母仍进 Rust process，raw 照常累积。
        XCTAssertTrue(h.backend.events.contains("process"), "L1 输入不得被配置缺失阻断")
        XCTAssertEqual(h.backend.raw, "ni", "L1 组合必须照常工作")
        XCTAssertTrue(h.backend.rejected.isEmpty)
    }

    /// 设置保存后的 cold boundary（`reloadConfigurationMirrorFromStore`）
    /// 必须让新隐私设置在同一会话内立即生效，且按键仍不读盘。
    func testReloadConfigurationMirrorAppliesPrivacySettingsImmediately() throws {
        let h = try makeHarness()
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        XCTAssertEqual(h.backend.learningFlags.last, true, "默认配置下学习开启")

        // 模拟偏好窗口关掉「暂停学习」再打开：写盘 + 唯一 cold boundary 通知。
        var config = try h.store.load()
        config.learningPaused = true
        try h.store.save(config)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(h.controller.configMirrorLoaded)
        XCTAssertEqual(h.controller.config.learningPaused, true, "镜像必须已同步新配置")

        XCTAssertTrue(h.controller.handle(keyEvent("i", keyCode: 34), client: h.client))
        XCTAssertEqual(h.backend.learningFlags.last, false, "暂停学习必须在同一会话立即生效")
        XCTAssertEqual(h.controller.privacyDecisionForTesting?.learningAllowed, false)
        XCTAssertEqual(h.backend.raw, "ni", "L1 照常，不受学习闩门影响")

        // 反向：恢复学习后同样立即生效（不得残留上一次收紧）。
        config.learningPaused = false
        config.privacyMode = true
        try h.store.save(config)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertEqual(h.controller.privacyDecisionForTesting?.aiAllowed, false,
                       "隐私模式必须在同一会话立即禁止 AI")
        config.privacyMode = false
        try h.store.save(config)
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertEqual(h.controller.privacyDecisionForTesting?.aiAllowed, true)
        XCTAssertEqual(h.controller.privacyDecisionForTesting?.learningAllowed, true)
        XCTAssertTrue(h.backend.rejected.isEmpty)
    }

    // MARK: - Rust EnglishLayer → L1 英语候选

    /// Rust EnglishLayer 产出的英语候选（`CandidateItem.Flag.english`）是普通 L1 候选：
    /// 面板不再注入 lead / 补充槽 overlay，选择身份是 `.l1` 绝对下标。
    func testFlaggedEnglishCandidateRendersAsOrdinaryL1Candidate() throws {
        let h = try makeHarness(backendCandidates: ["app"], backendKeySpans: [3],
                                backendCandidateKinds: [.raw], backendEnglishFlags: [true],
                                backendEmitsSlices: true)
        // 旧词表仍配置着：它不得再被用于正常帧渲染（唯一英语来源是 Rust EnglishLayer）。
        h.controller.englishLexicon = EnglishLexiconProvider(
            data: Data("app\tesdb-40\napplication\tesdb-60\n".utf8)
        )
        typeKeys("app", into: h)

        let frame = try XCTUnwrap(MainActor.assumeIsolated { h.panel.currentFrame })
        XCTAssertTrue(frame.candidates[0].isEnglish, "Rust flag 必须被 Swift 识别")
        XCTAssertNil(MainActor.assumeIsolated { h.panel.leadEnglish },
                     "正常帧不得再注入 lead overlay")
        XCTAssertTrue(MainActor.assumeIsolated { h.panel.l2Supplements }.isEmpty,
                      "正常帧不得再把英语放进补充槽（避免与 Rust EnglishLayer 双渲染）")

        let payload = try XCTUnwrap(MainActor.assumeIsolated {
            h.panel.visibleSelectionPayload(forSlot: 0)
        })
        XCTAssertEqual(payload.target, .l1)
        XCTAssertEqual(payload.absoluteIndex, 0)
        XCTAssertFalse(payload.isEnglish, "英语 L1 选择不是旧 .english 目标")
        XCTAssertNil(MainActor.assumeIsolated { h.panel.leadSelectionPayload() })
        XCTAssertNil(MainActor.assumeIsolated { h.panel.l2Highlight },
                     "英语槽位只使用 L1 高亮，不与 L2/lead 高亮叠加")
    }

    /// app / intel / application 都是 Rust 候选：可见位置与 L1 身份保持 Rust 顺序。
    func testFlaggedEnglishWordsKeepRustPlacement() throws {
        for word in ["app", "intel", "application"] {
            let h = try makeHarness(backendCandidates: [word], backendKeySpans: [word.count],
                                    backendCandidateKinds: [.raw], backendEnglishFlags: [true],
                                    backendEmitsSlices: true)
            typeKeys(word, into: h)

            let payload = try XCTUnwrap(MainActor.assumeIsolated {
                h.panel.visibleSelectionPayload(forSlot: 0)
            }, "\(word) 必须作为可见 L1 候选绘制")
            XCTAssertEqual(payload.target, .l1, "\(word)")
            XCTAssertEqual(payload.absoluteIndex, 0, "\(word)")
            XCTAssertEqual(MainActor.assumeIsolated { h.panel.currentFrame?.candidates.first?.text },
                           word)
        }
    }

    /// hove / bung：中文覆盖完整拼音时中文在前，英语即使带 flag 也只能排在 L1 序列后位。
    func testChineseCandidatesStayAheadOfFlaggedEnglish() throws {
        for (word, chinese) in [("hove", "或者"), ("bung", "不能")] {
            let h = try makeHarness(backendCandidates: [chinese, word],
                                    backendKeySpans: [word.count, word.count],
                                    backendCandidateKinds: [.word, .raw],
                                    backendEnglishFlags: [false, true],
                                    backendEmitsSlices: true)
            typeKeys(word, into: h)

            let first = try XCTUnwrap(MainActor.assumeIsolated {
                h.panel.visibleSelectionPayload(forSlot: 0)
            })
            let second = try XCTUnwrap(MainActor.assumeIsolated {
                h.panel.visibleSelectionPayload(forSlot: 1)
            })
            XCTAssertEqual(first.target, .l1)
            XCTAssertEqual(first.absoluteIndex, 0, "中文必须在前：\(word)")
            XCTAssertEqual(second.target, .l1)
            XCTAssertEqual(second.absoluteIndex, 1, "英语保留在 L1 后位：\(word)")
            XCTAssertEqual(MainActor.assumeIsolated { h.panel.currentFrame?.candidates.first?.text },
                           chinese)

            XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
            XCTAssertEqual(h.client.inserted, [chinese], "Space 仍选中文首位：\(word)")
        }
    }

    /// `app → a撇` 这类整句回退不吞掉英语 L1 候选：两者都在 L1 序列里，中文优先。
    func testMixedRawChineseFallbackKeepsFlaggedEnglishVisible() throws {
        let h = try makeHarness(backendCandidates: ["a撇", "app"], backendKeySpans: [3, 3],
                                backendCandidateKinds: [.sentence, .raw],
                                backendEnglishFlags: [false, true],
                                backendEmitsSlices: true)
        typeKeys("app", into: h)

        XCTAssertEqual(MainActor.assumeIsolated { h.panel.currentFrame?.candidates.map(\.text) },
                       ["a撇", "app"])
        XCTAssertEqual(MainActor.assumeIsolated { h.panel.visibleSelectionPayload(forSlot: 1)?.target },
                       .l1)
        XCTAssertEqual(MainActor.assumeIsolated { h.panel.visibleSelectionPayload(forSlot: 1)?.absoluteIndex },
                       1)
        XCTAssertTrue(MainActor.assumeIsolated { h.panel.l2Supplements }.isEmpty)
    }

    /// Space：英语 L1 与中文一样走引擎 L1 提交路径，不再有任何英文直写分支。
    func testSpaceCommitsFlaggedEnglishThroughL1Path() throws {
        let h = try makeHarness(backendCandidates: ["app"], backendKeySpans: [3],
                                backendCandidateKinds: [.raw], backendEnglishFlags: [true],
                                backendEmitsSlices: true)
        typeKeys("app", into: h)

        XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertEqual(h.client.inserted, ["app"])
        XCTAssertEqual(h.backend.raw, "", "Space 由引擎结束组合")
        XCTAssertNil(MainActor.assumeIsolated { h.panel.leadEnglish })
        XCTAssertTrue(MainActor.assumeIsolated { h.panel.l2Supplements }.isEmpty)
    }

    /// 数字键：英语 L1 槽位按绝对下标走 Rust `.select`，不再直写文本。
    func testDigitSelectsFlaggedEnglishThroughL1Select() throws {
        let h = try makeHarness(backendCandidates: ["你", "app"], backendKeySpans: [2, 3],
                                backendCandidateKinds: [.word, .raw],
                                backendEnglishFlags: [false, true],
                                backendEmitsSlices: true)
        typeKeys("app", into: h)

        XCTAssertTrue(h.controller.handle(keyEvent("2", keyCode: 19), client: h.client))
        XCTAssertEqual(h.backend.lastSelectedIndex, 1, "英语必须走统一 L1 Select")
        XCTAssertEqual(h.client.inserted, ["app"])
    }

    /// Tab：英语是普通 L1 槽位，Tab 不进入任何 overlay 焦点域、更不提交英语。
    ///
    /// 高亮移动依赖已激活的横排导航（本 harness 未走 `activateServer`），
    /// 因此这里只锁「不提交、不产生 overlay 焦点」两条硬约束。
    func testTabNeverCommitsFlaggedEnglishThroughOverlay() throws {
        let h = try makeHarness(backendCandidates: ["你", "app"], backendKeySpans: [2, 3],
                                backendCandidateKinds: [.word, .raw],
                                backendEnglishFlags: [false, true],
                                backendEmitsSlices: true)
        typeKeys("app", into: h)

        _ = h.controller.handle(keyEvent("\t", keyCode: 48), client: h.client)
        XCTAssertTrue(h.client.inserted.isEmpty, "Tab 不得提交任何候选")
        XCTAssertNil(h.backend.lastSelectedIndex, "Tab 不得触发 Rust select")
        XCTAssertNil(MainActor.assumeIsolated { h.panel.leadEnglish })
        XCTAssertNil(MainActor.assumeIsolated { h.panel.l2Highlight })
    }

    /// 鼠标 / payload：英语 L1 载荷与普通 L1 完全同构。
    func testClickingFlaggedEnglishUsesL1SelectionPayload() throws {
        let h = try makeHarness(backendCandidates: ["你", "app"], backendKeySpans: [2, 3],
                                backendCandidateKinds: [.word, .raw],
                                backendEnglishFlags: [false, true],
                                backendEmitsSlices: true)
        typeKeys("app", into: h)

        let payload = try XCTUnwrap(MainActor.assumeIsolated {
            h.panel.visibleSelectionPayload(forSlot: 1)
        })
        XCTAssertEqual(payload.target, .l1)
        XCTAssertFalse(payload.isEnglish)
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.backend.lastSelectedIndex, 1)
        XCTAssertEqual(h.client.inserted, ["app"])
    }

    /// stale payload：上一帧的英语 L1 载荷在新 generation 下只能被消费，不能上屏。
    func testStaleFlaggedEnglishPayloadIsConsumedWithoutSelect() throws {
        let h = try makeHarness(backendCandidates: ["app"], backendKeySpans: [3],
                                backendCandidateKinds: [.raw], backendEnglishFlags: [true],
                                backendEmitsSlices: true)
        typeKeys("ap", into: h)
        let stale = try XCTUnwrap(MainActor.assumeIsolated {
            h.panel.visibleSelectionPayload(forSlot: 0)
        })
        typeKeys("p", into: h)
        let revision = MainActor.assumeIsolated { h.panel.currentFrame?.generation }

        XCTAssertTrue(h.controller.selectCandidate(payload: stale), "stale 载荷仍然消费")
        XCTAssertTrue(h.client.inserted.isEmpty, "stale 载荷不得上屏")
        XCTAssertNil(h.backend.lastSelectedIndex, "stale 载荷不得触发 Rust select")
        XCTAssertEqual(h.backend.raw, "app")
        XCTAssertEqual(MainActor.assumeIsolated { h.panel.currentFrame?.generation }, revision,
                       "stale 载荷不得改动当前帧")
    }

    /// 无 AI 星标：即使投影把英语槽位标成 promoted，英语 L1 也不画星标、不占星标区。
    func testFlaggedEnglishNeverShowsPromotionStar() throws {
        let h = try makeHarness(backendCandidates: ["app", "你"], backendKeySpans: [3, 3],
                                backendCandidateKinds: [.raw, .word],
                                backendEnglishFlags: [true, false],
                                backendEmitsSlices: true)
        typeKeys("app", into: h)
        let frame = try XCTUnwrap(MainActor.assumeIsolated { h.panel.currentFrame })
        XCTAssertTrue(frame.candidates[0].isEnglish)

        let visible = try XCTUnwrap(VisibleCandidateSnapshot(
            activation: 1, handleIdentity: 2, generation: frame.generation,
            candidateRevision: 1, layoutRevision: 1, displayRevision: 7,
            absoluteIndices: [0, 1], highlight: 0,
            promotionStableIDs: [0: 10, 1: 11],
            aiPromotedIndices: [0, 1]
        ))
        MainActor.assumeIsolated {
            h.panel.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: visible)
        }
        let view = h.panel.listView
        XCTAssertFalse(view.showsPromotionStar(for: 0), "英语 L1 不得画 AI 星标")
        XCTAssertTrue(view.showsPromotionStar(for: 1), "中文 promoted 槽位保持原有星标行为")

        let layout = try XCTUnwrap(view.currentLayout())
        let englishCell = try XCTUnwrap(layout.cells.first { $0.absoluteIndex == 0 })
        XCTAssertNil(view.promotionStarRect(for: englishCell), "英语 L1 不预留星标宽度")
    }

    /// 重绘（无英语注入后）仍不得抹掉云端 L2 的补充槽 / 高亮 / 焦点。
    func testRedrawPreservesCloudL2FocusWithoutEnglishInjection() throws {
        let h = try makeHarness(backendCandidates: ["你", "拟"], backendKeySpans: [2, 2],
                                backendEmitsSlices: true)
        typeKeys("ni", into: h)

        let stamp = L2SelectionStamp(requestID: 9, compositionRevision: 2,
                                     configRevision: 3, privacyRevision: 4)
        let generation = try XCTUnwrap(MainActor.assumeIsolated { h.panel.currentFrame?.generation })
        MainActor.assumeIsolated {
            h.panel.setL2Supplements([
                L2SupplementCandidate(text: "尼", tokenID: 77, generation: generation, stamp: stamp),
            ])
            h.panel.setL2Highlight(0)
        }
        h.controller.supplementFocus = 0
        h.controller.seedDisplayForTesting(h.backend.frame())

        XCTAssertEqual(MainActor.assumeIsolated { h.panel.l2Supplements }.map(\.text), ["尼"],
                       "重绘不得丢弃已发布的云端 L2 补充槽")
        XCTAssertEqual(MainActor.assumeIsolated { h.panel.l2Highlight }, 0,
                       "重绘不得抹掉云端 L2 的高亮")
        XCTAssertEqual(h.controller.supplementFocus, 0, "重绘不得抹掉云端 L2 的焦点")
    }

    private func typeKeys(_ keys: String, into h: Harness) {
        for character in keys {
            XCTAssertTrue(
                h.controller.handle(keyEvent(String(character), keyCode: 0), client: h.client),
                "按键 \(character) 必须被消费"
            )
        }
    }

    // MARK: - Harness

    private struct Harness {
        let controller: InputController
        let client: RecordingInsertionClient
        let backend: ASCIIOnlyComposingBackend
        let panel: CandidatePanelController
        let store: LingxiConfigurationStore
    }

    private func makeHarness(backendCandidates: [String] = [],
                             backendKeySpans: [Int]? = nil,
                             backendCandidateKinds: [CandidateItem.Kind]? = nil,
                             backendEnglishFlags: [Bool]? = nil,
                             backendEmitsSlices: Bool = false,
                             backendDisplayPinyin: String? = nil,
                             storeIsUnreadable: Bool = false,
                             secureInputProvider: @escaping @Sendable () -> Bool = { false }) throws -> Harness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-controller-v2-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(
            fileURL: directory.appendingPathComponent("config.json")
        )
        if storeIsUnreadable {
            // 让 `configStore.load()` 真实抛错（目录不能被当成文件解码）。
            try FileManager.default.createDirectory(at: directory.appendingPathComponent("config.json"),
                                                    withIntermediateDirectories: true)
        }
        let client = RecordingInsertionClient()
        let backend = ASCIIOnlyComposingBackend(candidateTexts: backendCandidates,
                                                candidateKeySpans: backendKeySpans,
                                                candidateKinds: backendCandidateKinds,
                                                englishFlags: backendEnglishFlags,
                                                emitsCandidateSlices: backendEmitsSlices,
                                                displayPinyin: backendDisplayPinyin)
        let panel = CandidatePanelController(presentation: .offscreen)
        let bridge = RustHostBridge(
            config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45,
                               scheme: HostConfig.schemeQuanpin),
            queue: HostExecutionContext.shared.queue,
            backend: backend
        )
        let controller = InputController(
            bridge: bridge,
            panel: panel,
            client: client,
            configStore: store,
            secureInputProvider: secureInputProvider
        )
        controller.replaceL2SettingsStore(L2SettingsStore(configStore: store))
        // 契约显式化：中文全角 + 智能结构标点开启（默认值同样如此）。
        XCTAssertEqual(controller.config.chinesePunctuationMode, PunctuationMode.fullwidth.rawValue)
        XCTAssertTrue(controller.config.smartPunctuationEnabled)
        return Harness(controller: controller, client: client, backend: backend, panel: panel,
                       store: store)
    }

    private func keyEvent(_ characters: String,
                          charactersIgnoringModifiers: String? = nil,
                          keyCode: UInt16,
                          modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: charactersIgnoringModifiers ?? characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private static func stampedPayload() -> CandidateSelectionPayload {
        CandidateSelectionPayload(
            activation: 11,
            handleIdentity: 22,
            generation: 33,
            candidateRevision: 44,
            layoutRevision: 55,
            absoluteIndex: UInt32.max
        )
    }
}

// MARK: - Backend / client

/// 只接受 Rust 真实支持的组成字符（`a-z` 与 `'`）的伪后端。
///
/// 其它字符**明确记录为 reject** 且不推进 generation：不允许「假装支持」，
/// 否则控制器把数字 / 大写字母喂给引擎的 bug 会被掩盖。
private final class ASCIIOnlyComposingBackend: HostBackend {
    var wubiReady = false
    var retainsCompositionAfterEnter = false
    var retainsCompositionAfterSelection = false
    private var activeScheme = HostConfig.schemeQuanpin
    private(set) var checkedSelectionGeneration: UInt64?
    private(set) var lastSelectAllowLearning: Bool?
    func advanceGeneration() { generation &+= 1 }
    func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32) throws -> FrameSnapshot {
        checkedSelectionGeneration = generation
        guard sessionID == 1, generation == self.generation else { throw UtilityBridgeError.unsupportedBackend }
        return try process(.select(index: index, nowMs: 0))
    }
    func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32, allowLearning: Bool) throws -> FrameSnapshot {
        lastSelectAllowLearning = allowLearning
        return try selectWubiChecked(sessionID: sessionID, generation: generation, index: index)
    }
    func isWubi86Ready() throws -> Bool { wubiReady }
    private var generation: UInt64 = 1
    private var composing = false
    private var rawBytes = ""
    private let candidateTexts: [String]
    /// 每个候选的 raw key 覆盖宽度；`nil`（默认）表示完整覆盖当前 raw composition。
    private let candidateKeySpans: [Int]?
    /// 每个候选的 kind；`nil`（默认）表示普通中文词候选。
    private let candidateKinds: [CandidateItem.Kind]?
    /// 每个候选是否带 `LX_CAND_FLAG_ENGLISH`；`nil`（默认）表示都不带。
    /// 模拟 Rust EnglishLayer 产出的英语 L1 候选。
    private let englishFlags: [Bool]?
    /// 是否像真实 FFI 那样按分页返回候选切片。
    ///
    /// 默认关闭：既有控制器测试（数字槽位 / 混合 ASCII 句号）以「headless 面板没有可见
    /// 视口」为前提断言路由结果，开启后会真的选中候选、改变它们的前提。
    /// 需要验证「候选真的被画出来」的测试显式开启。
    private let emitsCandidateSlices: Bool
    /// 双拼 / 全拼方案下的展示拼音（`hcde → haode`）；`nil` 表示后端不提供 getter，
    /// 帧的 `markedText` 回退到 raw preedit（与非双拼方案一致）。
    private let displayPinyin: String?
    private(set) var rejected: [Character] = []
    private(set) var lastSelectedIndex: Int?

    init(candidateTexts: [String] = [], candidateKeySpans: [Int]? = nil,
         candidateKinds: [CandidateItem.Kind]? = nil,
         englishFlags: [Bool]? = nil,
         emitsCandidateSlices: Bool = false, displayPinyin: String? = nil) {
        self.candidateTexts = candidateTexts
        self.candidateKeySpans = candidateKeySpans
        self.candidateKinds = candidateKinds
        self.englishFlags = englishFlags
        self.emitsCandidateSlices = emitsCandidateSlices
        self.displayPinyin = displayPinyin
    }

    var raw: String { rawBytes }

    func frame() -> FrameSnapshot { snapshot(commit: nil) }

    private(set) var selectionIntents: [SelectionIntent] = []
    func process(_ event: SemanticEvent, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        selectionIntents.append(selectionIntent)
        return try process(event)
    }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        events.append("process")
        switch event {
        case let .char(byte, _):
            let character = Character(UnicodeScalar(byte))
            guard ("a"..."z").contains(character) || character == "'" else {
                // 引擎真实能力：core/crates/engine/src/composition.rs 只接受 a-z 与 '。
                rejected.append(character)
                return frame()
            }
            if activeScheme == HostConfig.schemeWubi86, !rawBytes.isEmpty,
               character == "z" || rawBytes.utf8.count == 4 { return frame() }
            rawBytes.append(character)
            composing = true
            generation &+= 1
            return frame()
        case .backspace:
            // Like the real FFI, even an empty/no-op key publishes a new generation.
            generation &+= 1
            if !rawBytes.isEmpty { rawBytes.removeLast() }
            composing = !rawBytes.isEmpty
            return frame()
        case .enter:
            // Like the real FFI, even an empty/no-op key publishes a new generation.
            // 引擎对空组合的 Enter 不提交任何内容，但 FFI 仍推进 generation。
            generation &+= 1
            guard composing, !retainsCompositionAfterEnter else { return frame() }
            let committed = rawBytes
            rawBytes = ""
            composing = false
            return snapshot(commit: committed.isEmpty ? nil : committed)
        case .space:
            // Like the real FFI, even an empty/no-op key publishes a new generation.
            // 引擎对空组合的 Space（`select(0)` 越界）不提交任何内容。
            generation &+= 1
            guard composing else { return frame() }
            rawBytes = ""
            composing = false
            return snapshot(commit: candidateTexts.first ?? "你")
        case .escape:
            // Like the real FFI, even an empty/no-op key publishes a new generation.
            generation &+= 1
            return frame()
        case let .select(index, _):
            lastSelectedIndex = Int(index)
            guard composing else { return frame() }
            if !retainsCompositionAfterSelection {
                rawBytes = ""
                composing = false
            }
            generation &+= 1
            let text = Int(index) < candidateTexts.count ? candidateTexts[Int(index)] : "你"
            return snapshot(commit: text)
        case .reset:
            generation &+= 1
            rawBytes = ""
            composing = false
            return frame()
        default:
            return frame()
        }
    }

    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame() }
    /// 真实后端会按 generation / 分页返回候选切片；`emitsCandidateSlices` 开启时
    /// 这里同样按当前顺序切，让候选帧能走完横排导航 + `panel.show` 的正常显示路径。
    func querySlice(expectedGeneration: UInt64, start: UInt32,
                    limit: UInt32) throws -> CandidateSliceSnapshot {
        guard emitsCandidateSlices else {
            return CandidateSliceSnapshot(generation: generation, sessionId: 1, total: 0,
                                          actualStart: 0, items: [], hasMore: false)
        }
        let items = currentCandidates()
        let total = items.count
        let from = min(Int(start), total)
        let to = min(from + Int(limit), total)
        return CandidateSliceSnapshot(generation: generation, sessionId: 1, total: UInt32(total),
                                      actualStart: UInt32(from), items: Array(items[from..<to]),
                                      hasMore: to < total)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        frame()
    }
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot {
        activeScheme = scheme
        return frame()
    }
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot { frame() }
    private(set) var learningFrameReads = 0
    private(set) var learningFrameGeneration: UInt64?
    var learningRefreshCommit: String?
    func setLearningEnabledAndReadFrame(_ enabled: Bool) throws -> FrameSnapshot? {
        let changed = learningFlags.last != enabled
        setLearningEnabled(enabled)
        learningFrameReads += 1
        if changed, composing { advanceGeneration() }
        learningFrameGeneration = generation
        return snapshot(commit: learningRefreshCommit)
    }
    private(set) var learningFlags: [Bool] = []
    private(set) var events: [String] = []
    func setLearningEnabled(_ enabled: Bool) {
        learningFlags.append(enabled)
        events.append("setLearning(\(enabled))")
    }
    func destroy() {}

    /// 当前帧候选：默认 keySpan = 当前 raw composition 全宽（真实后端的整段拼音候选）；
    /// 需要模拟「只覆盖前缀」的部分候选时显式传 candidateKeySpans。
    private func currentCandidates() -> [CandidateItem] {
        guard composing else { return [] }
        let fullSpan = max(rawBytes.count, 1)
        return candidateTexts.enumerated().map { index, text -> CandidateItem in
            let span = candidateKeySpans.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? fullSpan
            let kind = candidateKinds.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? .word
            let flags: UInt32 = (englishFlags.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? false)
                ? CandidateItem.Flag.english : 0
            return CandidateItem(text: text, keySpan: span, kind: kind, source: .static, flags: flags)
        }
    }

    private func snapshot(commit: String?) -> FrameSnapshot {
        let candidates = currentCandidates()
        return FrameSnapshot(
            generation: generation,
            sessionId: 1,
            preedit: composing ? [PreeditSegment(text: rawBytes, kind: .pending)] : [],
            candidates: candidates,
            windowStart: 0,
            highlight: 0,
            // 与真实 FFI 一致：只有组成中才有展示拼音；raw preedit 不被改写。
            displayPinyin: composing ? displayPinyin : nil,
            commit: commit,
            hasMore: false,
            truncated: false,
            persistHint: 0,
            error: nil
        )
    }
}

/// 只记录 `insertText`；不接触真实客户端。
final class RecordingInsertionClient: NSObject, IMKTextInput {
    private(set) var inserted: [String] = []
    private(set) var marked: [String] = []
    var onNextMarkedText: (() -> Void)?
    var onNextInsertText: (() -> Void)?

    func insertText(_ string: Any!, replacementRange: NSRange) {
        guard let text = string as? String else { return }
        inserted.append(text)
        let callback = onNextInsertText
        onNextInsertText = nil
        callback?()
    }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        marked.append((string as? String) ?? (string as? NSAttributedString)?.string ?? "")
        let callback = onNextMarkedText
        onNextMarkedText = nil
        callback?()
    }
    private var document: NSString { inserted.joined() as NSString }
    func selectedRange() -> NSRange { NSRange(location: document.length, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        guard NSMaxRange(range) <= document.length else { return nil }
        return NSAttributedString(string: document.substring(with: range))
    }
    func length() -> Int { document.length }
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
    func bundleIdentifier() -> String! { "com.lingxi.test.controllerv2" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "controllerv2-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
