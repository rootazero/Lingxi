import Foundation
import HostSupport

// Task 5：V2 Cloud L2 LE wire codec。
//
// 字节布局与 Rust `core/crates/ffi/src/ai_wire/{writer,reader,v2_records,correction}.rs`
// 1:1 对齐。所有多字节整数 LE；string/bytes/array = `u32(len) + data + 0 填充到 4 对齐`。
// 顶层 prefix = `u32(V2_SCHEMA=2) + u32(tag)`；V2 内的 sub-record 字段为 inline（不带
// 额外 prefix）。V2 boolean = `u32(0/1)`；V2 optional = `u32(0)` 或 `u32(1) + value`。
// 全部错误用 `CloudL2WireError` 表达，未列出的枚举值解码即拒绝。

// MARK: - Errors

public enum CloudL2WireError: Error, Equatable, Sendable {
    case truncated
    case trailingBytes
    case tag
    case utf8
    case padding
    case capacity
    case overflow
    case field
}

// MARK: - Writer

public struct CloudL2WireWriter {
    private(set) var data: Data

    public init(capacity: Int = 256) {
        self.data = Data(capacity: capacity)
    }

    public mutating func append(_ bytes: [UInt8]) {
        data.append(contentsOf: bytes)
    }

    public mutating func writeU8(_ value: UInt8) {
        data.append(value)
    }

    public mutating func writeBoolV2(_ value: Bool) {
        writeU32(value ? 1 : 0)
    }

    public mutating func writeU32(_ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func writeU64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    /// 写入 u32 count + 0 填充到 4 字节对齐。
    public mutating func writeCount(_ value: Int) throws {
        guard value >= 0, value <= Int(UInt32.max) else { throw CloudL2WireError.overflow }
        writeU32(UInt32(value))
    }

    /// 写入 u32(len) + UTF-8 bytes + 0 填充到 4 字节对齐。
    public mutating func writeString(_ value: String) throws {
        let bytes = Array(value.utf8)
        try writeCount(bytes.count)
        for byte in bytes { data.append(byte) }
        let padding = (4 - bytes.count % 4) % 4
        for _ in 0..<padding { data.append(0) }
    }

    /// 写入 u32(len) + bytes + 0 填充到 4 字节对齐（用于 V2 bytes 字段，如 `original_keys`）。
    public mutating func writeBytesV2(_ value: [UInt8]) throws {
        try writeCount(value.count)
        for byte in value { data.append(byte) }
        let padding = (4 - value.count % 4) % 4
        for _ in 0..<padding { data.append(0) }
    }

    /// V2 optional：None = `u32(0)`；Some = `u32(1) + body`。
    public mutating func writeOptionalV2<T>(_ value: T?, _ body: (inout CloudL2WireWriter, T) throws -> Void) throws {
        switch value {
        case .none:
            writeU32(0)
        case .some(let v):
            writeU32(1)
            try body(&self, v)
        }
    }

    /// 写入 V2 顶层 prefix：`u32(2) + u32(tag)`。
    public mutating func writeV2Prefix(tag: UInt32) {
        writeU32(CloudL2WireLimit.v2Schema)
        writeU32(tag)
    }
}

// MARK: - Reader

public struct CloudL2WireReader {
    private let bytes: [UInt8]
    private var offset: Int

    public init(bytes: [UInt8]) {
        self.bytes = bytes
        self.offset = 0
    }

    public var remaining: Int { bytes.count - offset }

    public mutating func readU8() throws -> UInt8 {
        guard offset < bytes.count else { throw CloudL2WireError.truncated }
        let value = bytes[offset]
        offset += 1
        return value
    }

    public mutating func readBoolV2() throws -> Bool {
        switch try readU32() {
        case 0: return false
        case 1: return true
        default: throw CloudL2WireError.tag
        }
    }

    public mutating func readU32() throws -> UInt32 {
        guard offset + 4 <= bytes.count else { throw CloudL2WireError.truncated }
        let value = UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
        offset += 4
        return value
    }

    public mutating func readU64() throws -> UInt64 {
        guard offset + 8 <= bytes.count else { throw CloudL2WireError.truncated }
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(bytes[offset + i]) << (8 * i)
        }
        offset += 8
        return value
    }

    public mutating func readCount(_ max: Int, _ elementSize: Int) throws -> Int {
        let value = try readU32()
        guard Int(value) <= max else { throw CloudL2WireError.capacity }
        // Rust 端在 `count` 之后做预算检查；这里只做上限校验。
        _ = elementSize
        return Int(value)
    }

