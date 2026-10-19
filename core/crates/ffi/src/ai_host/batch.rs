//! Task 4 切片 4a：owned AI batch store 与门禁。
//!
//! `AiBatchStore` 拥有 effect 数组与每个 effect 的 payload 缓冲；`LxAiBatch` 头指针
//! 指向 store 内部的 `batch` 字段，`effects` 字段指向连续的 `Vec<LxAiEffect>`。
//! 三个门禁：≤16 effects、单 effect payload ≤1 MiB、batch 总长 ≤2 MiB。任一门禁超限
//! 返回错误且不部分发布。
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

use crate::LxBytes;
use crate::LxStatus;
use crate::ai_abi::{LxAiBatch, LxAiEffect, LxAiIdentity};
use ai::{L2Privacy, L2RankingInput, TrackBCEffect};

/// Runtime L2 request carried independently from legacy Track B/C effects.
pub(crate) struct L2BatchEffect {
    pub(crate) request_id: u64,
    pub(crate) generation: u64,
    pub(crate) deadline_ms: u64,
    pub(crate) payload: L2RankingInput,
    pub(crate) privacy: L2Privacy,
}

pub(crate) struct L2ResultBatchEffect {
    pub(crate) view: crate::ai_wire::l2_overlay::L2OverlayView,
}

/// 门禁常量统一来自 `ai::constants`（contract §5.4）。
pub(super) const MAX_EFFECT_BYTES: usize = ai::TRACK_BC_EFFECT_BYTES;
/// 单 batch 总长上限（payload 合计 + LxAiEffect 数组）。
pub(super) const MAX_BATCH_BYTES: usize = ai::TRACK_BC_BATCH_BYTES;
/// 单 batch effect 数上限。
pub(super) const MAX_EFFECTS: usize = ai::TRACK_BC_EFFECT_COUNT;

/// 单个 `LxAiEffect` 结构的字节数。
const EFFECT_STRUCT_BYTES: usize = core::mem::size_of::<LxAiEffect>();

/// 编码单个 effect：payload（门禁 2：≤1 MiB）与指向它的 native `LxAiEffect`。
fn encode_effect(effect: &TrackBCEffect) -> Result<(LxAiEffect, Vec<u8>), LxStatus> {
    // encode_track_bc_effect 自身会跑 TrackBCEffect::validate。
    let payload =
        crate::ai_wire::encode_track_bc_effect(effect).map_err(|_| LxStatus::InvalidArgument)?;
    check_effect_len(payload.len())?;
    let (arg0, arg1) = effect
        .payload
        .arguments()
        .map_err(|_| LxStatus::InvalidArgument)?;
    let lx_effect = LxAiEffect {
        size: u32::try_from(EFFECT_STRUCT_BYTES).map_err(|_| LxStatus::Internal)?,
        version: 1,
        identity: super::to_lx_identity(effect.identity),
        kind: effect.payload.wire_tag(),
        arg0,
        arg1,
        payload: LxBytes {
            ptr: if payload.is_empty() {
                core::ptr::null()
            } else {
                payload.as_ptr()
            },
            len: u32::try_from(payload.len()).map_err(|_| LxStatus::Internal)?,
            _pad: 0,
        },
    };
    Ok((lx_effect, payload))
}

fn encode_l2_effect(effect: &L2BatchEffect) -> Result<(LxAiEffect, Vec<u8>), LxStatus> {
    let privacy = match effect.privacy {
        L2Privacy::Local => crate::ai_wire::l2_codec::PRIVACY_LOCAL,
        L2Privacy::Cloud => crate::ai_wire::l2_codec::PRIVACY_CLOUD,
    };
    let envelope = crate::ai_wire::L2RequestEnvelope {
        request_id: effect.request_id,
        generation: effect.generation,
        deadline_ms: effect.deadline_ms,
        privacy,
        stamp: effect.payload.request().clone(),
        payload: effect.payload.payload().clone(),
    };
    let payload =
        crate::ai_wire::encode_l2_request(&envelope).map_err(|_| LxStatus::InvalidArgument)?;
    check_effect_len(payload.len())?;
    let stamp = &envelope.stamp;
    let identity = LxAiIdentity {
        session_id: stamp.session_id,
        generation: envelope.generation,
        request_id: envelope.request_id,
        cohort_id: 0,
        client_token: 1,
        activation_token: stamp.activation_id,
        input_epoch: 1,
        composition_revision: stamp.composition_revision,
        context_revision: stamp.context_revision,
        candidate_revision: stamp.l1_revision,
        publication_revision: stamp.config_revision,
        anchor_revision: 0,
        frame_generation: envelope.generation,
        transaction_id: 0,
        apply_nonce: 0,
    };
    let lx_effect = LxAiEffect {
        size: EFFECT_STRUCT_BYTES as u32,
        version: 1,
        identity,
        kind: crate::ai_wire::L2_REQUEST_KIND,
        arg0: u32::try_from(envelope.request_id).map_err(|_| LxStatus::InvalidArgument)?,
        arg1: envelope.generation,
        payload: LxBytes {
            ptr: payload.as_ptr(),
            len: u32::try_from(payload.len()).map_err(|_| LxStatus::Internal)?,
            _pad: 0,
        },
    };
    Ok((lx_effect, payload))
}

