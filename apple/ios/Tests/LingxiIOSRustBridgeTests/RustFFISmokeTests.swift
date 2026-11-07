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
    let domain = root.appendingPathComponent("domain.lx")
    try Data([0]).write(to: dictionary)
    try Data([1]).write(to: domain)
    let available = try IOSRustHostConfiguration(
        dictionaryPath: dictionary.path, domainPath: domain.path,
        learningDirectoryPath: root.path, scheme: .xiaohe, pageSize: 9
    )
    #expect(available.domainPath == domain.path)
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
    #expect(throws: IOSHostError.self) {
        try IOSRustHostConfiguration(dictionaryPath: dictionary.path, domainPath: root.appendingPathComponent("missing.lx").path)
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

    @Test("Real selection intent creates a pending then established threshold-two preference; passive Space never votes")
    @MainActor
    func activePreference() throws {
        let learning = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learning) }
        let engine = try RustFFIEngine(configuration: IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: learning.path))
        defer { engine.destroy() }
        func feed() throws -> IOSFrame {
            var frame: IOSFrame?
            for byte in "hao".utf8 { frame = try engine.process(.char(byte, nowMs: 1)) }
            return try #require(frame)
        }
        func preferences() throws -> String {
            try engine.persist()
            let url = learning.appendingPathComponent("selection-preferences-v1.tsv")
            return FileManager.default.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : ""
        }
        #expect(try feed().candidates.first?.text != "号")
        _ = try engine.process(.space(nowMs: 2))
        #expect(!(try preferences()).contains("号"))
        for round in 1...2 {
            let frame = try feed()
            let choice = try #require(frame.candidates.first { $0.text == "号" })
            _ = try engine.process(.select(index: choice.identity.absoluteIndex, nowMs: 3), selectionIntent: .explicit)
            let rows = try preferences()
            #expect(rows.contains("号"))
            #expect(rows.contains(round == 1 ? "号\tV\t1\t" : "号\tP\t0\t"))
        }
        _ = try engine.process(.reset(nowMs: 4))
        #expect(try feed().candidates.first?.text == "号")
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
