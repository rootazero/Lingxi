import Foundation
import LingxiIOSShared

public enum IOSSelectionIntent: UInt32, Sendable { case passive = 0, explicit = 1 }

@MainActor
public protocol IOSRustEngine: AnyObject {
    func process(_ event: IOSInputEvent, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame
    func setScheme(_ scheme: IOSInputScheme) throws(IOSHostError) -> IOSFrame
    func maintain(nowMs: UInt64) throws(IOSHostError) -> IOSFrame?
    func persist() throws(IOSHostError)
    func destroy()
}

public extension IOSRustEngine {
    func process(_ event: IOSInputEvent) throws(IOSHostError) -> IOSFrame {
        try process(event, selectionIntent: .passive)
    }
}

/// Validated once at construction. Task 3 supplies extension-owned paths;
/// engine calls trust this value and never repeat filesystem validation.
public struct IOSRustHostConfiguration: Sendable {
    public let dictionaryPath: String
    public let domainPath: String?
    public let learningDirectoryPath: String?
    /// One boundary result for the caller to report once, not once per key.
    public let learningDirectoryUnavailable: Bool
    public let scheme: IOSInputScheme
    public let pageSize: UInt32
    public let englishCandidatesEnabled = false
    public let emojiCandidatesEnabled = false

    public init(
        dictionaryPath: String, domainPath: String? = nil, learningDirectoryPath: String? = nil,
        scheme: IOSInputScheme = .quanpin, pageSize: UInt32 = 9
    ) throws(IOSHostError) {
        guard Self.isAbsolutePath(dictionaryPath), (1...64).contains(pageSize) else {
            throw .invalidConfiguration("absolute dictionary path and page size 1...64 required")
        }
        let files = FileManager.default
        guard Self.isReadableRegularFile(dictionaryPath, files: files) else {
            throw .invalidConfiguration("dictionary file unavailable")
        }
        if let domainPath, !Self.isReadableRegularFile(domainPath, files: files) {
            throw .invalidConfiguration("domain dictionary file unavailable")
        }
        if let learningDirectoryPath, !Self.isAbsolutePath(learningDirectoryPath) {
            throw .invalidConfiguration("absolute learning directory required")
        }
        var isDirectory: ObjCBool = false
        let learningAvailable: Bool
        if let learningDirectoryPath {
            learningAvailable = files.fileExists(atPath: learningDirectoryPath, isDirectory: &isDirectory)
                && isDirectory.boolValue && files.isReadableFile(atPath: learningDirectoryPath)
                && files.isWritableFile(atPath: learningDirectoryPath)
        } else {
            learningAvailable = false
        }
        self.dictionaryPath = dictionaryPath
        self.domainPath = domainPath
        self.learningDirectoryPath = learningAvailable ? learningDirectoryPath : nil
        self.learningDirectoryUnavailable = learningDirectoryPath != nil && !learningAvailable
        self.scheme = scheme
        self.pageSize = pageSize
    }

    private static func isReadableRegularFile(_ path: String, files: FileManager) -> Bool {
        guard isAbsolutePath(path), files.isReadableFile(atPath: path) else { return false }
        var isDirectory: ObjCBool = false
        return files.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func isAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.utf8.contains(0)
    }
}
