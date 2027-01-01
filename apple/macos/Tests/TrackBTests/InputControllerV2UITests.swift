import AIHostBridge
import LearningTestSupport
import AppKit
@testable import CandidatePanelController
import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
import RustHostBridgeFFI
import XCTest
import Testing

final class InputControllerV2UITests: XCTestCase {
    @MainActor
    func testLegacyFirstExpandDirectiveShowsAllExpandedRowsOnFirstPress() throws {
        let h = UIHarness()
        let collapsed = try XCTUnwrap(h.panel.currentViewport)
        XCTAssertEqual(collapsed.rows.count, 1)

        XCTAssertTrue(h.press(30, characters: "]"))

        let expanded = try XCTUnwrap(h.panel.currentViewport)
        XCTAssertTrue(h.panel.isExpanded)
        XCTAssertEqual(expanded.rows.count, CandidateLayoutEngine.expandedRows)
    }

    @MainActor
    func testFirstExpandRefreshesWhenVisibleSnapshotBecameStale() throws {
        let h = UIHarness()
        _ = try XCTUnwrap(h.panel.currentViewport)
        h.controller.navigation?.invalidateLayout()

        XCTAssertTrue(h.press(30, characters: "]"))

        let expanded = try XCTUnwrap(h.panel.currentViewport)
        XCTAssertTrue(h.panel.isExpanded)
        XCTAssertEqual(expanded.rows.count, CandidateLayoutEngine.expandedRows)
    }

    @MainActor
    func testFirstExpandRepairsMissingVisibleSnapshot() throws {
        let h = UIHarness()
        let frame = try XCTUnwrap(h.panel.currentFrame)
        h.panel.update(frame: frame)
        XCTAssertNil(h.panel.visibleSnapshot)

        XCTAssertTrue(h.press(30, characters: "]"))

        _ = try XCTUnwrap(h.panel.currentViewport)
        XCTAssertTrue(h.panel.isExpanded)
    }

    @MainActor
    func testProductionMeasurementAndPreflightUseRealPanel() throws {
        let h = UIHarness()
        XCTAssertNotNil(h.controller.trackBInitialV2PageCount())
        XCTAssertTrue(h.controller.trackBCanPublishV2(geometryRevision: 1))
        XCTAssertTrue(h.client.insertions.isEmpty)
        XCTAssertEqual(h.client.marks.count, 1)
    }