fn encode_l2_result_effect(
    effect: &L2ResultBatchEffect,
) -> Result<(LxAiEffect, Vec<u8>), LxStatus> {
    let payload = crate::ai_wire::l2_overlay::encode_l2_overlay(&effect.view)
        .map_err(|_| LxStatus::InvalidArgument)?;
    check_effect_len(payload.len())?;
    let stamp = &effect.view.result.request;
    let identity = LxAiIdentity {
        session_id: stamp.session_id,
        generation: stamp.generation,
        request_id: stamp.request_id,
        cohort_id: 0,
        client_token: 1,
        activation_token: stamp.activation_id,
        input_epoch: 1,
        composition_revision: stamp.composition_revision,
        context_revision: stamp.context_revision,
        candidate_revision: stamp.l1_revision,
        publication_revision: stamp.config_revision,
        anchor_revision: 0,
        frame_generation: stamp.generation,
        transaction_id: 0,
        apply_nonce: 0,
    };
    Ok((
        LxAiEffect {
            size: EFFECT_STRUCT_BYTES as u32,
            version: 1,
            identity,
            kind: crate::ai_wire::l2_overlay::L2_OVERLAY_KIND,
            arg0: u32::try_from(stamp.request_id).map_err(|_| LxStatus::InvalidArgument)?,
            arg1: stamp.generation,
            payload: LxBytes {
                ptr: payload.as_ptr(),
                len: u32::try_from(payload.len()).map_err(|_| LxStatus::Internal)?,
                _pad: 0,
            },
        },
        payload,
    ))
}

/// 门禁 2：单 effect payload ≤ 1 MiB。
fn check_effect_len(len: usize) -> Result<(), LxStatus> {
    if len > MAX_EFFECT_BYTES {
        return Err(LxStatus::Internal);
    }
    Ok(())
}

/// 门禁 3：把一个 effect（payload + `LxAiEffect` 结构）计入 batch 总长；超 2 MiB 或
/// 算术溢出返回 `Err`。
fn add_to_total(total: usize, payload_len: usize) -> Result<usize, LxStatus> {
    let next = total
        .checked_add(payload_len)
        .and_then(|x| x.checked_add(EFFECT_STRUCT_BYTES))
        .ok_or(LxStatus::Internal)?;
    if next > MAX_BATCH_BYTES {
        return Err(LxStatus::Internal);
    }
    Ok(next)
}

fn versioned_args(value: &ai::TrackBEffectV2, stamp: ai::TrackBCIdentity) -> (u64, u64) {
    match value {
        ai::TrackBEffectV2::RankRequest(_) | ai::TrackBEffectV2::ContinuationRequest(_) => {
            (2, stamp.request_id)
        }
        ai::TrackBEffectV2::RankPrepared(p) => {
            (p.order.ids.len() as u64, stamp.publication_revision)
        }
        ai::TrackBEffectV2::RankInstalled(p) => {
            (p.order.candidates.len() as u64, p.order.display_revision)
        }
        ai::TrackBEffectV2::DisplayPreviewReady(p) => {
            (p.candidates.len() as u64, p.preview_revision)
        }
    }
}

/// Owned AI batch store：`LxAiBatch` 头指针指向 store 内部 `batch` 字段。
pub(crate) struct AiBatchStore {
    effects: Vec<LxAiEffect>,
    payloads: Vec<Vec<u8>>,
    batch: LxAiBatch,
}

