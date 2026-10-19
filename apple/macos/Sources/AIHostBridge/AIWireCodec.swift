import Foundation
import HostSupport

/// typed ↔ transport codec（契约 §5.3–§7）：只在 owned 值之间转换，不接触 C。
public enum AIWireCodec {
    // MARK: 事件（§6）

    public static func encode(_ event: AIEvent) throws -> AITransportEvent {
        // V2 L2 config：tag 21，payload 由 CloudL2V2Record 自带 `V2_SCHEMA=2 + tag` 前缀，
        // 不走 V1 AIWireWriter。其它事件走 V1 AIWireWriter。
        if case let .configChangedV2(id, config) = event {
            let payload = try CloudL2EffectEncoder.encodeConfigChangedV2(config)
            return AITransportEvent(tag: CloudL2WireTag.configChangedV2, flags: 0,
                                    identity: id.transport, payload: payload)
        }
        // Task 35：V2 envelope events 22/25/26（`schema=2 + tag` prefix 由编/解码自带）。
        if case let .candidateChangedV2(id, change) = event {
            let payload = try CloudL2EffectEncoder.encodeCandidateChangedV2(change)
            return AITransportEvent(tag: CloudL2WireTag.candidateChangedV2, flags: 0,
                                    identity: id.transport, payload: payload)
        }
        if case let .displayPreviewV2(id, preview) = event {
            let payload = try CloudL2EffectEncoder.encodeDisplayPreviewV2(preview)
            return AITransportEvent(tag: CloudL2WireTag.displayPreviewV2, flags: 0,
                                    identity: id.transport, payload: payload)
        }
        if case let .displayFinalizeV2(id, finalize) = event {
            let payload = CloudL2EffectEncoder.encodeDisplayFinalizeV2(finalize)
            return AITransportEvent(tag: CloudL2WireTag.displayFinalizeV2, flags: 0,
                                    identity: id.transport, payload: payload)
        }
        var w = AIWireWriter()
        let (tag, identity) = try write(event, into: &w)
        guard w.bytes.count <= AIWireLimit.eventPayload else { throw AIWireError.capacity }
        return AITransportEvent(tag: tag, flags: 0, identity: identity.transport, payload: Data(w.bytes))
    }

    private static func write(_ event: AIEvent, into w: inout AIWireWriter) throws -> (UInt32, AIIdentity) {
        switch event {
        case let .keyInput(id, key, generation):
            w.u32(key.rawValue); w.u64(generation); return (1, id)
        case let .delete(id, count):
            guard (1...4096).contains(count) else { throw AIWireError.field }
            w.u32(count); return (2, id)
        case let .l1Commit(id, kind, outcome, segment, proof):
            w.u32(kind.rawValue); w.u32(outcome.rawValue); w.u64(segment)
            try w.optional(proof) { try $0.proof($1) }; return (3, id)
        case let .userNavigate(id, index, stable, kind):
            w.u32(index); w.optional(stable) { $0.u64($1) }; w.u32(kind.rawValue); return (4, id)
        case let .candidateChanged(id, revision, total, snapshot, anchor):
            w.u64(revision); w.u32(total)
            try w.optional(snapshot) { try $0.snapshot($1) }
            try w.optional(anchor) { try $0.anchor($1) }; return (5, id)
        case let .contextChanged(id, revision, context):
            w.u64(revision); try w.context(context); return (6, id)
        case let .timer(id, kind, deadline, token):
            w.u32(kind.rawValue); w.u64(deadline); w.u64(token); return (7, id)
        case let .orderInstall(id, order, request, publication):
            try w.order(order); w.u64(request); w.u64(publication); return (8, id)
        default:
            return try writeLifecycle(event, into: &w)
        }
    }

    private static func writeLifecycle(_ event: AIEvent, into w: inout AIWireWriter) throws -> (UInt32, AIIdentity) {
        switch event {
        case let .activate(id, activation, client, session):
            w.u64(activation); w.u64(client); w.u64(session); return (9, id)
        case let .deactivate(id, activation, reason):
            w.u64(activation); w.u32(reason.rawValue); return (10, id)
        case let .secureChanged(id, secure):
            w.bool(secure); return (11, id)
        case let .configChanged(id, config, capability, local, continuation, policy):
            w.u64(config); w.u64(capability); w.bool(local); w.bool(continuation); w.u32(policy.rawValue)
            return (12, id)
        case let .cancel(id, request, kind):
            w.u64(request); w.u32(kind.rawValue); return (13, id)
        default:
            return try writePublication(event, into: &w)
        }
    }

