import Foundation
import HostSupport

// Task 35：V2 Display Preview / Finalize 边界的 wire codec。
//
// 字段顺序与 Rust `core/crates/ffi/src/ai_wire/{writer,reader,v2_records,
// correction}.rs` 1:1 对齐。V2 envelope 内的 V1 sub-record **不带** schema=1
// 前缀；写入时复用 `AIWireWriter`（schema=1 自动前缀）然后 `dropFirst(4)`。
// 身份（identity 15 字段）走 native `AITransportEvent.identity` / `AITransportEffect.identity`，
// 不进 payload。

// MARK: - 公共 tag 常量扩展

extension CloudL2WireTag {
    // Events 22/25/26
    public static let displayPreviewV2: UInt32 = 25
    public static let displayFinalizeV2: UInt32 = 26
    // Effects 16..20 已在原文件声明
    // Effect 20
    public static let displayPreviewReadyV2: UInt32 = 20
    // Result kind for rankWithCorrections (transport kind=4, semantic rank=1)
    public static let rankTransportKindV2: UInt32 = 4
}

// MARK: - 工具：把 V1 字段字节（drop schema 前缀）追加到 V2 buffer

/// 复用 `AIWireWriter` 写 V1 sub-record 后，剥离前 4 字节 schema 前缀，
/// 追加到外部 V2 buffer；这是 V2 envelope 内嵌 V1 sub-record 的唯一编码路径。
enum V1InlineBytes {
    static func snapshot(_ value: AIFullSnapshot) throws -> [UInt8] {
        var w = AIWireWriter()
        try w.snapshot(value)
        return Array(w.bytes.dropFirst(4))
    }

    static func context(_ value: AIContextRecord) throws -> [UInt8] {
        var w = AIWireWriter()
        try w.context(value)
        return Array(w.bytes.dropFirst(4))
    }

    static func anchor(_ value: AIFullSpanAnchor) throws -> [UInt8] {
        var w = AIWireWriter()
        try w.anchor(value)
        return Array(w.bytes.dropFirst(4))
    }

    static func order(_ value: AICandidateOrder) throws -> [UInt8] {
        var w = AIWireWriter()
        try w.order(value)
        return Array(w.bytes.dropFirst(4))
    }

    static func ids(_ value: [UInt64]) throws -> [UInt8] {
        var w = AIWireWriter()
        try w.ids(value)
        return Array(w.bytes.dropFirst(4))
    }
}

// MARK: - OrderInstallV2 body 编码

extension CloudL2WireWriter {
    /// 写 OrderInstallV2 内嵌 body（去 V1 8-byte prefix），与 event23/25 共享布局。
    mutating func encodeOrderInstallV2Body(_ value: OrderInstallV2) throws {
        writeU64(value.prepared_request_id)
        writeU64(value.prepared_publication_revision)
        writeU64(value.geometry_revision)
        writeU32(value.first_page_count)
        // order: V1 inline sub-record
        try append(V1InlineBytes.order(value.prepared.order))
        // proposals_v2: V2 inline
        try encodeProposalsV2(value.prepared.corrections)
    }

    /// event25 DisplayPreviewV2 payload：`schema=2 + tag=25 + u32 include_corrections + body`。
    static func encodeDisplayPreviewV2Payload(_ value: DisplayPreviewV2) throws -> Data {
        var w = CloudL2WireWriter()
        w.writeV2Prefix(tag: CloudL2WireTag.displayPreviewV2)
        w.writeBoolV2(value.include_corrections)
        try w.encodeOrderInstallV2Body(value.install)
        return w.data
    }

