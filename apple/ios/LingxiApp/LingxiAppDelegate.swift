import UIKit

@main
final class LingxiAppDelegate: UIResponder, UIApplicationDelegate {}

@MainActor
final class SettingsSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo _: UISceneSession, options _: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = SettingsNavigationFactory.makeRoot()
        self.window = window
        window.makeKeyAndVisible()
    }
}
