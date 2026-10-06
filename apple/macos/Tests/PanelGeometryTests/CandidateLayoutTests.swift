import CandidatePanelController
import XCTest

/// 纯布局计算（spec §4）：
/// 横排按测量宽度顺序装箱、行数上限；竖排连续、受钳制的可见窗口。
final class CandidateLayoutTests: XCTestCase {
    private func items(_ widths: [Double], startingAt first: UInt32 = 0) -> [CandidateLayoutItem] {
        widths.enumerated().map { offset, width in
            CandidateLayoutItem(
                absoluteIndex: first &+ UInt32(offset),
                text: "候选\(offset)",
                width: width
            )
        }
    }

    // MARK: - 横排装箱

    func testPacksShortItemsInOrderUntilWidth() {
        // 宽度 10/10/10，间距 5，可用 30：前两个 10+5+10=25 放入，第三个换行。
        let rows = CandidateLayoutEngine.horizontalRows(
            items: items([10, 10, 10]),
            availableWidth: 30,
            rowLimit: 5,
            spacing: 5
        )
        XCTAssertEqual(rows, [[0, 1], [2]])
    }

    func testExactFitStaysOnSameRow() {
        // 10+5+10 = 25 == 可用宽度，允许刚好放下。
        let rows = CandidateLayoutEngine.horizontalRows(
            items: items([10, 10]),
            availableWidth: 25,
            rowLimit: 5,
            spacing: 5
        )
        XCTAssertEqual(rows, [[0, 1]])
    }

    func testLongItemsReduceCountPerRow() {
        // 每个宽 20、间距 5、可用 30：两个放不下（45），每行一个。
        let rows = CandidateLayoutEngine.horizontalRows(
            items: items([20, 20, 20]),
            availableWidth: 30,
            rowLimit: 5,
            spacing: 5
        )
        XCTAssertEqual(rows, [[0], [1], [2]])
    }

    func testOverwideSingleItemStillGetsOwnRow() {
        // 单个候选宽于可用内容区：仍必须出现（Task 4 负责尾部省略），且独占一行。
        let rows = CandidateLayoutEngine.horizontalRows(
            items: items([500, 10]),
            availableWidth: 100,
            rowLimit: 5,
            spacing: 5
        )
        XCTAssertEqual(rows, [[0], [1]])
    }

    func testRowLimitOneProducesSingleRow() {
        let rows = CandidateLayoutEngine.horizontalRows(
            items: items(Array(repeating: 10, count: 10)),
            availableWidth: 100,
            rowLimit: 1,
            spacing: 0
        )
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0], Array(0..<10).map { UInt32($0) })
    }

    func testRowLimitFiveProducesAtMostFiveRows() {
        // 每行可放 5 个（宽 5、可用 25），共 30 个；展开上限 5 行 ⇒ 只显示 25 个。
        let rows = CandidateLayoutEngine.horizontalRows(
            items: items(Array(repeating: 5, count: 30)),
            availableWidth: 25,
            rowLimit: 5,
            spacing: 0
        )
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(rows.flatMap { $0 }, Array(0..<25).map { UInt32($0) })
    }

    func testEachItemAppearsAtMostOnceWithOriginalAbsoluteIndex() {
        // 绝对下标非线性（窗口起点 100），必须原样保留、不重排、不重复。
        let rows = CandidateLayoutEngine.horizontalRows(
            items: items([10, 10, 10, 10], startingAt: 100),
            availableWidth: 25,
            rowLimit: 5,
            spacing: 5
        )
        let flat = rows.flatMap { $0 }
        XCTAssertEqual(Set(flat).count, flat.count, "每个候选最多出现一次")
        XCTAssertEqual(flat, [100, 101, 102, 103], "必须保持原始顺序与绝对下标")
    }

    func testZeroRowLimitAndEmptyItemsProduceNoRows() {
        XCTAssertEqual(
            CandidateLayoutEngine.horizontalRows(items: items([10]), availableWidth: 100, rowLimit: 0, spacing: 0),
            []
        )
        XCTAssertEqual(
            CandidateLayoutEngine.horizontalRows(items: [], availableWidth: 100, rowLimit: 5, spacing: 0),
            []
        )
    }

    // MARK: - 竖排窗口

    func testVerticalWindowFollowsHighlightAndIsContinuous() {
        let list = items([10, 10, 10, 10, 10], startingAt: 10) // 下标 10...14
        let window = CandidateLayoutEngine.verticalWindow(items: list, start: 14, limit: 3)
        XCTAssertEqual(window, [12, 13, 14])
        XCTAssertEqual(window.count, Set(window).count, "窗口内下标唯一")
        for (a, b) in zip(window, window.dropFirst()) {
            XCTAssertEqual(b, a + 1, "窗口必须连续")
        }
    }

    func testVerticalWindowKeepsHighlightVisible() {
        let list = items([10, 10, 10, 10, 10], startingAt: 10) // 下标 10...14
        for start in UInt32(10)...14 {
            let window = CandidateLayoutEngine.verticalWindow(items: list, start: start, limit: 3)
            XCTAssertTrue(window.contains(start), "高亮 \(start) 必须落在可见窗口内")
            XCTAssertLessThanOrEqual(window.count, 3)
        }
    }

    func testVerticalWindowClampsAtBothEnds() {
        let list = items([10, 10, 10, 10, 10], startingAt: 10) // 下标 10...14
        // start 低于首个 / 高于末个均钳制到列表端点，不越界。
        XCTAssertEqual(CandidateLayoutEngine.verticalWindow(items: list, start: 0, limit: 3), [10, 11, 12])
        XCTAssertEqual(CandidateLayoutEngine.verticalWindow(items: list, start: 99, limit: 3), [12, 13, 14])
    }

    func testVerticalWindowRespectsLimitLargerThanList() {
        let list = items([10, 10, 10], startingAt: 5) // 下标 5...7
        XCTAssertEqual(CandidateLayoutEngine.verticalWindow(items: list, start: 5, limit: 9), [5, 6, 7])
    }

    func testVerticalWindowEmptyOrZeroLimit() {
        XCTAssertEqual(CandidateLayoutEngine.verticalWindow(items: [], start: 0, limit: 9), [])
        XCTAssertEqual(
            CandidateLayoutEngine.verticalWindow(items: items([10, 10]), start: 0, limit: 0),
            []
        )
    }
}
