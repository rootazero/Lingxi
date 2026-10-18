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
        // 独立临时 config.json + 一次性 keychain account，绝不触碰生产配置。
        configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CandidateLayoutPreferencesTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        configStore = LingxiConfigurationStore(
            fileURL: configDirectory.appendingPathComponent("config.json"),
            apiKeyAccount: "test.lingxi.\(UUID().uuidString)",
            keychain: InMemoryTestKeychain()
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
        })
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
        })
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

    @MainActor
    func testAssociationAreaAddsIndependentHeightWithoutChangingCellGeometry() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        view.snapshot = FrameSnapshot(generation: 1, sessionId: 1,
            preedit: [],
            candidates: [.init(text: "你", keySpan: 2, kind: .word, source: .owned)],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)

        let withoutAssociation = view.measuredSize()
        let withoutLayout = try XCTUnwrap(view.currentLayout())
        let display = AssociationDisplay(
            text: "继续",
            token: AssociationAcceptToken(requestId: 1, frameId: 1, associationId: 1),
            frameGeneration: 1,
            anchorDigest: Array(repeating: 7, count: 32)
        )
        view.association = display

        let withAssociation = view.measuredSize()
        let withLayout = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(withAssociation.height - withoutAssociation.height,
                       CandidateListView.associationHeight, accuracy: 0.001)
        XCTAssertEqual(withLayout.cells[0].frame.minY - withoutLayout.cells[0].frame.minY,
                       CandidateListView.associationHeight, accuracy: 0.001)
        XCTAssertEqual(withLayout.cells[0].frame.width, withoutLayout.cells[0].frame.width, accuracy: 0.001)

        view.association = nil
        XCTAssertEqual(view.measuredSize(), withoutAssociation)
    }

    func testAssociationDisplayRequiresFullAnchorDigest() {
        XCTAssertEqual(
            AssociationDisplay(
                text: "继续",
                token: AssociationAcceptToken(requestId: 1, frameId: 1, associationId: 1),
                frameGeneration: 1,
                anchorDigest: Array(repeating: 7, count: 32)
            ).anchorDigest.count,
            32
        )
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

/// 内存 Keychain 替身：不落系统 Keychain，随用例销毁。
/// 同 target（PanelGeometryTests）内的其它文件可直接复用以保证隔离。
final class InMemoryTestKeychain: KeychainService, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func read(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[account]
    }

    func save(_ value: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[account] = value
    }

    func delete(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values.removeValue(forKey: account)
    }
}
