// UserHistoryPersistence.swift
//
// 上屏历史持久化：旧版 JSONL 兼容读取，通过筛查的完整闭合句异步追加。
// 存储位置：~/Library/Application Support/Lingxi/user_history.jsonl
// 生产 L2 激活不读取该文件。追加与清理共用串行文件队列。

import Foundation
import AIHostBridge
import HostSupport
import os.log

struct UserHistoryPersistence {
    struct Config: Equatable, Sendable {
        let maxRecords: Int
        let maxFileSizeBytes: Int
        let ttlDays: Int

        static let `default` = Config(maxRecords: 1000, maxFileSizeBytes: 10_485_760, ttlDays: 30)

        init(maxRecords: Int, maxFileSizeBytes: Int, ttlDays: Int) {
            self.maxRecords = max(100, min(5000, maxRecords))
            self.maxFileSizeBytes = max(1_048_576, min(52_428_800, maxFileSizeBytes))
            self.ttlDays = max(7, min(90, ttlDays))
        }

        var ttlSeconds: TimeInterval { TimeInterval(ttlDays) * 24 * 3600 }

        init(configuration: LingxiConfiguration) {
            self.init(maxRecords: configuration.userHistoryMaxRecords,
                      maxFileSizeBytes: configuration.userHistoryMaxFileSizeMB * 1024 * 1024,
                      ttlDays: configuration.userHistoryTTLDays)
        }
    }

    struct Entry: Codable, Equatable, Sendable {
        let timestamp: TimeInterval
        let text: String
        let pinyin: String?
        let receiptLocation: UInt64?
        let receiptLength: UInt64?

        init(timestamp: TimeInterval, text: String, receipt: OwnCommitReceipt?) {
            self.timestamp = timestamp
            self.text = text
            self.pinyin = nil
            self.receiptLocation = receipt?.range.location
            self.receiptLength = receipt?.range.length
        }
    }

