import Foundation
import Testing
@testable import LingxiDictionaryDistribution
import LingxiDictionaryStorage

final class HTTPFixture {
    let process: Process
    let channel: URL
    init(mode: String = "normal", root: URL = fixture, control: URL? = nil) throws {
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("http_fixture.py").path, root.path, mode]
            + (control.map { [$0.path] } ?? [])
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
    enum BaseRepairCase: CaseIterable { case missing, truncated, truncatedWithoutReceipts }

    @Test(arguments: BaseRepairCase.allCases)
    func sameReleaseRepairsBaseAndSidecar(scenario: BaseRepairCase) async throws {
        let truncated = scenario != .missing
        let server = try HTTPFixture()
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let installation = DictionaryInstallation(root: root)
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, validateResource: { _, _, _ in }, validate: { installed in
            let base = try #require(installed.url(kind: "base"))
            #expect(try String(contentsOf: base, encoding: .utf8) == "Synthetic licensed test data\n")
            let sidecar = try #require(installed.url(kind: "english"))
            #expect(try Data(contentsOf: sidecar) == Data(contentsOf: fixture.appendingPathComponent("release/english-words.tsv")))
        })
        await service.check(manual: true)
        try await service.activatePrepared()
        let installed = try #require(try installation.active())
        let base = try #require(installed.url(kind: "base"))
        let pointerURL = root.appendingPathComponent("active.json")
        let pointer = try Data(contentsOf: pointerURL)
        let index = root.appendingPathComponent("receipts.json")
        let receipts = try Data(contentsOf: index)
        let original = try Data(contentsOf: base)
        let sidecar = try #require(installed.url(kind: "english"))
        let originalSidecar = try Data(contentsOf: sidecar)
        let damaged = original.prefix(3)
        if truncated {
            try files.removeItem(at: index)
            try damaged.write(to: base)
            try damaged.write(to: sidecar)
        } else {
            try files.removeItem(at: base)
            try files.removeItem(at: sidecar)
        }
        #expect(try installation.hostResources()?.activeReleaseID == (truncated ? installed.release.releaseID : nil))
        #expect(try installation.hostResources(verifyBaseManifest: true)?.activeReleaseID == nil)
        await service.check(manual: true)
        #expect(await service.snapshot().lastHTTPStatus == 304)
        #expect(await service.snapshot().phase == .available)
        await service.installAvailable()
        let snapshot = await service.snapshot()
        try #require(snapshot.phase == .readyToActivate, "\(snapshot.message ?? "")")
        func checkPriorFiles() throws {
            for file in [base, sidecar] {
                if truncated { #expect(try Data(contentsOf: file) == damaged) }
                else { #expect(!files.fileExists(atPath: file.path)) }
            }
        }
        try checkPriorFiles()
        if scenario == .truncatedWithoutReceipts {
            #expect(!files.fileExists(atPath: index.path))
        } else {
            let priorIndex = truncated ? receipts : Data("[]".utf8)
            try priorIndex.write(to: index, options: .atomic)
            try files.setAttributes([.immutable: true], ofItemAtPath: index.path)
            defer { try? files.setAttributes([.immutable: false], ofItemAtPath: index.path) }
            await #expect(throws: (any Error).self) { try await service.activatePrepared() }
            try checkPriorFiles()
            #expect(try Data(contentsOf: index) == priorIndex)
            #expect(try Data(contentsOf: pointerURL) == pointer)
        }
        try await service.activatePrepared()
        let projected = try #require(try installation.hostResources(verifyBaseManifest: true))
        #expect(projected.base.url == base)
        #expect(projected.supportsVersionedABI)
        #expect(try Data(contentsOf: base) == original)
        #expect(try Data(contentsOf: sidecar) == originalSidecar)
        #expect(projected.english?.url == sidecar)
        #expect(try Data(contentsOf: pointerURL) == pointer)
        #expect(try installation.active()?.release == installed.release)
        #expect(try installation.previous() == nil)
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .current)
    }

    enum OptionalDamage: CaseIterable { case missingEnglish, corruptEnglish, malformedDomainReceipt }

    @Test(arguments: OptionalDamage.allCases)
    func optionalDamageOffersSameReleaseWithoutDisablingBase(damage: OptionalDamage) async throws {
        let files = FileManager.default
        let server = try HTTPFixture()
        let root = try temporaryRoot()
        defer { try? files.removeItem(at: root) }
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel,
            validateResource: { _, _, _ in }, validate: { _ in })
        let installation = DictionaryInstallation(root: root)
        await service.check()
        try await service.activatePrepared()
        let installed = try #require(try installation.active())
        let english = try #require(installed.url(kind: "english"))
        let original = try Data(contentsOf: english)
        let index = root.appendingPathComponent("receipts.json")
        switch damage {
        case .missingEnglish: try files.removeItem(at: english)
        case .corruptEnglish: try Data(repeating: 0, count: original.count).write(to: english)
        case .malformedDomainReceipt:
            var entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
            entries["\(installed.release.releaseID)/official-domain"] = "invalid receipt"
            try JSONSerialization.data(withJSONObject: entries).write(to: index, options: .atomic)
        }
        let priorIndex = try Data(contentsOf: index)
        let runtime = try #require(try installation.hostResources())
        #expect(runtime.activeReleaseID == installed.release.releaseID)
        #expect(runtime.base.url == installed.url(kind: "base"))
        if damage == .missingEnglish { #expect(runtime.english == nil) }
        if damage == .malformedDomainReceipt { #expect(runtime.extensions.isEmpty) }
        var policy = await service.snapshot().policy
        policy.nextCheck = .distantPast
        policy.automaticInstall = damage == .malformedDomainReceipt
        try await service.setPolicy(policy)
        await service.check()
        #expect(try Data(contentsOf: index) == priorIndex)
        if damage == .malformedDomainReceipt {
            try #require(await service.snapshot().phase == .readyToActivate)
            await #expect(throws: (any Error).self) { try await service.activatePrepared() }
        }
        let offer = await service.snapshot()
        try #require(offer.phase == .available && offer.availableReleaseID == installed.release.releaseID)
        #expect(try Data(contentsOf: index) == priorIndex)
        await service.installAvailable()
        try await service.activatePrepared()
        let repaired = try #require(try installation.hostResources())
        #expect(repaired.english?.url == english)
        #expect(try Data(contentsOf: english) == original)
        #expect(repaired.extensions.map(\.id) == ["official-domain"])
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .current)
    }