impl AiBatchStore {
    pub(crate) fn new() -> Self {
        Self {
            effects: Vec::new(),
            payloads: Vec::new(),
            batch: empty_batch(zero_identity()),
        }
    }

    /// 使当前 batch 借用终止；header 重置为空（effect_count=0、effects.ptr=NULL），
    /// identity 字段保持不变（由 [`Self::snapshot`] 覆盖）。
    pub(crate) fn invalidate(&mut self) {
        self.effects.clear();
        // 按键只撤销借用头；有界旧 payload 留在同一容器，下一次 AI publish/销毁才释放。
        self.batch.effect_count = 0;
        self.batch.reserved0 = 0;
        self.batch.effects = empty_bytes();
    }

    /// retained payload 也计入 preview/finalize 的宿主预算，不能只看借用头。
    pub(crate) fn owned_bytes(&self) -> usize {
        size_of::<Self>()
            + self.effects.capacity() * size_of::<LxAiEffect>()
            + self.payloads.capacity() * size_of::<Vec<u8>>()
            + self.payloads.iter().map(Vec::capacity).sum::<usize>()
    }

    /// 编码并发布一批 effect；任一门禁超限返回 `Err` 且不部分发布。
    pub(crate) fn publish(
        &mut self,
        effects: impl IntoIterator<Item = TrackBCEffect>,
        identity: LxAiIdentity,
    ) -> Result<(), LxStatus> {
        // 先清空旧状态（含 header 指针）；若后续任一步骤失败，调用方看到空 store，
        // header 不会指向已释放的旧 effect 数组。
        self.invalidate();
        let mut new_effects: Vec<LxAiEffect> = Vec::new();
        let mut new_payloads: Vec<Vec<u8>> = Vec::new();
        // batch 总长 = payload 合计 + LxAiEffect 数组。
        let mut total = 0usize;
        for effect in effects {
            // 门禁 1：effect 数 ≤ 16。
            if new_effects.len() >= MAX_EFFECTS {
                return Err(LxStatus::Internal);
            }
            let (lx_effect, payload) = encode_effect(&effect)?;
            // 门禁 3：batch 总长 ≤ 2 MiB。
            total = add_to_total(total, payload.len())?;
            new_effects.push(lx_effect);
            new_payloads.push(payload);
        }
        self.commit(new_effects, new_payloads, identity)
    }

    /// V2 与旧 effects 共用同一容量门；只在完整编码成功后替换 store。
    pub(crate) fn publish_mixed_with_l2(
        &mut self,
        legacy: Vec<TrackBCEffect>,
        versioned: Vec<(ai::TrackBCIdentity, ai::TrackBEffectV2)>,
        l2: Vec<L2BatchEffect>,
        l2_results: Vec<L2ResultBatchEffect>,
        identity: LxAiIdentity,
    ) -> Result<(), LxStatus> {
        if legacy.len() + versioned.len() + l2.len() + l2_results.len() > MAX_EFFECTS {
            return Err(LxStatus::Internal);
        }
        let mut effects = Vec::new();
        let mut payloads = Vec::new();
        let mut total = 0;
        for effect in legacy {
            let (native, payload) = encode_effect(&effect)?;
            total = add_to_total(total, payload.len())?;
            effects.push(native);
            payloads.push(payload);
        }
        for (stamp, value) in versioned {
            let payload = crate::ai_wire::encode_track_b_effect_v2(&value)
                .map_err(|_| LxStatus::InvalidArgument)?;
            check_effect_len(payload.len())?;
            total = add_to_total(total, payload.len())?;
            let (arg0, arg1) = versioned_args(&value, stamp);
            effects.push(LxAiEffect {
                size: EFFECT_STRUCT_BYTES as u32,
                version: 1,
                identity: super::to_lx_identity(stamp),
                kind: value.wire_tag(),
                arg0: u32::try_from(arg0).map_err(|_| LxStatus::InvalidArgument)?,
                arg1,
                payload: LxBytes {
                    ptr: payload.as_ptr(),
                    len: payload.len() as u32,
                    _pad: 0,
                },
            });
            payloads.push(payload);
        }
        for effect in l2 {
            let (mut native, payload) = encode_l2_effect(&effect)?;
            native.identity = LxAiIdentity {
                request_id: effect.request_id,
                ..identity
            };
            total = add_to_total(total, payload.len())?;
            effects.push(native);
            payloads.push(payload);
        }
        for effect in l2_results {
            let (mut native, payload) = encode_l2_result_effect(&effect)?;
            native.identity = LxAiIdentity {
                request_id: effect.view.result.request.request_id,
                ..identity
            };
            total = add_to_total(total, payload.len())?;
            effects.push(native);
            payloads.push(payload);
        }
        self.commit(effects, payloads, identity)
    }

