import Foundation
import HostSupport
import LingxiDictionaryStorage

public enum HarnessError: Error { case noServer, noRequest(String) }

/// `synthetic-v3` behind the shared distribution HTTP fixture, plus an empty configuration directory.
@MainActor
public final class DictionaryChannelHarness {
    public let publishedID = "2026.12.22.3"
    public let directory: URL
    public let channel: URL
    private let process = Process()
    private var root: URL { directory.appendingPathComponent("config/dict") }
    public var configurationDirectory: URL { directory.appendingPathComponent("config") }
    private var control: URL { directory.appendingPathComponent("control") }
    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../..").standardizedFileURL

    public init() throws {
        let files = FileManager.default
        directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let served = directory.appendingPathComponent("served")
        for folder in [served, directory.appendingPathComponent("config/dict/staging"),
                       directory.appendingPathComponent("control/hold")] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try files.copyItem(at: Self.repository.appendingPathComponent("distribution/fixtures/synthetic-v3/release"),
                           to: served.appendingPathComponent("release"))
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3",
            Self.repository.appendingPathComponent("apple/shared/Tests/LingxiDictionaryDistributionTests/http_fixture.py").path,
            served.path, "normal", directory.appendingPathComponent("control").path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var bytes = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty, byte != Data([10]) { bytes.append(byte) }
        guard let port = String(data: bytes, encoding: .utf8).flatMap(Int.init) else { throw HarnessError.noServer }
        channel = URL(string: "http://127.0.0.1:\(port)/channel.json")!
    }

    public func remove() {
        process.terminate()
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Installs and activates the required set, as `releaseID` or under the published ID.
    public func install(releaseID: String?) throws {
        let stage = root.appendingPathComponent("staging/seed")
        try FileManager.default.copyItem(at: directory.appendingPathComponent("served/release"), to: stage)
        var release = try DictionaryRelease.decodeManifest(Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.releaseID = releaseID ?? release.releaseID
        release.resources = release.resources.map {
            var resource = $0
            resource.version = release.releaseID
            resource.url = channel.deletingLastPathComponent().appendingPathComponent(resource.filename)
            return resource
        }
        let installation = DictionaryInstallation(root: root)
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: release.requiredResourceIDs,
                                                 capabilities: DictionaryCatalog.supportedCapabilities)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
    }

    public func start(_ coordinator: DictionaryUpdateCoordinator, channel: URL?) {
        coordinator.start(configurationDirectory: directory.appendingPathComponent("config"), channelURL: channel,
                          validateResource: { _, _, _ in }, validate: { _ in })
    }

    /// Publishes a new release without a table and the files only that table needs. A published
    /// release never changes, and the server's ETag is its ID, so this needs an ID of its own.
    public func publish(_ releaseID: String, withoutTable id: String) throws {
        let file = directory.appendingPathComponent("served/release/manifest.json")
        var release = try DictionaryRelease.decodeManifest(Data(contentsOf: file))
        release.releaseID = releaseID
        release.resources.removeAll { $0.id == id || $0.id == "\(id)-metadata" || $0.id == "\(id)-notice" }
        release.resources = release.resources.map {
            var resource = $0
            resource.version = releaseID
            return resource
        }
        try JSONEncoder().encode(release).write(to: file)
    }

    public func activeReleaseID() throws -> String? { try DictionaryInstallation(root: root).activeReleaseID() }
    /// Answers requests for this file with an error until `heal`.
    public func fail(_ name: String) throws {
        let folder = control.appendingPathComponent("fail")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("interrupt".utf8).write(to: folder.appendingPathComponent(name))
    }
    public func heal(_ name: String) { try? FileManager.default.removeItem(at: control.appendingPathComponent("fail/\(name)")) }
    public func hold(_ name: String) throws { try Data().write(to: control.appendingPathComponent("hold/\(name)")) }
    public func unhold(_ name: String) { try? FileManager.default.removeItem(at: control.appendingPathComponent("hold/\(name)")) }

    public func requested(_ name: String) -> Bool {
        let log = (try? String(contentsOf: control.appendingPathComponent("requests.log"), encoding: .utf8)) ?? ""
        return log.split(separator: "\n").contains(Substring(name))
    }

    public func waitForRequest(_ name: String) async throws {
        for _ in 0..<2_000 {
            if requested(name) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw HarnessError.noRequest(name)
    }
}
