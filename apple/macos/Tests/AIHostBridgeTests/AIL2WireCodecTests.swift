import XCTest
@testable import AIHostBridge
import HostSupport

/// Task 5 切片：L2 envelope wire codec 单元测试。
///
/// 覆盖：
///   1. 手写 happy path envelope（8 字节 header + 最小 body）成功解码；
///   2. schema=1 整体拒绝（不能误把 V1 当 L2）；
///   3. schema=3 但 tag != 27 拒绝（不能误把 V2 当 L2）；
///   4. payload > 16 KiB 容量拒绝；
///   5. 字符串 padding 非 0 拒绝；
///   6. UTF-8 不合法字符串拒绝；
///   7. privacy 取 0/1 以外值拒绝；
///   8. optional u8 取 0/1 以外值拒绝；
///   9. 字符串长度超过 cap 拒绝；
///  10. trailing 字节拒绝；
///  11. truncated body 拒绝；
///  12. 集成：kind=27 走 L2 路径，合法 envelope 解码为 `.l2Request`；
///  13. 负向：V1 路径不会误吞 schema=3 数据（V1 reader 抛 `AIWireError.schema`）。
final class AIL2WireCodecTests: XCTestCase {

    // MARK: - 辅助

    private static let identity = AIIdentity.zero
    private static let transportIdentity = identity.transport

    private static func le32(_ value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
    private static func le64(_ value: UInt64) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }

    /// 写入一个 u32(len) + utf8 + 0-pad to 4 的字符串。
    private static func writeString(_ s: String) -> [UInt8] {
        let utf8 = Array(s.utf8)
        let pad = (4 - utf8.count % 4) % 4
        return le32(UInt32(utf8.count)) + utf8 + Array(repeating: 0, count: pad)
    }

    private static func previewCandidate(digestByte: UInt8) -> Data {
        Data(writeString("你") + le32(1) + writeString("ni") + [0, 0, 0] + le64(0) + le64(2)
             + Array(repeating: digestByte, count: 32))
    }

