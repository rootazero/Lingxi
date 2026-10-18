import XCTest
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
        XCTAssertEqual(SchemeCatalogItem.ziranmaPlaceholder.id, "ziranma")
    }

    func testSchemeCatalogPlaceholderIsNotSelectable() {
        XCTAssertTrue(SchemeCatalogItem.ziranmaPlaceholder.isPlaceholder)
        XCTAssertFalse(SchemeCatalogItem.ziranmaPlaceholder.isSelectable)
        XCTAssertFalse(SchemeCatalogItem.quanpin.isPlaceholder)
        XCTAssertTrue(SchemeCatalogItem.quanpin.isSelectable)
        XCTAssertTrue(SchemeCatalogItem.xiaohe.isSelectable)
    }

    /// 回归保护：下拉必须保留自然码占位项（灰显不可选），不得被过滤掉。
    @MainActor
    func testSchemePopupKeepsDisabledZiranmaPlaceholder() {
        let items = PreferencesWindowController.schemePopupItems()
        XCTAssertEqual(items.map(\.id), ["quanpin", "xiaohe", "ziranma"])
        XCTAssertEqual(items.filter(\.isSelectable).map(\.id), ["quanpin", "xiaohe"],
                       "只有全拼与小鹤可选；自然码仅是占位项")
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
        XCTAssertEqual(categories, [.general, .chineseEnglish, .ai, .cloud, .privacy])
        XCTAssertEqual(PreferencesCategory.allCases.count, categories.count)
    }

    /// 回归保护：响应速度的持久化入口 `saveCloudSettings(_:)` 只在 Cloud 页，
    /// 控件必须与保存按钮同页，否则用户在 AI 页改了速度却无法落盘。
    func testResponseSpeedBelongsToCloudPage() {
        XCTAssertTrue(PreferencesCategory.cloud.itemIdentifiers.contains("cloudResponseSpeed"),
                      "AI 响应速度必须归属 Cloud 页（与 saveCloudSettings 同页）")
        XCTAssertFalse(PreferencesCategory.ai.itemIdentifiers.contains("cloudResponseSpeed"),
                       "AI 页的保存入口 saveL2 不持久化 responseSpeed")
        XCTAssertFalse(PreferencesCategory.ai.itemIdentifiers.contains("aiResponseSpeed"),
                       "旧的 aiResponseSpeed 归属已被纠正，不得回流")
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

        selection.select(.privacy)
        XCTAssertEqual(selection.currentCategory, .privacy)
        XCTAssertEqual(selection.currentPageIdentifier, "PreferencesPage.privacy")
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
}
