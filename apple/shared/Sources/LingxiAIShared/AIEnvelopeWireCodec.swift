import Foundation

// Task 5 切片：L2 envelope wire reader + decoder（Rust
// `core/crates/ffi/src/ai_wire/l2_codec.rs` 1:1）。
//
// L2 wire 顶部 prefix = `[u32(L2_SCHEMA=4), u32(L2_REQUEST_KIND=27)]`；其后
// 是 `L2RequestEnvelope` body。本 reader 严格独立：
//   - 不复用 `AIWireReader`：该 reader 在 init 中先 `try u32() == 1` 拒绝任何
//     schema!=1 数据，强行复用会把 L2 误判为 schema 错。
//   - 不复用 `CloudL2WireReader`：V2 schema=2 + tag (e.g. 16/17/18/19) 编码，
//     且 V2 boolean=u32、optional=u32，与 L2 的 boolean=u8/optional=u8 不同。
//
// 字段顺序：reader 按 Rust 写入顺序严格流式读取；任一字段越界、不合法 UTF-8、
// 非 0 padding 或列表 / 字符串超 cap 立即整体拒绝，不部分解码。`finish()`
// 检测 trailing 字节，trailing 同样整体拒绝。
//
// 安全约束（与 Rust 端一致）：
//   - payload > AIL2WireLimit.ownedBytes (16 KiB) → `.capacity`
//   - header 第一个 u32 != 3 → `.schema`
//   - header 第二个 u32 != 27（dispatch/result 共用值） → `.tag`
//   - 字符串长度字段 > cap → `.capacity`；UTF-8 解码失败 → `.utf8`
//   - 4 字节对齐填充任一字节 != 0 → `.padding`
//   - 列表长度字段 > cap → `.capacity`；`count*minimum > remaining` → `.truncated`
//   - bool/optional 取到 0/1 以外值 → `.field`
//   - finish() 时还有剩余字节 → `.trailing`

// MARK: - 错误细节（与 AIL2WireError 对齐）

/// `AIL2WireReader.InitError` → `AIL2WireError` 映射：两者 case 集合对齐
///（capacity/schema/tag/truncated），让 `decodeL2Request` 在边界处统一抛
/// `AIL2WireError`，调用方只需 catch 单一类型。
extension AIL2WireReader.InitError {
    var asAIL2WireError: AIL2WireError {
        switch self {
        case .capacity: return .capacity
        case .schema: return .schema
        case .tag: return .tag
        case .truncated: return .truncated
        }
    }
}

// MARK: - Reader

/// L2 envelope wire reader（LE）。**仅供 L2 schema=4 envelopes 使用**。
///
/// 与 `AIWireReader`（schema=1）和 `CloudL2WireReader`（schema=2）严格不互通：
/// 构造即验证 prefix，构造失败抛 `.schema` / `.tag` / `.capacity`。
struct AIL2WireReader {
    /// reader 构造期错误（与运行期错误共用 `AIL2WireError` 表达）。
    enum InitError: Error, Equatable {
        case capacity   // payload > cap
        case schema     // 第一个 u32 != 3
        case tag        // 第二个 u32 != 27
        case truncated  // payload 不足 8 字节
    }
    private let bytes: [UInt8]
    private var position: Int

    /// 构造即消费 8 字节 header：`[u32(L2_SCHEMA=4), u32(L2_REQUEST_KIND=27)]`。
    /// payload > cap → `.capacity`；prefix 不符 → `.schema` / `.tag`。
    init(_ data: Data, cap: Int = AIL2WireLimit.ownedBytes, kind: UInt32 = AIL2WireTag.effectRequest) throws {
        guard data.count <= cap else { throw AIL2WireReader.InitError.capacity }
        self.bytes = Array(data)
        self.position = 0
        // schema 校验
        guard try u32() == AIL2WireTag.schema else { throw AIL2WireReader.InitError.schema }
        // tag 校验（effect / dispatch 均为 27；result 走独立解码器）
        guard try u32() == kind else { throw AIL2WireReader.InitError.tag }
    }

