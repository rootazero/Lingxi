import Foundation
import LingxiIOSShared
import Testing
@testable import LingxiIOSRustBridge

#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
private final class LearningLeaseFixtureToken {}

@Suite(.serialized)
struct LearningStorageLeaseTests {
    private func dictionaryURL() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["LINGXI_IOS_TEST_DICTIONARY"] {
            return URL(fileURLWithPath: path)
        }
        return try #require(Bundle(for: LearningLeaseFixtureToken.self).url(
            forResource: "sample", withExtension: "lx", subdirectory: "ffi-fixtures"))
    }

    @Test("A contended learning directory preserves L1 while disabling the second owner")
    @MainActor
    func contendedOwnerFallsBackWithoutWritingLearning() throws {
        let files = FileManager.default
        let learning = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: learning) }
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: learning.path)
        let owner = try RustFFIEngine(configuration: configuration)
        defer { owner.destroy() }
        let second = try RustFFIEngine(configuration: configuration)
        #expect(!second.learningAvailable)
        #expect(second.learningDiagnostic?.contains("其他输入法实例") == true)
        #expect(try !second.learningStatistics().learningEnabled)
        #expect(try !second.dictionaryInfo().hasLearner)
        for byte in "hao".utf8 { _ = try second.process(.char(byte, nowMs: 1)) }
        #expect(try second.process(.space(nowMs: 2)).commit == "好")
        second.destroy()
        #expect(try files.contentsOfDirectory(atPath: learning.path) == [".lingxi-learning.lock"])
        owner.destroy()
        let reopened = try RustFFIEngine(configuration: configuration)
        defer { reopened.destroy() }
        #expect(reopened.learningAvailable)
        #expect(try reopened.dictionaryInfo().hasLearner)
    }

    @Test("Different learning directories have independent leases")
    @MainActor
    func independentDirectoriesRemainAvailable() throws {
        let files = FileManager.default
        let firstDirectory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let secondDirectory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: firstDirectory, withIntermediateDirectories: true)
        try files.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        defer {
            try? files.removeItem(at: firstDirectory)
            try? files.removeItem(at: secondDirectory)
        }
        let dictionary = try dictionaryURL().path
        let first = try RustFFIEngine(configuration: IOSRustHostConfiguration(
            dictionaryPath: dictionary, learningDirectoryPath: firstDirectory.path))
        let second = try RustFFIEngine(configuration: IOSRustHostConfiguration(
            dictionaryPath: dictionary, learningDirectoryPath: secondDirectory.path))
        defer {
            first.destroy()
            second.destroy()
        }
        #expect(first.learningAvailable && second.learningAvailable)
    }

    @Test("A failed native initialization releases its learning lease")
    @MainActor
    func failedInitializationReleasesLease() throws {
        let files = FileManager.default
        let learning = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: learning) }
        let dictionary = try dictionaryURL()
        let original = try Data(contentsOf: dictionary)
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionary.path, learningDirectoryPath: learning.path)
        try files.removeItem(at: dictionary)
        #expect(throws: IOSHostError.self) { try RustFFIEngine(configuration: configuration) }
        try original.write(to: dictionary)
        let reopened = try RustFFIEngine(configuration: configuration)
        defer { reopened.destroy() }
        #expect(reopened.learningAvailable)
    }

    #if os(macOS)
    @Test("An independently opened child process observes the native lease")
    @MainActor
    func leaseCoordinatesAcrossProcesses() throws {
        let files = FileManager.default
        let learning = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: learning) }
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: learning.path)
        let owner = try RustFFIEngine(configuration: configuration)
        defer { owner.destroy() }
        func childStatus() throws -> Int32 {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            child.arguments = ["-I", "-c", """
            import fcntl, os, sys
            fd = os.open(sys.argv[1], os.O_CREAT | os.O_RDWR, 0o600)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                sys.exit(23)
            os.close(fd)
            """, learning.appendingPathComponent(".lingxi-learning.lock").path]
            try child.run()
            child.waitUntilExit()
            return child.terminationStatus
        }
        #expect(try childStatus() == 23)
        owner.destroy()
        #expect(try childStatus() == 0)
    }
    #endif
}
#endif
