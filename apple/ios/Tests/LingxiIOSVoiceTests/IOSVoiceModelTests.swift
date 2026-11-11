import Foundation
import Testing
@testable import LingxiIOSVoice

struct IOSVoiceModelTests {
    @Test func modelQueriesCanonicalizeDeduplicateAndNeverDownload() async throws {
        let inventory = LocaleInventory()
        let controller = SpeechModelController(assetInventory: inventory)
        #expect(await controller.supportedLocales().map { $0.identifier(.bcp47) } == ["en-US", "fr-FR"])
        #expect(await controller.status(locale: Locale(identifier: "xx")) == .unavailable(reason: "unsupported locale"))
        #expect(try await controller.prepare(locale: Locale(identifier: "xx")) == .unavailable(reason: "unsupported locale"))
        #expect(try await controller.prepare(locale: Locale(identifier: "fr")) == .requiresDownload)
        #expect(await controller.status(locale: Locale(identifier: "en")) == .ready)
        #expect(await inventory.downloads == 0)
    }
}
actor LocaleInventory: SpeechAssetInventory {
    var downloads = 0
    func supportedLocales() async -> [Locale] { ["fr", "en", "fr-FR", "xx"].map(Locale.init(identifier:)) }
    func canonicalLocale(for locale: Locale) async -> Locale? {
        if locale.language.languageCode?.identifier == "fr" { return Locale(identifier: "fr-FR") }
        if locale.language.languageCode?.identifier == "en" { return Locale(identifier: "en-US") }
        return nil
    }
    func status(for locale: Locale) async -> SpeechModelStatus { locale.identifier == "fr-FR" ? .requiresDownload : .ready }
    func download(locale: Locale) async throws -> SpeechModelStatus { downloads += 1; return .ready }
}