    // MARK: 基础原语

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        let (end, overflow) = position.addingReportingOverflow(count)
        guard !overflow else { throw AIL2WireError.overflow }
        guard end <= bytes.count else { throw AIL2WireError.truncated }
        defer { position = end }
        return bytes[position..<end]
    }

    mutating func u8() throws -> UInt8 {
        try take(1).first ?? { throw AIL2WireError.truncated }()
    }

    mutating func u32() throws -> UInt32 {
        try take(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    mutating func u64() throws -> UInt64 {
        try take(8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    /// `u8(0|1)`；其他值抛 `.field`。V2 的 u32 bool 在本 reader 不会到达。
    mutating func boolV1() throws -> Bool {
        switch try u8() {
        case 0: return false
        case 1: return true
        default: throw AIL2WireError.field
        }
    }

    /// `u8(0)` = None；`u8(1)` = Some(reader.readBody())；其他值抛 `.field`。
    /// 与 V2 的 u32 optional 严格区分。
    mutating func optionalV1<T>(_ read: (inout AIL2WireReader) throws -> T) throws -> T? {
        switch try u8() {
        case 0: return nil
        case 1: return try read(&self)
        case _: throw AIL2WireError.field
        }
    }

    /// 32 字节固定 digest；无长度前缀。
    mutating func digest() throws -> AIL2Digest {
        let slice = try take(AIL2WireLimit.digestBytes)
        return Array(slice)
    }

    /// 16 字节 `{ start:u64, end:u64 }`。
    mutating func byteSpan() throws -> AIL2ByteSpan {
        let start = try u64()
        let end = try u64()
        return AIL2ByteSpan(start: start, end: end)
    }

    /// `u32(len) + utf8 + 0-pad to 4`。`len > cap` → `.capacity`；
    /// padding != 0 → `.padding`；非合法 UTF-8 → `.utf8`。
    mutating func string(cap: Int) throws -> String {
        let length = Int(try u32())
        guard length <= cap else { throw AIL2WireError.capacity }
        let raw = try take(length)
        let padding = (AIL2WireLimit.alignment - length % AIL2WireLimit.alignment) % AIL2WireLimit.alignment
        guard try take(padding).allSatisfy({ $0 == 0 }) else { throw AIL2WireError.padding }
        guard let text = String(validating: raw, as: UTF8.self) else { throw AIL2WireError.utf8 }
        return text
    }

    /// `u32(len) + items + 0-pad to 4`。`len > cap` → `.capacity`；
    /// `len*minimum > remaining` → `.truncated`；padding != 0 → `.padding`。
    mutating func list<T>(cap: Int, minimum: Int, _ read: (inout AIL2WireReader) throws -> T) throws -> [T] {
        let count = Int(try u32())
        guard count <= cap else { throw AIL2WireError.capacity }
        // 预检剩余字节：与 Rust `count*minimum <= remaining` 等价。
        // 预检剩余字节：与 Rust `count*minimum <= remaining` 等价。
        // 使用安全减法（构造时已保证 bytes.count >= position）与乘法溢出检测。
        let remaining = bytes.count &- position
        let (needed, overflow) = count.multipliedReportingOverflow(by: minimum)
        if overflow || needed > remaining {
            throw AIL2WireError.truncated
        }
        var out: [T] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            out.append(try read(&self))
        }
        let padding = (AIL2WireLimit.alignment - count % AIL2WireLimit.alignment) % AIL2WireLimit.alignment
        guard try take(padding).allSatisfy({ $0 == 0 }) else { throw AIL2WireError.padding }
        return out
    }

    var hasRemaining: Bool { position < bytes.count }

    /// 拒绝尾随字节；L2 envelope body 严格等于 reader 消费长度。
    func finish() throws {
        guard position == bytes.count else { throw AIL2WireError.trailing }
    }
}

// MARK: - Codec

/// L2 envelope wire codec（与 `AIWireCodec` 并列的独立解码器）。
public enum AIL2WireCodec {
    /// Decode an owned schema-4 L2 wake, rejecting malformed headers and trailing bytes.
    public static func decodeL2Wake(_ data: Data) throws -> AIL2Wake {
        var r: AIL2WireReader
        do {
            r = try AIL2WireReader(data, kind: AIL2WireTag.effectWake)
        } catch let e as AIL2WireReader.InitError {
            throw e.asAIL2WireError
        }
        let wake = AIL2Wake(generation: try r.u64(), deadlineMs: try r.u64())
        try r.finish()
        return wake
    }

    /// 解码单条 `LxAiEffect{kind=27, payload}` 或 `LxAiEvent{kind=27, payload}`
    /// 携带的 `L2RequestEnvelope` body。
    ///
    /// - Parameter payload: 8 字节 header（`[u32(3), u32(27)]`） + body 字节。
    /// - Throws: `AIL2WireError`（任何字段越界 / 错值 / trailing 字节）。
    /// - Returns: 完整 `AIL2Request`（含 stamp + provider request）。
    public static func decodeL2Request(_ payload: Data) throws -> AIL2Request {
        var r: AIL2WireReader
        do {
            r = try AIL2WireReader(payload)
        } catch let e as AIL2WireReader.InitError {
            throw e.asAIL2WireError
        }
        let envelope: AIL2Request
        do {
            envelope = AIL2Request(
                request_id: try r.u64(),
                generation: try r.u64(),
                deadline_ms: try r.u64(),
                privacy: try AIL2Privacy(wireValue: try r.u32()),
                stamp: try r.stamp(),
                payload: try r.providerRequest()
            )
            guard envelope.privacy != .cloud
                    || envelope.payload.l1_preview.count <= AIL2WireLimit.l1CloudPreviewMaxItems else {
                throw AIL2WireError.capacity
            }
            try r.finish()
        } catch let e as AIL2WireReader.InitError {
            throw e.asAIL2WireError
        }
        return envelope
    }

    /// L2 dispatch envelope（host → runtime）。仅消费 stamp + payload
    /// 前缀；`identity` 与 `now_ms` 来自 `LxAiEvent` 顶层，不在 payload 里。
    ///
    /// `L2DispatchEnvelope = privacy:u32 + stamp + payload`。
    /// **本 slice 不实现**：dispatch event 由 host 通过 `lx_host_ai_process` 直
    /// 走 Rust 侧 `process_l2_dispatch`（exports.rs:99），不在 Swift 边界消费。
    /// 保留入口以供未来 caller（如 Swift 单元测试 Rust encoder 时）使用。
    public static func decodeL2Dispatch(_ payload: Data) throws -> (privacy: AIL2Privacy,
                                                                      stamp: AIL2RequestStamp,
                                                                      payload: AIL2ProviderRequest) {
        var r: AIL2WireReader
        do {
            r = try AIL2WireReader(payload)
        } catch let e as AIL2WireReader.InitError {
            throw e.asAIL2WireError
        }
        let privacy: AIL2Privacy
        let stamp: AIL2RequestStamp
        let provider: AIL2ProviderRequest
        do {
            privacy = try AIL2Privacy(wireValue: try r.u32())
            stamp = try r.stamp()
            provider = try r.providerRequest()
            guard privacy != .cloud
                    || provider.l1_preview.count <= AIL2WireLimit.l1CloudPreviewMaxItems else {
                throw AIL2WireError.capacity
            }
            try r.finish()
        } catch let e as AIL2WireReader.InitError {
            throw e.asAIL2WireError
        }
        return (privacy, stamp, provider)
    }
}

// MARK: - 记录读取扩展

extension AIL2WireReader {
    /// L2RequestStamp：20 字段严格按 wire 顺序读取。
    mutating func stamp() throws -> AIL2RequestStamp {
        // 1-4: u32 + 3×u64
        let schema_version = try u32()
        let request_id = try u64()
        let session_id = try u64()
        let activation_id = try u64()
        // 5-8: 4×u64
        let generation = try u64()
        let config_revision = try u64()
        let privacy_revision = try u64()
        let composition_revision = try u64()
        // 9-10: 2×digest (32B each)
        let raw_key_digest = try digest()
        let normalized_key_digest = try digest()
        // 11: ByteSpan (16B)
        let remaining_key_span = try byteSpan()
        // 12: digest
        let selected_prefix_digest = try digest()
        // 13-14: u64 + digest
        let l1_revision = try u64()
        let l1_candidate_digest = try digest()
        // 15-16: 2×u64
        let engine_instance = try u64()
        let dictionary_epoch = try u64()
        // 17: scheme (String ≤ 16B)
        let scheme = try string(cap: AIL2WireLimit.schemeBytes)
        // 18: association_mode
        let association_mode = try AIL2AssociationMode(wireValue: try u32())
        // 19-20: u64 + digest
        let context_revision = try u64()
        let context_digest = try digest()
        return AIL2RequestStamp(
            schema_version: schema_version,
            request_id: request_id,
            session_id: session_id,
            activation_id: activation_id,
            generation: generation,
            config_revision: config_revision,
            privacy_revision: privacy_revision,
            composition_revision: composition_revision,
            raw_key_digest: raw_key_digest,
            normalized_key_digest: normalized_key_digest,
            remaining_key_span: remaining_key_span,
            selected_prefix_digest: selected_prefix_digest,
            l1_revision: l1_revision,
            l1_candidate_digest: l1_candidate_digest,
            engine_instance: engine_instance,
            dictionary_epoch: dictionary_epoch,
            scheme: scheme,
            association_mode: association_mode,
            context_revision: context_revision,
            context_digest: context_digest
        )
    }

    /// L2ProviderRequest：8 字段严格按 wire 顺序读取。
    mutating func providerRequest() throws -> AIL2ProviderRequest {
        let schema_version = try u32()
        let scheme = try string(cap: AIL2WireLimit.schemeBytes)
        let normalized_pinyin = try string(cap: AIL2WireLimit.textBytes)
        let selected_prefix = try string(cap: AIL2WireLimit.contextBytes)
        let remaining_key_digest = try digest()
        let association_mode = try AIL2AssociationMode(wireValue: try u32())
        // 7: Option<ContextRecord> = u8(0|1) + (if 1: segments)
        let context = try optionalV1 { (r) -> AIL2ContextRecord in
            try r.contextRecord()
        }
        // 8: l1_preview: Vec<BoundedLocalCandidate> ≤ 12 structurally.
        let l1_preview = try list(
            cap: AIL2WireLimit.l1PreviewMaxItems,
            minimum: 56
        ) { (r) -> AIL2BoundedLocalCandidate in
            try r.boundedLocalCandidate()
        }
        let timing_eligible = hasRemaining ? try boolV1() : false
        return AIL2ProviderRequest(
            schema_version: schema_version,
            scheme: scheme,
            normalized_pinyin: normalized_pinyin,
            selected_prefix: selected_prefix,
            remaining_key_digest: remaining_key_digest,
            association_mode: association_mode,
            context: context,
            l1_preview: l1_preview,
            timing_eligible: timing_eligible
        )
    }

    /// ContextRecord：u32(len) + segments + 0-pad to 4。
    mutating func contextRecord() throws -> AIL2ContextRecord {
        // 每段最少 8 字节（segment_id）+ 至少 0 字节文本，加上 string 头 4 字节
        // 与尾部 padding 0 字节，Rust 端 minimum 设为 12（与 V1 context 一致）。
        let segments = try list(cap: AIL2WireLimit.contextSegments, minimum: 12) { (r) -> AIL2ContextSegment in
            let id = try r.u64()
            let text = try r.string(cap: AIL2WireLimit.contextSegmentBytes)
            return AIL2ContextSegment(segment_id: id, text: text)
        }
        return AIL2ContextRecord(segments: segments)
    }

    /// BoundedLocalCandidate：text + normalized_syllables + key_span + source_digest。
    mutating func boundedLocalCandidate() throws -> AIL2BoundedLocalCandidate {
        let text = try string(cap: AIL2WireLimit.textBytes)
        let normalized_syllables = try list(
            cap: AIL2WireLimit.textScalars,
            minimum: 4
        ) { (r) -> String in
            try r.string(cap: AIL2WireLimit.syllableBytes)
        }
        let key_span = try byteSpan()
        let source_digest = try digest()
        return AIL2BoundedLocalCandidate(
            text: text,
            normalized_syllables: normalized_syllables,
            key_span: key_span,
            source_digest: source_digest
        )
    }
}
