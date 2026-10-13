import XCTest

/// Track B/C Task 5 bootstrap smoke：只证明 TrackCTests target 可构建，不作为功能证据。
/// 功能测试在后续 Task 新建 `TrackCTests.swift`（具体 test class）。
final class BootstrapTests: XCTestCase {
    func testTargetBuilds() {
        XCTAssertTrue(true)
    }
}
