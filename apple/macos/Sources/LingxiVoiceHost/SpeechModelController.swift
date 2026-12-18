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

/// Asset state for whichever on-device module `AppleTranscriberRouter` picks for a locale, so the
/// model the user downloads is the model the recognizer later runs.
public struct AppleSpeechAssetInventory: SpeechAssetInventory {
    private let router: AppleTranscriberRouter

    public init() {
        router = AppleTranscriberRouter()
    }

    init(router: AppleTranscriberRouter) {
        self.router = router
    }

    public func supportedLocales() async -> [Locale] {
        await router.supportedLocales()
    }

    public func canonicalLocale(for locale: Locale) async -> Locale? {
        await router.route(for: locale)?.locale
    }

    public func status(for locale: Locale) async -> SpeechModelStatus {
        guard let route = await router.route(for: locale) else {
            return .unavailable(reason: "unsupported locale")
        }
        // `AssetInventory.status` reported `.supported` for a zh-CN model that `installedLocales`
        // listed and `SpeechAnalyzer` ran (macOS 27.2), so an installed locale counts as ready.
        if route.isInstalled { return .ready }
        let transcriber = AppleTranscriber(route: route)
        return mapStatus(await AssetInventory.status(forModules: [transcriber.module]))
    }

    public func download(locale: Locale) async throws -> SpeechModelStatus {
        guard let route = await router.route(for: locale) else {
            return .unavailable(reason: "unsupported locale")
        }
        let transcriber = AppleTranscriber(route: route)
        // The request reserves the locale itself; reserving it again by hand is not needed.
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber.module]) else {
            return await status(for: route.locale)
        }
        try await request.downloadAndInstall()
        return await status(for: route.locale)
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
