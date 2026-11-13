import Foundation
import LingxiDictionaryStorage
import LingxiIOSShared
#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
import CLingxiTrackA
#endif

public enum IOSDictionaryReleaseValidation {
    /// Runs before publishing the shared active record, never from keyboard events.
    public static func validate(_ installed: InstalledDictionaryRelease) throws {
        #if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
        for resource in installed.release.resources {
            let path = Array(installed.url(resource: resource).path.utf8)
            if resource.kind == "auxiliary" {
                let manifest = try auxiliaryManifest(resource, installed: installed)
                var counts = LxAuxiliaryImportStats()
                let status = path.withUnsafeBufferPointer {
                    lx_auxiliary_inspect_table(LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0), manifest.wordRule.rawValue, &counts)
                }
                guard status == 0, counts.usable > 0, counts.skipped == 0 else {
                    throw DictionaryDistributionError.invalid("辅助码词库格式无效：\(resource.filename)")
                }
                continue
            }
            let kind: UInt32
            switch resource.kind {
            case "base", "extension": kind = UInt32(LX_RESOURCE_KIND_LX)
            case "english": kind = UInt32(LX_RESOURCE_KIND_ENGLISH)
            case "emoji": kind = UInt32(LX_RESOURCE_KIND_EMOJI)
            case "emoji_search": kind = UInt32(LX_RESOURCE_KIND_EMOJI_SEARCH)
            case "levels": kind = UInt32(LX_RESOURCE_KIND_LEVELS)
            default: continue
            }
            let status = path.withUnsafeBufferPointer {
                lx_resource_validate_file(kind, LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0))
            }
            guard status == 0 else { throw DictionaryDistributionError.invalid("词库格式校验失败：\(resource.filename)") }
        }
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
