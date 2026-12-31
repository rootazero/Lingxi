import LocalContextModel
import XCTest

final class PinyinDecoderTests: XCTestCase {
    func testDecoderDoesNotNeedL1Preview() async throws {
        let decoder = PinyinDecoder(resourceDirectory: try Self.packageDirectory())
        let results = try await decoder.decode(syllables: ["zhong", "guo"], limit: 2)
        XCTAssertTrue(results.contains { $0.0 == "中国" }, "\(results)")
    }

    func testExplicitImportAndCorruptReplacementKeepsPreviousPackage() async throws {
        let source = try Self.packageDirectory()
        let root = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let selected = root.appendingPathComponent("selected")
        let broken = root.appendingPathComponent("broken")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        XCTAssertNil(PinyinDecoderPackageStore.selectedDirectory(defaults: defaults))
        try await PinyinDecoderPackageStore.importPackage(from: source, into: selected, defaults: defaults)
        XCTAssertEqual(PinyinDecoderPackageStore.selectedDirectory(defaults: defaults)?.path, selected.path)
        try FileManager.default.copyItem(at: source, to: broken)
        try Data([0]).write(to: broken.appendingPathComponent("decoder.onnx"))
        do {
            try await PinyinDecoderPackageStore.importPackage(from: broken, into: selected, defaults: defaults)
            XCTFail("损坏的包不应替换已选版本")
        } catch PinyinDecoderError.invalidPackage {}
        XCTAssertEqual(PinyinDecoderPackageStore.selectedDirectory(defaults: defaults)?.path, selected.path)
        let decoder = PinyinDecoder(resourceDirectory: selected)
        let results = try await decoder.decode(syllables: ["zhong", "guo"], limit: 2)
        XCTAssertTrue(results.contains { $0.0 == "中国" })
        try await PinyinDecoderPackageStore.importPackage(from: source, into: selected, defaults: defaults)
    }

    func testDecoderRejectsIncompleteOrUnboundedPathsAndRespectsSegmentation() async throws {
        let decoder = PinyinDecoder(resourceDirectory: try Self.packageDirectory())
        for path in [[], ["zh"], ["ni", "x1"], Array(repeating: "ni", count: 33)] {
            let results = try await decoder.decode(syllables: path, limit: 2)
            XCTAssertTrue(results.isEmpty)
        }
        for path in [["xian"], ["xi", "an"]] {
            let results = try await decoder.decode(syllables: path, limit: 2)
            XCTAssertFalse(results.isEmpty)
            XCTAssertTrue(results.allSatisfy { $0.0.count == path.count && $0.1.isFinite })
            XCTAssertEqual(Set(results.map(\.0)).count, results.count)
        }
    }

    static func packageDirectory() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = root.appendingPathComponent("target/accuracy/decoder/package", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw XCTSkip("本地解码包未就绪：\(directory.path)")
        }
        return directory
    }
}
