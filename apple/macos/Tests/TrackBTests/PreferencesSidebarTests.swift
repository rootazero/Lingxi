import XCTest
import HostSupport
@testable import InputController

/// Task 7：偏好设置分类侧栏的纯值模型测试。
///
/// 只覆盖分类 / 目录项 id / 选择状态；不实例化 `PreferencesWindowController`
/// 或任何 AppKit 窗口，避免测试依赖主线程 UI 生命周期。
final class PreferencesSidebarTests: XCTestCase {
    // MARK: - 方案目录

    func testSchemeCatalogItemIDsFollowProtocolKeys() {
        XCTAssertEqual(SchemeCatalogItem.quanpin.id, "quanpin")
        XCTAssertEqual(SchemeCatalogItem.xiaohe.id, "xiaohe")
        XCTAssertEqual(SchemeCatalogItem.ziranma.id, "ziranma")
        XCTAssertEqual(SchemeCatalogItem.allCases.map(\.id), [
            "quanpin", "xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"
        ])
    }

    /// 自然码不再是占位项：七套双拼表已落地，八项均可选。
    func testSchemeCatalogAllItemsAreSelectable() {
        XCTAssertTrue(SchemeCatalogItem.ziranma.isSelectable)
        XCTAssertTrue(SchemeCatalogItem.quanpin.isSelectable)
        XCTAssertTrue(SchemeCatalogItem.xiaohe.isSelectable)
        XCTAssertTrue(SchemeCatalogItem.allCases.allSatisfy(\.isSelectable),
                      "八套方案均为正式可选项")
        XCTAssertTrue(SchemeCatalogItem.allCases.allSatisfy { !$0.displayName.isEmpty })
    }

    /// 下拉必须包含全部八套方案且没有灰显项。
    @MainActor
    func testSchemePopupOffersAllEightSelectableSchemes() {
        let items = PreferencesWindowController.schemePopupItems()
        XCTAssertEqual(items.map(\.id), [
            "quanpin", "xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"
        ])
        XCTAssertEqual(items.filter(\.isSelectable).map(\.id), items.map(\.id),
                       "全部方案都可选；不再有占位项")
    }

    func testSchemeCatalogIDsAreUniqueAndNeverNumeric() {
        let ids = SchemeCatalogItem.allCases.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        for id in ids {
            XCTAssertFalse(id.isEmpty)
            XCTAssertNil(UInt32(id), "目录 id 不得使用 scheme 数字：\(id)")
        }
    }

    // MARK: - 分类与页面项

    func testCategoryItemIdentifiersAreNonEmptyAndUnique() {
        var seen = Set<String>()
        for category in PreferencesCategory.allCases {
            XCTAssertFalse(category.displayName.isEmpty, "\(category) 缺少中文分类名")
            XCTAssertFalse(category.itemIdentifiers.isEmpty, "\(category) 缺少页面项")

            for identifier in category.itemIdentifiers {
                XCTAssertFalse(identifier.trimmingCharacters(in: .whitespaces).isEmpty,
                               "\(category) 含空项标识")
                XCTAssertTrue(seen.insert(identifier).inserted,
                              "页面项标识在全部分类中必须唯一：\(identifier)")
            }
        }
    }

    func testRequiredCategoriesExist() {
        let categories = Set(PreferencesCategory.allCases)
        XCTAssertEqual(categories, [
            .general, .candidateWindow, .chineseInput, .fuzzy,
            .cloud, .dictionary, .statistics, .advanced, .about
        ])
        XCTAssertEqual(PreferencesCategory.allCases.count, categories.count)
    }

    /// 回归保护：响应速度归入统一云端页；L2 不再有独立授权控件。
    func testResponseSpeedBelongsToCloudPage() {
        XCTAssertTrue(PreferencesCategory.cloud.itemIdentifiers.contains("cloudResponseSpeed"),
                      "响应速度必须归属云端页")
        XCTAssertFalse(PreferencesCategory.cloud.itemIdentifiers.contains("cloudL2ConsentSummary"))
        XCTAssertFalse(PreferencesCategory.cloud.itemIdentifiers.contains("cloudL2ConsentGrant"))
        XCTAssertFalse(PreferencesCategory.cloud.itemIdentifiers.contains("cloudL2ConsentRevoke"))
    }

    /// Task 7：模糊音页的每一项必须与 `FuzzyRule` 一一对应（键名同构，便于 Rust 对齐）。
    func testFuzzyPageIdentifiersMirrorFuzzyRules() {
        let expected = FuzzyRule.allCases.map { "fuzzy.\($0.rawValue)" }
        XCTAssertEqual(PreferencesCategory.fuzzy.itemIdentifiers, expected + ["fuzzyRuntimeStatus"])
    }

