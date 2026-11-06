import LingxiIOSShared
import UIKit

@main
final class LingxiAppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        _ = LingxiIOSSharedMarker()
        return true
    }
}
