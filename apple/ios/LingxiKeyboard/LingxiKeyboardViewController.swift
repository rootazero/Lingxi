import LingxiIOSLayout
import UIKit

final class LingxiKeyboardViewController: UIInputViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        _ = LingxiIOSLayoutMarker()
        view.backgroundColor = .systemBackground
    }
}
