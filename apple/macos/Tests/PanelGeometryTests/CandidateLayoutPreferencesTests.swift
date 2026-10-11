import AppKit
import CoreFoundation
import Foundation
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// 候选布局配置读取（spec §3）。
///
/// 覆盖：精确默认值、两种合法方向、非法方向回退、宽度 280/800 钳制、
/// NaN/无穷回退，以及 `UserDefaults` 隔离与「读取不产生写入」。
final class CandidateLayoutPreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        // 每个用例用独立 suite，避免污染 `.standard` 与并行其他用例。
        suiteName = "CandidateLayoutPreferencesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - 精确默认值

    func testDefaultWidthIs398WhenMissing() {
        let preferences = CandidateLayoutPreferences(defaults: defaults)
        XCTAssertEqual(preferences.orientation, .horizontal)
        XCTAssertEqual(preferences.horizontalWidth, 398)
    }

    func testExplicit420StillHonoured() {
        defaults.set(420, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).horizontalWidth, 420)
    }

    func testShowPinyinDefaultsFalse() {
        XCTAssertFalse(CandidateLayoutPreferences(defaults: defaults).showPinyinInPanel)
        XCTAssertFalse(CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398).showPinyinInPanel)
    }

    func testShowPinyinRejectsNonBool() {
        for value: Any in [1, NSNumber(value: 1), "true", "false", 0, 1.0] {
            defaults.set(value, forKey: CandidateLayoutPreferences.showPinyinKey)
            XCTAssertFalse(CandidateLayoutPreferences(defaults: defaults).showPinyinInPanel, "拒绝非 CFBoolean：\(value)")
            XCTAssertFalse(CandidateLayoutPreferences.strictBool(value))
        }
        XCTAssertFalse(CandidateLayoutPreferences.strictBool(nil))
    }

    func testShowPinyinTrueWhenBoolStored() {
        defaults.set(true, forKey: CandidateLayoutPreferences.showPinyinKey)
        XCTAssertEqual(CFGetTypeID(defaults.object(forKey: CandidateLayoutPreferences.showPinyinKey)! as CFTypeRef), CFBooleanGetTypeID())
        XCTAssertTrue(CandidateLayoutPreferences(defaults: defaults).showPinyinInPanel)
        defaults.set(false, forKey: CandidateLayoutPreferences.showPinyinKey)
        XCTAssertFalse(CandidateLayoutPreferences(defaults: defaults).showPinyinInPanel)
    }

    @MainActor
    func testPreferenceAppliesAtNextComposition() {
        let controller = CandidatePanelController(readPreferences: { CandidateLayoutPreferences(defaults: self.defaults) })
        XCTAssertTrue(controller.beginCompositionIfNeeded())
        XCTAssertFalse(controller.layoutPreferences.showPinyinInPanel)
        defaults.set(true, forKey: CandidateLayoutPreferences.showPinyinKey)
        XCTAssertFalse(controller.beginCompositionIfNeeded())
        XCTAssertFalse(controller.layoutPreferences.showPinyinInPanel)
        controller.hide()
        XCTAssertTrue(controller.beginCompositionIfNeeded())
        XCTAssertTrue(controller.layoutPreferences.showPinyinInPanel)
    }

    @MainActor
    func testPreferenceWindowHidePreservesCompositionSnapshot() throws {
        _ = NSApplication.shared
        let controller = CandidatePanelController(readPreferences: { CandidateLayoutPreferences(defaults: self.defaults) })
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
        defaults.set(true, forKey: CandidateLayoutPreferences.showPinyinKey)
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

    func testDirectInitializerKeepsLegalValues() {
        let preferences = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 500)
        XCTAssertEqual(preferences.orientation, .vertical)
        XCTAssertEqual(preferences.horizontalWidth, 500)
    }

    // MARK: - 合法方向

    func testReadsHorizontalOrientation() {
        defaults.set(CandidateOrientation.horizontal.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).orientation, .horizontal)
    }

    func testReadsVerticalOrientation() {
        defaults.set(CandidateOrientation.vertical.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).orientation, .vertical)
    }

    func testOrientationEnumRawValuesAreStable() {
        // 原始值是对外契约（UserDefaults 字符串），必须固定。
        XCTAssertEqual(CandidateOrientation.horizontal.rawValue, "horizontal")
        XCTAssertEqual(CandidateOrientation.vertical.rawValue, "vertical")
    }

    // MARK: - 非法方向回退

    func testInvalidOrientationFallsBackToHorizontal() {
        defaults.set("diagonal", forKey: CandidateLayoutPreferences.orientationKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).orientation, .horizontal)
    }

    func testNonStringOrientationFallsBackToHorizontal() {
        defaults.set(42, forKey: CandidateLayoutPreferences.orientationKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).orientation, .horizontal)
    }

    // MARK: - 宽度钳制

    func testWidthBelowMinimumClampsTo280() {
        defaults.set(100.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).horizontalWidth, 280)
    }

    func testWidthAboveMaximumClampsTo800() {
        defaults.set(2000.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).horizontalWidth, 800)
    }

    func testWidthAtBoundariesIsPreserved() {
        defaults.set(280.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).horizontalWidth, 280)
        defaults.set(800.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).horizontalWidth, 800)
    }

    // MARK: - NaN / 无穷回退

    func testNaNWidthFallsBackToDefault() {
        defaults.set(Double.nan, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).horizontalWidth, 420)
    }

    func testPositiveInfinityWidthFallsBackToDefault() {
        defaults.set(Double.infinity, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).horizontalWidth, 420)
    }

    func testNegativeInfinityWidthFallsBackToDefault() {
        defaults.set(-Double.infinity, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).horizontalWidth, 420)
    }

    func testNonNumericWidthFallsBackToDefault() {
        defaults.set("wide-ish", forKey: CandidateLayoutPreferences.horizontalWidthKey)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).horizontalWidth, 420)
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

        XCTAssertEqual(CandidateLayoutPreferences(defaults: defaults).orientation, .vertical)
        XCTAssertEqual(CandidateLayoutPreferences(defaults: other).orientation, .horizontal)
    }

    /// 读取配置**只读**：不得向 `UserDefaults` 写入任何键，也不得改动 Rust 桥接相关键。
    func testReadingPreferencesDoesNotMutateDefaultsOrBridgeConfig() {
        // 预置一个「Rust 桥接配置」键，读取布局配置后必须原样保留。
        let bridgeKey = "com.lingxi.inputmethod.bridgePageSize"
        defaults.set(9, forKey: bridgeKey)
        defaults.set(CandidateOrientation.vertical.rawValue, forKey: CandidateLayoutPreferences.orientationKey)

        let before = defaults.dictionaryRepresentation()
        _ = CandidateLayoutPreferences(defaults: defaults)
        let after = defaults.dictionaryRepresentation()

        XCTAssertEqual(before as NSDictionary, after as NSDictionary, "读取配置不得写入或删除任何键")
        XCTAssertEqual(defaults.integer(forKey: bridgeKey), 9)
        // 未设置的宽度键不得被写入。
        XCTAssertNil(defaults.object(forKey: CandidateLayoutPreferences.horizontalWidthKey))
    }
}
