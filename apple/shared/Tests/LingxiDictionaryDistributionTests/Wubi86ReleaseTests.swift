import Foundation
import Testing
import LingxiDictionaryStorage

struct Wubi86ReleaseTests {
    @Test func oldClientsSelectTheUnmodifiedLegacySeries() throws {
        let data = try Data(contentsOf: fixture.appendingPathComponent("channel.json"))
        var catalog = try JSONDecoder().decode(DictionaryCatalog.self, from: data)
        let legacyCapabilities = DictionaryCatalog.supportedCapabilities
        let legacyEntry = try catalog.compatibleRelease(capabilities: legacyCapabilities)
        let legacy = try #require(legacyEntry)
        var wubi = legacy
        wubi.releaseID = "2026.11.25.1"
        wubi.series = "wubi86-v1"
        wubi.capabilities["wubi86"] = 1
        catalog.releases.append(wubi)
        var capabilities = legacyCapabilities
        capabilities["wubi86"] = 1

        #expect(try catalog.compatibleRelease(capabilities: legacyCapabilities) == legacy)
        #expect(try catalog.compatibleRelease(capabilities: capabilities) == wubi)
        catalog.releases[catalog.releases.count - 1].series = "wrong-series"
        #expect(try catalog.compatibleRelease(capabilities: capabilities) == legacy)
    }

    @Test func wubiResourceProjectsItsMatchingReceiptAfterActivationAndRollback() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let legacyCapabilities = DictionaryCatalog.supportedCapabilities
        var capabilities = legacyCapabilities
        capabilities["wubi86"] = 1
        let fixtureRelease = fixture.appendingPathComponent("release")
        let legacy = try DictionaryRelease.decodeManifest(Data(contentsOf: fixtureRelease.appendingPathComponent("manifest.json")))
        var wubiRelease = legacy
        wubiRelease.releaseID = "2026.11.25.1"
        wubiRelease.capabilities["wubi86"] = 1
        for index in wubiRelease.resources.indices { wubiRelease.resources[index].version = wubiRelease.releaseID }
        var wubi = try #require(wubiRelease.resources.first { $0.kind == "base" })
        wubi.id = "official-wubi86"
        wubi.kind = "wubi86"
        wubi.filename = "wubi86.lx"
        let tableFixture = Data("Synthetic payload; native format is tested in Rust".utf8)
        wubi.byteLength = Int64(tableFixture.count)
        wubi.sha256 = dictionarySHA256(tableFixture)
        wubiRelease.resources.append(wubi)

        let staging = root.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let firstStage = staging.appendingPathComponent("first")
        try FileManager.default.copyItem(at: fixtureRelease, to: firstStage)
        try tableFixture.write(to: firstStage.appendingPathComponent(wubi.filename))
        let first = try installation.prepare(stage: firstStage, release: wubiRelease, resourceIDs: Set(wubiRelease.resources.map(\.id)), capabilities: capabilities)
        try installation.finalize(first) { _, _ in }
        try installation.activate(first)

        func expectWubiProjection() throws {
            let resources = try installation.hostResources(capabilities: capabilities)
            let projection = try #require(resources)
            let projectedWubi = try #require(projection.wubi86)
            let matchingReceipts = projection.receipts.filter { $0.resourceID == projectedWubi.id }
            #expect(matchingReceipts.count == 1)
            let receipt = try #require(matchingReceipts.first)
            #expect(receipt.resourceID == wubi.id)
            #expect(receipt.releaseID == wubiRelease.releaseID)
            #expect(receipt.byteLength == UInt64(tableFixture.count))
            #expect(receipt.sha256 == wubi.sha256)
            #expect(root.appendingPathComponent(receipt.relativePath) == projectedWubi.url)
        }
        try expectWubiProjection()

        let nextStage = staging.appendingPathComponent("next")
        try FileManager.default.copyItem(at: fixtureRelease, to: nextStage)
        let next = try installation.prepare(stage: nextStage, release: legacy, resourceIDs: Set(legacy.resources.map(\.id)), capabilities: legacyCapabilities)
        try installation.finalize(next) { _, _ in }
        try installation.activate(next)
        let legacyResources = try installation.hostResources(capabilities: capabilities)
        let legacyProjection = try #require(legacyResources)
        #expect(legacyProjection.wubi86 == nil)
        #expect(!legacyProjection.receipts.contains { $0.resourceID == wubi.id })

        let rolledBack = try installation.rollback(capabilities: capabilities, validateResource: { _, _, _ in }, validateRelease: { _ in })
        #expect(rolledBack.release.releaseID == wubiRelease.releaseID)
        try expectWubiProjection()

        // A readable replacement at the approved path is not a verified table.
        try Data("invalid".utf8).write(to: rolledBack.url(resource: wubi), options: .atomic)
        let invalidResources = try installation.hostResources(capabilities: capabilities)
        let invalid = try #require(invalidResources)
        #expect(invalid.activeReleaseID == wubiRelease.releaseID)
        #expect(invalid.wubi86 == nil)
        #expect(!invalid.receipts.contains { $0.resourceID == wubi.id })
    }

    @Test func testFailedWubiUpdateKeepsActiveRelease() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let legacyCapabilities = DictionaryCatalog.supportedCapabilities
        var capabilities = legacyCapabilities
        capabilities["wubi86"] = 1
        let fixtureRelease = fixture.appendingPathComponent("release")
        let legacy = try DictionaryRelease.decodeManifest(Data(contentsOf: fixtureRelease.appendingPathComponent("manifest.json")))
        let staging = root.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let firstStage = staging.appendingPathComponent("first")
        try FileManager.default.copyItem(at: fixtureRelease, to: firstStage)
        let first = try installation.prepare(stage: firstStage, release: legacy, resourceIDs: Set(legacy.resources.map(\.id)), capabilities: legacyCapabilities)
        try installation.finalize(first) { _, _ in }
        try installation.activate(first)

        var next = legacy
        next.releaseID = "2026.11.25.1"
        next.capabilities["wubi86"] = 1
        for index in next.resources.indices { next.resources[index].version = next.releaseID }
        var wubi = try #require(next.resources.first { $0.kind == "base" })
        wubi.id = "official-wubi86"
        wubi.kind = "wubi86"
        wubi.filename = "wubi86.lx"
        let malformedTable = Data("invalid Wubi table".utf8)
        wubi.byteLength = Int64(malformedTable.count)
        wubi.sha256 = dictionarySHA256(malformedTable)
        next.resources.append(wubi)
        let nextStage = staging.appendingPathComponent("next")
        try FileManager.default.copyItem(at: fixtureRelease, to: nextStage)
        try malformedTable.write(to: nextStage.appendingPathComponent(wubi.filename))
        #expect(throws: (any Error).self) {
            try installation.prepare(stage: nextStage, release: next, resourceIDs: Set(next.resources.map(\.id)), capabilities: legacyCapabilities)
        }
        let candidate = try installation.prepare(stage: nextStage, release: next, resourceIDs: Set(next.resources.map(\.id)), capabilities: capabilities)
        #expect(throws: (any Error).self) {
            try installation.finalize(candidate) { _, resource in
                if resource.kind == "wubi86" { throw DictionaryDistributionError.invalid("Invalid native table") }
            }
        }
        #expect(try installation.activeReleaseID() == legacy.releaseID)
        #expect(try installation.previous() == nil)
        #expect(try installation.receipts(forReleaseID: next.releaseID).isEmpty)
        #expect(try installation.hostResources(capabilities: capabilities)?.wubi86 == nil)
    }
}
