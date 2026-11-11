import LingxiIOSRustBridge
import LingxiIOSShared
import UIKit

@main
final class LingxiAppDelegate: UIResponder, UIApplicationDelegate {}

@MainActor
final class SettingsSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var settingsModel: SettingsModel?
    private var voiceCoordinator: MainAppVoiceCoordinator?

    func scene(_ scene: UIScene, willConnectTo _: UISceneSession, options _: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let store = AppGroupStore.shared()
        let coordinator = MainAppVoiceCoordinator(store: store)
        let model = SettingsModel(store: store, runtimeOwner: coordinator,
                                   statisticsHostFactory: { (configuration: IOSConfiguration) throws(IOSHostError) -> any IOSRustStatisticsHost in
            try Self.makeStatisticsHost(configuration: configuration)
        })
        let settings = SettingsViewController(model: model, voiceCoordinator: coordinator)
        settings.onVoiceEntry = { [weak settings] in
            guard let settings else { return }
            let voice = VoiceSettingsViewController(coordinator: coordinator, settingsModel: model)
            settings.navigationController?.pushViewController(voice, animated: true)
        }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: settings)
        settingsModel = model
        voiceCoordinator = coordinator
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_: UIScene) {
        voiceCoordinator?.activateScene()
    }

    func sceneWillResignActive(_: UIScene) {
        voiceCoordinator?.deactivateScene()
    }

    func sceneDidEnterBackground(_: UIScene) {
        voiceCoordinator?.deactivateScene()
    }

    func sceneDidDisconnect(_: UIScene) {
        voiceCoordinator?.close()
        voiceCoordinator = nil
        settingsModel = nil
        window = nil
    }

    static func makeStatisticsHost(
        configuration: IOSConfiguration, appBundle: Bundle = .main,
        sharedDirectoryURL: URL? = AppGroupStore.sharedContainerURL()
    ) throws(IOSHostError) -> any IOSRustStatisticsHost {
        let paths: IOSResourcePaths
        do {
            paths = try IOSResourcePaths.forSettingsApp(appBundle: appBundle, sharedDirectoryURL: sharedDirectoryURL)
        } catch {
            throw .invalidConfiguration("学习资源不可用：\(error.localizedDescription)")
        }
        let hostConfiguration = try IOSRustHostConfiguration(resources: paths, configuration: configuration)
        let host = try RustFFIEngine(configuration: hostConfiguration)
        guard host.learningAvailable else {
            let detail = host.learningDiagnostic ?? "学习存储不可用"
            host.destroy()
            throw .invalidConfiguration(detail)
        }
        return host
    }
}
