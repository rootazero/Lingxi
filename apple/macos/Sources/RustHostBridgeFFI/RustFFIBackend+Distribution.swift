import CLingxiTrackA
import Foundation
import HostSupport
import LingxiDictionaryStorage

extension RustFFIBackend {
    /// Installation preflight uses the same parsers as actual input hosts.
    public static func validateDictionaryRelease(_ installed: InstalledDictionaryRelease) throws {
        for resource in installed.expectedResources {
            try validateDictionaryResource(installed.url(resource: resource), resource: resource, installed: installed)
        }
    }

    public static func validateDictionaryResource(_ url: URL, resource: DictionaryResource, installed: InstalledDictionaryRelease) throws {
        if resource.kind == "auxiliary" {
            let manifest = try auxiliaryManifest(for: resource, installed: installed)
            let stats = try inspectAuxiliaryResource(path: url.path, rule: manifest.wordRule)
            guard stats.usable > 0, stats.skipped == 0 else {
                throw DictionaryDistributionError.invalid("辅助码词库包含无效记录：\(resource.filename)")
            }
            return
        }
        let kind: UInt32
        switch resource.kind {
        case "base", "extension": kind = UInt32(LX_RESOURCE_KIND_LX)
        case "english": kind = UInt32(LX_RESOURCE_KIND_ENGLISH)
        case "emoji": kind = UInt32(LX_RESOURCE_KIND_EMOJI)
        case "emoji_search": kind = UInt32(LX_RESOURCE_KIND_EMOJI_SEARCH)
        case "wubi86": kind = 6 // LX_RESOURCE_KIND_WUBI86 (appended ABI value).
        case "levels": kind = UInt32(LX_RESOURCE_KIND_LEVELS)
        default: return
        }
        let status = Array(url.path.utf8).withUnsafeBufferPointer {
            lx_resource_validate_file(kind, LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0))
        }
        guard status == 0 else {
            throw DictionaryDistributionError.invalid("词库格式校验失败：\(resource.filename)")
        }
        // A base must be LX even under a .tsv name, and its embedded LM must open.
        if resource.kind == "base" { _ = try validateImportedDictionary(url, kind: resource.kind) }
    }

    public static func auxiliaryManifest(for resource: DictionaryResource, installed: InstalledDictionaryRelease) throws -> AuxiliaryTableManifest {
        let manifests = installed.release.resources.filter { resource.dependencies.contains($0.id) && $0.kind == "metadata" }
        for item in manifests {
            let manifest = try JSONDecoder().decode(AuxiliaryTableManifest.self, from: Data(contentsOf: installed.url(resource: item)))
            guard manifest.id == resource.id, manifest.tableSHA256 == resource.sha256,
                  manifest.redistribution == .bundledAudited, !manifest.licenseEvidence.isEmpty else { continue }
            return manifest
        }
        throw DictionaryDistributionError.invalid("辅助码词库缺少经审计的元数据：\(resource.id)")
    }
}
