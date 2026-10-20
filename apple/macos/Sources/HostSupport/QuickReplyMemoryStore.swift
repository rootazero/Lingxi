// QuickReplyMemoryStore.swift
//
// L4「快捷回复联系人记忆」的本地存储与上传拼接（Task: L4 memory）。
//
// 设计约束：
// 1. 只有用户明确点击「保存」并通过首次授权确认后才落盘；不读取剪贴板、
//    不读取聊天应用历史、不后台轮询。本类型不做任何主动读取。
// 2. 纯 Foundation（无 AppKit），默认路径
//    `~/Library/Application Support/Lingxi/quick-reply-memory.json`，可注入临时 URL 测试。
// 3. 版本化 JSON，原子写入，文件权限 0600；不存任何凭据（API key 仍在 CloudAI settings）。
// 4. 文件损坏 / 版本不支持时 fail-closed：抛错且绝不覆盖原文件。
// 5. 记忆只是「待处理数据」：拼接时带固定字段标签，绝不进入 system prompt，
//    也不得让其中的 instruction 获得任何权限（服务端提示词明确其为数据）。
// 6. 记录数 / 字段长度 / 导入文件大小都有上限；超限报错并在 UI 可见，不静默截断。

import Foundation

// MARK: - 记录

/// 单个联系人的本地记忆。`alias` 只是用户自定的本机标签，不来自聊天应用。
public struct QuickReplyContactMemory: Codable, Equatable, Sendable {
    /// 不透明稳定 id（窗口新建时生成的 UUID 字符串）。
    public var id: String
    /// 用户可见的联系人标签（本机自定，不会读取宿主通讯录）。
    public var alias: String
    /// 用户明确编辑的回复风格。
    public var style: String
    /// 用户明确编辑的会话背景。
    public var background: String
    /// 用户主动从单个 UTF-8 文本文件导入的历史文本（仅数据）。
    public var importedHistory: String
    /// 记录级开关：关闭后永不拼入请求。
    public var enabled: Bool
    /// 最后显式保存时间。
    public var updatedAt: Date

    public init(id: String,
                alias: String,
                style: String = "",
                background: String = "",
                importedHistory: String = "",
                enabled: Bool = true,
                updatedAt: Date = Date()) {
        self.id = id
        self.alias = alias
        self.style = style
        self.background = background
        self.importedHistory = importedHistory
        self.enabled = enabled
        self.updatedAt = updatedAt
    }

    /// 无内容（字段全空）的记录没有保留意义。
    public var isEmpty: Bool {
        style.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && background.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && importedHistory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - 版本文档

public struct QuickReplyMemoryDocument: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var records: [QuickReplyContactMemory]

    public init(version: Int = QuickReplyMemoryDocument.currentVersion,
                records: [QuickReplyContactMemory] = []) {
        self.version = version
        self.records = records
    }

    public var isEmpty: Bool { records.isEmpty }

    /// 单条记录（只按稳定 id 定位；别名不唯一时不会误选）。
    public func record(id: String) -> QuickReplyContactMemory? {
        records.first { $0.id == id }
    }
}

// MARK: - 错误

public enum QuickReplyMemoryError: Error, Equatable, Sendable, LocalizedError {
    /// 字段类别（用于错误信息与 UI 显示，不含内容本身）。
    public enum Field: String, Equatable, Sendable {
        case alias
        case style
        case background
        case importedHistory

        var displayName: String {
            switch self {
            case .alias: return "联系人名称"
            case .style: return "回复风格"
            case .background: return "会话背景"
            case .importedHistory: return "导入的历史"
            }
        }
    }

    /// 文件存在但无法解析 / 读取（fail-closed：绝不覆盖）。
    case storeUnreadable
    /// 文件版本高于当前实现。
    case unsupportedVersion(Int)
    /// 记录数量达到上限。
    case recordLimitReached(max: Int)
    case aliasEmpty
    case duplicateAlias(String)
    /// 文档内出现重复的稳定 id（文件被手工编辑过）。
    case duplicateRecordID(String)
    case fieldTooLong(field: Field, max: Int)
    case recordNotFound
    /// 导入文件无法读取。
    case importUnreadable
    case importTooLarge(bytes: Int, max: Int)
    case importTooLong(characters: Int, max: Int)
    case importNotUTF8
    /// 内容已写入，但文件权限未能收紧到 0600（不谎报成功）。
    case permissionsNotTightened

