// UserHistoryPersistence.swift
//
// 上屏历史持久化：JSONL 文件存储与加载，异步写入，零延迟读取。
//
// 存储位置：~/Library/Application Support/Lingxi/user_history.jsonl
// 格式：每行一条 JSON，包含 timestamp、text、pinyin（可选）、receipt_range（可选）
// 
// 策略：
// - 启动时加载最近 N 条或最近 M 小时的记录到内存
// - 运行时每次 append 异步追加文件
// - L2 请求只读内存，零文件 I/O
// - 后台定期清理超过 TTL 的旧记录

import Foundation
import AIHostBridge
import os.log

struct UserHistoryPersistence {
    struct Entry: Codable, Equatable {
        let timestamp: TimeInterval
        let text: String
        let pinyin: String?
        let receiptLocation: UInt64?
        let receiptLength: UInt64?
        
        init(timestamp: TimeInterval, text: String, receipt: OwnCommitReceipt?) {
            self.timestamp = timestamp
            self.text = text
            self.pinyin = nil  // TODO: 从 receipt 提取拼音信息（如果需要）
            self.receiptLocation = receipt?.range.location
            self.receiptLength = receipt?.range.length
        }
    }
    
    static let defaultMaxEntries = 500
    static let defaultMaxAge: TimeInterval = 24 * 3600  // 24 小时
    static let cleanupAge: TimeInterval = 30 * 24 * 3600  // 30 天
    
    private static let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "UserHistoryPersistence")
    
    /// 获取持久化文件路径
    static func historyFilePath() -> String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let lingxiDir = appSupport.appendingPathComponent("Lingxi")
        try? FileManager.default.createDirectory(at: lingxiDir, withIntermediateDirectories: true)
        return lingxiDir.appendingPathComponent("user_history.jsonl").path
    }
    
    /// 从文件加载最近的历史记录（同步，启动时调用）
    static func load(maxEntries: Int = defaultMaxEntries, maxAge: TimeInterval = defaultMaxAge) -> [Entry] {
        let path = historyFilePath()
        guard FileManager.default.fileExists(atPath: path) else {
            os_log(.info, log: logger, "[HISTORY] No history file found at %{public}@", path)
            return []
        }
        
        do {
            let content = try String(contentsOfFile: path, encoding: .utf8)
            let lines = content.split(separator: "\n")
            let now = Date().timeIntervalSince1970
            let cutoff = now - maxAge
            
            var entries: [Entry] = []
            entries.reserveCapacity(min(maxEntries, lines.count))
            
            // 从最后一行开始读取（最新的记录）
            for line in lines.reversed() {
                guard entries.count < maxEntries else { break }
                guard let data = line.data(using: .utf8),
                      let entry = try? JSONDecoder().decode(Entry.self, from: data),
                      entry.timestamp >= cutoff
                else { continue }
                entries.insert(entry, at: 0)  // 保持时间正序
            }
            
            os_log(.info, log: logger, "[HISTORY] Loaded %{public}d entries from file (total lines: %{public}d)", entries.count, lines.count)
            return entries
        } catch {
            os_log(.error, log: logger, "[HISTORY] Failed to load history: %{public}@", error.localizedDescription)
            return []
        }
    }
    
    /// 异步追加一条记录到文件
    static func append(entry: Entry) {
        DispatchQueue.global(qos: .utility).async {
            let path = historyFilePath()
            do {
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
                
                os_log(.debug, log: logger, "[HISTORY] Appended entry: %{public}@ (%{public}d bytes)", entry.text, entry.text.utf8.count)
            } catch {
                os_log(.error, log: logger, "[HISTORY] Failed to append entry: %{public}@", error.localizedDescription)
            }
        }
    }
    
    /// 异步清理超过 TTL 的旧记录（启动时或后台定期调用）
    static func cleanup(olderThan age: TimeInterval = cleanupAge) {
        DispatchQueue.global(qos: .utility).async {
            let path = historyFilePath()
            guard FileManager.default.fileExists(atPath: path) else { return }
            
            do {
                let content = try String(contentsOfFile: path, encoding: .utf8)
                let lines = content.split(separator: "\n")
                let now = Date().timeIntervalSince1970
                let cutoff = now - age
                
                var kept: [String] = []
                kept.reserveCapacity(lines.count)
                
                for line in lines {
                    guard let data = line.data(using: .utf8),
                          let entry = try? JSONDecoder().decode(Entry.self, from: data),
                          entry.timestamp >= cutoff
                    else { continue }
                    kept.append(String(line))
                }
                
                let removed = lines.count - kept.count
                guard removed > 0 else { return }
                
                let newContent = kept.joined(separator: "\n") + (kept.isEmpty ? "" : "\n")
                try newContent.write(toFile: path, atomically: true, encoding: .utf8)
                
                os_log(.info, log: logger, "[HISTORY] Cleanup removed %{public}d old entries, kept %{public}d", removed, kept.count)
            } catch {
                os_log(.error, log: logger, "[HISTORY] Cleanup failed: %{public}@", error.localizedDescription)
            }
        }
    }
}
