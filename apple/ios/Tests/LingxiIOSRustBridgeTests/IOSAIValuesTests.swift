import CLingxiTrackA
import Foundation
import LingxiIOSShared
import Testing
@testable import LingxiIOSRustBridge

private func nativeIdentity() -> LxAiIdentity {
    LxAiIdentity(
        session_id: 1, generation: 2, request_id: 3, cohort_id: 4, client_token: 5,
        activation_token: 6, input_epoch: 7, composition_revision: 8, context_revision: 9,
        candidate_revision: 10, publication_revision: 11, anchor_revision: 12,
        frame_generation: 13, transaction_id: UInt64.max - 1, apply_nonce: UInt64.max
    )
}

private func emptyBatch() -> LxAiBatch {
    LxAiBatch(
        size: 152, version: 1, identity: nativeIdentity(), effect_count: 0, reserved0: 0,
        effects: LxBytes(ptr: nil, len: 0, _pad: 0)
    )
}

private func decode(_ raw: LxAiBatch) throws -> IOSAIBatch {
    try withUnsafePointer(to: raw) {
        try IOSAICodec.copyBatch(status: Ok.rawValue, $0, stage: UInt32(LX_STAGE_EVENT))
    }
}

@Test("AI identity copies all 15 full-width fields without truncation or reordering")
func IOSAIIdentityRoundTrip() {
    let expected = IOSAIIdentity(
        sessionID: 1, generation: 2, requestID: 3, cohortID: 4, clientToken: 5,
        activationToken: 6, inputEpoch: 7, compositionRevision: 8, contextRevision: 9,
        candidateRevision: 10, publicationRevision: 11, anchorRevision: 12,
        frameGeneration: 13, transactionID: UInt64.max - 1, applyNonce: UInt64.max
    )
    let copied = IOSAIIdentity(native: nativeIdentity())
    #expect(copied == expected)
    let encoded = copied.native
    let original = nativeIdentity()
    #expect(withUnsafeBytes(of: encoded) { Data($0) } == withUnsafeBytes(of: original) { Data($0) })
}

@Test("An AI status failure is checked before touching even a non-null old output")
func IOSAIStatusBeforeOutput() {
    let oldOutput = UnsafePointer<LxAiBatch>(bitPattern: 1)
    #expect(throws: IOSHostError.ffi(IOSFrameError(
        stage: UInt32(LX_STAGE_EVENT), code: StaleResult.rawValue,
        recoverable: true, userVisible: true, detail: ""
    ))) {
        try IOSAICodec.copyBatch(status: StaleResult.rawValue, oldOutput, stage: UInt32(LX_STAGE_EVENT))
    }
    #expect(throws: IOSHostError.self) {
        try IOSAICodec.copyBatch(status: Ok.rawValue, nil, stage: UInt32(LX_STAGE_EVENT))
    }
    #expect(throws: IOSHostError.self) {
        try IOSAICodec.copyBatch(status: Ok.rawValue, oldOutput, stage: UInt32(LX_STAGE_EVENT))
    }
}

@Test("AI batch headers reject incompatible layouts, reserved fields and invalid arrays", arguments: 0..<9)
func IOSAIBatchMetadata(_ invalid: Int) {
    var raw = emptyBatch()
    switch invalid {
    case 0: raw.size -= 8
    case 1: raw.version = 2
    case 2: raw.reserved0 = 1
    case 3: raw.effects._pad = 1
    case 4: raw.effect_count = 17
    case 5: raw.effects.len = 160
    case 6: raw.effect_count = 1; raw.effects.len = 160
    case 7: raw.effects.ptr = UnsafePointer<UInt8>(bitPattern: 1)
    default:
        raw.effect_count = 1
        raw.effects.len = 160
        raw.effects.ptr = UnsafePointer<UInt8>(bitPattern: 1)
    }
    #expect(throws: IOSHostError.self) { try decode(raw) }
}

@Test("AI empty snapshot retains its complete identity and has no effects")
func IOSAIEmptyBatch() throws {
    let batch = try decode(emptyBatch())
    #expect(batch.identity == IOSAIIdentity(native: nativeIdentity()))
    #expect(batch.effects.isEmpty)
}

private func withEffectBatch<T>(
    _ effect: LxAiEffect, _ body: (LxAiBatch) throws -> T
) rethrows -> T {
    try withUnsafeBytes(of: effect) { bytes in
        var raw = emptyBatch()
        raw.effect_count = 1
        raw.effects = LxBytes(ptr: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self), len: 160, _pad: 0)
        return try body(raw)
    }
}

@Test("AI effect payloads are copied, including identity and arguments")
func IOSAIEffectOwnership() throws {
    var bytes: [UInt8] = [0, 255, 17, 0]
    let copied = try bytes.withUnsafeBufferPointer { buffer in
        try withEffectBatch(LxAiEffect(
            size: 160, version: 1, identity: nativeIdentity(), kind: 99, arg0: 42,
            arg1: UInt64.max, payload: LxBytes(ptr: buffer.baseAddress, len: 4, _pad: 0)
        )) { try decode($0) }
    }
    bytes[0] = 123
    #expect(copied.effects == [IOSAIEffect(
        identity: IOSAIIdentity(native: nativeIdentity()), kind: 99, arg0: 42,
        arg1: UInt64.max, payload: Data([0, 255, 17, 0])
    )])
}

@Test("AI effects reject invalid native metadata before copying payloads", arguments: 0..<6)
func IOSAIEffectMetadata(_ invalid: Int) {
    var effect = LxAiEffect(
        size: 160, version: 1, identity: nativeIdentity(), kind: 1, arg0: 0, arg1: 0,
        payload: LxBytes(ptr: nil, len: 0, _pad: 0)
    )
    switch invalid {
    case 0: effect.size -= 8
    case 1: effect.version = 2
    case 2: effect.payload._pad = 1
    case 3: effect.payload.len = 1_048_577
    case 4: effect.payload.len = 1
    default: effect.payload.ptr = UnsafePointer<UInt8>(bitPattern: 1)
    }
    withEffectBatch(effect) { raw -> Void in
        #expect(throws: IOSHostError.self) { try decode(raw) }
    }
}

@Test("AI batch rejects aggregate payload bytes beyond the Rust budget")
func IOSAIBatchBudget() {
    let payload = Data(repeating: 65, count: 1_048_576)
    payload.withUnsafeBytes { bytes in
        let effect = LxAiEffect(
            size: 160, version: 1, identity: nativeIdentity(), kind: 1, arg0: 0, arg1: 0,
            payload: LxBytes(ptr: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self), len: 1_048_576, _pad: 0)
        )
        [effect, effect].withUnsafeBytes { effects -> Void in
            var raw = emptyBatch()
            raw.effect_count = 2
            raw.effects = LxBytes(ptr: effects.baseAddress!.assumingMemoryBound(to: UInt8.self), len: 320, _pad: 0)
            #expect(throws: IOSHostError.self) { try decode(raw) }
        }
    }
}
