// Installs a dictionary release built by distribution/release.py from a local directory, with the
// same checks, receipts and activation as a download. Restart Lingxi afterwards to load it.
//
// Usage: lingxi-install-dictionaries RELEASE_DIR [CONFIGURATION_DIR]
import Foundation
import HostSupport
import LingxiDictionaryStorage
import RustHostBridgeFFI

func install(from source: URL, configuration: URL) throws {
    let files = FileManager.default
    let root = configuration.appendingPathComponent("dict", isDirectory: true).resolvingSymlinksInPath()
    let release = try DictionaryRelease.decodeManifest(Data(contentsOf: source.appendingPathComponent("manifest.json")))
    let optional = Set(release.optionalResources.map(\.id))
    let ids = release.expectedResourceIDs(wanted: optional)

    let stage = root.appendingPathComponent("staging/\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: stage, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: stage) }
    for resource in release.resources where ids.contains(resource.id) {
        try files.copyItem(at: source.appendingPathComponent(resource.filename),
                           to: stage.appendingPathComponent(resource.filename))
    }

    let installation = DictionaryInstallation(root: root)
    let prepared = try installation.prepare(stage: stage, release: release, resourceIDs: ids,
                                            capabilities: MacDictionaryCapabilities.supported)
    try installation.finalize(prepared, validateResource: RustFFIBackend.validateDictionaryResource,
                              validateRelease: RustFFIBackend.validateDictionaryRelease)
    try installation.activate(prepared)
    try installation.recordWantedResourceIDs(optional)

    print("active: \(try installation.activeReleaseID() ?? "none"), previous: \(try installation.previous()?.release.releaseID ?? "none")")
    print("installed: \(ids.sorted().joined(separator: ", "))")
}

let arguments = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0, isDirectory: true) }
guard let source = arguments.first, arguments.count <= 2 else {
    FileHandle.standardError.write(Data("usage: lingxi-install-dictionaries RELEASE_DIR [CONFIGURATION_DIR]\n".utf8))
    exit(2)
}
do {
    try install(from: source,
                configuration: arguments.count == 2 ? arguments[1] : LingxiConfigurationStore.shared.directoryURL)
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription) (\(error))\n".utf8))
    exit(1)
}
