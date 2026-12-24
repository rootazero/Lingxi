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
    public let wubi86: Resource?
    public let auxiliary: [Resource]
    /// Official extensions that were never downloaded; native hosts exclude them without a diagnostic.
    public let undownloadedExtensions: [Resource]
    /// The release publishes a Wubi table that was never downloaded, so a nil `wubi86` is not damage.
    public let wubi86NotDownloaded: Bool
    /// Problems with resources that should be available, including an unreadable wanted list.
    public let diagnostics: [String]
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

/// What one optional resource, with its optional dependencies, looks like on this device.
package enum DictionaryOptionalCondition: Equatable, Sendable {
    case notDownloaded, installed, damaged(String)
}

private func isReadableFile(_ url: URL) -> Bool {
    FileManager.default.isReadableFile(atPath: url.path)
        && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
}

private func isContained(_ url: URL, in root: URL) -> Bool {
    (try? dictionaryRelativePath(root: root, file: url)) != nil
}

/// How the official resources of one release look on disk. Hosts and the download list both follow
/// this one rule. It reads file attributes only, never payloads.
private struct OfficialResourceRule {
    let installation: DictionaryInstallation
    let official: InstalledDictionaryRelease
    let index: DictionaryInstallation.ReceiptIndex?
    let receipts: [String: DictionaryVerificationReceipt]
    /// Nil means there is no usable wanted list, so every optional resource on disk counts.
    let expected: Set<String>?
    let optionalIDs: Set<String>

    init(installation: DictionaryInstallation, official: InstalledDictionaryRelease,
         index: DictionaryInstallation.ReceiptIndex?, wanted: Set<String>?) {
        self.installation = installation
        self.official = official
        self.index = index
        receipts = index?.receipts(forReleaseID: official.release.releaseID) ?? [:]
        expected = wanted.map { official.release.expectedResourceIDs(wanted: $0) }
        optionalIDs = Set(official.release.optionalResources.map(\.id))
    }

    func isNotDownloaded(_ resource: DictionaryResource) -> Bool {
        guard optionalIDs.contains(resource.id) else { return false }
        if let expected, !expected.contains(resource.id) { return true }
        guard !dictionaryItemExists(official.url(resource: resource)) else { return false }
        if expected == nil { return true }
        // A wanted file that is absent is damage only if this release once had it, which its receipt shows.
        return index != nil && receipts[resource.id] == nil
            && index?.isMalformed(releaseID: official.release.releaseID, resourceID: resource.id) != true
    }

    func isBound(_ resource: DictionaryResource) -> Bool {
        let url = official.url(resource: resource)
        return isContained(url, in: installation.root) && isReadableFile(url)
            && (index == nil || receipts[resource.id].map({
                installation.receiptMatches($0, resource: resource, installed: official)
            }) == true)
    }

    /// Why a resource that should be there cannot be served, or nil when it can.
    func damage(_ resource: DictionaryResource) -> String? {
        if !isReadableFile(official.url(resource: resource)) { return "unreadable payload" }
        if index?.isMalformed(releaseID: official.release.releaseID, resourceID: resource.id) == true {
            return "malformed verification receipt"
        }
        return isBound(resource) ? nil : "missing or mismatched verification receipt"
    }
}

extension DictionaryInstallation {
    /// Every optional resource of the installed release, in manifest order, with the size of its
    /// closure beyond the required set.
    package func optionalResourceConditions(in installed: InstalledDictionaryRelease)
        -> [(resource: DictionaryResource, byteLength: Int64, condition: DictionaryOptionalCondition)] {
        let release = installed.release
        let required = release.requiredResourceIDs
        let rule: OfficialResourceRule?
        var indexProblem = ""
        do { rule = try officialResourceRule(for: installed) }
        catch {
            rule = nil
            indexProblem = error.localizedDescription
        }
        return release.optionalResources.map { resource in
            let closure = release.closure(of: [resource.id]).subtracting(required)
            let parts = release.resources.filter { closure.contains($0.id) }
            let condition: DictionaryOptionalCondition
            if let rule {
                if rule.isNotDownloaded(resource) { condition = .notDownloaded }
                else if let reason = parts.lazy.compactMap({ rule.damage($0) }).first { condition = .damaged(reason) }
                else { condition = .installed }
            } else {
                condition = dictionaryItemExists(installed.url(resource: resource)) ? .damaged(indexProblem) : .notDownloaded
            }
            return (resource, parts.reduce(0) { $0 + $1.byteLength }, condition)
        }
    }

