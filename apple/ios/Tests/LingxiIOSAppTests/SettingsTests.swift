import Foundation
import LingxiIOSShared
import Testing
import UIKit
@testable import Lingxi

@MainActor
struct SettingsTests {
    @Test func containingAppHasStandardLaunchAndIPadOrientationMetadata() throws {
        #expect(Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any] != nil)
        // Bundle key lookup specializes for the running iPhone; inspect the actual built iPad metadata.
        let data = try Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Info.plist"))
        let info = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let orientations = try #require(info["UISupportedInterfaceOrientations~ipad"] as? [String])
        #expect(Set(orientations) == Set(["UIInterfaceOrientationPortrait", "UIInterfaceOrientationPortraitUpsideDown",
                                        "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]))
    }

    @Test func actualSchemeControlPersistsNewValueAndPreservesUnrelatedJSON() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        try Data("{\"schemaVersion\":1,\"scheme\":\"quanpin\",\"futureSetting\":{\"keep\":true}}".utf8).write(to: url)
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        let controller = SettingsViewController(model: model)
        controller.loadViewIfNeeded()
        let original = model.configuration
        #expect(controller.schemeControl.selectedSegmentIndex == 0)
        controller.schemeControl.selectedSegmentIndex = 1
        controller.schemeControl.sendActions(for: .valueChanged)
        #expect(original.scheme == .quanpin)
        #expect(model.configuration.scheme == .xiaohe)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(json["inputScheme"] as? String == "xiaohe")
        #expect((json["futureSetting"] as? [String: Bool])?["keep"] == true)
        #expect(controller.statusLabel.text == model.diagnostic)
        #expect(model.diagnostic.contains("已保存"))
        #expect(try files.contentsOfDirectory(atPath: directory.path) == ["config.json"])
        // A fresh controller must observe disk, not the first model's mutable state.
        let reopened = SettingsViewController(model: SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory)))
        reopened.loadViewIfNeeded()
        #expect(reopened.schemeControl.selectedSegmentIndex == 1)
    }

    @Test func candidateSwitchPersistsAndReloadsWithoutChangingUnavailableScheme() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        try Data(#"{"version":1,"inputScheme":"ziranma","futureFlag":true}"#.utf8).write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let model = SettingsModel(store: store)
        let controller = SettingsDetailViewController(category: .candidateWindow, model: model)
        controller.loadViewIfNeeded()
        let row = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(row.accessoryView === controller.showPinyinSwitch)
        #expect(!controller.showPinyinSwitch.isOn)
        controller.showPinyinSwitch.isOn = true
        controller.showPinyinSwitch.sendActions(for: .valueChanged)
        #expect(model.configuration.showPinyinInCandidates)
        #expect(try store.load().showPinyinInCandidates)
        let reopened = SettingsDetailViewController(category: .candidateWindow, model: SettingsModel(store: store))
        reopened.loadViewIfNeeded()
        #expect(reopened.showPinyinSwitch.isOn)
        reopened.showPinyinSwitch.isOn = false
        reopened.showPinyinSwitch.sendActions(for: .valueChanged)
        #expect(try !store.load().showPinyinInCandidates)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(json["inputScheme"] as? String == "ziranma")
        #expect(json["futureFlag"] as? Bool == true)
    }

    @Test(arguments: [nil, "corrupt", #"{"version":99}"#] as [String?])
    func failedCandidateSwitchShowsDiagnosticAndPreservesOriginalFile(_ contents: String?) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        if let contents { try Data(contents.utf8).write(to: url) }
        let model = SettingsModel(store: AppGroupStore(
            sharedDirectoryURL: contents == nil ? nil : directory))
        let controller = SettingsDetailViewController(category: .candidateWindow, model: model)
        controller.loadViewIfNeeded()
        controller.showPinyinSwitch.isOn = true
        controller.showPinyinSwitch.sendActions(for: .valueChanged)
        #expect(!controller.showPinyinSwitch.isOn)
        #expect(!model.configuration.showPinyinInCandidates)
        let footer = try #require(controller.tableView(controller.tableView, titleForFooterInSection: 0))
        #expect(!footer.isEmpty)
        #expect(footer == model.diagnostic)
        #expect(!footer.contains("已保存"))
        if let contents { #expect(try String(contentsOf: url, encoding: .utf8) == contents) }
    }

    @Test func failedControlSaveIsNotPresentedAsSharedSuccess() {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let controller = SettingsViewController(model: model)
        controller.loadViewIfNeeded()
        controller.schemeControl.selectedSegmentIndex = 1
        controller.schemeControl.sendActions(for: .valueChanged)
        #expect(model.configuration.scheme == .quanpin)
        #expect(controller.schemeControl.selectedSegmentIndex == 0)
        #expect(controller.statusLabel.text == model.diagnostic)
        #expect(!model.diagnostic.contains("已保存"))
        #expect(model.diagnostic.contains("离线"))
    }

    @Test(arguments: ["corrupt", "{\"schemaVersion\":99,\"scheme\":\"xiaohe\"}",
                      "{\"version\":1,\"inputScheme\":42}"])
    func failedSaveRetainsLoadedXiaoheWithoutClaimingDefaultOrQuanpin(_ replacement: String) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration(scheme: .xiaohe))
        let controller = SettingsViewController(model: SettingsModel(store: store))
        controller.loadViewIfNeeded()
        let url = directory.appendingPathComponent("config.json")
        try Data(replacement.utf8).write(to: url)
        controller.schemeControl.selectedSegmentIndex = 0
        controller.schemeControl.sendActions(for: .valueChanged)
        #expect(controller.schemeControl.selectedSegmentIndex == 1)
        let diagnostic = try #require(controller.statusLabel.text)
        #expect(!diagnostic.contains("暂用"))
        #expect(!diagnostic.contains("默认设置"))
        #expect(!diagnostic.contains("全拼"))
        #expect(try String(contentsOf: url, encoding: .utf8) == replacement)
    }

    @Test func unsupportedConfigStaysUntouchedAfterActualControlAction() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = Data("{\"schemaVersion\":99,\"scheme\":\"xiaohe\",\"future\":true}".utf8)
        try original.write(to: url)
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        let controller = SettingsViewController(model: model)
        controller.loadViewIfNeeded()
        #expect(model.configuration.scheme == .quanpin)
        #expect(!model.diagnostic.contains("已保存"))
        controller.schemeControl.selectedSegmentIndex = 1
        controller.schemeControl.sendActions(for: .valueChanged)
        #expect(try Data(contentsOf: url) == original)
        #expect(controller.schemeControl.selectedSegmentIndex == 0)
        #expect(!model.diagnostic.contains("已保存"))
    }

    @Test func cloudAPIKeyActionsAreExplicitAndMergeLatestConfiguration() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration(scheme: .quanpin))
        let model = SettingsModel(store: store)
        let controller = SettingsDetailViewController(category: .cloud, model: model)
        controller.loadViewIfNeeded()

        try store.save(IOSConfiguration(scheme: .xiaohe))
        let apiKeyField = try #require(
            controller.tableView(controller.tableView,
                                 cellForRowAt: IndexPath(row: 0, section: 0)).accessoryView as? UITextField)
        apiKeyField.text = "sk-test"
        controller.tableView(controller.tableView, didSelectRowAt: IndexPath(row: 0, section: 1))
        #expect(model.configuration.scheme == .xiaohe)
        #expect(model.configuration.cloudApiKey == "sk-test")

        apiKeyField.text = ""
        controller.tableView(controller.tableView, didSelectRowAt: IndexPath(row: 0, section: 1))
        #expect(model.configuration.cloudApiKey == "sk-test")

        try store.save(IOSConfiguration(scheme: .xiaohe, cloudApiKey: "external-key"))
        model.selectScheme(.quanpin)
        #expect(model.configuration.scheme == .quanpin)
        #expect(model.configuration.cloudApiKey == "external-key")

        controller.tableView(controller.tableView, didSelectRowAt: IndexPath(row: 1, section: 1))
        #expect(model.configuration.cloudApiKey == nil)
        let json = try #require(JSONSerialization.jsonObject(
            with: Data(contentsOf: directory.appendingPathComponent("config.json"))) as? [String: Any])
        #expect(json["cloudApiKey"] == nil)
        #expect(json["inputScheme"] as? String == "quanpin")
    }

    @Test func categoryMenuMatchesMacOSOrderAndLabels() {
        #expect(SettingsCategory.allCases.map(\.rawValue) == [
            "general", "candidateWindow", "chineseInput", "fuzzy", "cloud",
            "voice", "dictionary", "statistics", "advanced", "about"
        ])
        #expect(SettingsCategory.allCases.map(\.title) == [
            "通用", "候选窗口", "中文输入", "模糊音", "云服务",
            "语音输入", "词库", "统计", "高级", "关于"
        ])
    }

    @Test(arguments: SettingsCategory.allCases)
    func everySettingsCategoryRendersItsDeclaredRows(_ category: SettingsCategory) throws {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let categories = SettingsCategoryListViewController(model: model)
        categories.loadViewIfNeeded()
        let categoryIndex = try #require(SettingsCategory.allCases.firstIndex(of: category))
        let menuCell = categories.tableView(categories.tableView,
                                           cellForRowAt: IndexPath(row: categoryIndex, section: 0))
        #expect(menuCell.accessibilityLabel == category.title)
        #expect(menuCell.accessoryType == .disclosureIndicator)

        let page = SettingsDetailViewController(category: category, model: model)
        page.loadViewIfNeeded()
        page.viewWillAppear(false)
        #expect(page.title == category.title)
        #expect(page.tableView.accessibilityIdentifier == "settings.page.\(category.rawValue)")
        let rows = category == .chineseInput ? [2, 1] : category == .cloud ? [1, 3] : [1]
        #expect(page.numberOfSections(in: page.tableView) == rows.count)
        for (section, count) in rows.enumerated() {
            #expect(page.tableView(page.tableView, numberOfRowsInSection: section) == count)
            #expect(page.tableView(page.tableView, titleForHeaderInSection: section) != nil)
            for row in 0..<count {
                let cell = page.tableView(page.tableView,
                                          cellForRowAt: IndexPath(row: row, section: section))
                #expect(cell.textLabel?.text?.isEmpty == false)
                #expect(cell.accessibilityIdentifier != nil)
            }
        }
    }

    @Test func iPhoneUsesHierarchicalNavigation() throws {
        let root = SettingsNavigationFactory.makeRoot(
            model: SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil)), idiom: .phone)
        let navigation = try #require(root as? UINavigationController)
        #expect(navigation.navigationBar.prefersLargeTitles)
        #expect(navigation.viewControllers.first is SettingsCategoryListViewController)
    }

    @Test func iPadUsesTwoColumnNavigationAndUpdatesDetailSelection() throws {
        let root = SettingsNavigationFactory.makeRoot(
            model: SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil)), idiom: .pad)
        let split = try #require(root as? UISplitViewController)
        let primary = try #require(split.viewController(for: .primary) as? UINavigationController)
        let categories = try #require(primary.viewControllers.first as? SettingsCategoryListViewController)
        #expect(primary.navigationBar.prefersLargeTitles)
        #expect(split.viewController(for: .secondary) is UINavigationController)

        categories.loadViewIfNeeded()
        categories.tableView(categories.tableView, didSelectRowAt: IndexPath(row: 2, section: 0))
        let secondary = try #require(split.viewController(for: .secondary) as? UINavigationController)
        #expect((secondary.topViewController as? SettingsDetailViewController)?.category == .chineseInput)
    }
}
