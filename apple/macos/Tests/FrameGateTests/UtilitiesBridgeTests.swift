import Foundation
import XCTest
@testable import RustHostBridge
import RustHostBridgeFFI
import HostSupport
import TranslationContracts

final class UtilitiesBridgeTests: XCTestCase {
    func testTypedCommandsUseRealFFIAndReturnOwnedSnapshots() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("test.tsv")
        try "你\tni\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 6, scheme: HostConfig.schemeQuanpin)
        let bridge = RustHostBridge(config: config, queue: DispatchQueue(label: "utility-test"), backend: try RustFFIBackend(config: config))
        _ = try bridge.utilities(.configure(datesEnabled: true, vShortcutsEnabled: true), context: .init(targetToken: 7))
        _ = try bridge.utilities(.loadEmojiSearch("# lingxi-emoji-search-resource-v1 id category zh en aliases text\n0001\temoji\t\thappy\t\t😀\n0002\temoji\t笑\tlaugh\txiao\t😂\n"), context: .init(targetToken: 7))
        _ = try bridge.utilities(.open(.emoji), context: .init(targetToken: 7))
        let search = try bridge.utilities(.search("happy"), context: .init(targetToken: 7))
        XCTAssertEqual(search.utility.items.first?.text, "😀")
        XCTAssertNil(search.utility.notice)
        _ = try bridge.utilities(.open(.dateTime), context: .init(targetToken: 7))
        _ = try bridge.utilities(.dateTime(.init(year: 2026, month: 11, day: 10, weekday: 2, hour: 15, minute: 52, second: 9, timezone: "Asia/Shanghai")), context: .init(targetToken: 7))
        let first = try bridge.utilities(.search("riqi"), context: .init(targetToken: 7))
        XCTAssertEqual(first.utility.items.first?.text, "2026年11月10日")
        let token = try XCTUnwrap(first.utility.items.first?.token)
        let formatted = try bridge.utilities(.formatCommit(text: "你好Linux", hanLatin: true,
            hanDigit: false, left: nil, right: nil, policy: .eligible), context: .init(targetToken: 99))
        XCTAssertEqual(formatted.utility.formatted?.text, "你好 Linux")
        XCTAssertEqual(formatted.utility.formatted?.utf16Length, 8)
        XCTAssertEqual(formatted.utility.revision, first.utility.revision)
        XCTAssertEqual(formatted.utility.query, first.utility.query)
        let selected = try bridge.utilities(.select(token), context: .init(targetToken: 7))
        XCTAssertEqual(selected.utility.commitPlan?.text, "2026年11月10日")
        _ = try bridge.utilities(.close, context: .init(targetToken: 7))
        XCTAssertEqual(first.utility.items.first?.text, "2026年11月10日")
        XCTAssertEqual(selected.utility.commitPlan?.text, "2026年11月10日")
    }

    func testTranslationRoundTripUsesOneRustRequestAndOneCommitPlan() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("test.tsv")
        try "你\tni\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 6, scheme: HostConfig.schemeQuanpin)
        let bridge = RustHostBridge(config: config, queue: DispatchQueue(label: "translation-test"), backend: try RustFFIBackend(config: config))
        let context = UtilityContext(targetToken: 7)
        _ = try bridge.utilities(.translationEnter, context: context)
        _ = try bridge.utilities(.translationConfigure(enabled: true, configured: true, providerKind: .local, providerRevision: 2), context: context)
        let initial = try bridge.utilities(.translationChangeSource(.directForeign), context: context)
        let revision = try XCTUnwrap(initial.utility.translation?.sourceRevision)
        let edited = try bridge.utilities(.translationEdit(revision: revision, start: 0, end: 0, replacement: "can"), context: context)
        XCTAssertNil(edited.frame.commit)
        let wake = try XCTUnwrap(edited.utility.translationEffects?.compactMap { effect -> UInt64? in
            if case .wake(let generation, _) = effect { return generation }; return nil
        }.first)
        let issued = try bridge.utilities(.translationWake(wake), context: .init(nowMs: 500, targetToken: 7))
        let request = try XCTUnwrap(issued.utility.translationEffects?.compactMap { effect -> TranslationRequest? in
            if case .request(let request) = effect { return request }; return nil
        }.first)
        XCTAssertEqual(request.source, "can")
        XCTAssertEqual(request.targetLanguage, .zh)
        let ready = try bridge.utilities(.translationResult(.init(request: request, text: "可以")), context: .init(nowMs: 600, targetToken: 7))
        XCTAssertEqual(ready.utility.translation?.status, "ready")
        let commit = try bridge.utilities(.translationCommit, context: .init(nowMs: 601, targetToken: 7))
        XCTAssertEqual(commit.utility.commitPlan?.text, "可以")
        XCTAssertFalse(commit.utility.commitPlan?.registersProducedSentence ?? true)
        let duplicate = try bridge.utilities(.translationCommit, context: .init(nowMs: 602, targetToken: 7))
        XCTAssertNil(duplicate.utility.commitPlan)
    }

    func testDecodesVersionedUtilityFrameAndCommitPlan() throws {
        let payload = Data(#"""
        {
          "version": 1,
          "revision": 4,
          "mode": "tool",
          "query": "riqi",
          "items": [{"id":"date-0","label":"2026年11月10日","text":"2026年11月10日","kind":"datetime","token":9,"snapshot_revision":4}],
          "selected_index": 0,
          "has_more": false,
          "notice": null,
          "requested_item_ids": ["date-0"],
          "commit_plan": {"id": 2,"target_token": 7,"text":"2026年11月10日","origin":"datetime","format":"eligible"},
          "translation": null
        }
        """#.utf8)

        let frame = try UtilityFrameSnapshot.decode(payload: payload)
        XCTAssertEqual(frame.version, 1)
        XCTAssertEqual(frame.items.first?.text, "2026年11月10日")
        XCTAssertEqual(frame.commitPlan?.targetToken, 7)
    }

    func testFormattingCommandPreservesTargetAndExplicitPolicy() throws {
        let data = try UtilityCommand.formatCommit(text: "你好Linux", hanLatin: true, hanDigit: false,
            left: "文", right: nil, policy: .eligible).encoded(context: .init(targetToken: 7))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payload = try XCTUnwrap(json["payload"] as? [String: Any])
        XCTAssertEqual(json["command"] as? String, "format_commit")
        XCTAssertEqual(json["target_token"] as? Int, 7)
        XCTAssertEqual(payload["text"] as? String, "你好Linux")
        XCTAssertEqual(payload["policy"] as? String, "eligible")
        XCTAssertEqual(payload["han_latin"] as? Bool, true)
        XCTAssertEqual(payload["left"] as? String, "文")
    }

    func testRejectsUnknownUtilityVersion() {
        let payload = Data(#"{"version":2,"revision":0,"mode":"closed","query":"","items":[],"selected_index":null,"has_more":false,"notice":null,"requested_item_ids":[],"commit_plan":null,"translation":null}"#.utf8)
        XCTAssertThrowsError(try UtilityFrameSnapshot.decode(payload: payload)) { error in
            guard let bridgeError = error as? UtilityBridgeError else {
                XCTFail("unexpected error: \(error)")
                return
            }
            XCTAssertEqual(bridgeError, .unsupportedVersion(2))
        }
    }
}