    @Test(arguments: [255, 256, 257])
    func activationEnforcesNativeLexiconBudget(officialCount: Int) async throws {
        let files = FileManager.default
        let root = try temporaryRoot()
        defer { try? files.removeItem(at: root) }
        let source = root.appendingPathComponent("server")
        try files.copyItem(at: fixture, to: source)
        let releaseDirectory = source.appendingPathComponent("release")
        let manifest = releaseDirectory.appendingPathComponent("manifest.json")
        var release = try DictionaryRelease.decodeManifest(Data(contentsOf: manifest))
        let template = try #require(release.resources.first { $0.kind == "extension" })
        let count = release.resources.filter { ["base", "extension"].contains($0.kind) }.count
        for i in count..<officialCount {
            var extra = template
            extra.id = "domain-\(i)"
            extra.filename = "domain-\(i).lx"
            try files.linkItem(at: releaseDirectory.appendingPathComponent(template.filename), to: releaseDirectory.appendingPathComponent(extra.filename))
            release.resources.append(extra)
            // Required, so all of them are installed and count against the budget.
            release.defaultResourceIDs.append(extra.id)
        }
        try JSONEncoder().encode(release).write(to: manifest)
        let server = try HTTPFixture(root: source)
        let installation = DictionaryInstallation(root: root)
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, validateResource: { _, _, _ in }, validate: { _ in })
        await service.check(manual: true)
        if officialCount == 257 {
            #expect(await service.snapshot().phase == .failed)
            #expect(await service.snapshot().message == "词库服务器返回的数据无法识别。")
            #expect(try installation.activeReleaseID() == nil)
            return
        }
        #expect(await service.snapshot().phase == .readyToActivate)
        // Selection changed after preflight; the final count must include this import.
        let path = "extensions/imported/user.lx"
        let file = root.appendingPathComponent(path)
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: releaseDirectory.appendingPathComponent(template.filename), to: file)
        let record = try installation.backfillUserImport(id: "user", kind: "extension", relativePath: path) { _, _ in
            DictionaryImportValidation(formatVersion: 1, entryCount: 1)
        }
        let selected = DictionarySelectionState(enabledExtensionIDs: [record.id])
        try installation.setSelection(selected)
        if officialCount == 255 {
            try await service.activatePrepared()
            #expect(try installation.hostResources()?.extensions.count == 255)
            return
        }
        do {
            try await service.activatePrepared()
            Issue.record("more than 256 dictionaries were activated")
        } catch { #expect(DictionaryUserMessage.text(for: error) == "启用的词库超过 256 个，请先停用一部分。") }
        #expect(try installation.activeReleaseID() == nil)
        try installation.setSelection(DictionarySelectionState())
        try await service.activatePrepared()
        #expect(try installation.hostResources()?.extensions.count == 255)
        #expect(throws: (any Error).self) { try installation.setSelection(selected) }
        #expect(try installation.selection().enabledExtensionIDs.isEmpty)
    }
    @Test func oversizedWireManifestCannotReplaceActiveDictionary() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try HTTPFixture()
        let original = try DictionaryUpdateService(root: root, channelURL: first.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        await original.check(manual: true)
        try await original.activatePrepared()
        let active = root.appendingPathComponent("active.json")
        let pointer = try Data(contentsOf: active)
        let server = try HTTPFixture(mode: "oversize-manifest", root: fixture.deletingLastPathComponent().appendingPathComponent("synthetic-v2"))
        let update = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        await update.check(manual: true)
        #expect(await update.snapshot().message == "词库服务器返回的数据无法识别。")
        #expect(try Data(contentsOf: active) == pointer)
    }

    @Test func firstRunInstallsThenUnchangedCatalogReusesCache() async throws {
        let server = try HTTPFixture()
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = ValidationCalls()
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { installed in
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
        let reopened = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        await reopened.check(manual: true)
        #expect(await reopened.snapshot().lastHTTPStatus == 304)
        #expect(await reopened.snapshot().activeReleaseID == "2026.11.13.1")
    }

    @Test func initializedClientUpdatesSurvivesBadDownloadAndRollsBackWithoutReinstallingRejectedVersion() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try HTTPFixture()
        let initial = try DictionaryUpdateService(root: root, channelURL: first.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        await initial.check(manual: true)
        try await initial.activatePrepared()
        let second = try HTTPFixture(root: fixture.deletingLastPathComponent().appendingPathComponent("synthetic-v2"))
        let update = try DictionaryUpdateService(root: root, channelURL: second.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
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
        let failed = try DictionaryUpdateService(root: root, channelURL: bad.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        await failed.check(manual: true)
        #expect(await failed.snapshot().phase == .failed)
        #expect(try DictionaryInstallation(root: root).active()?.release.releaseID == "2026.11.14.1")
        try await failed.rollback()
        #expect(await failed.snapshot().activeReleaseID == "2026.11.13.1")
        let reopened = try DictionaryUpdateService(root: root, channelURL: second.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        await reopened.check(manual: true)
        #expect(await reopened.snapshot().phase == .current)
        #expect(await reopened.snapshot().availableReleaseID == nil)
        #expect(try DictionaryInstallation(root: root).blockedReleaseIDs().contains("2026.11.14.1"))
    }

    @Test func withdrawalReturnsToTheOlderReleaseAndTheOnlyReleaseKeepsWorking() async throws {
        let first = "2026.11.13.1", second = "2026.11.14.1"
        let files = FileManager.default
        let served = try temporaryRoot().appendingPathComponent("served"), root = try temporaryRoot(), empty = try temporaryRoot()
        defer { for url in [served.deletingLastPathComponent(), root, empty] { try? files.removeItem(at: url) } }
        try files.copyItem(at: fixture, to: served)
        let manifestURL = served.appendingPathComponent("release/manifest.json")
        let original = try Data(contentsOf: manifestURL)
        func withdraw(_ id: String) throws {
            try JSONEncoder().encode([id]).write(to: served.appendingPathComponent("withdrawn.json"))
        }
        let server = try HTTPFixture(root: served)
        func service(_ root: URL) throws -> DictionaryUpdateService {
            try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        }
        let updates = try service(root)
        await updates.check(manual: true)
        try await updates.activatePrepared()
        var newer = try JSONDecoder().decode(DictionaryRelease.self, from: original)
        newer.releaseID = second
        newer.resources = newer.resources.map { var item = $0; item.version = second; return item }
        try JSONEncoder().encode(newer).write(to: manifestURL)
        await updates.check(manual: true)
        await updates.installAvailable()
        try await updates.activatePrepared()
        #expect(await updates.snapshot().activeReleaseID == second)

        try withdraw(second)
        try original.write(to: manifestURL)
        await updates.check(manual: true)
        #expect(await updates.snapshot().activeWithdrawn)
        #expect(await updates.snapshot().phase == .available)
        #expect(await updates.snapshot().availableReleaseID == first)
        await updates.installAvailable()
        try await updates.activatePrepared()
        await updates.check(manual: true)
        #expect(await updates.snapshot().phase == .current)
        #expect(await updates.snapshot().activeReleaseID == first)
        #expect(await updates.snapshot().activeWithdrawn == false)

        try withdraw(first)
        await updates.check(manual: true)
        #expect(await updates.snapshot().message == "已安装的词库版本已被撤回，暂时没有可替换的版本。")
        #expect(try DictionaryInstallation(root: root).active()?.release.releaseID == first)

        let fresh = try service(empty)
        await fresh.check(manual: true)
        #expect(await fresh.snapshot().message == "暂时没有可用的词库版本，请稍后重试。")
        #expect(await fresh.snapshot().activeReleaseID == nil)
    }

    @Test func aFirstInstallCutShortStartsAgainAtTheNextLaunch() async throws {
        let files = FileManager.default
        let root = try temporaryRoot()
        defer { try? files.removeItem(at: root) }
        let server = try HTTPFixture(root: fixture)
        func launch() throws -> DictionaryUpdateService {
            try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        }
        // The process ends after the check was recorded and before anything was activated.
        await (try launch()).check()
        #expect(try DictionaryInstallation(root: root).activeReleaseID() == nil)
        let leftover = root.appendingPathComponent("staging/\(UUID().uuidString)")
        let importing = root.appendingPathComponent("staging/import-base")
        for url in [leftover, importing] { try files.createDirectory(at: url, withIntermediateDirectories: true) }

        let relaunched = try launch()
        #expect(!files.fileExists(atPath: leftover.path))
        #expect(files.fileExists(atPath: importing.path))
        await relaunched.check()
        #expect(await relaunched.snapshot().completedChecks == 1)
        #expect(await relaunched.snapshot().phase == .readyToActivate)
        try await relaunched.activatePrepared()

        // Once something is installed the normal day applies again.
        let installed = try launch()
        await installed.check()
        #expect(await installed.snapshot().completedChecks == 0)
    }

    @Test func aRelaunchDoesNotShortenTheWaitAfterAFailure() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let policy: [String: Any] = ["automaticChecks": true, "automaticInstall": false, "failureCount": 1,
                                     "nextCheck": Date().addingTimeInterval(300).timeIntervalSinceReferenceDate]
        try JSONSerialization.data(withJSONObject: ["policy": policy]).write(to: root.appendingPathComponent("update-state.json"))
        let server = try HTTPFixture(root: fixture)
        let updates = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        await updates.check()
        #expect(await updates.snapshot().phase == .idle)
        #expect(await updates.snapshot().completedChecks == 0)
    }

    private func prepare(_ id: String, in installation: DictionaryInstallation) throws -> InstalledDictionaryRelease {
        let stage = installation.root.appendingPathComponent("staging/\(id)")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.releaseID = id
        release.resources = release.resources.map { var item = $0; item.version = id; return item }
        return try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryUpdateService.capabilities)
    }

    @Test(arguments: ["missing-file", "malformed-receipt", "native-rejected"])
    func damagedCurrentExtensionAllowsReplacement(mode: String) throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let current = try prepare("2026.11.13.1", in: installation)
        let target = try prepare("2026.11.14.1", in: installation)
        try installation.finalize(current) { _, _ in }; try installation.activate(current)
        let indexURL = root.appendingPathComponent("receipts.json")
        func readIndex() throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as? [String: Any])
        }
        var index = try readIndex()
        let baseKey = "\(current.release.releaseID)/official-base"
        let domainKey = "\(current.release.releaseID)/official-domain"
        var base = try #require(index[baseKey] as? [String: Any])
        base["preservationMarker"] = "original receipt"
        index[baseKey] = base
        switch mode {
        case "missing-file": try FileManager.default.removeItem(at: #require(current.url(for: "official-domain")))
        case "malformed-receipt": index[domainKey] = "invalid receipt"
        default: index.removeValue(forKey: domainKey)
        }
        try JSONSerialization.data(withJSONObject: index).write(to: indexURL)
        let calls = ValidationCalls()
        let validate: DictionaryResourceValidator = { _, resource, installed in
            #expect(resource.id == "official-domain" && installed.release.releaseID == current.release.releaseID)
            calls.record()
            throw DictionaryDistributionError.invalid("native parser rejected extension")
        }
        try installation.finalize(target, validateResource: validate, validateRelease: { _ in })
        #expect(calls.value == (mode == "native-rejected" ? 1 : 0))
        let published = try readIndex()
        #expect((published[baseKey] as? [String: Any])?["preservationMarker"] as? String == "original receipt")
        if mode == "malformed-receipt" { #expect(published[domainKey] as? String == "invalid receipt") }
        if mode == "native-rejected" { #expect(published[domainKey] == nil) }
        let resolved = try #require(try installation.hostResources())
        #expect(resolved.base.url == current.url(for: "official-base"))
        #expect(resolved.extensions.isEmpty)
        let diagnostics = try installation.backfillReceipts { file, resource in try validate(file, resource, current) }
        #expect(diagnostics.count == 1 && diagnostics[0].contains("official-domain"))
        try installation.activate(target)
        #expect(try installation.hostResources()?.extensions.map(\.id) == ["official-domain"])
    }

    @Test(arguments: [false, true])
    func missingActiveBaseDoesNotBlockRecovery(rollback: Bool) throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let previous = try prepare("2026.11.12.1", in: installation)
        let current = try prepare("2026.11.13.1", in: installation)
        for release in [previous, current] {
            try installation.finalize(release) { _, _ in }
            try installation.activate(release)
        }
        try FileManager.default.removeItem(at: #require(current.url(for: "official-base")))
        let target: InstalledDictionaryRelease
        if rollback {
            target = try installation.rollback(validateResource: { _, _, _ in }) { _ in }
            #expect(target.release.releaseID == previous.release.releaseID)
        } else {
            target = try prepare("2026.11.14.1", in: installation)
            try installation.finalize(target) { _, _ in }
            try installation.activate(target)
        }
        #expect(try installation.active()?.release.releaseID == target.release.releaseID)
        let resources = try #require(try installation.hostResources())
        #expect(resources.supportsVersionedABI)
        #expect(resources.base.url == target.url(for: "official-base"))
    }

    @Test(arguments: [false, true])
    func updateServiceRecoversFromMissingActiveManifest(rollback: Bool) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let previous = try prepare("2026.11.11.1", in: installation)
        let outgoing = try prepare("2026.11.12.1", in: installation)
        for release in [previous, outgoing] {
            try installation.finalize(release) { _, _ in }
            try installation.activate(release)
        }
        let oldReceipts = try installation.receipts()
        try FileManager.default.removeItem(at: outgoing.directory.appendingPathComponent("manifest.json"))
        let server = try HTTPFixture()
        let calls = ValidationCalls()
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel,
            validateResource: { _, _, _ in }, validate: { _ in calls.record() })
        #expect(await service.snapshot().activeReleaseID == outgoing.release.releaseID)
        if rollback {
            try await service.rollback()
        } else {
            await service.check(manual: true)
            #expect(await service.snapshot().phase == .available)
            await service.installAvailable()
            try await service.activatePrepared()
        }
        let expected = rollback ? previous.release.releaseID : "2026.11.13.1"
        #expect(calls.value == (rollback ? 1 : 2))
        #expect(await service.snapshot().activeReleaseID == expected)
        #expect(try installation.active()?.release.releaseID == expected)
        #expect(try installation.hostResources()?.supportsVersionedABI == true)
        #expect(try installation.receipts(forReleaseID: outgoing.release.releaseID) == oldReceipts)
    }

    enum ReceiptDamage: CaseIterable { case brokenIndex, missingIdentity, wrongDigest }

    @Test(arguments: [true, false])
    func automaticPreparationCannotReplaceMalformedIndex(firstInstall: Bool) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        if !firstInstall {
            let previous = try prepare("2026.11.12.1", in: installation)
            try installation.finalize(previous) { _, _ in }
            try installation.activate(previous)
        }
        let activeID = try installation.activeReleaseID()
        let index = root.appendingPathComponent("receipts.json")
        let malformed = Data("{broken".utf8)
        try malformed.write(to: index, options: .atomic)
        let server = try HTTPFixture()
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel,
            validateResource: { _, _, _ in }, validate: { _ in })
        var policy = await service.snapshot().policy
        policy.automaticInstall = true
        try await service.setPolicy(policy)
        await service.check()
        try #require(await service.snapshot().phase == .available)
        #expect(try Data(contentsOf: index) == malformed)
        #expect(try installation.activeReleaseID() == activeID)
        await service.installAvailable()
        try await service.activatePrepared()
        #expect(try installation.hostResources()?.activeReleaseID == "2026.11.13.1")
    }

    @Test(arguments: ReceiptDamage.allCases)
    func dueAutomaticInstallRequiresExplicitReinstallForMalformedReceipt(damage: ReceiptDamage) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try HTTPFixture()
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel,
            validateResource: { _, _, _ in }, validate: { _ in })
        let installation = DictionaryInstallation(root: root)
        await service.check()
        try await service.activatePrepared()
        let installed = try #require(try installation.active())
        let index = root.appendingPathComponent("receipts.json")
        let pointer = root.appendingPathComponent("active.json")
        let oldPointer = try Data(contentsOf: pointer)
        let malformed: Data
        if damage == .brokenIndex { malformed = Data("{broken".utf8) }
        else {
            let base = try #require(installed.release.resources.first { $0.kind == "base" })
            let key = "\(installed.release.releaseID)/\(base.id)"
            var entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: [String: Any]])
            if damage == .missingIdentity { entries[key]?.removeValue(forKey: "file_identity") }
            else { entries[key]?["sha256"] = String(repeating: "0", count: 64) }
            malformed = try JSONSerialization.data(withJSONObject: entries)
        }
        try malformed.write(to: index, options: .atomic)
        var policy = await service.snapshot().policy
        policy.automaticInstall = true
        policy.nextCheck = .distantPast
        try await service.setPolicy(policy)
        await service.check()
        try #require(await service.snapshot().phase == .readyToActivate)
        #expect(try Data(contentsOf: index) == malformed)
        await #expect(throws: (any Error).self) { try await service.activatePrepared() }
        #expect(try Data(contentsOf: index) == malformed)
        #expect(try Data(contentsOf: pointer) == oldPointer)
        #expect(try installation.hostResources()?.activeReleaseID == nil)
        try #require(await service.snapshot().phase == .available)

        await service.installAvailable()
        try #require(await service.snapshot().phase == .readyToActivate)
        try await service.activatePrepared()
        #expect(try installation.hostResources()?.activeReleaseID == installed.release.releaseID)
        #expect(try Data(contentsOf: pointer) == oldPointer)
    }

    @Test(arguments: [true, false], ReceiptDamage.allCases)
    func malformedReceiptIndexRecoversOnReinstallOrRollback(rollback: Bool, damage: ReceiptDamage) async throws {
        let malformedEntry = damage != .brokenIndex
        let files = FileManager.default
        let root = try temporaryRoot()
        defer { try? files.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let server = try HTTPFixture()
        let refuseValidation = root.appendingPathComponent("refuse-validation")
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel,
            validateResource: { _, _, _ in }, validate: { _ in
                if FileManager.default.fileExists(atPath: refuseValidation.path) { throw DictionaryDistributionError.invalid("native rejection") }
            })
        if rollback {
            let previous = try prepare("2026.11.12.1", in: installation)
            try installation.finalize(previous) { _, _ in }
            try installation.activate(previous)
        }
        await service.check(manual: true)
        if rollback { await service.installAvailable() }
        try await service.activatePrepared()
        let current = try #require(try installation.active())
        let target = try #require(rollback ? installation.previous() : current)
        let index = root.appendingPathComponent("receipts.json")
        let pointer = root.appendingPathComponent("active.json")
        let oldPointer = try Data(contentsOf: pointer)
        let base = try #require(target.release.resources.first { $0.kind == "base" })
        let key = "\(target.release.releaseID)/\(base.id)"
        var entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: [String: Any]])
        let malformed: Data
        if malformedEntry {
            if damage == .missingIdentity { entries[key]?.removeValue(forKey: "file_identity") }
            else { entries[key]?["sha256"] = String(repeating: "0", count: 64) }
            let companion = try #require(target.release.resources.first { $0.kind == "english" })
            entries["\(target.release.releaseID)/\(companion.id)"]?["future_field"] = "preserve me"
            malformed = try JSONSerialization.data(withJSONObject: entries)
        } else { malformed = Data("{broken".utf8) }
        try malformed.write(to: index, options: .atomic)
        let expectedActive = rollback && malformedEntry ? current.release.releaseID : nil
        #expect(try installation.hostResources()?.activeReleaseID == expectedActive)
        let damaged = Data([0])
        if !rollback {
            #expect(throws: (any Error).self) { try installation.backfillReceipts { _, _ in } }
            #expect(try Data(contentsOf: index) == malformed)
            if malformedEntry { try damaged.write(to: target.url(resource: base)) }
            await service.check(manual: true)
            try #require(await service.snapshot().phase == .available)
            await service.installAvailable()
            try #require(await service.snapshot().phase == .readyToActivate)
            #expect(try Data(contentsOf: index) == malformed)
        }
        func recover() async throws {
            if rollback { try await service.rollback() } else { try await service.activatePrepared() }
        }
        // Neither a failed native check nor a failed commit can publish this recovery.
        try Data().write(to: refuseValidation)
        await #expect(throws: (any Error).self) { try await recover() }
        #expect(try Data(contentsOf: index) == malformed)
        #expect(try Data(contentsOf: pointer) == oldPointer)
        try files.removeItem(at: refuseValidation)
        let locked = rollback ? pointer : index
        try files.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        do {
            defer { try? files.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
            await #expect(throws: (any Error).self) { try await recover() }
            #expect(try Data(contentsOf: index) == malformed)
            #expect(try Data(contentsOf: pointer) == oldPointer)
            #expect(try installation.hostResources()?.activeReleaseID == expectedActive)
            if !rollback && malformedEntry { #expect(try Data(contentsOf: target.url(resource: base)) == damaged) }
        }
        // Retry the prepared activation directly, without another download.
        try await recover()
        if malformedEntry {
            var published = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: [String: Any]])
            #expect(published.removeValue(forKey: key)?["file_identity"] != nil)
            entries.removeValue(forKey: key)
            #expect(NSDictionary(dictionary: published).isEqual(to: entries))
        }
        let projection = try #require(try installation.hostResources())
        #expect(projection.supportsVersionedABI)
        #expect(projection.activeReleaseID == target.release.releaseID)
        #expect(projection.english?.url == target.url(kind: "english"))
        #expect(try installation.receipts().count == target.release.resources.count)
        if rollback {
            #expect(try installation.blockedReleaseIDs() == [current.release.releaseID])
            #expect(try installation.receipts(forReleaseID: current.release.releaseID).count == current.release.resources.count)
        } else { #expect(try Data(contentsOf: pointer) == oldPointer) }
    }

    @Test(arguments: [true, false])
    func rollbackRejectsInvalidTargetBeforePublishing(emptyResources: Bool) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let previous = try prepare("2026.11.11.1", in: installation)
        let outgoing = try prepare("2026.11.12.1", in: installation)
        for release in [previous, outgoing] {
            try installation.finalize(release) { _, _ in }
            try installation.activate(release)
        }
        try FileManager.default.removeItem(at: outgoing.directory.appendingPathComponent("manifest.json"))
        var supported = DictionaryUpdateService.capabilities
        if emptyResources {
            var manifest = previous.release
            manifest.resources = []
            try JSONEncoder().encode(manifest).write(to: previous.directory.appendingPathComponent("manifest.json"))
        } else {
            supported.removeValue(forKey: "lx")
        }
        let stateURL = root.appendingPathComponent("active.json")
        let receiptsURL = root.appendingPathComponent("receipts.json")
        let state = try Data(contentsOf: stateURL)
        let receipts = try Data(contentsOf: receiptsURL)
        let calls = ValidationCalls()
        let service = try DictionaryUpdateService(root: root, channelURL: nil, capabilities: supported,
            validateResource: { _, _, _ in calls.record() }, validate: { _ in calls.record() })
        await #expect(throws: (any Error).self) { try await service.rollback() }
        #expect(calls.value == 0)
        #expect(try Data(contentsOf: stateURL) == state)
        #expect(try Data(contentsOf: receiptsURL) == receipts)
    }

    @Test func sameOfferedReleaseWithMissingActiveManifestReportsFailure() async throws {
        let server = try HTTPFixture()
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let current = try prepare("2026.11.13.1", in: installation)
        try installation.finalize(current) { _, _ in }
        try installation.activate(current)
        try FileManager.default.removeItem(at: current.directory.appendingPathComponent("manifest.json"))
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel,
            validateResource: { _, _, _ in }, validate: { _ in })
        await service.check(manual: true)
        let snapshot = await service.snapshot()
        #expect(snapshot.phase == .failed)
        #expect(snapshot.message == "已安装的词库信息无法读取，请回退或重新安装。")
        #expect(snapshot.activeReleaseID == current.release.releaseID)
    }

    @Test func malformedActiveStateCannotPublishReceiptsOrStartService() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let target = try prepare("2026.11.12.1", in: installation)
        try Data("{broken".utf8).write(to: root.appendingPathComponent("active.json"))
        #expect(throws: (any Error).self) { try installation.finalize(target) { _, _ in } }
        #expect(try installation.receipts(forReleaseID: target.release.releaseID).isEmpty)
        #expect(throws: (any Error).self) {
            try DictionaryUpdateService(root: root, channelURL: nil, validateResource: { _, _, _ in }, validate: { _ in })
        }
    }

    @Test func zeroReceiptCandidateAndRollbackSurviveStateWriteFailures() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let older = try prepare("2026.11.12.1", in: installation)
        let newer = try prepare("2026.11.13.1", in: installation)
        try installation.activate(older)
        try installation.activate(newer)
        let candidate = try prepare("2026.11.14.1", in: installation)
        #expect(try installation.receipts().isEmpty)
        let statePath = root.appendingPathComponent("active.json").path
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: statePath)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: statePath) }
        let calls = ValidationCalls()
        let validateCurrent: DictionaryResourceValidator = { _, _, installed in
            #expect(installed.release.releaseID == newer.release.releaseID)
            calls.record()
        }
        try installation.finalize(candidate, validateResource: validateCurrent, validateRelease: { _ in })
        #expect(throws: (any Error).self) { try installation.activate(candidate) }
        #expect(try installation.receipts(forReleaseID: candidate.release.releaseID).count == candidate.release.resources.count)
        #expect(calls.value == newer.release.resources.count)
        #expect(try installation.hostResources()?.supportsVersionedABI == true)
        #expect(try installation.active()?.release.releaseID == newer.release.releaseID)
        #expect(try installation.hostResources()?.base.url == newer.url(for: "official-base"))
        let channel = URL(string: "https://example.invalid/channel.json")!
        let refused = try DictionaryUpdateService(root: root, channelURL: channel, validateResource: { _, _, _ in }, validate: { _ in
            throw DictionaryDistributionError.invalid("rollback preflight rejected")
        })
        await #expect(throws: (any Error).self) { try await refused.rollback() }
        #expect(try installation.hostResources()?.base.url == newer.url(for: "official-base"))
        #expect(try installation.previous()?.release.releaseID == older.release.releaseID)
        // Simulate a second pre-upgrade launch, this time through the real rollback path.
        try FileManager.default.removeItem(at: root.appendingPathComponent("receipts.json"))
        #expect(try installation.receipts().isEmpty)
        #expect(try installation.receipts(forReleaseID: older.release.releaseID).isEmpty)
        let accepted = try DictionaryUpdateService(root: root, channelURL: channel, validateResource: validateCurrent, validate: { installed in
            #expect(installed.release.releaseID == older.release.releaseID)
        })
        await #expect(throws: (any Error).self) { try await accepted.rollback() }
        #expect(try installation.receipts(forReleaseID: older.release.releaseID).count == older.release.resources.count)
        #expect(calls.value == 2 * newer.release.resources.count)
        #expect(try installation.hostResources()?.base.url == newer.url(for: "official-base"))
        #expect(try installation.hostResources()?.supportsVersionedABI == true)
        #expect(try installation.previous()?.release.releaseID == older.release.releaseID)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: statePath)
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
        try installation.activate(installation.prepare(stage: stage, release: old, resourceIDs: Set(old.resources.map(\.id)), capabilities: DictionaryUpdateService.capabilities))
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, validateResource: { _, _, _ in }, validate: { _ in })
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .available)
        var policy = await service.snapshot().policy
        policy.ignoredReleaseID = "2026.11.13.1"
        try await service.setPolicy(policy)
        #expect(await service.snapshot().phase == .current)
        #expect(await service.snapshot().availableReleaseID == nil)
    }

    /// Installs only the required set of the `synthetic-v3` release the HTTP fixture publishes, either under
    /// that release ID or under an older one so the published release is an update.
    func installRequiredScopedRelease(root: URL, channel: URL, underPublishedID: Bool) throws
        -> (publishedID: String, installed: InstalledDictionaryRelease) {
        let scoped = fixture.deletingLastPathComponent().appendingPathComponent("synthetic-v3")
        let stage = root.appendingPathComponent("staging/old")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: scoped.appendingPathComponent("release"), to: stage)
        var old = try DictionaryRelease.decodeManifest(Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        let publishedID = old.releaseID
        // The HTTP fixture publishes the manifest with its own URLs; a repair needs the identical release.
        old.resources = old.resources.map {
            var resource = $0
            resource.url = channel.deletingLastPathComponent().appendingPathComponent(resource.filename)
            return resource
        }
        if !underPublishedID {
            old.releaseID = "2026.11.12.1"
            old.resources = old.resources.map { var resource = $0; resource.version = old.releaseID; return resource }
        }
        let installation = DictionaryInstallation(root: root)
        let installed = try installation.prepare(stage: stage, release: old, resourceIDs: old.requiredResourceIDs,
                                                 capabilities: DictionaryUpdateService.capabilities)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        return (publishedID, installed)
    }

    @Test(arguments: [false, true])
    func activationDownloadsAndRecordsNoOptionalResource(sameReleaseRepair: Bool) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let installed = try install(harness, underPublishedID: sameReleaseRepair)
        // A damaged required file is what makes the service download the published release again.
        if sameReleaseRepair { try FileManager.default.removeItem(at: try #require(installed.url(kind: "emoji"))) }

        let service = try harness.service()
        await service.check(manual: true)
        await service.installAvailable()
        try await service.activatePrepared()

        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        #expect(try harness.installation.wantedResourceIDs().isEmpty)
        #expect(!harness.requests().contains { OptionalHarness.tableFiles.contains($0) })
        if sameReleaseRepair {
            #expect(harness.requests() == ["channel.json", "manifest.json", "emoji-annotations.tsv"])
        }
    }

    @Test func activationAdoptsInstalledOptionalsWhenTheWantedListIsMissing() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness, underPublishedID: false)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        try FileManager.default.removeItem(at: harness.wantedFile)

        try await update(service)

        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        #expect(try harness.installation.wantedResourceIDs() == ["moqi"])
        #expect(try harness.servedTables() == ["moqi"])
    }
    @Test func unknownWantedSchemaSurvivesUpdateAndRollback() async throws {
        let server = try HTTPFixture(root: fixture.deletingLastPathComponent().appendingPathComponent("synthetic-v3"))
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (publishedID, installed) = try installRequiredScopedRelease(root: root, channel: server.channel,
                                                                        underPublishedID: false)
        let wantedFile = root.appendingPathComponent("optional-resources.json")
        let future = Data(#"{"schema_version":2,"tables":{"moqi":true}}"#.utf8)
        try future.write(to: wantedFile)
        let installation = DictionaryInstallation(root: root)
        func expectUsableBase(_ releaseID: String) throws {
            #expect(try installation.activeReleaseID() == releaseID)
            let host = try #require(try installation.hostResources())
            #expect(host.base.id == "official-base")
            #expect(FileManager.default.isReadableFile(atPath: host.base.url.path))
            #expect(host.auxiliary.isEmpty)
            #expect(!host.diagnostics.isEmpty)
            #expect(try Data(contentsOf: wantedFile) == future)
        }

        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, validateResource: { _, _, _ in }, validate: { _ in })
        await service.check(manual: true)
        if await service.snapshot().phase == .available { await service.installAvailable() }
        #expect(await service.snapshot().phase == .readyToActivate)
        try await service.activatePrepared()
        try expectUsableBase(publishedID)

        try await service.rollback()
        try expectUsableBase(installed.release.releaseID)
    }

    @Test(arguments: ["bad-manifest", "bad-file"])
    func invalidRemoteDataDoesNotActivateOrMarkSuccess(mode: String) async throws {
        let server = try HTTPFixture(mode: mode)
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .failed)
        #expect(try DictionaryInstallation(root: root).active() == nil)
        if mode == "bad-manifest" { #expect(await service.snapshot().policy.lastSuccess == nil) }
    }

    @Test func rateLimitAndMissingEndpointAreVisibleFailures() async throws {
        let server = try HTTPFixture(mode: "rate-limit")
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
        await service.check(manual: true)
        let policy = await service.snapshot().policy
        #expect(try #require(policy.nextCheck).timeIntervalSince(try #require(policy.lastAttempt)) == 3600)
        let missing = try DictionaryUpdateService(root: root.appendingPathComponent("missing"), channelURL: nil, validateResource: { _, _, _ in }, validate: { _ in })
        await missing.check(manual: true)
        #expect(await missing.snapshot().phase == .failed)
        #expect(await missing.snapshot().message == "没有配置词库下载地址。")
    }

    @Test func aBrieflyBusyServerIsAskedAgainWithinTheSameCheck() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try harness.fail("channel.json", "busy 2")
        try harness.fail("manifest.json", "busy 1")
        try harness.fail("base.lx", "busy 1")
        let service = try harness.service()
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .readyToActivate)
        #expect(await service.snapshot().policy.failureCount == 0)
        for (name, count) in [("channel.json", 3), ("manifest.json", 2), ("base.lx", 2)] {
            #expect(harness.requests().filter { $0 == name }.count == count, "\(name)")
        }
    }

    /// Four tries, or one when the server asks for a longer wait than a check may take.
    @Test(arguments: [("busy 99", 4), ("busy 99 3600", 1)])
    func aServerThatStaysBusyCountsAsOneFailure(rule: String, tries: Int) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try harness.fail("channel.json", rule)
        let service = try harness.service()
        await service.check(manual: true)
        let view = await service.snapshot()
        #expect(view.phase == .failed)
        #expect(view.lastHTTPStatus == 503)
        #expect(view.policy.failureCount == 1)
        #expect(harness.requests().count == tries)
    }

    @Test func cancellingWhileWaitingToAskAgainStopsTheCheck() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try harness.fail("channel.json", "busy 99")
        let service = try harness.service()
        let check = Task { await service.check(manual: true) }
        try await harness.waitForRequest("channel.json", times: 2)
        try await Task.sleep(for: .milliseconds(200))
        await service.cancel()
        await check.value
        #expect(await service.snapshot().phase == .idle)
        #expect(await service.snapshot().policy.failureCount == 0)
        #expect(harness.requests().count == 2)
    }

    @Test func concurrentChecksCoalesceAndCancellationLeavesNoActiveVersion() async throws {
        let server = try HTTPFixture(mode: "slow")
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, jitter: 0, validateResource: { _, _, _ in }, validate: { _ in })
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
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, validateResource: { _, _, _ in }, validate: { _ in
            throw DictionaryDistributionError.invalid("Native engine rejected data")
        })
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .failed)
        #expect(try DictionaryInstallation(root: root).active() == nil)
    }
}

