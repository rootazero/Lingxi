import Dispatch
import Foundation
import LingxiDictionaryStorage
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// Swift ↔ Rust v5 接线：英文补全与 emoji 由 Rust 统一产出，Swift 只编码配置与解码帧。
///
/// 全部资源都是本测试写入临时目录的小型 fixture（中文 TSV、english-resource-v2、
/// emoji-resource-v1），不读用户配置，也不依赖构建产物。
final class RustFFIBackendLocalCandidateTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-local-candidates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.chinese.write(to: url("chinese.tsv"), atomically: true, encoding: .utf8)
        try Self.english.write(to: url("english.tsv"), atomically: true, encoding: .utf8)
        try Self.emoji.write(to: url("emoji.tsv"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// `applic` 同帧给出 Rust 英文补全（带英文 flag）与中文候选；选择补全上屏完整单词。
    func testApplicFrameMixesEnglishCompletionAndChineseThenCommitsCompletion() throws {
        let backend = try makeBackend()
        defer { backend.destroy() }

        let frame = try type("applic", into: backend)
        let english = frame.candidates.filter(\.isEnglish).map(\.text)
        XCTAssertTrue(english.contains("application"), "\(frame.candidates)")
        XCTAssertTrue(frame.candidates.contains { !$0.isEnglish && $0.kind != .raw && $0.kind != .emoji },
                      "同帧仍有中文候选: \(frame.candidates)")
        let index = try XCTUnwrap(frame.candidates.firstIndex { $0.text == "application" })
        let committed = try backend.process(.select(index: frame.windowStart + UInt32(index), nowMs: 2))
        XCTAssertEqual(committed.commit, "application")
    }

    /// `haha` 的 emoji 是普通 kind=5 候选：无英文 flag，选择后上屏 emoji 本身。
    func testEmojiIsOrdinaryKindFiveCandidateAndCommits() throws {
        let backend = try makeBackend()
        defer { backend.destroy() }

        let frame = try type("haha", into: backend)
        let index = try XCTUnwrap(frame.candidates.firstIndex { $0.kind == .emoji }, "\(frame.candidates)")
        let emoji = frame.candidates[index]
        XCTAssertEqual(emoji.text, "😄")
        XCTAssertFalse(emoji.isEnglish)
        XCTAssertEqual(emoji.flags, 0)
        XCTAssertEqual(frame.candidates.first?.text, "哈哈", "emoji 不抢中文首位")
        let committed = try backend.process(.select(index: frame.windowStart + UInt32(index), nowMs: 2))
        XCTAssertEqual(committed.commit, "😄")
    }

    /// 两个开关各自只移除自己的候选族。
    func testLocalCandidateTogglesAreIndependent() throws {
        let noEnglish = try makeBackend(englishCandidatesEnabled: false)
        defer { noEnglish.destroy() }
        XCTAssertFalse(try type("applic", into: noEnglish).candidates.contains(where: \.isEnglish))
        _ = try noEnglish.process(.escape(nowMs: 3))
        XCTAssertTrue(try type("haha", into: noEnglish).candidates.contains { $0.kind == .emoji })

        let noEmoji = try makeBackend(emojiCandidatesEnabled: false)
        defer { noEmoji.destroy() }
        XCTAssertFalse(try type("haha", into: noEmoji).candidates.contains { $0.kind == .emoji })
        _ = try noEmoji.process(.escape(nowMs: 3))
        XCTAssertTrue(try type("applic", into: noEmoji).candidates.contains { $0.text == "application" })
    }

    /// 缺失或格式错误的 emoji 资源只关闭 emoji：宿主照常创建，中文与英文不受影响。
    func testMissingOrMalformedEmojiResourceFailsClosed() throws {
        try "# not-an-emoji-resource\nhaha\t😄\n".write(to: url("malformed.tsv"), atomically: true, encoding: .utf8)
        for path in [url("missing.tsv").path, url("malformed.tsv").path] {
            let backend = try makeBackend(emojiPath: path)
            defer { backend.destroy() }
            let haha = try type("haha", into: backend)
            XCTAssertFalse(haha.candidates.contains { $0.kind == .emoji }, path)
            XCTAssertEqual(haha.candidates.first?.text, "哈哈", path)
            _ = try backend.process(.escape(nowMs: 3))
            XCTAssertTrue(try type("applic", into: backend).candidates.contains { $0.text == "application" }, path)
        }
    }

    /// 词库热替换沿用创建时的英文 / emoji 资源路径，并应用新配置里的开关。
    func testReloadKeepsResourcePathsAndAppliesNewToggles() throws {
        let backend = try makeBackend()
        defer { backend.destroy() }

        _ = try backend.reloadDictionaries(config())
        XCTAssertTrue(try type("haha", into: backend).candidates.contains { $0.kind == .emoji })
        _ = try backend.process(.escape(nowMs: 3))
        XCTAssertTrue(try type("applic", into: backend).candidates.contains { $0.text == "application" })
        _ = try backend.process(.escape(nowMs: 3))

        _ = try backend.reloadDictionaries(config(englishCandidatesEnabled: false, emojiCandidatesEnabled: false))
        let haha = try type("haha", into: backend)
        XCTAssertFalse(haha.candidates.contains { $0.kind == .emoji || $0.isEnglish })
        XCTAssertEqual(haha.candidates.first?.text, "哈哈")
    }

    func testAuxiliarySidecarFiltersWithoutChangingCandidateOrCommitText() throws {
        let table = url("auxiliary.tsv")
        try "哈哈\tns\n哈\ths\n阿\tnz\n啊\tnh\n爬\thp\n".write(to: table, atomically: true, encoding: .utf8)
        let backend = try makeBackend()
        defer { backend.destroy() }
        let counts = try backend.inspectAuxiliaryTable(path: table.path, rule: .none)
        XCTAssertEqual(counts.usable, 5)
        _ = try backend.loadAuxiliaryTable(path: table.path, rule: .none)
        _ = try backend.setAuxiliaryConfig(AuxiliaryConfig(enabled: true, trigger: 59, showAnnotations: false, keepEmpty: true))
        _ = try type("haha", into: backend)
        XCTAssertTrue(backend.canAcceptInputKey(59))
        let filtered = try type(";n", into: backend)
        let candidate = try XCTUnwrap(filtered.candidates.first)
        XCTAssertEqual(candidate.text, "哈哈")
        XCTAssertEqual(candidate.displayText, "哈哈 [ns]")
        XCTAssertEqual(candidate.keySpan, 4)
        XCTAssertEqual(filtered.auxiliarySegment, ";n")
        XCTAssertFalse(filtered.markedText.contains(";"))
        XCTAssertTrue(filtered.panelEchoText.hasSuffix(";n"))
        let generation = filtered.generation
        let slice = try backend.querySlice(expectedGeneration: generation, start: 0, limit: 32)
        XCTAssertEqual(slice.items.first?.displayText, "哈哈 [ns]")
        _ = try backend.setAuxiliaryConfig(AuxiliaryConfig(enabled: true, trigger: 59, showAnnotations: false, keepEmpty: true))
        XCTAssertNotNil(try backend.auxiliaryView(expectedGeneration: generation))
        let committed = try XCTUnwrap(backend.process(.space(nowMs: 2)))
        XCTAssertEqual(committed.commit, "哈哈")
        XCTAssertNil(try backend.auxiliaryView(expectedGeneration: generation))
    }

    func testUnmatchedAuxiliaryCodeKeepsTheCompositionAndSelectsNothing() throws {
        let table = url("auxiliary.tsv")
        try "哈哈\tns\n哈\ths\n".write(to: table, atomically: true, encoding: .utf8)
        let backend = try makeBackend()
        defer { backend.destroy() }
        _ = try backend.loadAuxiliaryTable(path: table.path, rule: .none)
        _ = try backend.setAuxiliaryConfig(AuxiliaryConfig(enabled: true, trigger: 59, showAnnotations: false, keepEmpty: true))
        XCTAssertFalse(try type("haha", into: backend).matchesNothing)
        XCTAssertFalse(try type(";", into: backend).matchesNothing)
        let unmatched = try type("q", into: backend)
        XCTAssertEqual(unmatched.candidates, [])
        XCTAssertTrue(unmatched.matchesNothing)
        let space = try XCTUnwrap(backend.process(.space(nowMs: 2)))
        XCTAssertNil(space.commit)
        XCTAssertTrue(space.matchesNothing)
    }

    func testFailedSelectedTableUnloadsRuntimeWhileRawLoadRemainsAtomic() throws {
        let table = url("auxiliary.tsv")
        try "哈哈\tns\n哈\ths\n".write(to: table, atomically: true, encoding: .utf8)
        let backend = try makeBackend()
        defer { backend.destroy() }
        let bridge = RustHostBridge(config: config(), queue: DispatchQueue(label: "auxiliary-runtime-state"), backend: backend)
        let options = AuxiliaryConfig(enabled: true, trigger: 59, showAnnotations: false, keepEmpty: true)
        try bridge.applyAuxiliaryRuntime(config: options, table: .available(auxiliaryItem(table)))
        let baseline = try type("haha", into: backend)
        XCTAssertTrue(try XCTUnwrap(backend.auxiliaryView(expectedGeneration: baseline.generation)).isAvailable)
        let missing = url("missing-auxiliary.tsv").path
        XCTAssertThrowsError(try backend.loadAuxiliaryTable(path: missing, rule: .none))
        XCTAssertTrue(try XCTUnwrap(backend.auxiliaryView(expectedGeneration: baseline.generation)).isAvailable)
        XCTAssertTrue(backend.canAcceptInputKey(59))

        XCTAssertThrowsError(try bridge.applyAuxiliaryRuntime(
            config: options, table: .available(auxiliaryItem(URL(fileURLWithPath: missing)))))
        _ = try backend.process(.escape(nowMs: 2))
        let plain = try type("haha", into: backend)
        XCTAssertFalse(try XCTUnwrap(plain.auxiliaryView).isAvailable)
        XCTAssertFalse(backend.canAcceptInputKey(59))
        XCTAssertEqual(plain.candidates.first?.text, "哈哈")
        XCTAssertEqual(try backend.process(.space(nowMs: 3)).commit, "哈哈")
    }

    // MARK: - fixtures

    private func auxiliaryItem(_ table: URL) -> AuxiliaryTableLibraryItem {
        let id = table.deletingPathExtension().lastPathComponent
        return .init(reference: .init(origin: .imported, id: id),
                     manifest: .init(id: id, displayName: id, wordRule: .none, tableSHA256: "0",
                                     sourceKind: .userImport, sourceName: table.lastPathComponent,
                                     redistribution: .userSupplied, licenseEvidence: "test",
                                     recordCounts: .init(read: 1, usable: 1)),
                     tableURL: table, manifestURL: nil)
    }

    /// 宿主默认从 bundle 读取的本地候选资源名由 Rust 后端持有（打包脚本按同名注入）。
    func testBundleResourceNamesAreOwnedByRustBackend() {
        XCTAssertEqual(RustFFIBackend.englishResourceName, "english-words")
        XCTAssertEqual(RustFFIBackend.emojiResourceName, "emoji-annotations")
    }

    private static let chinese = "哈哈\tha ha\t9000\n哈\tha\t8000\n阿\ta\t7000\n啊\ta\t6000\n爬\tpa\t5000\n"
    /// english-resource-v2 要求 key 严格升序，否则整份资源 fail-closed。
    private static let english = (["# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories"]
        + ["app", "apple", "applicant", "application"].map { "\($0)\t\($0)\t9000\tmeasured\ttest\tenglish" })
        .joined(separator: "\n") + "\n"
    private static let emoji = "# lingxi-emoji-resource-v1 word emoji\n哈哈\t😄\n"

    private func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    private func config(englishCandidatesEnabled: Bool = true, emojiCandidatesEnabled: Bool = true) -> HostConfig {
        HostConfig(dictPath: url("chinese.tsv").path, learnDir: "", pageSize: 8,
                   scheme: HostConfig.schemeQuanpin,
                   englishCandidatesEnabled: englishCandidatesEnabled,
                   emojiCandidatesEnabled: emojiCandidatesEnabled)
    }

    private func makeBackend(englishCandidatesEnabled: Bool = true,
                             emojiCandidatesEnabled: Bool = true,
                             emojiPath: String? = nil) throws -> RustFFIBackend {
        try RustFFIBackend(config: config(englishCandidatesEnabled: englishCandidatesEnabled,
                                          emojiCandidatesEnabled: emojiCandidatesEnabled),
                           englishPath: url("english.tsv").path,
                           emojiPath: emojiPath ?? url("emoji.tsv").path)
    }

    private func type(_ keys: String, into backend: RustFFIBackend) throws -> FrameSnapshot {
        try keys.utf8.reduce(nil as FrameSnapshot?) { _, byte in try backend.process(.char(byte, nowMs: 1)) }!
    }
}
