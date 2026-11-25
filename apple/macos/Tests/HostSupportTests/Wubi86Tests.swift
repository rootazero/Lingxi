import Foundation
import HostSupport
import XCTest

final class Wubi86Tests: XCTestCase {
    func testMissingWubiKeepsXiaoheAndPreference() throws {
        let decoder = JSONDecoder()
        let config = try decoder.decode(LingxiConfiguration.self, from: Data(
            #"{"inputScheme":"wubi","lastSuccessfulNonWubiScheme":"xiaohe"}"#.utf8
        ))
        let restored = try decoder.decode(LingxiConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(restored.inputMethod, .wubi)
        XCTAssertEqual(restored.inputScheme, "wubi")
        XCTAssertEqual(restored.wubiFallbackScheme, "xiaohe")
    }

    func testLegacyAndInvalidFallbackUseQuanpin() throws {
        for json in [#"{}"#, #"{"lastSuccessfulNonWubiScheme":"wubi"}"#] {
            let config = try JSONDecoder().decode(LingxiConfiguration.self, from: Data(json.utf8))
            XCTAssertNil(config.lastSuccessfulNonWubiScheme)
            XCTAssertEqual(config.wubiFallbackScheme, "quanpin")
        }
    }
}
