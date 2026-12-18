import CoreMedia
import Foundation
import Speech

/// Which Apple on-device transcriber module serves a locale.
///
/// Apple (WWDC25 session 277) positions `DictationTranscriber` as the fallback for languages or
/// devices that `SpeechTranscriber` does not support. Both run on device through `SpeechAnalyzer`
/// and `AssetInventory`; neither sends audio to Apple's servers.
public enum AppleTranscriberKind: String, Sendable, Equatable {
    case speech
    case dictation
}

public struct AppleTranscriberRoute: Sendable, Equatable {
    public let kind: AppleTranscriberKind
    /// The canonical locale reported by the chosen module.
    public let locale: Locale
    /// The module's model for `locale` is already on this device (`installedLocales`).
    public let isInstalled: Bool

    public init(kind: AppleTranscriberKind, locale: Locale, isInstalled: Bool) {
        self.kind = kind
        self.locale = locale
        self.isInstalled = isInstalled
    }
}

/// System capability answers, injectable so routing is testable without hardware or assets.
public struct AppleTranscriberCapabilities: Sendable {
    public var speechTranscriberAvailable: @Sendable () -> Bool
    public var speechLocale: @Sendable (Locale) async -> Locale?
    public var dictationLocale: @Sendable (Locale) async -> Locale?
    public var speechLocales: @Sendable () async -> [Locale]
    public var dictationLocales: @Sendable () async -> [Locale]
    public var speechInstalledLocales: @Sendable () async -> [Locale]
    public var dictationInstalledLocales: @Sendable () async -> [Locale]

    public init(
        speechTranscriberAvailable: @escaping @Sendable () -> Bool,
        speechLocale: @escaping @Sendable (Locale) async -> Locale?,
        dictationLocale: @escaping @Sendable (Locale) async -> Locale?,
        speechLocales: @escaping @Sendable () async -> [Locale],
        dictationLocales: @escaping @Sendable () async -> [Locale],
        speechInstalledLocales: @escaping @Sendable () async -> [Locale],
        dictationInstalledLocales: @escaping @Sendable () async -> [Locale]
    ) {
        self.speechTranscriberAvailable = speechTranscriberAvailable
        self.speechLocale = speechLocale
        self.dictationLocale = dictationLocale
        self.speechLocales = speechLocales
        self.dictationLocales = dictationLocales
        self.speechInstalledLocales = speechInstalledLocales
        self.dictationInstalledLocales = dictationInstalledLocales
    }

    public static let system = AppleTranscriberCapabilities(
        speechTranscriberAvailable: { SpeechTranscriber.isAvailable },
        speechLocale: { await SpeechTranscriber.supportedLocale(equivalentTo: $0) },
        dictationLocale: { await DictationTranscriber.supportedLocale(equivalentTo: $0) },
        speechLocales: { await SpeechTranscriber.supportedLocales },
        dictationLocales: { await DictationTranscriber.supportedLocales },
        speechInstalledLocales: { await SpeechTranscriber.installedLocales },
        dictationInstalledLocales: { await DictationTranscriber.installedLocales }
    )
}

public struct AppleTranscriberRouter: Sendable {
    private let capabilities: AppleTranscriberCapabilities

    public init(capabilities: AppleTranscriberCapabilities = .system) {
        self.capabilities = capabilities
    }

    /// Order: an installed `SpeechTranscriber` model, then an installed `DictationTranscriber`
    /// model (works now, no download), then `SpeechTranscriber` and finally `DictationTranscriber`
    /// awaiting a download. `nil` when neither module supports the locale on this device.
    public func route(for locale: Locale) async -> AppleTranscriberRoute? {
        var speech: AppleTranscriberRoute?
        if capabilities.speechTranscriberAvailable(), let canonical = await capabilities.speechLocale(locale) {
            speech = AppleTranscriberRoute(
                kind: .speech, locale: canonical,
                isInstalled: Self.contains(await capabilities.speechInstalledLocales(), canonical)
            )
        }
        if let speech, speech.isInstalled { return speech }
        var dictation: AppleTranscriberRoute?
        if let canonical = await capabilities.dictationLocale(locale) {
            dictation = AppleTranscriberRoute(
                kind: .dictation, locale: canonical,
                isInstalled: Self.contains(await capabilities.dictationInstalledLocales(), canonical)
            )
        }
        if let dictation, dictation.isInstalled { return dictation }
        return speech ?? dictation
    }

    /// Every locale either module can serve on this device.
    public func supportedLocales() async -> [Locale] {
        let speech = capabilities.speechTranscriberAvailable() ? await capabilities.speechLocales() : []
        return speech + (await capabilities.dictationLocales())
    }

    private static func contains(_ locales: [Locale], _ locale: Locale) -> Bool {
        let identifier = locale.identifier(.bcp47)
        return locales.contains { $0.identifier(.bcp47) == identifier }
    }
}

/// One mapped transcription result. `range` is the segment identity: a volatile result and its
/// later final share (or overlap) this span.
public struct AppleTranscriberResult: Sendable, Equatable {
    public let range: CMTimeRange
    public let text: String
    public let isFinal: Bool
}

/// A configured native module for one route. The only place that knows each module's preset.
public struct AppleTranscriber: Sendable {
    public let route: AppleTranscriberRoute
    public let module: any SpeechModule
    private let forEach: @Sendable (_ body: (AppleTranscriberResult) async -> Bool) async throws -> Void

    public init(route: AppleTranscriberRoute) {
        self.route = route
        switch route.kind {
        case .speech:
            let transcriber = SpeechTranscriber(locale: route.locale, preset: .progressiveTranscription)
            module = transcriber
            forEach = { body in
                for try await result in transcriber.results {
                    let mapped = AppleTranscriberResult(range: result.range, text: String(result.text.characters), isFinal: result.isFinal)
                    guard await body(mapped) else { return }
                }
            }
        case .dictation:
            // Live input of unbounded length; the preset carries punctuation and volatile results.
            let transcriber = DictationTranscriber(locale: route.locale, preset: .progressiveLongDictation)
            module = transcriber
            forEach = { body in
                for try await result in transcriber.results {
                    let mapped = AppleTranscriberResult(range: result.range, text: String(result.text.characters), isFinal: result.isFinal)
                    guard await body(mapped) else { return }
                }
            }
        }
    }

    /// Iterates native results until the module finishes, or until `body` returns `false`.
    public func forEachResult(_ body: (AppleTranscriberResult) async -> Bool) async throws {
        try await forEach(body)
    }
}