    /// Prepare an overlay append without changing the currently publishable L1 batch.
    pub(crate) fn with_l2_overlay(
        &self,
        effect: L2ResultBatchEffect,
        identity: LxAiIdentity,
    ) -> Result<Self, LxStatus> {
        let (mut native, payload) = encode_l2_result_effect(&effect)?;
        native.identity = LxAiIdentity {
            request_id: effect.view.result.request.request_id,
            ..identity
        };
        self.with_encoded_effect((native, payload), identity)
    }

    pub(crate) fn with_l2_wake(
        &self,
        wake: crate::ai_wire::l2_timer::L2Wake,
        identity: LxAiIdentity,
    ) -> Result<Self, LxStatus> {
        let payload = crate::ai_wire::l2_timer::encode_l2_wake(wake);
        let effect = LxAiEffect {
            size: EFFECT_STRUCT_BYTES as u32,
            version: 1,
            identity: LxAiIdentity {
                generation: wake.generation,
                ..identity
            },
            kind: crate::ai_wire::l2_timer::L2_WAKE_KIND,
            arg0: 0,
            arg1: wake.deadline_ms,
            payload: LxBytes {
                ptr: payload.as_ptr(),
                len: payload.len() as u32,
                _pad: 0,
            },
        };
        self.with_encoded_effect((effect, payload), identity)
    }

    pub(crate) fn with_l3_auto(
        &self,
        effect: ai::L3AutoEffect,
        identity: LxAiIdentity,
    ) -> Result<Self, LxStatus> {
        let (kind, arg0, arg1, payload) = crate::ai_wire::contract::encode_l3_auto_effect(&effect)
            .map_err(|_| LxStatus::InvalidArgument)?;
        check_effect_len(payload.len())?;
        let native = LxAiEffect {
            size: EFFECT_STRUCT_BYTES as u32,
            version: 1,
            identity,
            kind,
            arg0,
            arg1,
            payload: LxBytes {
                ptr: payload.as_ptr(),
                len: payload.len() as u32,
                _pad: 0,
            },
        };
        self.with_encoded_effect((native, payload), identity)
    }

    fn with_encoded_effect(
        &self,
        (effect, payload): (LxAiEffect, Vec<u8>),
        identity: LxAiIdentity,
    ) -> Result<Self, LxStatus> {
        if self.effects.len() >= MAX_EFFECTS {
            return Err(LxStatus::Internal);
        }
        let mut effects = self.effects.clone();
        let mut payloads: Vec<Vec<u8>> =
            self.payloads.iter().take(effects.len()).cloned().collect();
        let mut total = 0;
        for (effect, payload) in effects.iter_mut().zip(&payloads) {
            total = add_to_total(total, payload.len())?;
            effect.payload.ptr = if payload.is_empty() {
                core::ptr::null()
            } else {
                payload.as_ptr()
            };
        }
        add_to_total(total, payload.len())?;
        effects.push(effect);
        payloads.push(payload);
        let mut staged = Self::new();
        staged.commit(effects, payloads, identity)?;
        Ok(staged)
    }

    /// V2 与旧 effects 共用同一容量门；不携带新 L2 effect 的兼容入口。
    pub(crate) fn publish_mixed(
        &mut self,
        legacy: Vec<TrackBCEffect>,
        versioned: Vec<(ai::TrackBCIdentity, ai::TrackBEffectV2)>,
        identity: LxAiIdentity,
    ) -> Result<(), LxStatus> {
        self.publish_mixed_with_l2(legacy, versioned, Vec::new(), Vec::new(), identity)
    }

