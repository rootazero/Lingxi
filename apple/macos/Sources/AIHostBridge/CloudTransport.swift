import Foundation
import HostSupport

// Task 5：V2 顶层 record ↔ AITransport* 载荷转换（仅 Host 内部 state → AI 的同步事件）。
//
// V1 codec 与 owned DTO 完全独立：V2 顶层 record 的 payload bytes 由 `CloudL2V2Record`
// 内部直接编出后，作为 `AITransportEvent.payload` 传递；不经过 V1 wire 编码。
// 身份（identity 15 字段）不进入 V2 payload，由 native event 的 identity 承载。
// `RankRequestV2` (effect 16) 与 `ContinuationRequestV2` (effect 19) 不在 Swift 侧
// 构造——其 request body 交由 Rust 端按 V2 correction 内联布局编码，Swift 不持有
// 重复实现。

public enum CloudL2EffectEncoder {
    /// ConfigChangedV2 (event 21) payload = V2 顶层 record（Host 内部 state → AI）。
    public static func encodeConfigChangedV2(_ value: L2ConfigV2) throws -> Data {
        try CloudL2V2Record.encodeConfigChanged(value)
    }

    public static func encodeSelectionRecordV2(_ value: SelectionRecordV2) -> Data {
        CloudL2V2Record.encodeSelectionRecord(value)
    }

    /// CandidateChangedV2 (event 22) payload.
    public static func encodeCandidateChangedV2(_ value: CandidateChangedV2) throws -> Data {
        try CloudL2WireWriter.encodeCandidateChangedV2Payload(value)
    }

    /// DisplayPreviewV2 (event 25) payload.
    public static func encodeDisplayPreviewV2(_ value: DisplayPreviewV2) throws -> Data {
        try CloudL2WireWriter.encodeDisplayPreviewV2Payload(value)
    }

    /// DisplayFinalizeV2 (event 26) payload.
    public static func encodeDisplayFinalizeV2(_ value: DisplayFinalizeV2) -> Data {
        CloudL2WireWriter.encodeDisplayFinalizeV2Payload(value)
    }

    public static func encodeDisplayPreviewReadyV2(_ value: DisplayPreviewReadyV2) throws -> Data {
        try CloudL2WireWriter.encodeDisplayPreviewReadyV2Payload(value)
    }

    public static func encodeRankInstalledV2(_ value: RankInstalledV2) throws -> Data {
        try CloudL2WireWriter.encodeRankInstalledV2Payload(value)
    }

    /// RankWithCorrections result kind=4 payload.
    public static func encodeRankWithCorrections(_ value: RankWithCorrections) throws -> Data {
        try AIWireCodec.encodeRankWithCorrectionsV2(value)
    }
}

// MARK: - V2 Effect 解码（AI → Host）

public enum CloudL2EffectDecoder {
    public static func decodeConfigChangedV2(_ payload: Data) throws -> L2ConfigV2 {
        try CloudL2V2Record.decodeConfigChanged(Array(payload))
    }

    public static func decodeSelectionRecordV2(_ payload: Data) throws -> SelectionRecordV2 {
        try CloudL2V2Record.decodeSelectionRecord(Array(payload))
    }

    public static func decodeRankRequestV2(_ payload: Data) throws -> (request: AIRankProviderRequest,
                                                                      config: L2RequestConfigV2,
                                                                      witness: KeyboardWitness?) {
        var r = try CloudL2V2Record.readV2Prefix(Array(payload), expectedTag: CloudL2WireTag.rankRequestV2)
        let value = try r.decodeRankRequestV2()
        try r.finish()
        return (AIRankProviderRequest(snapshot: value.snapshot, context: value.context), value.config, value.witness)
    }

    public static func decodeRankPreparedV2(_ payload: Data) throws -> RankPreparedV2 {
        var r = try CloudL2V2Record.readV2Prefix(Array(payload), expectedTag: CloudL2WireTag.rankPreparedV2)
        let value = try r.decodeRankPreparedV2()
        try r.finish()
        return value
    }

    public static func decodeRankInstalledV2(_ payload: Data) throws -> RankInstalledV2 {
        var r = try CloudL2V2Record.readV2Prefix(Array(payload), expectedTag: CloudL2WireTag.rankInstalledV2)
        let value = try r.decodeRankInstalledV2()
        try r.finish()
        return value
    }

    public static func decodeContinuationRequestV2(_ payload: Data) throws -> (request: AIContinuationProviderRequest,
                                                                               config: L2RequestConfigV2) {
        var r = try CloudL2V2Record.readV2Prefix(Array(payload), expectedTag: CloudL2WireTag.continuationRequestV2)
        let value = try r.decodeContinuationRequestV2()
        try r.finish()
        return (AIContinuationProviderRequest(anchor: value.anchor, context: value.context), value.config)
    }

    public static func decodeDisplayPreviewReadyV2(_ payload: Data) throws -> DisplayPreviewReadyV2 {
        var r = try CloudL2V2Record.readV2Prefix(Array(payload), expectedTag: CloudL2WireTag.displayPreviewReadyV2)
        let value = try r.decodeDisplayPreviewReadyV2()
        try r.finish()
        return value
    }
}
