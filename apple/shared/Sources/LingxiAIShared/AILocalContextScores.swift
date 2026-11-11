import Foundation

/// Bounded local-only numeric scores. No provider text or cloud decision is carried here.
public struct AILocalCandidateScore: Equatable, Sendable {
    public let source_digest: AIL2Digest
    public let with_context: Float
    public let without_context: Float

    public init(source_digest: AIL2Digest, with_context: Float, without_context: Float) {
        self.source_digest = source_digest
        self.with_context = with_context
        self.without_context = without_context
    }
}

public struct AILocalContextScores: Equatable, Sendable {
    public let request: AIL2RequestStamp
    public let model_digest: AIL2Digest
    public let policy_version: UInt32
    public let context_digest: AIL2Digest
    public let scores: [AILocalCandidateScore]

    public init(request: AIL2RequestStamp, model_digest: AIL2Digest, policy_version: UInt32,
                context_digest: AIL2Digest, scores: [AILocalCandidateScore]) {
        self.request = request
        self.model_digest = model_digest
        self.policy_version = policy_version
        self.context_digest = context_digest
        self.scores = scores
    }
}

public enum AILocalContextScoreWireLimit {
    public static let maxItems = 12
    public static let itemBytes = 40
    public static let ownedBytes = 16_384
}

public enum AILocalContextScoreWireCodec {
    public static func encode(_ value: AILocalContextScores) throws -> Data {
        try validate(value)
        var writer = AIL2WireResultWriter()
        writer.appendU32(AIL2WireTag.schema)
        writer.appendU32(AIL2WireTag.localContextScore)
        try writer.appendStamp(value.request)
        writer.appendDigest(value.model_digest)
        writer.appendU32(value.policy_version)
        writer.appendDigest(value.context_digest)
        writer.appendU32(UInt32(value.scores.count))
        for score in value.scores {
            writer.appendDigest(score.source_digest)
            writer.appendU32(score.with_context.bitPattern)
            writer.appendU32(score.without_context.bitPattern)
        }
        guard writer.bytes.count <= AILocalContextScoreWireLimit.ownedBytes else {
            throw AIL2WireError.capacity
        }
        return Data(writer.bytes)
    }

    public static func decode(_ data: Data) throws -> AILocalContextScores {
        var reader: AIL2WireReader
        do {
            reader = try AIL2WireReader(data, cap: AILocalContextScoreWireLimit.ownedBytes,
                                        kind: AIL2WireTag.localContextScore)
        } catch let error as AIL2WireReader.InitError {
            throw error.asAIL2WireError
        }
        let request = try reader.stamp()
        let modelDigest = try reader.digest()
        let policyVersion = try reader.u32()
        let contextDigest = try reader.digest()
        let scores = try readScores(&reader)
        try reader.finish()
        let value = AILocalContextScores(request: request, model_digest: modelDigest,
                                         policy_version: policyVersion, context_digest: contextDigest,
                                         scores: scores)
        try validate(value)
        return value
    }

    private static func readScores(_ reader: inout AIL2WireReader) throws -> [AILocalCandidateScore] {
        let count = Int(try reader.u32())
        guard count <= AILocalContextScoreWireLimit.maxItems else {
            throw AIL2WireError.capacity
        }
        var scores: [AILocalCandidateScore] = []
        scores.reserveCapacity(count)
        for _ in 0..<count {
            let source = try reader.digest()
            let withContext = Float(bitPattern: try reader.u32())
            let withoutContext = Float(bitPattern: try reader.u32())
            scores.append(AILocalCandidateScore(source_digest: source,
                                                 with_context: withContext,
                                                 without_context: withoutContext))
        }
        return scores
    }

    private static func validate(_ value: AILocalContextScores) throws {
        try validateL2ResultStamp(value.request)
        guard value.model_digest.count == AIL2WireLimit.digestBytes,
              value.context_digest.count == AIL2WireLimit.digestBytes,
              value.scores.count <= AILocalContextScoreWireLimit.maxItems else {
            throw AIL2WireError.capacity
        }
        var seen: Set<Data> = []
        for score in value.scores {
            guard score.source_digest.count == AIL2WireLimit.digestBytes,
                  score.with_context.isFinite,
                  score.without_context.isFinite,
                  seen.insert(Data(score.source_digest)).inserted else {
                throw AIL2WireError.field
            }
        }
    }
}