    /// 真实 Rust + 生产 InputController：`applic` 同帧给出英文补全与中文；补全经统一 L1 选择上屏。
    @MainActor
    func testRustEnglishCompletionMixesWithChineseAndCommitsThroughL1() throws {
        let h = try localCandidateHarness()
        typeThroughController("applic", into: h)

        let frame = try XCTUnwrap(h.panel.currentFrame)
        XCTAssertTrue(frame.candidates.contains { !$0.isEnglish && $0.kind != .raw && $0.kind != .emoji },
                      "同帧仍有中文候选: \(frame.candidates.map(\.text))")
        XCTAssertTrue(h.panel.l2Supplements.isEmpty, "英文不得再走 Swift 补充槽")
        XCTAssertNil(h.panel.leadEnglish, "英文不得再走 Swift lead 槽")
        let index = try XCTUnwrap(frame.candidates.firstIndex { $0.text == "application" && $0.isEnglish },
                                  "\(frame.candidates.map(\.text))")
        let payload = try XCTUnwrap(h.panel.visibleSnapshot?.payload(forAbsolute: frame.windowStart + UInt32(index)))
        XCTAssertFalse(payload.isSupplement)
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions.last, "application")
    }

    /// emoji 是普通 kind=5 L1 候选：不抢中文首位、无英文 flag，选择后上屏 emoji。
    @MainActor
    func testRustEmojiIsOrdinaryCandidateAndCommits() throws {
        let h = try localCandidateHarness()
        typeThroughController("haha", into: h)

        let frame = try XCTUnwrap(h.panel.currentFrame)
        XCTAssertEqual(frame.candidates.first?.text, "哈哈")
        let index = try XCTUnwrap(frame.candidates.firstIndex { $0.kind == .emoji }, "\(frame.candidates.map(\.text))")
        XCTAssertEqual(frame.candidates[index].text, "😄")
        XCTAssertFalse(frame.candidates[index].isEnglish)
        let payload = try XCTUnwrap(h.panel.visibleSnapshot?.payload(forAbsolute: frame.windowStart + UInt32(index)))
        XCTAssertFalse(payload.isSupplement)
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions.last, "😄")
    }

    /// config.json 中两个开关经 `initialHostConfig` 各自只关掉自己的候选族。
    @MainActor
    func testRustLocalCandidateTogglesFromConfigAreIndependent() throws {
        for (english, emoji) in [(false, true), (true, false)] {
            let directory = try temporaryDirectory()
            let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
            var configuration = try store.load()
            configuration.englishCandidatesEnabled = english
            configuration.emojiCandidatesEnabled = emoji
            try store.save(configuration)
            let h = try localCandidateHarness(configStore: store)

            typeThroughController("applic", into: h)
            let applic = try XCTUnwrap(h.panel.currentFrame)
            XCTAssertEqual(applic.candidates.contains(where: \.isEnglish), english, "english=\(english) emoji=\(emoji)")
            XCTAssertTrue(h.press(53, characters: "\u{1b}"))

            typeThroughController("haha", into: h)
            let haha = try XCTUnwrap(h.panel.currentFrame)
            XCTAssertEqual(haha.candidates.contains { $0.kind == .emoji }, emoji, "english=\(english) emoji=\(emoji)")
            XCTAssertEqual(haha.candidates.first?.text, "哈哈")
        }
    }

    @MainActor
    private func typeThroughController(_ keys: String, into h: RealUIHarness) {
        for character in keys { XCTAssertTrue(h.press(0, characters: String(character)), "按键 \(character) 必须被消费") }
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-ui-local-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    /// 小型 fixture（同 RustFFIBackendLocalCandidateTests）：中文 TSV、english-resource-v2（key 严格升序）、
    /// emoji-resource-v1。
    @MainActor
    private func localCandidateHarness(configStore: LingxiConfigurationStore? = nil) throws -> RealUIHarness {
        let directory = try temporaryDirectory()
        let chinese = directory.appendingPathComponent("chinese.tsv")
        let english = directory.appendingPathComponent("english.tsv")
        let emoji = directory.appendingPathComponent("emoji.tsv")
        try "哈哈\tha ha\t9000\n哈\tha\t8000\n阿\ta\t7000\n啊\ta\t6000\n爬\tpa\t5000\n"
            .write(to: chinese, atomically: true, encoding: .utf8)
        try ((["# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories"]
            + ["app", "apple", "applicant", "application"].map { "\($0)\t\($0)\t9000\tmeasured\ttest\tenglish" })
            .joined(separator: "\n") + "\n").write(to: english, atomically: true, encoding: .utf8)
        try "# lingxi-emoji-resource-v1 word emoji\n哈哈\t😄\n".write(to: emoji, atomically: true, encoding: .utf8)
        return try RealUIHarness(test: self, dictPath: chinese.path, englishPath: english.path,
                                 emojiPath: emoji.path, configStore: configStore)
    }


    // nihap 只能选择 ni 前缀；即使撤销纠错，窄屏下也必须有多行纯 L1。
    @MainActor
    private func expansionHarness() throws -> RealUIHarness {
        let path = try temporaryDirectory().appendingPathComponent("expanded.tsv")
        let entries = ["你", "泥", "拟", "逆", "妮", "腻", "倪", "尼", "匿", "霓", "溺", "昵"]
        let rows = entries.enumerated().map { "\($0.element)\tni\t\(9000 - $0.offset)" }
        try (rows + ["好\thao\t8000", "你好\tni hao\t9500"]).joined(separator: "\n")
            .write(to: path, atomically: true, encoding: .utf8)
        return try RealUIHarness(test: self, dictPath: path.path)
    }

    @MainActor
    func testV2FirstExpandRepairsMissingVisibleSnapshot() throws {
        let h = try expansionHarness()
        try h.prepare(); h.publish()
        let frame = try XCTUnwrap(h.panel.currentFrame)
        h.panel.update(frame: frame)
        XCTAssertNil(h.panel.visibleSnapshot)

        XCTAssertTrue(h.press(30, characters: "]"))

        let expanded = try XCTUnwrap(h.panel.currentViewport)
        XCTAssertTrue(h.panel.isExpanded)
        XCTAssertGreaterThan(expanded.rows.count, 1)
        XCTAssertFalse(h.panel.visibleSnapshot?.isAIActive ?? true)
        XCTAssertNil(h.controller.installedV2Publication)
    }

    @MainActor
    func testRealFinalizeBindsProductionPanelWithoutLegacySetViewOrDocumentWrite() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare()
        let originalMarks = h.client.marks.count
        h.publish()
        let p = try XCTUnwrap(h.controller.installedV2Publication)
        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        XCTAssertTrue(visible.isAIActive)
        XCTAssertFalse(p.correctionIndices.isEmpty)
        XCTAssertEqual(h.panel.currentFrame?.generation, p.receipt.frameGeneration,
            "真实 finalize generation 未被额外 legacy setView 推进")
        XCTAssertEqual(visible.stableIDs.count, visible.absoluteIndices.count)
        XCTAssertEqual(visible.correctionIndices, p.correctionIndices.intersection(visible.absoluteIndices))
        XCTAssertTrue(h.client.insertions.isEmpty)
        XCTAssertEqual(h.client.marks.count, originalMarks)
        XCTAssertEqual(try h.ai.snapshot().identity.frame_generation, p.receipt.frameGeneration)
    }

    @MainActor
    func testSameTupleTypedNavigationRebindsAuthorityAndRejectsOldPayload() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare(); h.publish()
        let before = try XCTUnwrap(h.controller.installedV2Publication)
        let old = try XCTUnwrap(h.panel.visibleSnapshot?.payload(forHighlight: before.highlight))
        XCTAssertTrue(h.controller.navigateV2(.reconcile))
        let after = try XCTUnwrap(h.controller.installedV2Publication)
        XCTAssertEqual(after.receipt.frameGeneration, before.receipt.frameGeneration)
        XCTAssertGreaterThan(after.stamp.generation, before.stamp.generation)
        XCTAssertGreaterThan(after.stamp.inputEpoch, before.stamp.inputEpoch)
        XCTAssertEqual(h.coordinator.generation, after.stamp.generation)
        XCTAssertEqual(h.coordinator.inputEpoch, after.stamp.inputEpoch)
        XCTAssertTrue(h.controller.selectCandidate(payload: old))
        XCTAssertTrue(h.client.insertions.isEmpty)
        let fresh = try XCTUnwrap(h.panel.visibleSnapshot?.payload(forHighlight: after.highlight))
        XCTAssertTrue(h.controller.selectCandidate(payload: fresh))
        XCTAssertEqual(h.client.insertions.count, 1)
        XCTAssertTrue(h.controller.selectCandidate(payload: fresh))
        XCTAssertEqual(h.client.insertions.count, 1)
    }

    @MainActor
    func testV2CorrectionSelectionAcknowledgesOnlyAnActualPlatformReceipt() throws {
        let h = try RealUIHarness(test: self)
        h.client.supportsReceipt = true
        try h.prepare(); h.publish()
        let payload = try h.highlightCorrection()
        let raw = try XCTUnwrap(h.panel.currentFrame).rawComposition
        let key = L2FeedbackKey(input: raw, text: "你好", kind: AIL2ProofKind.correction.rawValue, reading: [raw])
        XCTAssertEqual(h.controller.l2Feedback.counter(for: key).accepted, 0)
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions, ["你好"])
        XCTAssertEqual(h.controller.l2Feedback.counter(for: key).accepted, 1)
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.controller.l2Feedback.counter(for: key).accepted, 1)
    }

    @MainActor
    func testRealMouseEntryCommitsTypedCorrectionExactlyOnce() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare(); h.publish()
        let payload = try h.highlightCorrection()
        let cell = try XCTUnwrap(h.panel.listView.currentLayout()?.cells.first {
            $0.absoluteIndex == payload.absoluteIndex
        })
        let point = CGPoint(x: cell.frame.midX, y: cell.frame.midY)
        let marks = h.client.marks.count
        let before = try h.ai.snapshot().identity.frame_generation
        h.panel.listView.beginPointerSelection(at: point)
        XCTAssertTrue(h.panel.listView.endPointerSelection(at: point))
        XCTAssertEqual(h.client.insertions, ["你好"])
        XCTAssertGreaterThan(h.client.marks.count, marks)
        XCTAssertNil(h.controller.installedV2Publication)
        let committed = try h.ai.snapshot().identity.frame_generation
        XCTAssertEqual(committed, before + 1)
        XCTAssertFalse(h.panel.listView.endPointerSelection(at: point))
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions, ["你好"])
        XCTAssertEqual(try h.ai.snapshot().identity.frame_generation, committed,
            "旧 payload 不得再次进入真实引擎选择")
    }

    @MainActor
    func testRealAXEntryCommitsTypedCorrectionExactlyOnce() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare(); h.publish()
        let payload = try h.highlightCorrection()
        let children = try XCTUnwrap(h.panel.listView.accessibilityChildren() as? [NSAccessibilityElement])
        let position = try XCTUnwrap(h.panel.visibleSnapshot?.absoluteIndices.firstIndex(of: payload.absoluteIndex))
        let element = children[position]
        let before = try h.ai.snapshot().identity.frame_generation
        XCTAssertTrue(element.accessibilityPerformPress())
        XCTAssertEqual(h.client.insertions, ["你好"])
        XCTAssertNil(h.controller.installedV2Publication)
        let committed = try h.ai.snapshot().identity.frame_generation
        XCTAssertEqual(committed, before + 1)
        XCTAssertFalse(element.accessibilityPerformPress())
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions, ["你好"])
        XCTAssertEqual(try h.ai.snapshot().identity.frame_generation, committed)
    }

    @MainActor
    func testRealNumberEntryCommitsTypedCorrectionExactlyOnce() throws {
        try assertKeyboardCorrectionCommit(key: .number)
    }

    @MainActor
    func testRealSpaceEntryCommitsTypedCorrectionExactlyOnce() throws {
        try assertKeyboardCorrectionCommit(key: .space)
    }

    @MainActor
    func testRealEnterEntryCommitsTypedCorrectionExactlyOnce() throws {
        try assertKeyboardCorrectionCommit(key: .enter)
    }

    @MainActor
    private func assertKeyboardCorrectionCommit(key: UISelectionKey) throws {
        let h = try RealUIHarness(test: self)
        try h.prepare(); h.publish()
        let payload = try h.highlightCorrection()
        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        let slot = try XCTUnwrap((UInt8(0)..<9).first { visible.payload(forSlot: $0) == payload })
        let before = try h.ai.snapshot().identity.frame_generation
        XCTAssertTrue(h.press(key.code(slot: slot), characters: key.characters(slot: slot)))
        XCTAssertEqual(h.client.insertions, ["你好"])
        XCTAssertNil(h.controller.installedV2Publication)
        let after = try h.ai.snapshot().identity.frame_generation
        XCTAssertEqual(after, before + 1, "真实引擎只选择一次，不追加 legacy setView/Select")
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions, ["你好"])
        XCTAssertEqual(try h.ai.snapshot().identity.frame_generation, after)
    }

    /// 展开是宿主侧几何变化（`packing` → span 网格），不推进 Rust publication /
    /// geometry revision，因此**保留** AI 高亮身份，也绝不写文档。
    /// 2026-10-22 修正：旧断言要求“几何变化必须撤销 publication”，那会把
    /// `isExpanded` 一起抹掉，导致首次按 `]` / `↓` 只出一行。
    @MainActor
    func testExpansionGeometryChangeKeepsRealPublicationWithoutDocumentWrite() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare(); h.publish()
        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        let old = try XCTUnwrap(visible.payload(forHighlight: visible.highlight))
        let marks = h.client.marks
        // keyboard v2：无 Shift 时 `]`(30) = 展开，`[`(33) = 收起。
        XCTAssertTrue(h.press(30, characters: "]"))
        try assertKeptWithoutWrite(h, payload: old, marks: marks)
        XCTAssertTrue(h.panel.isExpanded)
        XCTAssertGreaterThan(try XCTUnwrap(h.panel.currentViewport).rows.count, 1)
    }

    /// 收起同样是宿主侧几何变化：保留 publication，视口回到单行，不写文档。
    @MainActor
    func testCollapseGeometryChangeKeepsRealPublicationWithoutDocumentWrite() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare()
        XCTAssertTrue(h.panel.expandCandidates())
        h.publish()
        XCTAssertTrue(h.panel.isExpanded)
        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        let old = try XCTUnwrap(visible.payload(forHighlight: visible.highlight))
        let marks = h.client.marks
        XCTAssertTrue(h.press(33, characters: "["))
        try assertKeptWithoutWrite(h, payload: old, marks: marks)
        XCTAssertFalse(h.panel.isExpanded)
        XCTAssertEqual(try XCTUnwrap(h.panel.currentViewport).rows.count, 1)
    }

    /// 几何变化后 publication 仍在、面板仍认 AI 身份、且未写文档；旧 payload 必须仍可用。
    @MainActor
    private func assertKeptWithoutWrite(_ h: RealUIHarness, payload old: CandidateSelectionPayload,
                                       marks: [String], file: StaticString = #filePath,
                                       line: UInt = #line) throws {
        XCTAssertNotNil(h.controller.installedV2Publication, file: file, line: line)
        XCTAssertNotNil(h.controller.v2Geometry, file: file, line: line)
        XCTAssertTrue(h.panel.visibleSnapshot?.isAIActive ?? false, file: file, line: line)
        XCTAssertTrue(h.client.insertions.isEmpty, file: file, line: line)
        XCTAssertEqual(h.client.marks, marks, file: file, line: line)
        XCTAssertTrue(h.controller.selectCandidate(payload: old), file: file, line: line)
        XCTAssertTrue(h.client.insertions.isEmpty, file: file, line: line)
        XCTAssertEqual(h.client.marks, marks, file: file, line: line)
    }

    @MainActor
    func testFrameGateRejectsRealNavigationFrameAndRevokesWithoutDocumentWrite() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare(); h.publish()
        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        let old = try XCTUnwrap(visible.payload(forHighlight: visible.highlight))
        let marks = h.client.marks
        let frame = try XCTUnwrap(h.panel.currentFrame)
        // 仅推进真实控制器的显示闸门，FFI 返回帧仍是真实 archive 的结果。
        let newer = FrameSnapshot(generation: frame.generation + 10, sessionId: frame.sessionId,
            preedit: frame.preedit, candidates: frame.candidates, commit: nil,
            hasMore: frame.hasMore, truncated: false, persistHint: 0, error: nil)
        XCTAssertTrue(h.controller.hostContext.sync { h.controller.frameGate.acceptDisplay(newer) })
        XCTAssertTrue(h.controller.navigateV2(.reconcile))
        try assertRevokedWithoutWrite(h, old: old, marks: marks)
    }

    @MainActor
    func testSecureTransitionRevokesRealPublicationAndRejectsLatePreparedResultWithoutWrite() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare(); h.publish()
        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        let old = try XCTUnwrap(visible.payload(forHighlight: visible.highlight))
        let marks = h.client.marks
        // 平台已确认 secure 后的真实入口：发 Rust SecureChanged，不操作全局系统开关。
        h.coordinator.secureChanged(true)
        try assertRevokedWithoutWrite(h, old: old, marks: marks)
        h.publish()
        try assertRevokedWithoutWrite(h, old: old, marks: marks)
        XCTAssertNil(h.coordinator.ready)
        XCTAssertNil(h.coordinator.visibleContinuationToken)
    }

    @MainActor
    private func assertRevokedWithoutWrite(_ h: RealUIHarness, old: CandidateSelectionPayload,
                                          marks: [String], file: StaticString = #filePath,
                                          line: UInt = #line) throws {
        XCTAssertNil(h.controller.installedV2Publication, file: file, line: line)
        XCTAssertNil(h.controller.v2Geometry, file: file, line: line)
        XCTAssertFalse(h.panel.visibleSnapshot?.isAIActive ?? false, file: file, line: line)
        XCTAssertTrue(h.client.insertions.isEmpty, file: file, line: line)
        XCTAssertEqual(h.client.marks, marks, file: file, line: line)
        let after = try h.ai.snapshot().identity.frame_generation
        XCTAssertTrue(h.controller.selectCandidate(payload: old), file: file, line: line)
        XCTAssertTrue(h.client.insertions.isEmpty, file: file, line: line)
        XCTAssertEqual(h.client.marks, marks, file: file, line: line)
        XCTAssertEqual(try h.ai.snapshot().identity.frame_generation, after, file: file, line: line)
    }

    @MainActor
    func testMixedTailL1StaysReachableThroughProductionRowNavigation() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare(); h.publish()
        let original = try XCTUnwrap(h.controller.installedV2Publication)
        let tail = try XCTUnwrap(original.visibleEntries.last)
        XCTAssertNil(tail.correctionToken)
        var visited: Set<UInt32> = []
        for _ in 0..<original.totalCount {
            let visible = try XCTUnwrap(h.panel.visibleSnapshot)
            visited.formUnion(visible.absoluteIndices)
            if visited.contains(tail.absoluteIndex) { break }
            XCTAssertTrue(h.controller.navigateV2(.row(1)))
        }
        XCTAssertTrue(visited.contains(tail.absoluteIndex))
        let payload = try XCTUnwrap(h.panel.visibleSnapshot?.payload(forAbsolute: tail.absoluteIndex))
        h.controller.selectCandidate(payload: payload)
        // 原创样例 tail（泥/ni）是 nihap 的前缀，正常选择只固定前缀，不整句上屏。
        XCTAssertGreaterThan(try XCTUnwrap(h.panel.currentFrame).generation, payload.generation)
        XCTAssertEqual(h.panel.currentFrame?.preedit.first { $0.kind == .committed }?.text, tail.text)
        XCTAssertTrue(h.client.insertions.isEmpty)
        XCTAssertNil(h.controller.installedV2Publication)
    }

    /// 同一次按键完成排序撤销、L1 重取和展开，不能等待第二次按键。
    @MainActor
    func testSingleExpandDirectiveShowsAllExpandedRowsOnFirstPress() throws {
        // `]` = keyCode 30，`↓` = keyCode 125；两者在归一化后都是 `.candidateExpand`。
        for (label, code, chars) in [("]", UInt16(30), "]"), ("↓", UInt16(125), "\u{F701}")] {
            let h = try expansionHarness()
            try h.prepare(); h.publish()
            let before = try XCTUnwrap(h.controller.installedV2Publication)
            XCTAssertFalse(h.panel.isExpanded, "\(label)：前置条件应为收起态")
            let collapsedRows = try XCTUnwrap(h.panel.currentViewport).rows.count
            XCTAssertEqual(collapsedRows, 1, "\(label)：前置条件应为单行视口")

            XCTAssertTrue(h.press(code, characters: chars), "\(label)：面板快捷键必须被消费")

            XCTAssertTrue(h.panel.isExpanded, "\(label)：一次按键必须完成展开")
            let viewport = try XCTUnwrap(h.panel.currentViewport, "\(label)：展开后必须已有视口")
            // 视口最多显示 5 行；本 fixture 的候选总量较少，因此只要求首次按键
            // 立即达到可用行数，不能等第二次按键才重算 viewport。
            XCTAssertGreaterThan(viewport.rows.count, collapsedRows,
                                 "\(label)：首次展开必须立即跨过单行视口，不能等第二次按键")
            XCTAssertEqual(viewport.rows.first?.start, 0)
            XCTAssertNil(h.controller.installedV2Publication)
            XCTAssertFalse(h.panel.visibleSnapshot?.isAIActive ?? true)
            XCTAssertFalse(viewport.items.contains { before.correctionIndices.contains($0.absoluteIndex) &&
                $0.text == before.entry(forAbsolute: $0.absoluteIndex)?.text })
            XCTAssertTrue(h.client.insertions.isEmpty, "\(label)：展开不得上屏任何文本")
        }
    }

    @MainActor
    func testDelayedPromotionCannotReenterGrid() throws {
        let h = try expansionHarness()
        try h.prepare()
        let local = try XCTUnwrap(h.panel.currentViewport).items.map(\.text)
        XCTAssertTrue(h.press(30, characters: "]"))
        h.publish()
        XCTAssertNil(h.controller.installedV2Publication)
        XCTAssertEqual(Array(try XCTUnwrap(h.panel.currentViewport).items.prefix(local.count)).map(\.text), local)
        XCTAssertTrue(h.press(33, characters: "["))
        XCTAssertNil(h.controller.installedV2Publication)
        XCTAssertTrue(h.client.insertions.isEmpty)
    }

    @MainActor
    func testExpandedLocalRowNavigationKeepsViewportAndRebindsNumberSelection() throws {
        let h = try expansionHarness()
        try h.prepare()
        let local = try XCTUnwrap(h.panel.currentViewport).items.map(\.text)
        h.publish()
        let retired = try XCTUnwrap(h.panel.visibleSelectionPayload(forSlot: 0))
        XCTAssertTrue(h.press(125, characters: "\u{F701}"))
        XCTAssertTrue(h.controller.selectCandidate(payload: retired))
        XCTAssertTrue(h.client.insertions.isEmpty)
        let viewport = try XCTUnwrap(h.panel.currentViewport)
        let initial = try XCTUnwrap(h.panel.visibleSnapshot)
        let oldNumberOne = try XCTUnwrap(h.panel.visibleSelectionPayload(forSlot: 0))
        let secondRow = try XCTUnwrap(viewport.rows.dropFirst().first)

        XCTAssertTrue(h.press(125, characters: "\u{F701}"))
        let next = try XCTUnwrap(h.panel.visibleSnapshot)
        XCTAssertEqual(h.panel.currentViewport?.rows, viewport.rows)
        XCTAssertEqual(next.highlight, secondRow.start)
        XCTAssertEqual(next.candidateRevision, initial.candidateRevision, "Navigation does not replace the candidate order")
        XCTAssertGreaterThan(next.generation, initial.generation)

        XCTAssertEqual(Array(viewport.items.prefix(local.count)).map(\.text), local)
        XCTAssertEqual(h.panel.currentViewport?.rows, viewport.rows)
        XCTAssertEqual(h.panel.visibleSnapshot?.highlight, secondRow.start)
        let numberOne = try XCTUnwrap(h.panel.visibleSelectionPayload(forSlot: 0))
        XCTAssertEqual(numberOne.absoluteIndex, secondRow.start)
        XCTAssertEqual(numberOne.generation, next.generation)
        // Stale clicks are consumed but must not write to the client.
        XCTAssertTrue(h.controller.selectCandidate(payload: oldNumberOne))
        XCTAssertTrue(h.client.insertions.isEmpty)
        let expected = try XCTUnwrap(viewport.items.first { $0.absoluteIndex == secondRow.start }).text
        XCTAssertTrue(h.press(18, characters: "1"))
        XCTAssertEqual(h.panel.currentFrame?.preedit.first { $0.kind == .committed }?.text, expected)
        XCTAssertTrue(h.client.insertions.isEmpty)
    }

    /// 收起态 `[` / `↑` 同样走一条分支：本已收起时只是消费，不得改变视口行数。
    @MainActor
    func testCollapseDirectiveWhileCollapsedKeepsSingleRow() throws {
        let h = try RealUIHarness(test: self)
        try h.prepare(); h.publish()
        let before = try XCTUnwrap(h.panel.currentViewport)
        XCTAssertTrue(h.press(33, characters: "["))
        XCTAssertFalse(h.panel.isExpanded)
        XCTAssertEqual(h.panel.currentViewport?.rows.count, before.rows.count)
        XCTAssertTrue(h.client.insertions.isEmpty)
    }
}