    /// The host's rule for one official resource and the descriptors it needs, whether or not the
    /// release requires it. Reads file attributes only, never payloads.
    func officialCondition(of resource: DictionaryResource, descriptors: [DictionaryResource],
                           in installed: InstalledDictionaryRelease) -> DictionaryOptionalCondition {
        do {
            let rule = try officialResourceRule(for: installed)
            if rule.isNotDownloaded(resource) { return .notDownloaded }
            if let reason = ([resource] + descriptors).lazy.compactMap({ rule.damage($0) }).first {
                return .damaged(reason)
            }
            return .installed
        } catch {
            return dictionaryItemExists(installed.url(resource: resource)) ? .damaged(error.localizedDescription) : .notDownloaded
        }
    }

    private func officialResourceRule(for installed: InstalledDictionaryRelease) throws -> OfficialResourceRule {
        // An unreadable wanted list serves only the required set, as the host does.
        let wanted: Set<String>?
        do { wanted = try recordedWantedResourceIDs() }
        catch { wanted = [] }
        return OfficialResourceRule(installation: self, official: installed, index: try receiptIndex(), wanted: wanted)
    }

    /// Opt into validation errors when a caller must distinguish failed adoption
    /// from a valid installation with no official release.
    public func hostResources(verifyBaseManifest: Bool = false,
                              capabilities: [String: Int] = DictionaryCatalog.supportedCapabilities,
                              rejectInvalidOfficialRelease: Bool = false) throws -> DictionaryHostResources? {
        var official: InstalledDictionaryRelease?
        if rejectInvalidOfficialRelease {
            official = try active()
        } else {
            official = try? active()
        }
        var hasReceiptIndex = false
        var cachedIndex: ReceiptIndex?
        var verification: [String: DictionaryVerificationReceipt] = [:]
        if let release = official {
            do {
                try release.release.validate(capabilities: capabilities)
                let index = try receiptIndex()
                let releaseID = release.release.releaseID
                let receipts = index?.receipts(forReleaseID: releaseID) ?? [:]
                let mustVerifyBase = verifyBaseManifest || (rejectInvalidOfficialRelease && index == nil)
                if let base = release.release.resources.first(where: { $0.kind == "base" }),
                   isContained(release.url(resource: base), in: root),
                   isReadableFile(release.url(resource: base)),
                   (!mustVerifyBase || matchesManifest(base, file: release.url(resource: base))),
                   index == nil || receipts[base.id].map({ receiptMatches($0, resource: base, installed: release) }) == true {
                    hasReceiptIndex = index != nil
                    cachedIndex = index
                    verification = receipts
                } else {
                    if rejectInvalidOfficialRelease {
                        throw DictionaryDistributionError.invalid("Active official dictionary base is not verified")
                    }
                    official = nil
                }
            } catch {
                if rejectInvalidOfficialRelease { throw error }
                // Neither an incompatible manifest nor an invalid index enables the legacy path.
                official = nil
            }
        }
        var diagnostics: [String] = []
        // Nil means there is no usable list, so every optional resource that verifies is served.
        var wanted: Set<String>?
        do { wanted = try recordedWantedResourceIDs() }
        catch {
            wanted = []
            diagnostics.append(error.localizedDescription)
            NSLog("Serving only required dictionaries: %@", error.localizedDescription)
        }
        let optionalIDs = Set(official?.release.optionalResources.map(\.id) ?? [])
        let rule = official.map { OfficialResourceRule(installation: self, official: $0, index: cachedIndex, wanted: wanted) }
        func notDownloaded(_ resource: DictionaryResource) -> Bool { rule?.isNotDownloaded(resource) == true }
        let records = (try? importedResources()) ?? []
        let state = (try? selection()) ?? DictionarySelectionState()
        func verified(_ resource: DictionaryResource) -> DictionaryHostResources.Resource? {
            guard let rule, rule.isBound(resource) else { return nil }
            return .init(id: resource.id, url: rule.official.url(resource: resource))
        }
        func matchesManifest(_ resource: DictionaryResource, file: URL) -> Bool {
            guard let length = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  length == resource.byteLength else { return false }
            return (try? dictionarySHA256(file: file)) == resource.sha256
        }
        func resources(_ kind: String) -> [DictionaryHostResources.Resource] {
            guard let rule else { return [] }
            return rule.official.release.resources.filter { $0.kind == kind && !notDownloaded($0) }.compactMap { resource in
                guard let reason = rule.damage(resource) else {
                    return .init(id: resource.id, url: rule.official.url(resource: resource))
                }
                if kind == "extension" || optionalIDs.contains(resource.id) {
                    diagnostics.append("\(resource.id): \(reason)")
                    NSLog("Skipping official dictionary %@ %@: %@", kind, resource.id, reason)
                }
                return nil
            }
        }
        func singleton(_ kind: String) -> DictionaryHostResources.Resource? {
            guard let official else { return nil }
            let matches = official.release.resources.filter { $0.kind == kind && !notDownloaded($0) }
            let defaults = Set(official.release.defaultResourceIDs)
            let preferred = matches.filter { defaults.contains($0.id) }
            let candidates = preferred.isEmpty ? matches : preferred
            guard candidates.count == 1, let selected = candidates.first else { return nil }
            return verified(selected)
        }
        func importedResource(_ record: DictionaryImportedResource) -> DictionaryHostResources.Resource {
            .init(id: record.id, url: root.appendingPathComponent(record.path))
        }
        func usable(_ record: DictionaryImportedResource) -> Bool {
            let url = importedResource(record).url
            return url.pathExtension == "lx" && isReadableFile(url) && importReceiptMatches(record)
        }
        let base: DictionaryHostResources.Resource
        var imports: [DictionaryImportedResource] = []
        if official != nil {
            guard let selected = singleton("base") else { return nil }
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
        let undownloadedExtensions: [DictionaryHostResources.Resource] = official.map { installed in
            installed.release.resources.filter { $0.kind == "extension" && notDownloaded($0) }
                .map { .init(id: $0.id, url: installed.url(resource: $0)) }
        } ?? []
        let reservedIDs = Set((officialExtensions + undownloadedExtensions).map(\.id) + [base.id])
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
        let wubi86 = hasReceiptIndex ? singleton("wubi86") : nil
        let wubi86NotDownloaded = official?.release.resources.contains { $0.kind == "wubi86" && notDownloaded($0) } ?? false
        let auxiliary = resources("auxiliary")
        let singletons = [english, emoji, emojiSearch, levels, wubi86].compactMap { $0 }
        let included = Set(([base] + officialExtensions + auxiliary + singletons).map(\.id))
        return DictionaryHostResources(root: root, base: base, extensions: extensions,
            english: english, emoji: emoji, emojiSearch: emojiSearch,
            levels: levels, wubi86: wubi86, auxiliary: auxiliary,
            undownloadedExtensions: undownloadedExtensions, wubi86NotDownloaded: wubi86NotDownloaded,
            diagnostics: diagnostics,
            activeReleaseID: releaseID, previousReleaseID: (try? previous())?.release.releaseID,
            manifest: official?.manifestBytes ?? Data(),
            imported: imports, conflictingImportIDs: conflictingImportIDs,
            receipts: verification.values.filter { included.contains($0.resourceID) }.sorted { $0.resourceID < $1.resourceID },
            supportsVersionedABI: official == nil || hasReceiptIndex)
    }
}
