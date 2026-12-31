// CloudAISettingsStoreTests.swift
//
// `CloudAISettingsStore` 契约测试：
// - 非敏感字段（endpoint / model / speed）写 config.json；
// - API Key 存储在 config.cloudApiKey 字段；
// - 空 Key 等价于删除已有凭据。
//
// 隔离：临时 config 文件，不读生产 config。

import Foundation
import HostSupport
import XCTest
@testable import CloudAI

final class CloudAISettingsStoreTests: XCTestCase {
    private var tempDir: URL!
    private var configURL: URL!
    private var configStore: LingxiConfigurationStore!
    private var settingsStore: CloudAISettingsStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudAISettingsStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        configURL = tempDir.appendingPathComponent("config.json")
        configStore = LingxiConfigurationStore(fileURL: configURL)
        settingsStore = CloudAISettingsStore(configStore: configStore)
    }

    override func tearDown() {
        settingsStore = nil
        configStore = nil
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    private func rawConfigText() throws -> String {
        try String(contentsOf: configURL, encoding: .utf8)
    }

    private func rawConfigObject() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as? [String: Any])
    }

    // MARK: - 默认值 / 往返

    func testLoadReturnsDefaultsWhenNothingStored() {
        let loaded = settingsStore.load()
        // 无 config 文件时回落到 `LingxiConfiguration` 的字段默认值（不是 `CloudAISettings()` 的构造默认值）。
        let defaults = LingxiConfiguration()
        XCTAssertEqual(loaded.endpoint, defaults.cloudEndpoint)
        XCTAssertEqual(loaded.model, defaults.cloudModel)
        XCTAssertEqual(loaded.apiKey, "")
        XCTAssertEqual(loaded.responseSpeed, .fast)
        XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path))
    }

    func testSaveRoundTripKeepsCredentialInConfig() throws {
        let value = CloudAISettings(
            endpoint: "https://api.example.invalid",
            model: "example-model",
            apiKey: "sk-test-secret",
            responseSpeed: .balanced
        )
        try settingsStore.save(value)

        let loaded = settingsStore.load()
        XCTAssertEqual(loaded.endpoint, "https://api.example.invalid", "endpoint 原样落盘（合法性由 configuration() 校验）")
        XCTAssertEqual(loaded.model, "example-model")
        XCTAssertEqual(loaded.apiKey, "sk-test-secret")
        XCTAssertEqual(loaded.responseSpeed, .balanced)

        let stored = try configStore.load()
        XCTAssertEqual(stored.cloudApiKey, "sk-test-secret", "凭据必须存储在 config.cloudApiKey")
    }

    func testSaveWritesNonSecretFieldsToConfigWithoutSecret() throws {
        try settingsStore.save(CloudAISettings(
            endpoint: "https://api.example.invalid/v1",
            model: "example-model",
            apiKey: "sk-test-secret",
            responseSpeed: .deep
        ))

        let object = try rawConfigObject()
        XCTAssertEqual(object["cloudEndpoint"] as? String, "https://api.example.invalid/v1")
        XCTAssertEqual(object["cloudModel"] as? String, "example-model")
        XCTAssertEqual(object["ai_response_speed"] as? String, "deep")
        XCTAssertEqual(object["cloudApiKey"] as? String, "sk-test-secret", "API key 必须存储在 config.json")

        let raw = try rawConfigText()
        XCTAssertTrue(raw.contains("sk-test-secret"))
        XCTAssertTrue(raw.contains("cloudApiKey"))
    }

    func testEndpointAndCredentialChangeTogetherOnDisk() throws {
        let origin = "https://example.org"
        let target = origin + "/v1/chat/completions"
        var config = LingxiConfiguration.default
        config.cloudEndpoint = origin
        config.cloudApiKey = "synthetic"
        config.l2Consent = L2ConsentRecord(origin: origin, target: target, policyRevision: 1,
                                           fieldScope: CloudGatekeeper.cloudL2Scope, granted: true)
        config.l3AutoConsent = L3AutoConsentPolicy.grantedConsent(previous: nil, origin: origin)
        config.translationEndpointApproval = .init(endpoint: target)
        try configStore.save(config)
        try settingsStore.save(CloudAISettings(endpoint: origin + "/v1", model: "updated"), key: .keep)
        let equivalent = try configStore.load()
        XCTAssertNotNil(equivalent.cloudApiKey)
        XCTAssertTrue(equivalent.l2Consent?.target == target && equivalent.l3AutoConsent?.target == target)
        XCTAssertNotNil(equivalent.translationEndpointApproval)
        try settingsStore.save(CloudAISettings(endpoint: origin + "/team"), key: .keep)
        let changed = try configStore.load()
        XCTAssertTrue(changed.cloudApiKey == nil && changed.l2Consent == nil && changed.l3AutoConsent == nil)
        XCTAssertNil(changed.translationEndpointApproval)
        try settingsStore.save(CloudAISettings(endpoint: origin + "/team?version=2"), key: .set("synthetic"))
        let retyped = try configStore.load()
        XCTAssertTrue(retyped.cloudApiKey != nil && retyped.l2Consent == nil && retyped.l3AutoConsent == nil)
    }

    func testSaveEmptyKeyDeletesStoredCredential() throws {
        try settingsStore.save(CloudAISettings(
            endpoint: "https://api.example.invalid/v1", model: "example-model", apiKey: "sk-test-secret"))
        let stored = try configStore.load()
        XCTAssertEqual(stored.cloudApiKey, "sk-test-secret")

        try settingsStore.save(CloudAISettings(
            endpoint: "https://api.example.invalid/v1", model: "example-model", apiKey: ""))
        let updated = try configStore.load()
        XCTAssertNil(updated.cloudApiKey, "空 Key 必须删除已有凭据")
        XCTAssertEqual(settingsStore.load().apiKey, "")
    }

    // MARK: - 失败路径

    func testSaveRejectsInvalidConfigurationWithoutTouchingStorage() {
        let invalid = CloudAISettings(endpoint: "http://plain-http.invalid/v1", model: "m", apiKey: "sk-test-secret")
        XCTAssertThrowsError(try settingsStore.save(invalid))
        XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path), "校验失败不得落盘")
    }

    func testSaveFailsWhenConfigWriteFails() throws {
        var config = LingxiConfiguration()
        config.cloudApiKey = "sk-previous"
        try configStore.save(config)

        // config 父路径是普通文件：`createDirectory` 必然抛错，模拟落盘失败。
        let blocker = tempDir.appendingPathComponent("config-blocker")
        try Data("not-a-directory".utf8).write(to: blocker)
        let unwritableStore = LingxiConfigurationStore(
            fileURL: blocker.appendingPathComponent("config.json")
        )
        let failingSettingsStore = CloudAISettingsStore(configStore: unwritableStore)

        XCTAssertThrowsError(try failingSettingsStore.save(CloudAISettings(
            endpoint: "https://api.example.invalid/v1",
            model: "example-model",
            apiKey: "sk-next"
        )))

        // 原 config 未被修改
        let original = try configStore.load()
        XCTAssertEqual(original.cloudApiKey, "sk-previous")
    }
}