    /// 手写一个最小 L2 envelope body：request_id=1, generation=1, deadline=1000,
    /// privacy=local, stamp=合法 20 字段（用全零 digest 与最小合法字符串）,
    /// provider request=无 context + 空 l1_preview。
    ///
    /// 返回**完整 payload**（含 8 字节 header），可直接喂给 `AIL2WireCodec.decodeL2Request`。
    ///
    /// 字段偏移表（用于 negative test mutation）：
    ///   [0..8)    wire header [u32(3), u32(27)]
    ///   [8..16)   request_id (u64)
    ///   [16..24)  generation (u64)
    ///   [24..32)  deadline_ms (u64)
    ///   [32..36)  privacy (u32)
    ///   [36..320) stamp (284 bytes: 4 + 3*8 + 4*8 + 2*32 + 16 + 32 + 8 + 32 + 2*8 + 12 + 4 + 8 + 32)
    ///     [36..40)  stamp field 1  schema_version (u32)
    ///     [40..64)  stamp fields 2-4 (3×u64)
    ///     [64..96)  stamp fields 5-8 (4×u64)
    ///     [96..128) stamp field 9  raw_key_digest
    ///     [128..160) stamp field 10 normalized_key_digest
    ///     [160..176) stamp field 11 remaining_key_span (16B)
    ///     [176..208) stamp field 12 selected_prefix_digest
    ///     [208..216) stamp field 13 l1_revision (u64)
    ///     [216..248) stamp field 14 l1_candidate_digest
    ///     [248..256) stamp field 15 engine_instance (u64)
    ///     [256..264) stamp field 16 dictionary_epoch (u64)
    ///     [264..276) stamp field 17 scheme "quanpin" (u32(7) + 7 + 1 pad)
    ///     [275]      scheme padding byte
    ///     [276..280) stamp field 18 association_mode (u32)
    ///     [280..288) stamp field 19 context_revision (u64)
    ///     [288..320) stamp field 20 context_digest
    ///   [320..320+68) provider request fields 1-6 (no context)
    ///     [320..324) field 1 schema_version (u32)
    ///     [324..336) field 2 scheme "quanpin" (12B)
    ///     [336..344) field 3 normalized_pinyin "nǐ" (8B: u32(3)+3+1pad)
    ///     [344..348) field 4 selected_prefix u32(len)
    ///     [348..350) "ni" 字节 (n at 348, i at 349)
    ///     [350..352) selected_prefix padding (2B)
    ///     [352..384) field 5 remaining_key_digest
    ///     [384..388) field 6 association_mode (u32)
    ///     [388]       field 7 context optional (u8)
    ///   [389..393) field 8 l1_preview u32(len)
    private static func buildMinimalL2Envelope(
        request_id: UInt64 = 1,
        generation: UInt64 = 1,
        deadline_ms: UInt64 = 1000,
        privacy: AIL2Privacy = .local,
        stampScheme: String = "quanpin",
        stampAssociation: AIL2AssociationMode = .disabledWithoutContext,
        providerScheme: String = "quanpin",
        association: AIL2AssociationMode = .disabledWithoutContext,
        l1Preview: [Data] = [],
        includeContext: Bool = false
    ) -> Data {
        var bytes: [UInt8] = []
        // header
        bytes.append(contentsOf: le32(AIL2WireTag.schema))
        bytes.append(contentsOf: le32(AIL2WireTag.effectRequest))
        // body
        bytes.append(contentsOf: le64(request_id))
        bytes.append(contentsOf: le64(generation))
        bytes.append(contentsOf: le64(deadline_ms))
        bytes.append(contentsOf: le32(privacy == .local ? 0 : 1))
        // ----- stamp (20 fields) -----
        bytes.append(contentsOf: le32(1))             // 1. schema_version
        bytes.append(contentsOf: le64(1))             // 2. request_id
        bytes.append(contentsOf: le64(1))             // 3. session_id
        bytes.append(contentsOf: le64(1))             // 4. activation_id
        bytes.append(contentsOf: le64(1))             // 5. generation
        bytes.append(contentsOf: le64(1))             // 6. config_revision
        bytes.append(contentsOf: le64(1))             // 7. privacy_revision
        bytes.append(contentsOf: le64(1))             // 8. composition_revision
        bytes.append(contentsOf: Array(repeating: 0xAA, count: 32)) // 9. raw_key_digest
        bytes.append(contentsOf: Array(repeating: 0xBB, count: 32)) // 10. normalized_key_digest
        bytes.append(contentsOf: le64(0))             // 11. remaining_key_span.start
        bytes.append(contentsOf: le64(0))             //     remaining_key_span.end
        bytes.append(contentsOf: Array(repeating: 0xCC, count: 32)) // 12. selected_prefix_digest
        bytes.append(contentsOf: le64(1))             // 13. l1_revision
        bytes.append(contentsOf: Array(repeating: 0xDD, count: 32)) // 14. l1_candidate_digest
        bytes.append(contentsOf: le64(1))             // 15. engine_instance
        bytes.append(contentsOf: le64(1))             // 16. dictionary_epoch
        bytes.append(contentsOf: writeString(stampScheme)) // 17. scheme
        bytes.append(contentsOf: le32(stampAssociation == .disabledWithoutContext ? 0 : 1)) // 18
        bytes.append(contentsOf: le64(1))             // 19. context_revision
        bytes.append(contentsOf: Array(repeating: 0xEE, count: 32)) // 20. context_digest
        // ----- provider request (8 fields) -----
        bytes.append(contentsOf: le32(1))                       // 1. schema_version
        bytes.append(contentsOf: writeString(providerScheme))  // 2. scheme
        bytes.append(contentsOf: writeString("nǐ"))            // 3. normalized_pinyin
        bytes.append(contentsOf: writeString("ni"))            // 4. selected_prefix
        bytes.append(contentsOf: Array(repeating: 0x11, count: 32)) // 5. remaining_key_digest
        bytes.append(contentsOf: le32(association == .disabledWithoutContext ? 0 : 1)) // 6
        // 7. optional ContextRecord
        bytes.append(includeContext ? 1 : 0)
        if includeContext {
            // 1 段，最小字节
            bytes.append(contentsOf: le32(1))            // u32 segment count
            bytes.append(contentsOf: le64(42))           // segment_id
            bytes.append(contentsOf: writeString("ctx")) // text
            // list padding: count=1 → (4 - 1%4) % 4 = 3 字节 0
            bytes.append(contentsOf: [0, 0, 0])
        }
        // 8. l1_preview list
        bytes.append(contentsOf: le32(UInt32(l1Preview.count)))
        for item in l1Preview {
            bytes.append(contentsOf: item)
        }
        // list padding: count=N → (4 - N%4) % 4 字节 0
        let pad = (4 - l1Preview.count % 4) % 4
        bytes.append(contentsOf: Array(repeating: 0, count: pad))
        return Data(bytes)
    }

    private static func effect(payload: Data) -> AITransportEffect {
        AITransportEffect(
            kind: AIL2WireTag.effectRequest,
            identity: transportIdentity,
            arg0: 0,
            arg1: 0,
            payload: payload
        )
    }