    public mutating func readString(_ maxBytes: Int) throws -> String {
        let length = try readCount(maxBytes, 1)
        guard offset + length <= bytes.count else { throw CloudL2WireError.truncated }
        let slice = Array(bytes[offset..<offset + length])
        offset += length
        // 跳过 0 填充
        let padding = (4 - length % 4) % 4
        guard offset + padding <= bytes.count else { throw CloudL2WireError.truncated }
        for i in 0..<padding {
            if bytes[offset + i] != 0 { throw CloudL2WireError.padding }
        }
        offset += padding
        guard let string = String(bytes: slice, encoding: .utf8) else { throw CloudL2WireError.utf8 }
        return string
    }

    public mutating func readBytesV2(_ maxBytes: Int) throws -> [UInt8] {
        let length = try readCount(maxBytes, 1)
        guard offset + length <= bytes.count else { throw CloudL2WireError.truncated }
        let slice = Array(bytes[offset..<offset + length])
        offset += length
        let padding = (4 - length % 4) % 4
        guard offset + padding <= bytes.count else { throw CloudL2WireError.truncated }
        for i in 0..<padding {
            if bytes[offset + i] != 0 { throw CloudL2WireError.padding }
        }
        offset += padding
        return slice
    }

    public mutating func readOptionalV2<T>(_ body: (inout CloudL2WireReader) throws -> T) throws -> T? {
        switch try readU32() {
        case 0: return nil
        case 1: return try body(&self)
        default: throw CloudL2WireError.tag
        }
    }

    public mutating func finish() throws {
        if offset != bytes.count { throw CloudL2WireError.trailingBytes }
    }
}

// MARK: - V2 DTO Encode

extension CloudL2WireWriter {
    public mutating func encodeModelIdentity(_ value: L2ModelIdentity) throws {
        try writeString(value.providerRevision)
        try writeString(value.modelRevision)
        try writeString(value.promptRevision)
    }

    /// 写入 L2ConfigV2（V2 event tag 21 ConfigChangedV2）。
    /// 必须在 encode 阶段拒绝超长 model identity 字符串（writer 不截断）。
    public mutating func encodeConfigV2Validated(_ value: L2ConfigV2) throws {
        if let m = value.localModelIdentity {
            try CloudL2WireGuard.assertString(
                m.providerRevision, limit: CloudL2WireLimit.maxModelIdentityBytes, field: "model.provider_revision")
            try CloudL2WireGuard.assertString(
                m.modelRevision, limit: CloudL2WireLimit.maxModelIdentityBytes, field: "model.model_revision")
            try CloudL2WireGuard.assertString(
                m.promptRevision, limit: CloudL2WireLimit.maxModelIdentityBytes, field: "model.prompt_revision")
        }
        try encodeConfigV2(value)
    }

    public mutating func encodeConfigV2(_ value: L2ConfigV2) throws {
        writeU64(value.configRevision)
        writeU64(value.capabilityRevision)
        writeBoolV2(value.aiEnabled)
        writeU32(value.mode.rawValue)
        writeBoolV2(value.continuationEnabled)
        writeU32(value.tailSlots)
        writeU32(value.cloudPolicy.rawValue)
        writeU64(value.consentRevision)
        writeBoolV2(value.cloudReady)
        try writeOptionalV2(value.localModelIdentity) { w, m in
            try w.encodeModelIdentity(m)
        }
    }

    public mutating func encodeRequestConfigV2(_ value: L2RequestConfigV2) throws {
        writeU32(value.mode.rawValue)
        writeU64(value.configRevision)
        writeU64(value.capabilityRevision)
        try writeOptionalV2(value.localModelIdentity) { w, m in
            try w.encodeModelIdentity(m)
        }
    }

    public mutating func encodeWitnessV2(_ value: KeyboardWitness) throws {
        try writeBytesV2(Array(value.originalKeys.utf8))
        writeU32(value.scheme.rawValue)
        try writeString(value.selectedPrefix)
    }

    public mutating func encodeEditV2(_ value: KeyboardEditV2) throws {
        writeU32(value.at)
        try writeOptionalV2(value.from) { w, v in w.writeU32(v) }
        try writeOptionalV2(value.to) { w, v in w.writeU32(v) }
    }

    public mutating func encodeProposalV2(_ value: KeyboardCorrectionProposal) throws {
        try writeBytesV2(Array(value.originalKeys.utf8))
        try writeBytesV2(Array(value.correctedKeys.utf8))
        try writeString(value.text)
        try writeCount(value.syllables.count)
        for syllable in value.syllables {
            writeU32(UInt32(syllable.value))
        }
        try writeCount(value.edits.count)
        for edit in value.edits {
            try encodeEditV2(edit)
        }
        writeU32(value.confidenceBps)
    }

