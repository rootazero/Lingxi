import Foundation

/// Read-only host projection of the existing installation and selection records.
public struct DictionaryHostResources: Equatable, Sendable {
    public struct Resource: Equatable, Sendable {
        public let id: String
        public let url: URL
    }

    public let root: URL
    public let base: Resource
    public let extensions: [Resource]
    public let english: Resource?
    public let emoji: Resource?
    public let emojiSearch: Resource?
    public let levels: Resource?
    public let auxiliary: [Resource]
    public let activeReleaseID: String?
    public let previousReleaseID: String?
    public let manifest: Data
    public let imported: [DictionaryImportedResource]
    public let receipts: [DictionaryVerificationReceipt]
    /// Older completed releases can still use their explicit file paths until receipts are backfilled.
    public let supportsVersionedABI: Bool
}

extension DictionaryInstallation {
    public func hostResources() throws -> DictionaryHostResources? {
        var official = try? active()
        var verification: [String: DictionaryVerificationReceipt] = [:]
        if let release = official {
            // A bad receipt index is not an old install. Never use its base through the old ABI.
            if let receipts = try? receipts(forReleaseID: release.release.releaseID),
               let base = release.release.resources.first(where: { $0.kind == "base" }),
               readable(release.url(resource: base)), base.filename.hasSuffix(".lx"),
               receipts.isEmpty || (receipts[base.id].map { receiptMatches($0, resource: base, installed: release) } == true) {
                verification = receipts
            } else {
                official = nil
            }
        }
        let records = try importedResources()
        let state = try selection()
        func readable(_ url: URL) -> Bool {
            FileManager.default.isReadableFile(atPath: url.path)
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        func resources(_ kind: String) -> [DictionaryHostResources.Resource] {
            guard let official else { return [] }
            return official.release.resources.filter { $0.kind == kind }.compactMap { resource in
                let url = official.url(resource: resource)
                guard readable(url) else { return nil }
                if kind == "extension" {
                    guard url.pathExtension == "lx",
                          verification.isEmpty || (verification[resource.id].map {
                              receiptMatches($0, resource: resource, installed: official)
                          } == true) else { return nil }
                }
                return .init(id: resource.id, url: url)
            }
        }
        func singleton(_ kind: String) -> DictionaryHostResources.Resource? {
            let matches = resources(kind)
            if matches.count == 1 { return matches[0] }
            let defaults = Set(official?.release.defaultResourceIDs ?? [])
            let preferred = matches.filter { defaults.contains($0.id) }
            return preferred.count == 1 ? preferred[0] : nil
        }
        func importedResource(_ record: DictionaryImportedResource) -> DictionaryHostResources.Resource {
            .init(id: record.id, url: root.appendingPathComponent(record.path))
        }
        let usable = records.filter { record in
            let url = importedResource(record).url
            return url.pathExtension == "lx" && readable(url)
        }
        let importedBase = usable.first { $0.kind == "base" && $0.provenance == .migratedLegacy }
            ?? usable.first { $0.kind == "base" && $0.id == state.selectedBaseID }
        let base: DictionaryHostResources.Resource
        var imports = usable.filter { $0.kind == "extension" && state.enabledExtensionIDs.contains($0.id) }
            .sorted { $0.id < $1.id }
        let extensions = resources("extension") + imports.map(importedResource)
        if official != nil {
            guard let selected = singleton("base"), selected.url.pathExtension == "lx" else { return nil }
            base = selected
        } else {
            guard let importedBase else { return nil }
            base = importedResource(importedBase)
            imports.insert(importedBase, at: 0)
        }
        let releaseID = official?.release.releaseID
        let excluded = Set(official?.release.resources.filter { $0.kind == "extension" }.map(\.id) ?? [])
            .subtracting(resources("extension").map(\.id))
        return DictionaryHostResources(root: root, base: base, extensions: extensions,
            english: singleton("english"), emoji: singleton("emoji"), emojiSearch: singleton("emoji_search"),
            levels: singleton("levels"), auxiliary: resources("auxiliary"),
            activeReleaseID: releaseID, previousReleaseID: (try? previous())?.release.releaseID,
            manifest: try official.map { try Data(contentsOf: $0.directory.appendingPathComponent("manifest.json")) } ?? Data(),
            imported: imports,
            receipts: verification.values.filter { !excluded.contains($0.resourceID) }.sorted { $0.resourceID < $1.resourceID },
            supportsVersionedABI: official == nil || !verification.isEmpty)
    }
}
