import Foundation
import Testing
@testable import CloudAI

// Cloud L2 Direct 拼音静态表测试（Task 1）。
//
//   - 与 Rust `core/crates/pinyin/src/syllable.rs::SYLLABLES` 1:1；运行时不读 Rust 源。
//   - 0 基索引；id = UInt16 范围 0..<414，超界返回 nil。
//   - 排序后须与 Rust 表完全一致（不是 `(text,id)` 元组，只暴露 `entries: [String]`）。

@Suite
struct CloudL2DirectPinyinTableTests {

    @Test func tableHasFourteenOneFourEntries() {
        #expect(CloudL2DirectPinyinTable.entries.count == 414)
    }

    @Test func firstAndLastMatchRustHeadAndTail() {
        // Rust 表头是 "a"、表尾是 "zuo"；一旦漂移说明与 Rust 不同步。
        #expect(CloudL2DirectPinyinTable.entries.first == "a")
        #expect(CloudL2DirectPinyinTable.entries.last == "zuo")
    }

    @Test func idForKnownSyllablesIsZeroBasedIndex() {
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "a") == 0)
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "ai") == 1)
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "de") == 63)
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "hao") == 119)
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "ni") == 221)
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "lve") == 192)
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "zuo") == 413)
    }

    @Test func idForUnknownOrEmptyReturnsNil() {
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "") == nil)
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "lue") == nil)  // ü 不写 u
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "Z") == nil)
        #expect(CloudL2DirectPinyinTable.id(forCanonical: "啊") == nil)
    }

    @Test func textForKnownIDReturnsCanonical() {
        #expect(CloudL2DirectPinyinTable.text(forID: 0) == "a")
        #expect(CloudL2DirectPinyinTable.text(forID: 63) == "de")
        #expect(CloudL2DirectPinyinTable.text(forID: 119) == "hao")
        #expect(CloudL2DirectPinyinTable.text(forID: 192) == "lve")
        #expect(CloudL2DirectPinyinTable.text(forID: 413) == "zuo")
    }

    @Test func textForOutOfRangeIDReturnsNil() {
        #expect(CloudL2DirectPinyinTable.text(forID: 414) == nil)
        #expect(CloudL2DirectPinyinTable.text(forID: 9999) == nil)
    }

    @Test func roundTripIsTotalOverCanonicalEntries() {
        for (index, value) in CloudL2DirectPinyinTable.entries.enumerated() {
            // id 反查必须得到自身；正文反查必须得到自身。
            let id = CloudL2DirectPinyinTable.id(forCanonical: value)
            #expect(id == UInt16(index), "id(forCanonical: \(value)) = \(id.map(String.init) ?? "nil"), expected \(index)")
            #expect(CloudL2DirectPinyinTable.text(forID: UInt16(index)) == value)
        }
    }

    @Test func entriesAreStrictlyAscendingAndUnique() {
        // 与 Rust 测试 `table_is_sorted_and_unique` 等价：升序且互异。
        for pair in CloudL2DirectPinyinTable.entries.indices.dropFirst() {
            let prev = CloudL2DirectPinyinTable.entries[pair - 1]
            let curr = CloudL2DirectPinyinTable.entries[pair]
            #expect(prev < curr, "\(prev) >= \(curr) at index \(pair)")
        }
    }

    @Test func matchesRustSyllableTableExactly() throws {
        // 逐项与 Rust `core/crates/pinyin/src/syllable.rs::SYLLABLES` 对比（仅测试时读取，运行时不用）。
        // #filePath 位于 apple/macos/Tests/CloudAITests/ 下，向上 5 层到仓库根。
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { directory.deleteLastPathComponent() }
        let rustURL = directory.appendingPathComponent("core/crates/pinyin/src/syllable.rs")
        let source = try String(contentsOf: rustURL, encoding: .utf8)
        let marker = try #require(source.range(of: "pub const SYLLABLES"),
                                  "Rust syllable.rs 中找不到 SYLLABLES 表")
        let open = try #require(source.range(of: "[", range: marker.upperBound..<source.endIndex))
        let close = try #require(source.range(of: "];", range: open.lowerBound..<source.endIndex))
        let body = source[open.upperBound..<close.lowerBound]
        let rustEntries = body.matches(of: /"([a-z]+)"/).map { String($0.1) }
        #expect(rustEntries.count == 414)
        #expect(rustEntries == CloudL2DirectPinyinTable.entries)
    }
}
