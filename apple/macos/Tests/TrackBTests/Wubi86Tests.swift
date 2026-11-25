import HostSupport
@testable import InputController
import RustHostBridge
import XCTest

final class Wubi86Tests: XCTestCase {
    @MainActor
    func testMissingWubiBootstrapsPrecisePhoneticFallback() {
        var config = LingxiConfiguration()
        config.inputScheme = "wubi"
        config.lastSuccessfulNonWubiScheme = "xiaohe"
        XCTAssertEqual(InputController.initialSchemeCode(for: config), HostConfig.schemeXiaohe)
        XCTAssertEqual(config.inputMethod, .wubi)
    }
}
