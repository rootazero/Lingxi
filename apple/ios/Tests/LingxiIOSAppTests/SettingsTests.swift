import Foundation
import LingxiDictionaryStorage
import LingxiIOSAI
import LingxiIOSRustBridge
import LingxiIOSShared
import Testing
import UIKit
import os
@testable import Lingxi

@MainActor
private final class SettingsStatisticsHost: IOSRustStatisticsHost {
    var clearError: IOSHostError?
    var persistError: IOSHostError?
    var readError: IOSHostError?
    var dictionaryInfoCalls = 0
    var setDayCalls = 0
    var statisticsCalls = 0
    var learningCalls = 0
    var clearCalls = 0
    var persistCalls = 0
    var destroyCalls = 0

    func setStatisticsDay(_ day: UInt32) throws(IOSHostError) { setDayCalls += 1 }
    func statistics() throws(IOSHostError) -> IOSStatisticsSnapshot {
        statisticsCalls += 1
        if let readError { throw readError }
        let counts = IOSUsageCounts(hanzi: 3, chineseWords: 2, englishWords: 1, commits: 4)
        let usage = IOSUsageSummary(today: counts, recent7Days: counts, total: counts, activeDays: 1, firstDay: 20260101)
        let vocabulary = IOSVocabularySummary(seen: 5, familiar: 4, committed: 3, used: 2, newThisWeek: 1,
            levels: [IOSVocabularyLevel(level: "A1", total: 5, seen: 5, familiar: 4, committed: 3)])
        return IOSStatisticsSnapshot(available: true, levelsAvailable: true, usage: usage, vocabulary: vocabulary)
    }
    func learningStatistics() throws(IOSHostError) -> IOSLearningStatisticsSnapshot {
        learningCalls += 1
        if let readError { throw readError }
        return IOSLearningStatisticsSnapshot(learningEnabled: true, statisticsClearPending: false,
            userWords: 2, counts: 3, ngrams: 4, tick: 5, droppedEntries: 0, skippedLines: 0,
            blockedFiles: 0, corruptFiles: 0)
    }
    func dictionaryInfo() throws(IOSHostError) -> IOSDictionaryInfoSnapshot {
        dictionaryInfoCalls += 1
        if let readError { throw readError }
        return IOSDictionaryInfoSnapshot(entryCount: 9, keyCount: 7, hasLanguageModel: true,
            hasLearner: true, path: "/rust/base.lx")
    }
    func clearLearningStatistics() throws(IOSHostError) -> IOSFrame {
        clearCalls += 1
        if let clearError { throw clearError }
        return IOSFrame(generation: 1, sessionID: 1, preedit: [], candidates: [], commit: nil,
                        hasMore: false, truncated: false, persistHint: 1, error: nil)
    }
    func persist() throws(IOSHostError) {
        persistCalls += 1
        if let persistError { throw persistError }
    }

    func destroy() { destroyCalls += 1 }
}

@MainActor
private final class SettingsRuntimeOwner: SettingsConfigurationOwner {
    var configuration: IOSConfiguration
    var diagnostic = ""
    func cloudDidResume(_ confirmed: IOSConfiguration) { configuration = confirmed }
    var saveCount = 0
    var shouldSave = true
    var onRejectedSave: (() throws -> Void)?
    var store: AppGroupStore?

    init(configuration: IOSConfiguration = IOSConfiguration()) {
        self.configuration = configuration
    }

    func persist(_ mutation: (IOSConfiguration) throws -> IOSConfiguration) -> Bool {
        saveCount += 1
        do {
            guard shouldSave else {
                try onRejectedSave?()
                diagnostic = "owner rejected"
                return false
            }
            configuration = try store?.mutate(mutation) ?? mutation(configuration)
            return true
        } catch {
            diagnostic = error.localizedDescription
            return false
        }
    }
}

