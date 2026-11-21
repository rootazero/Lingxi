import Foundation
import LingxiDictionaryStorage
import LingxiIOSShared
#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
import CLingxiTrackA
#endif

public enum IOSDictionaryReleaseValidation {
    /// Receipts are migrated by the host app, not by keyboard resource lookup.
    public static func backfillReceipts(in root: URL) throws {
        let installation = DictionaryInstallation(root: root)
        guard let installed = try installation.active(), try installation.needsReceiptBackfill(installed) else { return }
        try installation.backfillReceipts { file, resource in
            try validate(file, resource: resource, installed: installed)
        }
    }

    /// Inspect a standalone legacy LX with the production parser and preserve its declared role.
    public static func validateLegacyDictionary(_ file: URL, kind: String) throws -> DictionaryImportValidation {
        guard kind == "base" || kind == "extension" else {
            throw DictionaryDistributionError.invalid("Unsupported legacy dictionary kind: \(kind)")
        }
        #if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
        let path = Array(file.path.utf8)
        if kind == "extension" {
            var count: UInt32 = 0
            let status = path.withUnsafeBufferPointer {
                lx_dictionary_entry_count(LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0), &count)
            }
            guard status == 0, count > 0 else {
                throw DictionaryDistributionError.invalid("词库条目校验失败：\(file.lastPathComponent)")
            }
            return DictionaryImportValidation(formatVersion: 1, entryCount: count)
        }
        var handle: OpaquePointer?
        let status = Array(file.path.utf8).withUnsafeBufferPointer { path in
            var raw = LxHostConfig()
            raw.size = UInt32(MemoryLayout<LxHostConfig>.size)
            raw.version = UInt32(LX_HOST_CONFIG_VERSION)
            raw.dict_path = LxBytes(ptr: path.baseAddress, len: UInt32(path.count), _pad: 0)
            raw.page_size = 8
            raw.max_candidates = UInt32(LX_MAX_CANDIDATES_LIMIT)
            return lx_host_create(&raw, &handle)
        }
        guard status == 0, let handle else {
            throw DictionaryDistributionError.invalid("词库格式校验失败：\(file.lastPathComponent)")
        }
        defer { lx_host_destroy(handle) }
        var info = LxDictionaryInfo()
        info.size = UInt32(MemoryLayout<LxDictionaryInfo>.size)
        info.version = UInt32(LX_DICTIONARY_INFO_VERSION)
        guard lx_host_dictionary_info(handle, &info) == 0, info.entry_count > 0 else {
            throw DictionaryDistributionError.invalid("词库条目校验失败：\(file.lastPathComponent)")
        }
        return DictionaryImportValidation(formatVersion: 1, entryCount: info.entry_count)
        #else
        throw DictionaryDistributionError.invalid("Native dictionary validation requires the Rust backend")
        #endif
    }

    /// Runs before publishing the shared active record, never from keyboard events.
    public static func validate(_ installed: InstalledDictionaryRelease) throws {
        for resource in installed.release.resources {
            try validate(installed.url(resource: resource), resource: resource, installed: installed)
        }
    }

    public static func validate(_ file: URL, resource: DictionaryResource, installed: InstalledDictionaryRelease) throws {
        #if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
        let path = Array(file.path.utf8)
        if resource.kind == "auxiliary" {
            let manifest = try auxiliaryManifest(resource, installed: installed)
            var counts = LxAuxiliaryImportStats()
            let status = path.withUnsafeBufferPointer {
                lx_auxiliary_inspect_table(LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0), manifest.wordRule.rawValue, &counts)
            }
            guard status == 0, counts.usable > 0, counts.skipped == 0 else {
                throw DictionaryDistributionError.invalid("辅助码词库格式无效：\(resource.filename)")
            }
            return
        }
        let kind: UInt32
        switch resource.kind {
        case "base", "extension": kind = UInt32(LX_RESOURCE_KIND_LX)
        case "english": kind = UInt32(LX_RESOURCE_KIND_ENGLISH)
        case "emoji": kind = UInt32(LX_RESOURCE_KIND_EMOJI)
        case "emoji_search": kind = UInt32(LX_RESOURCE_KIND_EMOJI_SEARCH)
        case "levels": kind = UInt32(LX_RESOURCE_KIND_LEVELS)
        default: return
        }
        let status = path.withUnsafeBufferPointer {
            lx_resource_validate_file(kind, LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0))
        }
        guard status == 0 else { throw DictionaryDistributionError.invalid("词库格式校验失败：\(resource.filename)") }
        // A base must be LX even under a .tsv name, and its embedded LM must open.
        if resource.kind == "base" { _ = try validateLegacyDictionary(file, kind: resource.kind) }
        #else
        throw DictionaryDistributionError.invalid("Native dictionary validation requires the Rust backend")
        #endif
    }

    private static func auxiliaryManifest(_ resource: DictionaryResource, installed: InstalledDictionaryRelease) throws -> IOSAuxiliaryTableManifest {
        for dependency in resource.dependencies {
            guard let metadata = installed.release.resources.first(where: { $0.id == dependency && $0.kind == "metadata" }),
                  let manifest = try? JSONDecoder().decode(IOSAuxiliaryTableManifest.self, from: Data(contentsOf: installed.url(resource: metadata))),
                  manifest.id == resource.id, manifest.tableSHA256 == resource.sha256,
                  manifest.sourceKind == .bundled, manifest.redistribution == .bundledAudited,
                  !manifest.licenseEvidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            return manifest
        }
        throw DictionaryDistributionError.invalid("辅助码词库缺少经审计的元数据：\(resource.id)")
    }
}
