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
        let first = try installation.prepare(stage: firstStage, release: legacy, capabilities: legacyCapabilities)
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
            try installation.prepare(stage: nextStage, release: next, capabilities: legacyCapabilities)
        }
        let candidate = try installation.prepare(stage: nextStage, release: next, capabilities: capabilities)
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
