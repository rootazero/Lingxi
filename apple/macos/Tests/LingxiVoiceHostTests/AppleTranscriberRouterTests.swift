import Foundation
import Speech
import Testing
@testable import LingxiVoiceHost

struct AppleTranscriberRouterTests {
    private static let zh = Locale(identifier: "zh_CN")
    private static let en = Locale(identifier: "en_US")
    private static let yue = Locale(identifier: "yue_CN")

    private func router(
        speechAvailable: Bool = true,
        speech: [Locale],
        dictation: [Locale],
        speechInstalled: [Locale] = [],
        dictationInstalled: [Locale] = []
    ) -> AppleTranscriberRouter {
        let match: @Sendable ([Locale], Locale) -> Locale? = { list, locale in
            list.first { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
        }
        return AppleTranscriberRouter(capabilities: AppleTranscriberCapabilities(
            speechTranscriberAvailable: { speechAvailable },
            speechLocale: { match(speech, $0) },
            dictationLocale: { match(dictation, $0) },
            speechLocales: { speech },
            dictationLocales: { dictation },
            speechInstalledLocales: { speechInstalled },
            dictationInstalledLocales: { dictationInstalled }
        ))
    }

    @Test func prefersInstalledSpeechTranscriber() async {
        let route = await router(speech: [Self.zh], dictation: [Self.zh], speechInstalled: [Self.zh], dictationInstalled: [Self.zh]).route(for: Self.zh)
        #expect(route == AppleTranscriberRoute(kind: .speech, locale: Self.zh, isInstalled: true))
    }

    /// Observed on macOS 27.2 (M3): en-US SpeechTranscriber model absent, DictationTranscriber
    /// model present. Dictation works immediately instead of blocking on a download.
    @Test func usesInstalledDictationBeforeDownloadingSpeechModel() async {
        let route = await router(speech: [Self.en], dictation: [Self.en], dictationInstalled: [Self.en]).route(for: Self.en)
        #expect(route == AppleTranscriberRoute(kind: .dictation, locale: Self.en, isInstalled: true))
    }

    @Test func prefersSpeechTranscriberDownloadWhenNothingIsInstalled() async {
        let route = await router(speech: [Self.zh], dictation: [Self.zh]).route(for: Self.zh)
        #expect(route == AppleTranscriberRoute(kind: .speech, locale: Self.zh, isInstalled: false))
    }

    @Test func fallsBackToDictationWhenDeviceLacksSpeechTranscriber() async {
        let route = await router(speechAvailable: false, speech: [Self.zh], dictation: [Self.zh], speechInstalled: [Self.zh]).route(for: Self.zh)
        #expect(route == AppleTranscriberRoute(kind: .dictation, locale: Self.zh, isInstalled: false))
    }

    @Test func fallsBackToDictationForLocaleOnlyDictationSupports() async {
        let route = await router(speech: [Self.zh], dictation: [Self.zh, Self.yue]).route(for: Self.yue)
        #expect(route == AppleTranscriberRoute(kind: .dictation, locale: Self.yue, isInstalled: false))
    }

    @Test func noRouteWhenNeitherModuleSupportsLocale() async {
        #expect(await router(speech: [Self.zh], dictation: [Self.zh]).route(for: Self.yue) == nil)
    }

    @Test func supportedLocalesIgnoreUnavailableSpeechTranscriber() async {
        #expect(await router(speechAvailable: false, speech: [Self.zh], dictation: [Self.yue]).supportedLocales() == [Self.yue])
        #expect(await router(speech: [Self.zh], dictation: [Self.yue]).supportedLocales() == [Self.zh, Self.yue])
    }

    @Test func transcriberBuildsTheNativeModuleForItsRoute() {
        #expect(AppleTranscriber(route: .init(kind: .speech, locale: Self.zh, isInstalled: true)).module is SpeechTranscriber)
        #expect(AppleTranscriber(route: .init(kind: .dictation, locale: Self.zh, isInstalled: true)).module is DictationTranscriber)
    }
}
