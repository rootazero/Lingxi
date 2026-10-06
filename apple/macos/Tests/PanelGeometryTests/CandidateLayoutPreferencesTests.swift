import Foundation
import CandidatePanelController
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

    func testDefaultsAreHorizontalAnd420WhenNothingStored() {
        let preferences = CandidateLayoutPreferences(defaults: defaults)
        XCTAssertEqual(preferences.orientation, .horizontal)
        XCTAssertEqual(preferences.horizontalWidth, 420)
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
