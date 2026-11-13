import Foundation
import Testing
@testable import LingxiDictionaryDistribution

private final class HTTPFixture {
    let process: Process
    let channel: URL
    init(mode: String = "normal") throws {
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("http_fixture.py").path, fixture.path, mode]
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

@Suite("Dictionary HTTP installation")
struct DictionaryServiceTests {
    @Test func firstRunInstallsThenUnchangedCatalogReusesCache() async throws {
        let server = try HTTPFixture()
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validate: { installed in
            guard let base = installed.url(for: "official-base"), try String(contentsOf: base, encoding: .utf8) == "Synthetic licensed test data\n" else {
                throw DictionaryDistributionError.invalid("Actual resource preflight failed")
            }
        })
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .readyToActivate)
        #expect(try DictionaryInstallation(root: root).active() == nil)
        try await service.activatePrepared()
        #expect(await service.snapshot().activeReleaseID == "2026.11.13.1")
        await service.check(manual: true)
        #expect(await service.snapshot().lastHTTPStatus == 304)
        #expect(await service.snapshot().phase == .current)
        let reopened = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validate: { _ in })
        await reopened.check(manual: true)
        #expect(await reopened.snapshot().lastHTTPStatus == 304)
        #expect(await reopened.snapshot().activeReleaseID == "2026.11.13.1")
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