    public mutating func encodeProposalsV2(_ values: [KeyboardCorrectionProposal]) throws {
        try writeCount(values.count)
        for proposal in values {
            try encodeProposalV2(proposal)
        }
    }

    public mutating func encodeDisplayCandidate(_ value: DisplayCandidate) throws {
        writeU64(value.stableID)
        try writeString(value.text)
        writeU32(value.source.rawValue)
        switch value.target {
        case .l1(let baseIndex):
            writeU32(0)
            writeU32(baseIndex)
        case .correction(let token):
            writeU32(1)
            writeU64(token)
        }
    }

    public mutating func encodeDisplayOrderV2(_ value: DisplayOrderV2) throws {
        writeU64(value.displayRevision)
        writeU64(value.geometryRevision)
        writeU32(value.firstPageCount)
        writeU32(value.tailSlots)
        try writeCount(value.candidates.count)
        for candidate in value.candidates {
            try encodeDisplayCandidate(candidate)
        }
    }

    public mutating func encodeSelectionV2(_ value: SelectionRecordV2) {
        writeU64(value.displayRevision)
        writeU64(value.geometryRevision)
        writeU64(value.stableID)
    }
}

// MARK: - V2 DTO Decode

extension CloudL2WireReader {
    public mutating func decodeModelIdentity() throws -> L2ModelIdentity {
        let provider = try readString(Int(CloudL2WireLimit.maxModelIdentityBytes))
        let model = try readString(Int(CloudL2WireLimit.maxModelIdentityBytes))
        let prompt = try readString(Int(CloudL2WireLimit.maxModelIdentityBytes))
        return L2ModelIdentity(providerRevision: provider, modelRevision: model, promptRevision: prompt)
    }

    public mutating func decodeConfigV2() throws -> L2ConfigV2 {
        let configRev = try readU64()
        let capRev = try readU64()
        let aiEnabled = try readBoolV2()
        let mode = try L2ProviderMode(wireValue: try readU32())
        let contEnabled = try readBoolV2()
        let tailSlots = try readU32()
        let policy = try L2CloudPolicy(wireValue: try readU32())
        let consentRev = try readU64()
        let cloudReady = try readBoolV2()
        let model = try readOptionalV2 { try $0.decodeModelIdentity() }
        return L2ConfigV2(
            configRevision: configRev, capabilityRevision: capRev,
            aiEnabled: aiEnabled, mode: mode, continuationEnabled: contEnabled,
            tailSlots: tailSlots, cloudPolicy: policy, consentRevision: consentRev,
            cloudReady: cloudReady, localModelIdentity: model
        )
    }

    public mutating func decodeRequestConfigV2() throws -> L2RequestConfigV2 {
        let mode = try L2ProviderMode(wireValue: try readU32())
        let configRev = try readU64()
        let capRev = try readU64()
        let model = try readOptionalV2 { try $0.decodeModelIdentity() }
        return L2RequestConfigV2(mode: mode, configRevision: configRev, capabilityRevision: capRev, localModelIdentity: model)
    }

    public mutating func decodeWitnessV2() throws -> KeyboardWitness {
        let original = try readBytesV2(Int(CloudL2WireLimit.maxKeyBytes))
        let schemeRaw = try readU32()
        guard let scheme = KeyboardScheme(rawValue: schemeRaw) else { throw CloudL2WireError.tag }
        let prefix = try readString(Int(CloudL2WireLimit.maxKeyboardCorrectionTextBytes))
        return KeyboardWitness(
            originalKeys: String(bytes: original, encoding: .utf8) ?? "",
            scheme: scheme, selectedPrefix: prefix
        )
    }

    public mutating func decodeEditV2() throws -> KeyboardEditV2 {
        let at = try readU32()
        let from = try readOptionalV2 { try $0.readU32() }
        let to = try readOptionalV2 { try $0.readU32() }
        return KeyboardEditV2(at: at, from: from, to: to)
    }

