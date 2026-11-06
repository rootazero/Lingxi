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
        #expect(json["scheme"] as? String == "xiaohe")
        #expect((json["futureSetting"] as? [String: Bool])?["keep"] == true)
        #expect(controller.statusLabel.text == model.diagnostic)
        #expect(model.diagnostic.contains("已保存"))
        #expect(try files.contentsOfDirectory(atPath: directory.path) == ["config.json"])
        // A fresh controller must observe disk, not the first model's mutable state.
        let reopened = SettingsViewController(model: SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory)))
        reopened.loadViewIfNeeded()
        #expect(reopened.schemeControl.selectedSegmentIndex == 1)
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
                      "{\"schemaVersion\":1,\"scheme\":\"unknown\"}"])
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
}
