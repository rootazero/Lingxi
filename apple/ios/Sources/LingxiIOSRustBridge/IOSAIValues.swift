import CLingxiTrackA
import Foundation
import LingxiIOSShared

public struct IOSAIIdentity: Equatable, Sendable {
    public let sessionID: UInt64
    public let generation: UInt64
    public let requestID: UInt64
    public let cohortID: UInt64
    public let clientToken: UInt64
    public let activationToken: UInt64
    public let inputEpoch: UInt64
    public let compositionRevision: UInt64
    public let contextRevision: UInt64
    public let candidateRevision: UInt64
    public let publicationRevision: UInt64
    public let anchorRevision: UInt64
    public let frameGeneration: UInt64
    public let transactionID: UInt64
    public let applyNonce: UInt64

    public init(
        sessionID: UInt64, generation: UInt64, requestID: UInt64, cohortID: UInt64,
        clientToken: UInt64, activationToken: UInt64, inputEpoch: UInt64,
        compositionRevision: UInt64, contextRevision: UInt64, candidateRevision: UInt64,
        publicationRevision: UInt64, anchorRevision: UInt64, frameGeneration: UInt64,
        transactionID: UInt64, applyNonce: UInt64
    ) {
        self.sessionID = sessionID
        self.generation = generation
        self.requestID = requestID
        self.cohortID = cohortID
        self.clientToken = clientToken
        self.activationToken = activationToken
        self.inputEpoch = inputEpoch
        self.compositionRevision = compositionRevision
        self.contextRevision = contextRevision
        self.candidateRevision = candidateRevision
        self.publicationRevision = publicationRevision
        self.anchorRevision = anchorRevision
        self.frameGeneration = frameGeneration
        self.transactionID = transactionID
        self.applyNonce = applyNonce
    }
}

public struct IOSAIEvent: Equatable, Sendable {
    public let identity: IOSAIIdentity
    public let kind: UInt32
    public let nowMs: UInt64
    public let payload: Data

    public init(identity: IOSAIIdentity, kind: UInt32, nowMs: UInt64, payload: Data) {
        self.identity = identity
        self.kind = kind
        self.nowMs = nowMs
        self.payload = payload
    }
}

public struct IOSAIResult: Equatable, Sendable {
    public let identity: IOSAIIdentity
    public let status: UInt32
    public let kind: UInt32
    public let errorCode: UInt64
    public let payload: Data

    public init(identity: IOSAIIdentity, status: UInt32, kind: UInt32, errorCode: UInt64, payload: Data) {
        self.identity = identity
        self.status = status
        self.kind = kind
        self.errorCode = errorCode
        self.payload = payload
    }
}

public struct IOSAIEffect: Equatable, Sendable {
    public let identity: IOSAIIdentity
    public let kind: UInt32
    public let arg0: UInt32
    public let arg1: UInt64
    public let payload: Data

    public init(identity: IOSAIIdentity, kind: UInt32, arg0: UInt32, arg1: UInt64, payload: Data) {
        self.identity = identity
        self.kind = kind
        self.arg0 = arg0
        self.arg1 = arg1
        self.payload = payload
    }
}

public struct IOSAIBatch: Equatable, Sendable {
    public let identity: IOSAIIdentity
    public let effects: [IOSAIEffect]

    public init(identity: IOSAIIdentity, effects: [IOSAIEffect]) {
        self.identity = identity
        self.effects = effects
    }
}

extension IOSAIIdentity {
    init(native: LxAiIdentity) {
        self.init(
            sessionID: native.session_id, generation: native.generation, requestID: native.request_id,
            cohortID: native.cohort_id, clientToken: native.client_token, activationToken: native.activation_token,
            inputEpoch: native.input_epoch, compositionRevision: native.composition_revision,
            contextRevision: native.context_revision, candidateRevision: native.candidate_revision,
            publicationRevision: native.publication_revision, anchorRevision: native.anchor_revision,
            frameGeneration: native.frame_generation, transactionID: native.transaction_id, applyNonce: native.apply_nonce
        )
    }