private final class CloudCheckProtocol: URLProtocol, @unchecked Sendable {
    static let held = OSAllocatedUnfairLock(uncheckedState: [String: CloudCheckProtocol]())
    @MainActor static func waitForRequest(_ path: String) async throws -> CloudCheckProtocol {
        for _ in 0..<200 where held.withLockUnchecked({ $0[path] == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        return try #require(held.withLockUnchecked { $0.removeValue(forKey: path) })
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "gateway.example",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer draft" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if url.path.contains("held") {
            Self.held.withLockUnchecked { $0[url.path] = self }
        } else { respond() }
    }
    func respond() {
        let url = request.url!
        let listing = url.lastPathComponent == "models"
        let code = listing && !url.path.contains("choices") ? 404 : 200
        var body = listing ? #"{"data":[{"id":"draft"},{"id":"chosen"},{"id":"\#(String(repeating: "界", count: 86))"}]}"# : #"{"choices":[{"message":{"content":"OK"}}]}"#
        if url.path.contains("large-choices") {
            let items = (0..<500).map { ["id": "m\($0)", "description": String(repeating: "x", count: 1960)] }
            body = String(decoding: try! JSONSerialization.data(withJSONObject: ["data": items]), as: UTF8.self)
        }
        if url.path.contains("oversize-choices") {
            body += String(repeating: " ", count: (listing ? 4194305 : 65537) - body.utf8.count)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct SettingsTests {
    @Test func cloudChecksUseDraftWithoutSavingOrGrantingConsent() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withCloudSettings(endpoint: "https://gateway.example", model: "m", apiKey: "saved"))
        let original = try store.load()
        let model = SettingsModel(store: store)
        let controller = SettingsCategoryViewController(category: .cloud, model: model)
        controller.checkTransport = IOSBoundedURLSessionTransport(protocolClasses: [CloudCheckProtocol.self])
        controller.loadViewIfNeeded()
        let views = allSubviews(of: controller.view)
        func control(_ id: String) throws -> UIControl {
            try #require(views.first { $0.accessibilityIdentifier == id } as? UIControl)
        }
        let field = try #require(try control("cloudAPIKey") as? UITextField)
        let address = try #require(try control("cloudEndpoint") as? UITextField)
        let name = try #require(try control("cloudModel") as? UITextField)
        let status = try #require(views.first { $0.accessibilityIdentifier == "cloud.checkStatus" } as? UILabel)
        let list = try control("cloud.models")
        let test = try control("cloud.test")
        controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 1780)
        controller.view.layoutIfNeeded()
        let screenshot = UIGraphicsImageRenderer(bounds: controller.view.bounds).pngData { context in
            controller.view.layer.render(in: context.cgContext)
        }
        Attachment.record(screenshot, named: "ios-cloud.png")
        field.text = "draft"
        test.sendActions(for: .touchUpInside)
        await controller.checkTask?.value
        #expect(status.text?.contains("已收到聊天内容") == true)
        list.sendActions(for: .touchUpInside)
        await controller.checkTask?.value
        #expect(status.text?.contains("手填") == true)
        #expect(try store.load() == original)
        address.text = "https://gateway.example/held/v1"
        list.sendActions(for: .touchUpInside)
        let previous = try #require(controller.checkTask)
        let sent = try await CloudCheckProtocol.waitForRequest("/held/v1/models")
        address.text = "https://new.example"
        address.sendActions(for: .editingChanged)
        _ = sent
        await previous.value
        #expect(previous.isCancelled && field.text == "" && status.text == nil)
        list.sendActions(for: .touchUpInside)
        #expect(controller.checkTask == nil)
        name.text = "  Vendor/model:Preview  "
        name.sendActions(for: .editingDidEnd)
        #expect(try store.load().cloudModel == "Vendor/model:Preview")
    }

    @Test func cloudModelSelectionEndsEditingAndRechecksSavedTarget() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let target = "https://gateway.example/choices/v1"
        try store.save(IOSConfiguration().withCloudSettings(endpoint: target, model: "m", apiKey: "saved"))
        let model = SettingsModel(store: store)
        let controller = SettingsCategoryViewController(category: .cloud, model: model)
        controller.checkTransport = IOSBoundedURLSessionTransport(protocolClasses: [CloudCheckProtocol.self])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let old = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; old?.makeKeyAndVisible() }
        controller.view.layoutIfNeeded()
        func control<T: UIView>(_ id: String, _ type: T.Type) throws -> T {
            try #require(allSubviews(of: controller.view).first { $0.accessibilityIdentifier == id } as? T)
        }
        let key = try control("cloudAPIKey", UITextField.self)
        let status = try control("cloud.checkStatus", UILabel.self)
        try #require(key.becomeFirstResponder() && key.isFirstResponder)
        key.text = "draft"
        key.sendActions(for: .editingChanged)
        try control("cloud.test", UIButton.self).sendActions(for: .touchUpInside)
        await controller.checkTask?.value
        #expect(status.text?.contains("已收到聊天内容") == true)
        #expect(key.isFirstResponder && key.text == "draft")
        #expect(try store.load().cloudApiKey == "saved")
        try control("cloud.models", UIButton.self).sendActions(for: .touchUpInside)
        await controller.checkTask?.value
        let menu = try #require(allSubviews(of: controller.view).compactMap { ($0 as? UIButton)?.menu }.first { $0.children.contains { $0.title == "chosen" } })
        #expect(menu.children.map(\.title) == ["chosen"])
        let action = try #require(menu.children.first { $0.title == "chosen" } as? UIAction)
        let trigger = UIButton(primaryAction: action)
        trigger.sendActions(for: .primaryActionTriggered)
        #expect(try store.load().cloudApiKey == "draft")
        #expect(try store.load().cloudModel == "chosen")
        #expect(!key.isFirstResponder)
        let name = try control("cloudModel", UITextField.self)
        name.text = String(repeating: "界", count: 86)
        try control("cloud.test", UIButton.self).sendActions(for: .touchUpInside)
        #expect(controller.checkTask == nil)
        #expect(status.text?.contains("256") == true)
    }

    @Test func invalidSavedModelDoesNotBlameTheSavedEndpoint() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let config = try IOSConfiguration().withCloudSettings(endpoint: "https://gateway.example", model: "m", apiKey: nil)
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        raw["cloudModel"] = "  "
        try JSONSerialization.data(withJSONObject: raw).write(to: directory.appendingPathComponent("config.json"))
        let before = try store.load()
        let controller = SettingsCategoryViewController(category: .cloud, model: SettingsModel(store: store))
        let views = allSubviews(of: controller.view)
        let key = try #require(views.first { $0.accessibilityIdentifier == "cloudAPIKey" } as? UITextField)
        let status = try #require(views.first { $0.accessibilityIdentifier == "cloud.checkStatus" } as? UILabel)
        key.text = "draft"
        key.sendActions(for: .editingDidEnd)
        #expect(status.text == "请先修复并保存模型 ID，再填写密钥。")
        #expect(try store.load() == before)
        #expect(key.text == "draft")
    }

    @Test func firstEndpointChangeAsksForAKey() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withCloudSettings(endpoint: "https://gateway.example", model: "m", apiKey: nil))
        let controller = SettingsCategoryViewController(category: .cloud, model: SettingsModel(store: store))
        let views = allSubviews(of: controller.view)
        let address = try #require(views.first { $0.accessibilityIdentifier == "cloudEndpoint" } as? UITextField)
        let status = try #require(views.first { $0.accessibilityIdentifier == "cloud.checkStatus" } as? UILabel)
        address.text = "https://new.example"
        address.sendActions(for: .editingDidEnd)
        #expect(try store.load().cloudApiKey == nil)
        #expect(status.text == "地址已保存，请填写密钥。")
    }

    @Test(arguments: [false, true])
    func cloudSelectionDoesNotRetryAfterFailedKeySaveEvenIfDraftMatchesDisk(paused: Bool) async throws {
        try await checkFailedSelection(paused: paused, recoverable: false)
    }

    @Test func cloudSelectionCanResumeAfterInterruptedKeySave() async throws {
        try await checkFailedSelection(paused: true, recoverable: true)
    }

    @Test func cloudSelectionCanResumeAfterInterruptedModelSave() async throws {
        try await checkFailedSelection(paused: true, recoverable: true, interruption: .modelSave)
    }

    @Test func cloudFetchShowsRecoveryForPauseAfterRendering() async throws {
        try await checkFailedSelection(paused: true, recoverable: true, interruption: .beforeFetch)
    }

    @Test func cloudSelectionShowsRecoveryForPauseAfterFetch() async throws {
        try await checkFailedSelection(paused: true, recoverable: true, interruption: .beforeSelection)
    }

    private enum Interruption { case keySave, modelSave, beforeFetch, beforeSelection }

    private func checkFailedSelection(paused: Bool, recoverable: Bool, interruption: Interruption = .keySave) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withCloudSettings(endpoint: "https://gateway.example/choices/v1", model: "m",
                                                              apiKey: recoverable && interruption == .keySave ? "old" : "draft"))
        if paused && !recoverable {
            let full = try store.load().withCloudSettings(endpoint: "https://gateway.example/choices/v1", model: "m", apiKey: "old")
            try JSONEncoder().encode(full.withBehaviorRevision(.max)).write(to: directory.appendingPathComponent("config.json"))
        }
        let before = try store.load()
        let owner = SettingsRuntimeOwner(configuration: before)
        owner.store = store
        owner.shouldSave = paused && !recoverable
        func pauseCloud() throws {
            try Data().write(to: directory.appendingPathComponent(".lingxi-cloud-changing"))
        }
        if recoverable {
            // Simulate an interrupted write just after the store creates the marker.
            owner.onRejectedSave = pauseCloud
        }
        let model = SettingsModel(store: store, runtimeOwner: owner)
        let controller = SettingsCategoryViewController(category: .cloud, model: model)
        controller.checkTransport = IOSBoundedURLSessionTransport(protocolClasses: [CloudCheckProtocol.self])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let old = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; old?.makeKeyAndVisible() }
        controller.view.layoutIfNeeded()
        let views = allSubviews(of: controller.view)
        let key = try #require(views.first { $0.accessibilityIdentifier == "cloudAPIKey" } as? UITextField)
        let list = try #require(views.first { $0.accessibilityIdentifier == "cloud.models" } as? UIButton)
        let status = try #require(views.first { $0.accessibilityIdentifier == "cloud.checkStatus" } as? UILabel)
        if interruption == .keySave {
            try #require(key.becomeFirstResponder() && key.isFirstResponder)
            key.text = "draft"
            key.sendActions(for: .editingChanged)
        } else {
            try #require(!key.isFirstResponder && key.text == "" && before.cloudApiKey == "draft")
        }
        func fetchAndChoose() async throws {
            if interruption == .beforeFetch { try pauseCloud() }
            list.sendActions(for: .touchUpInside)
            if interruption == .beforeFetch {
                #expect(controller.checkTask == nil)
                return
            }
            await controller.checkTask?.value
            try #require(status.text == "请选择或手填模型 ID。")
            let action = try #require(views.compactMap { ($0 as? UIButton)?.menu }.flatMap(\.children).first { $0.title == "chosen" } as? UIAction)
            if interruption == .beforeSelection { try pauseCloud() }
            UIButton(primaryAction: action).sendActions(for: .primaryActionTriggered)
        }
        let prompt = "密钥尚未保存。请点入密钥框确认后，再重新获取模型。"
        #expect(!views.contains { $0.accessibilityIdentifier == "cloud.resume" && !$0.isHidden })
        try await fetchAndChoose()
        let expectedSaves = interruption == .beforeFetch || interruption == .beforeSelection ? 0 : 1
        #expect(owner.saveCount == expectedSaves)
        #expect(try store.load().cloudModel == "m")
        if paused {
            #expect(store.cloudChangePending)
            #expect(try store.load() == before)
            let expectedKey = interruption == .keySave ? "draft" : ""
            #expect(key.text == expectedKey)
            #expect(status.text == "云端已暂停，请核对已保存的设置并恢复云端。")
            let resume = try #require(allSubviews(of: controller.view).compactMap { $0 as? UIButton }
                .first { $0.accessibilityIdentifier == "cloud.resume" && !$0.isHidden })
            #expect(resume.window === window && resume.isEnabled)
            #expect(key.window === window && key.text == expectedKey)
            list.sendActions(for: .touchUpInside)
            #expect(controller.checkTask == nil)
            #expect(status.text == "云端已暂停，请核对已保存的设置并恢复云端。")
            if recoverable {
                var accept: (() -> Void)?
                controller.dictionaryConfirmationPresenter = { _, _, agreed in accept = agreed }
                resume.sendActions(for: .touchUpInside)
                let confirm = try #require(accept)
                #expect(store.cloudChangePending)
                confirm()
                #expect(!store.cloudChangePending)
                #expect(try store.load() == before)
            }
            return
        }
        #expect(status.text == prompt)
        #expect(key.text == "draft" && key.window === window)

        owner.shouldSave = true
        try #require(!key.isFirstResponder)
        try await fetchAndChoose()
        #expect(owner.saveCount == 1 && !key.isFirstResponder)
        #expect(try store.load() == before)
        #expect(key.text == "draft" && key.window === window)
        #expect(status.text == prompt)

        try #require(key.becomeFirstResponder() && key.isFirstResponder)
        try await fetchAndChoose()
        let saved = try store.load()
        #expect(owner.saveCount == 3 && saved.behaviorRevision == before.behaviorRevision + 2)
        #expect(saved.cloudApiKey == "draft" && saved.cloudModel == "chosen")
        #expect(!key.isFirstResponder && key.text == "")
    }

    @Test(.serialized, arguments: [("cloudAPIKey", true, false), ("cloudAPIKey", true, true),
                                  ("cloudEndpoint", true, false), ("cloudEndpoint", false, false),
                                  ("cloudModel", true, false), ("cloudModel", false, false)])
    func cloudSelectionKeepsPendingKeyBeforeEndingEditing(field: String, canSave: Bool, invalidAddress: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let target = "https://gateway.example/choices/v1"
        let original = field == "cloudModel" ? target : "https://gateway.example"
        try store.save(IOSConfiguration().withCloudSettings(endpoint: original, model: "original", apiKey: "saved"))
        let before = try store.load()
        let owner = SettingsRuntimeOwner(configuration: before)
        owner.shouldSave = false
        let model = SettingsModel(store: store, runtimeOwner: canSave ? nil : owner)
        let controller = SettingsCategoryViewController(category: .cloud, model: model)
        controller.checkTransport = IOSBoundedURLSessionTransport(protocolClasses: [CloudCheckProtocol.self])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let old = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; old?.makeKeyAndVisible() }
        controller.view.layoutIfNeeded()
        let views = allSubviews(of: controller.view)
        func textField(_ id: String) throws -> UITextField {
            try #require(views.first { $0.accessibilityIdentifier == id } as? UITextField)
        }
        let address = try textField("cloudEndpoint")
        let name = try textField("cloudModel")
        let key = try textField("cloudAPIKey")
        let active = try textField(field)
        let list = try #require(views.first { $0.accessibilityIdentifier == "cloud.models" } as? UIButton)
        let status = try #require(views.first { $0.accessibilityIdentifier == "cloud.checkStatus" } as? UILabel)
        try #require(active.becomeFirstResponder() && active.isFirstResponder)
        address.text = target
        address.sendActions(for: .editingChanged)
        name.text = "pending"
        name.sendActions(for: .editingChanged)
        key.text = "draft"
        key.sendActions(for: .editingChanged)
        list.sendActions(for: .touchUpInside)
        await controller.checkTask?.value
        try #require(status.text == "请选择或手填模型 ID。")
        try #require(active.isFirstResponder && key.text == "draft")
        let action = try #require(views.compactMap { ($0 as? UIButton)?.menu }.flatMap(\.children).first { $0.title == "chosen" } as? UIAction)
        UIButton(primaryAction: action).sendActions(for: .primaryActionTriggered)
        let after = try store.load()
        #expect(after == before) // Includes the private cloudKeyTarget binding.
        #expect(owner.saveCount == 0)
        #expect(active.isFirstResponder)
        #expect(address.window === window && address.text == target)
        #expect(name.window === window && name.text == "pending")
        #expect(key.window === window && key.text == "draft")
        let prompt = active === key ? "请先核对地址和密钥，再重新获取模型。" : "请先完成当前编辑，再填写密钥并获取模型。"
        #expect(status.window === window && status.text == prompt)

        if active === key {
            if invalidAddress {
                address.text = "invalid"
                address.sendActions(for: .editingChanged)
                key.text = "draft"
                key.sendActions(for: .editingChanged)
            }
            address.becomeFirstResponder()
            #expect(try store.load() == before)
            #expect(address.isFirstResponder && address.window === window)
            #expect(address.text == (invalidAddress ? "invalid" : target))
            #expect(key.window === window && key.text == "draft")
            #expect(status.text == "地址尚未保存，密钥未保存。请先结束地址编辑，再填写密钥。")
            address.resignFirstResponder()
            let saved = try store.load()
            if invalidAddress {
                #expect(saved == before)
            } else {
                #expect(saved.cloudEndpoint == "https://gateway.example/choices/v1/chat/completions")
                #expect(saved.cloudModel == "original" && saved.cloudApiKey == nil)
                #expect(saved.behaviorRevision == before.behaviorRevision + 1)
                let refreshed = try #require(allSubviews(of: controller.view).first { $0.accessibilityIdentifier == "cloudAPIKey" } as? UITextField)
                #expect(refreshed !== key && refreshed.text == "")
                #expect(status.window === window && status.text == "地址已保存，请填写密钥。")
            }
        } else {
            // Discard the key explicitly, then exercise the real save or injected failure.
            key.text = ""
            active.resignFirstResponder()
            if canSave {
                let saved = try store.load()
                #expect(saved.cloudEndpoint == "https://gateway.example/choices/v1/chat/completions")
                #expect(saved.cloudModel == (active === name ? "pending" : "original"))
                #expect(saved.cloudApiKey == (active === name ? "saved" : nil))
            } else {
                #expect(owner.saveCount == 1)
                #expect(try store.load() == before)
            }
        }
    }

    @Test func cloudCheckRejectsDifferentDraftTarget() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withCloudSettings(endpoint: "https://gateway.example", model: "original", apiKey: "saved"))
        let controller = SettingsCategoryViewController(category: .cloud, model: SettingsModel(store: store))
        controller.checkTransport = IOSBoundedURLSessionTransport(protocolClasses: [CloudCheckProtocol.self])
        controller.loadViewIfNeeded()
        let views = allSubviews(of: controller.view)
        let address = try #require(views.first { $0.accessibilityIdentifier == "cloudEndpoint" } as? UITextField)
        let key = try #require(views.first { $0.accessibilityIdentifier == "cloudAPIKey" } as? UITextField)
        let list = try #require(views.first { $0.accessibilityIdentifier == "cloud.models" } as? UIButton)
        let status = try #require(views.first { $0.accessibilityIdentifier == "cloud.checkStatus" } as? UILabel)
        address.text = "https://gateway.example/choices/v1"
        key.text = "draft"
        list.sendActions(for: .touchUpInside)
        await controller.checkTask?.value
        let action = try #require(views.compactMap { ($0 as? UIButton)?.menu }.flatMap(\.children).first { $0.title == "chosen" } as? UIAction)
        UIButton(primaryAction: action).sendActions(for: .primaryActionTriggered)
        #expect(try store.load().cloudModel == "original")
        #expect(status.text?.contains("核对") == true)
        #expect(key.text == "draft" && key.superview != nil)
    }

    @Test func cloudCheckRejectsStaleResponseAndLimitsListAndChatSeparately() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withCloudSettings(endpoint: "https://gateway.example", model: "original", apiKey: "saved"))
        let controller = SettingsCategoryViewController(category: .cloud, model: SettingsModel(store: store))
        controller.checkTransport = IOSBoundedURLSessionTransport(protocolClasses: [CloudCheckProtocol.self])
        controller.loadViewIfNeeded()
        let views = allSubviews(of: controller.view)
        let address = try #require(views.first { $0.accessibilityIdentifier == "cloudEndpoint" } as? UITextField)
        let key = try #require(views.first { $0.accessibilityIdentifier == "cloudAPIKey" } as? UITextField)
        let list = try #require(views.first { $0.accessibilityIdentifier == "cloud.models" } as? UIButton)
        let status = try #require(views.first { $0.accessibilityIdentifier == "cloud.checkStatus" } as? UILabel)
        key.text = "draft"
        address.text = "https://gateway.example/large-choices/v1"
        list.sendActions(for: .touchUpInside)
        await controller.checkTask?.value
        #expect(views.compactMap { ($0 as? UIButton)?.menu }.contains { $0.children.count == 500 })
        address.text = "https://gateway.example/oversize-choices/v1"
        let test = try #require(views.first { $0.accessibilityIdentifier == "cloud.test" } as? UIButton)
        for button in [list, test] {
            button.sendActions(for: .touchUpInside)
            await controller.checkTask?.value
            #expect(status.text?.contains("响应过长") == true)
        }
        address.text = "https://gateway.example/held-choices/v1"
        list.sendActions(for: .touchUpInside)
        let task = try #require(controller.checkTask)
        let sent = try await CloudCheckProtocol.waitForRequest("/held-choices/v1/models")
        try store.save(IOSConfiguration().withCloudSettings(endpoint: "https://gateway.example", model: "other", apiKey: "saved"))
        sent.respond()
        await task.value
        #expect(status.text?.contains("设置已变化") == true)
        #expect(controller.checkTask == nil)
    }

    @Test func settingsOpenedBeforeKeyboardPreservesLaterNativeUserWordsWhenClearing() throws {
        let files = FileManager.default
        let learning = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: learning) }
        let dictionary = try #require(Bundle(for: SettingsStatisticsHost.self).url(
            forResource: "sample", withExtension: "lx", subdirectory: "ffi-fixtures"))
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: learning),
                                   statisticsHostFactory: { (configuration: IOSConfiguration) throws(IOSHostError) -> any IOSRustStatisticsHost in
            let hostConfiguration = try IOSRustHostConfiguration(
                dictionaryPath: dictionary.path, learningDirectoryPath: learning.path,
                configuration: configuration)
            let host = try RustFFIEngine(configuration: hostConfiguration)
            guard host.learningAvailable else {
                let detail = host.learningDiagnostic ?? "学习存储不可用"
                host.destroy()
                throw .invalidConfiguration(detail)
            }
            return host
        })
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionary.path, learningDirectoryPath: learning.path)
        let keyboard = try RustFFIEngine(configuration: configuration)
        defer { keyboard.destroy() }
        for byte in "haode".utf8 { _ = try keyboard.process(.char(byte, nowMs: 1)) }
        var first = try #require(try keyboard.maintain(nowMs: 2))
        // This test deliberately selects a partial word; it need not rank on page one.
        while !first.candidates.contains(where: { $0.text == "豪" }) && first.hasMore {
            let next = try #require(try keyboard.process(.movePage(delta: 1, nowMs: 2)))
            guard next.windowStart > first.windowStart else { break }
            first = next
        }
        let firstChoice = try #require(first.candidates.first { $0.text == "豪" })
        _ = try keyboard.process(.select(index: firstChoice.identity.absoluteIndex, nowMs: 3), selectionIntent: .explicit)
        let second = try #require(try keyboard.maintain(nowMs: 4))
        let secondChoice = try #require(second.candidates.first { $0.text == "的" })
        _ = try keyboard.process(.select(index: secondChoice.identity.absoluteIndex, nowMs: 5), selectionIntent: .explicit)
        #expect(try keyboard.learningStatistics().counts > 0)
        let beforeClear = try files.contentsOfDirectory(atPath: learning.path)
        model.clearLearning()
        #expect(model.learningDiagnostic.contains("清除失败"))
        #expect(try files.contentsOfDirectory(atPath: learning.path) == beforeClear)
        try keyboard.persist()
        keyboard.destroy()
        func expressions() throws -> String {
            let manifest = try String(contentsOf: learning.appendingPathComponent("learning-current"), encoding: .utf8)
            let generation = try #require(manifest.split(separator: "\n").first { $0.hasPrefix("generation=") }
                .flatMap { UInt64($0.dropFirst("generation=".count)) })
            return try String(contentsOf: learning.appendingPathComponent("learning-generation-\(generation)/expressions-v1.tsv"), encoding: .utf8)
        }
        #expect(try expressions().contains("hao de\t豪的\t"))
        model.refreshStatistics()
        #expect((model.learningStatisticsSnapshot?.counts ?? 0) > 0)
        model.clearLearning()
        #expect(model.learningDiagnostic.contains("已清除"))
        let reopened = try RustFFIEngine(configuration: configuration)
        defer { reopened.destroy() }
        #expect(try reopened.learningStatistics().counts == 0)
        #expect(try reopened.learningStatistics().ngrams == 0)
        #expect(try expressions().contains("hao de\t豪的\t"))
        var frame: IOSFrame?
        for byte in "haode".utf8 { frame = try reopened.process(.char(byte, nowMs: 6)) }
        #expect(frame?.candidates.contains { $0.text == "豪的" } == true)
    }

    @Test func legacyWordsPersistedAfterSettingsCreationSurviveClearAndReopen() throws {
        let files = FileManager.default
        let learning = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: learning) }
        let dictionary = try #require(Bundle(for: SettingsStatisticsHost.self).url(
            forResource: "sample", withExtension: "lx", subdirectory: "ffi-fixtures"))
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: learning),
                                   statisticsHostFactory: { (configuration: IOSConfiguration) throws(IOSHostError) -> any IOSRustStatisticsHost in
            let hostConfiguration = try IOSRustHostConfiguration(
                dictionaryPath: dictionary.path, learningDirectoryPath: learning.path,
                configuration: configuration)
            let host = try RustFFIEngine(configuration: hostConfiguration)
            guard host.learningAvailable else {
                let detail = host.learningDiagnostic ?? "学习存储不可用"
                host.destroy()
                throw .invalidConfiguration(detail)
            }
            return host
        })
        let words = learning.appendingPathComponent("words.tsv")
        try Data("# learning v1 tick=1\nhao de\t豪的\t1\n".utf8).write(to: words)
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionary.path, learningDirectoryPath: learning.path)
        let keyboard = try RustFFIEngine(configuration: configuration)
        try keyboard.persist()
        keyboard.destroy()
        #expect(try String(contentsOf: words, encoding: .utf8).contains("hao de\t豪的\t1"))
        model.clearLearning()
        #expect(model.learningDiagnostic.contains("已清除"))
        let reopened = try RustFFIEngine(configuration: configuration)
        defer { reopened.destroy() }
        #expect(try String(contentsOf: words, encoding: .utf8).contains("hao de\t豪的\t"))
        #expect(try reopened.learningStatistics().counts == 0)
        #expect(try reopened.learningStatistics().ngrams == 0)
    }

    @Test func statisticsOperationsCreateAndDestroyFreshHostsWithoutPersistingReads() {
        var hosts: [SettingsStatisticsHost] = []
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil),
                                   statisticsHostFactory: { _ in
            let host = SettingsStatisticsHost()
            hosts.append(host)
            return host
        })
        model.refreshStatistics()
        model.refreshDictionary()
        #expect(hosts.count == 2)
        #expect(hosts.allSatisfy { $0.destroyCalls == 1 && $0.persistCalls == 0 })
        model.clearLearning()
        #expect(hosts.count == 3)
        #expect(hosts[2].destroyCalls == 1 && hosts[2].persistCalls == 1)
    }

    @Test func containingAppHasStandardLaunchAndIPadOrientationMetadata() throws {
        #expect(Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any] != nil)
        // Bundle key lookup specializes for the running iPhone; inspect the actual built iPad metadata.
        let data = try Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Info.plist"))
        let info = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let orientations = try #require(info["UISupportedInterfaceOrientations~ipad"] as? [String])
        #expect(Set(orientations) == Set(["UIInterfaceOrientationPortrait", "UIInterfaceOrientationPortraitUpsideDown",
                                        "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]))
    }

    @Test func settingsRendersResourceDiagnosticsAndExposesConfigExportControl() throws {
        let diagnostics = IOSResourceDiagnostics(
            dictionaryPath: "/bundle/Dictionaries/base.lx", domainPath: nil,
            learningDirectoryPath: nil, learningStorageAvailable: false, dictionarySource: .bundled
        )
        let model = SettingsModel(
            store: AppGroupStore(sharedDirectoryURL: nil), resourceDiagnostics: diagnostics
        )
        let controller = SettingsViewController(model: model)
        controller.loadViewIfNeeded()
        #expect(controller.exportButton.accessibilityIdentifier == "settings.exportConfig")
        #expect(controller.statusLabel.text?.contains("内置") == true)
        #expect(controller.statusLabel.text?.contains("基础词库") == true)
        #expect(controller.statusLabel.text?.contains("领域词库未提供") == true)
        #expect(controller.statusLabel.text?.contains("学习存储不可用") == true)
        #expect(controller.statusLabel.text?.contains("CEFR 数据未提供") == true)
        #expect(controller.statusLabel.text?.contains("/bundle/Dictionaries") == false)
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
        #expect(json["inputMethod"] as? String == "shuangpin")
        #expect(json["keyboardLayout"] as? String == "qwerty26")
        #expect(json["schemaVersion"] as? Int == IOSConfiguration.currentSchemaVersion)
        #expect(json["scheme"] == nil)
        #expect((json["futureSetting"] as? [String: Bool])?["keep"] == true)
        #expect(controller.statusLabel.text == model.diagnostic)
        #expect(model.diagnostic.hasPrefix("已保存\n"))
        #expect(try files.contentsOfDirectory(atPath: directory.path).sorted() == [".lingxi-config.lock", "config.json"])
        // A fresh controller must observe disk, not the first model's mutable state.
        let reopened = SettingsViewController(model: SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory)))
        reopened.loadViewIfNeeded()
        #expect(reopened.schemeControl.selectedSegmentIndex == 1)
    }

    @Test func configExportUsesDataAndReportsStorageFailure() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        #expect(model.exportedConfigurationData() != nil)
        #expect(model.advancedDiagnostic.contains("分享面板"))

        let offline = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        #expect(offline.exportedConfigurationData() == nil)
        #expect(offline.advancedDiagnostic.contains("导出失败"))
    }

    @Test func clearLearningReportsSuccessAndPreservesTheAbiPromise() {
        let host = SettingsStatisticsHost()
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil),
                                   statisticsHostFactory: { _ in host })
        model.clearLearning()
        #expect(model.learningDiagnostic == "已清除学习统计；用户词条已保留")


        host.clearError = .ffi(IOSFrameError(stage: 4, code: 9, recoverable: false,
                                             userVisible: true, detail: "learner"))
        model.clearLearning()
        #expect(model.learningDiagnostic.contains("清除失败"))
        #expect(!model.learningDiagnostic.contains("已清除"))

        host.clearError = nil
        host.persistError = .ffi(IOSFrameError(stage: 7, code: 9, recoverable: false,
                                               userVisible: true, detail: "persist"))
        model.clearLearning()
        #expect(model.learningDiagnostic.contains("清除失败"))
        #expect(!model.learningDiagnostic.contains("已清除"))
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

    @Test func task7RegistryMatchesMacOSOrderAndEveryStableIDHasDisposition() {
        #expect(SettingsCategory.allCases.map(\.rawValue) == [
            "general", "candidateWindow", "chineseInput", "fuzzy", "cloud", "voice",
            "dictionary", "statistics", "advanced", "about"
        ])
        #expect(SettingsCategoryRegistry.allItemIDs.count == 80)
        #expect(Set(SettingsCategoryRegistry.allItemIDs).count == 80)
        #expect(SettingsCategory.dictionary.itemIDs.contains("auxiliaryDictionary"))
        #expect(SettingsItemDispositionRegistry.descriptor(for: "auxiliaryDictionary") != nil)
        #expect(SettingsCategory.chineseInput.itemIDs.contains("auxiliarySettings"))
        #expect(SettingsItemDispositionRegistry.descriptor(for: "auxiliarySettings") != nil)
        #expect(SettingsCategoryRegistry.allItemIDs.allSatisfy {
            SettingsItemDispositionRegistry.disposition(for: $0) != nil
        })
        #expect(SettingsCategoryRegistry.categories.allSatisfy { category in
            category.itemIDs.allSatisfy { SettingsItemDispositionRegistry.disposition(for: $0) != nil }
        })
    }

    @Test func typingShortcutsAreIndependentlyPersistedThroughTheirSwitches() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let controller = SettingsCategoryViewController(category: .chineseInput, model: SettingsModel(store: store))
        controller.loadViewIfNeeded()
        for id in ["doubleSpacePeriod", "autoCapitalization"] {
            let control = try #require(allSubviews(of: controller.view).compactMap { $0 as? UISwitch }
                .first { $0.accessibilityIdentifier == id })
            #expect(control.isOn)
            control.isOn = false
            control.sendActions(for: .valueChanged)
            let saved = SettingsModel(store: store).configuration
            #expect(!saved.doubleSpacePeriod)
            #expect(saved.autoCapitalization == (id == "doubleSpacePeriod"))
        }
    }

    @Test func chineseInputLayoutSelectorIsRegisteredAndPersistsAcrossReload() throws {
        let items = SettingsCategory.chineseInput.itemIDs
        let inputMethodIndex = try #require(items.firstIndex(of: "inputMethod"))
        let layoutIndex = try #require(items.firstIndex(of: "keyboardLayout"))
        let shuangpinIndex = try #require(items.firstIndex(of: "shuangpinScheme"))
        #expect(inputMethodIndex < layoutIndex)
        #expect(layoutIndex < shuangpinIndex)
        #expect(SettingsItemDispositionRegistry.descriptor(for: "keyboardLayout")?.title == "键盘布局")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let model = SettingsModel(store: store)
        let controller = SettingsCategoryViewController(category: .chineseInput, model: model)
        controller.loadViewIfNeeded()
        let layout = try #require(allSubviews(of: controller.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "keyboardLayout" })
        #expect(layout.accessibilityLabel == "键盘布局")
        #expect(layout.numberOfSegments == 2)
        #expect(layout.titleForSegment(at: 0) == "26 键")
        #expect(layout.titleForSegment(at: 1) == "九宫格")
        #expect(layout.selectedSegmentIndex == 0)

        layout.selectedSegmentIndex = 1
        layout.sendActions(for: .valueChanged)
        #expect(model.configuration.keyboardLayout == .nineKey)
        #expect(model.configuration.inputScheme == .nineKey)
        #expect(try store.load().keyboardLayout == .nineKey)

        let inputMethod = try #require(allSubviews(of: controller.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "inputMethod" })
        inputMethod.selectedSegmentIndex = 1
        inputMethod.sendActions(for: .valueChanged)
        let row = allSubviews(of: controller.view).first { $0.accessibilityIdentifier == "settings.item.keyboardLayout" }
        #expect(row?.isHidden == true)
        #expect(model.configuration.inputScheme == .xiaohe)
        inputMethod.selectedSegmentIndex = 0
        inputMethod.sendActions(for: .valueChanged)
        let restored = try #require(allSubviews(of: controller.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "keyboardLayout" })
        let restoredRow = allSubviews(of: controller.view).first { $0.accessibilityIdentifier == "settings.item.keyboardLayout" }
        #expect(restoredRow?.isHidden == false)
        #expect(restored.selectedSegmentIndex == 1)
    }

    @Test func failedLayoutSaveRestoresTheStoredSegment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = IOSConfiguration().withKeyboardLayout(.nineKey)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(configuration)
        let owner = SettingsRuntimeOwner(configuration: configuration)
        owner.shouldSave = false
        let model = SettingsModel(store: store, runtimeOwner: owner)
        let controller = SettingsCategoryViewController(category: .chineseInput, model: model)
        controller.loadViewIfNeeded()
        let layout = allSubviews(of: controller.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "keyboardLayout" }
        #expect(layout?.selectedSegmentIndex == 1)
        layout?.selectedSegmentIndex = 0
        layout?.sendActions(for: .valueChanged)
        let restored = allSubviews(of: controller.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "keyboardLayout" }
        #expect(restored?.selectedSegmentIndex == 1)
        #expect(model.configuration.keyboardLayout == .nineKey)
        #expect(!model.diagnostic.contains("已保存"))
    }

    @Test func task7RootKeepsHooksVisibleAndNavigatesAllCategories() {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let controller = SettingsViewController(model: model)
        controller.loadViewIfNeeded()
        #expect(controller.schemeControl.numberOfSegments == IOSInputMethodFamily.allCases.count)
        #expect(controller.schemeControl.superview != nil)
        #expect(controller.statusLabel.superview != nil)
        #expect(controller.exportButton.superview != nil)
        #expect(controller.categoryButtons.count == SettingsCategory.allCases.count)
        #expect(controller.categoryButtons.allSatisfy { $0.accessibilityIdentifier?.hasPrefix("settings.category.") == true })
    }

    @Test func task7ImmutableSettingsSaveAndNextActivationPreserveUnknownKeys() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        try Data("{\"schemaVersion\":2,\"inputScheme\":\"quanpin\",\"futureSetting\":{\"keep\":true}}".utf8)
            .write(to: url)
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        #expect(model.updatePageSize(7))
        #expect(model.selectScheme(.xiaohe))
        #expect(model.updateFuzzy(.zZH, enabled: true))
        #expect(model.configuration.pageSize == 7)
        let reopened = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        #expect(reopened.configuration.pageSize == 7)
        #expect(reopened.configuration.scheme == .xiaohe)
        #expect(reopened.configuration.isFuzzyEnabled(.zZH))
        #expect(reopened.configuration.behaviorRevision > 0)
        #expect(files.fileExists(atPath: url.path))
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect((json["futureSetting"] as? [String: Bool])?["keep"] == true)
    }

    @Test func task7CloudConsentRequiresExplicitGrantAndExactScope() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        #expect(model.updateAI(masterEnabled: true, l2Enabled: true, provider: .cloud, responseSpeed: .balanced,
                               replacementSlots: 1))
        #expect(model.configuration.l2Consent == nil)
        #expect(model.grantL2Consent())
        #expect(model.configuration.l2Consent?.fieldScope == IOSL2Consent.requiredFieldScope)
        #expect(model.revokeL2Consent())
        #expect(model.configuration.l2Consent == nil)
    }

    @Test func task7CategoryViewUsesDynamicTypeAndExplicitPlatformRows() {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let controller = SettingsCategoryViewController(category: .voice, model: model)
        controller.loadViewIfNeeded()
        #expect(controller.view.accessibilityIdentifier == "settings.category.voice")
        #expect(controller.itemIDs == SettingsCategory.voice.itemIDs)
        #expect(controller.unavailableItemIDs.contains("voiceHotkey"))
        #expect(!controller.unavailableItemIDs.contains("voiceSystemSettings"))
        #expect(controller.view.subviews.contains { $0 is UIScrollView })
    }

    @Test(arguments: [false, true])
    func systemSettingsRecoveryWorksWithoutVoiceHostAndReportsOnlyOpenResult(_ opened: Bool) throws {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        var voiceEntries = 0
        let controller = SettingsCategoryViewController(category: .voice, model: model,
                                                        onVoiceEntry: { voiceEntries += 1 })
        var urls: [URL] = []
        var completion: (@MainActor (Bool) -> Void)?
        controller.settingsURLOpener = { url, options, result in
            urls.append(url)
            #expect(options.isEmpty)
            completion = result
        }
        controller.loadViewIfNeeded()
        let button = allSubviews(of: controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "voiceSystemSettings" }
        #expect(button?.isEnabled == true)
        #expect(SettingsItemDispositionRegistry.disposition(for: "voiceSystemSettings")?.isInteractive == true)
        button?.sendActions(for: .touchUpInside)
        #expect(urls.map(\.absoluteString) == [UIApplication.openSettingsURLString])
        #expect(voiceEntries == 0)
        let complete = try #require(completion)
        complete(opened)
        let status = try #require(allSubviews(of: controller.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "settings.category.status" }?.text)
        #expect(status.contains(opened ? "已打开系统设置" : "无法打开系统设置"))
        #expect(!status.contains("已授权"))
        #expect(!status.contains("已允许"))
    }

    @Test func task7EveryCategoryPageRendersEveryStableItemRow() {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        for category in SettingsCategory.allCases {
            let controller = SettingsCategoryViewController(category: category, model: model)
            controller.loadViewIfNeeded()
            let identifiers = allSubviews(of: controller.view).compactMap(\.accessibilityIdentifier)
            #expect(category.itemIDs.allSatisfy { identifiers.contains("settings.item.\($0)") })
        }
    }

    @Test func task7FuzzyMaskPersistsEveryRuleAndOwnerBindingUsesRuntimeOwner() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        for rule in IOSFuzzyRule.allCases { #expect(model.updateFuzzy(rule, enabled: true)) }
        let expectedMask = IOSFuzzyRule.allCases.reduce(0) { $0 | $1.maskBit }
        #expect(model.configuration.fuzzyMask == expectedMask)
        let reopened = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        #expect(reopened.configuration.fuzzyMask == expectedMask)

        let owner = SettingsRuntimeOwner()
        let ownerModel = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), runtimeOwner: owner)
        #expect(ownerModel.updatePageSize(7))
        #expect(owner.saveCount == 1)
        owner.shouldSave = false
        #expect(!ownerModel.updatePageSize(5))
        #expect(ownerModel.configuration.pageSize == 7)
        #expect(ownerModel.diagnostic.contains("owner rejected"))
    }

    @Test func task7CloudSaveFailureKeepsAdmissionAndConfigurationClosed() {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let original = model.configuration
        #expect(!model.updateCloudSettings(endpoint: "https://api.deepseek.com/v1/chat/completions",
                                            model: "deepseek-chat", apiKey: "not-saved"))
        #expect(model.configuration == original)
        #expect(model.diagnostic.contains("未保存"))
        #expect(model.configuration.l2Consent == nil)
    }

    @Test func task7CloudSaveTruthfullyReportsNextActivationSemantics() {
        let owner = SettingsRuntimeOwner()
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), runtimeOwner: owner)
        #expect(model.updateCloudSettings(endpoint: "https://api.deepseek.com/v1/chat/completions",
                                          model: "deepseek-chat", apiKey: "not-saved"))
        #expect(model.diagnostic.hasPrefix("云端设置已保存\n"))
        #expect(!model.diagnostic.contains("下次启用"))
        #expect(!model.diagnostic.contains("已有准入已关闭"))
    }

    @Test func clearLearningButtonWaitsForConfirmationAndCancelDoesNotTouchOwner() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        let host = SettingsStatisticsHost()
        var configurations: [IOSConfiguration] = []
        let model = SettingsModel(store: store, statisticsHostFactory: { configuration in
            configurations.append(configuration)
            return host
        })
        let controller = SettingsCategoryViewController(category: .general, model: model)
        var message = ""
        var decide: ((Bool) -> Void)?
        controller.clearLearningConfirmationPresenter = { text, completion in
            message = text
            decide = completion
        }
        controller.loadViewIfNeeded()
        let clear = try #require(allSubviews(of: controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "learningStatisticsClear" })
        clear.sendActions(for: .touchUpInside)
        #expect(message.contains("统计"))
        #expect(message.contains("上下文"))
        #expect(message.contains("保留用户词条"))
        #expect(configurations.isEmpty)
        #expect(host.clearCalls == 0 && host.persistCalls == 0)
        #expect(!model.learningDiagnostic.contains("已清除"))
        let cancel = try #require(decide)
        cancel(false)
        #expect(configurations.isEmpty)
        #expect(host.clearCalls == 0 && host.persistCalls == 0)
        #expect(!model.learningDiagnostic.contains("已清除"))

        clear.sendActions(for: .touchUpInside)
        _ = try store.mutate { $0.withPrivacyMode(true) }
        let confirm = try #require(decide)
        confirm(true)
        #expect(configurations.count == 1)
        #expect(configurations.first?.privacyMode == true)
        #expect(host.clearCalls == 1 && host.persistCalls == 1 && host.destroyCalls == 1)
        #expect(host.statisticsCalls == 1 && host.learningCalls == 1 && host.dictionaryInfoCalls == 1)
        #expect(model.statisticsSnapshot?.usage.total.commits == 4)
        #expect(model.learningDiagnostic.contains("用户词条已保留"))
        #expect(allSubviews(of: controller.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "settings.category.status" }?.text == model.diagnostic)
        #expect(model.learningDiagnostic.contains("已清除"))
    }

    @Test(arguments: ["clear", "persist", "read", "configuration"])
    func clearLearningButtonConfirmationPreservesFailureDiagnostics(_ failure: String) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        let host = SettingsStatisticsHost()
        let error = IOSHostError.invalidConfiguration("controlled \(failure) failure")
        if failure == "clear" { host.clearError = error }
        if failure == "persist" { host.persistError = error }
        if failure == "read" { host.readError = error }
        var factoryCalls = 0
        let model = SettingsModel(store: store, statisticsHostFactory: { _ in
            factoryCalls += 1
            return host
        })
        let controller = SettingsCategoryViewController(category: .general, model: model)
        var decide: ((Bool) -> Void)?
        controller.clearLearningConfirmationPresenter = { _, completion in decide = completion }
        controller.loadViewIfNeeded()
        let clear = try #require(allSubviews(of: controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "learningStatisticsClear" })
        clear.sendActions(for: .touchUpInside)
        #expect(host.clearCalls == 0 && host.persistCalls == 0 && factoryCalls == 0)
        if failure == "configuration" {
            try Data("{not-json".utf8).write(to: directory.appendingPathComponent("config.json"))
        }
        let confirm = try #require(decide)
        confirm(true)
        #expect(factoryCalls == (failure == "configuration" ? 0 : 1))
        #expect(host.clearCalls == (failure == "configuration" ? 0 : 1))
        #expect(host.persistCalls == (["clear", "configuration"].contains(failure) ? 0 : 1))
        #expect(host.destroyCalls == (failure == "configuration" ? 0 : 1))
        #expect(model.statisticsSnapshot == nil)
        #expect(model.learningStatisticsSnapshot == nil)
        #expect(model.learningDiagnostic.contains("清除失败"))
        #expect(!model.learningDiagnostic.contains("已清除"))
        #expect(allSubviews(of: controller.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "settings.category.status" }?.text == model.diagnostic)
    }

    @Test func task7DirectClearRefreshesTheActualStatisticsOwner() {
        let host = SettingsStatisticsHost()
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil),
                                   statisticsHostFactory: { _ in host })
        model.clearLearning()
        #expect(host.clearCalls == 1)
        #expect(host.persistCalls == 1)
        #expect(host.setDayCalls == 1)
        #expect(host.statisticsCalls == 1)
        #expect(host.learningCalls == 1)
        #expect(host.dictionaryInfoCalls == 1)
        #expect(model.statisticsSnapshot?.usage.total.commits == 4)
        #expect(model.statisticsSnapshot != nil)
        #expect(model.learningStatisticsSnapshot != nil)
        #expect(model.dictionaryInfoSnapshot?.path == "/rust/base.lx")
    }

    @Test func task7SuccessfulCategoryActionsUpdateOwnerAndRefreshControls() {
        let owner = SettingsRuntimeOwner()
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), runtimeOwner: owner)
        let general = SettingsCategoryViewController(category: .general, model: model)
        general.loadViewIfNeeded()
        let privacy = allSubviews(of: general.view).compactMap { $0 as? UISwitch }
            .first { $0.accessibilityIdentifier == "privacyMode" }
        privacy?.isOn = true
        privacy?.sendActions(for: .valueChanged)
        #expect(owner.configuration.privacyMode)
        #expect(allSubviews(of: general.view).compactMap { $0 as? UISwitch }
            .first { $0.accessibilityIdentifier == "privacyMode" }?.isOn == true)

        let pageSize = allSubviews(of: general.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "pageSize" }
        pageSize?.selectedSegmentIndex = 3
        pageSize?.sendActions(for: .valueChanged)
        #expect(owner.configuration.pageSize == 8)
        #expect(allSubviews(of: general.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "pageSize" }?.selectedSegmentIndex == 3)

        let cloud = SettingsCategoryViewController(category: .cloud, model: model)
        cloud.loadViewIfNeeded()
        let endpoint = allSubviews(of: cloud.view).compactMap { $0 as? UITextField }
            .first { $0.accessibilityIdentifier == "cloudEndpoint" }
        endpoint?.text = "https://api.deepseek.com/v1/chat/completions"
        endpoint?.sendActions(for: .editingDidEnd)
        #expect(owner.configuration.cloudEndpoint == "https://api.deepseek.com/v1/chat/completions")
    }

    @Test func task7FailedCategorySaveReconcilesEveryControlType() {
        let owner = SettingsRuntimeOwner()
        owner.shouldSave = false
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), runtimeOwner: owner)
        let general = SettingsCategoryViewController(category: .general, model: model)
        general.loadViewIfNeeded()
        let pageSize = allSubviews(of: general.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "pageSize" }
        pageSize?.selectedSegmentIndex = 3
        pageSize?.sendActions(for: .valueChanged)
        #expect(allSubviews(of: general.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "pageSize" }?.selectedSegmentIndex == model.configuration.pageSize - 5)

        let chinese = SettingsCategoryViewController(category: .chineseInput, model: model)
        chinese.loadViewIfNeeded()
        let inputMethod = allSubviews(of: chinese.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "inputMethod" }
        inputMethod?.selectedSegmentIndex = 1
        inputMethod?.sendActions(for: .valueChanged)
        let refreshedInputMethod = allSubviews(of: chinese.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "inputMethod" }
        #expect(refreshedInputMethod?.selectedSegmentIndex == 0)

        let cloud = SettingsCategoryViewController(category: .cloud, model: model)
        cloud.loadViewIfNeeded()
        let endpoint = allSubviews(of: cloud.view).compactMap { $0 as? UITextField }
            .first { $0.accessibilityIdentifier == "cloudEndpoint" }
        let originalEndpoint = model.configuration.cloudEndpoint
        endpoint?.text = "https://changed.invalid"
        endpoint?.sendActions(for: .editingDidEnd)
        #expect(allSubviews(of: cloud.view).compactMap { $0 as? UITextField }
            .first { $0.accessibilityIdentifier == "cloudEndpoint" }?.text == originalEndpoint)
    }

    @Test func task7FailedCategorySaveReconcilesControlFromOwnerConfiguration() {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let controller = SettingsCategoryViewController(category: .general, model: model)
        controller.loadViewIfNeeded()
        let privacy = allSubviews(of: controller.view).compactMap { $0 as? UISwitch }
            .first { $0.accessibilityIdentifier == "privacyMode" }
        #expect(privacy != nil)
        privacy?.isOn = true
        privacy?.sendActions(for: .valueChanged)
        let reconciled = allSubviews(of: controller.view).compactMap { $0 as? UISwitch }
            .first { $0.accessibilityIdentifier == "privacyMode" }
        #expect(reconciled?.isOn == false)
        #expect(model.configuration.privacyMode == false)
    }

    @Test func task7ClearReadFailureDropsStatisticsAndDictionarySnapshots() {
        let host = SettingsStatisticsHost()
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), statisticsHostFactory: { _ in host })
        model.refreshStatistics()
        #expect(model.statisticsSnapshot != nil)
        #expect(model.dictionaryInfoSnapshot?.path == "/rust/base.lx")
        host.readError = .ffi(IOSFrameError(stage: 8, code: 2, recoverable: false, userVisible: true, detail: "read"))
        model.clearLearning()
        #expect(model.statisticsSnapshot == nil)
        #expect(model.learningStatisticsSnapshot == nil)
        #expect(model.dictionaryInfoSnapshot == nil)
        #expect(model.learningDiagnostic.contains("清除失败"))
    }

    @Test func settingsOperationDoesNotUseStaleConfigurationWhenCurrentConfigCannotBeRead() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        var factoryCalls = 0
        let model = SettingsModel(store: store, statisticsHostFactory: { _ in
            factoryCalls += 1
            return SettingsStatisticsHost()
        })
        try Data("{not-json".utf8).write(to: directory.appendingPathComponent("config.json"))

        model.clearLearning()

        #expect(factoryCalls == 0)
        #expect(model.learningDiagnostic.contains("清除失败"))
        #expect(!model.learningDiagnostic.contains("已清除"))
    }

    @Test func dictionaryPageShowsResourceAvailabilityWithoutRuntimeInternals() {

        let host = SettingsStatisticsHost()
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), statisticsHostFactory: { _ in host })
        let controller = SettingsCategoryViewController(category: .dictionary, model: model)
        controller.loadViewIfNeeded()
        let labels = allSubviews(of: controller.view).compactMap { ($0 as? UILabel)?.text }
        #expect(labels.contains { $0.contains("基础词库") })
        #expect(labels.contains { $0.contains("Rust path=") } == false)
        #expect(labels.contains { $0.contains("entries=") } == false)
        #expect(labels.contains { $0.contains("/rust/") } == false)
        #expect(host.dictionaryInfoCalls > 0)
        #expect(model.dictionaryDiagnostic == "词库状态已更新")
    }

    @Test func task7AboutNoticeActionReflectsPackagedResourceAvailability() {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let controller = SettingsCategoryViewController(category: .about, model: model)
        controller.loadViewIfNeeded()
        let notice = allSubviews(of: controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "aboutLicense" }
        #expect(notice != nil)
        #expect(notice?.isEnabled == (model.noticeContent != nil))
        #expect(!model.noticeDiagnostic.isEmpty)
        var presentedContent = ""
        var presentedAvailable = false
        controller.noticePresenter = { content, available in
            presentedContent = content
            presentedAvailable = available
        }
        if model.noticeContent != nil {
            notice?.sendActions(for: .touchUpInside)
            #expect(presentedAvailable)
            #expect(presentedContent == model.noticeContent)
        } else {
            #expect(allSubviews(of: controller.view).compactMap { ($0 as? UILabel)?.text }
                .contains { $0.contains(model.noticeDiagnostic) })
        }
    }

    @Test func task7MalformedExportWithCloudKeyFailsClosed() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        try Data("{ malformed, \\\"cloudApiKey\\\": \\\"plain-key\\\"".utf8)
            .write(to: directory.appendingPathComponent("config.json"))
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        #expect(model.exportedConfigurationData() == nil)
        #expect(!model.exportRequiresConfirmation)
        #expect(model.advancedDiagnostic.contains("格式无效"))
    }

    @MainActor @Test(arguments: ["base", "lingxi_dictionary"], ["duplicate", "distinct", "selectionFailure"])
    func dictionaryUpdateOwnerMigratesLegacyBundle(_ baseName: String, _ scenario: String) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let shared = root.appendingPathComponent("shared")
        let app = root.appendingPathComponent("Fixture.app")
        let keyboard = app.appendingPathComponent("PlugIns/LingxiKeyboard.appex")
        let dictionaries = keyboard.appendingPathComponent("Dictionaries")
        try files.createDirectory(at: dictionaries, withIntermediateDirectories: true)
        for (bundle, type) in [(app, "APPL"), (keyboard, "XPC!")] {
            let plist = try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": "test.migration.\(bundle.pathExtension)", "CFBundlePackageType": type
            ], format: .xml, options: 0)
            try plist.write(to: bundle.appendingPathComponent("Info.plist"))
        }
        let fixtures = Bundle(for: SettingsStatisticsHost.self)
        let sample = try #require(fixtures.url(forResource: "sample", withExtension: "lx", subdirectory: "ffi-fixtures"))
        let domainFixture = try #require(fixtures.url(forResource: "zun", withExtension: "lx", subdirectory: "ffi-fixtures"))
        let base = dictionaries.appendingPathComponent("\(baseName).lx")
        let domain = dictionaries.appendingPathComponent("domain.lx")
        try files.copyItem(at: sample, to: base)
        try files.copyItem(at: domainFixture, to: domain)
        let appBundle = try #require(Bundle(url: app))
        _ = IOSDictionaryUpdateCoordinator(configurationDirectory: shared, appBundle: appBundle)
        for url in [base, domain] {
            #expect(files.fileExists(atPath: url.path))
            try files.removeItem(at: url)
        }
        let resources = try IOSResourcePaths.forSettingsApp(appBundle: appBundle, sharedDirectoryURL: shared)
        let distribution = try #require(resources.distribution)
        #expect(distribution.supportsVersionedABI)
        #expect(distribution.base.url.lastPathComponent.hasPrefix("legacy-base-"))
        #expect(distribution.extensions.count == 1)
        #expect(distribution.extensions.first?.url.lastPathComponent.hasPrefix("legacy-extension-") == true)
        let engine = try RustFFIEngine(configuration: IOSRustHostConfiguration(resources: resources, configuration: IOSConfiguration()))
        defer { engine.destroy() }
        #expect(try engine.dictionaryInfo().entryCount > 0)
        var frame = try engine.process(.reset(nowMs: 1))
        for byte in "zun".utf8 { frame = try engine.process(.char(byte, nowMs: 2)) }
        #expect(frame.candidates.contains { $0.text == "尊" })

        let installation = DictionaryInstallation(root: shared.appendingPathComponent("dict"))
        let firstDomain = try #require(try installation.importedResources().first { $0.kind == "extension" })
        var selection = try installation.selection()
        #expect(selection.enabledExtensionIDs == [firstDomain.id])
        selection.enabledExtensionIDs.remove(firstDomain.id)
        try installation.setSelection(selection)

        // A later app bundle may repeat the disabled domain or supply a new one.
        let secondApp = root.appendingPathComponent("UpdatedFixture.app")
        let secondDictionaries = secondApp.appendingPathComponent("Dictionaries")
        try files.createDirectory(at: secondDictionaries, withIntermediateDirectories: true)
        try files.copyItem(at: app.appendingPathComponent("Info.plist"), to: secondApp.appendingPathComponent("Info.plist"))
        let secondFixture = try #require(fixtures.url(forResource: scenario == "duplicate" ? "zun" : "zang",
            withExtension: "lx", subdirectory: "ffi-fixtures"))
        let secondSource = secondDictionaries.appendingPathComponent("domain.lx")
        try files.copyItem(at: secondFixture, to: secondSource)
        let secondBundle = try #require(Bundle(url: secondApp))
        let marker = shared.appendingPathComponent("dict/legacy-ios-app-Dictionaries-domain-migrated")
        var pendingID: String?
        if scenario == "selectionFailure" {
            let selectionFile = shared.appendingPathComponent("dict/selection.json")
            try files.setAttributes([.immutable: true], ofItemAtPath: selectionFile.path)
            defer { try? files.setAttributes([.immutable: false], ofItemAtPath: selectionFile.path) }
            _ = IOSDictionaryUpdateCoordinator(configurationDirectory: shared, appBundle: secondBundle)
            let registered = try installation.importedResources().filter { $0.kind == "extension" }
            #expect(registered.count == 2)
            pendingID = try #require(registered.first { $0.id != firstDomain.id }).id
            #expect(!files.fileExists(atPath: marker.path))
            #expect(files.fileExists(atPath: secondSource.path))
            try files.setAttributes([.immutable: false], ofItemAtPath: selectionFile.path)
            #expect(try installation.selection().enabledExtensionIDs.isEmpty)
        }
        _ = IOSDictionaryUpdateCoordinator(configurationDirectory: shared, appBundle: secondBundle)

        let domains = try installation.importedResources().filter { $0.kind == "extension" }
        let enabledIDs = try installation.selection().enabledExtensionIDs
        #expect(domains.contains { $0.id == firstDomain.id })
        #expect(files.fileExists(atPath: marker.path))
        if scenario == "duplicate" {
            #expect(domains.count == 1)
            #expect(enabledIDs.isEmpty)
        } else {
            #expect(domains.count == 2)
            let secondDomain = try #require(domains.first { $0.id != firstDomain.id })
            if let pendingID { #expect(secondDomain.id == pendingID) }
            #expect(enabledIDs == [secondDomain.id])
        }
    }

    @Test(arguments: [true, false])
    func statisticsFactoryLoadsEmbeddedLevelsWithoutEnglishCandidates(_ hasEnglish: Bool) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shared = root.appendingPathComponent("shared")
        let app = root.appendingPathComponent("Fixture.app")
        let keyboard = app.appendingPathComponent("PlugIns/LingxiKeyboard.appex")
        let dictionaries = keyboard.appendingPathComponent("Dictionaries")
        try files.createDirectory(at: dictionaries, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: shared.appendingPathComponent("KeyboardLearning"), withIntermediateDirectories: true)
        for (bundle, type) in [(app, "APPL"), (keyboard, "XPC!")] {
            let plist = try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": "test.resources.\(bundle.pathExtension)", "CFBundlePackageType": type
            ], format: .xml, options: 0)
            try plist.write(to: bundle.appendingPathComponent("Info.plist"))
        }
        let sample = try #require(Bundle(for: SettingsStatisticsHost.self).url(
            forResource: "sample", withExtension: "lx", subdirectory: "ffi-fixtures"))
        try files.copyItem(at: sample, to: dictionaries.appendingPathComponent("lingxi_dictionary.lx"))
        try Data("A1\tapp\nB2\talgorithm\n".utf8).write(to: dictionaries.appendingPathComponent("levels-en.tsv"))
        if hasEnglish {
            let english = "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\napp\tApp\t9000\tmeasured\ttest\tenglish\n"
            try Data(english.utf8).write(to: dictionaries.appendingPathComponent("english-words.tsv"))
        }
        let appBundle = try #require(Bundle(url: app))
        // Missing English must not block CEFR even when the candidate preference is on.
        let configuration = IOSConfiguration().withInputPreferences(englishCandidates: !hasEnglish)
        let host = try SettingsSceneDelegate.makeStatisticsHost(
            configuration: configuration, appBundle: appBundle, sharedDirectoryURL: shared)
        defer { host.destroy() }
        let statistics = try host.statistics()
        #expect(statistics.levelsAvailable)
        #expect(statistics.vocabulary.levels.map(\.level) == ["A1", "A2", "B1", "B2", "C1", "C2"])
        #expect(throws: IOSHostError.self) {
            try SettingsSceneDelegate.makeStatisticsHost(
                configuration: configuration, appBundle: appBundle, sharedDirectoryURL: nil)
        }
    }

    @Test func task7PartialNoticeReportsShortSummaryWithoutMissingName() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dictionaries = root.appendingPathComponent("Dictionaries")
        try files.createDirectory(at: dictionaries, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let info: [String: Any] = ["CFBundleIdentifier": "test.notice", "CFBundlePackageType": "BNDL"]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: root.appendingPathComponent("Info.plist"))
        for (name, content) in ["NOTICE-base.txt": "base notice", "NOTICE-emoji.txt": "emoji attribution",
                                "NOTICE-levels-en.txt": "level attribution", "LICENSE-esdb.txt": "English license"] {
            try Data(content.utf8).write(to: dictionaries.appendingPathComponent(name))
        }
        let bundle = try #require(Bundle(url: root))
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), noticeBundle: bundle)
        for text in ["base notice", "emoji attribution", "level attribution", "English license"] {
            #expect(model.noticeContent?.contains(text) == true)
        }
        #expect(model.noticeDiagnostic == "部分许可证信息已就绪")
        #expect(!model.noticeDiagnostic.contains("NOTICE-domain.txt"))
    }

    @Test func unavailableNoticeUsesShortSummaryWithoutMissingFileNames() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let info = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "test.notice.empty", "CFBundlePackageType": "BNDL"
        ], format: .xml, options: 0)
        try info.write(to: root.appendingPathComponent("Info.plist"))
        let bundle = try #require(Bundle(url: root))
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), noticeBundle: bundle)
        #expect(model.noticeContent == nil)
        #expect(model.noticeDiagnostic == "许可证信息暂不可用")
        #expect(!model.noticeDiagnostic.contains("NOTICE-"))
        #expect(!model.noticeDiagnostic.contains(root.path))
    }

    @Test func task7DictionaryDiagnosticRefreshesWithStatisticsOwner() {
        let host = SettingsStatisticsHost()
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), statisticsHostFactory: { _ in host })
        host.readError = .ffi(IOSFrameError(stage: 8, code: 2, recoverable: false, userVisible: true, detail: "read"))
        model.refreshDictionary()
        #expect(model.dictionaryDiagnostic == "词库状态暂不可用")
        #expect(!model.dictionaryDiagnostic.contains("read"))
        host.readError = nil
        model.refreshStatistics()
        #expect(model.dictionaryDiagnostic == "词库状态已更新")
    }

    @Test func task7SuccessfulClearReplacesStaleDictionaryFailureDiagnostic() {
        let host = SettingsStatisticsHost()
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil), statisticsHostFactory: { _ in host })
        host.readError = .ffi(IOSFrameError(stage: 8, code: 2, recoverable: false, userVisible: true, detail: "read"))
        model.refreshDictionary()
        #expect(model.dictionaryDiagnostic == "词库状态暂不可用")
        #expect(!model.dictionaryDiagnostic.contains("读取失败"))
        host.readError = nil
        model.clearLearning()
        #expect(model.dictionaryDiagnostic == "词库状态已更新")
    }

    @Test func task7CloudKeyExportWarningResetsAfterClearingKey() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        let endpoint = "https://api.deepseek.com/v1/chat/completions"
        #expect(model.updateCloudSettings(endpoint: endpoint, model: "deepseek-chat", apiKey: "plain-key"))
        #expect(model.exportedConfigurationData() != nil)
        #expect(model.exportRequiresConfirmation)
        #expect(model.updateCloudSettings(endpoint: endpoint, model: "deepseek-chat", apiKey: nil))
        #expect(!model.exportRequiresConfirmation)
        #expect(!model.advancedDiagnostic.contains("明文"))
        #expect(model.exportedConfigurationData() != nil)
        #expect(!model.exportRequiresConfirmation)
    }

    @Test func task7ExportActionRequiresConfirmationAndOnlySharesAfterConfirm() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        #expect(model.updateCloudSettings(endpoint: "https://api.deepseek.com/v1/chat/completions",
                                          model: "deepseek-chat", apiKey: "plain-key"))
        let controller = SettingsCategoryViewController(category: .advanced, model: model)
        controller.loadViewIfNeeded()
        var confirmationMessage = ""
        var confirm: (() -> Void)?
        var shares = 0
        controller.exportConfirmationPresenter = { message, action in
            confirmationMessage = message
            confirm = action
        }
        controller.sharePresenter = { _ in shares += 1 }
        let export = allSubviews(of: controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "openConfigurationFile" }
        export?.sendActions(for: .touchUpInside)
        #expect(confirmationMessage.contains("cloudApiKey"))
        #expect(shares == 0)
        confirm?()
        #expect(shares == 1)
    }

    @Test func task7ExportWarnsBeforeSharingPlaintextCloudKeyAndLoadsNoticeStatus() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: directory))
        #expect(model.updateCloudSettings(endpoint: "https://api.deepseek.com/v1/chat/completions",
                                          model: "deepseek-chat", apiKey: "plain-key"))
        #expect(model.exportedConfigurationData() != nil)
        #expect(model.exportRequiresConfirmation)
        #expect(model.advancedDiagnostic.contains("明文"))
        #expect(!model.noticeDiagnostic.isEmpty)
    }

    @Test func staleSettingsMutationPreservesExternalPrivacyAndRevokesExternalConsent() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let seed = try IOSConfiguration()
            .withCloudSettings(endpoint: IOSCloudSettings.defaultEndpoint, model: IOSCloudSettings.defaultModel,
                               apiKey: "dummy-not-secret")
            .withAI(masterEnabled: true, l2Enabled: true, provider: .cloud, responseSpeed: .fast, consent: nil)
        try store.save(seed)
        let model = SettingsModel(store: store)
        let external = AppGroupStore(sharedDirectoryURL: directory)
        _ = try external.mutate { current in
            current.withPrivacyMode(true).withL2Consent(IOSL2Consent(
                origin: "https://api.deepseek.com", policyRevision: 1,
                fieldScope: IOSL2Consent.requiredFieldScope, granted: true
            ))
        }

        #expect(model.revokeL2Consent())
        #expect(model.updatePageSize(7))
        let final = try store.load()
        #expect(final.privacyMode)
        #expect(final.pageSize == 7)
        #expect(final.l2Consent == nil)
    }

    @Test(arguments: ["aiEnabled", "l2Enabled", "provider", "cloudResponseSpeed", "correctionTailSlots"])
    func staleAIControlChangesOnlyItsOwnField(_ id: String) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withAI(masterEnabled: true, l2Enabled: true,
            provider: .cloud, responseSpeed: .fast, consent: nil, replacementSlots: 2))
        let model = SettingsModel(store: store)
        let controller = SettingsCategoryViewController(category: .cloud, model: model)
        controller.loadViewIfNeeded()
        let external = try store.mutate { $0.withAI(masterEnabled: false, l2Enabled: false,
            provider: .local, responseSpeed: .balanced, consent: nil, replacementSlots: 1) }

        let control = try #require(allSubviews(of: controller.view).compactMap { $0 as? UIControl }
            .first { $0.accessibilityIdentifier == id })
        if let toggle = control as? UISwitch { toggle.isOn = true }
        if let segmented = control as? UISegmentedControl {
            segmented.selectedSegmentIndex = id == "cloudResponseSpeed" ? 2 : 1
        }
        control.sendActions(for: .valueChanged)

        let final = try store.load()
        #expect(final.aiMasterEnabled == (id == "aiEnabled"))
        #expect(final.l2Enabled == (id == "l2Enabled"))
        #expect(final.provider == (id == "provider" ? .cloud : .local))
        #expect(final.aiResponseSpeed == (id == "cloudResponseSpeed" ? .deep : .balanced))
        #expect(final.l2ReplacementSlots == (id == "correctionTailSlots" ? 2 : 1))
        #expect(final.behaviorRevision > external.behaviorRevision)
    }

    @Test(arguments: ["revision", "scope", "origin", "invalid"])
    func recoveryRequiresCurrentConsentAndRepairableSettings(_ kind: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let endpoint = "https://example.org/v1"
        let grant = IOSL2Consent(origin: kind == "origin" ? "https://old.example" : "https://example.org",
                                 target: endpoint + "/chat/completions", policyRevision: kind == "revision" ? 0 : 1,
                                 fieldScope: kind == "scope" ? "obsolete" : IOSL2Consent.requiredFieldScope, granted: true)
        try store.save(try IOSConfiguration().withCloudSettings(endpoint: endpoint, model: "test", apiKey: "fixture")
            .withAI(masterEnabled: true, l2Enabled: true, provider: .cloud, responseSpeed: .fast, consent: grant))
        let original = try store.load()
        let url = directory.appendingPathComponent("config.json")
        try JSONEncoder().encode(original.withBehaviorRevision(.max)).write(to: url, options: .atomic)
        #expect(!SettingsModel(store: store).revokeL2Consent())
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        if kind == "invalid" { raw["cloudEndpoint"] = "invalid"; raw["cloudModel"] = "  " }
        try JSONSerialization.data(withJSONObject: raw).write(to: url, options: .atomic)
        let model = SettingsModel(store: store)
        let controller = SettingsCategoryViewController(category: .cloud, model: model)
        controller.loadViewIfNeeded()
        var accept: (() -> Void)?
        controller.dictionaryConfirmationPresenter = { _, message, agreed in
            #expect(message.contains("候选：开，未授权"))
            accept = agreed
        }
        func requestRecovery() throws {
            let button = try #require(allSubviews(of: controller.view).compactMap { $0 as? UIButton }
                .first { $0.accessibilityIdentifier == "cloud.resume" })
            button.sendActions(for: .touchUpInside)
        }
        try requestRecovery()
        if kind == "invalid" {
            #expect(accept == nil)
            #expect(model.diagnostic.contains("地址") && model.diagnostic.contains("模型"))
            let fields = allSubviews(of: controller.view).compactMap { $0 as? UITextField }
            let address = try #require(fields.first { $0.accessibilityIdentifier == "cloudEndpoint" })
            let name = try #require(fields.first { $0.accessibilityIdentifier == "cloudModel" })
            address.text = "https://new.example/v1"
            address.sendActions(for: .editingDidEnd)
            name.text = "fixed"
            name.sendActions(for: .editingDidEnd)
            #expect(try store.load().cloudModel == "fixed")
            #expect(try store.load().cloudEndpoint.contains("new.example"))
            #expect(store.cloudChangePending)
            try requestRecovery()
        }
        let confirm = try #require(accept)
        confirm()
        #expect(!store.cloudChangePending)
    }

    @Test func failedRevocationRequiresExplicitCloudRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(try IOSConfiguration().withCloudSettings(endpoint: "https://example.org/v1", model: "test", apiKey: "fixture")
            .withAI(masterEnabled: true, l2Enabled: true, provider: .cloud, responseSpeed: .fast, consent: nil))
        let model = SettingsModel(store: store)
        try #require(model.grantL2Consent())
        let original = try store.load()
        let url = directory.appendingPathComponent("config.json")
        // Force the revocation to fail after marking, then repair only the exhausted revision.
        try JSONEncoder().encode(original.withBehaviorRevision(.max)).write(to: url, options: .atomic)
        #expect(!model.revokeL2Consent())
        #expect(model.diagnostic.contains("云端发送已暂停"))
        try JSONEncoder().encode(original).write(to: url, options: .atomic)
        for save in [{ model.updatePageSize(7) }, { model.updateCloudModel("changed") }, { model.selectScheme(.xiaohe) }] {
            #expect(save())
            #expect(store.cloudChangePending)
            #expect(try store.load().l2Consent?.granted == true)
            #expect(store.loadForActivation().liveSignal?.currentCloudRevision() == nil)
            #expect(model.diagnostic.contains("云端发送已暂停"))
        }
        let controller = SettingsCategoryViewController(category: .cloud, model: model)
        controller.loadViewIfNeeded()
        var accept: (() -> Void)?
        controller.dictionaryConfirmationPresenter = { _, message, agreed in
            #expect(message.contains("https://example.org/v1/chat/completions"))
            #expect(message.contains("changed") && message.contains("密钥：有"))
            #expect(message.contains("候选：开，已授权") && message.contains("语音") && message.contains("L3"))
            #expect(!message.contains("fixture"))
            accept = agreed
        }
        func requestRecovery() throws {
            let button = try #require(allSubviews(of: controller.view).compactMap { $0 as? UIButton }
                .first { $0.accessibilityIdentifier == "cloud.resume" })
            button.sendActions(for: .touchUpInside)
        }
        try requestRecovery()
        _ = try store.mutate { $0.withPrivacyMode(true) }
        let staleConfirmation = try #require(accept)
        staleConfirmation()
        #expect(store.cloudChangePending)
        #expect(model.diagnostic.contains("配置已变化"))
        #expect(model.configuration.privacyMode)
        accept = nil
        try requestRecovery()
        let confirmation = try #require(accept)
        confirmation()
        #expect(!store.cloudChangePending)
        #expect(!model.diagnostic.contains("云端发送已暂停"))
        #expect(store.loadForActivation().liveSignal?.currentCloudRevision() != nil)
    }

    @Test func staleCloudKeyDraftIsDiscardedAndReloadsTheDisplayedTarget() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        let model = SettingsModel(store: store)
        let displayedTarget = model.displayedCloudTarget
        let other = try store.mutate { current in
            try current.withCloudSettings(endpoint: "https://example.org/other?q=2", model: "test", apiKey: "saved")
        }
        #expect(!model.updateCloudAPIKey("draft", displayedTarget: displayedTarget))
        #expect(try store.load().cloudApiKey == "saved")
        #expect(model.configuration.cloudEndpoint == other.cloudEndpoint)
        #expect(model.diagnostic.contains("重新填写"))
        #expect(model.updateCloudAPIKey("fresh", displayedTarget: model.displayedCloudTarget))
        #expect(try store.load().cloudApiKey == "fresh")
    }

    @Test func cloudGrantUsesCurrentOriginAndSavingKeyDoesNotGrant() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let seed = try IOSConfiguration()
            .withCloudSettings(endpoint: IOSCloudSettings.defaultEndpoint, model: IOSCloudSettings.defaultModel,
                               apiKey: nil)
            .withAI(masterEnabled: true, l2Enabled: true, provider: .cloud, responseSpeed: .fast, consent: nil)
        try store.save(seed)
        let model = SettingsModel(store: store)
        _ = try AppGroupStore(sharedDirectoryURL: directory).mutate { current in
            try current.withCloudSettings(endpoint: "https://api.minimaxi.com/v1/chat/completions",
                                          model: "MiniMax-Text-01", apiKey: nil)
        }
        #expect(!model.grantL2Consent())
        #expect(try store.load().l2Consent == nil)
        model.reload()
        #expect(model.grantL2Consent())
        #expect(try store.load().l2Consent?.origin == "https://api.minimaxi.com")

        let noGrantDirectory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: noGrantDirectory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: noGrantDirectory) }
        let noGrantStore = AppGroupStore(sharedDirectoryURL: noGrantDirectory)
        try noGrantStore.save(seed)
        let noGrantModel = SettingsModel(store: noGrantStore)
        #expect(noGrantModel.updateCloudSettings(
            endpoint: IOSCloudSettings.defaultEndpoint, model: IOSCloudSettings.defaultModel,
            apiKey: "dummy-not-secret"
        ))
        #expect(try noGrantStore.load().l2Consent == nil)
    }

    @Test func inputModeRowDescribesLingxiTouchSwitchAndUnverifiedHardwarePreference() throws {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let controller = SettingsCategoryViewController(category: .chineseInput, model: model)
        controller.loadViewIfNeeded()
        let row = try #require(allSubviews(of: controller.view)
            .first { $0.accessibilityIdentifier == "settings.item.inputModeSwitchKey" })
        let labels = allSubviews(of: row).compactMap { ($0 as? UILabel)?.text }
        #expect(labels == [
            "中/英切换",
            "iOS 等价呈现：键盘“中/英”键切换灵犀的中文/英文输入，先结清当前原始输入；地球键仅切换系统键盘。macOS 硬件切换键设置会保留，iOS 尚未应用，硬件事件交付尚未验证。"
        ])
        #expect(!allSubviews(of: row).contains { $0 is UIControl })
        #expect(!controller.unavailableItemIDs.contains("inputModeSwitchKey"))
    }

    @Test func unrelatedUIKitSavesPreserveLatestMacOSModeSwitchPreference() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withInputPreferences(inputModeSwitchKey: "shift"))
        let model = SettingsModel(store: store)
        let external = AppGroupStore(sharedDirectoryURL: directory)
        _ = try external.mutate { $0.withInputPreferences(inputModeSwitchKey: "control") }
        let controller = SettingsCategoryViewController(category: .chineseInput, model: model)
        controller.loadViewIfNeeded()
        let jianpin = try #require(allSubviews(of: controller.view).compactMap { $0 as? UISwitch }
            .first { $0.accessibilityIdentifier == "jianpinEnabled" })
        jianpin.isOn = !jianpin.isOn
        jianpin.sendActions(for: .valueChanged)
        let inputMethod = try #require(allSubviews(of: controller.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "inputMethod" })
        inputMethod.selectedSegmentIndex = 1
        inputMethod.sendActions(for: .valueChanged)
        let shuangpinScheme = try #require(allSubviews(of: controller.view).compactMap { $0 as? UISegmentedControl }
            .first { $0.accessibilityIdentifier == "shuangpinScheme" })
        shuangpinScheme.selectedSegmentIndex = 6
        shuangpinScheme.sendActions(for: .valueChanged)
        let reopened = try store.load()
        #expect(reopened.scheme == .ziguang)
        #expect(reopened.jianpinEnabled == jianpin.isOn)
        #expect(reopened.inputModeSwitchKey == "control")
        let json = try #require(JSONSerialization.jsonObject(
            with: Data(contentsOf: directory.appendingPathComponent("config.json"))) as? [String: Any])
        #expect(json["inputModeSwitchKey"] as? String == "control")
    }

    @Test func localProviderCapabilityExplainsFailureAndRefreshesWithoutChangingSelection() throws {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let controller = SettingsCategoryViewController(category: .cloud, model: model)
        var availability: IOSAIAvailability = .unavailable("deviceNotEligible")
        controller.localModelAvailability = { availability }
        controller.loadViewIfNeeded()
        func details() throws -> String {
            let row = try #require(allSubviews(of: controller.view).first { $0.accessibilityIdentifier == "settings.item.provider" })
            return allSubviews(of: row).compactMap { ($0 as? UILabel)?.text }.joined(separator: " ")
        }
        #expect(try details().contains("此设备不支持"))
        for (reason, expected) in [("appleIntelligenceNotEnabled", "启用 Apple Intelligence"),
                                   ("modelNotReady", "模型尚未就绪"), ("unknownModelAvailability", "暂不可用")] {
            availability = .unavailable(reason)
            controller.viewWillAppear(false)
            #expect(try details().contains(expected))
        }
        availability = .available
        controller.viewWillAppear(false)
        #expect(try details().contains("本机模型可用"))
        #expect(try details().contains("不会自动切换云端"))
        #expect(model.configuration.provider == .local)
        #expect(!model.configuration.aiMasterEnabled)
    }

    @Test func inputSettingsApplyRefreshesCurrentConfigWithoutWritingSnapshot() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        let model = SettingsModel(store: store)
        let external = AppGroupStore(sharedDirectoryURL: directory)
        let changed = try external.mutate { $0.withPageSize(7) }
        let url = directory.appendingPathComponent("config.json")
        let beforeReload = try Data(contentsOf: url)
        let controller = SettingsCategoryViewController(category: .chineseInput, model: model)
        controller.loadViewIfNeeded()
        let row = try #require(allSubviews(of: controller.view)
            .first { $0.accessibilityIdentifier == "settings.item.inputSettingsApply" })
        let labels = allSubviews(of: row).compactMap { ($0 as? UILabel)?.text }
        #expect(labels == ["重新读取设置", "重新读取设置"])
        let apply = try #require(allSubviews(of: row).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "inputSettingsApply" })
        #expect(apply.title(for: .normal) == "重新读取设置")
        #expect(apply.accessibilityLabel == "重新读取设置")


        #expect(SettingsItemDispositionRegistry.disposition(for: "inputSettingsApply")
            == .runtimeControl(owner: "SettingsModel.reload / 只读 config.json"))
        apply.sendActions(for: .touchUpInside)
        #expect(model.configuration.pageSize == 7)
        #expect(model.configuration.behaviorRevision == changed.behaviorRevision)
        #expect(try store.load().behaviorRevision == changed.behaviorRevision)
        #expect(try Data(contentsOf: url) == beforeReload)
        #expect(model.diagnostic.hasPrefix("设置已读取\n"))

    }

    @Test func nativePhoneMenuNavigatesToEveryFunctionalCategory() throws {
        let model = SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        let root = SettingsNavigationFactory.makeRoot(model: model, idiom: .phone)
        let navigation = try #require(root as? UINavigationController)
        let categories = try #require(navigation.viewControllers.first as? UITableViewController)
        categories.loadViewIfNeeded()
        #expect(navigation.navigationBar.prefersLargeTitles)
        #expect(categories.tableView.numberOfRows(inSection: 0) == 10)
        for (index, category) in SettingsCategory.allCases.enumerated() {
            navigation.popToRootViewController(animated: false)
            let position = IndexPath(row: index, section: 0)
            let cell = try #require(categories.tableView.dataSource?.tableView(categories.tableView, cellForRowAt: position))
            #expect(cell.accessibilityLabel == category.title)
            #expect(cell.accessoryType == .disclosureIndicator)
            categories.tableView.delegate?.tableView?(categories.tableView, didSelectRowAt: position)
            let page = try #require(navigation.topViewController as? SettingsCategoryViewController)
            page.loadViewIfNeeded()
            #expect(page.category == category)
            #expect(page.itemIDs == category.itemIDs)
        }
    }

    @Test func nativePadMenuKeepsFunctionalDetailAndSharedModel() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        let model = SettingsModel(store: store)
        let root = SettingsNavigationFactory.makeRoot(model: model, idiom: .pad)
        let split = try #require(root as? UISplitViewController)
        #expect(split.preferredSplitBehavior == .tile)
        #expect(split.preferredDisplayMode == .oneBesideSecondary)
        let primary = try #require(split.viewController(for: .primary) as? UINavigationController)
        let categories = try #require(primary.topViewController as? UITableViewController)
        categories.loadViewIfNeeded()
        categories.tableView.delegate?.tableView?(categories.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        let secondary = try #require(split.viewController(for: .secondary) as? UINavigationController)
        let page = try #require(secondary.topViewController as? SettingsCategoryViewController)
        page.loadViewIfNeeded()
        let toggle = try #require(allSubviews(of: page.view).compactMap { $0 as? UISwitch }
            .first { $0.accessibilityIdentifier == "showPinyinInCandidates" })
        toggle.isOn = true
        toggle.sendActions(for: .valueChanged)
        #expect(model.configuration.showPinyinInCandidates)
        #expect(try store.load().showPinyinInCandidates)
        _ = try store.mutate { $0.withInputPreferences(showPinyin: false) }
        page.viewWillAppear(false)
        let reloaded = try #require(allSubviews(of: page.view).compactMap { $0 as? UISwitch }
            .first { $0.accessibilityIdentifier == "showPinyinInCandidates" })
        #expect(!reloaded.isOn)
    }

    @Test func categoryScrollContentTracksAdjustedSafeAreaWidth() throws {
        let controller = SettingsCategoryViewController(
            category: .general, model: SettingsModel(store: AppGroupStore(sharedDirectoryURL: nil))
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 744, height: 1133))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.additionalSafeAreaInsets.left = 280
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()

        let scroll = try #require(allSubviews(of: controller.view).compactMap { $0 as? UIScrollView }.first)
        let safeArea = controller.view.safeAreaLayoutGuide.layoutFrame
        #expect(safeArea.minX == 280)
        #expect(scroll.frame.minX == safeArea.minX)
        #expect(scroll.frame.maxX == safeArea.maxX)

        controller.additionalSafeAreaInsets.left = 0
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        let fullWidthSafeArea = controller.view.safeAreaLayoutGuide.layoutFrame
        #expect(fullWidthSafeArea.minX == 0)
        #expect(scroll.frame.minX == fullWidthSafeArea.minX)
        #expect(scroll.frame.maxX == fullWidthSafeArea.maxX)
    }

    @Test func nativeMenuRetainsMainAppVoiceEntryWithoutRequestingPermissions() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let coordinator = MainAppVoiceCoordinator(store: store)
        defer { coordinator.close() }
        let model = SettingsModel(store: store, runtimeOwner: coordinator)
        let root = SettingsNavigationFactory.makeRoot(model: model, idiom: .phone, voiceCoordinator: coordinator)
        let navigation = try #require(root as? UINavigationController)
        let categories = try #require(navigation.topViewController as? UITableViewController)
        categories.loadViewIfNeeded()
        categories.tableView.delegate?.tableView?(categories.tableView, didSelectRowAt: IndexPath(row: 5, section: 0))
        let page = try #require(navigation.topViewController as? SettingsCategoryViewController)
        page.loadViewIfNeeded()
        let button = try #require(allSubviews(of: page.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier?.hasPrefix("voice.open.") == true })
        #expect(button.isEnabled)
        button.sendActions(for: .touchUpInside)
        #expect(navigation.topViewController is VoiceSettingsViewController)
        #expect(!model.configuration.voiceSettings.enabled)
    }

    private func allSubviews(of view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap(allSubviews)
    }
}

