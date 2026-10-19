import Foundation

/// Rust 已校验并登记的唯一展示投影。Swift 只持有 token，不生成身份或 proof。
public struct AIL2ValidatedOverlay: Equatable, Sendable {
    public let stamp: AIL2RequestStamp
    public let candidates: [AIL2WireResultCandidate]
    public let tokenIDs: [UInt64]
    public let l1Prefix: [UInt32]
    public let displacedL1: [UInt32]
    public let appendIndex: UInt32
    public let frameGeneration: UInt64
    public let associations: [AssociationDisplay]
}

extension AIL2WireCodec {
    public static func decodeOverlay(_ data: Data) throws -> AIL2ValidatedOverlay {
        var r = try AIL2WireReader(data, kind: 28)
        let length = Int(try r.u32())
        guard length <= AIL2WireLimit.ownedBytes else { throw AIL2WireError.capacity }
        let body = Data(try r.take(length))
        let padding = (4 - length % 4) % 4
        guard try r.take(padding).allSatisfy({ $0 == 0 }) else { throw AIL2WireError.padding }
        var result = try AIL2WireReader(body, kind: AIL2WireTag.resultDelivery)
        let stamp = try result.stamp()
        let candidates = try result.list(cap: 2, minimum: 64) { r in
            let text = try r.string(cap: 64)
            let syllables = try r.list(cap: 16, minimum: 4) { try $0.string(cap: 16) }
            let span = try r.byteSpan()
            let proof = try r.digest()
            let kind = try AIL2ProofKind(wireValue: r.u32())
            let source = try AIL2CandidateSource(wireValue: r.u32())
            guard source == .l2Candidate, !text.isEmpty else { throw AIL2WireError.field }
            return AIL2WireResultCandidate(text: text, normalized_syllables: syllables,
                key_span: span, proof_digest: proof, source: source, proof_kind: kind)
        }
        let texts = try result.list(cap: 3, minimum: 84) { r -> String in
            let text = try r.string(cap: 128)
            guard try r.u64() == stamp.composition_revision,
                  try r.digest() == stamp.normalized_key_digest,
                  try r.u64() == stamp.context_revision,
                  try r.digest() == stamp.context_digest,
                  stamp.association_mode == .enabled, !text.isEmpty else { throw AIL2WireError.field }
            return text
        }
        try result.finish()
        let ids = try r.list(cap: 2, minimum: 8) { try $0.u64() }
        let prefix = try r.list(cap: 512, minimum: 4) { try $0.u32() }
        let displaced = try r.list(cap: 2, minimum: 4) { try $0.u32() }
        let append = try r.u32()
        let frame = try r.u64()
        var index = 0
        let associations = try r.list(cap: 3, minimum: 72) { r -> AssociationDisplay in
            let identityFrame = try r.u64()
            let associationID = try r.u64()
            let digest = try r.digest()
            let requestID = try r.u64()
            let tokenFrame = try r.u64()
            let tokenAssociation = try r.u64()
            guard index < texts.count, identityFrame == stamp.request_id,
                  requestID == stamp.request_id, tokenFrame == identityFrame,
                  associationID != 0, associationID == tokenAssociation else { throw AIL2WireError.field }
            defer { index += 1 }
            return AssociationDisplay(text: texts[index], token: .init(requestId: requestID,
                frameId: tokenFrame, associationId: tokenAssociation), frameGeneration: frame,
                anchorDigest: digest)
        }
        try r.finish()
        guard ids.count == candidates.count, !ids.contains(0), Set(ids).count == ids.count,
              associations.count == texts.count, Int(append) == prefix.count,
              (prefix + displaced).enumerated().allSatisfy({ $0.element == UInt32($0.offset) }) else {
            throw AIL2WireError.field
        }
        return AIL2ValidatedOverlay(stamp: stamp, candidates: candidates, tokenIDs: ids,
            l1Prefix: prefix, displacedL1: displaced, appendIndex: append,
            frameGeneration: frame, associations: associations)
    }
}
