import Foundation
import LingxiIOSShared
import Testing
@testable import LingxiIOSRustBridge

@Test("Host configuration validates once and degrades absent learning without blocking L1")
func hostConfigurationBoundary() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let dictionary = root.appendingPathComponent("sample.lx")
    try Data([0]).write(to: dictionary)
    let available = try IOSRustHostConfiguration(
        dictionaryPath: dictionary.path, learningDirectoryPath: root.path, scheme: .xiaohe, pageSize: 9
    )
    #expect(available.learningDirectoryPath == root.path)
    #expect(!available.learningDirectoryUnavailable)
    #expect(available.scheme == .xiaohe)
    #expect(!available.englishCandidatesEnabled && !available.emojiCandidatesEnabled)
    for path in [root.appendingPathComponent("missing").path, dictionary.path] {
        let fallback = try IOSRustHostConfiguration(dictionaryPath: dictionary.path, learningDirectoryPath: path)
        #expect(fallback.learningDirectoryPath == nil)
        #expect(fallback.learningDirectoryUnavailable)
    }
    #expect(try IOSRustHostConfiguration(dictionaryPath: dictionary.path).learningDirectoryPath == nil)
    for path in ["relative.lx", "/missing/ios-fixture.lx", dictionary.path + "\0", root.path] {
        #expect(throws: IOSHostError.self) { try IOSRustHostConfiguration(dictionaryPath: path) }
    }
    for size: UInt32 in [0, 65] {
        #expect(throws: IOSHostError.self) {
            try IOSRustHostConfiguration(dictionaryPath: dictionary.path, pageSize: size)
        }
    }
    #expect(throws: IOSHostError.self) {
        try IOSRustHostConfiguration(dictionaryPath: dictionary.path, learningDirectoryPath: "relative")
    }
}

@Test("Stale and failed statuses cannot authorize consuming a previous ABI frame")
func failedStatus() {
    #expect(throws: IOSHostError.ffi(IOSFrameError(
        stage: 5, code: 4, recoverable: true, userVisible: true, detail: ""
    ))) {
        try FFIStatus.requireSuccess(4, stage: 5)
    }
}

#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
private final class FixtureBundleToken {}

@Suite(.serialized)
struct RustFFISmokeTests {
    private func dictionaryURL() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["LINGXI_IOS_TEST_DICTIONARY"] {
            return URL(fileURLWithPath: path)
        }
        return try #require(Bundle(for: FixtureBundleToken.self).url(
            forResource: "sample", withExtension: "lx", subdirectory: "ffi-fixtures"
        ), "Run Scripts/prepare-ios-ffi-tests.sh before the live FFI suite")
    }

    @Test("Real Rust create/process/scheme/maintain/persist/destroy preserves owned frames")
    @MainActor
    func lifecycle() throws {
        let learning = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learning) }
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: learning.path
        )
        let engine = try RustFFIEngine(configuration: configuration)
        defer { engine.destroy() }
        _ = try engine.process(.char(104, nowMs: 1))
        _ = try engine.process(.char(97, nowMs: 2))
        let first = try engine.process(.char(111, nowMs: 3))
        #expect(first.markedText == "hao")
        #expect(first.candidates.contains { $0.text == "好" })
        let savedCandidates = first.candidates
        let savedPreedit = first.preedit
        let second = try engine.process(.backspace(nowMs: 4))
        #expect(second.generation > first.generation)
        #expect(first.markedText == "hao")
        #expect(first.preedit == savedPreedit && first.candidates == savedCandidates)
        #expect(first.candidates[0].identity.generation == first.generation)
        #expect(second.candidates[0].identity != first.candidates[0].identity)
        _ = try engine.process(.reset(nowMs: 5))
        let switched = try engine.setScheme(.xiaohe)
        #expect(switched.preedit.isEmpty)
        for (offset, byte) in "hcde".utf8.enumerated() {
            _ = try engine.process(.char(byte, nowMs: UInt64(6 + offset)))
        }
        let maintained = try #require(try engine.maintain(nowMs: 1000))
        #expect(maintained.displayPinyin == "haode")
        #expect(maintained.preedit.filter { $0.kind != .committed }.map(\.text).joined() == "hcde")
        #expect(try engine.process(.enter(nowMs: 1001)).commit == "hcde")
        _ = try engine.process(.char(104, nowMs: 1002))
        _ = try engine.process(.char(99, nowMs: 1003))
        #expect(try engine.process(.space(nowMs: 1004)).commit?.isEmpty == false)
        try engine.persist()
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: learning.path)).isEmpty)
        engine.destroy()
        engine.destroy()
        #expect(throws: IOSHostError.destroyed) { try engine.process(.reset(nowMs: 1005)) }
        #expect(throws: IOSHostError.destroyed) { try engine.setScheme(.quanpin) }
        #expect(throws: IOSHostError.destroyed) { try engine.maintain(nowMs: 1006) }
        #expect(throws: IOSHostError.destroyed) { try engine.persist() }
        #expect(first.markedText == "hao" && first.candidates == savedCandidates)
    }

    @Test("Real L1 remains usable without a learner and bad dictionary bytes fail as typed FFI error")
    @MainActor
    func optionalLearnerAndCreateFailure() throws {
        let engine = try RustFFIEngine(configuration: IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path,
            learningDirectoryPath: "/missing/lingxi-ios-learning-" + UUID().uuidString
        ))
        defer { engine.destroy() }
        #expect(try engine.process(.char(104, nowMs: 1)).markedText == "h")
        try engine.persist()
        let invalid = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lx")
        try Data([0]).write(to: invalid)
        defer { try? FileManager.default.removeItem(at: invalid) }
        #expect(throws: IOSHostError.self) {
            try RustFFIEngine(configuration: IOSRustHostConfiguration(dictionaryPath: invalid.path))
        }
    }
}
#endif
