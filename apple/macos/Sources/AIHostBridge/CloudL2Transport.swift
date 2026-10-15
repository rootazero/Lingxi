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