private enum UISelectionKey {
    case number, space, enter

    func code(slot: UInt8) -> UInt16 {
        switch self {
        case .number: return [18, 19, 20, 21, 23, 22, 26, 28, 25][Int(slot)]
        case .space: return 49
        case .enter: return 36
        }
    }

    func characters(slot: UInt8) -> String {
        switch self {
        case .number: return String(Int(slot) + 1)
        case .space: return " "
        case .enter: return "\r"
        }
    }
}

/// 真实 C 归档、typed AI 桥接与 InputController；只有 Provider 结果本地构造。
@MainActor
struct ActiveV2SelectionIntentTests {
    @Test(arguments: ["click", "number", "keyboard-payload", "navigation-space"])
    func realTrustedSelectionPersistsOnlyActiveIntent(action: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-v2-intent-\(UUID())")
        let store = LingxiConfigurationStore(fileURL: dir.appendingPathComponent("config.json"))
        var configuration = LingxiConfiguration.default
        configuration.selectionThreshold = 2
        try store.save(configuration)
        let h = try RealUIHarness(configStore: store)
        try h.host.setSelectionThreshold(2)
        defer {
            h.panel.hide()
            try? FileManager.default.removeItem(atPath: h.host.config.learnDir)
            try? FileManager.default.removeItem(at: dir)
        }
        try h.prepare(); h.publish()
        let index = try #require(h.controller.installedV2Publication?.correctionIndices.min())
        let payload = try #require(h.panel.visibleSnapshot?.payload(forAbsolute: index))
        switch action {
        case "navigation-space":
            _ = try h.highlightCorrection()
            #expect(h.press(49, characters: " "))
        case "keyboard-payload":
            // Keyboard confirmation of a trusted target without any prior user navigation.
            #expect(h.controller.selectCandidate(payload: payload, origin: .keyboard))
        case "number":
            let visible = try #require(h.panel.visibleSnapshot)
            let slot = try #require((UInt8(0)..<9).first { visible.payload(forSlot: $0) == payload })
            #expect(h.press(UISelectionKey.number.code(slot: slot), characters: UISelectionKey.number.characters(slot: slot)))
        default: #expect(h.controller.selectCandidate(payload: payload))
        }
        #expect(h.client.insertions == ["你好"])
        #expect(h.controller.selectCandidate(payload: payload))
        #expect(h.client.insertions == ["你好"], "A reused stale target must not commit twice")
        try h.host.persist()
        let rows = try String(contentsOf: currentLearningTable("selection-preferences-v1.tsv", in: URL(fileURLWithPath: h.host.config.learnDir)), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(rows.count == (action == "keyboard-payload" ? 0 : 1))
        if let row = rows.first { #expect(row.hasPrefix("ni hao\t你好\tV\t1\t")) }
    }
}

@MainActor
private final class RealUIHarness {
    let host: RustHostBridge
    let ai: RustAIHostBridge
    let coordinator: TrackBCoordinator
    let controller: InputController
    // 窄横排确保纠错进入首页时，真实 L1 尾项被挤到下一行。
    let panel = CandidatePanelController(readPreferences: {
        CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
    },
        presentation: .offscreen
    )
    let client = UIClient()
    var delivered: OwnedAIBatch?
    let clock = TestClock()
    let epoch: UInt64
    let activation: UInt64
    var base: AIIdentity { identity(generation: 1, epoch: 5, context: 0, frame: 0, composition: 0) }

    init(test: XCTestCase? = nil, dictPath: String? = nil, englishPath: String? = nil, emojiPath: String? = nil,
         configStore: LingxiConfigurationStore? = nil) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let learn = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        test?.addTeardownBlock { try? FileManager.default.removeItem(at: learn) }
        var config = HostConfig(dictPath: dictPath ?? root.appendingPathComponent("core/assets/sample/sample.tsv").path,
            learnDir: learn.path, pageSize: 45, scheme: HostConfig.schemeQuanpin)
        if let configStore {
            // 与生产首次建宿主同源：两个本地候选开关只从 `initialHostConfig` 读。
            let stored = InputController.initialHostConfig(store: configStore)
            config.englishCandidatesEnabled = stored.englishCandidatesEnabled
            config.emojiCandidatesEnabled = stored.emojiCandidatesEnabled
        }
        let host = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue,
            backend: try RustFFIBackend(config: config, englishPath: englishPath, emojiPath: emojiPath))
        self.host = host
        controller = InputController(bridge: host, panel: panel, client: client, configStore: configStore ?? .shared)
        epoch = controller.navigation!.handleIdentity
        let controller = self.controller
        activation = controller.hostContext.sync { controller.currentActivation }
        ai = RustAIHostBridge(host: host, handleEpoch: epoch, clock: { 201 })
        let clock = self.clock
        clock.now = 0
        coordinator = TrackBCoordinator(bridge: ai, handleEpoch: epoch, provider: RecordingProvider().port,
            timers: ManualTimers(), clock: { clock.now })
        controller.attachTrackBForTesting(coordinator, clientToken: 3)
        coordinator.activate(session: 1, activation: activation, client: 3, config: .disabled, secure: false)
    }

