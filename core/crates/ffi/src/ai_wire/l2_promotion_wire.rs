//! L2 promotion 投影的**冻结只读** wire。
//!
//! 两个信封，均以前缀 `[u32(L2_SCHEMA=4), u32(KIND)]` 开头，与 L2 request/result 不同
//! kind，因此旧生产者/消费者不会互相误读：
//!
//! * `readiness`（kind = 29）：本次输入是否存在可应用的 promotion、拒绝原因、以及
//!   **即将生效**的 `display_revision` / `stable_id`。调用方拿它去 `apply`。
//! * `snapshot`（kind = 30）：已安装投影的槽位表（stable id + 目标域 + AI 确认标记）。
//!   只读：snapshot 本身**不授予**任何执行权。
//!
//! 两者都不含候选文本、不含文档内容；槽位只携带稳定 id 与目标引用（L1 base 下标或
//! L2 token id），文本永远由 Rust 侧 Engine/已注册 token 解析。

use super::l2_codec::L2_SCHEMA;
use super::reader::Reader;
use super::writer::Writer;
use super::{U32_BYTES, U64_BYTES, WireError};
use crate::host::l2_promotion::{
    ProjectionSlot, PromotionReadiness, PromotionSnapshotView, SlotTarget,
};
use format::ai_contract::ByteSpan;

/// readiness 信封 kind。
pub(crate) const L2_PROMOTION_READINESS_KIND: u32 = 29;
/// owned projection snapshot 信封 kind。
pub(crate) const L2_PROMOTION_SNAPSHOT_KIND: u32 = 30;
/// 每个信封的字节预算：`512 + 2` 个槽位 × 24B + stamp 头 < 32KiB。
pub(crate) const L2_PROMOTION_OWNED_WIRE_BYTES: usize = 32 * 1024;
/// 槽位上限：完整 L1 基线 + 最多 2 个 L2 补充槽位。
const L2_PROMOTION_SLOT_CAP: usize = ai::MAX_CANDIDATE_ITEMS + 2;
const READINESS_MIN_BYTES: usize = 4 * U32_BYTES + 3 * U64_BYTES + U32_BYTES + U64_BYTES;

/// `readiness` 的 flags 位（其余位保留，必须为 0）。
pub(crate) const FLAG_GATE_CONFIGURED: u32 = 1;
pub(crate) const FLAG_PENDING: u32 = 2;
pub(crate) const FLAG_INSTALLED: u32 = 4;

fn slot_kind_code(target: SlotTarget) -> u32 {
    target.kind_code()
}

fn slot_from_codes(
    stable_id: u64,
    kind: u32,
    flags: u32,
    reference: u64,
) -> Result<ProjectionSlot, WireError> {
    if flags & !1 != 0 || kind == 0 || kind > 2 {
        return Err(WireError::Tag);
    }
    let target = match kind {
        1 => SlotTarget::L1 {
            base_index: u32::try_from(reference).map_err(|_| WireError::Overflow)?,
        },
        2 => SlotTarget::L2Token {
            token_id: reference,
        },
        _ => return Err(WireError::Tag),
    };
    Ok(ProjectionSlot {
        stable_id,
        target,
        ai_promoted: flags & 1 == 1,
    })
}

/// `[u32(L2_SCHEMA=4), u32(KIND)]` 头 + record 的两遍写入。
fn encode_l2_promotion(
    kind: u32,
    record: impl Fn(&mut Writer) -> Result<(), WireError>,
) -> Result<Vec<u8>, WireError> {
    let cap = L2_PROMOTION_OWNED_WIRE_BYTES;
    let mut measure = Writer::new_measure(cap);
    measure.u32(L2_SCHEMA)?;
    measure.u32(kind)?;
    record(&mut measure)?;
    let measured = measure.length();
    let mut writer = Writer::new_alloc(cap, measured);
    writer.u32(L2_SCHEMA)?;
    writer.u32(kind)?;
    record(&mut writer)?;
    writer.into_bytes()
}

fn write_slot(w: &mut Writer, slot: &ProjectionSlot) -> Result<(), WireError> {
    w.u64(slot.stable_id)?;
    w.u32(slot_kind_code(slot.target))?;
    w.u32(u32::from(slot.ai_promoted))?;
    w.u64(slot.target.reference())?;
    Ok(())
}

