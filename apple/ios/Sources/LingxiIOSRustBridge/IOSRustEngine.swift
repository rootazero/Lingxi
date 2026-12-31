import Foundation
import LingxiAIShared
import LingxiDictionaryStorage
import LingxiIOSShared

public enum IOSSelectionIntent: UInt32, Sendable { case passive = 0, explicit = 1 }

@MainActor
public protocol IOSRustEngine: AnyObject {
    func finishSelection(token: UInt64, accepted: Bool) throws(IOSHostError)
    func process(_ event: IOSInputEvent, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame
    func setScheme(_ scheme: IOSInputScheme) throws(IOSHostError) -> IOSFrame
    func maintain(nowMs: UInt64) throws(IOSHostError) -> IOSFrame?
    func persist() throws(IOSHostError)
    func destroy()
    var learningAvailable: Bool { get }
    var learningDiagnostic: String? { get }
    var auxiliaryDiagnostic: String? { get }
    func canAcceptInputKey(_ key: UInt8) -> Bool
}

/// AI operations share the Track A handle; L1-only adapters need not implement them.
@MainActor
public protocol IOSRustAIEngine: IOSRustEngine {
    func manualL2(_ identity: IOSAIIdentity, nowMs: UInt64) throws(IOSHostError) -> (action: UInt32, batch: IOSAIBatch)
    func processAI(_ event: IOSAIEvent) throws(IOSHostError) -> IOSAIBatch
    func deliverAI(_ result: IOSAIResult, nowMs: UInt64) throws(IOSHostError) -> IOSAIBatch
    func aiSnapshot() throws(IOSHostError) -> IOSAIBatch
    func setFirstRowCount(_ count: UInt32, generation: UInt64) throws(IOSHostError)
    func selectL2Candidate(tokenID: UInt64, generation: UInt64, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame
}

@MainActor
public protocol IOSRustPromotionEngine: IOSRustAIEngine {
    func restoreL1View(generation: UInt64, nowMs: UInt64) throws(IOSHostError) -> IOSFrame
    func promotionReadiness(generation: UInt64) throws(IOSHostError) -> L2PromotionReadiness
    func applyPromotion(generation: UInt64, displayRevision: UInt64, stableID: UInt64) throws(IOSHostError) -> IOSFrame
    func promotionSnapshot(generation: UInt64) throws(IOSHostError) -> L2PromotionSnapshot
    func selectPromotionTarget(generation: UInt64, displayRevision: UInt64, stableID: UInt64,
                               selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame
}

@MainActor
public protocol IOSRustStatisticsHost: AnyObject {
    func setStatisticsDay(_ day: UInt32) throws(IOSHostError)
    func statistics() throws(IOSHostError) -> IOSStatisticsSnapshot
    func learningStatistics() throws(IOSHostError) -> IOSLearningStatisticsSnapshot
    func dictionaryInfo() throws(IOSHostError) -> IOSDictionaryInfoSnapshot
    func clearLearningStatistics() throws(IOSHostError) -> IOSFrame
    func persist() throws(IOSHostError)
    func destroy()
}

public extension IOSRustEngine {
    func finishSelection(token: UInt64, accepted: Bool) throws(IOSHostError) {
        throw .invalidFrame("Unexpected selection token")
    }

    var learningAvailable: Bool { true }
    var learningDiagnostic: String? { nil }
    var auxiliaryDiagnostic: String? { nil }
    func canAcceptInputKey(_ key: UInt8) -> Bool { false }

    func process(_ event: IOSInputEvent) throws(IOSHostError) -> IOSFrame {
        try process(event, selectionIntent: .passive)
    }
}

/// Validated once at construction. Task 3 supplies extension-owned paths;
/// engine calls trust this value and never repeat filesystem validation.
public struct IOSRustHostConfiguration: Sendable {
    public let dictionaryPath: String
    public let domainPath: String?
    public let distribution: DictionaryHostResources?
    public let levelsPath: String?
    public let learningDirectoryPath: String?
    /// One boundary result for the caller to report once, not once per key.
    public let learningDirectoryUnavailable: Bool
    public let scheme: IOSInputScheme
    public let pageSize: UInt32
    public let jianpinEnabled: Bool
    public let fuzzyMask: UInt32
    public let learningEnabled: Bool
    public let englishCandidatesEnabled: Bool
    public let emojiCandidatesEnabled: Bool
    public let showPinyinInCandidates: Bool
    public let chinesePunctuationMode: IOSPunctuationMode
    public let englishPunctuationMode: IOSPunctuationMode
    public let smartPunctuationEnabled: Bool
    /// v5 also uses this path's directory to find CEFR levels.
    public let englishPath: String?
    public let emojiPath: String?
    /// Calendar day is supplied by the Swift host; Rust never reads a clock.
    public let statisticsDay: UInt32
    public let auxiliary: IOSAuxiliarySettings
    /// Nil while auxiliary codes and annotations are both off.
    public let auxiliaryTable: AuxiliaryTableResolution?