    var native: LxAiIdentity {
        LxAiIdentity(
            session_id: sessionID, generation: generation, request_id: requestID, cohort_id: cohortID,
            client_token: clientToken, activation_token: activationToken, input_epoch: inputEpoch,
            composition_revision: compositionRevision, context_revision: contextRevision,
            candidate_revision: candidateRevision, publication_revision: publicationRevision,
            anchor_revision: anchorRevision, frame_generation: frameGeneration,
            transaction_id: transactionID, apply_nonce: applyNonce
        )
    }
}

/// Only native envelopes are decoded here; Rust owns wire-schema and identity-policy validation.
enum IOSAICodec {
    // ai_wire::NATIVE_VERSION and ai::TRACK_BC_* (not exported as C constants).
    static let version: UInt32 = 1
    static let eventPayloadBytes = 1_048_576
    static let resultPayloadBytes = 65_536
    private static let effectPayloadBytes = 1_048_576
    private static let batchBytes = 2_097_152
    private static let effectCount = 16

    static func borrowed(_ bytes: UnsafeRawBufferPointer) -> LxBytes {
        LxBytes(ptr: bytes.isEmpty ? nil : bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                len: UInt32(bytes.count), _pad: 0)
    }

    static func copyBatch(
        status: UInt32, _ pointer: UnsafePointer<LxAiBatch>?, stage: UInt32
    ) throws(IOSHostError) -> IOSAIBatch {
        try FFIStatus.requireSuccess(status, stage: stage)
        guard let pointer,
              UInt(bitPattern: pointer) % UInt(MemoryLayout<LxAiBatch>.alignment) == 0
        else { throw .invalidFrame("AI batch pointer/alignment") }
        let header = UnsafeRawPointer(pointer)
        guard header.load(as: UInt32.self) == UInt32(MemoryLayout<LxAiBatch>.size),
              header.load(fromByteOffset: 4, as: UInt32.self) == version
        else { throw .invalidFrame("AI batch size/version") }
        let raw = pointer.pointee
        let count = Int(raw.effect_count)
        let stride = MemoryLayout<LxAiEffect>.stride
        guard raw.reserved0 == 0, raw.effects._pad == 0, count <= effectCount,
              Int(raw.effects.len) == count * stride,
              (count == 0) == (raw.effects.ptr == nil)
        else { throw .invalidFrame("AI batch metadata") }
        guard let base = raw.effects.ptr else {
            return IOSAIBatch(identity: IOSAIIdentity(native: raw.identity), effects: [])
        }
        guard UInt(bitPattern: base) % UInt(MemoryLayout<LxAiEffect>.alignment) == 0
        else { throw .invalidFrame("AI effects alignment") }
        let effects = UnsafeBufferPointer(
            start: UnsafeRawPointer(base).assumingMemoryBound(to: LxAiEffect.self), count: count
        )
        try validateEffects(effects)
        let copied = effects.map { effect in
            IOSAIEffect(
                identity: IOSAIIdentity(native: effect.identity), kind: effect.kind, arg0: effect.arg0, arg1: effect.arg1,
                payload: effect.payload.ptr.map { Data(bytes: $0, count: Int(effect.payload.len)) } ?? Data()
            )
        }
        return IOSAIBatch(identity: IOSAIIdentity(native: raw.identity), effects: copied)
    }

    private static func validateEffects(_ effects: UnsafeBufferPointer<LxAiEffect>) throws(IOSHostError) {
        var total = 0
        for effect in effects {
            let length = Int(effect.payload.len)
            guard effect.size == UInt32(MemoryLayout<LxAiEffect>.size), effect.version == version,
                  effect.payload._pad == 0, length <= effectPayloadBytes,
                  (length == 0) == (effect.payload.ptr == nil)
            else { throw .invalidFrame("AI effect metadata") }
            total += MemoryLayout<LxAiEffect>.stride + length
        }
        guard total <= batchBytes else { throw .invalidFrame("AI batch byte budget") }
    }
}
