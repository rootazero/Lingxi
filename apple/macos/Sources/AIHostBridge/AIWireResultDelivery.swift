import Foundation

/// Constructible only through the bounded raw encoder, never from arbitrary envelopes.
public struct AIL2ResultDelivery: Sendable {
    public let owner: AIRequestStamp
    public let stamp: AIL2RequestStamp
    public let kind: UInt32
    let body: Data

    // Package-only typed seam: no arbitrary bytes or kind can cross from AIProvider.
    package init(localContextScores scores: AILocalContextScores, owner: AIRequestStamp) throws {
        let id = owner.identity
        let s = scores.request
        guard owner.handle_epoch != 0, id.request_id == s.request_id,
              id.session_id == s.session_id, id.activation_token == s.activation_id else {
            throw AIL2WireResultError.invalidStamp
        }
        self.init(owner: owner, stamp: s, body: try AILocalContextScoreWireCodec.encode(scores),
                  kind: AIL2WireTag.localContextScore)
    }

    // Package-only typed seam: the local decode envelope has its own kind and
    // its own bounded codec; no arbitrary bytes or kind can cross from AIProvider.
    package init(localDecodeResult decode: AILocalDecodeResult, owner: AIRequestStamp) throws {
        let id = owner.identity
        let s = decode.request
        guard owner.handle_epoch != 0, id.request_id == s.request_id,
              id.session_id == s.session_id, id.activation_token == s.activation_id else {
            throw AIL2WireResultError.invalidStamp
        }
        self.init(owner: owner, stamp: s, body: try AILocalDecodeWireCodec.encode(decode),
                  kind: AIL2WireTag.localPinyinDecode)
    }

    fileprivate init(owner: AIRequestStamp, stamp: AIL2RequestStamp, body: Data,
                     kind: UInt32 = AIL2WireTag.resultDelivery) {
        self.owner = owner
        self.stamp = stamp
        self.kind = kind
        self.body = body
    }
}

extension AIL2WireResultEncoder {
    public static func delivery(_ raw: AIL2ProviderRawResult,
                                owner: AIRequestStamp) throws -> AIL2ResultDelivery {
        let id = owner.identity
        let s = raw.stamp
        guard owner.handle_epoch != 0, id.request_id == s.request_id,
              id.session_id == s.session_id,
              id.activation_token == s.activation_id else {
            throw AIL2WireResultError.invalidStamp
        }
        return AIL2ResultDelivery(owner: owner, stamp: s, body: try encodeRaw(raw))
    }
}