    private static func writePublication(_ event: AIEvent, into w: inout AIWireWriter) throws -> (UInt32, AIIdentity) {
        switch event {
        case let .rewritePreview(id, target):
            try w.target(target); return (14, id)
        case let .rewriteConfirm(id, transaction, nonce, redacted, config):
            w.u64(transaction); w.u64(nonce)
            try w.string(redacted, cap: AIWireLimit.rewriteBytes, utf16Cap: AIWireLimit.rewriteUTF16)
            w.u64(config); return (15, id)
        case let .rewriteApply(id, transaction, nonce, revision, intent):
            w.u64(transaction); w.u64(nonce); w.u64(revision); w.u32(intent.rawValue); return (16, id)
        case let .continuationAccept(id, nonce, anchor, suffix):
            w.u64(nonce); try w.anchor(anchor); try w.string(suffix, cap: AIWireLimit.continuation); return (17, id)
        case let .continuationDismiss(id, nonce):
            w.u64(nonce); return (18, id)
        case let .reset(id, reason):
            w.u32(reason.rawValue); return (19, id)
        case let .orderPublished(id, request, publication, frame, geometry):
            w.u64(request); w.u64(publication); w.u64(frame); w.u64(geometry); return (20, id)
        default:
            throw AIWireError.tag
        }
    }

    // MARK: Provider 结果（§5.6）

    public static func encode(_ result: AIProviderResult) throws -> AITransportResult {
        var w = AIWireWriter()
        switch (result.status, result.output) {
        case (.success, .rank(let ids)) where result.kind == .rank && result.error_code == 0:
            try w.ids(ids)
        // Task 35：V2 rankWithCorrections（transport kind=4, semantic rank=1）。
        // 走 V2 envelope 编码：layout 与 Rust `core/crates/ffi/src/ai_wire/correction.rs`
        // 中 `rank_with_corrections` payload 一致。
        case (.success, .rankWithCorrections(let value)) where result.kind == .rank && result.error_code == 0:
            return AITransportResult(
                status: result.status.rawValue,
                kind: CloudL2WireTag.rankTransportKindV2,  // 4 (V2 transport kind)
                flags: 0,
                identity: result.stamp.identity.transport,
                error_code: 0,
                payload: try CloudL2EffectEncoder.encodeRankWithCorrections(value),
                proof: Data()
            )
        case (.success, .continuation(let suffix)) where result.kind == .continuation && result.error_code == 0:
            try w.string(suffix, cap: AIWireLimit.continuation)
        case (.success, .rewrite(let text)) where result.kind == .rewrite && result.error_code == 0:
            try w.string(text, cap: AIWireLimit.rewriteBytes, utf16Cap: AIWireLimit.rewriteUTF16)
        case (.failure, .none) where (1...5).contains(result.error_code):
            w.u64(result.error_code)
        case (.cancelled, .none) where result.error_code == AIErrorCode.cancelled.rawValue:
            w.u64(result.error_code)
        default:
            throw AIWireError.field
        }
        guard w.bytes.count <= AIWireLimit.resultPayload else { throw AIWireError.capacity }
        return AITransportResult(status: result.status.rawValue, kind: result.kind.rawValue, flags: 0,
                                 identity: result.stamp.identity.transport, error_code: result.error_code,
                                 payload: Data(w.bytes), proof: Data())
    }

    // MARK: Effect（§7）

    public static func decode(_ batch: AITransportBatch) throws -> OwnedAIBatch {
        guard batch.effects.count <= AIWireLimit.batchEffects else { throw AIWireError.capacity }
        return OwnedAIBatch(identity: AIIdentity(transport: batch.identity), effects: try batch.effects.map(decode))
    }

