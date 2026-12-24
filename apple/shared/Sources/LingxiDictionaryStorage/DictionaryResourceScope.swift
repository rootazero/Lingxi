import Foundation

extension DictionaryRelease {
    /// The IDs plus everything they depend on. IDs absent from this manifest are ignored.
    public func closure(of ids: Set<String>) -> Set<String> {
        let dependencies = Dictionary(resources.map { ($0.id, $0.dependencies) }, uniquingKeysWith: { first, _ in first })
        var found: Set<String> = []
        var pending = Array(ids)
        while let id = pending.popLast() {
            guard let next = dependencies[id], found.insert(id).inserted else { continue }
            pending.append(contentsOf: next)
        }
        return found
    }

    public var requiredResourceIDs: Set<String> {
        let descriptors = resources.filter { $0.kind == "metadata" || $0.kind == "license" }.map(\.id)
        return closure(of: Set(defaultResourceIDs).union(descriptors))
    }

    public var optionalResources: [DictionaryResource] {
        let required = requiredResourceIDs
        return resources.filter { ["extension", "auxiliary", "wubi86"].contains($0.kind) && !required.contains($0.id) }
    }

    public func expectedResourceIDs(wanted: Set<String>) -> Set<String> {
        requiredResourceIDs.union(closure(of: wanted))
    }
}

/// `optional-resources.json`: the optional resources the user asked to keep.
private struct WantedResources: Codable {
    var schemaVersion = 1
    var resourceIDs: [String]
    enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", resourceIDs = "resource_ids" }
}

/// Also true for a dangling link, which is damage rather than an absent download.
func dictionaryItemExists(_ file: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: file.path)) != nil
}

extension DictionaryInstallation {
    private var wantedFile: URL { root.appendingPathComponent("optional-resources.json") }

    /// Nil when there is no usable list. A list with another schema throws, so it is never replaced.
    package func recordedWantedResourceIDs() throws -> Set<String>? {
        let data: Data
        do { data = try Data(contentsOf: wantedFile) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let version = object?["schema_version"] as? Int, version != 1 {
            throw DictionaryDistributionError.newerWantedList(schema: version)
        }
        return (try? JSONDecoder().decode(WantedResources.self, from: data)).map { Set($0.resourceIDs) }
    }

    /// Read-only. Without a usable list, the optional resources the active release has installed and verified.
    public func wantedResourceIDs() throws -> Set<String> {
        if let recorded = try recordedWantedResourceIDs() { return recorded }
        guard let active = try active() else { return [] }
        return installedOptionalResourceIDs(in: active)
    }

    /// Files of one kind that `resource` depends on, leaving out any that no longer match the release.
    func verifiedDependencies(of resource: DictionaryResource, kind: String,
                              in installed: InstalledDictionaryRelease) -> [URL] {
        resource.dependencies.compactMap { id in
            guard let file = installed.release.resources.first(where: { $0.id == id && $0.kind == kind }) else { return nil }
            let url = installed.url(resource: file)
            guard (try? dictionaryRelativePath(root: root, file: url)) != nil,
                  (try? verify(file, at: url)) != nil else { return nil }
            return url
        }
    }

    /// Names and licenses of the optional resources that carry no metadata file of their own.
    package func optionalDescriptions() -> [(id: String, name: String, licenseURLs: [URL])] {
        guard let installed = try? active() else { return [] }
        return installed.release.optionalResources.filter { $0.kind != "auxiliary" }.map {
            let name = $0.kind == "wubi86" ? "五笔 86 码表" : ($0.filename as NSString).deletingPathExtension
            return ($0.id, name, verifiedDependencies(of: $0, kind: "license", in: installed))
        }
    }

    public func recordWantedResourceIDs(_ ids: Set<String>) throws {
        try saveWantedResourceIDs(wantedResourceIDs().union(ids))
    }

    /// Writes the list first, then receipts, then files, so an interrupted removal can be repeated.
    public func removeOptionalResource(_ id: String) throws {
        guard let installed = try active(), installed.release.optionalResources.contains(where: { $0.id == id }) else {
            throw DictionaryDistributionError.invalid("Not an optional dictionary resource: \(id)")
        }
        try requireTrustedRoot()
        let release = installed.release
        let wanted = try wantedResourceIDs().subtracting([id])
        let unused = release.closure(of: [id]).subtracting(release.expectedResourceIDs(wanted: wanted))
        // Installed paths carry the release ID, so none of these belongs to the rollback target.
        try removeResources(unused, of: installed) { try saveWantedResourceIDs(wanted) }
    }

    /// Receipts first, then files, so an interrupted removal can be repeated. `record` runs once
    /// every path is known to be contained and before anything is deleted.
    func removeResources(_ ids: Set<String>, of installed: InstalledDictionaryRelease,
                         record: () throws -> Void = {}) throws {
        try requireTrustedRoot()
        let files = installed.release.resources.filter { ids.contains($0.id) }
            .map { installed.url(resource: $0) }.filter(dictionaryItemExists)
        for file in files { _ = try dictionaryRelativePath(root: root, file: file.deletingLastPathComponent()) }
        try record()
        try removeReceipts(releaseID: installed.release.releaseID, resourceIDs: ids)
        for file in files { try FileManager.default.removeItem(at: file) }
    }

    /// Keeps what an older install already had before the active pointer leaves the only evidence of it.
    func adoptInstalledResources(of releaseID: String?) throws {
        // A list this version cannot read stays untouched.
        do { guard try recordedWantedResourceIDs() == nil else { return } }
        catch { return }
        guard let outgoing = try? load(releaseID) else { return }
        try saveWantedResourceIDs(installedOptionalResourceIDs(in: outgoing))
    }

    private func saveWantedResourceIDs(_ ids: Set<String>) throws {
        try saveJSON(WantedResources(resourceIDs: ids.sorted()), at: wantedFile)
    }

    package func installedOptionalResourceIDs(in installed: InstalledDictionaryRelease) -> Set<String> {
        let release = installed.release
        let receipts = (try? receiptIndex())?.receipts(forReleaseID: release.releaseID) ?? [:]
        let resources = Dictionary(release.resources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func verified(_ id: String) -> Bool {
            guard let resource = resources[id] else { return false }
            let file = installed.url(resource: resource)
            guard (try? dictionaryRelativePath(root: root, file: file)) != nil else { return false }
            if let receipt = receipts[id], receiptMatches(receipt, resource: resource, installed: installed) { return true }
            // A missing or stale receipt (older install, restored backup) needs the payload itself.
            return (try? verify(resource, at: file)) != nil
        }
        let required = release.requiredResourceIDs
        return Set(release.optionalResources.map(\.id).filter {
            release.closure(of: [$0]).subtracting(required).allSatisfy(verified)
        })
    }

    private func removeReceipts(releaseID: String, resourceIDs: Set<String>) throws {
        guard let index = try receiptIndex() else { return }
        var entries = index.entries
        for id in resourceIDs {
            entries["\(releaseID)/\(id)"] = nil
            // Older indexes used a bare resource ID.
            let bare = entries[id] as? [String: Any]
            if bare?[DictionaryVerificationReceipt.CodingKeys.releaseID.rawValue] as? String == releaseID {
                entries[id] = nil
            }
        }
        guard entries.count != index.entries.count else { return }
        try JSONSerialization.data(withJSONObject: entries)
            .write(to: root.appendingPathComponent("receipts.json"), options: .atomic)
    }
}
