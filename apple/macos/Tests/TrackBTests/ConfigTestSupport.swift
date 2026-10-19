// ConfigTestSupport.swift
//
// config.json 单一事实源迁移后的测试隔离夹具。
//
// 硬约束：
// - 任何测试都不得读写生产 config（`~/Library/Application Support/Lingxi/config.json`）。

import Foundation
import HostSupport

enum ConfigTestSupport {
    static func makeTemporaryDirectory(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 隔离的 config 文件路径：`directory/config.json`。
    static func configURL(in directory: URL, fileName: String = "config.json") -> URL {
        directory.appendingPathComponent(fileName)
    }

    /// 隔离配置存储：临时 config 文件。
    static func makeStore(in directory: URL,
                          fileName: String = "config.json") -> LingxiConfigurationStore {
        LingxiConfigurationStore(
            fileURL: configURL(in: directory, fileName: fileName)
        )
    }

    /// 让 `save` 必然失败的存储：config 的父路径是一个普通文件，
    /// `LingxiConfigurationStore.save` 的 `createDirectory` 会抛错。
    static func makeUnwritableStore(in directory: URL,
                                    blockerName: String = "config-blocker") throws -> LingxiConfigurationStore {
        let blocker = directory.appendingPathComponent(blockerName)
        try Data("not-a-directory".utf8).write(to: blocker)
        return LingxiConfigurationStore(
            fileURL: blocker.appendingPathComponent("config.json")
        )
    }
}
