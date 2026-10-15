import Foundation
import HostSupport

// Task 5：V2 顶层 record ↔ AITransport* 转换。
//
// 旧 V1 codec 保持不变；V2 顶层 record 的 payload bytes 由 `CloudL2WireCodec` 编出后，
// 直接作为 `AITransportEvent.payload` 或 `AITransportEffect.payload` 传递。
// 身份（identity 15 字段）不进入 V2 payload，由 native event/effect 的 identity 承载。

// MARK: - V2 Effect 编码（Host → AI）

public enum CloudL2EffectEncoder {
    /// RankRequestV2 (effect 16) payload = V2 顶层 record。
    /// snapshot/context 复用 V1 owned DTO 的 wire 编码（在 effect body 中作为原始 bytes）。
    public static func encodeRankRequestV2(
        snapshot: AIFullSnapshot,
        context: AIContextRecord,
        requestConfig: L2RequestConfigV2,
        witness: KeyboardWitness?
    ) throws -> Data {
        var w = CloudL2WireWriter()
        w.writeV2Prefix(tag: CloudL2WireTag.rankRequestV2)
        try w.writeBytesV2(Array(try AIWireCodec.encodeSnapshotBytes(snapshot)))
        try w.writeBytesV2(Array(try AIWireCodec.encodeContextBytes(context)))
        try w.encodeRequestConfigV2(requestConfig)
        try w.writeOptionalV2(witness) { ww, v in try ww.encodeWitnessV2(v) }
        return w.data
    }

    /// ContinuationRequestV2 (effect 19) payload = V2 顶层 record。
    public static func encodeContinuationRequestV2(
        anchor: AIFullSpanAnchor,
        context: AIContextRecord,
        requestConfig: L2RequestConfigV2
    ) throws -> Data {
        var w = CloudL2WireWriter()
        w.writeV2Prefix(tag: CloudL2WireTag.continuationRequestV2)
        try w.writeBytesV2(Array(try AIWireCodec.encodeAnchorBytes(anchor)))
        try w.writeBytesV2(Array(try AIWireCodec.encodeContextBytes(context)))
        try w.encodeRequestConfigV2(requestConfig)
        return w.data
    }

    /// ConfigChangedV2 (event 21) payload = V2 顶层 record（Host 内部 state → AI）。
    public static func encodeConfigChangedV2(_ value: L2ConfigV2) throws -> Data {
        try CloudL2V2Record.encodeConfigChanged(value)
    }

    /// SelectionRecordV2 (event 24) payload = V2 顶层 record（Host → AI 同步本地选择）。
    public static func encodeSelectionRecordV2(_ value: SelectionRecordV2) -> Data {
        CloudL2V2Record.encodeSelectionRecord(value)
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
}
