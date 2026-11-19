import Foundation
import Testing
@testable import LingxiDictionaryDistribution
import LingxiDictionaryStorage

private final class HTTPFixture {
    let process: Process
    let channel: URL
    init(mode: String = "normal", root: URL = fixture) throws {
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("http_fixture.py").path, root.path, mode]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var bytes = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty, byte != Data([10]) { bytes.append(byte) }
        guard let text = String(data: bytes, encoding: .utf8), let port = Int(text) else {
            process.terminate()
            throw DictionaryDistributionError.invalid("HTTP fixture did not start")
        }
        channel = URL(string: "http://127.0.0.1:\(port)/channel.json")!
    }
    deinit { process.terminate(); process.waitUntilExit() }
}

private final class ValidationCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite("Dictionary HTTP installation")
struct DictionaryServiceTests {
    @Test func firstRunInstallsThenUnchangedCatalogReusesCache() async throws {
        let server = try HTTPFixture()
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = ValidationCalls()
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validate: { installed in
            calls.record()
            guard let base = installed.url(for: "official-base"), try String(contentsOf: base, encoding: .utf8) == "Synthetic licensed test data\n" else {
                throw DictionaryDistributionError.invalid("Actual resource preflight failed")
            }
        })
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .readyToActivate)
        #expect(try DictionaryInstallation(root: root).active() == nil)
        #expect(calls.value == 1)
        try await service.activatePrepared()
        #expect(calls.value == 2)
        #expect(await service.snapshot().activeReleaseID == "2026.11.13.1")
        await service.check(manual: true)
        #expect(await service.snapshot().lastHTTPStatus == 304)
        #expect(await service.snapshot().phase == .current)
        let reopened = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validate: { _ in })
        await reopened.check(manual: true)
        #expect(await reopened.snapshot().lastHTTPStatus == 304)
        #expect(await reopened.snapshot().activeReleaseID == "2026.11.13.1")
    }

    @Test func initializedClientUpdatesSurvivesBadDownloadAndRollsBackWithoutReinstallingRejectedVersion() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try HTTPFixture()
        let initial = try DictionaryUpdateService(root: root, channelURL: first.channel, jitter: 0, validate: { _ in })
        await initial.check(manual: true)
        try await initial.activatePrepared()
        let second = try HTTPFixture(root: fixture.deletingLastPathComponent().appendingPathComponent("synthetic-v2"))
        let update = try DictionaryUpdateService(root: root, channelURL: second.channel, jitter: 0, validate: { _ in })
        await update.check(manual: true)
        #expect(await update.snapshot().phase == .available)
        #expect(try DictionaryInstallation(root: root).active()?.release.releaseID == "2026.11.13.1")
        var policy = await update.snapshot().policy
        policy.automaticInstall = true
        try await update.setPolicy(policy)
        await update.check(manual: true)
        #expect(await update.snapshot().lastHTTPStatus == 304)
        #expect(await update.snapshot().phase == .readyToActivate)
        try await update.activatePrepared()
        #expect(await update.snapshot().activeReleaseID == "2026.11.14.1")
        let brokenRoot = root.appendingPathComponent("broken-server")
        try FileManager.default.copyItem(at: fixture.deletingLastPathComponent().appendingPathComponent("synthetic-v2"), to: brokenRoot)
        let manifestURL = brokenRoot.appendingPathComponent("release/manifest.json")
        var broken = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: manifestURL))
        broken.releaseID = "2026.11.15.1"
        broken.resources = broken.resources.map { var resource = $0; resource.version = broken.releaseID; return resource }
        try JSONEncoder().encode(broken).write(to: manifestURL)
        let bad = try HTTPFixture(mode: "bad-file", root: brokenRoot)
        let failed = try DictionaryUpdateService(root: root, channelURL: bad.channel, jitter: 0, validate: { _ in })
        await failed.check(manual: true)
        #expect(await failed.snapshot().phase == .failed)
        #expect(try DictionaryInstallation(root: root).active()?.release.releaseID == "2026.11.14.1")
        try await failed.rollback()
        #expect(await failed.snapshot().activeReleaseID == "2026.11.13.1")
        let reopened = try DictionaryUpdateService(root: root, channelURL: second.channel, jitter: 0, validate: { _ in })
        await reopened.check(manual: true)
        #expect(await reopened.snapshot().phase == .current)
        #expect(await reopened.snapshot().availableReleaseID == nil)
        #expect(try DictionaryInstallation(root: root).blockedReleaseIDs().contains("2026.11.14.1"))
    }

    @Test func rollbackReceiptBindsTwoPreUpgradeReleasesBeforePublishing() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        func install(_ id: String) throws -> InstalledDictionaryRelease {
            let stage = root.appendingPathComponent("staging/\(id)")
            try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
            var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
            release.releaseID = id
            release.resources = release.resources.map { var item = $0; item.version = id; return item }
            let installed = try installation.prepare(stage: stage, release: release, capabilities: DictionaryUpdateService.capabilities)
            try installation.finalize(installed, validateRelease: { _ in })
            try installation.activate(installed)
            return installed
        }
        let older = try install("2026.11.12.1")
        let newer = try install("2026.11.13.1")
        #expect(try installation.receipts(forReleaseID: older.release.releaseID).isEmpty == false)
        #expect(try installation.receipts(forReleaseID: newer.release.releaseID).isEmpty == false)
        #expect(try installation.hostResources()?.supportsVersionedABI == true)
        let candidateStage = root.appendingPathComponent("staging/2026.11.14.1")
        try FileManager.default.createDirectory(at: candidateStage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: candidateStage)
        var candidateRelease = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: candidateStage.appendingPathComponent("manifest.json")))
        candidateRelease.releaseID = "2026.11.14.1"
        candidateRelease.resources = candidateRelease.resources.map { var item = $0; item.version = candidateRelease.releaseID; return item }
        let candidate = try installation.prepare(stage: candidateStage, release: candidateRelease, capabilities: DictionaryUpdateService.capabilities)
        try installation.finalize(candidate, validateRelease: { _ in })
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o555)], ofItemAtPath: root.path)
        #expect(throws: (any Error).self) { try installation.activate(candidate) }
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: root.path)
        #expect(try installation.active()?.release.releaseID == newer.release.releaseID)
        #expect(try installation.hostResources()?.base.url == newer.url(for: "official-base"))
        let channel = URL(string: "https://example.invalid/channel.json")!
        let refused = try DictionaryUpdateService(root: root, channelURL: channel, validate: { _ in
            throw DictionaryDistributionError.invalid("rollback preflight rejected")
        })
        await #expect(throws: (any Error).self) { try await refused.rollback() }
        #expect(try installation.hostResources()?.base.url == newer.url(for: "official-base"))
        #expect(try installation.previous()?.release.releaseID == older.release.releaseID)
        let accepted = try DictionaryUpdateService(root: root, channelURL: channel, validate: { installed in
            #expect(installed.release.releaseID == older.release.releaseID)
        })
        try await accepted.rollback()
        let resources = try installation.hostResources()
        let resolved = try #require(resources)
        #expect(resolved.base.url == older.url(for: "official-base"))
        #expect(resolved.supportsVersionedABI)
    }

    @Test func ignoringAnAvailableReleaseImmediatelyClearsItsReminder() async throws {
        let server = try HTTPFixture()
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let stage = root.appendingPathComponent("staging/old")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        var old = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        old.releaseID = "2026.11.12.1"
        old.resources = old.resources.map { var resource = $0; resource.version = old.releaseID; return resource }
        let installation = DictionaryInstallation(root: root)
        try installation.activate(installation.prepare(stage: stage, release: old, capabilities: DictionaryUpdateService.capabilities))
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, validate: { _ in })
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .available)
        var policy = await service.snapshot().policy
        policy.ignoredReleaseID = "2026.11.13.1"
        try await service.setPolicy(policy)
        #expect(await service.snapshot().phase == .current)
        #expect(await service.snapshot().availableReleaseID == nil)
    }

    @Test(arguments: ["bad-manifest", "bad-file"])
    func invalidRemoteDataDoesNotActivateOrMarkSuccess(mode: String) async throws {
        let server = try HTTPFixture(mode: mode)
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validate: { _ in })
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .failed)
        #expect(try DictionaryInstallation(root: root).active() == nil)
        if mode == "bad-manifest" { #expect(await service.snapshot().policy.lastSuccess == nil) }
    }

    @Test func rateLimitAndMissingEndpointAreVisibleFailures() async throws {
        let server = try HTTPFixture(mode: "rate-limit")
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validate: { _ in })
        await service.check(manual: true)
        let policy = await service.snapshot().policy
        #expect(try #require(policy.nextCheck).timeIntervalSince(try #require(policy.lastAttempt)) == 3600)
        let missing = try DictionaryUpdateService(root: root.appendingPathComponent("missing"), channelURL: nil, validate: { _ in })
        await missing.check(manual: true)
        #expect(await missing.snapshot().phase == .failed)
        #expect(await missing.snapshot().message?.contains("channel") == true)
    }

    @Test func concurrentChecksCoalesceAndCancellationLeavesNoActiveVersion() async throws {
        let server = try HTTPFixture(mode: "slow")
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validate: { _ in })
        async let first: Void = service.check(manual: true)
        async let second: Void = service.check(manual: true)
        _ = await (first, second)
        #expect(await service.snapshot().completedChecks == 1)
        let pending = Task { await service.check(manual: true) }
        try await Task.sleep(for: .milliseconds(30))
        await service.cancel()
        await pending.value
        #expect(try DictionaryInstallation(root: root).active() == nil)
    }

    @Test func failedNativePreflightCannotActivateValidHashedFiles() async throws {
        let server = try HTTPFixture()
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, validate: { _ in
            throw DictionaryDistributionError.invalid("Native engine rejected data")
        })
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .failed)
        #expect(try DictionaryInstallation(root: root).active() == nil)
    }
}
