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
    /// Enabled optional imports omitted because their resource IDs are ambiguous.
    public let conflictingImportIDs: Set<String>
    public let receipts: [DictionaryVerificationReceipt]
    /// Older completed releases can still use their explicit file paths until receipts are backfilled.
    public let supportsVersionedABI: Bool
}

extension DictionaryInstallation {
    public func hostResources() throws -> DictionaryHostResources? {
        var official = try? active()
        var hasReceiptIndex = false
        var cachedIndex: ReceiptIndex?
        var verification: [String: DictionaryVerificationReceipt] = [:]
        if let release = official {
            do {
                let index = try receiptIndex()
                let releaseID = release.release.releaseID
                let receipts = index?.receipts(forReleaseID: releaseID) ?? [:]
                if let base = release.release.resources.first(where: { $0.kind == "base" }),
                   readable(release.url(resource: base)), base.filename.hasSuffix(".lx"),
                   index == nil || receipts[base.id].map({ receiptMatches($0, resource: base, installed: release) }) == true {
                    hasReceiptIndex = index != nil
                    cachedIndex = index
                    verification = receipts
                } else {
                    official = nil
                }
            } catch {
                // An unreadable or invalid index cannot enable the pre-receipt path.
                official = nil
            }
        }
        let records = (try? importedResources()) ?? []
        let state = (try? selection()) ?? DictionarySelectionState()
        func verified(_ resource: DictionaryResource, in installed: InstalledDictionaryRelease) -> DictionaryHostResources.Resource? {
            let url = installed.url(resource: resource)
            guard readable(url),
                  !hasReceiptIndex || verification[resource.id].map({ receiptMatches($0, resource: resource, installed: installed) }) == true
            else { return nil }
            return .init(id: resource.id, url: url)
        }
        func readable(_ url: URL) -> Bool {
            FileManager.default.isReadableFile(atPath: url.path)
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        func resources(_ kind: String) -> [DictionaryHostResources.Resource] {
            guard let official else { return [] }
            if kind == "extension" {
                return official.release.resources.filter { $0.kind == kind }.compactMap { resource in
                    let url = official.url(resource: resource)
                    let reason: String
                    if !resource.filename.hasSuffix(".lx") { reason = "expected an .lx payload" }
                    else if !readable(url) { reason = "unreadable payload" }
                    else if cachedIndex?.isMalformed(releaseID: official.release.releaseID, resourceID: resource.id) == true {
                        reason = "malformed verification receipt"
                    } else if let result = verified(resource, in: official) { return result }
                    else { reason = "missing or mismatched verification receipt" }
                    NSLog("Skipping official dictionary extension %@: %@", resource.id, reason)
                    return nil
                }
            }
            return official.release.resources.filter { $0.kind == kind }.compactMap { verified($0, in: official) }
        }
        func singleton(_ kind: String) -> DictionaryHostResources.Resource? {
            guard let official else { return nil }
            let matches = official.release.resources.filter { $0.kind == kind }
            let defaults = Set(official.release.defaultResourceIDs)
            let preferred = matches.filter { defaults.contains($0.id) }
            let candidates = preferred.isEmpty ? matches : preferred
            guard candidates.count == 1, let selected = candidates.first else { return nil }
            return verified(selected, in: official)
        }
        func importedResource(_ record: DictionaryImportedResource) -> DictionaryHostResources.Resource {
            .init(id: record.id, url: root.appendingPathComponent(record.path))
        }
        func usable(_ record: DictionaryImportedResource) -> Bool {
            let url = importedResource(record).url
            return url.pathExtension == "lx" && readable(url) && importReceiptMatches(record)
        }
        let base: DictionaryHostResources.Resource
        var imports: [DictionaryImportedResource] = []
        if official != nil {
            guard let selected = singleton("base"), selected.url.pathExtension == "lx" else { return nil }
            base = selected
        } else {
            let bases = records.filter { $0.kind == "base" && usable($0) }
            let importedBase = bases.first { $0.provenance == .migratedLegacy }
                ?? bases.first { $0.id == state.selectedBaseID }
            guard let importedBase else { return nil }
            base = importedResource(importedBase)
            imports.append(importedBase)
        }
        let officialExtensions = resources("extension")
        let reservedIDs = Set(officialExtensions.map(\.id) + [base.id])
        let recordsByID = Dictionary(grouping: records, by: \.id)
        var conflictingImportIDs: Set<String> = []
        var extensions = officialExtensions
        for id in state.enabledExtensionIDs.sorted() {
            guard let group = recordsByID[id], let record = group.first(where: { $0.kind == "extension" }) else { continue }
            // Compare persisted records before checking files so readability cannot break a tie.
            guard !reservedIDs.contains(id), group.allSatisfy({ $0 == record }) else {
                NSLog("Skipping imported dictionary extension %@: conflicting resource ID", id)
                conflictingImportIDs.insert(id)
                continue
            }
            guard usable(record) else {
                NSLog("Skipping imported dictionary extension %@: invalid payload or verification receipt", id)
                continue
            }
            imports.append(record)
            extensions.append(importedResource(record))
        }
        let releaseID = official?.release.releaseID
        let english = singleton("english")
        let emoji = singleton("emoji")
        let emojiSearch = singleton("emoji_search")
        let levels = singleton("levels")
        let auxiliary = resources("auxiliary")
        let included = Set(([base] + officialExtensions + auxiliary + [english, emoji, emojiSearch, levels].compactMap { $0 }).map(\.id))
        return DictionaryHostResources(root: root, base: base, extensions: extensions,
            english: english, emoji: emoji, emojiSearch: emojiSearch,
            levels: levels, auxiliary: auxiliary,
            activeReleaseID: releaseID, previousReleaseID: (try? previous())?.release.releaseID,
            manifest: try official.map { try Data(contentsOf: $0.directory.appendingPathComponent("manifest.json")) } ?? Data(),
            imported: imports, conflictingImportIDs: conflictingImportIDs,
            receipts: verification.values.filter { included.contains($0.resourceID) }.sorted { $0.resourceID < $1.resourceID },
            supportsVersionedABI: official == nil || hasReceiptIndex)
    }
}
