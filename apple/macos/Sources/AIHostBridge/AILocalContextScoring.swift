/// Local numeric computation only; dispatch and delivery authority remain with the host.
public protocol AILocalContextScoring: Sendable {
    func score(_ request: AIL2Request) async throws -> AILocalContextScores
    func cancel(request_id: UInt64) async
}
