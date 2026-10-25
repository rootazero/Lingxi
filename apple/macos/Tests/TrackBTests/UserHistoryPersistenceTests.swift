import Foundation
@testable import InputController
import XCTest

final class UserHistoryPersistenceTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserHistoryPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try super.tearDownWithError()
    }

    private func path(_ name: String = "user_history.jsonl") -> String {
        tempDirectory.appendingPathComponent(name).path
    }

    private func line(_ entry: UserHistoryPersistence.Entry) throws -> String {
        let data = try JSONEncoder().encode(entry)
        return String(decoding: data, as: UTF8.self)
    }

    private func write(_ lines: [String], to path: String) throws {
        try (lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n"))
            .write(toFile: path, atomically: true, encoding: .utf8)
    }

    func testRestoredHistoryExpiresUsingEventClock() throws {
        let wallNow = 1_000_000.0
        let eventNow: UInt64 = 10_000_000
        let file = path()
        try write([try line(.init(timestamp: wallNow - 299, text: "最近句子。", receipt: nil))], to: file)
        var history = UserHistoryContext.loadFromFile(
            path: file, config: .default, wallNow: wallNow, eventNow: eventNow)

        XCTAssertEqual(history.record(now: eventNow).segments.map(\.text), ["最近句子。"])
        XCTAssertEqual(history.record(now: eventNow + 999).segments.map(\.text), ["最近句子。"])
        XCTAssertTrue(history.record(now: eventNow + 1_000).segments.isEmpty)
    }

    func testRestoredHistoryAlreadyAtMemoryTTLIsExpired() throws {
        let file = path()
        try write([try line(.init(timestamp: 700, text: "旧句子。", receipt: nil))], to: file)
        var history = UserHistoryContext.loadFromFile(
            path: file, config: .default, wallNow: 1_000, eventNow: 10_000_000)

        XCTAssertTrue(history.record(now: 10_000_000).segments.isEmpty)
    }

    func testRestoredHistoryRejectsFutureAndPreBootTimestamps() throws {
        let file = path()
        try write(try [
            UserHistoryPersistence.Entry(timestamp: 1_001, text: "未来。", receipt: nil),
            .init(timestamp: 998, text: "早于事件时钟。", receipt: nil),
            .init(timestamp: 999.5, text: "当前。", receipt: nil),
        ].map(line), to: file)
        var history = UserHistoryContext.loadFromFile(
            path: file, config: .default, wallNow: 1_000, eventNow: 1_000)

        XCTAssertEqual(history.record(now: 1_000).segments.map(\.text), ["当前。"])
    }

    func testRestoredMemoryFilteringPreservesConfiguredDiskRetention() throws {
        let wallNow = 1_000_000.0
        let file = path()
        let config = UserHistoryPersistence.Config(
            maxRecords: 100, maxFileSizeBytes: 1_048_576, ttlDays: 7)
        try write(try [
            UserHistoryPersistence.Entry(timestamp: wallNow - 8 * 86_400, text: "超出磁盘保留期。", receipt: nil),
            .init(timestamp: wallNow - 301, text: "仍在磁盘保留期。", receipt: nil),
            .init(timestamp: wallNow - 10, text: "普通句子。", receipt: nil),
            .init(timestamp: wallNow - 5, text: "Bearer sk-test。", receipt: nil),
        ].map(line), to: file)
        let original = try String(contentsOfFile: file, encoding: .utf8)
        var history = UserHistoryContext.loadFromFile(
            path: file, config: config, wallNow: wallNow, eventNow: 10_000_000)

        XCTAssertEqual(history.record(now: 10_000_000).segments.map(\.text), ["普通句子。"])
        XCTAssertEqual(UserHistoryPersistence.load(at: file, now: wallNow, config: config).map(\.text),
                       ["仍在磁盘保留期。", "普通句子。", "Bearer sk-test。"])
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), original)
    }

    // MARK: - TTL

    func testLoadCutoffUsesConfiguredTTLByDefault() {
        let now = 1_000_000.0
        let config = UserHistoryPersistence.Config(
            maxRecords: 100, maxFileSizeBytes: 1_048_576, ttlDays: 7)

        XCTAssertEqual(
            UserHistoryPersistence.loadCutoff(now: now, maxAge: nil, config: config),
            now - config.ttlSeconds)
        XCTAssertEqual(config.ttlSeconds, 7 * 24 * 3600)
    }

    func testLoadCutoffHonoursExplicitMaxAge() {
        let now = 1_000_000.0
        let config = UserHistoryPersistence.Config(
            maxRecords: 100, maxFileSizeBytes: 1_048_576, ttlDays: 30)

        XCTAssertEqual(
            UserHistoryPersistence.loadCutoff(now: now, maxAge: 3600, config: config),
            now - 3600)
    }

    func testLoadedEntriesDefaultsToConfiguredTTLAndExplicitMaxAgeOverridesIt() throws {
        let now = 1_000_000.0
        let old = UserHistoryPersistence.Entry(timestamp: now - 8 * 24 * 3600, text: "旧", receipt: nil)
        let recent = UserHistoryPersistence.Entry(timestamp: now - 1, text: "新", receipt: nil)
        let content = try [old, recent].map(line).joined(separator: "\n")
        let config = UserHistoryPersistence.Config(maxRecords: 100, maxFileSizeBytes: 1_048_576, ttlDays: 7)

        XCTAssertEqual(
            UserHistoryPersistence.loadedEntries(content: content, now: now, config: config).map(\.text),
            ["新"])
        XCTAssertEqual(
            UserHistoryPersistence.loadedEntries(content: content, now: now, config: config,
                                                 maxAge: 10 * 24 * 3600).map(\.text),
            ["旧", "新"])
    }

    func testLoadedEntriesKeepsNewestRecordsInChronologicalOrderUpToMaxRecords() throws {
        let now = 1_000_000.0
        let config = UserHistoryPersistence.Config(
            maxRecords: 100, maxFileSizeBytes: 1_048_576, ttlDays: 7)
        let entries = (0..<240).map {
            UserHistoryPersistence.Entry(timestamp: now - Double(240 - $0), text: "\($0)", receipt: nil)
        }
        let content = try entries.map(line).joined(separator: "\n")

        let loaded = UserHistoryPersistence.loadedEntries(content: content, now: now, config: config)

        XCTAssertEqual(loaded.count, 100)
        XCTAssertEqual(loaded.map(\.text), (140..<240).map(String.init))
        XCTAssertEqual(loaded.map(\.timestamp), loaded.map(\.timestamp).sorted())
    }

    func testLoadedEntriesIgnoresMalformedLines() throws {
        let now = 1_000_000.0
        let config = UserHistoryPersistence.Config(
            maxRecords: 100, maxFileSizeBytes: 1_048_576, ttlDays: 7)
        let valid = try line(.init(timestamp: now - 60, text: "有效", receipt: nil))
        let content = ["{not json", valid, ""].joined(separator: "\n")

        let loaded = UserHistoryPersistence.loadedEntries(content: content, now: now, config: config)

        XCTAssertEqual(loaded.map(\.text), ["有效"])
    }

    // MARK: - Cleanup / size trimming

    func testCleanedContentRemovesExpiredEntriesAndPreservesRecentEntries() throws {
        let now = 100 * 24 * 3600.0
        let expired = UserHistoryPersistence.Entry(
            timestamp: now - 8 * 24 * 3600, text: "过期", receipt: nil)
        let recent = UserHistoryPersistence.Entry(
            timestamp: now - 1, text: "保留", receipt: nil)
        let lines = try [expired, recent].map(line)
        let config = UserHistoryPersistence.Config(
            maxRecords: 100, maxFileSizeBytes: 1_048_576, ttlDays: 7)

        let cleaned = UserHistoryPersistence.cleanedContent(lines: lines, now: now, config: config)

        XCTAssertFalse(cleaned.contains("过期"))
        XCTAssertTrue(cleaned.contains("保留"))
        XCTAssertTrue(cleaned.hasSuffix("\n"))
    }

    func testCleanedContentTrimsOldestLinesToEightyPercentOfConfiguredFileSize() throws {
        let now = 100 * 24 * 3600.0
        let config = UserHistoryPersistence.Config(
            maxRecords: 5_000, maxFileSizeBytes: 1_048_576, ttlDays: 7)
        let payload = String(repeating: "字", count: 4_500)
        let entries = (0..<240).map {
            UserHistoryPersistence.Entry(timestamp: now - Double(240 - $0), text: payload + "#\($0)", receipt: nil)
        }
        let lines = try entries.map(line)
        let originalSize = lines.reduce(0) { $0 + $1.utf8.count + 1 }
        XCTAssertGreaterThan(originalSize, config.maxFileSizeBytes)

        let cleaned = UserHistoryPersistence.cleanedContent(lines: lines, now: now, config: config)

        XCTAssertLessThanOrEqual(cleaned.utf8.count, Int(Double(config.maxFileSizeBytes) * 0.8))
        XCTAssertGreaterThan(cleaned.utf8.count, Int(Double(config.maxFileSizeBytes) * 0.7))
        // 裁剪从最旧的一端开始，最后一条最新记录必须保留且 JSONL 结构完好。
        XCTAssertTrue(cleaned.contains("#239"))
        XCTAssertFalse(cleaned.contains("#0"))
        for line in cleaned.split(separator: "\n") {
            XCTAssertNoThrow(try JSONDecoder().decode(
                UserHistoryPersistence.Entry.self, from: Data(line.utf8)))
        }
    }

    func testCleanupFileRewritesOversizedFileAndReportsNoError() throws {
        let now = Date().timeIntervalSince1970
        let config = UserHistoryPersistence.Config(
            maxRecords: 5_000, maxFileSizeBytes: 1_048_576, ttlDays: 7)
        let payload = String(repeating: "字", count: 4_500)
        let lines = try (0..<240).map { index -> String in
            try line(.init(timestamp: now - Double(240 - index), text: payload + "#\(index)", receipt: nil))
        }
        let file = path()
        try write(lines, to: file)
        XCTAssertGreaterThan(
            (try FileManager.default.attributesOfItem(atPath: file)[.size] as? NSNumber)?.intValue ?? 0,
            config.maxFileSizeBytes)

        let error = UserHistoryPersistence.cleanupFile(at: file, config: config)

        XCTAssertNil(error)
        let size = (try FileManager.default.attributesOfItem(atPath: file)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertLessThanOrEqual(size, Int(Double(config.maxFileSizeBytes) * 0.8))
        let content = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertTrue(content.hasSuffix("\n"))
        XCTAssertGreaterThan(UserHistoryPersistence.loadedEntries(
            content: content, now: now, config: config).count, 0)
    }

    // MARK: - Append

    func testAppendEntryAppendsSingleJSONLLineWithoutRewritingFile() throws {
        let file = path()
        let first = UserHistoryPersistence.Entry(timestamp: 100, text: "第一条", receipt: nil)
        try write([try line(first)], to: file)
        let before = try String(contentsOfFile: file, encoding: .utf8)

        let second = UserHistoryPersistence.Entry(timestamp: 200, text: "第二条", receipt: nil)
        try UserHistoryPersistence.appendEntry(second, at: file)

        let after = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertTrue(after.hasPrefix(before))
        let decoded = after.split(separator: "\n").map {
            try? JSONDecoder().decode(UserHistoryPersistence.Entry.self, from: Data($0.utf8))
        }
        XCTAssertEqual(decoded.compactMap { $0 }.map(\.text), ["第一条", "第二条"])
    }

    func testAppendAndMaintainDoesNotRewriteFileBelowSizeLimit() throws {
        let file = path()
        let existing = UserHistoryPersistence.Entry(timestamp: 100, text: "已有", receipt: nil)
        try write([try line(existing)], to: file)
        let originalAttributes = try FileManager.default.attributesOfItem(atPath: file)
        let originalSize = (originalAttributes[.size] as? NSNumber)?.intValue ?? 0
        let config = UserHistoryPersistence.Config(
            maxRecords: 100, maxFileSizeBytes: 1_048_576, ttlDays: 7)

        let trimmed = try UserHistoryPersistence.appendAndMaintain(
            entry: .init(timestamp: 200, text: "新增", receipt: nil), at: file, config: config)

        XCTAssertFalse(trimmed)
        let newSize = (try FileManager.default.attributesOfItem(atPath: file)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(newSize, originalSize)
        XCTAssertLessThan(newSize, config.maxFileSizeBytes)
    }

    func testAppendAndMaintainTrimsWhenFileExceedsLimit() throws {
        let now = Date().timeIntervalSince1970
        let config = UserHistoryPersistence.Config(
            maxRecords: 5_000, maxFileSizeBytes: 1_048_576, ttlDays: 7)
        let payload = String(repeating: "字", count: 4_500)
        let file = path()
        try write(try (0..<239).map {
            try line(.init(timestamp: now - Double(239 - $0), text: payload + "\($0)", receipt: nil))
        }, to: file)

        let trimmed = try UserHistoryPersistence.appendAndMaintain(
            entry: .init(timestamp: now, text: payload + "#最新", receipt: nil),
            at: file, config: config)

        XCTAssertTrue(trimmed)
        let size = (try FileManager.default.attributesOfItem(atPath: file)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertLessThanOrEqual(size, Int(Double(config.maxFileSizeBytes) * 0.8))
        let content = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertTrue(content.contains("#最新"))
    }

    // MARK: - Serial queue

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Int] = []

        func append(_ value: Int) {
            lock.lock()
            storage.append(value)
            lock.unlock()
        }

        var values: [Int] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    func testFileOperationsUseOneSerialQueue() {
        XCTAssertFalse(UserHistoryPersistence.isOnFileQueueForTesting())
        let value = UserHistoryPersistence.withFileQueueForTesting {
            XCTAssertTrue(UserHistoryPersistence.isOnFileQueueForTesting())
            return UserHistoryPersistence.withFileQueueForTesting {
                UserHistoryPersistence.isOnFileQueueForTesting()
            }
        }
        XCTAssertTrue(value)
        XCTAssertFalse(UserHistoryPersistence.isOnFileQueueForTesting())
    }

    func testQueuedAppendsAreSerializedInSubmissionOrder() {
        let recorder = Recorder()
        for index in 0..<32 {
            UserHistoryPersistence.enqueueOnFileQueueForTesting {
                recorder.append(index)
            }
        }
        // withFileQueueForTesting 是同步 barrier：返回时上面所有排队操作都已按顺序执行完。
        UserHistoryPersistence.withFileQueueForTesting {}
        XCTAssertEqual(recorder.values, Array(0..<32))
    }
}