    // MARK: - Happy path

    func testDecodeMinimalEnvelopeSucceeds() throws {
        let payload = Self.buildMinimalL2Envelope()
        let req = try AIL2WireCodec.decodeL2Request(payload)
        XCTAssertEqual(req.request_id, 1)
        XCTAssertEqual(req.generation, 1)
        XCTAssertEqual(req.deadline_ms, 1000)
        XCTAssertEqual(req.privacy, .local)
        XCTAssertEqual(req.stamp.scheme, "quanpin")
        XCTAssertEqual(req.payload.normalized_pinyin, "nǐ")
        XCTAssertEqual(req.payload.selected_prefix, "ni")
        XCTAssertEqual(req.payload.association_mode, .disabledWithoutContext)
        XCTAssertNil(req.payload.context)
        XCTAssertEqual(req.payload.l1_preview.count, 0)
    }

    func testDecodeEnvelopeWithContextSucceeds() throws {
        let payload = Self.buildMinimalL2Envelope(includeContext: true)
        let req = try AIL2WireCodec.decodeL2Request(payload)
        XCTAssertNotNil(req.payload.context)
        XCTAssertEqual(req.payload.context?.segments.count, 1)
        XCTAssertEqual(req.payload.context?.segments.first?.segment_id, 42)
        XCTAssertEqual(req.payload.context?.segments.first?.text, "ctx")
    }

    func testDecodeEnvelopeCloudPrivacySucceeds() throws {
        let payload = Self.buildMinimalL2Envelope(privacy: .cloud)
        let req = try AIL2WireCodec.decodeL2Request(payload)
        XCTAssertEqual(req.privacy, .cloud)
    }