@MainActor
struct SettingsAuxiliaryTableTests {
    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Import does not parse, so this also installs tables the engine cannot read.
    private func importTable(_ name: String, _ text: String, in root: URL) throws -> AuxiliaryTableReference {
        let library = AuxiliaryTableLibrary.configured(directory: root)
        let draft = try library.stageImport(data: Data(text.utf8), sourceName: "\(name).tsv", rule: .none)
        return try library.commitImport(draft, stats: .init(read: 1, usable: 1)).reference
    }

    @Test func unparseableAuxiliaryTableIsNeverSaved() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let good = try importTable("good", "星\tab\n", in: root)
        let bad = try importTable("bad", "no tab, so no usable record\n", in: root)
        let store = AppGroupStore(sharedDirectoryURL: root)
        _ = try store.mutate { current in
            var settings = current.auxiliaryCode
            settings.select(good)
            return current.withAuxiliaryCode(settings)
        }
        let model = SettingsModel(store: store)

        #expect(!model.selectAuxiliaryTable(bad))
        #expect(try store.load().auxiliaryCode.selectedTable == good)
        #expect(model.configuration.auxiliaryCode.selectedTable == good)
        #expect(model.diagnostic.contains("无法解析"), "\(model.diagnostic)")
    }

    @Test func auxiliaryMigrationFailureIsShownUntilATableIsSelected() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let good = try importTable("good", "星\tab\n", in: root)
        let store = AppGroupStore(sharedDirectoryURL: root)
        _ = try store.mutate { $0.withAuxiliaryCode(.init(customFileName: "gone.tsv")) }
        let model = SettingsModel(store: store)
        #expect(model.diagnostic.contains("旧辅助码表迁移失败"), "\(model.diagnostic)")

        #expect(model.selectAuxiliaryTable(good))
        #expect(try store.load().auxiliaryCode.selectedTable == good)
        #expect(!model.diagnostic.contains("旧辅助码表迁移失败"), "\(model.diagnostic)")
    }
}
