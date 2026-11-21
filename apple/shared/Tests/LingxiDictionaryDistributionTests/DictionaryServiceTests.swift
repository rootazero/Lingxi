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
        }
        try JSONEncoder().encode(release).write(to: manifest)
        let server = try HTTPFixture(root: source)
        let installation = DictionaryInstallation(root: root)
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, validateResource: { _, _, _ in }, validate: { _ in })
        await service.check(manual: true)
        if officialCount == 257 {
            #expect(await service.snapshot().phase == .failed)
            #expect(await service.snapshot().message?.contains("256 lexicon") == true)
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
        await #expect(throws: (any Error).self) { try await service.activatePrepared() }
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
        #expect(await update.snapshot().message?.contains("manifest too large") == true)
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

    private func prepare(_ id: String, in installation: DictionaryInstallation) throws -> InstalledDictionaryRelease {
        let stage = installation.root.appendingPathComponent("staging/\(id)")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.releaseID = id
        release.resources = release.resources.map { var item = $0; item.version = id; return item }
        return try installation.prepare(stage: stage, release: release, capabilities: DictionaryUpdateService.capabilities)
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
        #expect(snapshot.message?.contains("manifest") == true)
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
        try installation.activate(installation.prepare(stage: stage, release: old, capabilities: DictionaryUpdateService.capabilities))
        let service = try DictionaryUpdateService(root: root, channelURL: server.channel, validateResource: { _, _, _ in }, validate: { _ in })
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
        #expect(await missing.snapshot().message?.contains("channel") == true)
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