    /// event26 DisplayFinalizeV2 payload（44 bytes）：`schema=2 + tag=26 + 5×u64 + u32`。
    /// native identity 必须等于 preview 完整 identity，由 host 侧在 finalize 前再核对。
    static func encodeDisplayFinalizeV2Payload(_ value: DisplayFinalizeV2) -> Data {
        var w = CloudL2WireWriter(capacity: 44)
        w.writeV2Prefix(tag: CloudL2WireTag.displayFinalizeV2)
        w.writeU64(value.preview_revision)
        w.writeU64(value.prepared_request_id)
        w.writeU64(value.prepared_publication_revision)
        w.writeU64(value.geometry_revision)
        w.writeU32(value.first_page_count)
        return w.data
    }

    /// event22 CandidateChangedV2 payload：`schema=2 + tag=22 + V1 inline change + ?witness`。
    /// change 字段是 V1 inline `candidateChanged` 记录（candidate_revision +
    /// total_count + optional snapshot + optional anchor）。
    static func encodeCandidateChangedV2Payload(_ value: CandidateChangedV2) throws -> Data {
        var w = CloudL2WireWriter()
        w.writeV2Prefix(tag: CloudL2WireTag.candidateChangedV2)
        // V1 inline change body: u64 + u32 + optionalV1(snapshot) + optionalV1(anchor)
        w.writeU64(value.candidate_revision)
        w.writeU32(value.total_count)
        let snapshotBytes = try V1InlineBytes.snapshotOrEmpty(value.snapshot)
        w.append(snapshotBytes)
        let anchorBytes = try V1InlineBytes.anchorOrEmpty(value.anchor)
        w.append(anchorBytes)
        // V2 optional witness
        try w.writeOptionalV2(value.witness) { w, witness in
            try w.encodeWitnessV2(witness)
        }
        return w.data
    }

    /// effect20 DisplayPreviewReadyV2 payload（最小 64 bytes，不含 entry）：
    /// `schema=2 + tag=20 + 5×u64 + 2×u32 + u32 + u32 count + entries`。
    /// entry = `u64 stable_id + u32 source + string text`。
    static func encodeDisplayPreviewReadyV2Payload(_ value: DisplayPreviewReadyV2) throws -> Data {
        try validateDisplayPreviewReadyV2(value)
        var w = CloudL2WireWriter()
        w.writeV2Prefix(tag: CloudL2WireTag.displayPreviewReadyV2)
        w.writeU64(value.preview_revision)
        w.writeU64(value.prepared_request_id)
        w.writeU64(value.prepared_publication_revision)
        w.writeU64(value.display_revision)
        w.writeU64(value.geometry_revision)
        w.writeU32(value.first_page_count)
        w.writeU32(value.tail_slots)
        w.writeBoolV2(value.include_corrections)
        try w.writeCount(value.candidates.count)
        for candidate in value.candidates {
            w.writeU64(candidate.stable_id)
            w.writeU32(candidate.source.rawValue)
            try w.writeString(candidate.text)
        }
        return w.data
    }

    fileprivate static func validateDisplayPreviewReadyV2(_ value: DisplayPreviewReadyV2) throws {
        guard (1...Int(CloudL2WireLimit.maxDisplayItems)).contains(value.candidates.count),
              value.first_page_count <= value.candidates.count,
              (1...2).contains(value.tail_slots),
              Set(value.candidates.map(\.stable_id)).count == value.candidates.count,
              value.candidates.allSatisfy({
                  !$0.text.isEmpty && $0.text.utf8.count <= CloudL2WireLimit.maxKeyboardCorrectionTextBytes
              }) else { throw CloudL2WireError.field }
        guard value.include_corrections || value.candidates.allSatisfy({ $0.source != .correction }) else {
            throw CloudL2WireError.field
        }
    }

    /// effect18 RankInstalledV2 payload:`schema=2 + tag=18 + V1 inline receipt + V2 inline order`。
    static func encodeRankInstalledV2Payload(_ value: RankInstalledV2) throws -> Data {
        var w = CloudL2WireWriter()
        w.writeV2Prefix(tag: CloudL2WireTag.rankInstalledV2)
        // V1 inline receipt: u64, u64, u64
        w.writeU64(value.receipt.prepared_request_id)
        w.writeU64(value.receipt.publication_revision)
        w.writeU64(value.receipt.frame_generation)
        // V2 inline display_order_v2
        try w.encodeDisplayOrderV2(value.order)
        return w.data
    }
}

