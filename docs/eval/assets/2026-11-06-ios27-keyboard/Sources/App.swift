import UIKit

@main
@MainActor
final class BaselineAppDelegate: UIResponder, UIApplicationDelegate {}

@MainActor
final class BaselineSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = BaselineViewController()
        self.window = window
        window.makeKeyAndVisible()
    }
}

@MainActor
final class BaselineTextView: UITextView {
    override var textInputMode: UITextInputMode? {
        UITextInputMode.activeInputModes.first(where: { $0.primaryLanguage?.hasPrefix("zh-Hans") == true }) ?? super.textInputMode
    }
}

@MainActor
final class BaselineViewController: UIViewController {
    private let input = BaselineTextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let args = ProcessInfo.processInfo.arguments
        overrideUserInterfaceStyle = args.contains("--dark") ? .dark : .light
        let title = UILabel()
        title.text = "Native Keyboard Baseline · Synthetic text only"
        title.font = .preferredFont(forTextStyle: .headline)
        title.numberOfLines = 0
        input.accessibilityIdentifier = "native-baseline-input"
        input.font = .preferredFont(forTextStyle: .body)
        input.returnKeyType = args.contains("--search") ? .search : .default
        input.text = ""
        input.layer.borderWidth = 1
        input.layer.borderColor = UIColor.separator.cgColor
        title.translatesAutoresizingMaskIntoConstraints = false
        input.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(title)
        view.addSubview(input)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            title.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            input.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 24),
            input.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            input.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            input.heightAnchor.constraint(equalToConstant: 180)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(recordKeyboard(_:)), name: UIResponder.keyboardDidShowNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        input.becomeFirstResponder()
    }

    @objc private func recordKeyboard(_ note: Notification) {
        func rect(_ r: CGRect) -> [String: Double] {
            ["x": r.origin.x, "y": r.origin.y, "width": r.width, "height": r.height]
        }
        guard let screen = view.window?.windowScene?.screen else { return }
        let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
        let values: [String: Any] = [
            "systemVersion": UIDevice.current.systemVersion,
            "model": UIDevice.current.model,
            "screenBounds": rect(screen.bounds),
            "screenNativeBounds": rect(screen.nativeBounds),
            "scale": screen.scale,
            "viewBounds": rect(view.bounds),
            "keyboardScreenFrame": rect(end),
            "safeArea": ["top": view.safeAreaInsets.top, "bottom": view.safeAreaInsets.bottom, "left": view.safeAreaInsets.left, "right": view.safeAreaInsets.right],
            "style": traitCollection.userInterfaceStyle.rawValue,
            "contrast": traitCollection.accessibilityContrast.rawValue,
            "contentSizeCategory": traitCollection.preferredContentSizeCategory.rawValue,
            "inputLanguage": input.textInputMode?.primaryLanguage ?? "unknown",
            "availableInputLanguages": UITextInputMode.activeInputModes.compactMap(\.primaryLanguage),
            "returnKeyType": input.returnKeyType.rawValue,
            "enablesReturnKeyAutomatically": input.enablesReturnKeyAutomatically
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("native-baseline.json")
            try data.write(to: url, options: .atomic)
        } catch {
            assertionFailure("Cannot record measurement metadata: \(error)")
        }
    }
}
