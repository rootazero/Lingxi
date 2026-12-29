import Foundation
import LingxiIOSRustBridge
import LingxiIOSShared

/// Existing native V1 lifecycle and V2 config bytes; no candidate/proof authoring.
enum IOSAIKeyboardWire {
    static func u32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    static func u64(_ value: UInt64) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    static func v1(_ body: Data) -> Data { u32(1) + body }

    static func identity(frame: IOSFrame, epoch: UInt64, contextRevision: UInt64) -> IOSAIIdentity {
        // Track A may start at zero; V1 lifecycle generation/input_epoch must be nonzero.
        IOSAIIdentity(sessionID: epoch, generation: frame.generation + 1, requestID: 0, cohortID: 0,
            clientToken: epoch, activationToken: epoch, inputEpoch: frame.generation + 1,
            compositionRevision: frame.generation, contextRevision: contextRevision, candidateRevision: 0,
            publicationRevision: 1, anchorRevision: 1, frameGeneration: frame.generation, transactionID: 0, applyNonce: 0)
    }

    static func config(_ config: IOSConfiguration, available: Bool) -> Data {
        let cloud = config.provider == .cloud
        let settings = try? IOSCloudSettings(endpoint: config.cloudEndpoint, model: config.cloudModel)
        let consent = config.l2Consent
        let ready = consent?.granted == true && consent.map { settings?.address.matches(origin: $0.origin, target: $0.target) == true } == true
            && consent?.fieldScope == IOSAIProviderRuntime.l2FieldScope && (consent?.policyRevision ?? 0) > 0
        let enabled = config.aiMasterEnabled && config.l2Enabled && !config.privacyMode && available
        return [u32(2), u32(21), u64(max(1, config.behaviorRevision)), u64(1),
            u32(enabled ? 1 : 0), u32(cloud ? 1 : 0), u32(0), u32(UInt32(config.l2ReplacementSlots)),
            u32(cloud ? 2 : 0), u64(config.l2PrivacyRevision), u32(ready ? 1 : 0),
            u32(0) // production Local has no legacy model identity
        ].reduce(Data(), +)
    }

    static func debounce(_ effect: IOSAIEffect) throws(IOSAICoordinatorError) -> IOSAIPendingWake {
        guard effect.payload.count == 12, effect.payload.prefix(4) == u32(1), effect.arg0 == 1 else { throw .wire }
        let token = effect.payload.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self)) }
        return IOSAIPendingWake(identity: effect.identity, deadlineMs: effect.arg1, eventKind: 7,
            payload: v1(u32(effect.arg0) + u64(effect.arg1) + u64(token)))
    }
}
