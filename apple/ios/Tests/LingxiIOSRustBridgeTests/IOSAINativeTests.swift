#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
import CLingxiTrackA
import Foundation
import LingxiIOSShared
import Testing
@testable import LingxiIOSRustBridge

private final class AIFixtureBundleToken {}

private func u32(_ value: UInt32) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data($0) }
}

private func u64(_ value: UInt64) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data($0) }
}

private func identity(
    generation: UInt64 = 1, frameGeneration: UInt64 = 0, requestID: UInt64 = 0
) -> IOSAIIdentity {
    IOSAIIdentity(
        sessionID: 1, generation: generation, requestID: requestID, cohortID: requestID == 0 ? 0 : 7,
        clientToken: 3, activationToken: 4, inputEpoch: generation,
        compositionRevision: 1, contextRevision: 0, candidateRevision: requestID == 0 ? 0 : 13,
        publicationRevision: 1, anchorRevision: 1, frameGeneration: frameGeneration,
        transactionID: 0, applyNonce: 0
    )
}

private func failure(_ code: UInt32, stage: UInt32 = UInt32(LX_STAGE_EVENT)) -> IOSHostError {
    .ffi(IOSFrameError(stage: stage, code: code, recoverable: true, userVisible: true, detail: ""))
}

@Suite(.serialized)
@MainActor
struct IOSAINativeTests {
    private func engine() throws -> RustFFIEngine {
        let path: String
        if let configured = ProcessInfo.processInfo.environment["LINGXI_IOS_TEST_DICTIONARY"] {
            path = configured
        } else {
            path = try #require(Bundle(for: AIFixtureBundleToken.self).url(
                forResource: "sample", withExtension: "lx", subdirectory: "ffi-fixtures"
            )).path
        }
        return try RustFFIEngine(configuration: IOSRustHostConfiguration(dictionaryPath: path))
    }

    private func activate(_ host: RustFFIEngine) throws {
        _ = try host.processAI(IOSAIEvent(
            identity: identity(), kind: 9, nowMs: 0, payload: u32(1) + u64(4) + u64(3) + u64(1)
        ))
        _ = try host.processAI(IOSAIEvent(
            identity: identity(), kind: 12, nowMs: 0,
            payload: u32(1) + u64(0x1_0000_0001) + u64(17) + Data([1, 0]) + u32(1)
        ))
    }

    private func typeHao(_ host: RustFFIEngine) throws -> IOSFrame {
        _ = try host.process(.char(104, nowMs: 1))
        _ = try host.process(.char(97, nowMs: 2))
        return try host.process(.char(111, nowMs: 3))
    }

    private func keyInput(_ host: RustFFIEngine, frame: IOSFrame, generation: UInt64) throws -> IOSAIBatch {
        try host.processAI(IOSAIEvent(
            identity: identity(generation: generation, frameGeneration: frame.generation),
            kind: 1, nowMs: generation * 10, payload: u32(1) + u32(1) + u64(generation)
        ))
    }

    @Test("Real AI KeyInput schedules debounce only, and copied effects survive every next handle call")
    func wakeOwnership() throws {
        let host = try engine()
        defer { host.destroy() }
        try activate(host)
        let frame = try typeHao(host)
        let first = try keyInput(host, frame: frame, generation: 2)
        let wake = try #require(first.effects.first { $0.kind == 1 && $0.arg0 == 1 })
        #expect(wake.arg1 > 20)
        #expect(wake.identity.frameGeneration == frame.generation)
        #expect(wake.identity.candidateRevision > 0)
        #expect(wake.payload.count == 12 && wake.payload.prefix(4) == u32(1))
        #expect(!first.effects.contains { $0.kind == 2 || $0.kind == 5 })
        let savedPayload = Data(Array(wake.payload))
        let savedIdentity = wake.identity
        let snapshot = try host.aiSnapshot()
        #expect(snapshot.effects.isEmpty && snapshot.identity == first.identity)
        let nextFrame = try host.process(.backspace(nowMs: 30))
        let next = try keyInput(host, frame: nextFrame, generation: 3)
        #expect(next.effects.contains { $0.kind == 1 })
        #expect(!next.effects.contains { $0.kind == 2 || $0.kind == 5 })
        #expect(first.effects.first { $0.kind == 1 }?.payload == savedPayload)
        #expect(first.effects.first { $0.kind == 1 }?.identity == savedIdentity)
        host.destroy()
        #expect(wake.payload == savedPayload && wake.identity == savedIdentity)
    }

    @Test("Unknown L2 tokens and stale generations cannot commit or corrupt L1")
    func staleSelections() throws {
        let host = try engine()
        defer { host.destroy() }
        let frame = try typeHao(host)
        for token: UInt64 in [0, 1, UInt64.max] {
            #expect(throws: failure(StaleResult.rawValue)) {
                try host.selectL2Candidate(tokenID: token, generation: frame.generation, selectionIntent: .explicit)
            }
        }
        #expect(throws: failure(StaleResult.rawValue)) {
            try host.selectL2Candidate(tokenID: 1, generation: frame.generation - 1, selectionIntent: .passive)
        }
        // Maintain advances generation; a zero-delta navigation only reads the current L1 state.
        let unchanged = try host.process(.moveSelection(delta: 0, nowMs: 10))
        #expect(unchanged.generation == frame.generation && unchanged.candidates == frame.candidates)
        #expect(unchanged.markedText == "hao" && unchanged.commit == nil)
        #expect(try host.process(.enter(nowMs: 11)).commit == "hao")
        #expect(try typeHao(host).candidates.contains { $0.text == "好" })
        #expect(try host.process(.space(nowMs: 12)).commit?.isEmpty == false)
    }

    @Test("Measured first-row count is generation-bound and never changes L1 order")
    func firstRowMeasurement() throws {
        let host = try engine()
        defer { host.destroy() }
        let frame = try typeHao(host)
        let measuredCount = UInt32(frame.candidates.prefix(2).count)
        #expect(measuredCount > 0)
        try host.setFirstRowCount(measuredCount, generation: frame.generation)
        try host.setFirstRowCount(measuredCount, generation: frame.generation)
        for count: UInt32 in [0, UInt32.max] {
            #expect(throws: failure(InvalidArgument.rawValue, stage: UInt32(LX_STAGE_CONFIG))) {
                try host.setFirstRowCount(count, generation: frame.generation)
            }
        }
        #expect(throws: failure(StaleResult.rawValue, stage: UInt32(LX_STAGE_CONFIG))) {
            try host.setFirstRowCount(measuredCount, generation: frame.generation - 1)
        }
        // Maintain advances generation; a zero-delta navigation only reads the current L1 state.
        let unchanged = try host.process(.moveSelection(delta: 0, nowMs: 10))
        #expect(unchanged.generation == frame.generation && unchanged.candidates == frame.candidates)
        #expect(unchanged.preedit == frame.preedit && unchanged.commit == nil)
        let empty = try host.process(.reset(nowMs: 11))
        try host.setFirstRowCount(0, generation: empty.generation)
    }

    @Test("Real deliver accepts the current cancellation envelope and drops an unmatched request")
    func cancelledResult() throws {
        let host = try engine()
        defer { host.destroy() }
        try activate(host)
        let frame = try typeHao(host)
        let resultIdentity = identity(generation: 2, frameGeneration: frame.generation, requestID: 9999)
        let result = IOSAIResult(
            identity: resultIdentity, status: 2, kind: 1, errorCode: 6, payload: u32(1) + u64(6)
        )
        let batch = try host.deliverAI(result, nowMs: 30)
        #expect(batch.identity == resultIdentity)
        #expect(batch.effects.contains { $0.kind == 11 })
        let snapshot = try host.aiSnapshot()
        #expect(snapshot.identity == resultIdentity && snapshot.effects.isEmpty)
        #expect(try host.process(.enter(nowMs: 31)).commit == "hao")
    }

    @Test("Malformed or oversized AI input throws without returning old effects, and L1 survives")
    func invalidInputs() throws {
        let host = try engine()
        defer { host.destroy() }
        try activate(host)
        let frame = try typeHao(host)
        let prior = try keyInput(host, frame: frame, generation: 2)
        for payload in [Data(), u32(2), Data(repeating: 0, count: 1_048_577)] {
            #expect(throws: failure(InvalidArgument.rawValue)) {
                try host.processAI(IOSAIEvent(identity: identity(), kind: 1, nowMs: 30, payload: payload))
            }
        }
        for payload in [Data(), Data(repeating: 0, count: 65_537)] {
            #expect(throws: failure(InvalidArgument.rawValue)) {
                try host.deliverAI(IOSAIResult(
                    identity: identity(), status: 0, kind: 1, errorCode: 0, payload: payload
                ), nowMs: 31)
            }
        }
        #expect(try host.aiSnapshot().identity == prior.identity)
        #expect(prior.effects.contains { $0.kind == 1 && !$0.payload.isEmpty })
        #expect(try host.process(.enter(nowMs: 32)).commit == "hao")
    }

    @Test("Every AI entry rejects a destroyed handle before inspecting its input")
    func destroyedHandle() throws {
        let host = try engine()
        host.destroy()
        #expect(throws: IOSHostError.destroyed) {
            try host.processAI(IOSAIEvent(identity: identity(), kind: 0, nowMs: 0, payload: Data()))
        }
        #expect(throws: IOSHostError.destroyed) {
            try host.deliverAI(IOSAIResult(identity: identity(), status: 0, kind: 0, errorCode: 0, payload: Data()), nowMs: 0)
        }
        #expect(throws: IOSHostError.destroyed) { try host.aiSnapshot() }
        #expect(throws: IOSHostError.destroyed) { try host.setFirstRowCount(0, generation: 0) }
        #expect(throws: IOSHostError.destroyed) {
            try host.selectL2Candidate(tokenID: 0, generation: 0, selectionIntent: .passive)
        }
    }
}
#endif