    public static func decode(_ effect: AITransportEffect) throws -> OwnedAIEffect {
        guard effect.payload.count <= AIWireLimit.effectPayload else { throw AIWireError.capacity }
        let id = AIIdentity(transport: effect.identity)
        if (16...20).contains(effect.kind) {
            return try decodeV2Effects(effect, id)
        }
        // Task 5：L2 dedicated envelope (schema=3, kind=27)。
        // 独立 reader：与 V1 `AIWireReader` (schema=1) 和 V2 envelope
        // (`CloudL2EffectDecoder`, schema=2) 严格不互通；任何错误都
        // 抛 `AIL2WireError`，不向上冒泡成 V1/V2 error 之一。
        if effect.kind == AIL2WireTag.effectRequest {
            return try decodeL2Request(effect, id)
        }
        if effect.kind == 28 {
            return .l2Overlay(identity: id, payload: try AIL2WireCodec.decodeOverlay(effect.payload))
        }
        if effect.kind == 29 {
            var r = try AIL2WireReader(effect.payload, kind: 29)
            let generation = try r.u64()
            let deadline = try r.u64()
            try r.finish()
            return .l2Wake(identity: id, generation: generation, deadline: deadline)
        }
        if (70...73).contains(effect.kind) { return .l3Auto(identity: id, effect: try AIL3AutoEffect.decode(effect)) }
        var r = try AIWireReader(effect.payload)
        let decoded = try decode(effect, &r)
        try r.finish()
        return decoded
    }

    // Task 5：解码 L2 request envelope（schema=3 prefix + body）。
    // AIL2WireReader 自带 finish()，body 任意 trailing 字节会抛 `.trailing`。
    private static func decodeL2Request(_ effect: AITransportEffect, _ id: AIIdentity) throws -> OwnedAIEffect {
        let envelope = try AIL2WireCodec.decodeL2Request(effect.payload)
        return .l2Request(identity: id, arg0: effect.arg0, arg1: effect.arg1, payload: envelope)
    }

    private static func decode(_ e: AITransportEffect, _ r: inout AIWireReader) throws -> OwnedAIEffect {
        let id = AIIdentity(transport: e.identity)
        switch e.kind {
        case 1: return .rankWake(identity: id, arg0: e.arg0, arg1: e.arg1,
                                 payload: AIRankWakePayload(timer_token: try r.u64()))
        case 2: return .rankRequest(identity: id, arg0: e.arg0, arg1: e.arg1,
                                    payload: AIRankProviderRequest(snapshot: try r.snapshot(), context: try r.context()))
        case 3: return .rankPrepared(identity: id, arg0: e.arg0, arg1: e.arg1, payload: try r.order())
        case 4: return .rankInstalled(identity: id, arg0: e.arg0, arg1: e.arg1, payload: AIInstallReceipt(
                    prepared_request_id: try r.u64(), publication_revision: try r.u64(), frame_generation: try r.u64()))
        case 5: return .continuationRequest(identity: id, arg0: e.arg0, arg1: e.arg1,
                    payload: AIContinuationProviderRequest(anchor: try r.anchor(), context: try r.context()))
        case 6: return .continuationReady(identity: id, arg0: e.arg0, arg1: e.arg1, payload: AIContinuationRecord(
                    anchor: try r.anchor(), suffix: try r.string(cap: AIWireLimit.continuation),
                    continuation_nonce: try r.u64()))
        case 7: return .hideContinuation(identity: id, arg0: e.arg0, arg1: e.arg1, payload: AIEmptyPayload())
        default: return try decodeTail(e, id, &r)
        }
    }

    private static func decodeTail(_ e: AITransportEffect, _ id: AIIdentity,
                                   _ r: inout AIWireReader) throws -> OwnedAIEffect {
        switch e.kind {
        case 8: return .cancelRequest(identity: id, arg0: e.arg0, arg1: e.arg1,
                                      payload: AICancelRecord(reason: try r.enumeration(AICancelKind.self)))
        case 9: return .localBusy(identity: id, arg0: e.arg0, arg1: e.arg1,
                                  payload: AIBusyRecord(reason: try r.enumeration(AIReason.self)))
        case 10: return .localUnavailable(identity: id, arg0: e.arg0, arg1: e.arg1,
                                          payload: AIUnavailableRecord(reason: try r.enumeration(AIReason.self)))
        case 11: return .staleDropped(identity: id, arg0: e.arg0, arg1: e.arg1,
                                      payload: AIStaleRecord(reason: try r.enumeration(AIReason.self)))
        case 12: return .rewritePreview(identity: id, arg0: e.arg0, arg1: e.arg1, payload: try r.target())
        case 13: return .rewriteResult(identity: id, arg0: e.arg0, arg1: e.arg1, payload: AIRewritePreviewResult(
                    result: try r.rewriteText(), result_revision: try r.u64(), apply_nonce: try r.u64(),
                    apply_mode: try r.enumeration(AIRewriteApplyMode.self)))
        case 14: return try decodeDecision(e, id, &r)
        case 15: return .rewriteRequest(identity: id, arg0: e.arg0, arg1: e.arg1, payload: AIRewriteSend(
                    system: try r.rewriteText(), redacted: try r.rewriteText(), config_revision: try r.u64()))
        // Task 35：V2 effects 16..20。kind 16/17/19 的 V1-inline sub-record 字段
        // 由 `AIWireReader` 直接消费（无 V1 schema=1 prefix）；kind 18/20 的
        // V2 envelope body 通过 `CloudL2EffectDecoder` 解码（自带 V2 prefix）。
        default: return try decodeV2Effects(e, id)
        }
    }

