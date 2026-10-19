import AIHostBridge
import Foundation
import HostSupport
import InputController
import XCTest

@MainActor
final class DedicatedL2CoordinatorTests: XCTestCase {
    func testKind27DispatchesAndTypedResultCallsDedicatedBridgeOnly() throws {
        let bridge = DedicatedCoordinatorBridge()
        var requests: [(AIL2Request, AIRequestStamp)] = []
        var cancels: [AIRequestStamp] = []
        let port = TrackBProviderPort(rank: { _ in XCTFail("must not use Rank") },
            continuation: { _ in XCTFail("must not use Continuation") },
            cancel: { cancels.append($0) }, revoke: { _ in },
            l2: { requests.append(($0, $1)) })
        let coordinator = TrackBCoordinator(bridge: bridge, handleEpoch: 5, provider: port,
            timers: ManualTimers(), clock: { 100 })
        coordinator.activate(session: 1, activation: 4, client: 3,
            config: TrackBConfig(localEnabled: false, continuationEnabled: false), secure: false)
        coordinator.updateL2Config(L2ConfigV2(configRevision: 2, capabilityRevision: 1, aiEnabled: true,
            mode: .local, continuationEnabled: false, tailSlots: 2, cloudPolicy: .disabled,
            consentRevision: 0, cloudReady: false, localModelIdentity: nil), now_ms: 100)
        let idle = try XCTUnwrap(coordinator.idleStamp()).identity
        let identity = AIIdentity(session_id: idle.session_id, generation: idle.generation, request_id: 9,
            cohort_id: 1, client_token: idle.client_token, activation_token: idle.activation_token,
            input_epoch: idle.input_epoch, composition_revision: idle.composition_revision,
            context_revision: 0, candidate_revision: 1, publication_revision: idle.publication_revision,
            anchor_revision: idle.anchor_revision, frame_generation: 1, transaction_id: 0, apply_nonce: 0)
        let d = [UInt8](repeating: 1, count: 32)
        let stamp = AIL2RequestStamp(schema_version: 1, request_id: 9, session_id: identity.session_id,
            activation_id: identity.activation_token, generation: identity.generation,
            config_revision: coordinator.configRevision, privacy_revision: 0,
            composition_revision: identity.composition_revision, raw_key_digest: d,
            normalized_key_digest: d, remaining_key_span: .init(start: 0, end: 2),
            selected_prefix_digest: d, l1_revision: 1, l1_candidate_digest: d,
            engine_instance: 1, dictionary_epoch: 1, scheme: "quanpin",
            association_mode: .disabledWithoutContext, context_revision: 0, context_digest: d)
        let request = AIL2Request(request_id: 9, generation: identity.generation, deadline_ms: 1000,
            privacy: .local, stamp: stamp,
            payload: .init(schema_version: 1, scheme: "quanpin", normalized_pinyin: "ni",
                selected_prefix: "", remaining_key_digest: d, association_mode: .disabledWithoutContext,
                context: nil, l1_preview: []))
        let batch = OwnedAIBatch(identity: identity, effects: [
            .l2Request(identity: identity, arg0: 9, arg1: identity.generation, payload: request)
        ])
        coordinator.route(batch, now_ms: 100)
        XCTAssertTrue(requests.isEmpty, "外部/Track C batch 不得开启 L2")
        bridge.next = batch
        coordinator.ingestKeyMetadata(.timer(identity: idle, timer_kind: .debounce,
            deadline_ms: 100, timer_token: 1), now_ms: 100)
        XCTAssertEqual(requests.count, 1)
        let (_, owner) = try XCTUnwrap(requests.first)
        let raw = AIL2ProviderRawResult(stamp: stamp,
            words: [.init(text: "你", normalized_syllables: ["ni"])], associations: [])
        let result = try AIL2WireResultEncoder.delivery(raw, owner: owner)
        coordinator.deliverL2(result)
        XCTAssertEqual(bridge.l2.count, 1)
        XCTAssertEqual(bridge.legacy, 0)
        coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)
        coordinator.deliverL2(result)
        XCTAssertEqual(bridge.l2.count, 1, "old generation must not re-enter the bridge")
        XCTAssertEqual(cancels, [owner])
    }
}

@MainActor
private final class DedicatedCoordinatorBridge: AIHostBridgeProtocol {
    var l2: [AIL2ResultDelivery] = []
    var legacy = 0
    var next: OwnedAIBatch?
    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch {
        defer { next = nil }
        return next ?? .init(identity: .zero, effects: [])
    }
    func deliverL2(_ result: AIL2ResultDelivery, now_ms: UInt64) throws -> OwnedAIBatch {
        l2.append(result)
        return .init(identity: result.owner.identity, effects: [])
    }
    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch {
        legacy += 1
        throw CancellationError()
    }
    func snapshot() throws -> OwnedAIBatch { .init(identity: .zero, effects: []) }
    func install(_ prepared: OwnedPreparedOrder) throws -> InstallResult { throw CancellationError() }
    func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> ContinuationAcceptResult {
        throw CancellationError()
    }
}