    private static let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "UserHistoryPersistence")
    private static let writes = WriteGeneration()

    private final class WriteGeneration: @unchecked Sendable {
        private let lock = NSLock()
        private var generation: UInt64 = 0

        var current: UInt64 { lock.withLock { generation } }

        func invalidate() { lock.withLock { generation &+= 1 } }
    }
    private static let fileQueueKey = DispatchSpecificKey<Void>()
    /// 唯一的串行文件队列：append、cleanup 以及体积裁剪全部在这里执行。
    private static let fileQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "com.lingxi.inputmethod.user-history", qos: .utility)
        queue.setSpecific(key: fileQueueKey, value: ())
        return queue
    }()

    static func configFromStoredConfiguration() -> Config {
        do {
            return Config(configuration: try LingxiConfigurationStore.shared.load())
        } catch {
            os_log(.error, log: logger, "[HISTORY] Failed to load history configuration; using defaults: %{public}@",
                   error.localizedDescription)
            return .default
        }
    }

    static func historyFilePath() -> String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let lingxiDir = appSupport.appendingPathComponent("Lingxi")
        try? FileManager.default.createDirectory(at: lingxiDir, withIntermediateDirectories: true)
        return lingxiDir.appendingPathComponent("user_history.jsonl").path
    }

    /// 加载时的时间截断点：未显式提供 maxAge 时使用配置的 TTL。
    static func loadCutoff(now: TimeInterval, maxAge: TimeInterval?, config: Config) -> TimeInterval {
        now - (maxAge ?? config.ttlSeconds)
    }

    /// 从文件加载最近的历史记录（同步，启动时调用）。
    /// 未提供 maxAge 时使用 config.ttlSeconds；显式 maxAge 保留旧调用方语义。
    static func load(config: Config = .default, maxAge: TimeInterval? = nil) -> [Entry] {
        load(at: nil, now: Date().timeIntervalSince1970, config: config, maxAge: maxAge)
    }

    static func load(at path: String?, now: TimeInterval, config: Config = .default,
                     maxAge: TimeInterval? = nil) -> [Entry] {
        let path = path ?? historyFilePath()
        guard FileManager.default.fileExists(atPath: path) else {
            os_log(.info, log: logger, "[HISTORY] No history file found at %{public}@", path)
            return []
        }

        do {
            let content = try String(contentsOfFile: path, encoding: .utf8)
            let entries = loadedEntries(content: content, now: now,
                                        config: config, maxAge: maxAge)
            os_log(.info, log: logger, "[HISTORY] Loaded %{public}d entries from file (total lines: %{public}d)",
                   entries.count, content.split(separator: "\n").count)
            return entries
        } catch {
            os_log(.error, log: logger, "[HISTORY] Failed to load history (corrupted file): %{public}@. Rebuilding empty file.", error.localizedDescription)
            try? FileManager.default.removeItem(atPath: path)
            try? "".write(toFile: path, atomically: true, encoding: .utf8)
            return []
        }
    }

    static func loadedEntries(content: String, now: TimeInterval, config: Config,
                              maxAge: TimeInterval? = nil) -> [Entry] {
        let lines = content.split(separator: "\n")
        let cutoff = loadCutoff(now: now, maxAge: maxAge, config: config)
        var entries: [Entry] = []
        entries.reserveCapacity(min(config.maxRecords, lines.count))

        for line in lines.reversed() {
            guard entries.count < config.maxRecords else { break }
            guard let data = line.data(using: .utf8),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  entry.timestamp >= cutoff else { continue }
            entries.insert(entry, at: 0)
        }
        return entries
    }

    static func invalidatePendingWrites() { writes.invalidate() }

    /// 筛查在排队前完成。失效只需更新内存代际，输入线程不等待文件 I/O。
    static func append(entry: Entry, at path: String? = nil) {
        let generation = writes.current
        guard InputPrivacyPolicy.sensitiveKinds(in: entry.text).isEmpty else { return }
        fileQueue.async {
            guard writes.current == generation else { return }
            let config = path == nil ? configFromStoredConfiguration() : .default
            let destination = path ?? historyFilePath()
            guard writes.current == generation else { return }
            do {
                let trimmed = try appendAndMaintain(entry: entry, at: destination, config: config)
                os_log(.debug, log: logger, "[HISTORY] Appended entry (%{public}d bytes, trimmed: %{public}d)",
                       entry.text.utf8.count, trimmed ? 1 : 0)
            } catch {
                os_log(.error, log: logger, "[HISTORY] Failed to append entry")
            }
        }
    }

    /// 追加一条记录，并按配置做体积检查。调用方必须已处于串行执行上下文中。
    /// - Returns: 是否触发了裁剪。
    @discardableResult
    static func appendAndMaintain(entry: Entry, at path: String, config: Config) throws -> Bool {
        try appendEntry(entry, at: path)
        guard fileSize(at: path) > config.maxFileSizeBytes else { return false }
        _ = cleanupFile(at: path, config: config)
        return true
    }

    /// 只追加一行 JSONL，不读全量文件。调用方必须已处于串行执行上下文中。
    static func appendEntry(_ entry: Entry, at path: String) throws {
        let data = try JSONEncoder().encode(entry)
        guard let line = String(data: data, encoding: .utf8) else { return }
        let content = line + "\n"

        if FileManager.default.fileExists(atPath: path) {
            let fileHandle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? fileHandle.close() }
            fileHandle.seekToEndOfFile()
            fileHandle.write(content.data(using: .utf8)!)
        } else {
            try content.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private static func fileSize(at path: String) -> Int {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return 0 }
        return (attrs[.size] as? NSNumber)?.intValue ?? 0
    }

    /// 仅供测试确认文件操作使用同一串行执行上下文。
    static func withFileQueueForTesting<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: fileQueueKey) != nil { return try body() }
        return try fileQueue.sync(execute: body)
    }

    static func isOnFileQueueForTesting() -> Bool {
        DispatchQueue.getSpecific(key: fileQueueKey) != nil
    }

    /// 仅供测试驱动异步排队顺序。
    static func enqueueOnFileQueueForTesting(_ body: @escaping @Sendable () -> Void) {
        fileQueue.async(execute: body)
    }

    static func fileSize() -> Int { fileSize(at: historyFilePath()) }

    static func recordCount() -> Int {
        let path = historyFilePath()
        guard FileManager.default.fileExists(atPath: path),
              let content = try? String(contentsOfFile: path, encoding: .utf8) else { return 0 }
        return content.split(separator: "\n").count
    }

    /// 按 TTL 与体积目标重算文件内容；丢弃超出 TTL 的行，再从头裁剪到目标大小的 80%。
    static func cleanedContent(lines: [String], now: TimeInterval, config: Config) -> String {
        let cutoff = loadCutoff(now: now, maxAge: nil, config: config)
        var kept = lines.filter {
            guard let data = $0.data(using: .utf8),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return false }
            return entry.timestamp >= cutoff
        }
        let targetSize = Int(Double(config.maxFileSizeBytes) * 0.8)
        var currentSize = kept.reduce(0) { $0 + $1.utf8.count + 1 }
        while currentSize > targetSize && !kept.isEmpty {
            currentSize -= kept.removeFirst().utf8.count + 1
        }
        return kept.joined(separator: "\n") + (kept.isEmpty ? "" : "\n")
    }

    /// 对已有文件执行一次清理。调用方必须已处于串行执行上下文中。
    @discardableResult
    static func cleanupFile(at path: String, config: Config) -> String? {
        do {
            let content = try String(contentsOfFile: path, encoding: .utf8)
            let lines = content.split(separator: "\n").map(String.init)
            let newContent = cleanedContent(lines: lines, now: Date().timeIntervalSince1970, config: config)
            guard newContent != content else { return nil }
            try newContent.write(toFile: path, atomically: true, encoding: .utf8)
            os_log(.info, log: logger, "[HISTORY] Cleanup completed; file size %{public}d bytes", newContent.utf8.count)
            return nil
        } catch {
            os_log(.error, log: logger, "[HISTORY] Cleanup failed: %{public}@", error.localizedDescription)
            return error.localizedDescription
        }
    }

    /// 异步清理超过 TTL 或文件大小目标的记录。
    static func cleanup(config: Config? = nil, completion: (@Sendable (String?) -> Void)? = nil) {
        fileQueue.async {
            let config = config ?? configFromStoredConfiguration()
            let path = historyFilePath()
            let errorMessage = FileManager.default.fileExists(atPath: path)
                ? cleanupFile(at: path, config: config)
                : nil
            if let completion {
                DispatchQueue.main.async { completion(errorMessage) }
            }
        }
    }
}