    private static func decodeV2Effects(_ e: AITransportEffect, _ id: AIIdentity) throws -> OwnedAIEffect {
        switch e.kind {
        case 16:
            let value = try CloudL2EffectDecoder.decodeRankRequestV2(e.payload)
            return .rankRequestV2(identity: id, arg0: e.arg0, arg1: e.arg1,
                                  payload: value.request, requestConfig: value.config, witness: value.witness)
        case 17:
            let value = try CloudL2EffectDecoder.decodeRankPreparedV2(e.payload)
            return .rankPreparedV2(identity: id, arg0: e.arg0, arg1: e.arg1, payload: value)
        case 18:
            let value = try CloudL2EffectDecoder.decodeRankInstalledV2(e.payload)
            return .rankInstalledV2(identity: id, arg0: e.arg0, arg1: e.arg1, payload: value)
        case 19:
            let value = try CloudL2EffectDecoder.decodeContinuationRequestV2(e.payload)
            return .continuationRequestV2(identity: id, arg0: e.arg0, arg1: e.arg1,
                                          payload: value.request, requestConfig: value.config)
        case 20:
            let value = try CloudL2EffectDecoder.decodeDisplayPreviewReadyV2(e.payload)
            return .displayPreviewReadyV2(identity: id, arg0: e.arg0, arg1: e.arg1, payload: value)
        default:
            throw AIWireError.tag
        }
    }

    /// ApplyDecision（tag 14）：arg0 = PublicationMode 选择 typed union 分支；arg1 必须等于消费的 nonce。
    private static func decodeDecision(_ e: AITransportEffect, _ id: AIIdentity,
                                       _ r: inout AIWireReader) throws -> OwnedAIEffect {
        guard let mode = AIPublicationMode(rawValue: e.arg0) else { throw AIWireError.tag }
        switch mode {
        case .continuation:
            let apply = AIContinuationApply(anchor: try r.anchor(), suffix: try r.string(cap: AIWireLimit.continuation),
                                            continuation_nonce: try r.u64())
            guard apply.continuation_nonce == e.arg1 else { throw AIWireError.field }
            return .applyContinuation(identity: id, arg0: e.arg0, arg1: e.arg1, payload: apply)
        case .rewrite:
            let permit = AIApplyPermit(result: try r.rewriteText(), selected_range: try r.span(),
                                       proof: try r.optional { try $0.proof() }, result_revision: try r.u64(),
                                       apply_nonce: try r.u64(), apply_mode: try r.enumeration(AIRewriteApplyMode.self))
            guard permit.apply_nonce == e.arg1 else { throw AIWireError.field }
            return .applyRewrite(identity: id, arg0: e.arg0, arg1: e.arg1, payload: permit)
        }
    }

    // MARK: Task 5：V2 envelope 内嵌 V1 owned 字节

    /// 编码 AIFullSnapshot 为原始 V1 字段字节（去除 schema 前缀）。
    /// 用于 V2 RankRequestV2 / ContinuationRequestV2 envelope 内嵌。
    public static func encodeSnapshotBytes(_ value: AIFullSnapshot) throws -> Data {
        var w = AIWireWriter()
        try w.snapshot(value)
        return Data(w.bytes.dropFirst(4))
    }

    /// 编码 AIContextRecord 为原始 V1 字段字节。
    public static func encodeContextBytes(_ value: AIContextRecord) throws -> Data {
        var w = AIWireWriter()
        try w.context(value)
        return Data(w.bytes.dropFirst(4))
    }

    /// 编码 AIFullSpanAnchor 为原始 V1 字段字节。
    public static func encodeAnchorBytes(_ value: AIFullSpanAnchor) throws -> Data {
        var w = AIWireWriter()
        try w.anchor(value)
        return Data(w.bytes.dropFirst(4))
    }
}
