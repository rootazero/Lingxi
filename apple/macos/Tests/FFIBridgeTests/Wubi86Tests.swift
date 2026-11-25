import CLingxiTrackA
import RustHostBridge
import XCTest

final class Wubi86Tests: XCTestCase {
    func testTrackAWubiIdentifiersMatchHeader() {
        XCTAssertEqual(HostConfig.schemeWubi86, UInt32(LX_SCHEME_WUBI86))
        XCTAssertEqual(CandidateItem.Kind.wubi86.rawValue, UInt32(LX_CAND_KIND_WUBI86))
    }
}
