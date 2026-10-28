import XCTest
@testable import RustHostBridge

final class StatisticsTests: XCTestCase {
    /// Original calendar/timezone test from commit 940d1fe: verifies month/year transitions
    /// and Monday boundaries with caller-supplied Calendar/timezone
    func testGregorianLocalDatesAcrossMonthYearAndMonday() {
        let calendar = Calendar(identifier: .gregorian)
        let date = StatisticsDate.now(calendar: calendar, date: ISO8601DateFormatter().date(from: "2027-01-04T12:00:00Z")!)
        XCTAssertEqual(date.today, 20270104)
        XCTAssertEqual(date.rollingWeekStart, 20261229)
        XCTAssertEqual(date.currentWeekStart, 20270104)
    }

    func testUnavailableSnapshotsAreExplicit() {
        let snapshot = StatisticsSnapshot.unavailable
        XCTAssertFalse(snapshot.available)
        XCTAssertFalse(snapshot.levelsAvailable)
    }
}
