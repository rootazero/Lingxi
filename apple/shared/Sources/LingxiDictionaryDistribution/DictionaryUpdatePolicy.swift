import Foundation

public struct DictionaryUpdatePolicy: Codable, Sendable {
    public var automaticChecks = true
    public var automaticInstall = false
    public var ignoredReleaseID: String?
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    public var nextCheck: Date?
    public var failureCount = 0

    public init() {}

    public func shouldCheck(at date: Date, manual: Bool) -> Bool {
        manual || (automaticChecks && (nextCheck == nil || date >= nextCheck!))
    }

    public mutating func succeeded(at date: Date, jitter: TimeInterval) {
        lastAttempt = date
        lastSuccess = date
        failureCount = 0
        nextCheck = date.addingTimeInterval(86_400 + min(7_200, max(0, jitter)))
    }

    public mutating func failed(at date: Date, retryAfter: TimeInterval? = nil) {
        lastAttempt = date
        failureCount += 1
        nextCheck = date.addingTimeInterval(max([300.0, 1_800, 7_200, 86_400][min(failureCount - 1, 3)], retryAfter ?? 0))
    }

    public func shouldOffer(_ id: String, withdrawn: Bool, blocked: Set<String>) -> Bool {
        withdrawn || (id != ignoredReleaseID && !blocked.contains(id))
    }
}
