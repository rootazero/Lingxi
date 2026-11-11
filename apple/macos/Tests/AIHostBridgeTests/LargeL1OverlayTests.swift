import Foundation
import Testing
@testable import LingxiAIShared

@Suite("Bounded L2 observation with a complete native L1 baseline")
struct LargeL1OverlayTests {
    private func goldenOverlay() throws -> Data {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let path = root.appendingPathComponent("core/crates/ffi/tests/fixtures/l2_overlay_kind28.golden.hex")
        let lines = try String(contentsOf: path, encoding: .utf8).split(whereSeparator: \.isNewline)
        let hex = try #require(lines.first)
        var bytes: [UInt8] = []
        var cursor = hex.startIndex
        while cursor < hex.endIndex {
            let end = hex.index(cursor, offsetBy: 2)
            bytes.append(try #require(UInt8(hex[cursor..<end], radix: 16)))
            cursor = end
        }
        return Data(bytes)
    }

    private func listBytes(_ count: Int, elementSize: Int) -> Int {
        4 + count * elementSize + (4 - count % 4) % 4
    }

    /// Reuse the Rust-authored result/token/association bytes; replace only baseline metadata.
    private func compactOverlay(total: UInt32, prefix: [UInt32]) throws -> Data {
        var source = try goldenOverlay()
        var reader = try AIL2WireReader(source, kind: 28)
        let nestedCount = Int(try reader.u32())
        _ = try reader.take(nestedCount + (4 - nestedCount % 4) % 4)
        let tokens = try reader.list(cap: 2, minimum: 8) { try $0.u64() }
        let oldPrefix = try reader.list(cap: 512, minimum: 4) { try $0.u32() }
        let displaced = try reader.list(cap: 2, minimum: 4) { try $0.u32() }
        let prefixOffset = 12 + nestedCount + (4 - nestedCount % 4) % 4
            + listBytes(tokens.count, elementSize: 8)
        let oldPrefixBytes = listBytes(oldPrefix.count, elementSize: 4)
        let appendOffset = prefixOffset + oldPrefixBytes + listBytes(displaced.count, elementSize: 4)
        var append = AIL2WireResultWriter()
        append.appendU32(total)
        source.replaceSubrange(appendOffset..<appendOffset + 4, with: append.bytes)
        var replacement = AIL2WireResultWriter()
        try replacement.appendCount(prefix.count)
        for index in prefix { replacement.appendU32(index) }
        replacement.appendListPadding(prefix.count)
        source.replaceSubrange(prefixOffset..<prefixOffset + oldPrefixBytes, with: replacement.bytes)
        return source
    }

    @Test(arguments: [UInt32(513), 2589, 3232])
    func compactPrefixKeepsCompleteAppendIndex(total: UInt32) throws {
        let prefix = Array(UInt32(0)..<512)
        let data = try compactOverlay(total: total, prefix: prefix)
        let overlay = try AIL2WireCodec.decodeOverlay(data)
        #expect(overlay.l1Prefix == prefix)
        #expect(overlay.appendIndex == total)
        #expect(overlay.displacedL1.isEmpty)
        #expect(overlay.tokenIDs == [41])
        #expect(overlay.candidates.map(\.text) == ["浩"])
    }

    @Test
    func compactPrefixStillRejectsCapacityAndIdentityViolations() throws {
        for (total, prefix) in [
            (UInt32(513), Array(UInt32(0)..<511)),
            (UInt32(513), Array(UInt32(0)..<513)),
            (UInt32(511), Array(UInt32(0)..<512)),
            (UInt32(513), Array(UInt32(1)...512))
        ] {
            let data = try compactOverlay(total: total, prefix: prefix)
            #expect(throws: (any Error).self) { try AIL2WireCodec.decodeOverlay(data) }
        }
    }
}