    func testLocalPreviewAcceptsTwelveAndCloudRejectsMoreThanOneRow() throws {
        let twelve = (0..<12).map { Self.previewCandidate(digestByte: UInt8($0 + 1)) }
        XCTAssertNoThrow(try AIL2WireCodec.decodeL2Request(
            Self.buildMinimalL2Envelope(privacy: .local, l1Preview: twelve)))
        let row = AIL2WireLimit.l1CloudPreviewMaxItems
        XCTAssertNoThrow(try AIL2WireCodec.decodeL2Request(
            Self.buildMinimalL2Envelope(privacy: .cloud, l1Preview: Array(twelve.prefix(row)))))
        let cloud = Self.buildMinimalL2Envelope(privacy: .cloud, l1Preview: Array(twelve.prefix(row + 1)))
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(cloud)) { error in
            XCTAssertEqual(error as? AIL2WireError, .capacity)
        }
        // Dispatch omits the request id, generation and deadline (24 bytes).
        let cloudDispatch = cloud.prefix(8) + cloud.dropFirst(32)
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Dispatch(cloudDispatch)) { error in
            XCTAssertEqual(error as? AIL2WireError, .capacity)
        }
        let local = Self.buildMinimalL2Envelope(privacy: .local, l1Preview: twelve)
        let localDispatch = local.prefix(8) + local.dropFirst(32)
        XCTAssertEqual(try AIL2WireCodec.decodeL2Dispatch(localDispatch).payload.l1_preview.count, 12)
    }

    // MARK: - Reject paths

    func testRejectsSchema1Header() throws {
        var bytes: [UInt8] = []
        bytes.append(contentsOf: Self.le32(1)) // wrong schema
        bytes.append(contentsOf: Self.le32(AIL2WireTag.effectRequest))
        bytes.append(contentsOf: Array(repeating: 0, count: 200))
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(Data(bytes))) { error in
            XCTAssertEqual(error as? AIL2WireError, .schema)
        }
    }

    func testRejectsWrongTag() throws {
        var bytes: [UInt8] = []
        bytes.append(contentsOf: Self.le32(AIL2WireTag.schema))
        bytes.append(contentsOf: Self.le32(16)) // V2 rankRequestV2 tag
        bytes.append(contentsOf: Array(repeating: 0, count: 200))
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(Data(bytes))) { error in
            XCTAssertEqual(error as? AIL2WireError, .tag)
        }
    }

    func testRejectsOversizePayload() throws {
        // payload 16 KiB + 1 byte → .capacity
        let oversized = Data([UInt8](repeating: 0, count: AIL2WireLimit.ownedBytes + 1))
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(oversized)) { error in
            XCTAssertEqual(error as? AIL2WireError, .capacity)
        }
    }

    func testRejectsInvalidPrivacy() throws {
        // privacy u32 at offset 32 (8 wire header + 24 env u64×3)
        var payload = Self.buildMinimalL2Envelope()
        payload.replaceSubrange(32..<36, with: Self.le32(7))
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(payload)) { error in
            XCTAssertEqual(error as? AIL2WireError, .tag)
        }
    }

    func testRejectsInvalidOptionalByte() throws {
        // context optional u8 at offset 388 (320 stamp-end + 68 provider fields 1-6)
        var payload = Self.buildMinimalL2Envelope(includeContext: true)
        payload.replaceSubrange(388..<389, with: [0x05])
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(payload)) { error in
            XCTAssertEqual(error as? AIL2WireError, .field)
        }
    }

    func testRejectsTrailingBytes() throws {
        var bytes = Self.buildMinimalL2Envelope()
        bytes.append(contentsOf: [0x00, 0x00, 0x00, 0x00])  // 1 个未消费 u32
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(bytes)) { error in
            XCTAssertEqual(error as? AIL2WireError, .trailing)
        }
    }

    func testRejectsStringPaddingNotZero() throws {
        // scheme (stamp field 17) "quanpin" 末尾的 1 字节 padding 在 offset 275
        var payload = Self.buildMinimalL2Envelope()
        payload.replaceSubrange(275..<276, with: [0x99])
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(payload)) { error in
            XCTAssertEqual(error as? AIL2WireError, .padding)
        }
    }

    func testRejectsNonUTF8String() throws {
        // selected_prefix "ni" 的 'i' 字节在 offset 349
        var payload = Self.buildMinimalL2Envelope()
        payload.replaceSubrange(349..<350, with: [0xFF])
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(payload)) { error in
            XCTAssertEqual(error as? AIL2WireError, .utf8)
        }
    }

    func testRejectsOversizeString() throws {
        // selected_prefix u32(len) at offset 344。改为 5000（> AIL2WireLimit.contextBytes=4096）。
        var payload = Self.buildMinimalL2Envelope()
        payload.replaceSubrange(344..<348, with: Self.le32(5000))
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(payload)) { error in
            XCTAssertEqual(error as? AIL2WireError, .capacity)
        }
    }

    func testRejectsTruncatedBody() throws {
        // 只有 header + 半个 stamp
        var bytes: [UInt8] = []
        bytes.append(contentsOf: Self.le32(AIL2WireTag.schema))
        bytes.append(contentsOf: Self.le32(AIL2WireTag.effectRequest))
        bytes.append(contentsOf: Self.le64(1))
        bytes.append(contentsOf: [0x00, 0x00])  // truncated generation
        XCTAssertThrowsError(try AIL2WireCodec.decodeL2Request(Data(bytes))) { error in
            XCTAssertEqual(error as? AIL2WireError, .truncated)
        }
    }

    // MARK: - 集成：V1 / V2 decoder 不会误吞 schema=3 数据

    func testAIWireCodecRoutesKind27ToL2Path() throws {
        // 把合法 L2 envelope 喂给 `AIWireCodec.decode` (kind=27)；
        // 必须路由到 `AIL2WireCodec.decodeL2Request` 并成功返回 `.l2Request`。
        let payload = Self.buildMinimalL2Envelope()
        let effect = Self.effect(payload: payload)
        let decoded = try AIWireCodec.decode(effect)
        guard case let .l2Request(_, _, _, envelope) = decoded else {
            XCTFail("expected .l2Request case, got \(decoded)")
            return
        }
        XCTAssertEqual(envelope.privacy, .local)
        XCTAssertEqual(envelope.payload.selected_prefix, "ni")
    }

    func testAIWireCodecDoesNotMisdecodeL2AsV1() throws {
        // 负向集成：把 L2 schema=3 字节喂给 `AIWireCodec.decode` 但把 effect.kind
        // 改成 V1 kind=1（RankWake）。V1 reader 读前 4 字节当作 schema=1 期望，
        // 遇到 3 抛 `AIWireError.schema`（V1 错误），**不会**被 L2 路径劫持
        // （因为 kind != 27）。这能确保 L2 路由只对 kind=27 生效。
        let payload = Self.buildMinimalL2Envelope()
        let effect = AITransportEffect(
            kind: 1,  // V1 RankWake
            identity: Self.transportIdentity,
            arg0: 0,
            arg1: 0,
            payload: payload
        )
        do {
            _ = try AIWireCodec.decode(effect)
            XCTFail("V1 reader should not have decoded schema=3 data")
        } catch let e as AIWireError {
            XCTAssertEqual(e, .schema)
        } catch {
            XCTFail("expected AIWireError, got \(type(of: error))")
        }
    }
}
