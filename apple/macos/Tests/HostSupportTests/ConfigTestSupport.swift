// ConfigTestSupport.swift
//
// HostSupportTests 的配置隔离夹具：临时 config 文件 + 内存 Keychain。
// 不得读写生产 config（`~/Library/Application Support/Lingxi/config.json`），
// 也不得触碰生产 Keychain account。

import Foundation
import HostSupport

/// 内存 Keychain 替身：不落系统 Keychain，随实例销毁。
final class InMemoryKeychain: KeychainService, @unchecked Sendable {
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

enum ConfigTestSupport {
    static func account() -> String { "test.lingxi.\(UUID().uuidString)" }

    static func makeTemporaryDirectory(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func configURL(in directory: URL, fileName: String = "config.json") -> URL {
        directory.appendingPathComponent(fileName)
    }

    static func makeStore(in directory: URL,
                          fileName: String = "config.json",
                          keychain: KeychainService = InMemoryKeychain()) -> LingxiConfigurationStore {
        LingxiConfigurationStore(
            fileURL: configURL(in: directory, fileName: fileName),
            apiKeyAccount: account(),
            keychain: keychain
        )
    }

    /// 让 `save` 必然失败的存储：config 的父路径是一个普通文件，
    /// `LingxiConfigurationStore.save` 的 `createDirectory` 会抛错。
    static func makeUnwritableStore(in directory: URL,
                                    blockerName: String = "config-blocker") throws -> LingxiConfigurationStore {
        let blocker = directory.appendingPathComponent(blockerName)
        try Data("not-a-directory".utf8).write(to: blocker)
        return LingxiConfigurationStore(
            fileURL: blocker.appendingPathComponent("config.json"),
            apiKeyAccount: account(),
            keychain: InMemoryKeychain()
        )
    }
}