/// A private copy of synthetic-v3 behind the HTTP fixture, so a test can hold, break or
/// republish what the server returns, plus an empty dictionary root.
struct OptionalHarness {
    static let tableFiles = ["aux-strokes.tsv", "wanxiang.tsv", "moqi.tsv"]
    let publishedID = "2026.12.22.3"
    let directory: URL
    let root: URL
    let served: URL
    let control: URL
    let server: HTTPFixture
    var installation: DictionaryInstallation { DictionaryInstallation(root: root) }
    var wantedFile: URL { root.appendingPathComponent("optional-resources.json") }

    init() throws {
        directory = try temporaryRoot()
        root = directory.appendingPathComponent("dict")
        served = directory.appendingPathComponent("served")
        control = directory.appendingPathComponent("control")
        for folder in [root, served, control.appendingPathComponent("hold"), control.appendingPathComponent("fail")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try FileManager.default.copyItem(at: fixture.deletingLastPathComponent().appendingPathComponent("synthetic-v3/release"),
                                         to: served.appendingPathComponent("release"))
        server = try HTTPFixture(root: served, control: control)
    }

    func remove() {
        try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: wantedFile.path)
        try? FileManager.default.removeItem(at: directory)
    }

    func service() throws -> DictionaryUpdateService {
        try DictionaryUpdateService(root: root, channelURL: server.channel,
                                    validateResource: { _, _, _ in }, validate: { _ in })
    }

