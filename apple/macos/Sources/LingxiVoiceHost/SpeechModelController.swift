import Foundation
import Speech

public protocol SpeechAssetInventory: Sendable {
    func supportedLocales() async -> [Locale]
    func canonicalLocale(for locale: Locale) async -> Locale?
    func status(for locale: Locale) async -> SpeechModelStatus
    func download(locale: Locale) async throws -> SpeechModelStatus
}

public extension SpeechAssetInventory {
    func supportedLocales() async -> [Locale] { [] }
}

public struct AppleSpeechAssetInventory: SpeechAssetInventory {
    public init() {}

    public func supportedLocales() async -> [Locale] {
        guard SpeechTranscriber.isAvailable else { return [] }
        return await SpeechTranscriber.supportedLocales
    }

    public func canonicalLocale(for locale: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        return await SpeechTranscriber.supportedLocale(equivalentTo: locale)
    }

    public func status(for locale: Locale) async -> SpeechModelStatus {
        guard let canonical = await canonicalLocale(for: locale) else {
            return .unavailable(reason: "unsupported locale")
        }

        let transcriber = SpeechTranscriber(
            locale: canonical,
            preset: .progressiveTranscription
        )
        return mapStatus(await AssetInventory.status(forModules: [transcriber]))
    }

    public func download(locale: Locale) async throws -> SpeechModelStatus {
        guard let canonical = await canonicalLocale(for: locale) else {
            return .unavailable(reason: "unsupported locale")
        }

        let transcriber = SpeechTranscriber(
            locale: canonical,
            preset: .progressiveTranscription
        )
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else {
            return await status(for: canonical)
        }
        try await request.downloadAndInstall()
        return await status(for: canonical)
    }

    private func mapStatus(_ status: AssetInventory.Status) -> SpeechModelStatus {
        switch status {
        case .installed:
            return .ready
        case .supported, .downloading:
            return .requiresDownload
        case .unsupported:
            return .unavailable(reason: "speech model unavailable")
        @unknown default:
            return .unavailable(reason: "speech model status unavailable")
        }
    }
}

public actor SpeechModelController {
    private let assetInventory: any SpeechAssetInventory

    public init(assetInventory: any SpeechAssetInventory = AppleSpeechAssetInventory()) {
        self.assetInventory = assetInventory
    }

    public func canonicalLocale(for locale: Locale) async -> Locale? {
        await assetInventory.canonicalLocale(for: locale)
    }

    public func supportedLocales() async -> [Locale] {
        let locales = await assetInventory.supportedLocales()
        var identifiers = Set<String>()
        var result = [Locale]()
        for locale in locales {
            guard let canonical = await canonicalLocale(for: locale),
                  identifiers.insert(canonical.identifier(.bcp47)).inserted else { continue }
            result.append(canonical)
        }
        return result.sorted { $0.identifier(.bcp47) < $1.identifier(.bcp47) }
    }

    public func status(locale: Locale) async -> SpeechModelStatus {
        guard let canonical = await canonicalLocale(for: locale) else {
            return .unavailable(reason: "unsupported locale")
        }
        return await assetInventory.status(for: canonical)
    }

    public func prepare(locale: Locale) async throws -> SpeechModelStatus {
        guard let canonical = await canonicalLocale(for: locale) else {
            return .unavailable(reason: "unsupported locale")
        }

        let status = await assetInventory.status(for: canonical)
        guard status == .requiresDownload else { return status }
        return try await assetInventory.download(locale: canonical)
    }
}