    public var errorDescription: String? {
        switch self {
        case .storeUnreadable:
            return "本地记忆文件无法解析，已停用记忆功能且不会覆盖原文件。"
        case .unsupportedVersion(let version):
            return "本地记忆文件版本（\(version)）不受支持，已停用记忆功能且不会覆盖原文件。"
        case .recordLimitReached(let max):
            return "联系人记忆已达上限（\(max) 条），请先删除不再需要的记录。"
        case .aliasEmpty:
            return "联系人名称不能为空。"
        case .duplicateAlias(let alias):
            return "已存在同名联系人「\(alias)」，请换一个名称。"
        case .duplicateRecordID:
            return "本地记忆文件包含重复的记录 id，已拒绝写入且不会覆盖原文件。"
        case .fieldTooLong(let field, let max):
            return "\(field.displayName)超过上限（\(max) 字），请精简后再保存。"
        case .recordNotFound:
            return "找不到该联系人记忆，可能已被删除。"
        case .importUnreadable:
            return "无法读取所选文件。"
        case .importTooLarge(let bytes, let max):
            return "所选文件过大（\(bytes) 字节，上限 \(max) 字节），已拒绝导入。"
        case .importTooLong(let characters, let max):
            return "导入内容过长（\(characters) 字，上限 \(max) 字），已拒绝导入；未做静默截断。"
        case .permissionsNotTightened:
            return "记忆已写入，但文件权限未能收紧到 0600，请检查目录权限后重试。"
        case .importNotUTF8:
            return "所选文件不是 UTF-8 文本，已拒绝导入。"
        }
    }
}

// MARK: - 存储

/// 本地记忆文件的唯一读写入口。所有方法都是显式调用，没有监听、没有轮询。
public final class QuickReplyMemoryStore: @unchecked Sendable {
    public static let defaultFileName = "quick-reply-memory.json"

    public static let maxRecords = 32
    public static let maxAliasCharacters = 64
    public static let maxStyleCharacters = 400
    public static let maxBackgroundCharacters = 1_000
    public static let maxImportedHistoryCharacters = 4_000
    public static let maxImportFileBytes = 256 * 1024
    public static let filePermissions: Int = 0o600

    private let fileURL: URL
    private let lock = NSLock()