    /// 提交 store：先移动 Vec，再以新 `effects.as_ptr()` 构造 header（payload 指针指向
    /// 已移动 Vec 的堆缓冲，移动不改变其地址）。
    fn commit(
        &mut self,
        effects: Vec<LxAiEffect>,
        payloads: Vec<Vec<u8>>,
        identity: LxAiIdentity,
    ) -> Result<(), LxStatus> {
        let effects_bytes_len = effects.len() * EFFECT_STRUCT_BYTES;
        self.effects = effects;
        self.payloads = payloads;
        self.batch = LxAiBatch {
            size: u32::try_from(core::mem::size_of::<LxAiBatch>())
                .map_err(|_| LxStatus::Internal)?,
            version: 1,
            identity,
            effect_count: u32::try_from(self.effects.len()).map_err(|_| LxStatus::Internal)?,
            reserved0: 0,
            effects: LxBytes {
                ptr: if self.effects.is_empty() {
                    core::ptr::null()
                } else {
                    self.effects.as_ptr().cast::<u8>()
                },
                len: u32::try_from(effects_bytes_len).map_err(|_| LxStatus::Internal)?,
                _pad: 0,
            },
        };
        Ok(())
    }

    /// 返回当前 batch 头指针；同步把 identity 写入 header。借用寿命至下次同 handle
    /// 的 `publish` / `invalidate`。
    pub(crate) fn snapshot(&mut self, identity: LxAiIdentity) -> *const LxAiBatch {
        self.batch.identity = identity;
        &self.batch as *const LxAiBatch
    }
}

fn empty_bytes() -> LxBytes {
    LxBytes {
        ptr: core::ptr::null(),
        len: 0,
        _pad: 0,
    }
}

fn empty_batch(identity: LxAiIdentity) -> LxAiBatch {
    LxAiBatch {
        size: u32::try_from(core::mem::size_of::<LxAiBatch>()).unwrap_or(0),
        version: 1,
        identity,
        effect_count: 0,
        reserved0: 0,
        effects: empty_bytes(),
    }
}