fn read_slot(r: &mut Reader<'_>) -> Result<ProjectionSlot, WireError> {
    let stable_id = r.u64()?;
    let kind = r.u32()?;
    let flags = r.u32()?;
    let reference = r.u64()?;
    slot_from_codes(stable_id, kind, flags, reference)
}

/// `readiness` 信封。`target` 为 `None` 时 kind/ref 写 0。
pub(crate) fn encode_readiness(view: &PromotionReadiness) -> Result<Vec<u8>, WireError> {
    encode_l2_promotion(L2_PROMOTION_READINESS_KIND, |w| {
        w.u32(view.flags)?;
        w.u32(view.rejection)?;
        w.u32(view.dimension)?;
        w.u32(view.reserved)?;
        w.u64(view.frame_generation)?;
        w.u64(view.display_revision)?;
        w.u64(view.stable_id)?;
        match view.target {
            Some(target) => {
                w.u32(slot_kind_code(target))?;
                w.u32(0)?;
                w.u64(target.reference())?;
            }
            None => {
                w.u32(0)?;
                w.u32(0)?;
                w.u64(0)?;
            }
        }
        Ok(())
    })
}

/// 解析 `readiness` 信封（对称校验；尾部多余字节 = `Trailing`）。
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) fn decode_readiness(bytes: &[u8]) -> Result<PromotionReadiness, WireError> {
    let mut r = Reader::l2(
        bytes,
        L2_PROMOTION_READINESS_KIND,
        L2_PROMOTION_OWNED_WIRE_BYTES,
    )?;
    if bytes.len() < READINESS_MIN_BYTES + 2 * U32_BYTES {
        return Err(WireError::Truncated);
    }
    let flags = r.u32()?;
    let rejection = r.u32()?;
    let dimension = r.u32()?;
    let reserved = r.u32()?;
    let frame_generation = r.u64()?;
    let display_revision = r.u64()?;
    let stable_id = r.u64()?;
    let kind = r.u32()?;
    let reserved2 = r.u32()?;
    let reference = r.u64()?;
    if reserved != 0 || reserved2 != 0 {
        return Err(WireError::Padding);
    }
    let target = if kind == 0 && reference == 0 {
        None
    } else {
        Some(slot_from_codes(stable_id, kind, 0, reference)?.target)
    };
    r.finish()?;
    Ok(PromotionReadiness {
        flags,
        rejection,
        dimension,
        reserved: 0,
        frame_generation,
        display_revision,
        stable_id,
        target,
    })
}

fn read_stamp_header(r: &mut Reader<'_>) -> Result<StampHeader, WireError> {
    Ok(StampHeader {
        generation: r.u64()?,
        composition_revision: r.u64()?,
        l1_revision: r.u64()?,
        context_revision: r.u64()?,
        remaining_key_span: ByteSpan {
            start: r.u64()?,
            end: r.u64()?,
        },
        l1_candidate_digest: r.digest()?,
    })
}

/// snapshot 里公开的 stamp 身份字段（完整 stamp 仍保存在 host 内部）。
///
/// 解码时保留快照中的 stamp 身份字段。
#[allow(dead_code)]
pub(crate) struct StampHeader {
    pub(crate) generation: u64,
    pub(crate) composition_revision: u64,
    pub(crate) l1_revision: u64,
    pub(crate) context_revision: u64,
    pub(crate) remaining_key_span: ByteSpan,
    pub(crate) l1_candidate_digest: [u8; 32],
}

/// 已安装投影的 owned snapshot。
pub(crate) fn encode_snapshot(view: &PromotionSnapshotView) -> Result<Vec<u8>, WireError> {
    encode_l2_promotion(L2_PROMOTION_SNAPSHOT_KIND, |w| {
        w.u64(view.frame_generation)?;
        w.u64(view.display_revision)?;
        w.u64(view.promoted_stable_id)?;
        w.u64(view.stamp.generation)?;
        w.u64(view.stamp.composition_revision)?;
        w.u64(view.stamp.l1_revision)?;
        w.u64(view.stamp.context_revision)?;
        w.u64(view.stamp.remaining_key_span.start)?;
        w.u64(view.stamp.remaining_key_span.end)?;
        w.digest(&view.stamp.l1_candidate_digest)?;
        w.list_bounded(&view.slots, L2_PROMOTION_SLOT_CAP, write_slot)
    })
}

