import AppKit
import AIHostBridge
import CoreFoundation
import Foundation
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// 候选布局配置读取（spec §3）。
///
/// 覆盖：精确默认值、两种合法方向、非法方向回退、宽度 280/800 钳制、
/// NaN/无穷回退，以及 `UserDefaults` / `config.json` 隔离与「读取不产生写入」。
///
/// 隔离策略（Task 5 事实源迁移后）：方向与宽度读 `UserDefaults`，拼音行读
/// `config.json`。两个事实源都必须按用例隔离，否则迁移测试会把旧键值写进
/// 生产 config，后续用例读到被污染的 config 而误判「config 无该字段」。
final class CandidateLayoutPreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var configDirectory: URL!
    private var configStore: LingxiConfigurationStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // 每个用例用独立 suite，避免污染 `.standard` 与并行其他用例。
        suiteName = "CandidateLayoutPreferencesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        // 独立临时 config.json，绝不触碰生产配置。
        configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CandidateLayoutPreferencesTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        configStore = LingxiConfigurationStore(
            fileURL: configDirectory.appendingPathComponent("config.json")
        )
        try configStore.save(LingxiConfiguration())
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        configStore = nil
        if let configDirectory {
            try? FileManager.default.removeItem(at: configDirectory)
        }
        configDirectory = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    /// 把临时 config 重写为「只有 version、没有 `showPinyinInCandidates`」的文件，
    /// 精确模拟迁移前提：config 从未存过该字段，旧 `UserDefaults` 键才是唯一来源。
    private func clearStoredPinyinField() throws {
        let url = try XCTUnwrap(configDirectory?.appendingPathComponent("config.json"))
        try Data(#"{"version":1}"#.utf8).write(to: url, options: .atomic)
        XCTAssertFalse(configStore.hasStoredValue(forKey: CandidateLayoutPreferences.showPinyinConfigKey))
    }

    // MARK: - 精确默认值

    func testDefaultWidthIs398WhenMissing() {
        let preferences = CandidateLayoutPreferences(defaults: defaults, configStore: configStore)
        XCTAssertEqual(preferences.orientation, .horizontal)
        XCTAssertEqual(preferences.horizontalWidth, 398)
    }

    func testExplicit420StillHonoured() {
        defaults.set(420, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).horizontalWidth, 420)
    }

    func testShowPinyinDefaultsFalse() {
        XCTAssertFalse(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).showPinyinInPanel)
        XCTAssertFalse(CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398).showPinyinInPanel)
    }

    func testShowPinyinRejectsNonBool() throws {
        for value: Any in [1, NSNumber(value: 1), "true", "false", 0, 1.0] {
            // 每次重置：首次迁移会把结果写进 config，否则后续值走 config 分支而测不到拒绝逻辑。
            try clearStoredPinyinField()
            defaults.set(value, forKey: CandidateLayoutPreferences.showPinyinKey)
            XCTAssertFalse(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).showPinyinInPanel, "拒绝非 CFBoolean：\(value)")
            XCTAssertFalse(CandidateLayoutPreferences.strictBool(value))
            // 迁移确实落到了 config.json。
            XCTAssertTrue(configStore.hasStoredValue(forKey: CandidateLayoutPreferences.showPinyinConfigKey))
            XCTAssertFalse(try configStore.load().showPinyinInCandidates)
        }
        XCTAssertFalse(CandidateLayoutPreferences.strictBool(nil))
    }

    func testShowPinyinTrueWhenBoolStored() throws {
        try clearStoredPinyinField()
        defaults.set(true, forKey: CandidateLayoutPreferences.showPinyinKey)
        XCTAssertEqual(CFGetTypeID(defaults.object(forKey: CandidateLayoutPreferences.showPinyinKey)! as CFTypeRef), CFBooleanGetTypeID())
        XCTAssertTrue(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).showPinyinInPanel)
        // 迁移完成后 config 成为唯一事实源，旧键被删除。
        XCTAssertTrue(try configStore.load().showPinyinInCandidates)
        XCTAssertNil(defaults.object(forKey: CandidateLayoutPreferences.showPinyinKey))
        // 再次模拟「config 无字段」，验证旧键存 false 时同样被迁移且被采纳。
        try clearStoredPinyinField()
        defaults.set(false, forKey: CandidateLayoutPreferences.showPinyinKey)
        XCTAssertFalse(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).showPinyinInPanel)
        XCTAssertFalse(try configStore.load().showPinyinInCandidates)
    }

    @MainActor
    func testPreferenceAppliesAtNextComposition() {
        let controller = CandidatePanelController(readPreferences: {
            CandidateLayoutPreferences(defaults: self.defaults, configStore: self.configStore)
        },
            presentation: .offscreen
        )
        XCTAssertTrue(controller.beginCompositionIfNeeded())
        XCTAssertFalse(controller.layoutPreferences.showPinyinInPanel)
        CandidateLayoutPreferences.setShowPinyinInPanel(true, configStore: configStore)
        XCTAssertFalse(controller.beginCompositionIfNeeded())
        XCTAssertFalse(controller.layoutPreferences.showPinyinInPanel)
        controller.hide()
        XCTAssertTrue(controller.beginCompositionIfNeeded())
        XCTAssertTrue(controller.layoutPreferences.showPinyinInPanel)
    }

    @MainActor
    func testPreferenceWindowHidePreservesCompositionSnapshot() throws {
        _ = NSApplication.shared
        let controller = CandidatePanelController(readPreferences: {
            CandidateLayoutPreferences(defaults: self.defaults, configStore: self.configStore)
        },
            presentation: .offscreen
        )
        XCTAssertTrue(controller.beginCompositionIfNeeded())
        let frame = FrameSnapshot(generation: 1, sessionId: 1,
            preedit: [.init(text: "ni", kind: .raw)],
            candidates: [.init(text: "你", keySpan: 2, kind: .word, source: .owned)],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let visible = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 1, layoutRevision: 1, absoluteIndices: [0], highlight: 0)
        controller.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: visible)
        XCTAssertNotNil(controller.visibleSnapshot)
        XCTAssertEqual(controller.visibleAbsoluteIndices, [0])
        let oldAX = try XCTUnwrap(controller.listView.accessibilityChildren()?.first as? CandidateAccessibilityElement)
        var selected = false
        controller.onSelect = { _ in selected = true }
        controller.hide(preserveComposition: true)
        CandidateLayoutPreferences.setShowPinyinInPanel(true, configStore: configStore)
        XCTAssertNil(controller.visibleSnapshot)
        XCTAssertTrue(controller.visibleAbsoluteIndices.isEmpty)
        XCTAssertEqual(controller.listView.accessibilityChildren()?.count, 0)
        XCTAssertFalse(oldAX.accessibilityPerformPress())
        XCTAssertFalse(selected)
        controller.update(frame: frame)
        XCTAssertFalse(controller.beginCompositionIfNeeded())
        XCTAssertFalse(controller.layoutPreferences.showPinyinInPanel)
        controller.hide()
        XCTAssertTrue(controller.beginCompositionIfNeeded())
        XCTAssertTrue(controller.layoutPreferences.showPinyinInPanel)
    }

    @MainActor
    func testPinyinHiddenWithoutHeightGapAndEnabledRowIs22() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1,
            preedit: [.init(text: "已选", kind: .committed), .init(text: "ni", kind: .pending), .init(text: "!", kind: .raw)],
            candidates: [.init(text: "你", keySpan: 2, kind: .word, source: .owned)],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        XCTAssertEqual(view.preeditText, "")
        let hiddenSize = view.measuredSize()
        let hiddenLayout = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(hiddenLayout.cells[0].frame.minY, view.theme.contentInsets.top)
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398, showPinyinInPanel: true)
        XCTAssertEqual(view.preeditText, "ni!")
        XCTAssertEqual(view.measuredSize().height - hiddenSize.height, 22)
        XCTAssertEqual(try XCTUnwrap(view.currentLayout()).cells[0].frame.minY - hiddenLayout.cells[0].frame.minY, 22)
        view.snapshot = FrameSnapshot(generation: 2, sessionId: 1,
            preedit: [.init(text: "已选", kind: .committed)],
            candidates: [.init(text: "你", keySpan: 2, kind: .word, source: .owned)],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        XCTAssertEqual(view.preeditText, "")
        XCTAssertEqual(view.measuredSize(), hiddenSize)
    }

    /// L2 补充候选追加在首行 L1 右侧，并让面板宽度按补充槽扩展：L1 cell / 编号 /
    /// hit rect 完全不变，补充项自身不可编号，命中只落在独立 `.supplement` 域。
    @MainActor
    func testL2SupplementsAppendAfterFirstRowAndExpandPanelWidth() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1,
            preedit: [],
            candidates: [
                .init(text: "你", keySpan: 2, kind: .word, source: .owned),
                .init(text: "拟", keySpan: 2, kind: .word, source: .owned),
            ],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)

        let baseSize = view.measuredSize()
        let baseLayout = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(baseLayout.supplementCells, [])
        XCTAssertEqual(baseLayout.size.width, 280, accuracy: 0.001)

        let texts = ["继续", "完成整句"]
        view.supplements = texts.enumerated().map {
            L2SupplementCandidate(text: $1, tokenID: UInt64($0 + 7))
        }

        let size = view.measuredSize()
        let layout = try XCTUnwrap(view.currentLayout())
        // L1 几何与编号完全不变（不位移、不缩窄、不重编号）。
        XCTAssertEqual(layout.cells, baseLayout.cells)
        XCTAssertEqual(layout.numberedRows, baseLayout.numberedRows)
        XCTAssertEqual(layout.numberLabel(forAbsolute: 0), "1")
        XCTAssertEqual(layout.numberLabel(forAbsolute: 1), "2")
        // 面板宽度 = max(L1 宽度, 末个补充槽右缘 + 右侧内边距 + chevron)：
        // 本 fixture 的剩余宽度足够时补充区不被切，宽度保持 horizontalWidth；
        // 满行场景的扩展由 `testL2SupplementsRemainVisibleWhenFirstRowIsFullyPackedByL1` 覆盖。
        XCTAssertGreaterThanOrEqual(layout.size.width, baseLayout.size.width)
        XCTAssertEqual(size.width, layout.size.width, accuracy: 0.001)
        XCTAssertEqual(size.height, baseSize.height, accuracy: 0.001)
        // 补充项紧跟首行 L1 右缘、同高同行，且全部止于 chevron 左侧。
        XCTAssertEqual(layout.supplementCells.map(\.text), texts)
        let lastL1Right = try XCTUnwrap(baseLayout.cells.map(\.frame.maxX).max())
        let controlFrame = try XCTUnwrap(layout.controlFrame)
        XCTAssertEqual(controlFrame.maxX, layout.size.width, accuracy: 0.001)
        var previousMaxX = lastL1Right
        for (offset, supplement) in layout.supplementCells.enumerated() {
            XCTAssertEqual(supplement.frame.minY, baseLayout.cells[0].frame.minY, accuracy: 0.001)
            XCTAssertEqual(supplement.frame.height, baseLayout.cells[0].frame.height, accuracy: 0.001)
            XCTAssertEqual(supplement.frame.minX, previousMaxX + CandidateListView.horizontalSpacing,
                           accuracy: 0.001)
            // 短文本未被截断：拿到完整理想宽度。
            XCTAssertEqual(supplement.frame.width, view.supplementWidth(texts[offset]), accuracy: 0.001)
            XCTAssertLessThanOrEqual(supplement.frame.maxX, controlFrame.minX + 0.001)
            XCTAssertEqual(supplement.index, offset)
            previousMaxX = supplement.frame.maxX
        }
        // 面板宽度正好由末个补充槽 + 右侧内边距 + chevron 决定（不窄于 L1 宽度）。
        let insets = view.theme.contentInsets
        XCTAssertEqual(layout.size.width,
                       max(baseLayout.size.width,
                           previousMaxX + insets.right + CandidateListView.controlWidth),
                       accuracy: 0.001)
        // 补充项不进入 L1 命中域：命中必须是独立的 `.supplement(slot)`。
        for supplement in layout.supplementCells {
            let hit = layout.hit(at: CGPoint(x: supplement.frame.midX, y: supplement.frame.midY))
            XCTAssertEqual(hit, .supplement(supplement.index))
        }

        // L2 clear：尺寸与几何回到原样。
        view.supplements = []
        XCTAssertEqual(view.measuredSize(), baseSize)
        XCTAssertEqual(try XCTUnwrap(view.currentLayout()), baseLayout)
    }

    /// 首行 L1 已占满内容宽度时补充候选**仍然可见**（P1：旧实现因此丢弃全部补充项）。
    ///
    /// fixture 让首行 L1 就是「贴满内容右缘」的那一格：单个超长候选被 clip 到
    /// `contentWidth`，于是首行右缘 = 内容右缘，剩余宽度为 0（≤ 0）。
    @MainActor
    func testL2SupplementsRemainVisibleWhenFirstRowIsFullyPackedByL1() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [CandidateItem(text: "继续完成整个句子的剩余部分以免宽度不足",
                                       keySpan: 18, kind: .word, source: .owned)],
            windowStart: 0,
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let baseSize = view.measuredSize()
        let baseLayout = try XCTUnwrap(view.currentLayout())
        let firstRowRight = try XCTUnwrap(baseLayout.cells.filter { $0.row == 0 }.map(\.frame.maxX).max())
        let l1Limit = baseLayout.size.width - view.theme.contentInsets.right - CandidateListView.controlWidth
        // 前置条件：本 fixture 的首行 L1 确实占满内容宽度（旧实现因此整项丢弃）。
        XCTAssertGreaterThanOrEqual(firstRowRight, l1Limit - 0.001)

        view.supplements = [L2SupplementCandidate(text: "继续完成整个句子", tokenID: 7)]
        let layout = try XCTUnwrap(view.currentLayout())
        // L1 完全不变，补充项在满行后仍然可见。
        XCTAssertEqual(layout.cells, baseLayout.cells)
        XCTAssertEqual(layout.numberedRows, baseLayout.numberedRows)
        XCTAssertEqual(layout.supplementCells.count, 1)
        XCTAssertGreaterThan(layout.size.width, baseLayout.size.width)
        XCTAssertEqual(view.measuredSize().width, layout.size.width, accuracy: 0.001)
        XCTAssertEqual(view.measuredSize().height, baseSize.height, accuracy: 0.001)
        let supplement = try XCTUnwrap(layout.supplementCells.first)
        let controlFrame = try XCTUnwrap(layout.controlFrame)
        XCTAssertEqual(controlFrame.maxX, layout.size.width, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(supplement.frame.minX, firstRowRight)
        XCTAssertGreaterThan(supplement.frame.width, 0)
        XCTAssertEqual(supplement.frame.minY, baseLayout.cells[0].frame.minY, accuracy: 0.001)
        XCTAssertLessThanOrEqual(supplement.frame.maxX, controlFrame.minX + 0.001)
        // 长补充文本按实际宽度完整保留，不再套用固定槽位上限。
        XCTAssertEqual(supplement.frame.width, view.supplementWidth(supplement.text), accuracy: 0.001)
        XCTAssertEqual(layout.hit(at: CGPoint(x: supplement.frame.midX, y: supplement.frame.midY)),
                       .supplement(0))
    }

    /// 没有屏幕硬上限时，首行增长上限耗尽后剩余 AI 候选仍另起一行保留。
    @MainActor
    func testL2SupplementsRemainVisibleWithoutScreenLimitWhenFirstRowGrowthIsFull() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [
                .init(text: "你", keySpan: 2, kind: .word, source: .owned),
                .init(text: "拟", keySpan: 2, kind: .word, source: .owned),
            ],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        view.supplements = [
            L2SupplementCandidate(text: String(repeating: "继续完成整个句子的剩余部分第一项", count: 4), tokenID: 7),
            L2SupplementCandidate(text: String(repeating: "继续完成整个句子的剩余部分第二项", count: 4), tokenID: 8),
            L2SupplementCandidate(text: String(repeating: "继续完成整个句子的剩余部分第三项", count: 4), tokenID: 9),
            L2SupplementCandidate(text: String(repeating: "继续完成整个句子的剩余部分第四项", count: 4), tokenID: 10),
            L2SupplementCandidate(text: String(repeating: "继续完成整个句子的剩余部分第五项", count: 4), tokenID: 11),
        ]

        let layout = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(layout.supplementCells.count, 5)
        XCTAssertEqual(layout.supplementCells.map(\.index), [0, 1, 2, 3, 4])
        XCTAssertEqual(Set(layout.supplementCells.map { $0.frame.minY }).count, 1)
        XCTAssertGreaterThan(layout.size.width, 4000)
        for supplement in layout.supplementCells {
            XCTAssertEqual(supplement.frame.width, view.supplementWidth(supplement.text), accuracy: 0.001)
        }
    }
    /// L2 补充候选按实际文本宽度自由扩展，L1 的宽度上限不影响 AI 槽位。
    @MainActor
    func testL2SupplementWidthFollowsTextWithoutL1GrowthCap() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [
                .init(text: "你", keySpan: 2, kind: .word, source: .owned),
                .init(text: "拟", keySpan: 2, kind: .word, source: .owned),
            ],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let baseLayout = try XCTUnwrap(view.currentLayout())
        view.supplements = (0..<5).map {
            L2SupplementCandidate(text: "继续完成整个句子的剩余部分第\($0)项", tokenID: UInt64($0))
        }
        let layout = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(layout.cells, baseLayout.cells)
        XCTAssertFalse(layout.supplementCells.isEmpty)
        XCTAssertGreaterThan(layout.size.width, baseLayout.size.width)
        XCTAssertEqual(layout.supplementCells.count, 5)
        for supplement in layout.supplementCells {
            XCTAssertEqual(supplement.frame.width, view.supplementWidth(supplement.text), accuracy: 0.001)
        }
    }

    /// `screenWidthLimit` 只影响 L1 基础布局，不能截断或隐藏 L2 文本。
    @MainActor
    func testL2SupplementsIgnoreL1PanelWidthLimit() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [CandidateItem(text: "继续完成整个句子的剩余部分以免宽度不足",
                                       keySpan: 18, kind: .word, source: .owned)],
            windowStart: 0,
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let baseLayout = try XCTUnwrap(view.currentLayout())
        view.screenWidthLimit = 320
        view.supplements = [L2SupplementCandidate(text: "继续完成整个句子的剩余部分", tokenID: 7)]
        let layout = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(layout.cells, baseLayout.cells)
        XCTAssertGreaterThan(layout.size.width, 320)
        XCTAssertEqual(view.measuredSize().width, layout.size.width, accuracy: 0.001)
        let controlFrame = try XCTUnwrap(layout.controlFrame)
        XCTAssertEqual(controlFrame.maxX, layout.size.width, accuracy: 0.001)
        let supplement = try XCTUnwrap(layout.supplementCells.first)
        XCTAssertEqual(supplement.frame.width, view.supplementWidth(supplement.text), accuracy: 0.001)
        XCTAssertLessThanOrEqual(supplement.frame.maxX, controlFrame.minX + 0.001)
    }

    /// 展开后 AI 补充项既不绘制也不占用命中区域。
    @MainActor
    func testExpandedGridHidesAISupplementsWithoutMovingL1() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1,
            preedit: [],
            candidates: [
                .init(text: "你", keySpan: 2, kind: .word, source: .owned),
                .init(text: "拟", keySpan: 2, kind: .word, source: .owned),
            ],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        view.supplements = [L2SupplementCandidate(text: "继续", tokenID: 7)]
        let collapsed = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(collapsed.supplementCells.map(\.text), ["继续"])
        view.expanded = true
        let expanded = try XCTUnwrap(view.currentLayout())
        // L1 网格几何不被补充行改变。
        let plain = CandidateListView()
        plain.preferences = view.preferences
        plain.snapshot = view.snapshot
        plain.expanded = true
        let plainLayout = try XCTUnwrap(plain.currentLayout())
        XCTAssertEqual(expanded.cells, plainLayout.cells)
        let visibleSupplements = expanded.supplementCells
        XCTAssertTrue(visibleSupplements.isEmpty)
        XCTAssertEqual(expanded.size, plainLayout.size)
    }

    func testExpandedColumnsFollowFirstRow() throws {
        for limit in 5...8 {
            for width in [500.0, 200.0, 50.0] {
                let items = (0..<45).map { index in
                    CandidateLayoutItem(absoluteIndex: UInt32(index), text: "词", width: index == limit ? 900 : 42)
                }
                var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1,
                    availableWidth: width, spacing: 10, packing: .local(limit: limit, expanded: true))
                try chain.append(RowBatch(start: 0, total: 45, items: items, hasMore: false))
                let page = try XCTUnwrap(chain.viewport(start: 0, highlight: 0, expanded: true))
                let firstRow = try XCTUnwrap(page.rows.first).start..<page.rows[0].end
                let columns = page.columnFrames.count
                XCTAssertEqual(columns, firstRow.count)
                XCTAssertEqual(columns, width == 500 ? limit : (width == 200 ? 4 : 1))
                XCTAssertEqual(page.rows.count, 5)
                let next = try XCTUnwrap(chain.viewport(start: page.rows[4].end, highlight: page.rows[4].end, expanded: true))
                XCTAssertEqual(next.columnFrames, page.columnFrames)
                XCTAssertEqual(next.items.first?.absoluteIndex, page.rows[4].end)
                XCTAssertEqual(chain.confirmedRows.last?.end, 45)
            }
        }
    }

    func testAdditionalPromotionDoesNotDisplaceFullLocalRow() throws {
        // 8 × 24 + 7 × 8 = 248, W = 280（另留 32 给按钮和边距）。
        for width in [40.0, 900.0] {
            let items = (0..<12).map { index in
                CandidateLayoutItem(absoluteIndex: UInt32(index), text: "词", width: index == 0 ? width : 24)
            }
            var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1,
                availableWidth: 248, spacing: 8, packing: .promoted(limit: 8))
            try chain.append(RowBatch(start: 0, total: 12, items: items, hasMore: false))
            let page = try XCTUnwrap(chain.viewport(start: 0, highlight: 0, expanded: false))
            XCTAssertEqual(page.columnFrames.count, 8)
            XCTAssertEqual(page.items.map(\.absoluteIndex), Array(UInt32(0)...8))
            XCTAssertEqual(chain.confirmedRows.dropFirst().first?.start, 9)
            let layout = CandidatePanelLayoutEngine.layout(viewport: page,
                preferences: CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280), expanded: false,
                metrics: CandidateLayoutMetrics(baseLine: 28, itemSpacing: 0, horizontalSpacing: 8,
                    trailingInset: 32, bottomInset: 0), screenWidth: 340, promotionReserve: 12)
            XCTAssertEqual(layout.size.width, width == 40 ? 340 : 280)
            XCTAssertEqual(layout.cells.count, 9)
            XCTAssertEqual(layout.firstRowCount, 8)
            let promotion = try XCTUnwrap(layout.cells.first)
            let local = try XCTUnwrap(layout.cells.dropFirst().first)
            XCTAssertEqual(local.frame.width, 24)
            XCTAssertEqual(local.frame.minY > promotion.frame.minY, width == 900)
            XCTAssertLessThanOrEqual(promotion.frame.maxX, layout.size.width - 32)
            for cell in layout.cells {
                XCTAssertEqual(layout.cell(at: CGPoint(x: cell.frame.midX, y: cell.frame.midY)), cell)
            }
        }
    }

    func testMixedWidthsFreezeFirstRowAndClipFollowingLongWords() throws {
        let items = [90.0, 35, 35, 35, 900, 35, 35, 35, 35].enumerated().map {
            CandidateLayoutItem(absoluteIndex: UInt32($0.offset), text: "候选", width: $0.element)
        }
        func layout(expanded: Bool) throws -> CandidatePanelLayout {
            var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, availableWidth: 248,
                spacing: 10, packing: .local(limit: 8, expanded: expanded, rows: 2))
            try chain.append(RowBatch(start: 0, total: UInt32(items.count), items: items, hasMore: false))
            let page = try XCTUnwrap(chain.viewport(start: 0, highlight: 0, expanded: expanded))
            return CandidatePanelLayoutEngine.layout(viewport: page,
                preferences: CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280),
                expanded: expanded, metrics: CandidateLayoutMetrics(baseLine: 28, itemSpacing: 0,
                    horizontalSpacing: 10, trailingInset: 32, bottomInset: 0))
        }
        let collapsed = try layout(expanded: false)
        let grid = try layout(expanded: true)
        XCTAssertEqual(grid.size.width, 280)
        XCTAssertEqual(grid.cells.count, 8)
        XCTAssertEqual(collapsed.cells, Array(grid.cells.prefix(4)))
        for (first, next) in zip(collapsed.cells, grid.cells.dropFirst(4)) {
            XCTAssertEqual(first.frame.minX, next.frame.minX)
            XCTAssertEqual(first.frame.width, next.frame.width)
            XCTAssertEqual(grid.cell(at: CGPoint(x: next.frame.midX, y: next.frame.minY)), next)
        }
    }

    /// 竖排同样保留可绘/可点的补充行，且不移动任何 L1 cell。
    @MainActor
    func testVerticalAppendsSupplementRowWithoutMovingL1() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 398)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [
                .init(text: "你", keySpan: 2, kind: .word, source: .owned),
                .init(text: "拟", keySpan: 2, kind: .word, source: .owned),
            ],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let base = try XCTUnwrap(view.currentLayout())
        view.supplements = [L2SupplementCandidate(text: "继续", tokenID: 7)]
        let layout = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(layout.cells, base.cells)
        XCTAssertEqual(layout.numberedRows, base.numberedRows)
        let supplement = try XCTUnwrap(layout.supplementCells.first)
        XCTAssertEqual(supplement.text, "继续")
        XCTAssertGreaterThanOrEqual(supplement.frame.minY, base.size.height)
        XCTAssertGreaterThan(layout.size.height, base.size.height)
        XCTAssertEqual(layout.hit(at: CGPoint(x: supplement.frame.midX, y: supplement.frame.midY)),
                       .supplement(0))
    }

    /// 高亮只作用于补充槽：L1 的 highlight / cells 不变。
    @MainActor
    func testL2HighlightDoesNotTouchL1HighlightOrCells() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [.init(text: "你", keySpan: 2, kind: .word, source: .owned)],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        view.supplements = [L2SupplementCandidate(text: "继续", tokenID: 7)]
        let base = try XCTUnwrap(view.currentLayout())
        view.l2Highlight = 0
        let layout = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(layout.highlight, base.highlight)
        XCTAssertEqual(layout.cells, base.cells)
        XCTAssertEqual(layout.supplementHighlight, 0)
        // 越界高亮不产生不可见槽。
        view.supplements = []
        XCTAssertNil(view.l2Highlight)
    }

    func testDirectInitializerKeepsLegalValues() {
        let preferences = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 500)
        XCTAssertEqual(preferences.orientation, .vertical)
        XCTAssertEqual(preferences.horizontalWidth, 500)
    }

    // MARK: - 合法方向

    func testReadsHorizontalOrientation() {
        defaults.set(CandidateOrientation.horizontal.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).orientation, .horizontal)
    }

    func testReadsVerticalOrientation() {
        defaults.set(CandidateOrientation.vertical.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).orientation, .vertical)
    }

    func testOrientationEnumRawValuesAreStable() {
        // 原始值是对外契约（UserDefaults 字符串），必须固定。
        XCTAssertEqual(CandidateOrientation.horizontal.rawValue, "horizontal")
        XCTAssertEqual(CandidateOrientation.vertical.rawValue, "vertical")
    }

    // MARK: - 非法方向回退

    func testInvalidOrientationFallsBackToHorizontal() {
        defaults.set("diagonal", forKey: CandidateLayoutPreferences.orientationKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).orientation, .horizontal)
    }

    func testNonStringOrientationFallsBackToHorizontal() {
        defaults.set(42, forKey: CandidateLayoutPreferences.orientationKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).orientation, .horizontal)
    }

    // MARK: - 宽度钳制

    func testWidthBelowMinimumClampsTo280() {
        defaults.set(100.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).horizontalWidth, 280)
    }

    func testWidthAboveMaximumClampsTo800() {
        defaults.set(2000.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).horizontalWidth, 800)
    }

    func testWidthAtBoundariesIsPreserved() {
        defaults.set(280.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).horizontalWidth, 280)
        defaults.set(800.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).horizontalWidth, 800)
    }

    // MARK: - NaN / 无穷回退

    func testNaNWidthFallsBackToDefault() {
        defaults.set(Double.nan, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).horizontalWidth, 420)
    }

    func testPositiveInfinityWidthFallsBackToDefault() {
        defaults.set(Double.infinity, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).horizontalWidth, 420)
    }

    func testNegativeInfinityWidthFallsBackToDefault() {
        defaults.set(-Double.infinity, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).horizontalWidth, 420)
    }

    func testNonNumericWidthFallsBackToDefault() {
        defaults.set("wide-ish", forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).horizontalWidth, 420)
    }

    func testDirectInitializerClampsAndRejectsNonFinite() {
        XCTAssertEqual(
            CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 10).horizontalWidth,
            280
        )
        XCTAssertEqual(
            CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 5000).horizontalWidth,
            800
        )
        XCTAssertEqual(
            CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: .nan).horizontalWidth,
            420
        )
    }

    // MARK: - 隔离与无副作用

    func testSuitesAreIsolated() {
        defaults.set(CandidateOrientation.vertical.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        defaults.set(600.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)

        let otherSuiteName = "CandidateLayoutPreferencesTests.other.\(UUID().uuidString)"
        let other = UserDefaults(suiteName: otherSuiteName)!
        defer { other.removePersistentDomain(forName: otherSuiteName) }

        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults, configStore: configStore).orientation, .vertical)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: other, configStore: configStore).orientation, .horizontal)
    }

    /// 读取配置**只读**：不得向 `UserDefaults` 写入任何键，也不得改动 Rust 桥接相关键。
    func testReadingPreferencesDoesNotMutateDefaultsOrBridgeConfig() {
        // 预置一个「Rust 桥接配置」键，读取布局配置后必须原样保留。
        let bridgeKey = "com.lingxi.inputmethod.bridgePageSize"
        defaults.set(9, forKey: bridgeKey)
        defaults.set(CandidateOrientation.vertical.rawValue, forKey: CandidateLayoutPreferences.orientationKey)

        let before = defaults.dictionaryRepresentation()
        _ = CandidateLayoutPreferences(defaults: defaults, configStore: configStore)
        let after = defaults.dictionaryRepresentation()

        XCTAssertEqual(before as NSDictionary, after as NSDictionary, "读取配置不得写入或删除任何键")
        XCTAssertEqual(defaults.integer(forKey: bridgeKey), 9)
        // 未设置的宽度键不得被写入。
        XCTAssertNil(defaults.object(forKey: CandidateLayoutPreferences.horizontalWidthKey))
    }
}


