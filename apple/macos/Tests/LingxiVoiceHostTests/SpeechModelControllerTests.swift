import Foundation
import Testing
@testable import LingxiVoiceHost

@Suite
struct SpeechModelControllerTests {
    @Test func testPrepareResolvesCanonicalLocaleAndInstallsMissingAsset() async throws {
        let inventory = ControllerTestInventory(
            canonicalLocale: Locale(identifier: "fr-FR"),
            status: .requiresDownload,
            downloadedStatus: .ready
        )
        let controller = SpeechModelController(assetInventory: inventory)

        let canonical = await controller.canonicalLocale(for: Locale(identifier: "fr-fr"))
        let status = try await controller.prepare(locale: Locale(identifier: "fr-fr"))

        #expect(canonical?.identifier == "fr-FR")
        #expect(status == .ready)
        #expect(await inventory.downloadCount == 1)
    }

    @Test func testPrepareDoesNotDownloadUnsupportedLocale() async throws {
        let inventory = ControllerTestInventory(
            canonicalLocale: nil,
            status: .unavailable(reason: "unsupported")
        )
        let controller = SpeechModelController(assetInventory: inventory)

        let status = try await controller.prepare(locale: Locale(identifier: "fr-FR"))

        #expect(status == .unavailable(reason: "unsupported locale"))
        #expect(await inventory.downloadCount == 0)
    }
}

private actor ControllerTestInventory: SpeechAssetInventory {
    let canonicalLocale: Locale?
    let status: SpeechModelStatus
    let downloadedStatus: SpeechModelStatus
    private(set) var downloadCount = 0

    init(
        canonicalLocale: Locale?,
        status: SpeechModelStatus,
        downloadedStatus: SpeechModelStatus = .ready
    ) {
        self.canonicalLocale = canonicalLocale
        self.status = status
        self.downloadedStatus = downloadedStatus
    }

    func canonicalLocale(for locale: Locale) async -> Locale? {
        canonicalLocale
    }

    func status(for locale: Locale) async -> SpeechModelStatus {
        status
    }

    func download(locale: Locale) async throws -> SpeechModelStatus {
        downloadCount += 1
        return downloadedStatus
    }
}