/// 解析 snapshot 信封。
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) fn decode_snapshot(bytes: &[u8]) -> Result<DecodedSnapshot, WireError> {
    let mut r = Reader::l2(
        bytes,
        L2_PROMOTION_SNAPSHOT_KIND,
        L2_PROMOTION_OWNED_WIRE_BYTES,
    )?;
    let frame_generation = r.u64()?;
    let display_revision = r.u64()?;
    let promoted_stable_id = r.u64()?;
    let stamp = read_stamp_header(&mut r)?;
    let slots = r.list_bounded(L2_PROMOTION_SLOT_CAP, read_slot)?;
    r.finish()?;
    Ok(DecodedSnapshot {
        frame_generation,
        display_revision,
        promoted_stable_id,
        stamp,
        slots,
    })
}

/// snapshot 的解码结果（与 host 内部类型解耦，便于独立测试）。
/// 用于按原始 L1 下标还原本地展示顺序。
#[allow(dead_code)]
pub(crate) struct DecodedSnapshot {
    pub(crate) frame_generation: u64,
    pub(crate) display_revision: u64,
    pub(crate) promoted_stable_id: u64,
    pub(crate) stamp: StampHeader,
    pub(crate) slots: Vec<ProjectionSlot>,
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]

    /// 单槽最小字节数（3×u64 + 2×u32）；仅测试用于估算上限。
    const SLOT_MIN_BYTES: usize = 3 * U64_BYTES + 2 * U32_BYTES;

    use super::*;
    use crate::host::l2_promotion::L2PromotionProjection;

    fn readiness() -> PromotionReadiness {
        PromotionReadiness {
            flags: FLAG_PENDING,
            rejection: 17,
            dimension: 3,
            reserved: 0,
            frame_generation: 7,
            display_revision: 11,
            stable_id: 13,
            target: Some(SlotTarget::L2Token { token_id: 21 }),
        }
    }

    #[test]
    fn readiness_round_trips_and_rejects_trailing_bytes() {
        let bytes = encode_readiness(&readiness()).unwrap();
        assert_eq!(bytes.len(), 64, "readiness 固定 64 字节（含 8 字节头）");
        let decoded = decode_readiness(&bytes).unwrap();
        assert_eq!(decoded, readiness());
        let mut trailing = bytes.clone();
        trailing.push(0);
        assert_eq!(decode_readiness(&trailing), Err(WireError::Trailing));
        let mut bad_kind = bytes;
        bad_kind[4] = L2_PROMOTION_SNAPSHOT_KIND as u8;
        assert_eq!(decode_readiness(&bad_kind), Err(WireError::Tag));
    }

    #[test]
    fn readiness_without_target_encodes_zero_codes() {
        let mut view = readiness();
        view.target = None;
        let decoded = decode_readiness(&encode_readiness(&view).unwrap()).unwrap();
        assert_eq!(decoded.target, None);
        assert_eq!(decoded, view);
    }

    #[test]
    fn slot_kind_and_reference_are_domain_tagged() {
        let slot = slot_from_codes(5, 1, 1, 3).unwrap();
        assert_eq!(slot.target, SlotTarget::L1 { base_index: 3 });
        assert_eq!(slot_kind_code(slot.target), 1);
        assert_eq!(slot.target.reference(), 3);
        let slot = slot_from_codes(6, 2, 0, 9).unwrap();
        assert_eq!(slot.target, SlotTarget::L2Token { token_id: 9 });
        assert_eq!(slot_kind_code(slot.target), 2);
        // 未知 kind / 保留 flag 位 / 越界 L1 下标都失败闭合。
        assert_eq!(slot_from_codes(1, 3, 0, 0), Err(WireError::Tag));
        assert_eq!(slot_from_codes(1, 0, 0, 0), Err(WireError::Tag));
        assert_eq!(slot_from_codes(1, 1, 2, 0), Err(WireError::Tag));
        assert_eq!(
            slot_from_codes(1, 1, 0, u64::from(u32::MAX) + 1),
            Err(WireError::Overflow)
        );
    }

    fn snapshot_fixture() -> PromotionSnapshotView {
        let stamp = ai::l2_contract::L2RequestStamp {
            schema_version: 1,
            request_id: 3,
            session_id: 4,
            activation_id: 5,
            generation: 6,
            config_revision: 7,
            privacy_revision: 8,
            composition_revision: 9,
            raw_key_digest: [1; 32],
            normalized_key_digest: [2; 32],
            remaining_key_span: ByteSpan { start: 0, end: 5 },
            selected_prefix_digest: [3; 32],
            l1_revision: 10,
            l1_candidate_digest: [4; 32],
            engine_instance: 11,
            dictionary_epoch: 12,
            scheme: "quanpin".to_owned(),
            association_mode: ai::l2_contract::AssociationMode::DisabledWithoutContext,
            context_revision: 13,
            context_digest: [5; 32],
        };
        let projection = L2PromotionProjection {
            display_revision: 21,
            frame_generation: 6,
            stamp,
            expires_at_ms: 0,
            slots: vec![
                ProjectionSlot {
                    stable_id: 31,
                    target: SlotTarget::L1 { base_index: 2 },
                    ai_promoted: true,
                },
                ProjectionSlot {
                    stable_id: 32,
                    target: SlotTarget::L2Token { token_id: 41 },
                    ai_promoted: false,
                },
            ],
            promoted_stable_id: 31,
            risk_verified: true,
        };
        PromotionSnapshotView {
            frame_generation: projection.frame_generation,
            display_revision: projection.display_revision,
            promoted_stable_id: projection.promoted_stable_id,
            stamp: projection.stamp.clone(),
            slots: projection.slots.clone(),
        }
    }

    #[test]
    fn in_place_marks_preserve_the_local_slice_and_validate_the_primary_mark() {
        use crate::ai_wire::promotion_local_indices;
        let mut view = snapshot_fixture();
        for (index, slot) in view.slots.iter_mut().enumerate() {
            slot.target = SlotTarget::L1 {
                base_index: index as u32,
            };
            slot.ai_promoted = index == 1;
        }
        view.promoted_stable_id = view.slots[1].stable_id;
        let indices =
            |v: &PromotionSnapshotView| promotion_local_indices(&encode_snapshot(v).unwrap(), 6);
        assert_eq!(indices(&view), Some(vec![0, 1]));
        view.slots[0].ai_promoted = true;
        assert_eq!(indices(&view), Some(vec![0, 1]));
        assert_eq!(
            crate::ai_wire::promotion_layout(&encode_snapshot(&view).unwrap(), 6),
            Some((vec![0, 1], 1))
        );
        view.slots[1].ai_promoted = false;
        assert_eq!(indices(&view), None);
    }

    #[test]
    fn promotion_local_indices_require_a_complete_baseline() {
        use crate::ai_wire::promotion_local_indices;
        let mut view = snapshot_fixture();
        view.slots[0].target = SlotTarget::L1 { base_index: 1 };
        view.slots[1].target = SlotTarget::L1 { base_index: 0 };
        let bytes = encode_snapshot(&view).unwrap();
        assert_eq!(promotion_local_indices(&bytes, 6), Some(vec![1, 0]));
        assert_eq!(promotion_local_indices(&bytes, 7), None);
        view.slots[0].target = SlotTarget::L1 { base_index: 0 };
        assert_eq!(
            promotion_local_indices(&encode_snapshot(&view).unwrap(), 6),
            None
        );
        view.slots[0].target = SlotTarget::L2Token { token_id: 42 };
        assert_eq!(
            promotion_local_indices(&encode_snapshot(&view).unwrap(), 6),
            Some(vec![1])
        );
        view.slots[1].target = SlotTarget::L1 { base_index: 1 };
        assert_eq!(
            promotion_local_indices(&encode_snapshot(&view).unwrap(), 6),
            None
        );
        view.slots[1].target = SlotTarget::L2Token { token_id: 41 };
        assert_eq!(
            promotion_local_indices(&encode_snapshot(&view).unwrap(), 6),
            None
        );
    }

    #[test]
    fn snapshot_round_trips_slots_and_stamp_header() {
        let view = snapshot_fixture();
        let bytes = encode_snapshot(&view).unwrap();
        let decoded = decode_snapshot(&bytes).unwrap();
        assert_eq!(decoded.display_revision, 21);
        assert_eq!(decoded.promoted_stable_id, 31);
        assert_eq!(decoded.stamp.composition_revision, 9);
        assert_eq!(
            decoded.stamp.remaining_key_span,
            ByteSpan { start: 0, end: 5 }
        );
        assert_eq!(decoded.slots, view.slots);
        assert_eq!(SLOT_MIN_BYTES, 3 * U64_BYTES + 2 * U32_BYTES);
        assert_eq!(SLOT_MIN_BYTES, 32);
    }
}