    func identity(generation: UInt64, epoch: UInt64, context: UInt64, frame: UInt64, composition: UInt64 = 1) -> AIIdentity {
        AIIdentity(session_id: 1, generation: generation, request_id: 0, cohort_id: 0, client_token: 3,
            activation_token: activation, input_epoch: epoch, composition_revision: composition,
            context_revision: context, candidate_revision: 0, publication_revision: composition,
            anchor_revision: composition, frame_generation: frame, transaction_id: 0, apply_nonce: 0)
    }

    func type(_ keys: String) throws -> FrameSnapshot {
        var result: FrameSnapshot?
        for byte in keys.utf8 { result = host.process(.char(byte, nowMs: 1)) }
        return try XCTUnwrap(result)
    }

    func prepare() throws {
        _ = try ai.process(.activate(identity: base, activation_token: activation, client_token: 3, session_id: 1), now_ms: 0)
        // legacy V2 compat：显式合法 Local model identity 才会让 Rust 走旧 typed
        // CandidateChanged(witness)→RankRequestV2 链（与 versioned.rs 同一组合法 identity）。
        // 生产 Cloud 走的是独立 L2Request seam，由 CloudL2IntegrationTests 覆盖，此处不得伪造成
        // Cloud→Rank。
        let config = L2ConfigV2(configRevision: 41, capabilityRevision: 17, aiEnabled: true, mode: .local,
            continuationEnabled: false, tailSlots: 1, cloudPolicy: .mockOnly, consentRevision: 3,
            cloudReady: true,
            localModelIdentity: L2ModelIdentity(providerRevision: "local-test-provider",
                modelRevision: "local-test-model", promptRevision: "local-test-prompt"))
        _ = try ai.process(.configChangedV2(identity: base, config: config), now_ms: 0)
        _ = try type("ni")
        let text = try XCTUnwrap(host.process(.select(index: 0, nowMs: 1))?.commit)
        let range = AIUtf16Span(location: 0, length: UInt64(text.utf16.count))
        _ = try ai.process(.l1Commit(identity: base, kind: .ownCommit, outcome: .success, segment_id: 1,
            proof: AICommitProof(segment_id: 1, source: .ownCommit, range: range, original: text,
                expected_replacement_range: range)), now_ms: 1)
        let context = identity(generation: 1, epoch: 5, context: 1, frame: 0, composition: 0)
        _ = try ai.process(.contextChanged(identity: context, context_revision: 1,
            context: AIContextRecord(segments: [AIContextSegment(segment_id: 1, text: text)])), now_ms: 2)
        controller.seedDisplayForTesting(try type("nihap"))
        let frame = try XCTUnwrap(panel.currentFrame)
        let id = identity(generation: 2, epoch: 2, context: 1, frame: frame.generation)
        let batch = try ai.process(.keyInput(identity: id, key: .phoneticMutation, metadata_generation: 2), now_ms: 50)
        let snapshot = try ai.snapshot()
        let wake = try XCTUnwrap(batch.effects.compactMap { effect -> (AIIdentity, UInt64, UInt64)? in
            if case let .rankWake(id, kind, deadline, payload) = effect, kind == AITimerKind.debounce.rawValue {
                return (id, deadline, payload.timer_token)
            }
            return nil
        }.first, "key batch=\(batch), snapshot=\(snapshot), panelFrame=\(frame)")
        let fired = try ai.process(.timer(identity: wake.0, timer_kind: .debounce,
            deadline_ms: wake.1, timer_token: wake.2), now_ms: wake.1)
        let request = try XCTUnwrap(fired.effects.compactMap { effect -> (AIIdentity, AIRankProviderRequest)? in
            if case let .rankRequestV2(id, _, _, payload, _, _) = effect { return (id, payload) }
            return nil
        }.first)
        let correction = KeyboardCorrectionProposal(originalKeys: "nihap", correctedKeys: "nihao", text: "你好",
            syllables: [KeyboardSyllable(value: 221), KeyboardSyllable(value: 119)],
            edits: [KeyboardEditV2(at: 4, from: 112, to: 111)], confidenceBps: 9000)
        delivered = try ai.deliver(AIProviderResult(stamp: AIRequestStamp(handle_epoch: epoch, identity: request.0),
            status: .success, kind: .rank, error_code: 0, output: .rankWithCorrections(RankWithCorrections(
                rank: nil, corrections: [correction], frozenRank: request.1.snapshot.candidates.map(\.stable_id)))), now_ms: 200)
    }