    func requests() -> [String] {
        let log = (try? String(contentsOf: control.appendingPathComponent("requests.log"), encoding: .utf8)) ?? ""
        return log.split(separator: "\n").map(String.init)
    }

    func requests(after count: Int) -> [String] { Array(requests().dropFirst(count)) }

    func hold(_ name: String) throws { try Data().write(to: control.appendingPathComponent("hold/\(name)")) }
    func unhold(_ name: String) { try? FileManager.default.removeItem(at: control.appendingPathComponent("hold/\(name)")) }
    func fail(_ name: String, _ rule: String) throws {
        try Data(rule.utf8).write(to: control.appendingPathComponent("fail/\(name)"))
    }
    func heal(_ name: String) { try? FileManager.default.removeItem(at: control.appendingPathComponent("fail/\(name)")) }

    /// Waits for the server to receive the request; a condition, not a timing assumption.
    func waitForRequest(_ name: String, times: Int = 1) async throws {
        for _ in 0..<2_000 {
            if requests().filter({ $0 == name }).count >= times { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DictionaryDistributionError.invalid("No request for \(name)")
    }

    /// Waits until `count` callers are queued behind the running operation, so the calls overlap.
    func waitForWaiting(_ count: Int, _ service: DictionaryUpdateService) async throws {
        for _ in 0..<2_000 {
            if await service.waitingCallers == count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DictionaryDistributionError.invalid("Never \(count) waiting callers")
    }

    /// A file of a release installed in one of the category folders.
    func installedFile(_ category: String, _ releaseID: String, _ filename: String) -> URL {
        root.appendingPathComponent("\(category)/official/\(releaseID)/\(filename)")
    }

    /// Publishes the served files as another release, optionally without some resources.
    func publish(_ releaseID: String, removing: Set<String> = [], dependencies: [String: [String]] = [:]) throws {
        let file = served.appendingPathComponent("release/manifest.json")
        var release = try DictionaryRelease.decodeManifest(Data(contentsOf: file))
        release.releaseID = releaseID
        release.resources = release.resources.filter { !removing.contains($0.id) }.map {
            var resource = $0
            resource.version = releaseID
            resource.dependencies += dependencies[resource.id] ?? []
            return resource
        }
        try JSONEncoder().encode(release).write(to: file)
    }

    func stagingEntries() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path)) ?? []
    }