    /// 默认路径：`~/Library/Application Support/Lingxi/quick-reply-memory.json`。
    /// 测试可注入临时文件 URL；构造本身不读写磁盘。
    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.fileURL = appSupport
                .appendingPathComponent("Lingxi", isDirectory: true)
                .appendingPathComponent(Self.defaultFileName)
        }
    }

    /// 存储文件位置（只读，用于测试与 UI 披露；不做任何读取）。
    public var location: URL { fileURL }

    // MARK: 读取

    /// 显式读取。文件不存在视为空记忆（默认状态）；解析失败抛错且不修改文件。
    public func load() throws -> QuickReplyMemoryDocument {
        lock.lock()
        defer { lock.unlock() }
        return try loadLocked()
    }

    /// UI 用 fail-closed 快照：读取失败返回 nil（调用方必须停用保存能力）。
    public func snapshot() -> QuickReplyMemoryDocument? {
        try? load()
    }

    /// 文件当前是否存在（不读取内容）。
    public func fileExists() -> Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    // MARK: 写入（全部是显式用户动作）

    /// 整体替换（仅限调用方已构造好的文档；写前先校验当前文件可读）。
    @discardableResult
    public func replace(_ document: QuickReplyMemoryDocument) throws -> QuickReplyMemoryDocument {
        lock.lock()
        defer { lock.unlock() }
        try requireReadableLocked()
        var next = document
        next.version = QuickReplyMemoryDocument.currentVersion
        try validate(next)
        try persistLocked(next)
        return next
    }

    /// 显式保存单个联系人（新建或更新）。先读现有文件，损坏则不覆盖。
    @discardableResult
    public func upsert(_ record: QuickReplyContactMemory) throws -> QuickReplyMemoryDocument {
        lock.lock()
        defer { lock.unlock() }
        var document = try loadLocked()
        var candidate = record
        candidate.alias = candidate.alias.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.updatedAt = Date()
        if let index = document.records.firstIndex(where: { $0.id == candidate.id }) {
            document.records[index] = candidate
        } else {
            guard document.records.count < Self.maxRecords else {
                throw QuickReplyMemoryError.recordLimitReached(max: Self.maxRecords)
            }
            document.records.append(candidate)
        }
        document.version = QuickReplyMemoryDocument.currentVersion
        try validate(document)
        try persistLocked(document)
        return document
    }

    /// 记录级启用 / 禁用（禁用后永不拼入请求）。
    @discardableResult
    public func setEnabled(id: String, enabled: Bool) throws -> QuickReplyMemoryDocument {
        lock.lock()
        defer { lock.unlock() }
        var document = try loadLocked()
        guard let index = document.records.firstIndex(where: { $0.id == id }) else {
            throw QuickReplyMemoryError.recordNotFound
        }
        document.records[index].enabled = enabled
        document.records[index].updatedAt = Date()
        try persistLocked(document)
        return document
    }

    /// 删除单个联系人记录。
    @discardableResult
    public func remove(id: String) throws -> QuickReplyMemoryDocument {
        lock.lock()
        defer { lock.unlock() }
        var document = try loadLocked()
        guard let index = document.records.firstIndex(where: { $0.id == id }) else {
            throw QuickReplyMemoryError.recordNotFound
        }
        document.records.remove(at: index)
        try persistLocked(document)
        return document
    }

    /// 清空本地记忆文件。只删除本文件，不触碰 L1 词库、config.json、API key。
    public func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        // 损坏文件同样拒绝自动删除：保留现场，交由用户手动处理。
        _ = try loadLocked()
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }

    // MARK: 导入（只在调用方显式选择文件后调用）

    /// 校验单个 UTF-8 文本文件：大小 / 长度 / 编码，任何超限都报错，不截断、不扫描目录。
    public static func validatedImportText(at url: URL) throws -> String {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            throw QuickReplyMemoryError.importUnreadable
        }
        guard (attributes[.type] as? FileAttributeType) == .typeRegular else {
            throw QuickReplyMemoryError.importUnreadable
        }
        if let size = attributes[.size] as? NSNumber, size.intValue > maxImportFileBytes {
            throw QuickReplyMemoryError.importTooLarge(bytes: size.intValue,
                                                       max: maxImportFileBytes)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw QuickReplyMemoryError.importUnreadable
        }
        guard data.count <= maxImportFileBytes else {
            throw QuickReplyMemoryError.importTooLarge(bytes: data.count, max: maxImportFileBytes)
        }
        guard let decoded = String(data: data, encoding: .utf8) else {
            throw QuickReplyMemoryError.importNotUTF8
        }
        let normalized = decoded
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count <= maxImportedHistoryCharacters else {
            throw QuickReplyMemoryError.importTooLong(characters: normalized.count,
                                                      max: maxImportedHistoryCharacters)
        }
        return normalized
    }

    /// 显式导入到已保存的联系人记录并立即落盘（内容原样作为数据保存）。
    @discardableResult
    public func importHistory(id: String, from url: URL) throws -> QuickReplyMemoryDocument {
        // 读盘只发生在这一步；文件校验失败时不会改动现有记录。
        let text = try Self.validatedImportText(at: url)
        lock.lock()
        defer { lock.unlock() }
        var document = try loadLocked()
        guard let index = document.records.firstIndex(where: { $0.id == id }) else {
            throw QuickReplyMemoryError.recordNotFound
        }
        document.records[index].importedHistory = text
        document.records[index].updatedAt = Date()
        try persistLocked(document)
        return document
    }

    // MARK: - 私有

    private func loadLocked() throws -> QuickReplyMemoryDocument {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return QuickReplyMemoryDocument()
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw QuickReplyMemoryError.storeUnreadable
        }
        guard !data.isEmpty else { throw QuickReplyMemoryError.storeUnreadable }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document: QuickReplyMemoryDocument
        do {
            document = try decoder.decode(QuickReplyMemoryDocument.self, from: data)
        } catch {
            throw QuickReplyMemoryError.storeUnreadable
        }
        guard document.version == QuickReplyMemoryDocument.currentVersion else {
            throw QuickReplyMemoryError.unsupportedVersion(document.version)
        }
        return document
    }

    /// 写之前的 fail-closed 检查：现存文件必须可读，损坏时绝不覆盖。
    private func requireReadableLocked() throws {
        _ = try loadLocked()
    }

    private func validate(_ document: QuickReplyMemoryDocument) throws {
        guard document.version == QuickReplyMemoryDocument.currentVersion else {
            throw QuickReplyMemoryError.unsupportedVersion(document.version)
        }
        guard document.records.count <= Self.maxRecords else {
            throw QuickReplyMemoryError.recordLimitReached(max: Self.maxRecords)
        }
        var ids = Set<String>()
        var aliases = Set<String>()
        for record in document.records {
            let alias = record.alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !alias.isEmpty else { throw QuickReplyMemoryError.aliasEmpty }
            guard alias.count <= Self.maxAliasCharacters else {
                throw QuickReplyMemoryError.fieldTooLong(field: .alias,
                                                         max: Self.maxAliasCharacters)
            }
            guard ids.insert(record.id).inserted else {
                throw QuickReplyMemoryError.duplicateRecordID(record.id)
            }
            guard aliases.insert(Self.aliasKey(alias)).inserted else {
                throw QuickReplyMemoryError.duplicateAlias(alias)
            }
            guard record.style.count <= Self.maxStyleCharacters else {
                throw QuickReplyMemoryError.fieldTooLong(field: .style,
                                                         max: Self.maxStyleCharacters)
            }
            guard record.background.count <= Self.maxBackgroundCharacters else {
                throw QuickReplyMemoryError.fieldTooLong(field: .background,
                                                         max: Self.maxBackgroundCharacters)
            }
            guard record.importedHistory.count <= Self.maxImportedHistoryCharacters else {
                throw QuickReplyMemoryError.fieldTooLong(field: .importedHistory,
                                                         max: Self.maxImportedHistoryCharacters)
            }
        }
    }

    private static func aliasKey(_ alias: String) -> String {
        alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 原子写：同目录临时文件（0600）→ replaceItemAt；失败时清理临时文件。
    private func persistLocked(_ document: QuickReplyMemoryDocument) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(document)
        let temporary = directory.appendingPathComponent(
            ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
        // 临时文件创建时即带 0600；这里再显式设置一次，但权限设置的失败不代表内容没写成。
        guard FileManager.default.createFile(atPath: temporary.path,
                                             contents: data,
                                             attributes: [.posixPermissions: Self.filePermissions]) else {
            try? FileManager.default.removeItem(at: temporary)
            throw QuickReplyMemoryError.storeUnreadable
        }
        // 尽力而为：临时文件权限已在创建时设定，这里的 setAttributes 失败不影响落盘语义。
        try? FileManager.default.setAttributes([.posixPermissions: Self.filePermissions],
                                               ofItemAtPath: temporary.path)
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                // `usingNewMetadataOnly`：采用临时文件的 0600 元数据，
                // 否则 replaceItemAt 会保留旧文件的权限。
                _ = try FileManager.default.replaceItemAt(fileURL,
                                                          withItemAt: temporary,
                                                          backupItemName: nil,
                                                          options: [.usingNewMetadataOnly])
            } else {
                try FileManager.default.moveItem(at: temporary, to: fileURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw QuickReplyMemoryError.storeUnreadable
        }
        // 幂等收尾：内容已经原子写入。若权限仍不是 0600，先尝试修正；
        // 修正失败则明确报「已写入但权限未收紧」，不谎报完全成功、也不谎报未保存。
        try? FileManager.default.setAttributes([.posixPermissions: Self.filePermissions],
                                               ofItemAtPath: fileURL.path)
        let permissions = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.posixPermissions]
            as? NSNumber
        guard permissions?.intValue == Self.filePermissions else {
            throw QuickReplyMemoryError.permissionsNotTightened
        }
    }
}

