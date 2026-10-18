// CloudAISettingsStoreTests.swift
//
// `CloudAISettingsStore` 契约测试（Task 5 review 修复）：
// - 非敏感字段（endpoint / model / speed）只写 config.json；
// - API Key 只走注入的 Keychain 替身，绝不进入 config.json；
// - 空 Key 等价于删除已有凭据；
// - config 落盘失败时回滚到旧凭据（best effort，不声称跨存储原子）。
//
// 隔离：临时 config 文件 + 内存 Keychain + 唯一测试 account，
// 不读生产 config，不触碰生产 Keychain account。

import Foundation
import HostSupport
import XCTest
@testable import CloudAI

final class CloudAISettingsStoreTests: XCTestCase {
    private var tempDir: URL!
    private var configURL: URL!
    private var account: String!
    private var keychain: InMemoryCloudAIKeychain!
    private var configStore: LingxiConfigurationStore!
    private var settingsStore: CloudAISettingsStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudAISettingsStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        configURL = tempDir.appendingPathComponent("config.json")
        account = "test.lingxi.\(UUID().uuidString)"
        keychain = InMemoryCloudAIKeychain()
        configStore = LingxiConfigurationStore(fileURL: configURL, apiKeyAccount: account, keychain: keychain)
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

    func testSaveRoundTripKeepsCredentialOnlyInKeychain() throws {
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

        XCTAssertEqual(keychain.read(account: account), "sk-test-secret", "凭据必须落到注入的 Keychain")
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
        XCTAssertEqual(object["aiResponseSpeed"] as? String, "deep")

        let raw = try rawConfigText()
        XCTAssertFalse(raw.contains("sk-test-secret"), "secret 绝不能出现在 config.json")
        XCTAssertFalse(raw.contains("cloudApiKey"))
        XCTAssertFalse(raw.contains("apiKey"))
    }

    func testSaveEmptyKeyDeletesStoredCredential() throws {
        try settingsStore.save(CloudAISettings(
            endpoint: "https://api.example.invalid/v1", model: "example-model", apiKey: "sk-test-secret"))
        XCTAssertEqual(keychain.read(account: account), "sk-test-secret")

        try settingsStore.save(CloudAISettings(
            endpoint: "https://api.example.invalid/v1", model: "example-model", apiKey: ""))
        XCTAssertNil(keychain.read(account: account), "空 Key 必须删除已有凭据")
        XCTAssertEqual(settingsStore.load().apiKey, "")
    }

    // MARK: - 失败路径

    func testSaveRejectsInvalidConfigurationWithoutTouchingStorage() {
        let invalid = CloudAISettings(endpoint: "http://plain-http.invalid/v1", model: "m", apiKey: "sk-test-secret")
        XCTAssertThrowsError(try settingsStore.save(invalid))
        XCTAssertNil(keychain.read(account: account))
        XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path), "校验失败不得落盘")
    }

    func testSaveRollsBackCredentialWhenConfigWriteFails() throws {
        try keychain.save("sk-previous", account: account)
        // config 父路径是普通文件：`createDirectory` 必然抛错，模拟落盘失败。
        let blocker = tempDir.appendingPathComponent("config-blocker")
        try Data("not-a-directory".utf8).write(to: blocker)
        let unwritableStore = LingxiConfigurationStore(
            fileURL: blocker.appendingPathComponent("config.json"),
            apiKeyAccount: account,
            keychain: keychain
        )
        let failingSettingsStore = CloudAISettingsStore(configStore: unwritableStore)

        XCTAssertThrowsError(try failingSettingsStore.save(CloudAISettings(
            endpoint: "https://api.example.invalid/v1",
            model: "example-model",
            apiKey: "sk-next"
        )))

        XCTAssertEqual(keychain.read(account: account), "sk-previous",
                       "config 写失败时必须恢复旧凭据，避免新 endpoint 配旧/缺失 Key")
    }

    func testSaveRollsBackToEmptyWhenThereWasNoCredential() throws {
        let blocker = tempDir.appendingPathComponent("config-blocker-2")
        try Data("not-a-directory".utf8).write(to: blocker)
        let unwritableStore = LingxiConfigurationStore(
            fileURL: blocker.appendingPathComponent("config.json"),
            apiKeyAccount: account,
            keychain: keychain
        )
        let failingSettingsStore = CloudAISettingsStore(configStore: unwritableStore)

        XCTAssertThrowsError(try failingSettingsStore.save(CloudAISettings(
            endpoint: "https://api.example.invalid/v1", model: "example-model", apiKey: "sk-next")))
        XCTAssertNil(keychain.read(account: account), "原本没有凭据时，回滚后必须仍然没有")
    }
}

/// 内存 Keychain 替身：不落系统 Keychain，随用例销毁。
private final class InMemoryCloudAIKeychain: KeychainService, @unchecked Sendable {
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