// V1 inline sub-record 写入：snapshot/anchor 在 V1 是 optional；但 task 35
// 的 V2 envelope 内嵌 V1 记录时，optional 标志仍按 V1 `u8(0/1)` 处理。
// 写入 V1 record（含 schema=1 prefix），drop prefix，再 append 到 V2 buffer。
extension V1InlineBytes {
    /// 写 V1 inline snapshot 字段（含 optional 标志），返回 V1 field bytes。
    static func snapshotOrEmpty(_ value: AIFullSnapshot?) throws -> [UInt8] {
        var w = AIWireWriter()
        if let value = value {
            w.bool(true)
            try w.snapshot(value)
        } else {
            w.bool(false)
        }
        return Array(w.bytes.dropFirst(4))
    }

    static func anchorOrEmpty(_ value: AIFullSpanAnchor?) throws -> [UInt8] {
        var w = AIWireWriter()
        if let value = value {
            w.bool(true)
            try w.anchor(value)
        } else {
            w.bool(false)
        }
        return Array(w.bytes.dropFirst(4))
    }
}

// MARK: - 解码：V2 effects 16..20 / events 22/25/26

extension CloudL2WireReader {
    /// 解码 effect20 DisplayPreviewReadyV2 body（不含 V2 prefix）。
    /// 最小 64 bytes（仅 count，无 entry），最多 514 entry。
    mutating func decodeDisplayPreviewReadyV2() throws -> DisplayPreviewReadyV2 {
        let previewRev = try readU64()
        let preparedReq = try readU64()
        let preparedPub = try readU64()
        let displayRev = try readU64()
        let geometryRev = try readU64()
        let firstPage = try readU32()
        let tailSlots = try readU32()
        let include = try readBoolV2()
        let count = try readCount(Int(CloudL2WireLimit.maxDisplayItems), 16)
        guard firstPage <= UInt32(count) else { throw CloudL2WireError.field }
        var candidates: [DisplayPreviewCandidate] = []
        candidates.reserveCapacity(count)
        for _ in 0..<count {
            let stable = try readU64()
            let sourceRaw = try readU32()
            guard let source = DisplaySource(rawValue: sourceRaw) else { throw CloudL2WireError.tag }
            guard include || source != .correction else { throw CloudL2WireError.field }
            let text = try readString(Int(CloudL2WireLimit.maxKeyboardCorrectionTextBytes))
            guard !text.isEmpty else { throw CloudL2WireError.field }
            candidates.append(DisplayPreviewCandidate(stable_id: stable, source: source, text: text))
        }
        let value = DisplayPreviewReadyV2(
            preview_revision: previewRev,
            prepared_request_id: preparedReq,
            prepared_publication_revision: preparedPub,
            display_revision: displayRev,
            geometry_revision: geometryRev,
            first_page_count: firstPage,
            tail_slots: tailSlots,
            include_corrections: include,
            candidates: candidates
        )
        try CloudL2WireWriter.validateDisplayPreviewReadyV2(value)
        return value
    }

    /// 解码 effect18 RankInstalledV2 body。
    mutating func decodeRankInstalledV2() throws -> RankInstalledV2 {
        let req = try readU64()
        let pub = try readU64()
        let frame = try readU64()
        let order = try decodeDisplayOrderV2()
        return RankInstalledV2(
            receipt: AIInstallReceipt(prepared_request_id: req, publication_revision: pub, frame_generation: frame),
            order: order
        )
    }

    /// 解码 event25 DisplayPreviewV2 body（含 include_corrections + OrderInstallV2）。
    mutating func decodeDisplayPreviewV2() throws -> DisplayPreviewV2 {
        let include = try readBoolV2()
        let install = try decodeOrderInstallV2Body()
        return DisplayPreviewV2(include_corrections: include, install: install)
    }

