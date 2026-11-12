import XCTest
@testable import InputController

final class TranslationModeTests: XCTestCase {
    func testDefaultAndConfiguredSwitchKeepEnglishReachable() {
        var mode = InputMode.chinese
        mode.toggle()
        XCTAssertEqual(mode, .english)
        mode.toggle()
        XCTAssertEqual(mode, .chinese)
        mode.toggle(translation: true)
        XCTAssertEqual(mode, .translation)
        mode.toggle(translation: true)
        XCTAssertEqual(mode, .chinese)
        mode = .english
        mode.toggle(translation: true)
        XCTAssertEqual(mode, .chinese)
    }
}
