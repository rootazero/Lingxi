import XCTest

@testable import RustHostBridge

/// L2 promotion 冻结 wire 的纯解码测试。
///
/// golden 字节由本文件按 Rust 写入器的布局**独立构造**（不经过被测解码器），
/// 参照 `core/crates/ffi/src/ai_wire/l2_promotion_wire.rs` 的
/// `readiness_round_trips_and_rejects_trailing_bytes` 与
/// `snapshot_round_trips_slots_and_stamp_header` 两组 fixture：
/// `[u32 schema=3][u32 kind]` 头、readiness 固定 64 字节、snapshot 前缀 116 字节、
/// 每槽 24 字节、槽位数组按 `(4 - count % 4) % 4` 补零 pad。
final class L2PromotionWireTests: XCTestCase {
    // MARK: - 字节构造辅助（不经被测解码器）

    private func u32le(_ value: UInt32) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) }
    }

    private func u64le(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) }
    }

    private struct ReadinessFixture {
        var schema: UInt32 = 3
        var kind: UInt32 = 29
        var flags: UInt32 = 2
        var rejection: UInt32 = 17
        var dimension: UInt32 = 3
        var reserved: UInt32 = 0
        var frameGeneration: UInt64 = 7
        var displayRevision: UInt64 = 11
        var stableID: UInt64 = 13
        var targetKind: UInt32 = 2
        var targetFlags: UInt32 = 0
        var targetReference: UInt64 = 21
        /// 额外的尾部字节（用于 trailing 校验）。
        var extra: [UInt8] = []
    }

    private func readinessBytes(_ fixture: ReadinessFixture = ReadinessFixture()) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes += u32le(fixture.schema)
        bytes += u32le(fixture.kind)
        bytes += u32le(fixture.flags)
        bytes += u32le(fixture.rejection)
        bytes += u32le(fixture.dimension)
        bytes += u32le(fixture.reserved)
        bytes += u64le(fixture.frameGeneration)
        bytes += u64le(fixture.displayRevision)
        bytes += u64le(fixture.stableID)
        bytes += u32le(fixture.targetKind)
        bytes += u32le(fixture.targetFlags)
        bytes += u64le(fixture.targetReference)
        return bytes + fixture.extra
    }

    private typealias SlotTuple = (id: UInt64, kind: UInt32, flags: UInt32, reference: UInt64)

    private struct SnapshotFixture {
        var schema: UInt32 = 3
        var kind: UInt32 = 30
        var frameGeneration: UInt64 = 6
        var displayRevision: UInt64 = 21
        var promotedStableID: UInt64 = 31
        var stamp: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, [UInt8]) = (
            6, 9, 10, 13, 0, 5, Array(repeating: 4, count: 32)
        )
        var slots: [SlotTuple] = [(31, 1, 1, 2), (32, 2, 0, 41)]
        /// 覆盖 count 字段（用于 capacity / 长度不匹配测试）。
        var declaredCount: UInt32?
        /// 覆盖 pad 字节内容（用于“pad 必须为零”测试）。
        var paddingByte: UInt8 = 0
        var extra: [UInt8] = []
    }

    private func snapshotBytes(_ fixture: SnapshotFixture = SnapshotFixture()) -> [UInt8] {
        let padding = (4 - fixture.slots.count % 4) % 4
        var bytes: [UInt8] = []
        bytes += u32le(fixture.schema)
        bytes += u32le(fixture.kind)
        bytes += u64le(fixture.frameGeneration)
        bytes += u64le(fixture.displayRevision)
        bytes += u64le(fixture.promotedStableID)
        bytes += u64le(fixture.stamp.0)
        bytes += u64le(fixture.stamp.1)
        bytes += u64le(fixture.stamp.2)
        bytes += u64le(fixture.stamp.3)
        bytes += u64le(fixture.stamp.4)
        bytes += u64le(fixture.stamp.5)
        bytes += fixture.stamp.6
        bytes += u32le(fixture.declaredCount ?? UInt32(fixture.slots.count))
        for slot in fixture.slots {
            bytes += u64le(slot.id)
            bytes += u32le(slot.kind)
            bytes += u32le(slot.flags)
            bytes += u64le(slot.reference)
        }
        bytes += Array(repeating: fixture.paddingByte, count: padding)
        return bytes + fixture.extra
    }

    // MARK: - readiness golden

    func testReadinessGoldenLayoutIsExactlyRustWriterBytes() throws {
        // 与 Rust `readiness()` fixture 逐字节一致：flags=PENDING, rejection=17,
        // dimension=3, generation=7, display_revision=11, stable_id=13, L2Token(21)。
        let golden: [UInt8] = [
            0x03, 0x00, 0x00, 0x00, // schema
            0x1D, 0x00, 0x00, 0x00, // kind 29
            0x02, 0x00, 0x00, 0x00, // flags = pending
            0x11, 0x00, 0x00, 0x00, // rejection = 17
            0x03, 0x00, 0x00, 0x00, // dimension = 3
            0x00, 0x00, 0x00, 0x00, // reserved
            0x07, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // frame_generation 7
            0x0B, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // display_revision 11
            0x0D, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // stable_id 13
            0x02, 0x00, 0x00, 0x00, // target_kind = L2Token
            0x00, 0x00, 0x00, 0x00, // target_flags（保留）
            0x15, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 // target_ref 21
        ]
        XCTAssertEqual(golden.count, L2PromotionWire.readinessBytes)
        XCTAssertEqual(readinessBytes(), golden, "本地构造的 bytes 必须与 Rust 写入器一致")

        let readiness = try L2PromotionWire.decodeReadiness(golden, expectedGeneration: 7)
        XCTAssertEqual(readiness.flags, .pending)
        XCTAssertEqual(readiness.rejection, 17)
        XCTAssertEqual(readiness.dimension, 3)
        XCTAssertEqual(readiness.frameGeneration, 7)
        XCTAssertEqual(readiness.displayRevision, 11)
        XCTAssertEqual(readiness.stableID, 13)
        XCTAssertEqual(readiness.target, .l2Token(id: 21))
        XCTAssertTrue(readiness.isPending)
        XCTAssertFalse(readiness.isInstalled)
        // 带拒绝码的 pending 一律不可应用（risk 未测量 / calibration 缺失）。
        XCTAssertFalse(readiness.canApply)
    }

    func testReadinessWithoutTargetDecodesNilTarget() throws {
        var fixture = ReadinessFixture()
        fixture.flags = 4 // installed
        fixture.rejection = 0
        fixture.dimension = 0
        fixture.targetKind = 0
        fixture.targetReference = 0
        let readiness = try L2PromotionWire.decodeReadiness(readinessBytes(fixture))
        XCTAssertNil(readiness.target)
        XCTAssertTrue(readiness.isInstalled)
        XCTAssertFalse(readiness.canApply)
    }

    func testCleanPendingReadinessCanApply() throws {
        var fixture = ReadinessFixture()
        fixture.flags = 3 // gate configured + pending
        fixture.rejection = 0
        fixture.dimension = 0
        let readiness = try L2PromotionWire.decodeReadiness(readinessBytes(fixture))
        XCTAssertTrue(readiness.canApply)
        XCTAssertEqual(readiness.flags, [.gateConfigured, .pending])
    }

    func testReadinessRejectsTrailingAndTruncated() {
        let bytes = readinessBytes()
        XCTAssertThrowsError(
            try L2PromotionWire.decodeReadiness(bytes + [0])
        ) { XCTAssertEqual($0 as? L2PromotionWireError, .trailing) }
        XCTAssertThrowsError(
            try L2PromotionWire.decodeReadiness(Array(bytes.dropLast()))
        ) { XCTAssertEqual($0 as? L2PromotionWireError, .truncated) }
        XCTAssertThrowsError(
            try L2PromotionWire.decodeReadiness([])
        ) { XCTAssertEqual($0 as? L2PromotionWireError, .truncated) }
    }

    func testReadinessRejectsWrongSchemaAndKind() {
        var schema = ReadinessFixture()
        schema.schema = 2
        XCTAssertThrowsError(try L2PromotionWire.decodeReadiness(readinessBytes(schema))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .schema)
        }
        var kind = ReadinessFixture()
        kind.kind = L2PromotionWire.snapshotKind // 30
        XCTAssertThrowsError(try L2PromotionWire.decodeReadiness(readinessBytes(kind))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .kind)
        }
    }

    func testReadinessRejectsReservedBitsAndFields() {
        var flags = ReadinessFixture()
        flags.flags = 8 // 未定义位
        XCTAssertThrowsError(try L2PromotionWire.decodeReadiness(readinessBytes(flags))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .reserved)
        }
        var reserved = ReadinessFixture()
        reserved.reserved = 1
        XCTAssertThrowsError(try L2PromotionWire.decodeReadiness(readinessBytes(reserved))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .reserved)
        }
        var targetFlags = ReadinessFixture()
        targetFlags.targetFlags = 1
        XCTAssertThrowsError(try L2PromotionWire.decodeReadiness(readinessBytes(targetFlags))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .reserved)
        }
    }

    func testReadinessRejectsGenerationMismatch() {
        XCTAssertThrowsError(
            try L2PromotionWire.decodeReadiness(readinessBytes(), expectedGeneration: 8)
        ) { XCTAssertEqual($0 as? L2PromotionWireError, .generationMismatch) }
    }

    func testReadinessRejectsZeroAndInvalidTargets() {
        // L2 token id 0 = 非法引用。
        var zeroToken = ReadinessFixture()
        zeroToken.targetReference = 0
        XCTAssertThrowsError(try L2PromotionWire.decodeReadiness(readinessBytes(zeroToken))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .invalidReference)
        }
        // stable id 0 保留 = 无 id，带目标时非法。
        var zeroID = ReadinessFixture()
        zeroID.stableID = 0
        XCTAssertThrowsError(try L2PromotionWire.decodeReadiness(readinessBytes(zeroID))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .zeroID)
        }
        // 未知 target kind（3）。
        var badKind = ReadinessFixture()
        badKind.targetKind = 3
        XCTAssertThrowsError(try L2PromotionWire.decodeReadiness(readinessBytes(badKind))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .invalidTarget)
        }
        // L1 下标超出 u32。
        var overflow = ReadinessFixture()
        overflow.targetKind = 1
        overflow.targetReference = UInt64(UInt32.max) + 1
        XCTAssertThrowsError(try L2PromotionWire.decodeReadiness(readinessBytes(overflow))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .invalidReference)
        }
    }

    // MARK: - snapshot golden

    func testSnapshotGoldenLayoutMatchesRustWriter() throws {
        let bytes = snapshotBytes()
        // 116 字节前缀 + 2 槽 × 24 + pad 2。
        XCTAssertEqual(bytes.count, 166)
        XCTAssertEqual(
            bytes.count,
            L2PromotionWire.snapshotPrefixBytes + 2 * L2PromotionWire.slotBytes + 2
        )
        // 信封头 + count 位置逐字节钉住。
        XCTAssertEqual(Array(bytes[0..<8]), u32le(3) + u32le(30))
        XCTAssertEqual(Array(bytes[0..<24]), [
            0x03, 0x00, 0x00, 0x00,
            0x1E, 0x00, 0x00, 0x00,
            0x06, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // frame_generation 6
            0x15, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00  // display_revision 21
        ])
        XCTAssertEqual(Array(bytes[112..<116]), u32le(2))
        XCTAssertEqual(Array(bytes[164..<166]), [0, 0], "尾部必须按 count 补零 pad")

        let snapshot = try L2PromotionWire.decodeSnapshot(bytes, expectedGeneration: 6)
        XCTAssertEqual(snapshot.frameGeneration, 6)
        XCTAssertEqual(snapshot.displayRevision, 21)
        XCTAssertEqual(snapshot.promotedStableID, 31)
        XCTAssertEqual(snapshot.stamp.generation, 6)
        XCTAssertEqual(snapshot.stamp.compositionRevision, 9)
        XCTAssertEqual(snapshot.stamp.l1Revision, 10)
        XCTAssertEqual(snapshot.stamp.contextRevision, 13)
        XCTAssertEqual(snapshot.stamp.remainingKeySpanStart, 0)
        XCTAssertEqual(snapshot.stamp.remainingKeySpanEnd, 5)
        XCTAssertEqual(snapshot.stamp.l1CandidateDigest, Array(repeating: 4, count: 32))
        XCTAssertEqual(snapshot.slots.count, 2)
        XCTAssertEqual(snapshot.slots[0].stableID, 31)
        XCTAssertEqual(snapshot.slots[0].target, .l1Base(index: 2))
        XCTAssertTrue(snapshot.slots[0].aiPromoted)
        XCTAssertEqual(snapshot.slots[1].stableID, 32)
        XCTAssertEqual(snapshot.slots[1].target, .l2Token(id: 41))
        XCTAssertFalse(snapshot.slots[1].aiPromoted)
        XCTAssertEqual(snapshot.slot(stableID: 32)?.target, .l2Token(id: 41))
        XCTAssertNil(snapshot.slot(stableID: 33))
        XCTAssertEqual(snapshot.promotedSlot?.stableID, 31)
    }

    func testSnapshotRejectsTruncatedTrailingAndBadPadding() {
        let bytes = snapshotBytes()
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(Array(bytes.dropLast()))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .truncated)
        }
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(Array(bytes.dropLast(3)))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .truncated)
        }
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(Array(bytes[0..<100]))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .truncated)
        }
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(bytes + [0])) {
            XCTAssertEqual($0 as? L2PromotionWireError, .trailing)
        }
        var badPad = SnapshotFixture()
        badPad.paddingByte = 1
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(badPad))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .reserved)
        }
    }

    func testSnapshotRejectsWrongSchemaKindAndGeneration() {
        var schema = SnapshotFixture()
        schema.schema = 1
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(schema))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .schema)
        }
        var kind = SnapshotFixture()
        kind.kind = L2PromotionWire.readinessKind
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(kind))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .kind)
        }
        XCTAssertThrowsError(
            try L2PromotionWire.decodeSnapshot(snapshotBytes(), expectedGeneration: 9)
        ) { XCTAssertEqual($0 as? L2PromotionWireError, .generationMismatch) }
    }

    func testSnapshotRejectsZeroIDsDuplicateIDsAndDuplicateTargets() {
        var zeroPromoted = SnapshotFixture()
        zeroPromoted.promotedStableID = 0
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(zeroPromoted))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .zeroID)
        }

        var zeroSlot = SnapshotFixture()
        zeroSlot.slots = [(31, 1, 1, 2), (0, 2, 0, 41)]
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(zeroSlot))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .zeroID)
        }

        var duplicateID = SnapshotFixture()
        duplicateID.slots = [(31, 1, 1, 2), (31, 2, 0, 41)]
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(duplicateID))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .duplicateID)
        }

        var duplicateTarget = SnapshotFixture()
        duplicateTarget.slots = [(31, 1, 1, 2), (32, 1, 0, 2)]
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(duplicateTarget))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .duplicateTarget)
        }

        var unknownKind = SnapshotFixture()
        unknownKind.slots = [(31, 3, 0, 2), (32, 2, 0, 41)]
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(unknownKind))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .invalidTarget)
        }

        var reservedFlags = SnapshotFixture()
        reservedFlags.slots = [(31, 1, 2, 2), (32, 2, 0, 41)]
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(reservedFlags))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .reserved)
        }

        var zeroTokenRef = SnapshotFixture()
        zeroTokenRef.slots = [(31, 1, 1, 2), (32, 2, 0, 0)]
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(zeroTokenRef))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .invalidReference)
        }

        var l1Overflow = SnapshotFixture()
        l1Overflow.slots = [(31, 1, 0, UInt64(UInt32.max) + 1)]
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(l1Overflow))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .invalidReference)
        }
    }

    func testSnapshotRequiresPromotedSlotPresent() {
        var fixture = SnapshotFixture()
        fixture.promotedStableID = 99
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(fixture))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .missingPromotedSlot)
        }
    }

    func testSnapshotRejectsEmptySlotTableAndZeroDisplayRevision() {
        var empty = SnapshotFixture()
        empty.slots = []
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(empty))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .missingPromotedSlot)
        }
        var zeroRevision = SnapshotFixture()
        zeroRevision.displayRevision = 0
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(zeroRevision))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .invalidReference)
        }
    }

    func testSnapshotCapacityBoundaryIs514Slots() throws {
        XCTAssertEqual(L2PromotionWire.slotCapacity, 514)
        // 514 = 512 完整 L1 基线 + 2 个 L2 补充槽；按 4 字节对齐补 2 字节 pad。
        var slots: [SlotTuple] = [(1, 1, 1, 0)]
        for index in 1..<L2PromotionWire.slotCapacity {
            slots.append((UInt64(index + 1), 1, 0, UInt64(index)))
        }
        var atCap = SnapshotFixture()
        atCap.promotedStableID = 1
        atCap.slots = slots
        let bytes = snapshotBytes(atCap)
        XCTAssertEqual(bytes.count, 116 + 514 * 24 + 2)
        let decoded = try L2PromotionWire.decodeSnapshot(bytes, expectedGeneration: 6)
        XCTAssertEqual(decoded.slots.count, 514)
        XCTAssertLessThan(bytes.count, L2PromotionWire.wireBudget)

        // 515 槽越界。
        slots.append((999, 2, 0, 777))
        var overCap = SnapshotFixture()
        overCap.promotedStableID = 1
        overCap.slots = slots
        XCTAssertThrowsError(try L2PromotionWire.decodeSnapshot(snapshotBytes(overCap))) {
            XCTAssertEqual($0 as? L2PromotionWireError, .capacity)
        }
    }

    // MARK: - own 语义 / 借用拷贝

    func testDecodedValuesDoNotAliasTheInputBuffer() throws {
        // 解码必须产生 owned 值：改写输入缓冲不得影响已解码结果（模拟借用失效）。
        var bytes = snapshotBytes()
        let snapshot = try L2PromotionWire.decodeSnapshot(bytes)
        for index in bytes.indices { bytes[index] = 0xFF }
        XCTAssertEqual(snapshot.displayRevision, 21)
        XCTAssertEqual(snapshot.slots.count, 2)
        XCTAssertEqual(snapshot.slots[1].target, .l2Token(id: 41))
        XCTAssertEqual(snapshot.stamp.l1CandidateDigest, Array(repeating: 4, count: 32))
    }

    func testWireErrorIsEquatableAndSendable() {
        let errors: [L2PromotionWireError] = [.truncated, .trailing, .schema, .kind]
        XCTAssertEqual(errors[0], .truncated)
        XCTAssertNotEqual(errors[0], errors[1])
    }

    // MARK: - FrameSnapshot 携带与保留

    func testFrameSnapshotDefaultsPromotionSnapshotToNil() {
        let frame = Self.frame()
        XCTAssertNil(frame.promotionSnapshot)
    }

    func testWithDisplayPinyinPreservesPromotionSnapshot() throws {
        let snapshot = try L2PromotionWire.decodeSnapshot(snapshotBytes())
        let frame = Self.frame().withPromotionSnapshot(snapshot)
        XCTAssertEqual(frame.promotionSnapshot, snapshot)
        let withPinyin = frame.withDisplayPinyin("nihao")
        XCTAssertEqual(withPinyin.displayPinyin, "nihao")
        // 关键：替换展示拼音不得丢掉投影元数据（否则面板会以为候选是纯 L1）。
        XCTAssertEqual(withPinyin.promotionSnapshot, snapshot)
        XCTAssertEqual(withPinyin.withPromotionSnapshot(nil).promotionSnapshot, nil)
        XCTAssertEqual(withPinyin.withDisplayPinyin("ni").promotionSnapshot, snapshot)
    }

    private static func frame() -> FrameSnapshot {
        FrameSnapshot(
            generation: 6,
            sessionId: 1,
            preedit: [PreeditSegment(text: "ni", kind: .pending)],
            candidates: [CandidateItem(text: "你", keySpan: 2, kind: .word, source: .owned)],
            commit: nil,
            hasMore: false,
            truncated: false,
            persistHint: 0,
            error: nil
        )
    }
}