    public mutating func decodeProposalV2() throws -> KeyboardCorrectionProposal {
        let original = try readBytesV2(Int(CloudL2WireLimit.maxKeyBytes))
        let corrected = try readBytesV2(Int(CloudL2WireLimit.maxKeyBytes))
        let text = try readString(Int(CloudL2WireLimit.maxKeyboardCorrectionTextBytes))
        let syllableCount = try readCount(Int(CloudL2WireLimit.maxCorrectionSyllables), 4)
        var syllables: [KeyboardSyllable] = []
        syllables.reserveCapacity(syllableCount)
        for _ in 0..<syllableCount {
            let raw = try readU32()
            guard raw <= UInt32(UInt16.max) else { throw CloudL2WireError.overflow }
            syllables.append(KeyboardSyllable(value: UInt16(raw)))
        }
        let editCount = try readCount(Int(CloudL2WireLimit.maxCorrections), 12)
        var edits: [KeyboardEditV2] = []
        edits.reserveCapacity(editCount)
        for _ in 0..<editCount {
            edits.append(try decodeEditV2())
        }
        let confidence = try readU32()
        return KeyboardCorrectionProposal(
            originalKeys: String(bytes: original, encoding: .utf8) ?? "",
            correctedKeys: String(bytes: corrected, encoding: .utf8) ?? "",
            text: text, syllables: syllables, edits: edits, confidenceBps: confidence
        )
    }

    public mutating func decodeProposalsV2() throws -> [KeyboardCorrectionProposal] {
        let count = try readCount(Int(CloudL2WireLimit.maxCorrections), 24)
        var proposals: [KeyboardCorrectionProposal] = []
        proposals.reserveCapacity(count)
        for _ in 0..<count {
            proposals.append(try decodeProposalV2())
        }
        return proposals
    }

    public mutating func decodeDisplayCandidate() throws -> DisplayCandidate {
        let stableID = try readU64()
        let text = try readString(Int(CloudL2WireLimit.maxKeyboardCorrectionTextBytes))
        let sourceRaw = try readU32()
        guard let source = DisplaySource(rawValue: sourceRaw) else { throw CloudL2WireError.tag }
        let targetKind = try readU32()
        let target: DisplayTarget
        switch targetKind {
        case 0:
            target = .l1(baseIndex: try readU32())
        case 1:
            target = .correction(token: try readU64())
        default:
            throw CloudL2WireError.tag
        }
        return DisplayCandidate(stableID: stableID, text: text, source: source, target: target)
    }

    public mutating func decodeDisplayOrderV2() throws -> DisplayOrderV2 {
        let displayRev = try readU64()
        let geometryRev = try readU64()
        let firstPage = try readU32()
        let tailSlots = try readU32()
        let count = try readCount(Int(CloudL2WireLimit.maxDisplayItems), 24)
        var candidates: [DisplayCandidate] = []
        candidates.reserveCapacity(count)
        for _ in 0..<count {
            candidates.append(try decodeDisplayCandidate())
        }
        return DisplayOrderV2(
            displayRevision: displayRev, geometryRevision: geometryRev,
            firstPageCount: firstPage, tailSlots: tailSlots, candidates: candidates
        )
    }

    public mutating func decodeSelectionV2() throws -> SelectionRecordV2 {
        let displayRev = try readU64()
        let geometryRev = try readU64()
        let stableID = try readU64()
        return SelectionRecordV2(
            displayRevision: displayRev, geometryRevision: geometryRev, stableID: stableID
        )
    }
}

// MARK: - V2 Top-level Record Encode/Decode

public enum CloudL2V2Record {
    /// 编码 ConfigChangedV2 event payload（schema=2 + tag=21 + body）。
    public static func encodeConfigChanged(_ value: L2ConfigV2) throws -> Data {
        var w = CloudL2WireWriter()
        w.writeV2Prefix(tag: CloudL2WireTag.configChangedV2)
        try w.encodeConfigV2Validated(value)
        return w.data
    }

    public static func decodeConfigChanged(_ bytes: [UInt8]) throws -> L2ConfigV2 {
        var r = try readV2Prefix(bytes, expectedTag: CloudL2WireTag.configChangedV2)
        let value = try r.decodeConfigV2()
        try r.finish()
        return value
    }

    /// 编码 SelectionRecordV2 event payload（schema=2 + tag=24 + body）。
    public static func encodeSelectionRecord(_ value: SelectionRecordV2) -> Data {
        var w = CloudL2WireWriter()
        w.writeV2Prefix(tag: CloudL2WireTag.selectionRecordV2)
        w.encodeSelectionV2(value)
        return w.data
    }

    public static func decodeSelectionRecord(_ bytes: [UInt8]) throws -> SelectionRecordV2 {
        var r = try readV2Prefix(bytes, expectedTag: CloudL2WireTag.selectionRecordV2)
        let value = try r.decodeSelectionV2()
        try r.finish()
        return value
    }