fn zero_identity() -> LxAiIdentity {
    LxAiIdentity {
        session_id: 0,
        generation: 0,
        request_id: 0,
        cohort_id: 0,
        client_token: 0,
        activation_token: 0,
        input_epoch: 0,
        composition_revision: 0,
        context_revision: 0,
        candidate_revision: 0,
        publication_revision: 0,
        anchor_revision: 0,
        frame_generation: 0,
        transaction_id: 0,
        apply_nonce: 0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ai::track_bc::{Reason, TrackBCEffect, TrackBCEffectPayload, TrackBCIdentity};

    /// 构造通过 `TrackBCEffect::validate` 的合法 effect（`HideContinuation`）。
    fn make_test_effect(anchor_revision: u64) -> TrackBCEffect {
        TrackBCEffect {
            identity: TrackBCIdentity {
                session_id: 1,
                generation: 1,
                request_id: 0,
                cohort_id: 0,
                client_token: 3,
                activation_token: 4,
                input_epoch: 5,
                composition_revision: 0,
                context_revision: 0,
                candidate_revision: 0,
                publication_revision: 0,
                anchor_revision,
                frame_generation: 0,
                transaction_id: 0,
                apply_nonce: 0,
            },
            payload: TrackBCEffectPayload::HideContinuation {
                reason: Reason::Stale,
                anchor_revision,
            },
        }
    }

    /// 门禁 1：>16 effects 拒绝，不部分发布。
    #[test]
    fn publish_rejects_more_than_16_effects() {
        let mut store = AiBatchStore::new();
        let effects: Vec<TrackBCEffect> = (0..17).map(|_| make_test_effect(1)).collect();
        let result = store.publish(effects, zero_identity());
        assert_eq!(result, Err(LxStatus::Internal));
        // 不部分发布：store 仍为空。
        let batch_ptr = store.snapshot(zero_identity());
        let batch = unsafe { &*batch_ptr };
        assert_eq!(batch.effect_count, 0);
        assert!(batch.effects.ptr.is_null());
    }

    /// 门禁 1 边界：恰好 16 个 effect 接受。
    #[test]
    fn publish_accepts_exactly_16_effects() {
        let mut store = AiBatchStore::new();
        let effects: Vec<TrackBCEffect> = (0..16).map(|_| make_test_effect(1)).collect();
        assert_eq!(store.publish(effects, zero_identity()), Ok(()));
        let batch_ptr = store.snapshot(zero_identity());
        let batch = unsafe { &*batch_ptr };
        assert_eq!(batch.effect_count, 16);
    }

    /// 门禁 2：单 effect 接受路径（拒绝路径见 `effect_payload_over_budget_is_rejected`）。
    #[test]
    fn publish_accepts_legal_single_effect_payload() {
        let mut store = AiBatchStore::new();
        let effect = make_test_effect(1);
        assert_eq!(store.publish(vec![effect], zero_identity()), Ok(()));
        let batch_ptr = store.snapshot(zero_identity());
        let batch = unsafe { &*batch_ptr };
        assert_eq!(batch.effect_count, 1);
        assert!(!batch.effects.ptr.is_null());
    }

    /// 门禁 3：16 个小 effect 的 batch 总长接受（远小于 2 MiB）；拒绝路径见
    /// `batch_total_over_budget_is_rejected`。
    #[test]
    fn publish_accepts_16_small_effects_within_total_budget() {
        let mut store = AiBatchStore::new();
        let effects: Vec<TrackBCEffect> = (0..16).map(|_| make_test_effect(1)).collect();
        assert_eq!(store.publish(effects, zero_identity()), Ok(()));
        let batch_ptr = store.snapshot(zero_identity());
        let batch = unsafe { &*batch_ptr };
        assert_eq!(batch.effect_count, 16);
    }

    /// invalidate 后 header 重置为空；identity 由调用方在 `snapshot` 时写入。
    #[test]
    fn invalidate_resets_batch_header_to_empty() {
        let mut store = AiBatchStore::new();
        let effects: Vec<TrackBCEffect> = (0..3).map(|_| make_test_effect(1)).collect();
        store.publish(effects, zero_identity()).unwrap();
        store.invalidate();
        let id = LxAiIdentity {
            session_id: 42,
            ..zero_identity()
        };
        let batch_ptr = store.snapshot(id);
        let batch = unsafe { &*batch_ptr };
        assert_eq!(batch.effect_count, 0);
        assert!(batch.effects.ptr.is_null());
        assert_eq!(batch.effects.len, 0);
        assert_eq!(batch.identity.session_id, 42);
    }

    /// 失败路径：发 17 个时 store 不持有半成品；后续 snapshot 仍为空。
    #[test]
    fn failed_publish_leaves_store_empty_for_next_call() {
        let mut store = AiBatchStore::new();
        // 先正常发 5 个。
        let first: Vec<TrackBCEffect> = (0..5).map(|_| make_test_effect(1)).collect();
        store.publish(first, zero_identity()).unwrap();
        // 再发 17 个触发拒绝。
        let overflow: Vec<TrackBCEffect> = (0..17).map(|_| make_test_effect(1)).collect();
        assert_eq!(
            store.publish(overflow, zero_identity()),
            Err(LxStatus::Internal)
        );
        // store 已重置为 publish 入口时的清空状态；snapshot 看到 0。
        let batch_ptr = store.snapshot(zero_identity());
        let batch = unsafe { &*batch_ptr };
        assert_eq!(batch.effect_count, 0);
    }

    /// 门禁 2：单 effect payload 恰 1 MiB 接受，多 1 字节拒绝。多个带完整 snapshot 的
    /// RankRequest 可真实逼近该上限，故门禁必须独立可测。
    #[test]
    fn effect_payload_over_budget_is_rejected() {
        assert_eq!(check_effect_len(MAX_EFFECT_BYTES), Ok(()));
        assert_eq!(
            check_effect_len(MAX_EFFECT_BYTES + 1),
            Err(LxStatus::Internal)
        );
    }

    /// 门禁 3：两个各 1 MiB 的 effect（连同 effect 结构）超出 2 MiB 总长即拒绝。
    #[test]
    fn batch_total_over_budget_is_rejected() {
        let first = add_to_total(0, MAX_EFFECT_BYTES).unwrap();
        assert_eq!(first, MAX_EFFECT_BYTES + EFFECT_STRUCT_BYTES);
        assert_eq!(
            add_to_total(first, MAX_EFFECT_BYTES),
            Err(LxStatus::Internal)
        );
    }

    /// 门禁 3 边界：总长恰为 2 MiB 接受；算术溢出视为超限。
    #[test]
    fn batch_total_at_budget_is_accepted_and_overflow_is_rejected() {
        let payload = MAX_BATCH_BYTES - EFFECT_STRUCT_BYTES;
        assert_eq!(add_to_total(0, payload), Ok(MAX_BATCH_BYTES));
        assert_eq!(add_to_total(usize::MAX, 1), Err(LxStatus::Internal));
    }
}