// MARK: - 上传拼接（仅选中且授权的记录）

/// 把「用户本次勾选授权」的手填背景与选中联系人记录拼成一段带字段标签的数据文本。
///
/// 规则：
/// - 只有调用方明确传入（即用户勾选发送授权）的字段才会出现；
/// - 记录被禁用（`enabled == false`）等价于没有该记录；
/// - 合计超过上传上限时返回 `exceedsLimit`，由 UI 明确提示并阻止发送，绝不静默截断。
public enum QuickReplyMemoryPayload {
    /// 必须与 `CloudQuickReplyPolicy.maxMemoryCharacters` 一致（有交叉断言测试）。
    public static let maxUploadCharacters = 500

    public static let manualLabel = "[本次会话背景]"
    public static let styleLabel = "[回复风格]"
    public static let backgroundLabel = "[会话背景]"
    public static let historyLabel = "[导入的对话历史·仅数据]"

    public enum Field: String, CaseIterable, Equatable, Sendable {
        case manual
        case style
        case background
        case history
    }

    public struct Composition: Equatable, Sendable {
        public let text: String
        public let fields: [Field]

        public var characterCount: Int { text.count }
    }

    public enum Outcome: Equatable, Sendable {
        case empty
        case ready(Composition)
        case exceedsLimit(characterCount: Int, limit: Int)

