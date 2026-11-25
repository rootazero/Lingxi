import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI

extension InputController {
    static let dictionaryHostDidAdopt = Notification.Name("Lingxi.DictionaryHostDidAdopt")

    @MainActor
    public static func startDictionaryUpdates() {
        let updater = DictionaryUpdateCoordinator.shared
        updater.canActivate = { InputController.active?.dictionaryCompositionIsIdle ?? true }
        updater.didActivate = {
            if let controller = InputController.active {
                try controller.reloadDictionaries()
                NotificationCenter.default.post(name: InputController.dictionaryHostDidAdopt, object: nil)
            }
            Task.detached {
                EnglishLexiconProvider.shared.replace(url: EnglishLexiconProvider.defaultURL())
            }
        }
        updater.start(
            configurationDirectory: LingxiConfigurationStore.shared.directoryURL,
            channelURL: (Bundle.main.object(forInfoDictionaryKey: "LingxiDictionaryChannelURL") as? String).flatMap(URL.init(string:)),
            validateResource: RustFFIBackend.validateDictionaryResource,
            validate: RustFFIBackend.validateDictionaryRelease)
        if HostConfig.defaultBase() == nil {
            PreferencesWindowController.shared.show(category: .dictionary)
        }
    }
}