    @discardableResult
    func press(_ code: UInt16, characters: String) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)!
        return controller.handle(event, client: client)
    }

    func highlightCorrection() throws -> CandidateSelectionPayload {
        let publication = try XCTUnwrap(controller.installedV2Publication)
        let index = try XCTUnwrap(publication.correctionIndices.min())
        XCTAssertTrue(controller.navigateV2(.item(Int16(index) - Int16(publication.highlight))))
        let visible = try XCTUnwrap(panel.visibleSnapshot)
        XCTAssertTrue(visible.isCorrection(absoluteIndex: index))
        return try XCTUnwrap(visible.payload(forHighlight: index))
    }

    func publish() {
        clock.now = 201
        if let delivered { coordinator.route(delivered, now_ms: clock.now) }
    }
}

@MainActor
private final class UIHarness {
    let backend = UIBackend()
    let client = UIClient()
    let panel = CandidatePanelController(presentation: .offscreen)
    let controller: InputController

    init() {
        let bridge = RustHostBridge(config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45,
            scheme: HostConfig.schemeQuanpin), queue: HostExecutionContext.shared.queue, backend: backend)
        controller = InputController(bridge: bridge, panel: panel, client: client)
        controller.seedDisplayForTesting(backend.frame())
    }

    @discardableResult
    func press(_ code: UInt16, characters: String) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)!
        return controller.handle(event, client: client)
    }
}