    /// 解码 event26 DisplayFinalizeV2 body。
    mutating func decodeDisplayFinalizeV2() throws -> DisplayFinalizeV2 {
        let previewRev = try readU64()
        let preparedReq = try readU64()
        let preparedPub = try readU64()
        let geometryRev = try readU64()
        let firstPage = try readU32()
        return DisplayFinalizeV2(
            preview_revision: previewRev,
            prepared_request_id: preparedReq,
            prepared_publication_revision: preparedPub,
            geometry_revision: geometryRev,
            first_page_count: firstPage
        )
    }

    /// 解码 OrderInstallV2 body（V1 inline 顺序：4×u32/u64 + V1 inline order + V2 inline proposals）。
    mutating func decodeOrderInstallV2Body() throws -> OrderInstallV2 {
        let req = try readU64()
        let pub = try readU64()
        let geometry = try readU64()
        let firstPage = try readU32()
        let order = try readV1Order()
        let corrections = try decodeProposalsV2()
        return OrderInstallV2(
            prepared_request_id: req,
            prepared_publication_revision: pub,
            geometry_revision: geometry,
            first_page_count: firstPage,
            prepared: RankPreparedV2(order: order, corrections: corrections)
        )
    }

    /// 解码 event22 CandidateChangedV2 body。
    mutating func decodeCandidateChangedV2() throws -> CandidateChangedV2 {
        let revision = try readU64()
        let total = try readU32()
        let snapshot = try readV1Optional { try $0.readV1Snapshot() }
        let anchor = try readV1Optional { try $0.readV1Anchor() }
        let witness = try readOptionalV2 { try $0.decodeWitnessV2() }
        return CandidateChangedV2(
            candidate_revision: revision,
            total_count: total,
            snapshot: snapshot,
            anchor: anchor,
            witness: witness
        )
    }

    /// 解码 effect16 RankRequestV2 body：V1 inline snapshot + V1 inline context + V2 requestConfig + V2 ?witness。
    mutating func decodeRankRequestV2() throws -> (snapshot: AIFullSnapshot, context: AIContextRecord,
                                                  config: L2RequestConfigV2, witness: KeyboardWitness?) {
        let snapshot = try readV1Snapshot()
        let context = try readV1Context()
        let config = try decodeRequestConfigV2()
        let witness = try readOptionalV2 { try $0.decodeWitnessV2() }
        return (snapshot, context, config, witness)
    }

    /// 解码 effect17 RankPreparedV2 body：V1 inline order + V2 inline proposals。
    mutating func decodeRankPreparedV2() throws -> RankPreparedV2 {
        let order = try readV1Order()
        let corrections = try decodeProposalsV2()
        return RankPreparedV2(order: order, corrections: corrections)
    }

    /// 解码 effect19 ContinuationRequestV2 body：V1 inline anchor + V1 inline context + V2 requestConfig。
    mutating func decodeContinuationRequestV2() throws -> (anchor: AIFullSpanAnchor, context: AIContextRecord,
                                                            config: L2RequestConfigV2) {
        let anchor = try readV1Anchor()
        let context = try readV1Context()
        let config = try decodeRequestConfigV2()
        return (anchor, context, config)
    }
}

// MARK: - rankWithCorrections V2 result 编码

extension AIWireCodec {
    /// 编码 result kind=4：schema=2 + tag=4 + rank(optional) + proposals_v2。
    /// 冻结顺序只用于本地核验；Rust 从已冻结的请求状态读取它。
    static func encodeRankWithCorrectionsV2(_ value: RankWithCorrections) throws -> Data {
        var w = CloudL2WireWriter()
        w.writeV2Prefix(tag: CloudL2WireTag.rankTransportKindV2)
        try w.writeOptionalV2(value.rank) { w, ids in
            try w.writeCount(ids.count)
            for id in ids { w.writeU64(id) }
        }
        try w.encodeProposalsV2(value.corrections)
        return w.data
    }
}
