import Foundation
import LingxiDictionaryStorage

/// Publishes a release whose optional auxiliary tables are `offered`, with only `downloaded`
/// on disk, the way the download service leaves it.
enum AuxiliaryOfficialFixtures {
    static func manifest(id: String, sha256: String, wordRule: String = "first_last",
                         displayName: String? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "id": id, "display_name": displayName ?? "官方 \(id)",
            "format": "lingxi-aux-tsv-v1", "word_rule": wordRule, "table_sha256": sha256,
            "source_kind": "official_download", "source_name": "synthetic test data",
            "redistribution": "bundled_audited", "license_evidence": "Synthetic-Test-Only",
            "record_counts": ["read": 1, "usable": 1, "skipped": 0]
        ], options: [.sortedKeys])
    }

    @discardableResult
    static func install(offered: [String], downloaded: Set<String>, into dictionaries: URL,
                        wordRules: [String: String] = [:], releaseID: String? = nil) throws -> InstalledDictionaryRelease {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let stage = dictionaries.appendingPathComponent("staging/auxiliary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self,
                                               from: Data(contentsOf: fixture.appendingPathComponent("manifest.json")))
        if let releaseID { release.releaseID = releaseID }
        let template = release.resources.first { $0.id == "builtin-strokes" }!
        release.resources.removeAll { $0.id == template.id }
        release.defaultResourceIDs.removeAll { $0 == template.id }
        try FileManager.default.removeItem(at: stage.appendingPathComponent(template.filename))
        var absent: Set<String> = []
        for id in offered {
            let data = Data("星\t\(id.prefix(1))s\n".utf8)
            let metadata = try manifest(id: id, sha256: dictionarySHA256(data), wordRule: wordRules[id] ?? "first_last")
            var descriptor = template
            descriptor.id = "\(id)-metadata"
            descriptor.kind = "metadata"
            descriptor.filename = "\(id)-manifest.json"
            descriptor.url = URL(string: "https://example.org/\(descriptor.filename)")!
            descriptor.byteLength = Int64(metadata.count)
            descriptor.sha256 = dictionarySHA256(metadata)
            var table = template
            table.id = id
            table.filename = "\(id).tsv"
            table.url = URL(string: "https://example.org/\(table.filename)")!
            table.byteLength = Int64(data.count)
            table.sha256 = dictionarySHA256(data)
            table.dependencies = template.dependencies + [descriptor.id]
            release.resources += [descriptor, table]
            try metadata.write(to: stage.appendingPathComponent(descriptor.filename))
            if downloaded.contains(id) {
                try data.write(to: stage.appendingPathComponent(table.filename))
            } else {
                absent.insert(id)
            }
        }
        let installation = DictionaryInstallation(root: dictionaries)
        let installed = try installation.prepare(stage: stage, release: release,
                                                 resourceIDs: Set(release.resources.map(\.id)).subtracting(absent),
                                                 capabilities: DictionaryCatalog.supportedCapabilities)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        try installation.recordWantedResourceIDs(downloaded)
        return installed
    }
}