private final class UIBackend: HostBackend {
    var generation: UInt64 = 10
    var views = 0
    var items = (0..<60).map { CandidateItem(text: "原创候选\($0)", keySpan: 2, kind: .word, source: .owned) }
    func frame(start: UInt32 = 0, highlight: UInt32 = 0) -> FrameSnapshot {
        let end = min(Int(start) + 45, items.count)
        return FrameSnapshot(generation: generation, sessionId: 77,
            preedit: [PreeditSegment(text: "ni", kind: .raw)], candidates: Array(items[Int(start)..<end]),
            windowStart: start, highlight: highlight, commit: nil, hasMore: end < items.count,
            truncated: false, persistHint: 0, error: nil)
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { frame() }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        guard expectedGeneration == generation else { throw CandidateNavigationError.staleSnapshot }
        let end = min(Int(start + limit), items.count)
        return CandidateSliceSnapshot(generation: generation, sessionId: 77, total: UInt32(items.count),
            actualStart: start, items: Array(items[Int(start)..<end]), hasMore: end < items.count)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        guard expectedGeneration == generation else { throw CandidateNavigationError.staleSnapshot }
        views += 1; generation += 1
        return frame(start: start, highlight: highlight)
    }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame() }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

private final class UIClient: NSObject, IMKTextInput {
    var insertions: [String] = []
    var marks: [String] = []
    var supportsReceipt = false
    private var document = ""
    func insertText(_ string: Any!, replacementRange: NSRange) {
        let text = string as? String ?? ""
        insertions.append(text)
        if supportsReceipt { document += text }
    }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) { marks.append(string as? String ?? "") }
    func selectedRange() -> NSRange { NSRange(location: supportsReceipt ? document.utf16.count : 0, length: 0) }
    func markedRange() -> NSRange { supportsReceipt ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: 2) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        guard supportsReceipt else { return NSAttributedString(string: "") }
        let text = document as NSString
        guard NSMaxRange(range) <= text.length else { return nil }
        return NSAttributedString(string: text.substring(with: range))
    }
    func length() -> Int { supportsReceipt ? document.utf16.count : 0 }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 100, y: 100, width: 1, height: 20); return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "ui-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