    func servedTables() throws -> Set<String> {
        Set(try #require(try installation.hostResources()).auxiliary.map(\.id))
    }
}

func phase(_ id: String, _ service: DictionaryUpdateService) async -> DictionaryOptionalResourceState.Phase? {
    await service.snapshot().optionalResources.first { $0.id == id }?.phase
}

private func isFailed(_ phase: DictionaryOptionalResourceState.Phase?) -> Bool {
    if case .failed(let message) = phase { return !message.isEmpty }
    return false
}

private func update(_ service: DictionaryUpdateService) async throws {
    await service.check(manual: true)
    await service.installAvailable()
    try await service.activatePrepared()
}

private let allMoqi: Set<String> = ["moqi", "moqi-metadata", "moqi-notice"]

extension DictionaryServiceTests {
    /// Installs the required set only, from the served files.
    @discardableResult
    private func install(_ harness: OptionalHarness, underPublishedID: Bool = true) throws -> InstalledDictionaryRelease {
        try installRequiredScopedRelease(root: harness.root, channel: harness.server.channel,
                                         underPublishedID: underPublishedID).installed
    }

    @Test func firstRunRequestsOnlyRequiredResources() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let service = try harness.service()

        await service.check(manual: true)
        let prepared = await service.snapshot()
        try await service.activatePrepared()

        let release = try #require(try harness.installation.active()).release
        let required = release.resources.filter { release.requiredResourceIDs.contains($0.id) }
        #expect(Set(harness.requests()) == Set(required.map(\.filename) + ["channel.json", "manifest.json"]))
        #expect(harness.requests().count == required.count + 2)
        #expect(prepared.totalBytes == required.reduce(0) { $0 + $1.byteLength })
        #expect(prepared.downloadBytes == prepared.totalBytes)
        let optional = await service.snapshot().optionalResources
        #expect(optional.map(\.id) == ["builtin-strokes", "wanxiang", "moqi"])
        #expect(optional.map(\.kind) == ["auxiliary", "auxiliary", "auxiliary"])
        #expect(optional.map(\.byteLength) == [10, 7, 7])
        #expect(optional.allSatisfy { $0.phase == .notDownloaded })
    }

    @Test func progressCountsWhatALargeFileHasReceivedSoFar() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let large = Data(repeating: 1, count: 4_000_000)
        try large.write(to: harness.served.appendingPathComponent("release/base.lx"))
        let file = harness.served.appendingPathComponent("release/manifest.json")
        var release = try DictionaryRelease.decodeManifest(Data(contentsOf: file))
        let base = try #require(release.resources.firstIndex { $0.filename == "base.lx" })
        release.resources[base].byteLength = Int64(large.count)
        release.resources[base].sha256 = dictionarySHA256(large)
        try JSONEncoder().encode(release).write(to: file)
        try harness.fail("base.lx", "stall")
        let service = try harness.service()

        let check = Task { await service.check(manual: true) }
        var half = false
        for _ in 0..<500 where !half {
            half = await service.snapshot().downloadBytes >= 2_000_000
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(half)
        let stalled = await service.snapshot()
        #expect(stalled.phase == .downloading)
        #expect(stalled.downloadBytes < stalled.totalBytes)
        harness.heal("base.lx")
        await check.value

        // Nothing is counted twice once the file is complete.
        let done = await service.snapshot()
        #expect(done.phase == .readyToActivate)
        #expect(done.downloadBytes == done.totalBytes)
    }

    @Test func downloadingMoqiRequestsOnlyItsTable() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()

        #expect(await service.downloadOptional("moqi"))