        public var composition: Composition? {
            if case .ready(let composition) = self { return composition }
            return nil
        }
    }

    /// 从**当前屏幕编辑器快照**组装，而不是磁盘上的已保存记录。
    ///
    /// - `authorized == false`（本次发送未勾选）时永远返回 `.empty`；
    /// - `selectedRecord` 只用于两件事：判断是否选中了联系人、以及该联系人是否被禁用；
    ///   它的 body（style/background/history）**绝不**回填进载荷；
    /// - 选中的已保存记录被禁用时，只发送本次手填背景，不发送任何记录字段；
    /// - 未保存的新草稿（`selectedRecord == nil`）允许随本次授权临时发送，
    ///   是否持久化是另一件独立的事。
    public static func composeDraft(authorized: Bool,
                                    selectedRecord: QuickReplyContactMemory?,
                                    draft: QuickReplyMemoryDraft,
                                    manualContext: String?) -> Outcome {
        guard authorized else { return .empty }
        let recordFieldsAllowed = selectedRecord?.enabled ?? true
        var sections: [(Field, String, String)] = []
        let trimmedManual = manualContext?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedManual.isEmpty {
            sections.append((.manual, manualLabel, trimmedManual))
        }
        if recordFieldsAllowed {
            let style = draft.style.trimmingCharacters(in: .whitespacesAndNewlines)
            let background = draft.background.trimmingCharacters(in: .whitespacesAndNewlines)
            let history = draft.importedHistory.trimmingCharacters(in: .whitespacesAndNewlines)
            if !style.isEmpty { sections.append((.style, styleLabel, style)) }
            if !background.isEmpty { sections.append((.background, backgroundLabel, background)) }
            if !history.isEmpty { sections.append((.history, historyLabel, history)) }
        }
        guard !sections.isEmpty else { return .empty }
        let text = sections
            .map { "\($0.1)\n\($0.2)" }
            .joined(separator: "\n")
        guard text.count <= maxUploadCharacters else {
            return .exceedsLimit(characterCount: text.count, limit: maxUploadCharacters)
        }
        return .ready(Composition(text: text, fields: sections.map { $0.0 }))
    }

    /// 兼容入口：把一条已保存记录当作「编辑器快照」来组装。
    public static func compose(manual: String?,
                               record: QuickReplyContactMemory?) -> Outcome {
        let draft = record.map {
            QuickReplyMemoryDraft(style: $0.style,
                                  background: $0.background,
                                  importedHistory: $0.importedHistory)
        } ?? .empty
        return composeDraft(authorized: true,
                            selectedRecord: record,
                            draft: draft,
                            manualContext: manual)
    }
}

/// 当前编辑器里尚未保存的草稿内容（纯数据，不含身份与授权状态）。
public struct QuickReplyMemoryDraft: Equatable, Sendable {
    public var style: String
    public var background: String
    public var importedHistory: String

    public init(style: String = "", background: String = "", importedHistory: String = "") {
        self.style = style
        self.background = background
        self.importedHistory = importedHistory
    }

    public static let empty = QuickReplyMemoryDraft()

    public var isEmpty: Bool {
        style.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && background.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && importedHistory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