    public init(
        dictionaryPath: String, domainPath: String? = nil, learningDirectoryPath: String? = nil,
        scheme: IOSInputScheme = .quanpin, pageSize: UInt32 = UInt32(IOSConfiguration.defaultPageSize),
        jianpinEnabled: Bool = true, fuzzyMask: UInt32 = 0, learningEnabled: Bool = true,
        englishCandidatesEnabled: Bool = true, emojiCandidatesEnabled: Bool = true,
        showPinyinInCandidates: Bool = false,
        chinesePunctuationMode: IOSPunctuationMode = .fullwidth,
        englishPunctuationMode: IOSPunctuationMode = .halfwidth,
        smartPunctuationEnabled: Bool = true, englishPath: String? = nil, emojiPath: String? = nil,
        statisticsDay: UInt32 = IOSStatisticsDay.current(),
        auxiliary: IOSAuxiliarySettings = IOSAuxiliarySettings(), auxiliaryTable: AuxiliaryTableResolution? = nil,
        distribution: DictionaryHostResources? = nil, levelsPath: String? = nil
    ) throws(IOSHostError) {
        guard Self.isAbsolutePath(dictionaryPath) else {
            throw .invalidConfiguration("absolute dictionary path required")
        }
        let files = FileManager.default
        guard Self.isReadableRegularFile(dictionaryPath, files: files) else {
            throw .invalidConfiguration("dictionary file unavailable")
        }
        if let domainPath, !domainPath.split(separator: "\n").allSatisfy({ Self.isReadableRegularFile(String($0), files: files) }) {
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
        let knownFuzzyMask = IOSFuzzyRule.allCases.reduce(UInt32(0)) { $0 | $1.maskBit }
        guard fuzzyMask & ~knownFuzzyMask == 0 else {
            throw .invalidConfiguration("unknown fuzzy rule bit")
        }
        let validEnglishPath = Self.optionalResourcePath(englishPath, files: files)
        let validEmojiPath = Self.optionalResourcePath(emojiPath, files: files)
        self.dictionaryPath = dictionaryPath
        self.domainPath = domainPath
        self.distribution = distribution
        self.levelsPath = levelsPath
        self.learningDirectoryPath = learningAvailable ? learningDirectoryPath : nil
        self.learningDirectoryUnavailable = learningDirectoryPath != nil && !learningAvailable
        self.scheme = scheme
        self.pageSize = min(max(pageSize, UInt32(IOSConfiguration.pageSizeRange.lowerBound)),
            UInt32(IOSConfiguration.pageSizeRange.upperBound))
        self.jianpinEnabled = jianpinEnabled
        self.fuzzyMask = fuzzyMask
        self.learningEnabled = learningEnabled
        self.englishPath = validEnglishPath
        self.emojiPath = validEmojiPath
        // Preserve the old explicit levels-only locator for direct file-path callers.
        // Distribution callers pass levels separately and only English into the ABI.
        self.englishCandidatesEnabled = englishCandidatesEnabled && !(distribution == nil
            && validEnglishPath.map { URL(fileURLWithPath: $0).lastPathComponent == IOSResourcePaths.levelsFileName } == true)
        self.emojiCandidatesEnabled = emojiCandidatesEnabled
        self.showPinyinInCandidates = showPinyinInCandidates
        self.chinesePunctuationMode = chinesePunctuationMode
        self.englishPunctuationMode = englishPunctuationMode
        self.smartPunctuationEnabled = smartPunctuationEnabled
        self.statisticsDay = statisticsDay
        self.auxiliary = auxiliary
        self.auxiliaryTable = auxiliaryTable
    }

    func withoutLearningDirectory() -> Self {
        Self(copying: self, learningDirectoryPath: nil, learningDirectoryUnavailable: true)
    }

    private init(copying source: Self, learningDirectoryPath: String?, learningDirectoryUnavailable: Bool) {
        dictionaryPath = source.dictionaryPath
        domainPath = source.domainPath
        distribution = source.distribution
        levelsPath = source.levelsPath
        self.learningDirectoryPath = learningDirectoryPath
        self.learningDirectoryUnavailable = learningDirectoryUnavailable
        scheme = source.scheme
        pageSize = source.pageSize
        jianpinEnabled = source.jianpinEnabled
        fuzzyMask = source.fuzzyMask
        learningEnabled = false
        englishCandidatesEnabled = source.englishCandidatesEnabled
        emojiCandidatesEnabled = source.emojiCandidatesEnabled
        showPinyinInCandidates = source.showPinyinInCandidates
        chinesePunctuationMode = source.chinesePunctuationMode
        englishPunctuationMode = source.englishPunctuationMode
        smartPunctuationEnabled = source.smartPunctuationEnabled
        englishPath = source.englishPath
        emojiPath = source.emojiPath
        statisticsDay = source.statisticsDay
        auxiliary = source.auxiliary
        auxiliaryTable = source.auxiliaryTable
    }

    public init(
        dictionaryPath: String, domainPath: String? = nil, learningDirectoryPath: String? = nil,
        configuration: IOSConfiguration, englishPath: String? = nil, emojiPath: String? = nil,
        statisticsDay: UInt32 = IOSStatisticsDay.current(), auxiliaryTable: AuxiliaryTableResolution? = nil,
        distribution: DictionaryHostResources? = nil, levelsPath: String? = nil
    ) throws(IOSHostError) {
        try self.init(dictionaryPath: dictionaryPath, domainPath: domainPath,
            learningDirectoryPath: learningDirectoryPath, scheme: configuration.inputScheme,
            pageSize: UInt32(configuration.pageSize), jianpinEnabled: configuration.jianpinEnabled,
            fuzzyMask: configuration.fuzzyMask,
            learningEnabled: !configuration.privacyMode && !configuration.learningPaused,
            englishCandidatesEnabled: configuration.englishCandidatesEnabled,
            emojiCandidatesEnabled: configuration.emojiCandidatesEnabled,
            showPinyinInCandidates: configuration.showPinyinInCandidates,
            chinesePunctuationMode: configuration.chinesePunctuationMode,
            englishPunctuationMode: configuration.englishPunctuationMode,
            smartPunctuationEnabled: configuration.smartPunctuationEnabled,
            englishPath: englishPath, emojiPath: emojiPath, statisticsDay: statisticsDay,
            auxiliary: configuration.auxiliaryCode, auxiliaryTable: auxiliaryTable,
            distribution: distribution, levelsPath: levelsPath)
    }

    public init(
        resources: IOSResourcePaths, configuration: IOSConfiguration,
        statisticsDay: UInt32 = IOSStatisticsDay.current()
    ) throws(IOSHostError) {
        let auxiliaryTable = Self.auxiliaryTable(for: configuration.auxiliaryCode,
                                                 sharedDirectory: resources.sharedDirectoryURL)
        try self.init(dictionaryPath: resources.dictionaryPath, domainPath: resources.domainPath,
            learningDirectoryPath: resources.learningDirectoryPath, configuration: configuration,
            englishPath: resources.englishPath, emojiPath: resources.emojiPath,
            statisticsDay: statisticsDay, auxiliaryTable: auxiliaryTable,
            distribution: resources.distribution, levelsPath: resources.levelsPath)
    }

    /// Read-only: the keyboard extension resolves here and must not migrate or create anything.
    private static func auxiliaryTable(for settings: IOSAuxiliarySettings,
                                       sharedDirectory: URL?) -> AuxiliaryTableResolution? {
        guard settings.usesTable else { return nil }
        let reference = settings.selectedTable ?? .defaultTable
        guard let sharedDirectory else { return .unavailable(reference, reason: "无法访问共享容器，辅助码表不可用。") }
        do {
            return try AuxiliaryTableLibrary.configured(directory: sharedDirectory, access: .readOnly)
                .resolve(stored: settings.storedSelection(sharedDirectory: sharedDirectory))
        } catch {
            return .unavailable(reference, reason: "无法读取辅助码表：\(error.localizedDescription)")
        }
    }

    private static func isReadableRegularFile(_ path: String, files: FileManager) -> Bool {
        guard isAbsolutePath(path), files.isReadableFile(atPath: path) else { return false }
        var isDirectory: ObjCBool = false
        return files.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func optionalResourcePath(_ path: String?, files: FileManager) -> String? {
        guard let path, isReadableRegularFile(path, files: files) else { return nil }
        return path
    }

    private static func isAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.utf8.contains(0)
    }
}