    /// 校验 V2 prefix：schema=2 + tag 匹配；返回剩余 reader。
    public static func readV2Prefix(_ bytes: [UInt8], expectedTag: UInt32) throws -> CloudL2WireReader {
        var r = CloudL2WireReader(bytes: bytes)
        let schema = try r.readU32()
        guard schema == CloudL2WireLimit.v2Schema else { throw CloudL2WireError.tag }
        let tag = try r.readU32()
        guard tag == expectedTag else { throw CloudL2WireError.tag }
        return r
    }
}

/// Encode 阶段的预校验 guard：在写入前拒绝超长/非法字段。
public enum CloudL2WireGuard {
    /// 拒绝超过 limit 字节的 string（UTF-8 字节长度）。
    public static func assertString(_ value: String, limit: UInt32, field: String) throws {
        let bytes = value.utf8.count
        if bytes > Int(limit) {
            throw CloudL2WireError.overflow
        }
    }
}

// MARK: - Task 35：V1-inline sub-record 读写

/// V2 envelope 内的 V1 sub-record 字段与 `AIWireReader` 一一对应，但**不带**
/// schema=1 前缀；optional 标志位为 V1 风格 `u8(0/1)`，与 V2 的 `u32(0/1)` 区分。
extension CloudL2WireReader {
    public mutating func readV1Span() throws -> AIUtf16Span {
        let span = AIUtf16Span(location: try readU64(), length: try readU64())
        guard !span.location.addingReportingOverflow(span.length).overflow else { throw CloudL2WireError.field }
        return span
    }

    public mutating func readV1Candidate() throws -> AICandidate {
        let stableID = try readU64()
        let baseIndex = try readU32()
        let keySpan = try readU32()
        let kind = try readU32()
        let text = try readString(Int(CloudL2WireLimit.maxKeyboardCorrectionTextBytes))
        guard let candidateKind = AICandidateKind(rawValue: kind) else { throw CloudL2WireError.tag }
        guard stableID != 0, keySpan != 0, keySpan <= UInt32(UInt16.max) else { throw CloudL2WireError.field }
        return AICandidate(stable_id: stableID, base_index: baseIndex, key_span: keySpan,
                           kind: candidateKind, text: text)
    }

    public mutating func readV1Anchor() throws -> AIFullSpanAnchor {
        let candidate = try readV1Candidate()
        let phoneticLen = try readU32()
        let markedRange = try readV1Span()
        let expectedPreedit = try readString(Int(CloudL2WireLimit.maxKeyBytes))
        let expectedCommit = try readString(Int(CloudL2WireLimit.maxKeyBytes))
        return AIFullSpanAnchor(candidate: candidate, phonetic_len: phoneticLen,
                                marked_range: markedRange, expected_preedit: expectedPreedit,
                                expected_commit: expectedCommit)
    }

    public mutating func readV1Ids() throws -> [UInt64] {
        let count = try readCount(Int(CloudL2WireLimit.maxDisplayItems), 8)
        var ids: [UInt64] = []
        ids.reserveCapacity(count)
        for _ in 0..<count { ids.append(try readU64()) }
        return ids
    }

    public mutating func readV1Order() throws -> AICandidateOrder {
        let ids = try readV1Ids()
        let anchor = try readV1Optional { try $0.readV1Anchor() }
        return AICandidateOrder(ids: ids, anchor: anchor)
    }

    public mutating func readV1Snapshot() throws -> AIFullSnapshot {
        let phonetic = try readString(Int(CloudL2WireLimit.maxKeyBytes))
        let count = try readCount(Int(CloudL2WireLimit.maxDisplayItems), 24)
        var candidates: [AICandidate] = []
        candidates.reserveCapacity(count)
        for _ in 0..<count { candidates.append(try readV1Candidate()) }
        let anchor = try readV1Optional { try $0.readV1Anchor() }
        return AIFullSnapshot(phonetic: phonetic, candidates: candidates, anchor: anchor)
    }

    public mutating func readV1Context() throws -> AIContextRecord {
        let count = try readCount(64, 12)
        var remaining = 4_096
        var segments: [AIContextSegment] = []
        segments.reserveCapacity(count)
        for _ in 0..<count {
            let id = try readU64()
            let text = try readString(remaining)
            remaining -= text.utf8.count
            segments.append(AIContextSegment(segment_id: id, text: text))
        }
        return AIContextRecord(segments: segments)
    }

    public mutating func readV1Optional<T>(_ body: (inout CloudL2WireReader) throws -> T) throws -> T? {
        switch try readU8() {
        case 0: return nil
        case 1: return try body(&self)
        default: throw CloudL2WireError.tag
        }
    }
}
