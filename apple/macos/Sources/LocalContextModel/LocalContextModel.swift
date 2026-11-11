import AIHostBridge
import Foundation

public enum LocalContextModelError: Error, Equatable, Sendable {
    case unavailable, busy, unknownCandidate, invalidRequest, inference
}

/// One physical request, with no pending queue. Cancellation revokes delivery, not Ort::Run.
public actor LocalContextModel: AILocalContextScoring {
    public static let identity = L2ModelIdentity(
        providerRevision: "onnxruntime-1.24.2-cpu-3ba85bd",
        modelRevision: "827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f",
        promptRevision: "local-context-v1")
    public static let modelDigest: AIL2Digest = stride(from: 0, to: 64, by: 2).map { offset in
        let start = identity.modelRevision.index(identity.modelRevision.startIndex, offsetBy: offset)
        return UInt8(identity.modelRevision[start..<identity.modelRevision.index(start, offsetBy: 2)], radix: 16)!
    }
    private let run: @Sendable (AIL2Request) async throws -> AILocalContextScores
    private var active: (token: UUID, requestID: UInt64, cancelled: Bool)?

    public init(resourceDirectory: URL) {
        let worker = LocalContextSession(resourceDirectory: resourceDirectory)
        run = { try await worker.score($0) }
    }

    init(run: @escaping @Sendable (AIL2Request) async throws -> AILocalContextScores) { self.run = run }

    public func score(_ request: AIL2Request) async throws -> AILocalContextScores {
        try Task.checkCancellation()
        guard active == nil else { throw LocalContextModelError.busy }
        let token = UUID()
        active = (token, request.request_id, false)
        defer { active = nil } // Only the physical return (including errors) releases admission.
        return try await withTaskCancellationHandler {
            let result = try await run(request)
            try Task.checkCancellation()
            guard active?.cancelled == false else { throw CancellationError() }
            return result
        } onCancel: {
            Task { await self.invalidate(token) }
        }
    }

    public func cancel(request_id: UInt64) async {
        if active?.requestID == request_id { active?.cancelled = true }
    }

    private func invalidate(_ token: UUID) {
        if active?.token == token { active?.cancelled = true }
    }
}