        #expect(harness.requests() == ["moqi.tsv"])
        #expect(await phase("moqi", service) == .installed)
        #expect(await phase("wanxiang", service) == .notDownloaded)
        #expect(try harness.installation.wantedResourceIDs() == ["moqi"])
        #expect(try harness.servedTables() == ["moqi"])
        #expect(harness.stagingEntries().isEmpty)
        #expect(await service.snapshot().phase == .idle)
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)

        #expect(await service.downloadOptional("moqi") == false)
        #expect(harness.requests() == ["moqi.tsv"])
    }

    @Test(arguments: ["interrupt", "corrupt", "write", "linked-parent"])
    func failedOptionalDownloadKeepsReleaseUsableAndRetries(mode: String) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        await service.check(manual: true)
        let before = await service.snapshot()
        let blocker = harness.root.appendingPathComponent("auxiliary")
        let outside = harness.directory.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        if mode == "write" { try Data().write(to: blocker) }
        else if mode == "linked-parent" { try FileManager.default.createSymbolicLink(at: blocker, withDestinationURL: outside) }
        else { try harness.fail("moqi.tsv", mode) }

        #expect(await service.downloadOptional("moqi") == false)

        let after = await service.snapshot()
        #expect(isFailed(await phase("moqi", service)))
        #expect(await phase("wanxiang", service) == .notDownloaded)
        #expect(after.phase == before.phase)
        #expect(after.message == before.message)
        #expect(after.policy.lastAttempt == before.policy.lastAttempt)
        #expect(after.policy.lastSuccess == before.policy.lastSuccess)
        #expect(after.policy.nextCheck == before.policy.nextCheck)
        #expect(after.policy.failureCount == 0)
        #expect(harness.stagingEntries().isEmpty)
        #expect(try harness.installation.wantedResourceIDs().isEmpty)
        let host = try #require(try harness.installation.hostResources())
        #expect(host.base.id == "official-base")
        #expect(host.auxiliary.isEmpty)
        #expect(host.diagnostics.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)

        if mode == "write" || mode == "linked-parent" { try FileManager.default.removeItem(at: blocker) }
        else { harness.heal("moqi.tsv") }
        #expect(await service.downloadOptional("moqi"))
        #expect(await phase("moqi", service) == .installed)
        #expect(try harness.servedTables() == ["moqi"])
    }

    /// A second caller that did not share the running download would request the broken table again.
    @Test(arguments: [false, true])
    func concurrentOptionalDownloadsRunOnce(broken: Bool) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        if broken { try harness.fail("moqi.tsv", "corrupt") }
        try harness.hold("moqi.tsv")

        let first = Task { await service.downloadOptional("moqi") }
        try await harness.waitForRequest("moqi.tsv")
        let second = Task { await service.downloadOptional("moqi") }
        try await harness.waitForWaiting(1, service)
        #expect(await phase("moqi", service) == .downloading)
        harness.unhold("moqi.tsv")

        #expect(await first.value == !broken)
        #expect(await second.value == false)
        #expect(harness.requests() == ["moqi.tsv"])
        if broken { #expect(isFailed(await phase("moqi", service))) }
        else { #expect(await phase("moqi", service) == .installed) }
    }

    @Test func differentOptionalDownloadsAndAManualCheckAllRun() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        try harness.hold("moqi.tsv")
        let moqi = Task { await service.downloadOptional("moqi") }
        try await harness.waitForRequest("moqi.tsv")

        let wanxiang = Task { await service.downloadOptional("wanxiang") }
        let check = Task { await service.check(manual: true) }
        try await harness.waitForWaiting(2, service)
        #expect(harness.requests() == ["moqi.tsv"])
        harness.unhold("moqi.tsv")

        #expect(await moqi.value)
        #expect(await wanxiang.value)
        await check.value
        #expect(await service.snapshot().completedChecks == 1)
        #expect(try harness.installation.wantedResourceIDs() == ["moqi", "wanxiang"])
        #expect(try harness.servedTables() == ["moqi", "wanxiang"])
    }

    @Test(arguments: [false, true])
    func optionalDownloadAndAutomaticUpdateAreSerialized(updateFirst: Bool) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness, underPublishedID: false)
        let service = try harness.service()
        var policy = DictionaryUpdatePolicy()
        policy.automaticInstall = true
        try await service.setPolicy(policy)
        let held = updateFirst ? "manifest.json" : "moqi.tsv"
        try harness.hold(held)
        let first = Task {
            if updateFirst { await service.check(manual: true) }
            else { _ = await service.downloadOptional("moqi") }
        }
        try await harness.waitForRequest(held)

        let second = Task {
            if updateFirst { _ = await service.downloadOptional("moqi") }
            else { await service.check(manual: true) }
        }
        try await harness.waitForWaiting(1, service)
        harness.unhold(held)
        await first.value
        await second.value

        #expect(harness.stagingEntries().isEmpty)
        #expect(try harness.installation.wantedResourceIDs() == ["moqi"])
        #expect(await service.snapshot().phase == .readyToActivate)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        #expect(try harness.servedTables() == ["moqi"])
    }

    @Test(arguments: [false, true])
    func preparedUpdateKeepsATableDownloadedAfterwards(extraFetchFails: Bool) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness, underPublishedID: false)
        let service = try harness.service()
        await service.check(manual: true)
        await service.installAvailable()
        #expect(await service.snapshot().phase == .readyToActivate)
        if extraFetchFails { try harness.fail("moqi.tsv", "corrupt 1") }

        #expect(await service.downloadOptional("moqi"))

        #expect(await phase("moqi", service) == .installed)
        #expect(try harness.installation.wantedResourceIDs() == ["moqi"])
        #expect(harness.requests().filter { $0 == "moqi.tsv" }.count == 2)
        #expect(harness.stagingEntries().isEmpty)
        if extraFetchFails {
            #expect(await service.snapshot().phase == .available)
            #expect(await service.snapshot().message != nil)
            await #expect(throws: (any Error).self) { try await service.activatePrepared() }
            harness.heal("moqi.tsv")
            let count = harness.requests().count
            await service.installAvailable()
            #expect(harness.requests(after: count) == ["moqi.tsv"])
        }
        #expect(await service.snapshot().phase == .readyToActivate)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        #expect(try harness.servedTables() == ["moqi"])
    }

    @Test func activationRefusesACandidateLackingAWantedTable() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let old = try install(harness, underPublishedID: false)
        let service = try harness.service()
        await service.check(manual: true)
        await service.installAvailable()
        try harness.installation.recordWantedResourceIDs(["moqi"])

        await #expect(throws: (any Error).self) { try await service.activatePrepared() }

        #expect(try harness.installation.activeReleaseID() == old.release.releaseID)
        #expect(await service.snapshot().phase == .available)
        await service.installAvailable()
        try await service.activatePrepared()
        #expect(try harness.servedTables() == ["moqi"])
    }

    @Test func stateChangesAreRefusedDuringAnOptionalDownload() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let old = try install(harness, underPublishedID: false)
        let service = try harness.service()
        try await update(service)
        try harness.publish("2026.12.22.4")
        await service.check(manual: true)
        await service.installAvailable()
        #expect(await service.snapshot().phase == .readyToActivate)
        try harness.hold("moqi.tsv")
        let download = Task { await service.downloadOptional("moqi") }
        try await harness.waitForRequest("moqi.tsv")

        await #expect(throws: DictionaryOptionalDownloadInProgress.self) { try await service.activatePrepared() }
        await #expect(throws: DictionaryOptionalDownloadInProgress.self) { try await service.rollback() }
        await #expect(throws: DictionaryOptionalDownloadInProgress.self) {
            try await service.removeOptional("moqi", activeIDs: [])
        }
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        #expect(try harness.installation.previous()?.release.releaseID == old.release.releaseID)
        #expect(await service.snapshot().phase == .readyToActivate)

        harness.unhold("moqi.tsv")
        #expect(await download.value)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == "2026.12.22.4")
        #expect(try harness.servedTables() == ["moqi"])
    }

    @Test func turningOffAutomaticInstallKeepsTheOptionalDownload() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        var policy = DictionaryUpdatePolicy()
        policy.automaticInstall = true
        try await service.setPolicy(policy)
        try harness.hold("moqi.tsv")
        let download = Task { await service.downloadOptional("moqi") }
        try await harness.waitForRequest("moqi.tsv")

        policy.automaticInstall = false
        try await service.setPolicy(policy)
        harness.unhold("moqi.tsv")

        #expect(await download.value)
        #expect(await phase("moqi", service) == .installed)
    }

    /// Starts a check that the server holds, so what follows has to wait for it.
    private func heldCheck(_ harness: OptionalHarness, _ service: DictionaryUpdateService) async throws -> Task<Void, Never> {
        try harness.hold("channel.json")
        let check = Task { await service.check(manual: true) }
        try await harness.waitForRequest("channel.json")
        return check
    }

    @Test func waitingDownloadIsQueuedAndRepeatedCallsDownloadOnce() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        let check = try await heldCheck(harness, service)
        try harness.hold("moqi.tsv")

        let first = Task { await service.downloadOptional("moqi") }
        try await harness.waitForWaiting(1, service)
        #expect(await phase("moqi", service) == .queued)
        #expect(await phase("wanxiang", service) == .notDownloaded)
        let second = Task { await service.downloadOptional("moqi") }
        try await harness.waitForWaiting(2, service)

        harness.unhold("channel.json")
        await check.value
        try await harness.waitForRequest("moqi.tsv")
        #expect(await phase("moqi", service) == .downloading)
        harness.unhold("moqi.tsv")

        let changes = [await first.value, await second.value]
        #expect(changes.filter { $0 }.count == 1)
        #expect(harness.requests().filter { $0 == "moqi.tsv" }.count == 1)
        #expect(await phase("moqi", service) == .installed)
    }

    @Test(arguments: [false, true])
    func queuedStateEndsWhenTheDownloadFailsOrTheCheckIsCancelled(cancelled: Bool) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        if !cancelled { try harness.fail("moqi.tsv", "interrupt") }
        let check = try await heldCheck(harness, service)
        let download = Task { await service.downloadOptional("moqi") }
        try await harness.waitForWaiting(1, service)
        #expect(await phase("moqi", service) == .queued)

        if cancelled { await service.cancel() }
        harness.unhold("channel.json")
        await check.value

        #expect(await download.value == cancelled)
        if cancelled { #expect(await phase("moqi", service) == .installed) }
        else { #expect(isFailed(await phase("moqi", service))) }
    }

    @Test func cancelledOptionalDownloadReturnsToNotDownloaded() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        try harness.hold("moqi.tsv")
        let download = Task { await service.downloadOptional("moqi") }
        try await harness.waitForRequest("moqi.tsv")

        await service.cancel()

        #expect(await download.value == false)
        harness.unhold("moqi.tsv")
        #expect(await phase("moqi", service) == .notDownloaded)
        #expect(harness.stagingEntries().isEmpty)
        #expect(try harness.installation.wantedResourceIDs().isEmpty)
    }

    @Test func wantedListWriteFailureRetriesWithoutAnotherRequest() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        try Data(#"{"schema_version":1,"resource_ids":[]}"#.utf8).write(to: harness.wantedFile)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: harness.wantedFile.path)
        let service = try harness.service()

        #expect(await service.downloadOptional("moqi") == false)
        #expect(isFailed(await phase("moqi", service)))
        #expect(harness.requests() == ["moqi.tsv"])
        #expect(harness.stagingEntries().isEmpty)

        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: harness.wantedFile.path)
        #expect(await service.downloadOptional("moqi"))
        #expect(harness.requests() == ["moqi.tsv"])
        #expect(await phase("moqi", service) == .installed)
        #expect(try harness.installation.wantedResourceIDs() == ["moqi"])
    }

    @Test func unusableOptionalRequestsFailWithoutAnyRequest() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let empty = try harness.service()
        #expect(await empty.downloadOptional("moqi") == false)
        #expect(await empty.snapshot().message != nil)
        #expect(await empty.snapshot().phase == .idle)

        try install(harness)
        let service = try harness.service()
        for id in ["no-such-table", "official-domain", "moqi-metadata"] {
            #expect(await service.downloadOptional(id) == false)
            #expect(await service.snapshot().message != nil)
            #expect(await service.snapshot().phase == .idle)
        }
        #expect(harness.requests().isEmpty)
    }

    @Test func unknownWantedSchemaCarriesInstalledOptionalsIntoTheUpdate() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness, underPublishedID: false)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        let future = Data(#"{"schema_version":2,"tables":{"moqi":true}}"#.utf8)
        try future.write(to: harness.wantedFile)

        try await update(service)

        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        let active = try #require(try harness.installation.active())
        #expect(FileManager.default.fileExists(atPath: try #require(active.url(for: "moqi")).path))
        #expect(await service.snapshot().message == "词库下载列表由更新版本的 App 写入，请先更新 App。")
        #expect(try Data(contentsOf: harness.wantedFile) == future)
        let count = harness.requests().count
        #expect(await service.downloadOptional("wanxiang") == false)
        #expect(isFailed(await phase("wanxiang", service)))
        await #expect(throws: (any Error).self) { try await service.removeOptional("moqi", activeIDs: []) }
        #expect(harness.requests().count == count)
        #expect(FileManager.default.fileExists(atPath: try #require(active.url(for: "moqi")).path))
        #expect(try Data(contentsOf: harness.wantedFile) == future)
    }

    @Test func unknownWantedSchemaIsReportedByACheckWithNothingToUpdate() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let future = Data(#"{"schema_version":2}"#.utf8)
        try future.write(to: harness.wantedFile)
        let service = try harness.service()

        await service.check(manual: true)

        #expect(await service.snapshot().phase == .current)
        #expect(await service.snapshot().message == "词库下载列表由更新版本的 App 写入，请先更新 App。")
        #expect(try Data(contentsOf: harness.wantedFile) == future)
    }

    @Test func automaticUpdatePausesWhenWantedTableIsDropped() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        var policy = DictionaryUpdatePolicy()
        policy.automaticInstall = true
        try await service.setPolicy(policy)
        try harness.publish("2026.12.22.4", removing: allMoqi)
        let count = harness.requests().count

        await service.check(manual: true)

        #expect(await service.snapshot().phase == .available)
        #expect(await service.snapshot().droppedResourceIDs == ["moqi"])
        #expect(harness.requests(after: count) == ["channel.json", "manifest.json"])
        await service.installAvailable()
        #expect(await service.snapshot().phase == .readyToActivate)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == "2026.12.22.4")
        #expect(try harness.installation.wantedResourceIDs() == ["moqi"])
        #expect(await service.snapshot().droppedResourceIDs.isEmpty)

        // The ID is already gone from the active release, so it does not pause again.
        try harness.publish("2026.12.22.5")
        await service.check(manual: true)
        #expect(await service.snapshot().droppedResourceIDs.isEmpty)
        #expect(await service.snapshot().phase == .readyToActivate)
    }

    @Test func downloadingADroppedTableReturnsAnAutomaticUpdateToAvailable() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        var policy = DictionaryUpdatePolicy()
        policy.automaticInstall = true
        try await service.setPolicy(policy)
        let manifest = harness.served.appendingPathComponent("release/manifest.json")
        let original = try Data(contentsOf: manifest)
        try harness.publish("2026.12.22.4", removing: allMoqi)
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .readyToActivate)
        #expect(await service.snapshot().droppedResourceIDs.isEmpty)
        try original.write(to: manifest)

        #expect(await service.downloadOptional("moqi"))

        #expect(await service.snapshot().droppedResourceIDs == ["moqi"])
        #expect(await service.snapshot().phase == .available)
        await #expect(throws: (any Error).self) { try await service.activatePrepared() }
        #expect(try await service.removeOptional("moqi", activeIDs: []))
        #expect(await service.snapshot().droppedResourceIDs.isEmpty)
    }

    @Test func removingActiveTableIsRejected() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        // wanxiang depends on moqi here, so an active wanxiang keeps moqi as well.
        try harness.publish(harness.publishedID, dependencies: ["wanxiang": ["moqi"]])
        let stage = harness.root.appendingPathComponent("staging/seed")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: harness.served.appendingPathComponent("release"), to: stage)
        var release = try DictionaryRelease.decodeManifest(Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.resources = release.resources.map {
            var resource = $0
            resource.url = harness.server.channel.deletingLastPathComponent().appendingPathComponent(resource.filename)
            return resource
        }
        let seeded = try harness.installation.prepare(stage: stage, release: release, resourceIDs: release.requiredResourceIDs,
                                                      capabilities: DictionaryUpdateService.capabilities)
        try harness.installation.finalize(seeded) { _, _ in }
        try harness.installation.activate(seeded)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        let file = try #require(try harness.installation.active()?.url(for: "moqi"))

        for active: Set<String> in [["moqi"], ["wanxiang"]] {
            await #expect(throws: (any Error).self) { try await service.removeOptional("moqi", activeIDs: active) }
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try harness.installation.wantedResourceIDs() == ["moqi"])

        #expect(try await service.removeOptional("moqi", activeIDs: []))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try harness.installation.wantedResourceIDs().isEmpty)
        #expect(await phase("moqi", service) == .notDownloaded)
        #expect(try await service.removeOptional("moqi", activeIDs: []) == false)
        await #expect(throws: (any Error).self) { try await service.removeOptional("official-domain", activeIDs: []) }
    }

    @Test(arguments: [false, true])
    func removalLeavesAPreparedUpdateUsable(sameReleaseRepair: Bool) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let installed = try install(harness, underPublishedID: sameReleaseRepair)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        if sameReleaseRepair { try FileManager.default.removeItem(at: try #require(installed.url(kind: "emoji"))) }
        await service.check(manual: true)
        await service.installAvailable()
        #expect(await service.snapshot().phase == .readyToActivate)

        #expect(try await service.removeOptional("moqi", activeIDs: []))
        try await service.activatePrepared()

        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        #expect(try harness.installation.wantedResourceIDs().isEmpty)
        #expect(try harness.servedTables().isEmpty)
        #expect(await phase("moqi", service) == .notDownloaded)
        let active = try #require(try harness.installation.active())
        #expect(FileManager.default.fileExists(atPath: try #require(active.url(kind: "emoji")).path))
    }

    @Test func updateSizeCountsExpectedResourcesOnly() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness, underPublishedID: false)
        let service = try harness.service()
        await service.check(manual: true)
        let release = try #require(try harness.installation.active()).release
        let required = release.resources.filter { release.requiredResourceIDs.contains($0.id) }
            .reduce(0) { $0 + $1.byteLength }
        #expect(await service.snapshot().totalBytes == required)

        #expect(await service.downloadOptional("moqi"))
        #expect(await service.snapshot().totalBytes == required + 7)
        await service.installAvailable()
        #expect(await service.snapshot().totalBytes == required + 7)
        #expect(await service.snapshot().downloadBytes == required + 7)
    }

    @Test func damagedTableIsReportedLikeTheHostAndDownloadRepairsIt() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        let file = try #require(try harness.installation.active()?.url(for: "moqi"))
        try Data("damaged".utf8.reversed()).write(to: file)

        await service.check(manual: true)

        #expect(isFailed(await phase("moqi", service)))
        #expect(try harness.servedTables().isEmpty)
        #expect(await service.downloadOptional("moqi"))
        #expect(await phase("moqi", service) == .installed)
        #expect(try harness.servedTables() == ["moqi"])
    }

    @Test func downloadKeepsOtherTablesOfAnInstallWithoutReceipts() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        // An older install: neither a wanted list nor receipts.
        try FileManager.default.removeItem(at: harness.wantedFile)
        try FileManager.default.removeItem(at: harness.root.appendingPathComponent("receipts.json"))

        #expect(await service.downloadOptional("wanxiang"))

        #expect(try harness.servedTables() == ["moqi", "wanxiang"])
    }

    enum DamagedList: CaseIterable { case missing, unreadable }

    /// Files and receipts are committed but the list is not.
    @Test(arguments: DamagedList.allCases)
    func retryRecordsAnInstalledTableMissingFromTheList(list: DamagedList) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        switch list {
        case .missing: try FileManager.default.removeItem(at: harness.wantedFile)
        case .unreadable: try Data("not a list".utf8).write(to: harness.wantedFile)
        }

        #expect(await service.downloadOptional("moqi"))

        #expect(harness.requests() == ["moqi.tsv"])
        #expect(try harness.installation.recordedWantedResourceIDs() == ["moqi"])
        #expect(await phase("moqi", service) == .installed)
        #expect(await service.downloadOptional("moqi") == false)
    }

    @Test func retryThatStillCannotRecordReportsFailureAndThenExtendsThePreparedUpdate() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness, underPublishedID: false)
        try Data("not a list".utf8).write(to: harness.wantedFile)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: harness.wantedFile.path)
        let service = try harness.service()
        await service.check(manual: true)
        await service.installAvailable()
        #expect(await service.snapshot().phase == .readyToActivate)
        #expect(await service.downloadOptional("moqi") == false)

        #expect(await service.downloadOptional("moqi") == false)
        #expect(isFailed(await phase("moqi", service)))
        #expect(harness.requests().filter { $0 == "moqi.tsv" }.count == 1)

        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: harness.wantedFile.path)
        #expect(await service.downloadOptional("moqi"))
        #expect(try harness.installation.recordedWantedResourceIDs() == ["moqi"])
        // The second request is the prepared release's own copy.
        #expect(harness.requests().filter { $0 == "moqi.tsv" }.count == 2)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        #expect(try harness.servedTables() == ["moqi"])
    }

    /// Design 6.3: a queued install must not drop a table the user never saw listed.
    @Test func installQueuedBehindADownloadDoesNotDropTheUnlistedTable() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let old = try install(harness, underPublishedID: false)
        let service = try harness.service()
        let manifest = harness.served.appendingPathComponent("release/manifest.json")
        try harness.publish("2026.12.22.4", removing: allMoqi)
        await service.check(manual: true)
        #expect(await service.snapshot().phase == .available)
        #expect(await service.snapshot().droppedResourceIDs.isEmpty)
        try harness.hold("moqi.tsv")
        let download = Task { await service.downloadOptional("moqi") }
        try await harness.waitForRequest("moqi.tsv")
        let install = Task { await service.installAvailable() }
        try await harness.waitForWaiting(1, service)
        let count = harness.requests().count

        harness.unhold("moqi.tsv")
        #expect(await download.value)
        await install.value

        #expect(await service.snapshot().phase == .available)
        #expect(await service.snapshot().droppedResourceIDs == ["moqi"])
        #expect(await service.snapshot().message == "这次更新会去掉的词库有变化，请核对后再次安装。")
        #expect(harness.requests(after: count).isEmpty)
        #expect(harness.stagingEntries().isEmpty)
        #expect(try harness.installation.activeReleaseID() == old.release.releaseID)
        #expect(FileManager.default.fileExists(atPath: manifest.path))

        await service.installAvailable()
        #expect(await service.snapshot().phase == .readyToActivate)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == "2026.12.22.4")
        #expect(try harness.installation.wantedResourceIDs() == ["moqi"])
    }

    /// The other order: the table arrives after the update that lacks it was confirmed.
    @Test func tableDownloadedDuringAnInstallIsNotDroppedUnlisted() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let old = try install(harness, underPublishedID: false)
        let service = try harness.service()
        try harness.publish("2026.12.22.4", removing: allMoqi)
        await service.check(manual: true)
        #expect(await service.snapshot().droppedResourceIDs.isEmpty)
        try harness.hold("base.lx")
        let install = Task { await service.installAvailable() }
        try await harness.waitForRequest("base.lx")
        let download = Task { await service.downloadOptional("moqi") }
        try await harness.waitForWaiting(1, service)

        harness.unhold("base.lx")
        await install.value
        #expect(await download.value)

        #expect(await service.snapshot().phase == .available)
        #expect(await service.snapshot().droppedResourceIDs == ["moqi"])
        #expect(await service.snapshot().message == "这次更新会去掉的词库有变化，请核对后再次安装。")
        await #expect(throws: (any Error).self) { try await service.activatePrepared() }
        #expect(try harness.installation.activeReleaseID() == old.release.releaseID)
        #expect(try harness.servedTables() == ["moqi"])
    }

    /// The question was opened before the table arrived, so it did not list it.
    @Test func installDropsOnlyWhatTheUserConfirmed() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let old = try install(harness, underPublishedID: false)
        let service = try harness.service()
        try harness.publish("2026.12.22.4", removing: allMoqi)
        await service.check(manual: true)
        #expect(await service.downloadOptional("moqi"))
        #expect(await service.snapshot().droppedResourceIDs == ["moqi"])

        await service.installAvailable(dropping: [])
        #expect(await service.snapshot().phase == .available)
        #expect(try harness.installation.activeReleaseID() == old.release.releaseID)

        await service.installAvailable(dropping: ["moqi"])
        #expect(await service.snapshot().phase == .readyToActivate)
    }

    @Test(arguments: [false, true])
    func installQueuedBehindACheckStopsOnlyForANewDrop(drops: Bool) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let old = try install(harness, underPublishedID: false)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        try harness.publish("2026.12.22.4")
        await service.check(manual: true)
        #expect(await service.snapshot().droppedResourceIDs.isEmpty)
        try harness.publish("2026.12.22.5", removing: drops ? allMoqi : [])
        try harness.hold("manifest.json")
        let check = Task { await service.check(manual: true) }
        try await harness.waitForRequest("manifest.json", times: 2)
        let install = Task { await service.installAvailable() }
        try await harness.waitForWaiting(1, service)

        harness.unhold("manifest.json")
        await check.value
        await install.value

        #expect(await service.snapshot().phase == (drops ? .available : .readyToActivate))
        #expect(await service.snapshot().droppedResourceIDs == (drops ? ["moqi"] : []))
        #expect(try harness.installation.activeReleaseID() == old.release.releaseID)
    }

    @Test func removalAlsoClearsAPreparedReleaseThatIsNeitherActiveNorPrevious() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let old = try install(harness, underPublishedID: false)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        await service.check(manual: true)
        await service.installAvailable()
        let copy = harness.installedFile("auxiliary", harness.publishedID, "moqi.tsv")
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(try harness.installation.receipts(forReleaseID: harness.publishedID)["moqi"] != nil)

        #expect(try await service.removeOptional("moqi", activeIDs: []))

        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(!FileManager.default.fileExists(atPath: harness.installedFile("auxiliary", old.release.releaseID, "moqi.tsv").path))
        #expect(try harness.installation.receipts(forReleaseID: harness.publishedID)["moqi"] == nil)
        #expect(try harness.installation.receipts(forReleaseID: harness.publishedID)["official-base"] != nil)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        #expect(try harness.servedTables().isEmpty)
        #expect(await phase("moqi", service) == .notDownloaded)
    }

    @Test func removalLeavesThePreparedRollbackTargetAlone() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        let manifest = harness.served.appendingPathComponent("release/manifest.json")
        let original = try Data(contentsOf: manifest)
        try harness.publish("2026.12.22.4")
        try await update(service)
        // The channel offers the previous release again, so the prepared update is the rollback target.
        try original.write(to: manifest)
        await service.check(manual: true)
        await service.installAvailable()
        #expect(await service.snapshot().phase == .readyToActivate)
        #expect(try harness.installation.previous()?.release.releaseID == harness.publishedID)

        #expect(try await service.removeOptional("moqi", activeIDs: []))

        let kept = harness.installedFile("auxiliary", harness.publishedID, "moqi.tsv")
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(try harness.installation.receipts(forReleaseID: harness.publishedID)["moqi"] != nil)
        #expect(!FileManager.default.fileExists(atPath: harness.installedFile("auxiliary", "2026.12.22.4", "moqi.tsv").path))
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
    }

    @Test func tableRemovedDuringAnInstallIsNotPublished() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness, underPublishedID: false)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        await service.check(manual: true)
        try harness.hold("moqi.tsv")
        let install = Task { await service.installAvailable() }
        try await harness.waitForRequest("moqi.tsv", times: 2)

        #expect(try await service.removeOptional("moqi", activeIDs: []))
        harness.unhold("moqi.tsv")
        await install.value

        #expect(await service.snapshot().phase == .readyToActivate)
        let published = harness.root.appendingPathComponent("releases/\(harness.publishedID)")
        #expect(FileManager.default.fileExists(atPath: published.appendingPathComponent("manifest.json").path))
        #expect(!FileManager.default.fileExists(atPath: published.appendingPathComponent("moqi.tsv").path))
        #expect(!FileManager.default.fileExists(atPath: harness.installedFile("auxiliary", harness.publishedID, "moqi.tsv").path))
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
    }

    /// A check forgets the prepared update, so a removal made then is applied when it is prepared again.
    @Test func preparingAPublishedReleaseAgainDropsARemovedTable() async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        try install(harness, underPublishedID: false)
        let service = try harness.service()
        #expect(await service.downloadOptional("moqi"))
        await service.check(manual: true)
        await service.installAvailable()
        await service.check(manual: true)
        let copy = harness.installedFile("auxiliary", harness.publishedID, "moqi.tsv")

        #expect(try await service.removeOptional("moqi", activeIDs: []))
        await service.installAvailable()

        #expect(await service.snapshot().phase == .readyToActivate)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(try harness.installation.receipts(forReleaseID: harness.publishedID)["moqi"] == nil)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
    }

    @Test(arguments: [false, true])
    func optionalDownloadNeedsAnIntactRequiredSet(missing: Bool) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let installed = try install(harness)
        let required = try #require(installed.url(kind: "emoji"))
        if missing { try FileManager.default.removeItem(at: required) }
        else { try Data("damaged".utf8).write(to: required) }
        let service = try harness.service()

        #expect(await service.downloadOptional("moqi") == false)

        #expect(harness.requests().isEmpty)
        guard case .failed(let message) = await phase("moqi", service) else {
            Issue.record("moqi did not fail")
            return
        }
        #expect(message == "基础词库文件缺失或损坏，请先检查更新以修复。")
        try await update(service)
        #expect(await service.downloadOptional("moqi"))
    }

    enum InactiveDamage: CaseIterable { case corrupt, linkedFile, linkedParent }

    /// Prepares the published release without activating it, then damages its base file.
    private func damagePreparedBase(_ damage: InactiveDamage, _ harness: OptionalHarness,
                                    _ service: DictionaryUpdateService) async throws
        -> (base: URL, original: Data, outside: URL) {
        try install(harness, underPublishedID: false)
        await service.check(manual: true)
        await service.installAvailable()
        #expect(await service.snapshot().phase == .readyToActivate)
        let files = FileManager.default
        let base = harness.installedFile("base", harness.publishedID, "base.lx")
        let original = try Data(contentsOf: base)
        var outside = harness.directory.appendingPathComponent("outside")
        switch damage {
        case .corrupt:
            try Data("corrupt".utf8).write(to: base)
        case .linkedFile:
            try Data("outside".utf8).write(to: outside)
            try files.removeItem(at: base)
            try files.createSymbolicLink(at: base, withDestinationURL: outside)
        case .linkedParent:
            try files.moveItem(at: base.deletingLastPathComponent(), to: outside)
            try files.createSymbolicLink(at: base.deletingLastPathComponent(), withDestinationURL: outside)
            outside.appendPathComponent("base.lx")
            try Data("outside".utf8).write(to: outside)
        }
        return (base, original, outside)
    }

    @Test(arguments: InactiveDamage.allCases)
    func installRetryRepairsAnUnactivatedRelease(damage: InactiveDamage) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let service = try harness.service()
        let (base, original, outside) = try await damagePreparedBase(damage, harness, service)

        await service.check(manual: true)
        await service.installAvailable()

        if damage != .corrupt { #expect(try Data(contentsOf: outside) == Data("outside".utf8)) }
        if damage == .linkedParent {
            #expect(await service.snapshot().phase == .failed)
            return
        }
        #expect(await service.snapshot().phase == .readyToActivate)
        #expect(try base.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true)
        #expect(try Data(contentsOf: base) == original)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
    }

    @Test(arguments: InactiveDamage.allCases)
    func downloadRepairsAnUnactivatedPreparedRelease(damage: InactiveDamage) async throws {
        let harness = try OptionalHarness()
        defer { harness.remove() }
        let service = try harness.service()
        let (base, original, outside) = try await damagePreparedBase(damage, harness, service)

        #expect(await service.downloadOptional("moqi"))

        if damage != .corrupt { #expect(try Data(contentsOf: outside) == Data("outside".utf8)) }
        if damage == .linkedParent {
            #expect(await service.snapshot().phase == .available)
            return
        }
        #expect(await service.snapshot().phase == .readyToActivate)
        #expect(try base.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true)
        #expect(try Data(contentsOf: base) == original)
        try await service.activatePrepared()
        #expect(try harness.installation.activeReleaseID() == harness.publishedID)
        #expect(try harness.servedTables() == ["moqi"])
    }
}

private extension DictionaryUpdateService {
    /// A user who confirms everything listed at the time of the call.
    func installAvailable() async { await installAvailable(dropping: Set(snapshot().droppedResourceIDs)) }
}
