import HostSupport
@testable import InputController
import RustHostBridge
import XCTest

final class Wubi86Tests: XCTestCase {
    func testOrdinaryPunctuationChoosesRawCommitInWubi() {
        guard case .enter = InputController.punctuationCommitEvent(wubi: true, nowMs: 1) else {
            return XCTFail("Wubi punctuation must not select a candidate")
        }
        guard case .space = InputController.punctuationCommitEvent(wubi: false, nowMs: 1) else {
            return XCTFail("Phonetic punctuation must retain the existing selection path")
        }
    }

    @MainActor
    func testMissingWubiBootstrapsPrecisePhoneticFallback() {
        var config = LingxiConfiguration()
        config.inputScheme = "wubi"
        config.lastSuccessfulNonWubiScheme = "xiaohe"
        XCTAssertEqual(InputController.initialSchemeCode(for: config), HostConfig.schemeXiaohe)
        XCTAssertEqual(config.inputMethod, .wubi)
    }
}