    /// Task 7：每页候选数必须留在通用页，并且只接受 5...8。
    func testPageSizeLivesOnGeneralPageAndRangeIsBounded() {
        XCTAssertTrue(PreferencesCategory.general.itemIdentifiers.contains("pageSize"))
        XCTAssertEqual(LingxiConfiguration.pageSizeRange, 5...8)
        XCTAssertEqual(LingxiConfiguration.pageSizeOptions, [5, 6, 7, 8])
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(0), 5)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(4), 5)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(9), 8)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(45), 8)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(5), 5)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(8), 8)
    }

    /// Task 7：词库 / 统计 / 高级 / 关于只放真实只读状态或明确的不可用说明。
    func testReadOnlyPagesExposeStatusIdentifiers() {
        XCTAssertTrue(PreferencesCategory.dictionary.itemIdentifiers.contains("dictionaryCurrentPath"))
        XCTAssertTrue(PreferencesCategory.dictionary.itemIdentifiers.contains("dictionaryManagementUnavailable"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage.scrollView"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage.usageTable"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage.vocabularyTable"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage.cefrTable"))
        XCTAssertFalse(PreferencesCategory.statistics.itemIdentifiers.contains("learningDataFootprint"))
        XCTAssertFalse(PreferencesCategory.statistics.itemIdentifiers.contains("statisticsUnavailable"))
        XCTAssertTrue(PreferencesCategory.advanced.itemIdentifiers.contains("openConfigurationFile"))
        XCTAssertTrue(PreferencesCategory.advanced.itemIdentifiers.contains("cloudTuningUnavailable"))
        XCTAssertTrue(PreferencesCategory.about.itemIdentifiers.contains("aboutVersion"))
        XCTAssertTrue(PreferencesCategory.about.itemIdentifiers.contains("aboutUpdateUnavailable"))
    }

    /// 不可用的能力不得伪装成开关项：这些标识名必须以“不可用/状态”结尾或带 unavailable。
    func testUnavailableCapabilitiesAreNeverPresentedAsToggles() {
        for category in PreferencesCategory.allCases {
            for identifier in category.itemIdentifiers {
                XCTAssertFalse(identifier.hasPrefix("toggle"), "禁止伪造开关：\(identifier)")
            }
        }
    }

    func testEveryCategoryHasDistinctPageIdentifier() {
        let pageIdentifiers = PreferencesCategory.allCases.map(\.pageIdentifier)
        XCTAssertEqual(Set(pageIdentifiers).count, pageIdentifiers.count)
        for category in PreferencesCategory.allCases {
            XCTAssertEqual(category.pageIdentifier, "PreferencesPage.\(category.rawValue)")
        }
    }

    // MARK: - 选择状态

    func testSidebarSelectionUpdatesCurrentCategoryAndContentPage() {
        var selection = PreferencesSidebarSelection()
        XCTAssertEqual(selection.currentCategory, .general)
        XCTAssertEqual(selection.currentPageIdentifier, PreferencesCategory.general.pageIdentifier)
        XCTAssertEqual(selection.currentItemIdentifiers, PreferencesCategory.general.itemIdentifiers)

        selection.select(.cloud)
        XCTAssertEqual(selection.currentCategory, .cloud)
        XCTAssertEqual(selection.currentPageIdentifier, "PreferencesPage.cloud")
        XCTAssertEqual(selection.currentItemIdentifiers, PreferencesCategory.cloud.itemIdentifiers)
    }

    func testSidebarSelectionVisitsEveryCategory() {
        var selection = PreferencesSidebarSelection()
        for category in PreferencesCategory.allCases {
            selection.select(category)
            XCTAssertEqual(selection.currentCategory, category)
            XCTAssertEqual(selection.currentPageIdentifier, category.pageIdentifier)
            XCTAssertEqual(selection.currentItemIdentifiers, category.itemIdentifiers)
        }
    }

    // MARK: - 清除学习统计与近期上下文（真实按钮）

    /// 旧文案「当前没有 API，只能走词库管理」已过时：本页必须有真实清除按钮，
    /// 且标题明确是“学习统计与近期上下文”，不是含糊的“清除历史”。
    @MainActor
    func testLearningStatisticsClearTitleNamesStatisticsAndContext() {
        let title = PreferencesWindowController.learningStatisticsClearTitle
        XCTAssertFalse(title.isEmpty)
        XCTAssertTrue(title.contains("清除学习统计"), "按钮必须明确清除对象：\(title)")
        XCTAssertTrue(title.contains("上下文"), "近期上下文属于清除范围：\(title)")
        XCTAssertFalse(title.contains("词库管理"), "不再引导用户去词库管理：\(title)")
        XCTAssertFalse(title.contains("全部"), "不得暗示抹除全部文本：\(title)")
    }

    /// 说明文案的硬约束：保留用户词条 / 词典与模型配置，聊天记忆另有入口。
    @MainActor
    func testLearningStatisticsClearHelpTextKeepsUserWordsAndPointsToMemoryManagement() {
        let help = PreferencesWindowController.learningStatisticsClearHelpText
        XCTAssertFalse(help.isEmpty)
        XCTAssertTrue(help.contains("保留"), "必须写明保留范围：\(help)")
        XCTAssertTrue(help.contains("用户自建词条"), "必须声明用户词条保留：\(help)")
        XCTAssertTrue(help.contains("词典"), "必须声明词典保留：\(help)")
        XCTAssertTrue(help.contains("模型配置"), "必须声明模型配置保留：\(help)")
        XCTAssertTrue(help.contains("一键回复记忆管理"), "聊天记忆的删除入口必须可发现：\(help)")

        for misleading in ["抹除", "全部文本", "所有数据", "彻底删除"] {
            XCTAssertFalse(help.contains(misleading), "不得宣称已抹除全部文本（\(misleading)）：\(help)")
        }
    }
}
