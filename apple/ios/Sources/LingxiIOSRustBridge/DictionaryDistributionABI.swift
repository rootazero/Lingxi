import CLingxiTrackA
import Foundation
import LingxiDictionaryStorage

// The path ABI cannot distinguish a published LX named *.tsv from a legacy text file.
// Keep manifest identity until native preflight, and pass only the selected healthy domains.
func withHostDomainPaths(basePath: String, domainPath: String?, official: DictionaryHostResources?,
                         validateFile: (UInt32, LxBytes) -> UInt32,
                         create: (UnsafeBufferPointer<UInt8>) -> UInt32) -> UInt32 {
    guard let official, official.activeReleaseID != nil else {
        return Array((domainPath ?? "").utf8).withUnsafeBufferPointer(create)
    }
    func validateLX(_ path: String) -> UInt32 {
        Array(path.utf8).withUnsafeBufferPointer {
            validateFile(UInt32(LX_RESOURCE_KIND_LX), LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0))
        }
    }
    if basePath == official.base.url.path {
        let status = validateLX(basePath)
        guard status == 0 else {
            NSLog("Invalid official dictionary base %@: LX validation failed (status %u)", official.base.id, status)
            return status
        }
    }
    let imports = Set(official.imported.map(\.id))
    let domains = official.extensions.filter { !imports.contains($0.id) }
    let paths = (domainPath ?? "").split(separator: "\n").filter { path in
        guard let resource = domains.first(where: { $0.url.path == path }) else { return true }
        let status = validateLX(resource.url.path)
        if status != 0 {
            NSLog("Skipping official dictionary extension %@: LX validation failed (status %u)", resource.id, status)
        }
        return status == 0
    }
    return Array(paths.joined(separator: "\n").utf8).withUnsafeBufferPointer(create)
}

// All buffers, including the C arrays, are borrowed by Rust only during body.
func withDictionaryDistribution<Result>(
    _ resources: DictionaryHostResources, includeWubi86: Bool = false,
    excludedOfficialExtensions: [DictionaryHostResources.Resource] = [],
    _ body: (inout LxHostDistributionV1) -> Result
) -> Result {
    var buffers: [UnsafeMutablePointer<UInt8>] = []
    defer { buffers.forEach { $0.deallocate() } }
    func bytes(_ data: Data) -> LxBytes {
        guard !data.isEmpty else { return LxBytes() }
        let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
        data.copyBytes(to: pointer, count: data.count)
        buffers.append(pointer)
        return LxBytes(ptr: UnsafePointer(pointer), len: UInt32(data.count), _pad: 0)
    }
    func text(_ value: String?) -> LxBytes { bytes(Data((value ?? "").utf8)) }
    func receipt(_ value: DictionaryVerificationReceipt) -> LxHostVerificationReceiptV1 {
        LxHostVerificationReceiptV1(resource_id: text(value.resourceID), release_id: text(value.releaseID),
            relative_path: text(value.relativePath), sha256: text(value.sha256), byte_length: value.byteLength,
            modified_seconds: value.fileIdentity.modifiedSeconds,
            modified_nanoseconds: value.fileIdentity.modifiedNanoseconds, _pad: 0)
    }
    let ids = resources.imported.map { text($0.id) }
    let imported = resources.imported.map { value in
        // Official extensions are sent in the manifest; Rust maps them to Domain.
        let kind: UInt32 = value.kind == "base" ? 0 : (value.provenance == .migratedLegacy ? 1 : 2)
        return LxHostImportedResourceV1(id: text(value.id), path: text(resources.root.appendingPathComponent(value.path).path),
            kind: kind, _pad: 0, byte_length: value.byteLength,
            entry_count: value.entryCount, _pad2: 0, receipt: receipt(value.receipt))
    }
    let receipts = resources.receipts.map(receipt)
    var sidecarResources = [(resources.english, UInt32(2)), (resources.emoji, UInt32(3))]
    sidecarResources.append(contentsOf: resources.undownloadedExtensions.map {
        ($0, UInt32(LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION))
    })
    if includeWubi86 && resources.supportsVersionedABI {
        sidecarResources.append((resources.wubi86, UInt32(LX_RESOURCE_KIND_WUBI86)))
        sidecarResources.append(contentsOf: excludedOfficialExtensions.map {
            ($0, UInt32(LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION))
        })
    }
    let sidecars = sidecarResources.compactMap { resource, role in
        resource.map { LxHostSidecarV1(resource_id: text($0.id), path: text($0.url.path), role: role, _pad: 0) }
    }
    return ids.withUnsafeBufferPointer { ids in
        imported.withUnsafeBufferPointer { imported in
            receipts.withUnsafeBufferPointer { receipts in
                sidecars.withUnsafeBufferPointer { sidecars in
                    var raw = LxHostDistributionV1(size: UInt32(MemoryLayout<LxHostDistributionV1>.size), version: 1,
                        distribution_root: text(resources.root.path), manifest_bytes: bytes(resources.manifest),
                        active_release_id: text(resources.activeReleaseID), previous_release_id: text(resources.previousReleaseID),
                        imported_selection_ids: LxHostByteArrayV1(ptr: ids.baseAddress, count: UInt32(ids.count), _pad: 0),
                        imported: imported.baseAddress, imported_count: UInt32(imported.count), imported_pad: 0,
                        receipts: receipts.baseAddress, receipts_count: UInt32(receipts.count), receipts_pad: 0,
                        sidecars: sidecars.baseAddress, sidecars_count: UInt32(sidecars.count), sidecars_pad: 0)
                    return body(&raw)
                }
            }
        }
    }
}
