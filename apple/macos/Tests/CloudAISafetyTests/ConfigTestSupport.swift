// ConfigTestSupport.swift
//
// CloudAISafetyTests 的配置隔离夹具：临时 config 文件。
// 不得读写生产 config（`~/Library/Application Support/Lingxi/config.json`）。

import Foundation
import HostSupport

enum ConfigTestSupport {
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
                          fileName: String = "config.json") -> LingxiConfigurationStore {
        LingxiConfigurationStore(
            fileURL: configURL(in: directory, fileName: fileName)
        )
    }
}
